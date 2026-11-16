//// Scoring for `io.vindor.breakin.findNotices`: which open notices a company
//// with no federal track record has a real shot at, and why.
////
//// Pure functions, same shape as `vindor/match`: SQL fetches candidates,
//// this ranks them. Every point comes with a sentence a person can read.
//// Reasons state what the notice says. They never predict who will win.

import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/duration
import gleam/time/timestamp
import vindor/match
import vindor/price
import vindor/setaside
import vindor/signals
import vindor/views/notices.{type Notice}

pub type Query {
  Query(
    /// The search words actually used (lowercase), quoted back in reasons.
    terms: List(String),
    /// Whether the words were recognised as an industry. When they were, a
    /// title match outside that industry is probably about something else.
    industry_known: Bool,
    /// NAICS codes the searcher gave explicitly.
    naics: List(String),
    state: Option(String),
    /// The searcher's certifications. Empty means "not said".
    certifications: List(String),
    /// YYYY-MM-DD.
    today: String,
  )
}

/// How much of what the searcher typed is in the notice title.
pub type TitleMatch {
  AllWords
  SomeWords
  NoWords
}

pub type Candidate {
  Candidate(
    notice: Notice,
    title: TitleMatch,
    /// The notice is classed in one of the industries this search is about.
    in_industry: Bool,
    /// The official title of the notice's industry code, when known.
    industry: Option(String),
    /// Recent awards in the same industry code.
    prices: Option(price.Summary),
  )
}

pub type Stage {
  /// Offers are being accepted now.
  BidNow
  /// The agency is still planning: sources sought or presolicitation.
  Upcoming
}

pub type Found {
  Found(
    notice: Notice,
    stage: Stage,
    score: Int,
    /// Why this suits a first-timer.
    reasons: List(String),
    /// What could get in the way.
    cautions: List(String),
    /// Certifications a partner would need to lead the bid, when the
    /// searcher can't.
    needs_partner: List(String),
    prices: Option(price.Summary),
    days_left: Option(Int),
  )
}

/// Notice types a company can act on.
pub const open_types = [
  "Solicitation", "Combined Synopsis/Solicitation", "Sources Sought",
  "Presolicitation",
]

pub fn stage(notice_type: String) -> Option(Stage) {
  case notice_type {
    "Solicitation" | "Combined Synopsis/Solicitation" -> Some(BidNow)
    "Sources Sought" | "Presolicitation" -> Some(Upcoming)
    _ -> None
  }
}

/// A search result: `None` unless the notice is actionable, still open, and
/// relevant to what the searcher does.
pub fn score(query: Query, c: Candidate) -> Option(Found) {
  let relevance = relevance(query, c)
  case relevance.points > 0, assess(query, c) {
    True, Some(found) ->
      Some(
        Found(
          ..found,
          score: found.score + relevance.points,
          reasons: list.append(relevance.reasons, found.reasons),
        ),
      )
    _, _ -> None
  }
}

/// How a notice looks to a first-timer, regardless of what they searched
/// for. `None` when the notice isn't actionable or has already closed.
pub fn assess(query: Query, c: Candidate) -> Option(Found) {
  let n = c.notice
  let days_left =
    option.then(n.response_deadline, fn(d) { days_between(query.today, d) })
  case stage(n.notice_type), days_left {
    None, _ -> None
    Some(_), Some(days) if days < 0 -> None
    Some(stage), _ -> {
      let parts = [
        set_aside_part(query, n, stage),
        wording_part(n),
        price_part(c),
        state_part(query, n),
        time_part(days_left),
      ]
      Some(Found(
        notice: n,
        stage:,
        score: list.fold(parts, 0, fn(acc, p) { acc + p.points }),
        reasons: list.flat_map(parts, fn(p) { p.reasons }),
        cautions: list.flat_map(parts, fn(p) { p.cautions }),
        needs_partner: list.flat_map(parts, fn(p) { p.needs_partner }),
        prices: c.prices,
        days_left:,
      ))
    }
  }
}

pub fn rank(found: List(Found), limit: Int) -> List(Found) {
  found
  |> list.sort(fn(a, b) { int.compare(b.score, a.score) })
  |> list.take(limit)
}

// --- parts --------------------------------------------------------------------

type Part {
  Part(
    points: Int,
    reasons: List(String),
    cautions: List(String),
    needs_partner: List(String),
  )
}

