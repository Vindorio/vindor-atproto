//// Backing queries for `io.vindor.teaming.searchPartners` and
//// `io.vindor.teaming.getNotice`. SQL fetches candidates; `vindor/match`
//// ranks them and explains why.

import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import pog
import vindor/match.{type Member, type Prime, type Scored, Member, Prime}
import vindor/views/notices.{type Notice}

pub type Params {
  Params(
    notice: Option(String),
    naics: List(String),
    states: List(String),
    seeking: Option(String),
    certifications: List(String),
    q: Option(String),
    limit: Int,
  )
}

pub type SearchResult {
  SearchResult(
    notice: Option(Notice),
    members: List(Scored(Member)),
    primes: List(Scored(Prime)),
  )
}

pub fn search_partners(
  db: pog.Connection,
  params: Params,
) -> Result(SearchResult, pog.QueryError) {
  use notice <- result.try(case params.notice {
    Some(id) -> get_notice(db, id)
    None -> Ok(None)
  })
  let query =
    match.Query(
      notice: None,
      naics: params.naics,
      states: params.states,
      seeking: params.seeking,
      certifications: params.certifications,
      terms: terms(params.q),
      now: timestamp.to_rfc3339(timestamp.system_time(), calendar.utc_offset),
    )
    |> match.with_notice(option.map(notice, to_match_notice))
  use members <- result.try(load_members(db))
  use primes <- result.try(load_primes(db, query.naics))
  Ok(SearchResult(
    notice:,
    members: members
      |> list.filter_map(fn(m) {
        option.to_result(match.score_member(query, m), Nil)
      })
      |> match.rank(params.limit),
    primes: primes
      |> list.filter_map(fn(p) {
        option.to_result(match.score_prime(query, p), Nil)
      })
      |> match.rank(params.limit),
  ))
}

pub fn get_notice(
  db: pog.Connection,
  notice_id: String,
) -> Result(Option(Notice), pog.QueryError) {
  pog.query(
    "select notice_id, title, type, solicitation_number, agency, naics,
            set_aside, state, response_deadline, posted_date, link
     from notices where notice_id = $1",
  )
  |> pog.parameter(pog.text(notice_id))
  |> pog.returning({
    use notice_id <- decode.field(0, decode.string)
    use title <- decode.field(1, decode.string)
    use notice_type <- decode.field(2, decode.string)
    use solicitation_number <- decode.field(3, decode.optional(decode.string))
    use agency <- decode.field(4, decode.optional(decode.string))
    use naics <- decode.field(5, decode.optional(decode.string))
    use set_aside <- decode.field(6, decode.optional(decode.string))
    use state <- decode.field(7, decode.optional(decode.string))
    use response_deadline <- decode.field(8, decode.optional(decode.string))
    use posted_date <- decode.field(9, decode.optional(decode.string))
    use link <- decode.field(10, decode.optional(decode.string))
    decode.success(notices.Notice(
      notice_id:,
      title:,
      notice_type:,
      solicitation_number:,
      agency:,
      naics:,
      set_aside:,
      state:,
      response_deadline:,
      posted_date:,
      link:,
    ))
  })
  |> pog.execute(db)
  |> result.map(fn(r) { list.first(r.rows) |> option.from_result })
}

