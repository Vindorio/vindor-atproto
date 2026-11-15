//// USAspending subaward bulk files → envelopes.
////
//// Source: `POST https://api.usaspending.gov/api/v2/bulk_download/awards/`
//// with `sub_award_types: ["procurement"]`. That returns a zip containing
//// `All_Contracts_Subawards_*.csv`. Bulk downloads filter by agency, date and
//// keyword only (no recipient filter), so we pull everything and let the
//// views slice it.

import gleam/dict.{type Dict}
import gleam/json
import gleam/list
import gleam/result
import gleam/string
import gsv
import vindor/envelope

pub type RowError {
  /// The row has neither a SAM report id nor a prime key plus subaward number.
  MissingId
}

/// Parse a whole subaward CSV file into rows keyed by header.
/// Empty cells are omitted from each row's dict.
pub fn parse_csv(csv: String) -> Result(List(Dict(String, String)), gsv.Error) {
  gsv.to_dicts(csv, separator: ",")
}

/// Turn one CSV row into the JSON envelope we append to `gov.subaward.v1`.
pub fn row_to_envelope(
  row: Dict(String, String),
  observed_at observed_at: String,
) -> Result(#(String, String), RowError) {
  use id <- result.try(row_id(row))
  let payload =
    row
    |> dict.filter(fn(key, _) { !is_personal(key) })
    |> dict.to_list
    |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
    |> list.map(fn(kv) { #(kv.0, json.string(kv.1)) })
    |> json.object
  let encoded =
    envelope.to_json(
      source: "usaspending",
      kind: "subaward",
      id:,
      observed_at:,
      payload:,
    )
    |> json.to_string
  Ok(#(id, encoded))
}

/// The SAM report id is unique per subaward report. Older rows may lack it,
/// so fall back to prime award key + subaward number.
fn row_id(row: Dict(String, String)) -> Result(String, RowError) {
  case dict.get(row, "subaward_sam_report_id") {
    Ok(id) -> Ok("sam-report:" <> id)
    Error(_) ->
      case
        dict.get(row, "prime_award_unique_key"),
        dict.get(row, "subaward_number")
      {
        Ok(prime), Ok(number) -> Ok("prime:" <> prime <> "/sub:" <> number)
        _, _ -> Error(MissingId)
      }
  }
}

/// Executive compensation columns name private individuals. We don't need
/// them for teaming, so they never enter the log.
fn is_personal(column: String) -> Bool {
  string.contains(column, "highly_compensated_officer")
}