const nothing = Part(0, [], [], [])

fn good(points: Int, reason: String) -> Part {
  Part(points, [reason], [], [])
}

fn caution(points: Int, text: String) -> Part {
  Part(points, [], [text], [])
}

fn combine(parts: List(Part)) -> Part {
  Part(
    points: list.fold(parts, 0, fn(acc, p) { acc + p.points }),
    reasons: list.flat_map(parts, fn(p) { p.reasons }),
    cautions: list.flat_map(parts, fn(p) { p.cautions }),
    needs_partner: list.flat_map(parts, fn(p) { p.needs_partner }),
  )
}

fn relevance(query: Query, c: Candidate) -> Part {
  let words = "\"" <> string.join(query.terms, " ") <> "\""
  let classed = case c.industry, c.notice.naics {
    Some(name), Some(code) -> name <> " (" <> code <> ")"
    None, Some(code) -> "industry code " <> code
    _, None -> "the same industry"
  }
  let title = case c.title, c.in_industry {
    AllWords, True ->
      good(50, "Title matches " <> words <> ", and it's classed as " <> classed)
    AllWords, False ->
      good(
        case query.industry_known {
          True -> 25
          False -> 40
        },
        "Title matches " <> words,
      )
    SomeWords, True ->
      good(
        35,
        "Classed as "
          <> classed
          <> "; title mentions "
          <> mentioned(query.terms, c.notice.title),
      )
    SomeWords, False ->
      good(15, "Title mentions " <> mentioned(query.terms, c.notice.title))
    NoWords, True ->
      good(30, "Classed as " <> classed <> ", the industry for " <> words)
    NoWords, False -> nothing
  }
  let #(naics_points, naics_reasons) = case c.notice.naics {
    Some(code) -> match.naics_fit(query.naics, [code])
    None -> #(0, [])
  }
  combine([title, Part(naics_points, naics_reasons, [], [])])
}

/// Which of the searcher's words a title contains, quoted, for a reason.
/// Search matches word stems, so a word can match without appearing
/// letter for letter; then we just say so.
fn mentioned(terms: List(String), title: String) -> String {
  let title = string.lowercase(title)
  let hits =
    list.filter(terms, fn(term) {
      string.contains(title, term) || string.contains(title, stem(term))
    })
  case hits {
    [] -> "one of your words"
    _ -> hits |> list.map(fn(t) { "\"" <> t <> "\"" }) |> string.join(" and ")
  }
}

fn stem(term: String) -> String {
  case string.ends_with(term, "ing"), string.ends_with(term, "s") {
    True, _ -> string.drop_end(term, 3)
    False, True -> string.drop_end(term, 1)
    False, False -> term
  }
}

/// Codes where the agency has already picked the company it intends to buy
/// from. Not a competition a newcomer can enter.
pub const sole_source_codes = [
  "8AN",
  "SDVOSBS",
  "HZS",
  "WOSBSS",
  "EDWOSBSS",
  "VSS",
]

fn set_aside_part(query: Query, n: Notice, stage: Stage) -> Part {
  case n.set_aside {
    None ->
      case stage, n.notice_type {
        Upcoming, "Sources Sought" ->
          good(
            15,
            "No set-aside decided yet: the agency is asking who can do this work, and answers from small businesses are what get work reserved for them",
          )
        _, _ -> caution(0, "Open to companies of any size")
      }
    Some(code) ->
      case list.contains(sole_source_codes, code) {
        True ->
          caution(
            -30,
            setaside.label(code)
              |> capitalise
              |> string.append(
                ": the agency intends to buy from one company it has already chosen",
              ),
          )
        False -> reserved(query, code)
      }
  }
}

