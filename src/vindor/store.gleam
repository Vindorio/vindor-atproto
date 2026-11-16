//// Apply view operations to Postgres. Every write is an upsert or delete
//// keyed by the source id (notice id, subaward id, at-uri), so replaying the
//// same events is harmless.

import gleam/dynamic/decode
import gleam/list
import gleam/option.{type Option}
import gleam/result
import gleam/string
import pog
import vindor/db
import vindor/envelope.{type Envelope}
import vindor/jetstream
import vindor/teaming
import vindor/views/notices
import vindor/views/teaming_board
import vindor/views/who_subs

pub fn apply_notice(
  tx: pog.Connection,
  env: Envelope,
) -> Result(Nil, pog.QueryError) {
  case notices.fold(env) {
    notices.Skip(_) -> Ok(Nil)
    notices.RetireNotice(notice_id) ->
      db.exec(tx, "update notices set active = false where notice_id = $1", [
        pog.text(notice_id),
      ])
    notices.UpsertNotice(n) ->
      db.exec(
        tx,
        "insert into notices (notice_id, title, type, solicitation_number,
           agency, office, naics, psc, set_aside, state, city,
           response_deadline, posted_date, link, description, award_amount,
           awardee, award_date, award_number, text_length, past_performance,
           lowest_price, simplified, site_visit, brand_name, sole_source)
         values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14,
           $15, $16, $17, $18, $19, $20, $21, $22, $23, $24, $25, $26)
         on conflict (notice_id) do update set
           title = excluded.title, type = excluded.type,
           solicitation_number = excluded.solicitation_number,
           agency = excluded.agency, office = excluded.office,
           naics = excluded.naics, psc = excluded.psc,
           set_aside = excluded.set_aside, state = excluded.state,
           city = excluded.city,
           response_deadline = excluded.response_deadline,
           posted_date = excluded.posted_date, link = excluded.link,
           description = excluded.description,
           award_amount = excluded.award_amount, awardee = excluded.awardee,
           award_date = excluded.award_date,
           award_number = excluded.award_number,
           text_length = excluded.text_length,
           past_performance = excluded.past_performance,
           lowest_price = excluded.lowest_price,
           simplified = excluded.simplified,
           site_visit = excluded.site_visit, brand_name = excluded.brand_name,
           sole_source = excluded.sole_source, active = true",
        [
          pog.text(n.notice_id),
          pog.text(n.title),
          pog.text(n.notice_type),
          opt_text(n.solicitation_number),
          opt_text(n.agency),
          opt_text(n.office),
          opt_text(n.naics),
          opt_text(n.psc),
          opt_text(n.set_aside),
          opt_text(n.state),
          opt_text(n.city),
          opt_text(n.response_deadline),
          opt_text(n.posted_date),
          opt_text(n.link),
          opt_text(n.description),
          pog.nullable(pog.float, option.map(n.award, fn(a) { a.amount })),
          opt_text(option.map(n.award, fn(a) { a.awardee })),
          opt_text(option.then(n.award, fn(a) { a.date })),
          opt_text(option.then(n.award, fn(a) { a.number })),
          pog.int(n.signals.text_length),
          pog.bool(n.signals.past_performance),
          pog.bool(n.signals.lowest_price),
          pog.bool(n.signals.simplified),
          pog.bool(n.signals.site_visit),
          pog.bool(n.signals.brand_name),
          pog.bool(n.signals.sole_source),
        ],
      )
  }
}

pub fn apply_sub(
  tx: pog.Connection,
  env: Envelope,
) -> Result(Nil, pog.QueryError) {
  case who_subs.fold(env) {
    who_subs.Skip(_) -> Ok(Nil)
    who_subs.UpsertEdge(e) ->
      db.exec(
        tx,
        "insert into sub_edges (id, prime_uei, prime_name, sub_uei, sub_name,
           prime_award_key, amount, naics, sub_state, sub_small, fiscal_year,
           suspect)
         values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
         on conflict (id) do update set
           prime_uei = excluded.prime_uei, prime_name = excluded.prime_name,
           sub_uei = excluded.sub_uei, sub_name = excluded.sub_name,
           prime_award_key = excluded.prime_award_key, amount = excluded.amount,
           naics = excluded.naics, sub_state = excluded.sub_state,
           sub_small = excluded.sub_small, fiscal_year = excluded.fiscal_year,
           suspect = excluded.suspect",
        [
          pog.text(e.id),
          opt_text(e.prime.uei),
          pog.text(e.prime.name),
          opt_text(e.sub.uei),
          pog.text(e.sub.name),
          pog.text(e.prime_award_key),
          pog.float(e.amount),
          opt_text(e.naics),
          opt_text(e.sub_state),
          pog.bool(is_small(e.sub_business_types)),
          pog.nullable(pog.int, e.fiscal_year),
          opt_text(e.suspect),
        ],
      )
  }
}

