//// SAM.gov Contract Opportunities → envelopes (topic `gov.opportunity.v1`).
////
//// Source: the public "datagov" extract, no API key needed:
//// `https://sam.gov/api/prod/fileextractservices/v1/api/download/Contract%20Opportunities/datagov/ContractOpportunitiesFullCSV.csv?privacy=Public`
//// It's a daily snapshot of active notices (solicitations, sources sought,
//// presolicitations, award notices, ...). It is published in Windows-1252,
//// so convert it to UTF-8 before ingesting.

import gleam/dict.{type Dict}
import gleam/json
import gleam/string
import vindor/envelope

pub type RowError {
  MissingNoticeId
}

/// Notices are keyed by SAM's NoticeId, so re-ingesting tomorrow's snapshot
/// appends a new version of the same notice to the same partition, and the
/// view keeps the latest.
pub fn row_to_envelope(
  row: Dict(String, String),
  observed_at observed_at: String,
) -> Result(#(String, String), RowError) {
  case dict.get(row, "NoticeId") {
    Error(_) -> Error(MissingNoticeId)
    Ok(notice_id) -> {
      let id = "sam-notice:" <> notice_id
      let encoded =
        envelope.to_json(
          source: "sam",
          kind: "opportunity",
          id:,
          observed_at:,
          payload: envelope.row_payload(row, drop: is_contact),
        )
        |> json.to_string
      Ok(#(id, encoded))
    }
  }
}

/// Contracting-officer names, emails and phones stay out of the log; the
/// notice's SAM.gov link (`Link` column) shows them to anyone who needs them.
fn is_contact(column: String) -> Bool {
  string.starts_with(column, "PrimaryContact")
  || string.starts_with(column, "SecondaryContact")
}
