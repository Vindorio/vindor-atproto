//// Postgres: the serving layer. Every table here is derived from the Kafka
//// log and can be dropped and rebuilt by replaying from offset 0
//// (`gleam run -- rebuild`). Nothing here is a source of truth.
////
//// Four things live in Postgres without being views, each in its own
//// module: sign-in sessions (`vindor/auth/sessions`), static reference data
//// (`vindor/reference`), ingester bookkeeping (`vindor/ingest/state`) and
//// where members came from (`vindor/stats`).

import envoy
import gleam/erlang/process
import gleam/list
import gleam/option.{Some}
import gleam/result
import pog

pub fn connect() -> Result(pog.Connection, String) {
  start(config())
}

fn config() -> pog.Config {
  let name = process.new_name("vindor_db")
  // Defaults match docker-compose.yml; a deployment overrides them.
  pog.default_config(name)
  |> pog.host(envoy.get("VINDOR_PG_HOST") |> result.unwrap("localhost"))
  |> pog.port(5432)
  |> pog.database("vindor")
  |> pog.user("vindor")
  |> pog.password(Some(
    envoy.get("VINDOR_PG_PASSWORD") |> result.unwrap("vindor"),
  ))
  |> pog.pool_size(5)
}

fn start(config: pog.Config) -> Result(pog.Connection, String) {
  pog.start(config)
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

const offsets_schema = [
  "create table if not exists view_offsets (
    view text not null, topic text not null, partition int not null,
    next_offset bigint not null,
    primary key (view, topic, partition))",
]

// --- notices (gov.opportunity.v1) ---
const notices_schema = [
  "create table if not exists notices (
    notice_id text primary key, title text not null, type text not null,
    solicitation_number text, agency text, naics text, set_aside text,
    state text, response_deadline text, posted_date text, link text)",
  "create index if not exists notices_naics on notices (naics)",
  "alter table notices
    add column if not exists office text,
    add column if not exists psc text,
    add column if not exists city text,
    add column if not exists description text,
    add column if not exists award_amount double precision,
    add column if not exists awardee text,
    add column if not exists award_date text,
    add column if not exists award_number text,
    add column if not exists text_length int not null default 0,
    add column if not exists past_performance boolean not null default false,
    add column if not exists lowest_price boolean not null default false,
    add column if not exists simplified boolean not null default false,
    add column if not exists site_visit boolean not null default false,
    add column if not exists brand_name boolean not null default false,
    add column if not exists sole_source boolean not null default false,
    add column if not exists active boolean not null default true,
    add column if not exists title_tsv tsvector
      generated always as (to_tsvector('english', title)) stored",
  "create index if not exists notices_title_tsv on notices using gin (title_tsv)",
  "create index if not exists notices_type on notices (type)",
]

/// Views over `notices`. Postgres binds a view to the table itself, not its
/// name, so these are recreated whenever the table is swapped.
const notices_views = [
  // Published awards that are usable as price comparables: one named winner,
  // a plausible amount and a plausible date. The bounds match `vindor/price`.
  "create or replace view award_history as
    select notice_id, title, solicitation_number, agency, office, naics,
           state, awardee, award_amount as amount, award_date, link
    from notices
    where type = 'Award Notice' and naics is not null
      and awardee is not null and awardee !~* '^multiple'
      and award_amount between 1000 and 1e9
      and award_date ~ '^20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]'",
]

const other_schema = [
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
  [offsets_schema, notices_schema, notices_views, other_schema]
  |> list.flatten
  |> list.try_each(fn(sql) { exec(db, sql, []) })
}

// --- rebuilding notices without taking pages down ------------------------------
//
// Truncating `notices` and replaying the log leaves contract pages 404ing
// for the ten minutes the replay takes, and a search engine that sees that
// drops them. Instead the replay folds into a copy in a separate schema,
// then one transaction swaps the copy in. Readers wait for the swap's lock
// for a moment and never see an empty table.

/// Where a rebuild is folded before it is swapped in.
const shadow_schema = "rebuild"

/// A pool whose unqualified table names resolve to the rebuild copy first:
/// the store and the consumer write `notices` and `view_offsets` there
/// without knowing it.
pub fn connect_shadow() -> Result(pog.Connection, String) {
  config()
  |> pog.pool_size(2)
  |> pog.connection_parameter("search_path", shadow_schema <> ", public")
  |> start
}

/// Start an empty rebuild copy of `notices`, with offsets starting from 0.
/// Any earlier unfinished copy is thrown away.
pub fn start_shadow(
  db: pog.Connection,
  shadow: pog.Connection,
) -> Result(Nil, pog.QueryError) {
  use _ <- result.try(
    exec(db, "drop schema if exists " <> shadow_schema <> " cascade", []),
  )
  use _ <- result.try(exec(db, "create schema " <> shadow_schema, []))
  list.flatten([offsets_schema, notices_schema])
  |> list.try_each(fn(sql) { exec(shadow, sql, []) })
}

/// Swap the rebuilt copy in for `notices`, with its offsets, in one
/// transaction.
pub fn swap_shadow(db: pog.Connection) -> Result(Nil, pog.QueryError) {
  pog.transaction(db, fn(tx) {
    let run = fn(sql) { exec(tx, sql, []) }
    use _ <- result.try(run("drop view if exists award_history"))
    use _ <- result.try(run("drop table public.notices"))
    use _ <- result.try(run(
      "alter table " <> shadow_schema <> ".notices set schema public",
    ))
    use _ <- result.try(run(
      "delete from public.view_offsets where view = 'notices'",
    ))
    use _ <- result.try(run(
      "insert into public.view_offsets select * from "
      <> shadow_schema
      <> ".view_offsets where view = 'notices'",
    ))
    use _ <- result.try(list.try_each(notices_views, run))
    run("drop schema " <> shadow_schema <> " cascade")
  })
  |> result.map_error(fn(e) {
    case e {
      pog.TransactionRolledBack(q) | pog.TransactionQueryError(q) -> q
    }
  })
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
