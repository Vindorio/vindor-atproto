//// Small text helpers shared by the pages and the post drafts.

import gleam/int
import gleam/list
import gleam/string

pub fn clip(text: String, max: Int) -> String {
  case string.length(text) > max {
    True -> string.trim_end(string.slice(text, 0, max - 1)) <> "…"
    False -> text
  }
}

/// Source data shouts in capitals; soften all-caps names for reading.
pub fn soften(text: String) -> String {
  case text == string.uppercase(text) {
    False -> text
    True ->
      text
      |> string.lowercase
      |> string.split(" ")
      |> list.map(fn(word) {
        case word {
          "of" | "the" | "and" | "for" -> word
          "llc" | "inc" | "llp" | "usa" | "us" | "hvac" ->
            string.uppercase(word)
          _ ->
            // Office codes like "(36C786)" are identifiers, not words.
            case has_digit(word) {
              True -> string.uppercase(word)
              False -> capitalise_parts(word)
            }
        }
      })
      |> string.join(" ")
  }
}

/// "barstow/dumont" → "Barstow/Dumont", "(base" → "(Base".
fn capitalise_parts(word: String) -> String {
  list.fold(["/", "-", "("], word, fn(word, separator) {
    string.split(word, separator)
    |> list.map(capitalise)
    |> string.join(separator)
  })
}

/// SAM.gov files agencies surname-first: "INTERIOR, DEPARTMENT OF THE" →
/// "Department of the Interior".
pub fn agency(name: String) -> String {
  let name = soften(string.trim(name))
  case string.split_once(name, ", ") {
    Ok(#(subject, kind)) ->
      case string.ends_with(kind, " of") || string.ends_with(kind, " of the") {
        True -> kind <> " " <> subject
        False -> name
      }
    Error(_) -> name
  }
}

fn has_digit(word: String) -> Bool {
  list.any(string.to_graphemes(word), string.contains("0123456789", _))
}

pub fn capitalise(text: String) -> String {
  case string.pop_grapheme(text) {
    Ok(#(first, rest)) -> string.uppercase(first) <> rest
    Error(_) -> text
  }
}

const months = [
  "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov",
  "Dec",
]

/// "2026-12-01T17:00:00-05:00" → "Dec 1, 2026". Unparseable input is
/// returned as it came.
pub fn long_date(date: String) -> String {
  case string.split(string.slice(date, 0, 10), "-") {
    [year, month, day] ->
      case int.parse(month), int.parse(day) {
        Ok(m), Ok(d) ->
          case list.drop(months, m - 1) {
            [name, ..] if m >= 1 ->
              name <> " " <> int.to_string(d) <> ", " <> year
            _ -> date
          }
        _, _ -> date
      }
    _ -> date
  }
}

/// SAM titles often open with a product code: "S201--Janitorial Services".
pub fn without_code_prefix(title: String) -> String {
  case string.split_once(title, "--") {
    Ok(#(prefix, rest)) ->
      case string.length(prefix) <= 5 && string.trim(rest) != "" {
        True -> string.trim(rest)
        False -> title
      }
    Error(_) -> title
  }
}

const states = [
  #("AL", "Alabama"),
  #("AK", "Alaska"),
  #("AZ", "Arizona"),
  #("AR", "Arkansas"),
  #("CA", "California"),
  #("CO", "Colorado"),
  #("CT", "Connecticut"),
  #("DE", "Delaware"),
  #("DC", "Washington, DC"),
  #("FL", "Florida"),
  #("GA", "Georgia"),
  #("HI", "Hawaii"),
  #("ID", "Idaho"),
  #("IL", "Illinois"),
  #("IN", "Indiana"),
  #("IA", "Iowa"),
  #("KS", "Kansas"),
  #("KY", "Kentucky"),
  #("LA", "Louisiana"),
  #("ME", "Maine"),
  #("MD", "Maryland"),
  #("MA", "Massachusetts"),
  #("MI", "Michigan"),
  #("MN", "Minnesota"),
  #("MS", "Mississippi"),
  #("MO", "Missouri"),
  #("MT", "Montana"),
  #("NE", "Nebraska"),
  #("NV", "Nevada"),
  #("NH", "New Hampshire"),
  #("NJ", "New Jersey"),
  #("NM", "New Mexico"),
  #("NY", "New York"),
  #("NC", "North Carolina"),
  #("ND", "North Dakota"),
  #("OH", "Ohio"),
  #("OK", "Oklahoma"),
  #("OR", "Oregon"),
  #("PA", "Pennsylvania"),
  #("PR", "Puerto Rico"),
  #("RI", "Rhode Island"),
  #("SC", "South Carolina"),
  #("SD", "South Dakota"),
  #("TN", "Tennessee"),
  #("TX", "Texas"),
  #("UT", "Utah"),
  #("VT", "Vermont"),
  #("VA", "Virginia"),
  #("WA", "Washington"),
  #("WV", "West Virginia"),
  #("WI", "Wisconsin"),
  #("WY", "Wyoming"),
  #("GU", "Guam"),
  #("VI", "the U.S. Virgin Islands"),
]

/// "CO" → "Colorado". Unknown codes are returned as they came.
pub fn state_name(code: String) -> String {
  case list.key_find(states, string.uppercase(code)) {
    Ok(name) -> name
    Error(_) -> code
  }
}