/// SAM business types are a comma-separated list such as
/// "WOMEN-OWNED SMALL BUSINESS, LIMITED LIABILITY COMPANY".
fn is_small(business_types: Option(String)) -> Bool {
  case business_types {
    option.Some(types) -> string.contains(string.uppercase(types), "SMALL")
    option.None -> False
  }
}

/// Envelopes on `at.record.v1` carry a raw Jetstream event as the payload.
pub fn apply_teaming(
  tx: pog.Connection,
  env: Envelope,
) -> Result(Nil, pog.QueryError) {
  case decode.run(env.payload, jetstream.decoder()) {
    Error(_) -> Ok(Nil)
    Ok(event) -> apply_teaming_op(tx, teaming_board.fold(event))
  }
}

fn apply_teaming_op(
  tx: pog.Connection,
  op: teaming_board.Op,
) -> Result(Nil, pog.QueryError) {
  case op {
    teaming_board.Ignore(_) -> Ok(Nil)
    teaming_board.SetAccountActive(did:, active:) ->
      db.exec(
        tx,
        "insert into accounts (did, active) values ($1, $2)
         on conflict (did) do update set active = excluded.active",
        [pog.text(did), pog.bool(active)],
      )
    teaming_board.SetHandle(did:, handle:) ->
      db.exec(
        tx,
        "insert into accounts (did, handle) values ($1, $2)
         on conflict (did) do update set handle = excluded.handle",
        [pog.text(did), pog.text(handle)],
      )
    teaming_board.UpsertProfile(uri:, did:, cid:, record: p) -> {
      use _ <- result.try(ensure_account(tx, did))
      db.exec(
        tx,
        "insert into profiles (did, uri, cid, name, capabilities, naics,
           certifications, states, uei, cage, first_contract, created_at)
         values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
         on conflict (did) do update set
           uri = excluded.uri, cid = excluded.cid, name = excluded.name,
           capabilities = excluded.capabilities, naics = excluded.naics,
           certifications = excluded.certifications, states = excluded.states,
           uei = excluded.uei, cage = excluded.cage,
           first_contract = excluded.first_contract,
           created_at = excluded.created_at",
        [
          pog.text(did),
          pog.text(uri),
          pog.text(cid),
          pog.text(p.name),
          opt_text(p.capabilities),
          texts(p.naics),
          texts(p.certifications),
          texts(p.states),
          opt_text(p.uei),
          opt_text(p.cage),
          pog.bool(option.unwrap(p.first_contract, False)),
          pog.text(p.created_at),
        ],
      )
    }
    teaming_board.UpsertLookingFor(uri:, did:, cid:, record: lf) -> {
      use _ <- result.try(ensure_account(tx, did))
      db.exec(
        tx,
        "insert into looking_for (uri, did, cid, offering, seeking, notice_id,
           summary, naics, states, expires_at, created_at)
         values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
         on conflict (uri) do update set
           cid = excluded.cid, offering = excluded.offering,
           seeking = excluded.seeking, notice_id = excluded.notice_id,
           summary = excluded.summary, naics = excluded.naics,
           states = excluded.states, expires_at = excluded.expires_at,
           created_at = excluded.created_at",
        [
          pog.text(uri),
          pog.text(did),
          pog.text(cid),
          pog.text(lf.offering),
          pog.text(lf.seeking),
          opt_text(option.map(lf.notice, fn(n) { n.notice_id })),
          pog.text(lf.summary),
          texts(lf.naics),
          texts(lf.states),
          opt_text(lf.expires_at),
          pog.text(lf.created_at),
        ],
      )
    }
    teaming_board.UpsertInterest(uri:, did:, cid:, record: i) -> {
      use _ <- result.try(ensure_account(tx, did))
      db.exec(
        tx,
        "insert into interests (uri, did, cid, subject, offering, note, created_at)
         values ($1, $2, $3, $4, $5, $6, $7)
         on conflict (uri) do update set
           cid = excluded.cid, subject = excluded.subject,
           offering = excluded.offering, note = excluded.note,
           created_at = excluded.created_at",
        [
          pog.text(uri),
          pog.text(did),
          pog.text(cid),
          pog.text(i.subject),
          pog.text(i.offering),
          opt_text(i.note),
          pog.text(i.created_at),
        ],
      )
    }
    teaming_board.UpsertTeam(uri:, did:, cid:, record: t) -> {
      use _ <- result.try(ensure_account(tx, did))
      use _ <- result.try(
        db.exec(
          tx,
          "insert into teams (uri, did, cid, name, notice_id, lead_role, status,
           created_at)
         values ($1, $2, $3, $4, $5, $6, $7, $8)
         on conflict (uri) do update set
           cid = excluded.cid, name = excluded.name,
           notice_id = excluded.notice_id, lead_role = excluded.lead_role,
           status = excluded.status, created_at = excluded.created_at",
          [
            pog.text(uri),
            pog.text(did),
            pog.text(cid),
            pog.text(t.name),
            opt_text(option.map(t.notice, fn(n) { n.notice_id })),
            opt_text(t.lead_role),
            pog.text(t.status),
            pog.text(t.created_at),
          ],
        ),
      )
      // The member list is part of the team record: replace it wholesale.
      use _ <- result.try(
        db.exec(tx, "delete from team_members where team_uri = $1", [
          pog.text(uri),
        ]),
      )
      list.try_each(t.members, fn(m: teaming.TeamMember) {
        db.exec(
          tx,
          "insert into team_members (team_uri, did, role) values ($1, $2, $3)
           on conflict (team_uri, did) do update set role = excluded.role",
          [pog.text(uri), pog.text(m.did), pog.text(m.role)],
        )
      })
    }
    teaming_board.UpsertMembership(uri:, did:, cid:, record: m) -> {
      use _ <- result.try(ensure_account(tx, did))
      db.exec(
        tx,
        "insert into memberships (uri, did, cid, team_uri, created_at)
         values ($1, $2, $3, $4, $5)
         on conflict (uri) do update set
           cid = excluded.cid, team_uri = excluded.team_uri,
           created_at = excluded.created_at",
        [
          pog.text(uri),
          pog.text(did),
          pog.text(cid),
          pog.text(m.team),
          pog.text(m.created_at),
        ],
      )
    }
    teaming_board.DeleteRecord(uri:, collection:) -> delete(tx, uri, collection)
  }
}

