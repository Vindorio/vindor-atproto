//// Live ingest: Jetstream → `at.record.v1`.
////
//// Subscribes to our collections only and appends each event to the log
//// untouched. No ingester state is kept anywhere but the log itself: on
//// (re)connect the cursor is read back from the newest Jetstream events
//// already in the topic, so a restart resumes where the last run stopped.

import gleam/bit_array
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http/request
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set.{type Set}
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import pog
import stratus
import vindor/envelope
import vindor/jetstream
import vindor/log

/// The envelope `source` for events that arrived from the network (as
/// opposed to `seed`). Only these carry a real Jetstream cursor.
pub const source = "jetstream"

/// How far back from the end of each partition to look for a cursor.
const lookback = 200

/// Run forever, reconnecting whenever the connection ends.
pub fn run(client: log.Client, db: pog.Connection) -> Nil {
  supervise("jetstream", fn() { session(client, db) })
}

/// Run `work` in its own process; when it ends for any reason, wait a
/// moment and start it again.
pub fn supervise(name: String, work: fn() -> Nil) -> Nil {
  let pid = process.spawn_unlinked(work)
  let monitor = process.monitor(pid)
  process.new_selector()
  |> process.select_specific_monitor(monitor, fn(_) { Nil })
  |> process.selector_receive_forever
  io.println(name <> ": stopped, restarting in 3s")
  process.sleep(3000)
  supervise(name, work)
}

/// One connection: subscribe from the stored cursor and append events
/// until the socket closes.
fn session(client: log.Client, db: pog.Connection) -> Nil {
  let cursor = resume_cursor(client) |> result.unwrap(None)
  let url =
    jetstream.subscribe_url(
      host: jetstream.default_host,
      collections: jetstream.collections,
      cursor:,
    )
  // gleam_http only knows http/https; stratus upgrades https to wss.
  let assert Ok(req) = request.to(string.replace(url, "wss://", "https://"))
  let closed = process.new_subject()
  let assert Ok(started) =
    stratus.new(req, known_dids(db))
    |> stratus.on_message(fn(known, message, _conn) {
      case message {
        stratus.Text(raw) -> stratus.continue(append(client, known, raw))
        _ -> stratus.continue(known)
      }
    })
    |> stratus.on_close(fn(_, _) { process.send(closed, Nil) })
    |> stratus.start
  io.println(
    "jetstream: connected"
    <> case cursor {
      Some(c) -> ", resuming from " <> int.to_string(c)
      None -> ", starting from now"
    },
  )
  let monitor = process.monitor(started.pid)
  process.new_selector()
  |> process.select(closed)
  |> process.select_specific_monitor(monitor, fn(_) { Nil })
  |> process.selector_receive_forever
}

/// Append one raw Jetstream event. Commits for our collections are always
/// kept. Account and identity events arrive for every account on the
/// network, so they are kept only for accounts that have written a vindor
/// record. Returns the updated set of those accounts.
fn append(client: log.Client, known: Set(String), raw: String) -> Set(String) {
  case jetstream.parse(raw) {
    Error(_) -> known
    Ok(event) -> {
      let keep = case event {
        jetstream.Commit(..) -> True
        jetstream.Account(did:, ..) | jetstream.Identity(did:, ..) ->
          set.contains(known, did)
      }
      case keep {
        False -> known
        True -> {
          let key = jetstream.key(event)
          let value =
            envelope.wrap_raw(
              source:,
              kind: "jetstream",
              id: key,
              observed_at: timestamp.to_rfc3339(
                timestamp.system_time(),
                calendar.utc_offset,
              ),
              raw_payload: raw,
            )
          // A failed append crashes the session; the supervisor reconnects
          // from the last event that did reach the log.
          let assert Ok(Nil) = log.produce(client, log.record_topic, key, value)
          set.insert(known, event.did)
        }
      }
    }
  }
}

fn known_dids(db: pog.Connection) -> Set(String) {
  pog.query("select did from accounts")
  |> pog.returning(decode.at([0], decode.string))
  |> pog.execute(db)
  |> result.map(fn(r) { set.from_list(r.rows) })
  |> result.unwrap(set.new())
}

/// The newest Jetstream `time_us` near the end of the topic, if any.
pub fn resume_cursor(client: log.Client) -> Result(Option(Int), String) {
  use partitions <- result.try(log.partitions(client, log.record_topic))
  int.range(from: 0, to: partitions, with: Ok(None), run: fn(acc, p) {
    use best <- result.try(acc)
    use #(high_watermark, _) <- result.try(log.fetch(
      client,
      log.record_topic,
      p,
      0,
    ))
    use newest <- result.try(newest_in(
      client,
      p,
      int.max(0, high_watermark - lookback),
      high_watermark,
      None,
    ))
    Ok(later(best, newest))
  })
}

fn newest_in(
  client: log.Client,
  partition: Int,
  offset: Int,
  high_watermark: Int,
  best: Option(Int),
) -> Result(Option(Int), String) {
  case offset >= high_watermark {
    True -> Ok(best)
    False -> {
      use #(_, messages) <- result.try(log.fetch(
        client,
        log.record_topic,
        partition,
        offset,
      ))
      case list.last(messages) {
        Error(_) -> Ok(best)
        Ok(last) ->
          newest_in(
            client,
            partition,
            last.offset + 1,
            high_watermark,
            list.fold(messages, best, fn(best, m) {
              later(best, option.from_result(time_us(m)))
            }),
          )
      }
    }
  }
}

fn time_us(message: log.Message) -> Result(Int, Nil) {
  use raw <- result.try(bit_array.to_string(message.value))
  use env <- result.try(envelope.parse(raw) |> result.replace_error(Nil))
  case env.source == source {
    False -> Error(Nil)
    True ->
      decode.run(env.payload, decode.at(["time_us"], decode.int))
      |> result.replace_error(Nil)
  }
}

fn later(a: Option(Int), b: Option(Int)) -> Option(Int) {
  case a, b {
    Some(x), Some(y) -> Some(int.max(x, y))
    Some(_), None -> a
    None, _ -> b
  }
}
