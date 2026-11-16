//// View: SAM.gov notices. A pure fold from `gov.opportunity.v1` envelopes.
//// Later snapshots of the same NoticeId simply overwrite earlier ones.

import gleam/dynamic/decode
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import vindor/envelope.{type Envelope}
import vindor/setaside
import vindor/signals.{type Signals}
import vindor/views/who_subs

pub type Notice {
  Notice(
    notice_id: String,
    title: String,
    notice_type: String,
    solicitation_number: Option(String),
    agency: Option(String),
    office: Option(String),
    naics: Option(String),
    /// Product/service code (SAM's `ClassificationCode`).
    psc: Option(String),
    set_aside: Option(String),
    /// Place of performance.
    state: Option(String),
    city: Option(String),
    response_deadline: Option(String),
    posted_date: Option(String),
    link: Option(String),
    description: Option(String),
    /// Set on award notices that name a winner and an amount.
    award: Option(Award),
    /// Wording found in the title and description.
    signals: Signals,
  )
}

pub type Award {
  Award(
    amount: Float,
    awardee: String,
    date: Option(String),
    number: Option(String),
  )
}

pub type Op {
  UpsertNotice(Notice)
  /// The notice left SAM's active extract. It is kept (award notices are
  /// the price history) but no longer offered as something to bid on.
  RetireNotice(notice_id: String)
  Skip(reason: String)
}

pub fn fold(env: Envelope) -> Op {
  case env.source, env.kind {
    "sam", "opportunity" ->
      case decode.run(env.payload, decoder()) {
        Ok(notice) -> UpsertNotice(notice)
        Error(_) -> Skip("undecodable notice")
      }
    "sam", "opportunity_gone" ->
      case decode.run(env.payload, decode.at(["NoticeId"], decode.string)) {
        Ok(notice_id) -> RetireNotice(notice_id)
        Error(_) -> Skip("undecodable removal")
      }
    _, _ -> Skip("not a notice")
  }
}

fn decoder() -> decode.Decoder(Notice) {
  use notice_id <- decode.field("NoticeId", decode.string)
  use title <- decode.field("Title", decode.string)
  use notice_type <- decode.field("Type", decode.string)
  use solicitation_number <- opt("Sol#")
  use agency <- opt("Department/Ind.Agency")
  use office <- opt("Office")
  use naics <- opt("NaicsCode")
  use psc <- opt("ClassificationCode")
  use set_aside_raw <- opt("SetASideCode")
  use state <- opt("PopState")
  use city <- opt("PopCity")
  use response_deadline <- opt("ResponseDeadLine")
  use posted_date <- opt("PostedDate")
  use link <- opt("Link")
  use description <- opt("Description")
  use award_amount <- opt("Award$")
  use awardee <- opt("Awardee")
  use award_date <- opt("AwardDate")
  use award_number <- opt("AwardNumber")
  decode.success(Notice(
    notice_id:,
    title:,
    notice_type:,
    solicitation_number:,
    agency:,
    office:,
    naics:,
    psc:,
    set_aside: option.then(set_aside_raw, setaside.normalize),
    state:,
    city:,
    response_deadline:,
    posted_date:,
    link:,
    description:,
    award: award(award_amount, awardee, award_date, award_number),
    signals: signals.detect(title <> " " <> option.unwrap(description, "")),
  ))
}

/// An award needs a positive amount and a named winner; anything less is a
/// notice that an award happened, with nothing to learn a price from.
fn award(
  amount: Option(String),
  awardee: Option(String),
  date: Option(String),
  number: Option(String),
) -> Option(Award) {
  let parsed = {
    use raw <- result.try(option.to_result(amount, Nil))
    use amount <- result.try(who_subs.parse_amount(raw))
    use awardee <- result.try(option.to_result(awardee, Nil))
    case amount >. 0.0, string.trim(awardee) {
      True, name if name != "" ->
        Ok(Award(amount:, awardee: name, date:, number:))
      _, _ -> Error(Nil)
    }
  }
  option.from_result(parsed)
}

fn opt(
  name: String,
  next: fn(Option(String)) -> decode.Decoder(a),
) -> decode.Decoder(a) {
  decode.optional_field(name, None, decode.map(decode.string, Some), next)
}
