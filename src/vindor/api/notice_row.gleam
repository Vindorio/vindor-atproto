//// One place that knows how a `notices` row maps to a `Notice`, shared by
//// every query that returns notices.

import gleam/dynamic/decode
import gleam/option.{None, Some}
import gleam/string
import vindor/signals.{Signals}
import vindor/views/notices.{type Notice, Award, Notice}

/// How many columns `columns` selects; extra columns start at this index.
pub const width = 26

/// The select list for a notice, read from table alias `alias`.
/// `description` is the SQL expression for the description column, so list
/// queries can send a short excerpt instead of the whole text.
pub fn columns(alias: String, description: String) -> String {
  let c = fn(name) { alias <> "." <> name }
  [
    c("notice_id"),
    c("title"),
    c("type"),
    c("solicitation_number"),
    c("agency"),
    c("office"),
    c("naics"),
    c("psc"),
    c("set_aside"),
    c("state"),
    c("city"),
    c("response_deadline"),
    c("posted_date"),
    c("link"),
    description,
    c("award_amount"),
    c("awardee"),
    c("award_date"),
    c("award_number"),
    c("text_length"),
    c("past_performance"),
    c("lowest_price"),
    c("simplified"),
    c("site_visit"),
    c("brand_name"),
    c("sole_source"),
  ]
  |> string.join(", ")
}

/// Decode a row that starts with `columns`. `next` receives the notice and
/// the index of the first extra column.
pub fn decoder(
  next: fn(Notice, Int) -> decode.Decoder(a),
) -> decode.Decoder(a) {
  let text = decode.optional(decode.string)
  use notice_id <- decode.field(0, decode.string)
  use title <- decode.field(1, decode.string)
  use notice_type <- decode.field(2, decode.string)
  use solicitation_number <- decode.field(3, text)
  use agency <- decode.field(4, text)
  use office <- decode.field(5, text)
  use naics <- decode.field(6, text)
  use psc <- decode.field(7, text)
  use set_aside <- decode.field(8, text)
  use state <- decode.field(9, text)
  use city <- decode.field(10, text)
  use response_deadline <- decode.field(11, text)
  use posted_date <- decode.field(12, text)
  use link <- decode.field(13, text)
  use description <- decode.field(14, text)
  use award_amount <- decode.field(15, decode.optional(decode.float))
  use awardee <- decode.field(16, text)
  use award_date <- decode.field(17, text)
  use award_number <- decode.field(18, text)
  use text_length <- decode.field(19, decode.int)
  use past_performance <- decode.field(20, decode.bool)
  use lowest_price <- decode.field(21, decode.bool)
  use simplified <- decode.field(22, decode.bool)
  use site_visit <- decode.field(23, decode.bool)
  use brand_name <- decode.field(24, decode.bool)
  use sole_source <- decode.field(25, decode.bool)
  next(
    Notice(
      notice_id:,
      title:,
      notice_type:,
      solicitation_number:,
      agency:,
      office:,
      naics:,
      psc:,
      set_aside:,
      state:,
      city:,
      response_deadline:,
      posted_date:,
      link:,
      description:,
      award: case award_amount, awardee {
        Some(amount), Some(awardee) ->
          Some(Award(amount:, awardee:, date: award_date, number: award_number))
        _, _ -> None
      },
      signals: Signals(
        text_length:,
        past_performance:,
        lowest_price:,
        simplified:,
        site_visit:,
        brand_name:,
        sole_source:,
      ),
    ),
    width,
  )
}
