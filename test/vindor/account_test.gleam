import gleam/bit_array
import gleam/dynamic/decode
import gleam/http/request
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import vindor/api/account
import vindor/auth/dpop
import vindor/auth/identity
import vindor/auth/oauth
import vindor/auth/vault
import vindor/signals
import vindor/teaming
import vindor/views/notices.{type Notice, Notice}

const now = "2026-11-15T12:00:00Z"

fn notice() -> Notice {
  Notice(
    notice_id: "42ac1dc2135f42c89a2be925fcc27038",
    title: "Pikes Peak Janitorial Base plus 4",
    notice_type: "Combined Synopsis/Solicitation",
    solicitation_number: Some("36C78627Q0040"),
    agency: None,
    office: None,
    naics: Some("561720"),
    psc: None,
    set_aside: Some("SDVOSBC"),
    state: Some("CO"),
    city: None,
    response_deadline: Some("2026-12-01T17:00:00-07:00"),
    posted_date: None,
    link: None,
    description: None,
    award: None,
    signals: signals.none,
  )
}

/// What we write to a member's repo must pass our own validate-on-read
/// decoders, or it would never appear on the site.
fn as_read(record: json.Json) -> decode.Dynamic {
  let assert Ok(data) = json.parse(json.to_string(record), decode.dynamic)
  data
}

pub fn the_profile_we_write_is_one_we_accept_test() {
  let assert Ok(p) =
    account.profile_record(
      name: "Peak Clean Co",
      capabilities: Some("Commercial cleaning"),
      naics: ["561720"],
      state: Some("CO"),
      certifications: ["small", "sdvosb"],
      now:,
    )
    |> as_read
    |> teaming.profile
  assert p.name == "Peak Clean Co"
  assert p.naics == ["561720"]
  assert p.states == ["CO"]
  assert p.certifications == ["small", "sdvosb"]
  assert p.first_contract == Some(True)
}

pub fn the_post_we_write_is_one_we_accept_and_points_at_the_notice_test() {
  let assert Ok(post) =
    account.looking_for_record(
      offering: "sub",
      summary: "We can staff the day shift.",
      notice: Some(notice()),
      state: None,
      now:,
    )
    |> as_read
    |> teaming.looking_for
  assert post.offering == "sub"
  assert post.seeking == "prime"
  assert post.naics == ["561720"]
  assert post.states == ["CO"]
  // The post expires when the notice closes.
  assert post.expires_at == Some("2026-12-01T17:00:00-07:00")
  let assert Some(ref) = post.notice
  assert ref.notice_id == "42ac1dc2135f42c89a2be925fcc27038"
  assert ref.solicitation_number == Some("36C78627Q0040")
}

pub fn a_post_without_a_notice_is_still_valid_test() {
  let assert Ok(post) =
    account.looking_for_record(
      offering: "partner",
      summary: "Looking for a partner in Texas.",
      notice: None,
      state: Some("TX"),
      now:,
    )
    |> as_read
    |> teaming.looking_for
  assert post.seeking == "partner"
  assert post.notice == None
  assert post.states == ["TX"]
}

pub fn handles_are_normalized_or_rejected_test() {
  assert identity.normalize_handle(" @Alice.Bsky.Social ")
    == Ok("alice.bsky.social")
  assert identity.normalize_handle("alice") == Error(Nil)
  assert identity.normalize_handle("alice@example.com") == Error(Nil)
  assert identity.normalize_handle("evil.example/path") == Error(Nil)
  assert identity.normalize_handle(".example.com") == Error(Nil)
}