fn delete(
  tx: pog.Connection,
  uri: String,
  collection: String,
) -> Result(Nil, pog.QueryError) {
  let by_uri = fn(table) {
    db.exec(tx, "delete from " <> table <> " where uri = $1", [pog.text(uri)])
  }
  case collection {
    c if c == teaming.nsid_profile -> by_uri("profiles")
    c if c == teaming.nsid_looking_for -> by_uri("looking_for")
    c if c == teaming.nsid_interest -> by_uri("interests")
    c if c == teaming.nsid_membership -> by_uri("memberships")
    c if c == teaming.nsid_team -> {
      use _ <- result.try(
        db.exec(tx, "delete from team_members where team_uri = $1", [
          pog.text(uri),
        ]),
      )
      by_uri("teams")
    }
    _ -> Ok(Nil)
  }
}

fn ensure_account(
  tx: pog.Connection,
  did: String,
) -> Result(Nil, pog.QueryError) {
  db.exec(
    tx,
    "insert into accounts (did) values ($1) on conflict (did) do nothing",
    [pog.text(did)],
  )
}

fn opt_text(value: Option(String)) -> pog.Value {
  pog.nullable(pog.text, value)
}

fn texts(values: List(String)) -> pog.Value {
  pog.array(pog.text, values)
}
