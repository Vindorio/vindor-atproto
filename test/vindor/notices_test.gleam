import gleam/dict
import gleam/option.{None, Some}
import vindor/envelope
import vindor/ingest/sam_opportunities
import vindor/ingest/state
import vindor/views/notices

const now = "2026-11-15T00:00:00Z"

fn row(extra: List(#(String, String))) -> dict.Dict(String, String) {
  dict.from_list([
    #("NoticeId", "abc123"),
    #("Title", "Janitorial Services"),
    #("Type", "Combined Synopsis/Solicitation"),
    #("SetASideCode", "SBA"),
    #("NaicsCode", "561720"),
    #("PopState", "CO"),
    #("PrimaryContactEmail", "officer@example.gov"),
    ..extra
  ])
}

fn fold(extra: List(#(String, String))) -> notices.Op {
  let assert Ok(#(_, raw)) =
    sam_opportunities.row_to_envelope(row(extra), observed_at: now)
  let assert Ok(env) = envelope.parse(raw)
  notices.fold(env)
}

pub fn a_notice_row_round_trips_through_the_log_test() {
  let assert notices.UpsertNotice(n) =
    fold([
      #(
        "Description",
        "Award will be made to the lowest price technically acceptable offer.",
      ),
    ])
  assert n.notice_id == "abc123"
  assert n.set_aside == Some("SBA")
  assert n.naics == Some("561720")
  assert n.award == None
  assert n.signals.lowest_price
  assert !n.signals.past_performance
}

pub fn an_award_needs_a_winner_and_a_positive_amount_test() {
  let assert notices.UpsertNotice(won) =
    fold([
      #("Type", "Award Notice"),
      #("Award$", "91278.00"),
      #("Awardee", "LESMEISTER GRAVEL, INC "),
      #("AwardDate", "2026-11-13"),
    ])
  let assert Some(award) = won.award
  assert award.amount == 91_278.0
  assert award.awardee == "LESMEISTER GRAVEL, INC"
  assert award.date == Some("2026-11-13")

  let assert notices.UpsertNotice(no_winner) = fold([#("Award$", "5000")])
  assert no_winner.award == None
  let assert notices.UpsertNotice(no_amount) =
    fold([#("Award$", "0"), #("Awardee", "ACME LLC")])
  assert no_amount.award == None
}

pub fn a_notice_that_left_the_extract_is_retired_test() {
  let #(key, raw) =
    sam_opportunities.gone_envelope(id: "sam-notice:abc123", observed_at: now)
  // Same key as the notice, so it is ordered after it on the same partition.
  let assert Ok(#(notice_key, _)) =
    sam_opportunities.row_to_envelope(row([]), observed_at: now)
  assert key == notice_key
  let assert Ok(env) = envelope.parse(raw)
  assert notices.fold(env) == notices.RetireNotice("abc123")
}

pub fn an_unchanged_row_hashes_the_same_whenever_it_is_seen_test() {
  let stable = fn(extra) {
    let assert Ok(#(_, raw)) =
      sam_opportunities.row_to_envelope(row(extra), observed_at: "")
    state.hash(raw)
  }
  assert stable([]) == stable([])
  assert stable([])
    != stable([#("ResponseDeadLine", "2026-12-01T17:00:00-07:00")])
  // Contact columns are dropped before the log, so they don't count as change.
  assert stable([]) == stable([#("PrimaryContactPhone", "555-0100")])
}
