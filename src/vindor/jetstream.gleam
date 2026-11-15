//// Jetstream: Bluesky's JSON-over-WebSocket view of the atproto firehose.
////
//// We subscribe only to our own collections (`io.vindor.teaming.*`) and
//// resume from a `cursor` (the `time_us` of the last event we appended), so
//// a restart never drops events. Replaying a few seconds of duplicates is
//// harmless because every view upserts by at-uri.

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleam/uri

pub const default_host = "jetstream2.us-east.bsky.network"

pub const collections = ["io.vindor.teaming.*"]

pub type Operation {
  Create
  Update
  Delete
}

pub type Event {
  Commit(
    did: String,
    time_us: Int,
    operation: Operation,
    collection: String,
    rkey: String,
    cid: Option(String),
    /// Untrusted: validate on read with `vindor/teaming`.
    record: Option(Dynamic),
  )
  Account(did: String, time_us: Int, active: Bool, status: Option(String))
  Identity(did: String, time_us: Int, handle: Option(String))
}

/// Build the subscribe URL. `cursor` is a `time_us`; we rewind it a few
/// seconds because Jetstream delivery around reconnects is at-least-once.
pub fn subscribe_url(
  host host: String,
  collections collections: List(String),
  cursor cursor: Option(Int),
) -> String {
  let wanted = list.map(collections, fn(c) { #("wantedCollections", c) })
  let cursor_param = case cursor {
    Some(c) -> [#("cursor", int.to_string(int.max(0, c - 5_000_000)))]
    None -> []
  }
  "wss://"
  <> host
  <> "/subscribe?"
  <> uri.query_to_string(list.append(wanted, cursor_param))
}

pub fn at_uri(did: String, collection: String, rkey: String) -> String {
  "at://" <> did <> "/" <> collection <> "/" <> rkey
}

/// The Kafka key for an event: the at-uri for commits (so creates, updates
/// and deletes of one record stay ordered on one partition), else the DID.
pub fn key(event: Event) -> String {
  case event {
    Commit(did:, collection:, rkey:, ..) -> at_uri(did, collection, rkey)
    Account(did:, ..) | Identity(did:, ..) -> did
  }
}

pub fn time_us(event: Event) -> Int {
  event.time_us
}

pub fn parse(raw: String) -> Result(Event, json.DecodeError) {
  json.parse(raw, decoder())
}

pub fn decoder() -> decode.Decoder(Event) {
  use did <- decode.field("did", decode.string)
  use time_us <- decode.field("time_us", decode.int)
  use kind <- decode.field("kind", decode.string)
  case kind {
    "commit" -> decode.at(["commit"], commit_decoder(did, time_us))
    "account" -> decode.at(["account"], account_decoder(did, time_us))
    "identity" -> decode.at(["identity"], identity_decoder(did, time_us))
    other ->
      decode.failure(Identity(did, time_us, None), "known kind, got " <> other)
  }
}

fn commit_decoder(did: String, time_us: Int) -> decode.Decoder(Event) {
  use op <- decode.field("operation", decode.string)
  use collection <- decode.field("collection", decode.string)
  use rkey <- decode.field("rkey", decode.string)
  use cid <- decode.optional_field("cid", None, decode.map(decode.string, Some))
  use record <- decode.optional_field(
    "record",
    None,
    decode.map(decode.dynamic, Some),
  )
  let make = fn(operation) {
    Commit(did:, time_us:, operation:, collection:, rkey:, cid:, record:)
  }
  case string.lowercase(op) {
    "create" -> decode.success(make(Create))
    "update" -> decode.success(make(Update))
    "delete" -> decode.success(make(Delete))
    _ -> decode.failure(make(Delete), "create|update|delete")
  }
}

fn account_decoder(did: String, time_us: Int) -> decode.Decoder(Event) {
  use active <- decode.field("active", decode.bool)
  use status <- decode.optional_field(
    "status",
    None,
    decode.map(decode.string, Some),
  )
  decode.success(Account(did:, time_us:, active:, status:))
}

fn identity_decoder(did: String, time_us: Int) -> decode.Decoder(Event) {
  use handle <- decode.optional_field(
    "handle",
    None,
    decode.map(decode.string, Some),
  )
  decode.success(Identity(did:, time_us:, handle:))
}
