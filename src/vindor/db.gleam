//// Postgres: the serving layer. Every table here is derived from the Kafka
//// log and can be dropped and rebuilt by replaying from offset 0
//// (`gleam run -- rebuild`). Nothing in Postgres is a source of truth.

import gleam/erlang/process
import gleam/list
import gleam/option.{Some}
import gleam/result
import pog

pub fn connect() -> Result(pog.Connection, String) {
  let name = process.new_name("vindor_db")
  pog.default_config(name)
  |> pog.host("localhost")
  |> pog.port(5432)
  |> pog.database("vindor")
  |> pog.user("vindor")
  |> pog.password(Some("vindor"))
  |> pog.pool_size(5)
  |> pog.start
  |> result.map(fn(started) { started.data })
  |> result.map_error(fn(_) { "could not start Postgres pool" })
}

/// Tables owned by each view, so a view can be rebuilt on its own.
pub fn view_tables(view: String) -> List(String) {
  case view {
    "notices" -> ["notices"]
    "subs" -> ["sub_edges"]
    "teaming" -> [
      "accounts", "profiles", "looking_for", "interests", "teams",
      "team_members", "memberships",
    ]
    _ -> []
  }
}

pub const views = ["notices", "subs", "teaming"]

const schema = [
  "create table if not exists view_offsets (
    view text not null, topic text not null, partition int not null,
    next_offset bigint not null,
    primary key (view, topic, partition))",
  // --- notices (gov.opportunity.v1) ---
  "create table if not exists notices (
    notice_id text primary key, title text not null, type text not null,
    solicitation_number text, agency text, naics text, set_aside text,
    state text, response_deadline text, posted_date text, link text)",
  "create index if not exists notices_naics on notices (naics)",
  // --- subaward edges (gov.subaward.v1) ---
  "create table if not exists sub_edges (
    id text primary key, prime_uei text, prime_name text not null,
    sub_uei text, sub_name text not null, prime_award_key text not null,
    amount double precision not null, naics text, sub_state text,
    sub_small boolean not null, fiscal_year int, suspect text)",
  "create index if not exists sub_edges_naics on sub_edges (naics)",
  // Per prime x NAICS rollup the matcher ranks. Suspect rows are excluded.
  "create or replace view prime_naics_stats as
    select prime_uei, max(prime_name) as prime_name, naics,
           count(*)::int as subawards, sum(amount) as total,
           count(distinct sub_uei) filter (where sub_small)::int as small_subs,
           coalesce(array_agg(distinct sub_state)
             filter (where sub_state is not null), '{}') as sub_states
    from sub_edges where suspect is null and naics is not null
    group by prime_uei, naics",
  // --- teaming records (at.record.v1) ---
  "create table if not exists accounts (
    did text primary key, handle text, active boolean not null default true)",
  "create table if not exists profiles (
    did text primary key, uri text not null, cid text not null,
    name text not null, capabilities text,
    naics text[] not null, certifications text[] not null,
    states text[] not null, uei text, cage text,
    first_contract boolean not null, created_at text not null)",
  "create table if not exists looking_for (
    uri text primary key, did text not null, cid text not null,
    offering text not null, seeking text not null, notice_id text,
    summary text not null, naics text[] not null, states text[] not null,
    expires_at text, created_at text not null)",
  "create index if not exists looking_for_notice on looking_for (notice_id)",
  "create table if not exists interests (
    uri text primary key, did text not null, cid text not null,
    subject text not null, offering text not null, note text,
    created_at text not null)",
  "create index if not exists interests_subject on interests (subject)",
  "create table if not exists teams (
    uri text primary key, did text not null, cid text not null,
    name text not null, notice_id text, lead_role text, status text not null,
    created_at text not null)",
  // The lead's side of each membership; replaced whenever the team changes.
  "create table if not exists team_members (
    team_uri text not null, did text not null, role text not null,
    primary key (team_uri, did))",
  // The member's side.
  "create table if not exists memberships (
    uri text primary key, did text not null, cid text not null,
    team_uri text not null, created_at text not null)",
  // A member is confirmed only when both sides exist.
  "create or replace view confirmed_team_members as
    select tm.team_uri, tm.did, tm.role, m.uri as membership_uri
    from team_members tm
    join memberships m on m.team_uri = tm.team_uri and m.did = tm.did",
]

pub fn migrate(db: pog.Connection) -> Result(Nil, pog.QueryError) {
  list.try_each(schema, fn(sql) { exec(db, sql, []) })
}

/// Empty a view's tables and forget its offsets: the next consume replays
/// its topic from offset 0.
pub fn reset_view(
  db: pog.Connection,
  view: String,
) -> Result(Nil, pog.QueryError) {
  use _ <- result.try(
    list.try_each(view_tables(view), fn(table) {
      exec(db, "truncate " <> table, [])
    }),
  )
  exec(db, "delete from view_offsets where view = $1", [pog.text(view)])
}

pub fn exec(
  db: pog.Connection,
  sql: String,
  params: List(pog.Value),
) -> Result(Nil, pog.QueryError) {
  list.fold(params, pog.query(sql), pog.parameter)
  |> pog.execute(db)
  |> result.replace(Nil)
}
