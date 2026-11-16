//// Backing queries for `io.vindor.breakin.findNotices` and the contract
//// page. SQL finds candidate notices; `vindor/breakin` ranks them and
//// explains why.

import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/float
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import pog
import vindor/api/notice_row
import vindor/api/search
import vindor/breakin.{type Found}
import vindor/price
import vindor/views/notices.{type Notice}

pub type Params {
  Params(
    q: Option(String),
    naics: List(String),
    state: Option(String),
    certifications: List(String),
    limit: Int,
  )
}

pub type Results {
  Results(
    /// The search words actually used, after dropping filler.
    terms: List(String),
    /// The industries the words were taken to mean: NAICS code and title.
    industries: List(#(String, String)),
    found: List(Found),
    /// Members looking for teammates, per notice id.
    teammates: Dict(String, Int),
  )
}

/// A published award for similar work.
pub type Comparable {
  Comparable(
    title: String,
    awardee: String,
    amount: Float,
    date: String,
    office: Option(String),
    link: Option(String),
    same_office: Bool,
  )
}

/// Most candidates to score per search. Title matches are taken first.
const candidate_limit = 600

pub fn today() -> String {
  timestamp.system_time()
  |> timestamp.to_rfc3339(calendar.utc_offset)
  |> string.slice(0, 10)
}

pub fn find(
  db: pog.Connection,
  params: Params,
) -> Result(Results, pog.QueryError) {
  let terms = search_terms(option.unwrap(params.q, ""))
  let query = to_query(params)
  use industries <- result.try(industries(db, terms, query.today))
  let query = breakin.Query(..query, industry_known: industries != [])
  use rows <- result.try(candidates(
    db,
    terms,
    list.map(industries, fn(i) { i.0 }),
    params.naics,
    query.today,
  ))
  use prices <- result.try(price_summaries(
    db,
    list.filter_map(rows, fn(row) { option.to_result({ row.0 }.naics, Nil) }),
  ))
  let found =
    rows
    |> list.filter_map(fn(row) {
      let #(notice, title, in_industry, industry) = row
      breakin.Candidate(
        notice:,
        title:,
        in_industry:,
        industry:,
        prices: option.then(notice.naics, fn(code) {
          option.from_result(dict.get(prices, code))
        }),
      )
      |> breakin.score(query, _)
      |> option.to_result(Nil)
    })
    |> breakin.rank(params.limit)
  use teammates <- result.try(teammate_counts(
    db,
    list.map(found, fn(f) { f.notice.notice_id }),
  ))
  Ok(Results(terms:, industries:, found:, teammates:))
}

/// One notice as a first-timer would see it, with full description.
/// `Ok(None)` when there is no such notice. The inner `Found` is `None` for
/// notices that aren't open for action (awards, closed notices).
pub fn detail(
  db: pog.Connection,
  notice_id: String,
  params: Params,
) -> Result(Option(#(Notice, Option(Found), List(Comparable))), pog.QueryError) {
  use notice <- result.try(search.get_notice(db, notice_id))
  case notice {
    None -> Ok(None)
    Some(notice) -> {
      let codes = option.map(notice.naics, fn(c) { [c] }) |> option.unwrap([])
      use prices <- result.try(price_summaries(db, codes))
      use similar <- result.try(comparables(db, notice))
      let found =
        breakin.assess(
          to_query(params),
          breakin.Candidate(
            notice:,
            title: breakin.NoWords,
            in_industry: False,
            industry: None,
            prices: list.first(dict.values(prices)) |> option.from_result,
          ),
        )
      Ok(Some(#(notice, found, similar)))
    }
  }
}

fn to_query(params: Params) -> breakin.Query {
  breakin.Query(
    terms: search_terms(option.unwrap(params.q, "")),
    industry_known: False,
    naics: params.naics,
    state: params.state,
    certifications: params.certifications,
    today: today(),
  )
}

// --- search words ---------------------------------------------------------------

/// Words so common in contract titles that matching on them finds
/// everything. Dropped unless they're all the searcher typed.
const filler = [
  "and", "the", "for", "services", "service", "support", "contract", "contracts",
  "contracting", "contractor", "government", "federal", "company", "business",
  "work", "general", "small",
]

const alphanumeric = "abcdefghijklmnopqrstuvwxyz0123456789"

/// Plain words → lowercase alphanumeric search terms, at most eight.
pub fn search_terms(q: String) -> List(String) {
  let words =
    q
    |> string.lowercase
    |> string.to_graphemes
    |> list.map(fn(g) {
      case string.contains(alphanumeric, g) {
        True -> g
        False -> " "
      }
    })
    |> string.concat
    |> string.split(" ")
    |> list.flat_map(fn(word) {
      case word {
        // Too short to search for, and how most people say it.
        "it" -> ["information", "technology"]
        _ -> [word]
      }
    })
    |> list.filter(fn(word) { string.length(word) >= 3 })
    |> list.unique
  let specific = list.filter(words, fn(word) { !list.contains(filler, word) })
  case specific {
    [] -> words
    _ -> specific
  }
  |> list.take(8)
}

/// A tsquery over the words, each matched as a prefix after stemming, so
/// "landscaping" also finds "landscape". `joiner` is "&" (all) or "|" (any).
fn tsquery(terms: List(String), joiner: String) -> String {
  terms
  |> list.map(fn(term) { term <> ":*" })
  |> string.join(" " <> joiner <> " ")
}

// --- queries --------------------------------------------------------------------

const open_notices = "select distinct on (coalesce(solicitation_number, notice_id)) *
       from notices
       where active and type = any($1) and left(response_deadline, 10) >= $2
       order by coalesce(solicitation_number, notice_id),
                posted_date desc nulls last"

/// Which industries the searcher's words mean: NAICS code and title, at
/// most four.
///
/// Two kinds of evidence. The Census NAICS index says which codes a phrase
/// describes ("office cleaning" → Janitorial Services), but for a single
/// word it also lists every maker and wholesaler of the thing. Open notices
/// whose titles contain the words say which codes agencies actually buy the
/// work under. A code both agree on is best; failing that the index's top
/// codes; failing that, codes several title matches share.
fn industries(
  db: pog.Connection,
  terms: List(String),
  today: String,
) -> Result(List(#(String, String)), pog.QueryError) {
  case terms {
    [] -> Ok([])
    _ -> {
      use indexed <- result.try(indexed_codes(db, terms))
      use bought <- result.try(title_codes(db, terms, today))
      let agreed =
        list.filter(indexed, fn(code) {
          list.key_find(bought, code) != Error(Nil)
        })
      let often_bought =
        list.filter_map(bought, fn(row) {
          case row.1 >= 3 {
            True -> Ok(row.0)
            False -> Error(Nil)
          }
        })
      let chosen = case agreed, indexed {
        [], [] ->
          list.filter_map(bought, fn(row) {
            case row.1 >= 2 {
              True -> Ok(row.0)
              False -> Error(Nil)
            }
          })
        [], _ -> list.take(indexed, 2)
        _, _ -> agreed
      }
      list.append(chosen, often_bought)
      |> list.unique
      |> list.take(4)
      |> titled(db, _)
    }
  }
}

/// Codes whose index phrases contain every word, most phrases first. When
/// no phrase has them all, the codes for the most specific single word (the
/// one fewest phrases mention).
fn indexed_codes(
  db: pog.Connection,
  terms: List(String),
) -> Result(List(String), pog.QueryError) {
  let lookup = fn(tsq) {
    pog.query(
      "select code, count(*)::int from naics_index
       where tsv @@ to_tsquery('english', $1)
       group by code order by 2 desc, 1 limit 8",
    )
    |> pog.parameter(pog.text(tsq))
    |> pog.returning({
      use code <- decode.field(0, decode.string)
      use phrases <- decode.field(1, decode.int)
      decode.success(#(code, phrases))
    })
    |> pog.execute(db)
    |> result.map(fn(r) { r.rows })
  }
  use all <- result.try(lookup(tsquery(terms, "&")))
  case all, terms {
    [_, ..], _ | [], [_] | [], [] -> Ok(list.map(all, fn(row) { row.0 }))
    [], _ -> {
      use per_term <- result.try(
        list.try_map(terms, fn(term) { lookup(tsquery([term], "&")) }),
      )
      per_term
      |> list.filter(fn(rows) { rows != [] })
      |> list.sort(fn(a, b) { int.compare(phrases(a), phrases(b)) })
      |> list.first
      |> result.unwrap([])
      |> list.map(fn(row) { row.0 })
      |> Ok
    }
  }
}

fn phrases(rows: List(#(String, Int))) -> Int {
  list.fold(rows, 0, fn(acc, row) { acc + row.1 })
}

/// Industry codes of open notices whose titles contain every word, with
/// how many such notices each has, most first.
fn title_codes(
  db: pog.Connection,
  terms: List(String),
  today: String,
) -> Result(List(#(String, Int)), pog.QueryError) {
  pog.query("with open as (" <> open_notices <> ")
     select naics, count(*)::int from open
     where naics is not null and title_tsv @@ to_tsquery('english', $3)
     group by naics order by 2 desc, 1 limit 8")
  |> pog.parameter(pog.array(pog.text, breakin.open_types))
  |> pog.parameter(pog.text(today))
  |> pog.parameter(pog.text(tsquery(terms, "&")))
  |> pog.returning({
    use code <- decode.field(0, decode.string)
    use count <- decode.field(1, decode.int)
    decode.success(#(code, count))
  })
  |> pog.execute(db)
  |> result.map(fn(r) { r.rows })
}

/// Pair each code with its official title (or the code itself if it has
/// none), keeping the order given.
fn titled(
  db: pog.Connection,
  codes: List(String),
) -> Result(List(#(String, String)), pog.QueryError) {
  pog.query("select code, title from naics_titles where code = any($1)")
  |> pog.parameter(pog.array(pog.text, codes))
  |> pog.returning({
    use code <- decode.field(0, decode.string)
    use title <- decode.field(1, decode.string)
    decode.success(#(code, title))
  })
  |> pog.execute(db)
  |> result.map(fn(r) {
    list.map(codes, fn(code) {
      #(code, list.key_find(r.rows, code) |> result.unwrap(code))
    })
  })
}

/// Open, actionable notices, newest version per solicitation, that are
/// about what the searcher does: every word is in the title, or the notice
/// is classed in one of `industries` (which is how "janitorial" also finds
/// "custodial services"), or in a NAICS group the searcher asked for.
fn candidates(
  db: pog.Connection,
  terms: List(String),
  industries: List(String),
  naics: List(String),
  today: String,
) -> Result(
  List(#(Notice, breakin.TitleMatch, Bool, Option(String))),
  pog.QueryError,
) {
  let groups =
    naics
    |> list.filter(fn(code) { string.length(code) >= 4 })
    |> list.map(string.slice(_, 0, 4))
    |> set.from_list
    |> set.to_list
  pog.query("with open as (" <> open_notices <> "),
     q as (
       select to_tsquery('english', $3) as all_q,
              to_tsquery('english', $4) as any_q
     )
     select " <> notice_row.columns("o", "left(o.description, 300)") <> ", o.title_tsv @@ q.all_q, o.title_tsv @@ q.any_q,
          coalesce(o.naics = any($5), false), t.title
     from open o cross join q
     left join naics_titles t on t.code = o.naics
     where o.title_tsv @@ q.all_q
        or o.naics = any($5)
        or left(o.naics, 4) = any($6)
     order by (o.title_tsv @@ q.all_q) desc,
              coalesce(o.naics = any($5), false) desc,
              ts_rank(o.title_tsv, q.any_q) desc, o.notice_id
     limit $7")
  |> pog.parameter(pog.array(pog.text, breakin.open_types))
  |> pog.parameter(pog.text(today))
  |> pog.parameter(pog.text(tsquery(terms, "&")))
  |> pog.parameter(pog.text(tsquery(terms, "|")))
  |> pog.parameter(pog.array(pog.text, industries))
  |> pog.parameter(pog.array(pog.text, groups))
  |> pog.parameter(pog.int(candidate_limit))
  |> pog.returning(
    notice_row.decoder(fn(notice, at) {
      use all_words <- decode.field(at, decode.bool)
      use some_words <- decode.field(at + 1, decode.bool)
      use in_industry <- decode.field(at + 2, decode.bool)
      use industry <- decode.field(at + 3, decode.optional(decode.string))
      let title = case all_words, some_words {
        True, _ -> breakin.AllWords
        False, True -> breakin.SomeWords
        False, False -> breakin.NoWords
      }
      decode.success(#(notice, title, in_industry, industry))
    }),
  )
  |> pog.execute(db)
  |> result.map(fn(r) { r.rows })
}

/// Price summary per NAICS code, from published awards.
fn price_summaries(
  db: pog.Connection,
  naics: List(String),
) -> Result(Dict(String, price.Summary), pog.QueryError) {
  case list.unique(naics) {
    [] -> Ok(dict.new())
    codes ->
      pog.query(
        "select naics, array_agg(amount) from award_history
         where naics = any($1) group by naics",
      )
      |> pog.parameter(pog.array(pog.text, codes))
      |> pog.returning({
        use code <- decode.field(0, decode.string)
        use amounts <- decode.field(1, decode.list(decode.float))
        decode.success(#(code, amounts))
      })
      |> pog.execute(db)
      |> result.map(fn(r) {
        list.fold(r.rows, dict.new(), fn(acc, row) {
          case price.summarize(row.1) {
            Some(summary) -> dict.insert(acc, row.0, summary)
            None -> acc
          }
        })
      })
  }
}

/// Recent awards in the same industry code, the same buying office first.
fn comparables(
  db: pog.Connection,
  notice: Notice,
) -> Result(List(Comparable), pog.QueryError) {
  case notice.naics {
    None -> Ok([])
    Some(code) ->
      pog.query(
        "select title, awardee, amount, award_date, office, link,
                coalesce(office = $2, false)
         from award_history
         where naics = $1 and notice_id <> $3
         order by coalesce(office = $2, false) desc, award_date desc, notice_id
         limit 6",
      )
      |> pog.parameter(pog.text(code))
      |> pog.parameter(pog.nullable(pog.text, notice.office))
      |> pog.parameter(pog.text(notice.notice_id))
      |> pog.returning({
        use title <- decode.field(0, decode.string)
        use awardee <- decode.field(1, decode.string)
        use amount <- decode.field(2, decode.float)
        use date <- decode.field(3, decode.string)
        use office <- decode.field(4, decode.optional(decode.string))
        use link <- decode.field(5, decode.optional(decode.string))
        use same_office <- decode.field(6, decode.bool)
        decode.success(Comparable(
          title:,
          awardee:,
          amount:,
          date:,
          office:,
          link:,
          same_office:,
        ))
      })
      |> pog.execute(db)
      |> result.map(fn(r) { r.rows })
  }
}

fn teammate_counts(
  db: pog.Connection,
  notice_ids: List(String),
) -> Result(Dict(String, Int), pog.QueryError) {
  case notice_ids {
    [] -> Ok(dict.new())
    _ ->
      pog.query(
        "select l.notice_id, count(*)::int
         from looking_for l join accounts a on a.did = l.did and a.active
         where l.notice_id = any($1) group by l.notice_id",
      )
      |> pog.parameter(pog.array(pog.text, notice_ids))
      |> pog.returning({
        use id <- decode.field(0, decode.string)
        use count <- decode.field(1, decode.int)
        decode.success(#(id, count))
      })
      |> pog.execute(db)
      |> result.map(fn(r) { dict.from_list(r.rows) })
  }
}

// --- JSON (shapes from lexicons/io/vindor/breakin/findNotices.json) ---------

pub fn results_json(r: Results) -> Json {
  json.object([
    #("terms", json.array(r.terms, json.string)),
    #(
      "industries",
      json.array(r.industries, fn(i) {
        json.object([#("code", json.string(i.0)), #("title", json.string(i.1))])
      }),
    ),
    #(
      "notices",
      json.array(r.found, fn(f) {
        found_json(
          f,
          dict.get(r.teammates, f.notice.notice_id) |> result.unwrap(0),
        )
      }),
    ),
  ])
}

pub fn found_json(f: Found, teammates: Int) -> Json {
  json.object(
    list.flatten([
      [
        #("notice", search.notice_json(f.notice)),
        #(
          "stage",
          json.string(case f.stage {
            breakin.BidNow -> "bidNow"
            breakin.Upcoming -> "upcoming"
          }),
        ),
        #("score", json.int(f.score)),
        #("reasons", json.array(f.reasons, json.string)),
        #("cautions", json.array(f.cautions, json.string)),
        #("needsPartner", json.array(f.needs_partner, json.string)),
        #("teammates", json.int(teammates)),
      ],
      case f.days_left {
        Some(days) -> [#("daysLeft", json.int(days))]
        None -> []
      },
      case f.prices {
        Some(p) -> [#("prices", price_json(p))]
        None -> []
      },
    ]),
  )
}

/// Whole dollars: prices this size don't need cents, and lexicons have no
/// float type.
fn price_json(p: price.Summary) -> Json {
  json.object([
    #("count", json.int(p.count)),
    #("low", json.int(float.round(p.low))),
    #("median", json.int(float.round(p.median))),
    #("high", json.int(float.round(p.high))),
  ])
}

// --- public pages: sitemap and trade pages --------------------------------------

/// A contract listed for search engines: open, reserved for small business,
/// and not already promised to one company. The same contracts trade pages
/// list, so a page in the sitemap is always reachable by a link too.
fn listed_sql() -> String {
  "with open as (" <> open_notices <> ")
   select * from open
   where set_aside is not null and not (set_aside = any($3))
     and not sole_source"
}

/// Contract ids for the sitemap, with the day each was posted. `page`
/// counts from 1; each page holds at most `size`.
pub fn listed(
  db: pog.Connection,
  page page: Int,
  size size: Int,
) -> Result(List(#(String, Option(String))), pog.QueryError) {
  pog.query("with listed as (" <> listed_sql() <> ")
     select notice_id, left(posted_date, 10) from listed
     order by notice_id limit $4 offset $5")
  |> listed_parameters
  |> pog.parameter(pog.int(size))
  |> pog.parameter(pog.int({ page - 1 } * size))
  |> pog.returning({
    use id <- decode.field(0, decode.string)
    use posted <- decode.field(1, decode.optional(decode.string))
    decode.success(#(id, posted))
  })
  |> pog.execute(db)
  |> result.map(fn(r) { r.rows })
}

pub fn listed_count(db: pog.Connection) -> Result(Int, pog.QueryError) {
  pog.query(
    "with listed as (" <> listed_sql() <> ") select count(*)::int from listed",
  )
  |> listed_parameters
  |> pog.returning(decode.at([0], decode.int))
  |> pog.execute(db)
  |> result.map(fn(r) { list.first(r.rows) |> result.unwrap(0) })
}

/// An industry with listed contracts.
pub type Trade {
  Trade(code: String, title: Option(String), open: Int, latest: Option(String))
}

/// Industries with at least `min` listed contracts, most first.
pub fn trades(
  db: pog.Connection,
  min min: Int,
) -> Result(List(Trade), pog.QueryError) {
  pog.query("with listed as (" <> listed_sql() <> ")
     select l.naics, t.title, count(*)::int, max(left(l.posted_date, 10))
     from listed l left join naics_titles t on t.code = l.naics
     where l.naics is not null
     group by l.naics, t.title having count(*) >= $4
     order by 3 desc, 1")
  |> listed_parameters
  |> pog.parameter(pog.int(min))
  |> pog.returning(trade_decoder())
  |> pog.execute(db)
  |> result.map(fn(r) { r.rows })
}

fn trade_decoder() -> decode.Decoder(Trade) {
  use code <- decode.field(0, decode.string)
  use title <- decode.field(1, decode.optional(decode.string))
  use open <- decode.field(2, decode.int)
  use latest <- decode.field(3, decode.optional(decode.string))
  decode.success(Trade(code:, title:, open:, latest:))
}

/// One industry's listed contracts, best for a first-timer first, with what
/// recent awards in it sold for. `Ok(None)` when the code isn't a known
/// industry and nothing is listed under it.
pub fn trade(
  db: pog.Connection,
  code: String,
) -> Result(
  Option(#(Trade, List(Found), Option(price.Summary))),
  pog.QueryError,
) {
  use rows <- result.try(
    pog.query("with listed as (" <> listed_sql() <> ")
       select " <> notice_row.columns("l", "left(l.description, 300)") <> "
       from listed l where l.naics = $4
       order by l.response_deadline, l.notice_id")
    |> listed_parameters
    |> pog.parameter(pog.text(code))
    |> pog.returning(
      notice_row.decoder(fn(notice, _) { decode.success(notice) }),
    )
    |> pog.execute(db)
    |> result.map(fn(r) { r.rows }),
  )
  use titles <- result.try(titled(db, [code]))
  use prices <- result.try(price_summaries(db, [code]))
  let summary = option.from_result(dict.get(prices, code))
  let title = case titles {
    [#(_, title), ..] if title != code -> Some(title)
    _ -> None
  }
  let query = to_query(Params(None, [], None, [], 0))
  let found =
    list.filter_map(rows, fn(notice) {
      breakin.assess(
        query,
        breakin.Candidate(
          notice:,
          title: breakin.NoWords,
          in_industry: True,
          industry: title,
          prices: summary,
        ),
      )
      |> option.to_result(Nil)
    })
    |> breakin.rank(list.length(rows))
  case title, found {
    None, [] -> Ok(None)
    _, _ ->
      Ok(
        Some(#(
          Trade(
            code:,
            title:,
            open: list.length(found),
            latest: list.filter_map(found, fn(f) {
              option.to_result(f.notice.posted_date, Nil)
            })
              |> list.map(string.slice(_, 0, 10))
              |> list.sort(string.compare)
              |> list.last
              |> option.from_result,
          ),
          found,
          summary,
        )),
      )
  }
}

fn listed_parameters(query: pog.Query(a)) -> pog.Query(a) {
  query
  |> pog.parameter(pog.array(pog.text, breakin.open_types))
  |> pog.parameter(pog.text(today()))
  |> pog.parameter(pog.array(pog.text, breakin.sole_source_codes))
}
