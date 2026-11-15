//// Validate-on-read decoders for the `io.vindor.teaming.*` lexicons
//// (see `lexicons/io/vindor/teaming/`).
////
//// "There is no lexicon police": any app can write records into these
//// collections, so every record is untrusted input. A record that fails
//// validation is ignored, never "fixed up".

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleam/time/timestamp

pub const nsid_profile = "io.vindor.teaming.profile"

pub const nsid_looking_for = "io.vindor.teaming.lookingFor"

pub const nsid_interest = "io.vindor.teaming.interest"

pub type Location {
  Location(state: Option(String), zip: Option(String), remote: Option(Bool))
}

pub type LookingFor {
  LookingFor(
    role: String,
    summary: String,
    naics: List(String),
    opportunity: Option(String),
    location: Option(Location),
    expires_at: Option(String),
    created_at: String,
  )
}

pub type Profile {
  Profile(
    name: String,
    summary: Option(String),
    naics: List(String),
    certifications: List(String),
    uei: Option(String),
    cage: Option(String),
    first_contract: Option(Bool),
    location: Option(Location),
    links: List(String),
    created_at: String,
  )
}

pub type Interest {
  Interest(subject: String, note: Option(String), created_at: String)
}

/// Roles the UI understands. The lexicon uses `knownValues`, so other
/// strings are valid records; the UI just shows them as "other".
pub const known_roles = ["prime", "sub", "partner", "mentor"]

pub fn looking_for(data: Dynamic) -> Result(LookingFor, Nil) {
  decode.run(data, looking_for_decoder()) |> nil_error
}

pub fn profile(data: Dynamic) -> Result(Profile, Nil) {
  decode.run(data, profile_decoder()) |> nil_error
}

pub fn interest(data: Dynamic) -> Result(Interest, Nil) {
  decode.run(data, interest_decoder()) |> nil_error
}

fn looking_for_decoder() -> decode.Decoder(LookingFor) {
  use role <- decode.field("role", decode.string)
  use summary <- decode.field(
    "summary",
    text(max_bytes: 3000, max_graphemes: 1000),
  )
  use naics <- decode.optional_field("naics", [], naics_list())
  use opportunity <- optional("opportunity", uri())
  use location <- optional("location", location_decoder())
  use expires_at <- optional("expiresAt", datetime())
  use created_at <- decode.field("createdAt", datetime())
  decode.success(LookingFor(
    role:,
    summary:,
    naics:,
    opportunity:,
    location:,
    expires_at:,
    created_at:,
  ))
}

fn profile_decoder() -> decode.Decoder(Profile) {
  use name <- decode.field("name", text(max_bytes: 640, max_graphemes: 64))
  use summary <- optional("summary", text(max_bytes: 3000, max_graphemes: 1000))
  use naics <- decode.optional_field("naics", [], naics_list())
  use certifications <- decode.optional_field(
    "certifications",
    [],
    bounded_list(decode.string, 20),
  )
  use uei <- optional("uei", exact_length(12))
  use cage <- optional("cage", exact_length(5))
  use first_contract <- optional("firstContract", decode.bool)
  use location <- optional("location", location_decoder())
  use links <- decode.optional_field("links", [], bounded_list(uri(), 10))
  use created_at <- decode.field("createdAt", datetime())
  decode.success(Profile(
    name:,
    summary:,
    naics:,
    certifications:,
    uei:,
    cage:,
    first_contract:,
    location:,
    links:,
    created_at:,
  ))
}

fn interest_decoder() -> decode.Decoder(Interest) {
  use subject <- decode.field("subject", at_uri())
  use note <- optional("note", text(max_bytes: 3000, max_graphemes: 1000))
  use created_at <- decode.field("createdAt", datetime())
  decode.success(Interest(subject:, note:, created_at:))
}

fn location_decoder() -> decode.Decoder(Location) {
  use state <- optional("state", exact_length(2))
  use zip <- optional("zip", exact_length(5))
  use remote <- optional("remote", decode.bool)
  decode.success(Location(state:, zip:, remote:))
}

// --- primitives -------------------------------------------------------------

fn optional(
  name: String,
  inner: decode.Decoder(a),
  next: fn(Option(a)) -> decode.Decoder(b),
) -> decode.Decoder(b) {
  decode.optional_field(name, None, decode.map(inner, Some), next)
}

fn text(
  max_bytes max_bytes: Int,
  max_graphemes max_graphemes: Int,
) -> decode.Decoder(String) {
  use s <- decode.then(decode.string)
  case string.byte_size(s) <= max_bytes && string.length(s) <= max_graphemes {
    True -> decode.success(s)
    False -> decode.failure(s, "string within length limits")
  }
}

fn exact_length(n: Int) -> decode.Decoder(String) {
  use s <- decode.then(decode.string)
  case string.length(s) == n {
    True -> decode.success(s)
    False -> decode.failure(s, "string of length " <> string.inspect(n))
  }
}

fn datetime() -> decode.Decoder(String) {
  use s <- decode.then(decode.string)
  case timestamp.parse_rfc3339(s) {
    Ok(_) -> decode.success(s)
    Error(_) -> decode.failure(s, "RFC 3339 datetime")
  }
}

fn uri() -> decode.Decoder(String) {
  use s <- decode.then(decode.string)
  case string.contains(s, ":") && string.byte_size(s) <= 2000 {
    True -> decode.success(s)
    False -> decode.failure(s, "uri")
  }
}

fn at_uri() -> decode.Decoder(String) {
  use s <- decode.then(decode.string)
  case string.starts_with(s, "at://did:") && string.byte_size(s) <= 8192 {
    True -> decode.success(s)
    False -> decode.failure(s, "at-uri")
  }
}

fn naics_list() -> decode.Decoder(List(String)) {
  use codes <- decode.then(bounded_list(decode.string, 20))
  case list.all(codes, is_naics) {
    True -> decode.success(codes)
    False -> decode.failure(codes, "NAICS codes (2-6 digits)")
  }
}

fn is_naics(code: String) -> Bool {
  let len = string.length(code)
  len >= 2
  && len <= 6
  && list.all(string.to_graphemes(code), fn(c) {
    string.contains("0123456789", c)
  })
}

fn bounded_list(inner: decode.Decoder(a), max: Int) -> decode.Decoder(List(a)) {
  use items <- decode.then(decode.list(inner))
  case list.length(items) <= max {
    True -> decode.success(items)
    False ->
      decode.failure(items, "at most " <> string.inspect(max) <> " items")
  }
}

fn nil_error(r: Result(a, e)) -> Result(a, Nil) {
  case r {
    Ok(v) -> Ok(v)
    Error(_) -> Error(Nil)
  }
}
