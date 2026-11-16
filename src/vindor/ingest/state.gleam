//// What a snapshot ingester appended last time: one content hash per
//// record. With it, a daily snapshot appends only the records that changed
//// and can tell which ones have disappeared.
////
//// This is a convenience, not a source of truth. If the table is lost the
//// next run appends everything again, which is harmless: views upsert.

import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/list
import gleam/result
import pog
import vindor/db

@external(erlang, "vindor_auth_ffi", "sha256")
fn sha256(data: BitArray) -> BitArray

pub fn hash(content: String) -> String {
  bit_array.base16_encode(sha256(bit_array.from_string(content)))
}

pub fn migrate(pg: pog.Connection) -> Result(Nil, pog.QueryError) {
  db.exec(
    pg,
    "create table if not exists ingest_seen (
       topic text not null, id text not null, hash text not null,
       primary key (topic, id))",
    [],
  )
}

/// Record id → hash of what was last appended for it.
pub fn load(
  pg: pog.Connection,
  topic: String,
) -> Result(Dict(String, String), pog.QueryError) {
  pog.query("select id, hash from ingest_seen where topic = $1")
  |> pog.parameter(pog.text(topic))
  |> pog.returning({
    use id <- decode.field(0, decode.string)
    use hash <- decode.field(1, decode.string)
    decode.success(#(id, hash))
  })
  |> pog.execute(pg)
  |> result.map(fn(r) { dict.from_list(r.rows) })
}

pub fn save(
  pg: pog.Connection,
  topic: String,
  seen: List(#(String, String)),
) -> Result(Nil, pog.QueryError) {
  db.exec(
    pg,
    "insert into ingest_seen (topic, id, hash)
     select $1, * from unnest($2::text[], $3::text[])
     on conflict (topic, id) do update set hash = excluded.hash",
    [
      pog.text(topic),
      pog.array(pog.text, list.map(seen, fn(s) { s.0 })),
      pog.array(pog.text, list.map(seen, fn(s) { s.1 })),
    ],
  )
}

pub fn forget(
  pg: pog.Connection,
  topic: String,
  ids: List(String),
) -> Result(Nil, pog.QueryError) {
  db.exec(pg, "delete from ingest_seen where topic = $1 and id = any($2)", [
    pog.text(topic),
    pog.array(pog.text, ids),
  ])
}