fn reserved(query: Query, code: String) -> Part {
  let label = setaside.label(code)
  case query.certifications {
    [] -> good(10, "Reserved for certain businesses: " <> label)
    certs ->
      case setaside.eligibility(certs, Some(code)) {
        setaside.Eligible(cert) -> {
          // A set-aside for one program has a much smaller field than one
          // open to every small business.
          let general =
            setaside.accepted(code)
            |> result.map(list.contains(_, "small"))
            |> result.unwrap(False)
          let #(points, you) = case general {
            True -> #(30, "small business")
            False -> #(40, cert_name(cert))
          }
          good(
            points,
            "Reserved for businesses like yours: "
              <> label
              <> " (you: "
              <> you
              <> ")",
          )
        }
        setaside.NotEligible(accepts) ->
          Part(
            points: -10,
            reasons: [],
            cautions: [
              capitalise(label)
              <> ": you'd need a partner who is "
              <> string.join(
                list.map(partner_certs(accepts), cert_name),
                " or ",
              )
              <> " to lead the bid",
            ],
            needs_partner: partner_certs(accepts),
          )
        setaside.Unknown(_) ->
          caution(
            0,
            capitalise(label) <> ": check the notice for who qualifies",
          )
        setaside.Open -> nothing
      }
  }
}

/// A plain small-business set-aside accepts every certification; naming all
/// nine is noise, so say "small business".
fn partner_certs(accepts: List(String)) -> List(String) {
  case list.contains(accepts, "small") {
    True -> ["small"]
    False -> accepts
  }
}

fn wording_part(n: Notice) -> Part {
  let s = n.signals
  let read_enough = s.text_length >= signals.enough_text
  combine([
    case s.past_performance, read_enough {
      True, _ ->
        caution(
          0,
          "Mentions past performance: a teammate with a track record would help",
        )
      False, True ->
        good(20, "The notice summary doesn't mention past performance")
      False, False -> nothing
    },
    case s.lowest_price {
      True -> good(15, "Says the award goes to the lowest acceptable price")
      False -> nothing
    },
    case s.simplified {
      True -> good(10, "Uses simplified purchase rules (less paperwork)")
      False -> nothing
    },
    case s.site_visit {
      True -> caution(0, "Has a site visit: check whether it's required")
      False -> nothing
    },
    case s.brand_name {
      True -> caution(0, "Asks for a specific brand")
      False -> nothing
    },
    case s.sole_source {
      True ->
        caution(
          -15,
          "Mentions a sole source: the agency may already have one company in mind",
        )
      False -> nothing
    },
  ])
}

/// Work that usually sells for small amounts is within a new company's reach.
const small_award = 250_000.0

fn price_part(c: Candidate) -> Part {
  case c.prices, c.notice.naics {
    Some(p), Some(code) if p.median <=. small_award ->
      good(
        10,
        "Similar awards are small: median "
          <> match.money(p.median)
          <> " across "
          <> int.to_string(p.count)
          <> " recent awards in industry code "
          <> code,
      )
    _, _ -> nothing
  }
}

fn state_part(query: Query, n: Notice) -> Part {
  case query.state, n.state {
    Some(wanted), Some(state) if wanted == state ->
      good(15, "Work is in " <> state)
    _, _ -> nothing
  }
}

/// A company that isn't registered in SAM.gov yet needs weeks, not days.
fn time_part(days_left: Option(Int)) -> Part {
  case days_left {
    Some(0) -> caution(-20, "Closes today")
    Some(1) -> caution(-20, "Closes tomorrow")
    Some(days) if days < 7 ->
      caution(
        -10,
        "Closes in "
          <> int.to_string(days)
          <> " days: only realistic if you're already registered in SAM.gov",
      )
    Some(days) if days >= 14 -> Part(10, [], [], [])
    Some(_) -> Part(5, [], [], [])
    None -> nothing
  }
}

// --- helpers --------------------------------------------------------------------

/// Whole days from one date to another. Both may be RFC 3339 timestamps;
/// only the date part (first ten characters) is used.
pub fn days_between(from: String, to: String) -> Option(Int) {
  let midnight = fn(date) {
    timestamp.parse_rfc3339(string.slice(date, 0, 10) <> "T00:00:00Z")
  }
  case midnight(from), midnight(to) {
    Ok(a), Ok(b) ->
      Some(float.round(
        duration.to_seconds(timestamp.difference(a, b)) /. 86_400.0,
      ))
    _, _ -> None
  }
}

pub fn cert_name(cert: String) -> String {
  case cert {
    "small" -> "small business"
    "8a" -> "8(a)"
    "hubzone" -> "HUBZone"
    "indian" -> "Native American-owned"
    "sdb" -> "small disadvantaged business"
    other -> string.uppercase(other)
  }
}

fn capitalise(text: String) -> String {
  case string.pop_grapheme(text) {
    Ok(#(first, rest)) -> string.uppercase(first) <> rest
    Error(_) -> text
  }
}
