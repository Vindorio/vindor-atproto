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

pub const nsid_team = "io.vindor.teaming.team"

pub const nsid_membership = "io.vindor.teaming.membership"

pub const collections = [
  nsid_profile, nsid_looking_for, nsid_interest, nsid_team, nsid_membership,
]

/// Roles the UI understands. Lexicons use `knownValues`, so other strings
/// are still valid records; the matcher just can't pair them.
pub const known_roles = ["prime", "sub", "partner", "mentor", "protege"]

pub type NoticeRef {
  NoticeRef(notice_id: String, solicitation_number: Option(String))
}

pub type Profile {
  Profile(
    name: String,
    capabilities: Option(String),
    naics: List(String),
    certifications: List(String),
    states: List(String),
    uei: Option(String),
    cage: Option(String),
    first_contract: Option(Bool),
    links: List(String),
    created_at: String,
  )
}

pub type LookingFor {
  LookingFor(
    offering: String,
    seeking: String,
    notice: Option(NoticeRef),
    summary: String,
    naics: List(String),
    states: List(String),
    expires_at: Option(String),
    created_at: String,
  )
}

pub type Interest {
  Interest(
    subject: String,
    offering: String,
    note: Option(String),
    created_at: String,
  )
}

pub type TeamMember {
  TeamMember(did: String, role: String)
}

pub type Team {
  Team(
    name: String,
    notice: Option(NoticeRef),
    lead_role: Option(String),
    members: List(TeamMember),
    status: String,
    created_at: String,
  )
}

pub type Membership {
  Membership(team: String, created_at: String)
}

pub fn profile(data: Dynamic) -> Result(Profile, Nil) {
  run(data, profile_decoder())
}

pub fn looking_for(data: Dynamic) -> Result(LookingFor, Nil) {
  run(data, looking_for_decoder())
}

pub fn interest(data: Dynamic) -> Result(Interest, Nil) {
  run(data, interest_decoder())
}

pub fn team(data: Dynamic) -> Result(Team, Nil) {
  run(data, team_decoder())
}

pub fn membership(data: Dynamic) -> Result(Membership, Nil) {
  run(data, membership_decoder())
}

fn profile_decoder() -> decode.Decoder(Profile) {
  use name <- decode.field("name", text(max_bytes: 640, max_graphemes: 64))
  use capabilities <- optional(
    "capabilities",
    text(max_bytes: 3000, max_graphemes: 1000),
  )
  use naics <- decode.optional_field("naics", [], naics_list())
  use certifications <- decode.optional_field(
    "certifications",
    [],
    bounded_list(decode.string, 10),
  )
  use states <- decode.optional_field("states", [], states_list())
  use uei <- optional("uei", exact_length(12))
  use cage <- optional("cage", exact_length(5))
  use first_contract <- optional("firstContract", decode.bool)
  use links <- decode.optional_field("links", [], bounded_list(uri(), 10))
  use created_at <- decode.field("createdAt", datetime())
  decode.success(Profile(
    name:,
    capabilities:,
    naics:,
    certifications:,
    states:,
    uei:,
    cage:,
    first_contract:,
    links:,
    created_at:,
  ))
}

fn looking_for_decoder() -> decode.Decoder(LookingFor) {
  use offering <- decode.field("offering", role())
  use seeking <- decode.field("seeking", role())
  use notice <- optional("notice", notice_ref_decoder())
  use summary <- decode.field(
    "summary",
    text(max_bytes: 3000, max_graphemes: 1000),
  )
  use naics <- decode.optional_field("naics", [], naics_list())
  use states <- decode.optional_field("states", [], states_list())
  use expires_at <- optional("expiresAt", datetime())
  use created_at <- decode.field("createdAt", datetime())
  decode.success(LookingFor(
    offering:,
    seeking:,
    notice:,
    summary:,
    naics:,
    states:,
    expires_at:,
    created_at:,
  ))
}

fn interest_decoder() -> decode.Decoder(Interest) {
  use subject <- decode.field("subject", at_uri())
  use offering <- decode.field("offering", role())
  use note <- optional("note", text(max_bytes: 3000, max_graphemes: 1000))
  use created_at <- decode.field("createdAt", datetime())
  decode.success(Interest(subject:, offering:, note:, created_at:))
}

fn team_decoder() -> decode.Decoder(Team) {
  use name <- decode.field("name", text(max_bytes: 640, max_graphemes: 64))
  use notice <- optional("notice", notice_ref_decoder())
  use lead_role <- optional("leadRole", role())
  use members <- decode.field(
    "members",
    bounded_list(team_member_decoder(), 20),
  )
  use status <- decode.field("status", short_string(32))
  use created_at <- decode.field("createdAt", datetime())
  decode.success(Team(
    name:,
    notice:,
    lead_role:,
    members:,
    status:,
    created_at:,
  ))
}

fn team_member_decoder() -> decode.Decoder(TeamMember) {
  use did <- decode.field("did", did())
  use role <- decode.field("role", role())
  decode.success(TeamMember(did:, role:))
}

fn membership_decoder() -> decode.Decoder(Membership) {
  use team <- decode.field("team", at_uri())
  use created_at <- decode.field("createdAt", datetime())
  decode.success(Membership(team:, created_at:))
}

fn notice_ref_decoder() -> decode.Decoder(NoticeRef) {
  use notice_id <- decode.field("noticeId", short_string(64))
  use solicitation_number <- optional("solicitationNumber", short_string(128))
  decode.success(NoticeRef(notice_id:, solicitation_number:))
}

// --- primitives -------------------------------------------------------------

fn run(data: Dynamic, decoder: decode.Decoder(a)) -> Result(a, Nil) {
  case decode.run(data, decoder) {
    Ok(v) -> Ok(v)
    Error(_) -> Error(Nil)
  }
}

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

fn short_string(max_bytes: Int) -> decode.Decoder(String) {
  use s <- decode.then(decode.string)
  case s != "" && string.byte_size(s) <= max_bytes {
    True -> decode.success(s)
    False -> decode.failure(s, "non-empty short string")
  }
}

/// Any short string: `knownValues` is an open set, so unknown roles are
/// valid records. The matcher only pairs roles it knows.
fn role() -> decode.Decoder(String) {
  short_string(32)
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

fn did() -> decode.Decoder(String) {
  use s <- decode.then(decode.string)
  case string.starts_with(s, "did:") && string.byte_size(s) <= 2048 {
    True -> decode.success(s)
    False -> decode.failure(s, "did")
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
  len >= 2 && len <= 6 && all_chars_in(code, "0123456789")
}

fn states_list() -> decode.Decoder(List(String)) {
  use states <- decode.then(bounded_list(decode.string, 60))
  case
    list.all(states, fn(s) {
      string.length(s) == 2 && all_chars_in(s, "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    })
  {
    True -> decode.success(states)
    False -> decode.failure(states, "USPS state codes")
  }
}

fn all_chars_in(s: String, allowed: String) -> Bool {
  list.all(string.to_graphemes(s), fn(c) { string.contains(allowed, c) })
}

fn bounded_list(inner: decode.Decoder(a), max: Int) -> decode.Decoder(List(a)) {
  use items <- decode.then(decode.list(inner))
  case list.length(items) <= max {
    True -> decode.success(items)
    False ->
      decode.failure(items, "at most " <> string.inspect(max) <> " items")
  }
}
