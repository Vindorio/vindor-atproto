//// The single event shape written to every Kafka topic.
////
//// Ingesters are deliberately dumb: they normalize a source record into an
//// `Envelope` and append it to the log. All interpretation happens in view
//// builders, so views can be rebuilt by replaying the log from offset 0.

import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/list
import gleam/string

pub type Envelope {
  Envelope(
    /// Where the record came from, e.g. "usaspending", "sam", "jetstream".
    source: String,
    /// What kind of record it is, e.g. "subaward", "opportunity", "commit".
    kind: String,
    /// Stable source identifier. Also used as the Kafka message key, so all
    /// versions of one record land on the same partition, in order.
    id: String,
    /// When we observed it (RFC 3339), not when the source says it happened.
    observed_at: String,
    /// The source record, untouched apart from normalization.
    payload: Dynamic,
  )
}

/// Encode with a payload that is already JSON (the ingester side).
pub fn to_json(
  source source: String,
  kind kind: String,
  id id: String,
  observed_at observed_at: String,
  payload payload: Json,
) -> Json {
  json.object([
    #("source", json.string(source)),
    #("kind", json.string(kind)),
    #("id", json.string(id)),
    #("observed_at", json.string(observed_at)),
    #("payload", payload),
  ])
}

/// Encode with a payload that is already a JSON string, e.g. a raw Jetstream
/// event. The caller must have validated `raw_payload` as JSON (by parsing
/// it); it is spliced in verbatim so nothing is lost in re-encoding.
pub fn wrap_raw(
  source source: String,
  kind kind: String,
  id id: String,
  observed_at observed_at: String,
  raw_payload raw_payload: String,
) -> String {
  "{\"source\":"
  <> json.to_string(json.string(source))
  <> ",\"kind\":"
  <> json.to_string(json.string(kind))
  <> ",\"id\":"
  <> json.to_string(json.string(id))
  <> ",\"observed_at\":"
  <> json.to_string(json.string(observed_at))
  <> ",\"payload\":"
  <> raw_payload
  <> "}"
}

/// A CSV row as a JSON object payload: every non-empty column except those
/// `drop` rejects, with keys sorted so identical rows encode identically.
pub fn row_payload(
  row: Dict(String, String),
  drop drop: fn(String) -> Bool,
) -> Json {
  row
  |> dict.filter(fn(key, _) { !drop(key) })
  |> dict.to_list
  |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
  |> list.map(fn(kv) { #(kv.0, json.string(kv.1)) })
  |> json.object
}

pub fn decoder() -> decode.Decoder(Envelope) {
  use source <- decode.field("source", decode.string)
  use kind <- decode.field("kind", decode.string)
  use id <- decode.field("id", decode.string)
  use observed_at <- decode.field("observed_at", decode.string)
  use payload <- decode.field("payload", decode.dynamic)
  decode.success(Envelope(source:, kind:, id:, observed_at:, payload:))
}

pub fn parse(raw: String) -> Result(Envelope, json.DecodeError) {
  json.parse(raw, decoder())
}
