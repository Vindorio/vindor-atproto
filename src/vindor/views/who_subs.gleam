//// View: who subs for whom.
////
//// A pure fold from `gov.subaward.v1` envelopes to SQL operations. Keeping
//// it pure (no I/O) means the same function drives live consumption, full
//// replays from offset 0, and the unit tests.

import gleam/dynamic/decode
import gleam/float
import gleam/int
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import vindor/envelope.{type Envelope}

pub type Party {
  Party(uei: Option(String), name: String)
}

pub type Edge {
  Edge(
    /// Envelope id: stable key for upserts, so replays are idempotent.
    id: String,
    prime: Party,
    sub: Party,
    prime_award_key: String,
    amount: Float,
    action_date: Option(String),
    fiscal_year: Option(Int),
    naics: Option(String),
    awarding_agency: Option(String),
    sub_state: Option(String),
    sub_business_types: Option(String),
    /// Why this row looks wrong, if it does. Suspect rows are kept but
    /// excluded from totals by default.
    suspect: Option(String),
  )
}

pub type Op {
  UpsertEdge(Edge)
  Skip(reason: String)
}

/// Fold one envelope into one operation.
pub fn fold(env: Envelope) -> Op {
  case env.source, env.kind {
    "usaspending", "subaward" ->
      case decode.run(env.payload, payload_decoder(env.id)) {
        Ok(edge) -> UpsertEdge(Edge(..edge, suspect: suspicion(edge)))
        Error(_) -> Skip("undecodable subaward payload")
      }
    _, _ -> Skip("not a subaward")
  }
}

fn payload_decoder(id: String) -> decode.Decoder(Edge) {
  use prime_uei <- opt("prime_awardee_uei")
  use prime_name <- decode.field("prime_awardee_name", decode.string)
  use sub_uei <- opt("subawardee_uei")
  use sub_name <- decode.field("subawardee_name", decode.string)
  use prime_award_key <- decode.field("prime_award_unique_key", decode.string)
  use amount_raw <- decode.field("subaward_amount", decode.string)
  use action_date <- opt("subaward_action_date")
  use fy_raw <- opt("subaward_action_date_fiscal_year")
  use naics <- opt("prime_award_naics_code")
  use awarding_agency <- opt("prime_award_awarding_agency_name")
  use sub_state <- opt("subawardee_state_code")
  use sub_business_types <- opt("subawardee_business_types")
  use subaward_number <- opt("subaward_number")
  use prime_amount_raw <- opt("prime_award_amount")
  case parse_amount(amount_raw) {
    Error(_) -> decode.failure(placeholder(), "numeric subaward_amount")
    Ok(amount) -> {
      let edge =
        Edge(
          id:,
          prime: Party(uei: prime_uei, name: prime_name),
          sub: Party(uei: sub_uei, name: sub_name),
          prime_award_key:,
          amount:,
          action_date:,
          fiscal_year: option.then(fy_raw, fn(s) {
            option.from_result(int.parse(s))
          }),
          naics:,
          awarding_agency:,
          sub_state:,
          sub_business_types:,
          suspect: None,
        )
      decode.success(
        // Some checks need raw columns we don't keep on the edge, so they
        // run here while those columns are still in scope.
        Edge(
          ..edge,
          suspect: early_suspicion(edge, subaward_number, prime_amount_raw),
        ),
      )
    }
  }
}

/// Data-quality checks that need raw columns not kept on the edge.
fn early_suspicion(
  edge: Edge,
  subaward_number: Option(String),
  prime_amount_raw: Option(String),
) -> Option(String) {
  let amount_is_id = case subaward_number {
    Some(number) ->
      case int.parse(string.trim(number)) {
        Ok(n) -> int.to_float(n) == edge.amount
        Error(_) -> False
      }
    None -> False
  }
  let exceeds_prime = case
    option.then(prime_amount_raw, fn(s) { option.from_result(parse_amount(s)) })
  {
    Some(prime_amount) -> prime_amount >. 0.0 && edge.amount >. prime_amount
    None -> False
  }
  case amount_is_id, exceeds_prime {
    True, _ -> Some("amount equals subaward number")
    _, True -> Some("subaward exceeds prime award amount")
    _, _ -> None
  }
}

/// Checks that only need the edge itself. Earlier findings win.
fn suspicion(edge: Edge) -> Option(String) {
  case edge.suspect {
    Some(_) -> edge.suspect
    None ->
      case edge.amount <=. 0.0 {
        True -> Some("non-positive amount")
        False -> None
      }
  }
}

/// USAspending amounts are plain decimals like "48678734.0" or "12000".
pub fn parse_amount(raw: String) -> Result(Float, Nil) {
  let raw = string.trim(raw)
  case float.parse(raw) {
    Ok(f) -> Ok(f)
    Error(_) -> int.parse(raw) |> result.map(int.to_float)
  }
}

fn opt(
  name: String,
  next: fn(Option(String)) -> decode.Decoder(a),
) -> decode.Decoder(a) {
  decode.optional_field(name, None, decode.map(decode.string, Some), next)
}

fn placeholder() -> Edge {
  Edge(
    id: "",
    prime: Party(None, ""),
    sub: Party(None, ""),
    prime_award_key: "",
    amount: 0.0,
    action_date: None,
    fiscal_year: None,
    naics: None,
    awarding_agency: None,
    sub_state: None,
    sub_business_types: None,
    suspect: None,
  )
}