/// Posts and teams attached to a notice, for getNotice.
pub fn notice_activity(
  db: pog.Connection,
  notice_id: String,
) -> Result(#(List(String), List(String)), pog.QueryError) {
  let uris = fn(sql) {
    pog.query(sql)
    |> pog.parameter(pog.text(notice_id))
    |> pog.returning(decode.at([0], decode.string))
    |> pog.execute(db)
    |> result.map(fn(r) { r.rows })
  }
  use posts <- result.try(uris(
    "select l.uri from looking_for l join accounts a on a.did = l.did
     where a.active and l.notice_id = $1 order by l.created_at desc",
  ))
  use teams <- result.try(uris(
    "select t.uri from teams t join accounts a on a.did = t.did
     where a.active and t.notice_id = $1 order by t.created_at desc",
  ))
  Ok(#(posts, teams))
}

/// Every active member's posts, plus profiles of members who haven't posted.
/// Fine at POC scale; prefilter by NAICS/notice in SQL when this grows.
fn load_members(db: pog.Connection) -> Result(List(Member), pog.QueryError) {
  pog.query(
    "select l.did, coalesce(p.name, l.did), l.uri, l.offering, l.notice_id,
            l.naics, l.states, coalesce(p.certifications, '{}'),
            coalesce(p.first_contract, false),
            l.summary || ' ' || coalesce(p.capabilities, ''), l.expires_at
     from looking_for l
     join accounts a on a.did = l.did and a.active
     left join profiles p on p.did = l.did
     union all
     select p.did, p.name, null, null, null, p.naics, p.states,
            p.certifications, p.first_contract, coalesce(p.capabilities, ''),
            null
     from profiles p
     join accounts a on a.did = p.did and a.active
     where not exists (select 1 from looking_for l where l.did = p.did)",
  )
  |> pog.returning({
    use did <- decode.field(0, decode.string)
    use name <- decode.field(1, decode.string)
    use post <- decode.field(2, decode.optional(decode.string))
    use offering <- decode.field(3, decode.optional(decode.string))
    use notice_id <- decode.field(4, decode.optional(decode.string))
    use naics <- decode.field(5, decode.list(decode.string))
    use states <- decode.field(6, decode.list(decode.string))
    use certifications <- decode.field(7, decode.list(decode.string))
    use first_contract <- decode.field(8, decode.bool)
    use text <- decode.field(9, decode.string)
    use expires_at <- decode.field(10, decode.optional(decode.string))
    decode.success(Member(
      did:,
      name:,
      post:,
      offering:,
      notice_id:,
      naics:,
      states:,
      certifications:,
      first_contract:,
      text:,
      expires_at:,
    ))
  })
  |> pog.execute(db)
  |> result.map(fn(r) { r.rows })
}

/// Primes that subcontracted in the same 4-digit NAICS industry group.
fn load_primes(
  db: pog.Connection,
  naics: List(String),
) -> Result(List(Prime), pog.QueryError) {
  let groups =
    naics
    |> list.filter(fn(code) { string.length(code) >= 4 })
    |> list.map(string.slice(_, 0, 4))
    |> set.from_list
    |> set.to_list
  case groups {
    [] -> Ok([])
    _ ->
      pog.query(
        "select prime_uei, prime_name, naics, subawards, total, small_subs,
                sub_states
         from prime_naics_stats where left(naics, 4) = any($1)",
      )
      |> pog.parameter(pog.array(pog.text, groups))
      |> pog.returning({
        use uei <- decode.field(0, decode.optional(decode.string))
        use name <- decode.field(1, decode.string)
        use naics <- decode.field(2, decode.string)
        use subawards <- decode.field(3, decode.int)
        use total <- decode.field(4, decode.float)
        use small_subs <- decode.field(5, decode.int)
        use sub_states <- decode.field(6, decode.list(decode.string))
        decode.success(Prime(
          uei:,
          name:,
          naics:,
          subawards:,
          total:,
          small_subs:,
          sub_states:,
        ))
      })
      |> pog.execute(db)
      |> result.map(fn(r) { r.rows })
  }
}

fn to_match_notice(n: Notice) -> match.Notice {
  match.Notice(
    notice_id: n.notice_id,
    title: n.title,
    naics: n.naics,
    set_aside: n.set_aside,
    state: n.state,
  )
}

fn terms(q: Option(String)) -> List(String) {
  case q {
    None -> []
    Some(text) ->
      text
      |> string.lowercase
      |> string.split(" ")
      |> list.map(string.trim)
      |> list.filter(fn(t) { string.length(t) >= 3 })
  }
}

// --- JSON (shapes from lexicons/io/vindor/teaming/defs.json) ---------------

pub fn notice_json(n: Notice) -> Json {
  json.object(
    list.flatten([
      [
        #("noticeId", json.string(n.notice_id)),
        #("title", json.string(n.title)),
        #("type", json.string(n.notice_type)),
      ],
      opt("solicitationNumber", n.solicitation_number),
      opt("agency", n.agency),
      opt("naics", n.naics),
      opt("setAside", n.set_aside),
      opt("state", n.state),
      opt("responseDeadline", n.response_deadline),
      opt("link", n.link),
    ]),
  )
}

pub fn member_json(s: Scored(Member)) -> Json {
  let m = s.candidate
  json.object(
    list.flatten([
      [
        #("kind", json.string("member")),
        #("did", json.string(m.did)),
        #("name", json.string(m.name)),
      ],
      opt("post", m.post),
      [
        #("score", json.int(s.score)),
        #("reasons", json.array(s.reasons, json.string)),
      ],
    ]),
  )
}

pub fn prime_json(s: Scored(Prime)) -> Json {
  let p = s.candidate
  json.object(
    list.flatten([
      [#("kind", json.string("prime"))],
      opt("uei", p.uei),
      [
        #("name", json.string(p.name)),
        #("score", json.int(s.score)),
        #("reasons", json.array(s.reasons, json.string)),
      ],
    ]),
  )
}

fn opt(key: String, value: Option(String)) -> List(#(String, Json)) {
  case value {
    Some(v) -> [#(key, json.string(v))]
    None -> []
  }
}