pub fn a_dpop_proof_is_a_three_part_jwt_bound_to_the_request_test() {
  let key = dpop.generate()
  let proof =
    dpop.proof(
      key,
      method: "POST",
      url: "https://pds.example/xrpc/com.atproto.repo.createRecord?x=1#frag",
      nonce: Some("nonce-1"),
      access_token: Some("token"),
      now: 1_800_000_000,
    )
  let assert [header, payload, signature] = string.split(proof, ".")
  let field = fn(part, name) {
    let assert Ok(bytes) = bit_array.base64_url_decode(part)
    let assert Ok(text) = bit_array.to_string(bytes)
    json.parse(text, decode.at([name], decode.string))
  }
  assert field(header, "typ") == Ok("dpop+jwt")
  assert field(header, "alg") == Ok("ES256")
  assert field(payload, "htm") == Ok("POST")
  // The query and fragment are not part of what is signed for.
  assert field(payload, "htu")
    == Ok("https://pds.example/xrpc/com.atproto.repo.createRecord")
  assert field(payload, "nonce") == Ok("nonce-1")
  let assert Ok(_) = field(payload, "ath")
  // ES256 signatures are exactly R || S, 32 bytes each.
  let assert Ok(raw) = bit_array.base64_url_decode(signature)
  assert bit_array.byte_size(raw) == 64
  // A stored key decodes back to the same key.
  let #(private, x, y) = dpop.encode(key)
  assert dpop.decode(private, x, y) == Ok(key)
}

pub fn the_local_client_redirects_to_the_loopback_ip_test() {
  let local = oauth.config(None, 8080, "atproto")
  assert local.redirect_uri == "http://127.0.0.1:8080/oauth/callback"
  assert string.starts_with(local.client_id, "http://localhost?")
  let hosted = oauth.config(Some("https://vindor.io/"), 8080, "atproto")
  assert hosted.client_id == "https://vindor.io/oauth/client-metadata.json"
  assert hosted.redirect_uri == "https://vindor.io/oauth/callback"
  // By default we ask only to write our own record types.
  assert string.contains(
    oauth.default_scope(),
    "repo:io.vindor.teaming.lookingFor",
  )
  assert !string.contains(oauth.default_scope(), "transition:generic")
}

// --- before going public -----------------------------------------------------------

pub fn stored_tokens_only_open_with_the_same_secret_test() {
  let keys = vault.from_secret("one secret")
  let sealed = vault.seal(keys, "an access token")
  assert !string.contains(sealed, "an access token")
  assert vault.open(keys, sealed) == Ok("an access token")
  // Sealing twice gives different text: nothing leaks by comparing rows.
  assert vault.seal(keys, "an access token") != sealed
  assert vault.open(vault.from_secret("another secret"), sealed) == Error(Nil)
  // A value stored before sealing existed, or tampered with, doesn't open.
  assert vault.open(keys, "an access token") == Error(Nil)
  assert vault.open(keys, sealed <> "A") == Error(Nil)
}

/// Sign-in fetches addresses a visitor chose. None may point inward.
pub fn sign_in_refuses_addresses_on_private_networks_test() {
  list.each(
    [
      "127.0.0.1", "localhost", "10.0.0.8", "192.168.1.1", "172.16.4.4",
      "169.254.169.254", "100.64.0.1", "0.0.0.0", "::1", "[::1]",
      "::ffff:127.0.0.1", "fd00::1", "fe80::1", "no-such-host.invalid", "",
    ],
    fn(host) {
      assert !identity.public_host(host)
    },
  )
  assert identity.public_host("8.8.8.8")
  assert identity.public_host("2606:4700:4700::1111")
  let assert Ok(plain) = request.to("http://8.8.8.8/")
  assert !identity.allowed(plain)
  let assert Ok(secure) = request.to("https://8.8.8.8/")
  assert identity.allowed(secure)
}

/// The join page shows our sentences, never text from the address bar.
pub fn join_errors_travel_as_codes_test() {
  assert account.problem_code("We couldn't find the account @someone.example.")
    == "unknown"
  assert account.problem_code("Sign-in was cancelled.") == "cancelled"
  assert account.problem_code("something nobody anticipated") == "failed"
  assert account.problem_message("cancelled") == "Sign-in was cancelled."
  assert account.problem_message("<b>Call this number to verify</b>")
    == "The sign-in didn't complete. Try again."
}
