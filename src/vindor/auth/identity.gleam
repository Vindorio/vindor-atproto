//// atproto identity: handle → DID → DID document → PDS.
////
//// Resolution is done here, directly against DNS, the handle's own domain
//// and the DID's own registry, so no third-party API learns who is signing
//// in. The handle is trusted only when the DID document claims it back.

import gleam/bool
import gleam/dynamic/decode
import gleam/http
import gleam/http/request.{type Request}
import gleam/httpc
import gleam/json
import gleam/list
import gleam/result
import gleam/string

pub type Identity {
  Identity(did: String, handle: String, pds: String)
}

@external(erlang, "vindor_auth_ffi", "txt_records")
fn txt_records(name: String) -> List(String)

/// What someone typed into "your Bluesky handle" → a handle, or nothing if
/// it can't be one.
pub fn normalize_handle(input: String) -> Result(String, Nil) {
  let handle = input |> string.trim |> string.lowercase
  let handle = case handle {
    "@" <> rest -> rest
    other -> other
  }
  let allowed = "abcdefghijklmnopqrstuvwxyz0123456789.-"
  let valid =
    string.contains(handle, ".")
    && string.length(handle) <= 253
    && !string.starts_with(handle, ".")
    && !string.ends_with(handle, ".")
    && list.all(string.to_graphemes(handle), string.contains(allowed, _))
  case valid {
    True -> Ok(handle)
    False -> Error(Nil)
  }
}

pub fn resolve(handle: String) -> Result(Identity, String) {
  use did <- result.try(
    did_for_handle(handle)
    |> result.replace_error("We couldn't find the account @" <> handle <> "."),
  )
  use identity <- result.try(document(did))
  case identity.handle == handle {
    True -> Ok(identity)
    False ->
      Error("The account behind @" <> handle <> " doesn't claim that handle.")
  }
}

/// DNS TXT `_atproto.<handle>` first, then `https://<handle>/.well-known/atproto-did`.
fn did_for_handle(handle: String) -> Result(String, Nil) {
  let from_dns =
    txt_records("_atproto." <> handle)
    |> list.find_map(fn(record) {
      case record {
        "did=" <> did -> valid_did(did)
        _ -> Error(Nil)
      }
    })
  use _ <- result.try_recover(from_dns)
  use body <- result.try(get("https://" <> handle <> "/.well-known/atproto-did"))
  valid_did(string.trim(body))
}

fn valid_did(did: String) -> Result(String, Nil) {
  case did {
    "did:plc:" <> _ | "did:web:" <> _ -> Ok(did)
    _ -> Error(Nil)
  }
}

/// Fetch a DID document and read the handle and PDS it declares.
pub fn document(did: String) -> Result(Identity, String) {
  let failed = "We couldn't read the account's identity document."
  use url <- result.try(case did {
    "did:plc:" <> _ -> Ok("https://plc.directory/" <> did)
    "did:web:" <> host ->
      case string.contains(host, ":") || string.contains(host, "/") {
        True -> Error(failed)
        False -> Ok("https://" <> host <> "/.well-known/did.json")
      }
    _ -> Error(failed)
  })
  use body <- result.try(get(url) |> result.replace_error(failed))
  use #(id, names, services) <- result.try(
    json.parse(body, {
      use id <- decode.field("id", decode.string)
      use names <- decode.optional_field(
        "alsoKnownAs",
        [],
        decode.list(decode.string),
      )
      use services <- decode.optional_field(
        "service",
        [],
        decode.list({
          use id <- decode.field("id", decode.string)
          use kind <- decode.field("type", decode.string)
          use endpoint <- decode.field("serviceEndpoint", decode.string)
          decode.success(#(id, kind, endpoint))
        }),
      )
      decode.success(#(id, names, services))
    })
    |> result.replace_error(failed),
  )
  use handle <- result.try(
    list.find_map(names, fn(name) {
      case name {
        "at://" <> handle -> Ok(handle)
        _ -> Error(Nil)
      }
    })
    |> result.replace_error(failed),
  )
  use pds <- result.try(
    list.find_map(services, fn(service) {
      let #(service_id, kind, endpoint) = service
      case
        string.ends_with(service_id, "#atproto_pds"),
        kind,
        string.starts_with(endpoint, "https://")
      {
        True, "AtprotoPersonalDataServer", True -> Ok(endpoint)
        _, _, _ -> Error(Nil)
      }
    })
    |> result.replace_error(failed),
  )
  case id == did {
    True -> Ok(Identity(did:, handle:, pds: trim_slash(pds)))
    False -> Error(failed)
  }
}

pub fn trim_slash(url: String) -> String {
  case string.ends_with(url, "/") {
    True -> string.drop_end(url, 1)
    False -> url
  }
}

/// Sign-in fetches addresses derived from what a visitor typed: their
/// handle's domain, their identity document, their account's server. Only
/// https, and only hosts that resolve to public internet addresses, so
/// nobody can point vindor at something on its own network.
///
/// The host is resolved again when the request is made, so a name that
/// changes its answer between the two lookups could still slip through.
pub fn allowed(req: Request(a)) -> Bool {
  req.scheme == http.Https && public_host(req.host)
}

@external(erlang, "vindor_auth_ffi", "public_host")
pub fn public_host(host: String) -> Bool

/// GET a URL and return the body of a 200 response.
pub fn get(url: String) -> Result(String, Nil) {
  use req <- result.try(request.to(url))
  use <- bool.guard(!allowed(req), Error(Nil))
  use response <- result.try(
    httpc.configure()
    |> httpc.timeout(10_000)
    |> httpc.dispatch(req)
    |> result.replace_error(Nil),
  )
  case response.status {
    200 -> Ok(response.body)
    _ -> Error(Nil)
  }
}
