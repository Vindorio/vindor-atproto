//// View: SAM.gov notices. A pure fold from `gov.opportunity.v1` envelopes.
//// Later snapshots of the same NoticeId simply overwrite earlier ones.

import gleam/dynamic/decode
import gleam/option.{type Option, None, Some}
import vindor/envelope.{type Envelope}
import vindor/setaside

pub type Notice {
  Notice(
    notice_id: String,
    title: String,
    notice_type: String,
    solicitation_number: Option(String),
    agency: Option(String),
    naics: Option(String),
    set_aside: Option(String),
    state: Option(String),
    response_deadline: Option(String),
    posted_date: Option(String),
    link: Option(String),
  )
}

pub type Op {
  UpsertNotice(Notice)
  Skip(reason: String)
}

pub fn fold(env: Envelope) -> Op {
  case env.source, env.kind {
    "sam", "opportunity" ->
      case decode.run(env.payload, decoder()) {
        Ok(notice) -> UpsertNotice(notice)
        Error(_) -> Skip("undecodable notice")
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
  use naics <- opt("NaicsCode")
  use set_aside_raw <- opt("SetASideCode")
  use state <- opt("PopState")
  use response_deadline <- opt("ResponseDeadLine")
  use posted_date <- opt("PostedDate")
  use link <- opt("Link")
  decode.success(Notice(
    notice_id:,
    title:,
    notice_type:,
    solicitation_number:,
    agency:,
    naics:,
    set_aside: option.then(set_aside_raw, setaside.normalize),
    state:,
    response_deadline:,
    posted_date:,
    link:,
  ))
}

fn opt(
  name: String,
  next: fn(Option(String)) -> decode.Decoder(a),
) -> decode.Decoder(a) {
  decode.optional_field(name, None, decode.map(decode.string, Some), next)
}
