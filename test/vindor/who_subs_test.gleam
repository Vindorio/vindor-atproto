import gleam/list
import gleam/option.{None, Some}
import gleam/string
import vindor/envelope
import vindor/ingest/usaspending
import vindor/views/who_subs.{Skip, UpsertEdge}

const header = "prime_award_unique_key,prime_award_amount,prime_awardee_uei,prime_awardee_name,prime_award_naics_code,prime_award_awarding_agency_name,subaward_sam_report_id,subaward_number,subaward_amount,subaward_action_date,subaward_action_date_fiscal_year,subawardee_uei,subawardee_name,subawardee_state_code,subawardee_highly_compensated_officer_1_name"

fn ops(rows: List(String)) -> List(who_subs.Op) {
  let assert Ok(dicts) =
    usaspending.parse_csv(
      header <> "\n" <> list.fold(rows, "", fn(acc, r) { acc <> r <> "\n" }),
    )
  list.map(dicts, fn(row) {
    let assert Ok(#(_key, raw)) =
      usaspending.row_to_envelope(row, observed_at: "2026-11-14T00:00:00Z")
    let assert Ok(env) = envelope.parse(raw)
    who_subs.fold(env)
  })
}

pub fn normal_row_becomes_edge_test() {
  let assert [UpsertEdge(edge)] =
    ops([
      "CONT_AWD_X,5000000,PRIMEUEI0001,\"BIG PRIME, INC.\",541512,Department of Defense,R1,PO-1,120000.50,2025-05-01,2025,SUBUEI000001,Small Sub LLC,VA,Jane Doe",
    ])
  assert edge.id == "sam-report:R1"
  assert edge.prime.name == "BIG PRIME, INC."
  assert edge.sub.uei == Some("SUBUEI000001")
  assert edge.amount == 120_000.5
  assert edge.fiscal_year == Some(2025)
  assert edge.naics == Some("541512")
  assert edge.suspect == None
}

/// Real FY25 data has a Booz Allen "subaward" whose amount equals its own
/// subaward number (1000101465). Keep it, but flag it.
pub fn amount_equal_to_subaward_number_is_suspect_test() {
  let assert [UpsertEdge(edge)] =
    ops([
      "CONT_AWD_Y,,PRIMEUEI0002,ELECTRIC BOAT,336611,Department of Defense,R2,1000101465,1000101465.0,2025-05-08,2025,JCBMLGPE6Z71,BOOZ ALLEN HAMILTON INC,VA,",
    ])
  assert edge.suspect == Some("amount equals subaward number")
}

pub fn subaward_larger_than_prime_is_suspect_test() {
  let assert [UpsertEdge(edge)] =
    ops([
      "CONT_AWD_Z,1000,PRIMEUEI0003,P,541512,GSA,R3,S-9,5000,2025-01-01,2025,SUBUEI000003,S,MD,",
    ])
  assert edge.suspect == Some("subaward exceeds prime award amount")
}

pub fn non_numeric_amount_is_skipped_test() {
  let assert [Skip(_)] =
    ops([
      "CONT_AWD_Q,1000,PRIMEUEI0004,P,541512,GSA,R4,S-1,lots,2025-01-01,2025,SUBUEI000004,S,MD,",
    ])
}

pub fn personal_columns_never_enter_the_log_test() {
  let assert Ok([row]) =
    usaspending.parse_csv(
      header
      <> "\nCONT_AWD_X,1,P,P,1,A,R9,S,1,2025-01-01,2025,S,S,VA,Jane Doe\n",
    )
  let assert Ok(#(_, raw)) = usaspending.row_to_envelope(row, observed_at: "t")
  assert !string.contains(raw, "Jane Doe")
}

pub fn row_without_any_id_is_rejected_test() {
  let assert Ok([row]) =
    usaspending.parse_csv("subaward_amount,subawardee_name\n10,S\n")
  let assert Error(usaspending.MissingId) =
    usaspending.row_to_envelope(row, observed_at: "t")
}
