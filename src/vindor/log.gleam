//// The Kappa log: Apache Kafka via brod.
////
//// Source topics keep data forever (`retention.ms=-1`, see
//// docker-compose.yml), so any view can be rebuilt by fetching every
//// partition from offset 0. Views store their own per-partition offsets in
//// Postgres, in the same transaction as their writes, which makes replays
//// and restarts exactly-once in effect.

pub type Client

pub type Message {
  Message(offset: Int, key: BitArray, value: BitArray)
}

pub const subaward_topic = "gov.subaward.v1"

pub const opportunity_topic = "gov.opportunity.v1"

pub const entity_topic = "gov.entity.v1"

pub const record_topic = "at.record.v1"

@external(erlang, "vindor_brod_ffi", "connect")
pub fn connect(
  host host: String,
  port port: Int,
  client_id client_id: String,
) -> Result(Client, String)

@external(erlang, "vindor_brod_ffi", "produce")
pub fn produce(
  client: Client,
  topic: String,
  key: String,
  value: String,
) -> Result(Nil, String)

@external(erlang, "vindor_brod_ffi", "partitions")
pub fn partitions(client: Client, topic: String) -> Result(Int, String)

@external(erlang, "vindor_brod_ffi", "fetch")
fn do_fetch(
  client: Client,
  topic: String,
  partition: Int,
  offset: Int,
) -> Result(#(Int, List(#(Int, BitArray, BitArray))), String)

/// Fetch up to ~1 MB starting at `offset`. Returns the high watermark (the
/// next offset that will be written) and the messages.
pub fn fetch(
  client: Client,
  topic: String,
  partition: Int,
  offset: Int,
) -> Result(#(Int, List(Message)), String) {
  case do_fetch(client, topic, partition, offset) {
    Ok(#(high_watermark, raw)) -> Ok(#(high_watermark, raw_to_messages(raw)))
    Error(e) -> Error(e)
  }
}

fn raw_to_messages(raw: List(#(Int, BitArray, BitArray))) -> List(Message) {
  case raw {
    [] -> []
    [#(offset, key, value), ..rest] -> [
      Message(offset:, key:, value:),
      ..raw_to_messages(rest)
    ]
  }
}
