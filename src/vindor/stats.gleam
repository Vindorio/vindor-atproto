//// Which posts bring members. Links we post carry `?from=reddit` or
//// `?from=bluesky`; the first tag a visitor arrives with is kept in a
//// cookie and recorded when they first sign in.
////
//// Like sign-in sessions, these two tables are not views: they record what
//// happened on this site and can't be rebuilt from the log.

import gleam/dynamic/decode
import gleam/list
import gleam/string
import pog
import vindor/db

pub const cookie = "vindor_from"

/// Recorded for a member who arrived without a tagged link.
pub const direct = "direct"

pub const schema = [
  "create table if not exists landings (
    day date not null, source text not null, hits int not null,
    primary key (day, source))",
  "create table if not exists signups (
    did text primary key, source text not null,
    signed_up_at timestamptz not null default now())",
]

pub fn migrate(pg: pog.Connection) -> Result(Nil, pog.QueryError) {
  list.try_each(schema, fn(sql) { db.exec(pg, sql, []) })
}

/// A source tag is a short lowercase word. Anything else is ignored, so a
/// crafted link can't put arbitrary text into the report.
pub fn clean(raw: String) -> Result(String, Nil) {
  let tag = string.lowercase(string.trim(raw))
  let allowed = "abcdefghijklmnopqrstuvwxyz0123456789-"
  let length = string.length(tag)
  case
    length >= 1
    && length <= 24
    && list.all(string.to_graphemes(tag), string.contains(allowed, _))
  {
    True -> Ok(tag)
    False -> Error(Nil)
  }
}

/// Someone arrived on a tagged link.
pub fn record_landing(
  pg: pog.Connection,
  source: String,
) -> Result(Nil, pog.QueryError) {
  db.exec(
    pg,
    "insert into landings (day, source, hits) values (current_date, $1, 1)
     on conflict (day, source) do update set hits = landings.hits + 1",
    [pog.text(source)],
  )
}

/// A member signed in. Only their first sign-in counts.
pub fn record_signup(
  pg: pog.Connection,
  did: String,
  source: String,
) -> Result(Nil, pog.QueryError) {
  db.exec(
    pg,
    "insert into signups (did, source) values ($1, $2)
     on conflict (did) do nothing",
    [pog.text(did), pog.text(source)],
  )
}

pub type Row {
  Row(
    source: String,
    /// Arrivals on a tagged link.
    landings: Int,
    /// Members whose first sign-in came from this source.
    members: Int,
    /// "I'm going for this" posts those members have up now.
    posts: Int,
  )
}

pub fn report(pg: pog.Connection) -> Result(List(Row), pog.QueryError) {
  let decoder = {
    use source <- decode.field(0, decode.string)
    use landings <- decode.field(1, decode.int)
    use members <- decode.field(2, decode.int)
    use posts <- decode.field(3, decode.int)
    decode.success(Row(source:, landings:, members:, posts:))
  }
  pog.query(
    "select coalesce(l.source, s.source), coalesce(l.hits, 0),
            coalesce(s.members, 0), coalesce(s.posts, 0)
     from (select source, sum(hits)::int as hits from landings group by 1) l
     full join (
       select s.source, count(distinct s.did)::int as members,
              count(p.uri)::int as posts
       from signups s left join looking_for p on p.did = s.did
       group by 1) s on s.source = l.source
     order by 3 desc, 2 desc, 1",
  )
  |> pog.returning(decoder)
  |> pog.execute(pg)
  |> result_rows
}

fn result_rows(
  returned: Result(pog.Returned(a), pog.QueryError),
) -> Result(List(a), pog.QueryError) {
  case returned {
    Ok(returned) -> Ok(returned.rows)
    Error(error) -> Error(error)
  }
}
