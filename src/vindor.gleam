import argv
import gleam/bit_array
import gleam/dict
import gleam/erlang/process
import gleam/float
import gleam/http/request
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import mist
import simplifile
import stratus
import vindor/api/router
import vindor/consumer
import vindor/db
import vindor/envelope
import vindor/ingest/sam_opportunities
import vindor/ingest/usaspending
import vindor/jetstream
import vindor/log
import vindor/store
import vindor/views/who_subs
import wisp
import wisp/wisp_mist

pub fn main() -> Nil {
  case argv.load().arguments {
    ["fold-csv", path] -> fold_csv(path)
    ["ingest", "subawards", path] ->
      ingest_csv(path, log.subaward_topic, fn(row, now) {
        usaspending.row_to_envelope(row, observed_at: now)
        |> result.replace_error(Nil)
      })
    ["ingest", "opportunities", path] ->
      ingest_csv(path, log.opportunity_topic, fn(row, now) {
        sam_opportunities.row_to_envelope(row, observed_at: now)
        |> result.replace_error(Nil)
      })
    ["replay-subawards"] -> replay_subawards()
    ["seed", path] -> seed(path)
    ["serve"] -> serve(8080)
    ["consume"] -> consume(db.views, reset: False)
    ["consume", view] -> consume([view], reset: False)
    ["rebuild"] -> consume(db.views, reset: True)
    ["rebuild", view] -> consume([view], reset: True)
    ["jetstream-probe", collection, limit] ->
      case int.parse(limit) {
        Ok(n) -> jetstream_probe(collection, n)
        Error(_) -> io.println("limit must be an integer")
      }
    _ ->
      io.println(
        "usage:\n  gleam run -- fold-csv <All_Contracts_Subawards_*.csv>\n  gleam run -- ingest subawards <All_Contracts_Subawards_*.csv>\n  gleam run -- ingest opportunities <ContractOpportunitiesFullCSV.utf8.csv>\n  gleam run -- replay-subawards\n  gleam run -- seed seed/teaming.jsonl\n  gleam run -- serve   (XRPC on :8080)\n  gleam run -- consume [notices|subs|teaming]\n  gleam run -- rebuild [notices|subs|teaming]   (reset, then replay from offset 0)\n  gleam run -- jetstream-probe <collection> <event-limit>",
      )
  }
}

/// Dry run of the subaward pipeline without Kafka: CSV → envelope JSON →
/// parse back → who_subs fold. Proves the envelope round-trips and the view
/// handles real USAspending rows.
fn fold_csv(path: String) -> Nil {
  let assert Ok(csv) = simplifile.read(path)
  let assert Ok(rows) = usaspending.parse_csv(csv)
  let now = timestamp.to_rfc3339(timestamp.system_time(), calendar.utc_offset)
  list.each(rows, fn(row) {
    case usaspending.row_to_envelope(row, observed_at: now) {
      Error(_) -> io.println("skip: row without id")
      Ok(#(_key, raw)) -> {
        let assert Ok(env) = envelope.parse(raw)
        io.println(describe(who_subs.fold(env)))
      }
    }
  })
  io.println(int.to_string(list.length(rows)) <> " rows folded")
}

fn describe(op: who_subs.Op) -> String {
  case op {
    who_subs.Skip(reason) -> "skip: " <> reason
    who_subs.UpsertEdge(e) ->
      e.prime.name
      <> " → "
      <> e.sub.name
      <> "  $"
      <> int.to_string(float.truncate(e.amount))
      <> case e.suspect {
        Some(reason) -> "  [SUSPECT: " <> reason <> "]"
        None -> ""
      }
  }
}

/// Spike: connect to live Jetstream, filtered to one collection, and check
/// our event decoder against real traffic. Prints a few at-uris, then the
/// count of events that parsed vs. failed.
fn jetstream_probe(collection: String, limit: Int) -> Nil {
  let url =
    jetstream.subscribe_url(
      host: jetstream.default_host,
      collections: [collection],
      cursor: None,
    )
  // gleam_http only knows http/https; stratus upgrades https to wss.
  let assert Ok(req) = request.to(string.replace(url, "wss://", "https://"))
  let done = process.new_subject()
  let assert Ok(_) =
    stratus.new(req, #(0, 0))
    |> stratus.on_message(fn(state, msg, _conn) {
      let #(ok, bad) = state
      let state = case msg {
        stratus.Text(raw) ->
          case jetstream.parse(raw) {
            Ok(event) -> {
              case ok < 5 {
                True -> io.println("  " <> jetstream.key(event))
                False -> Nil
              }
              #(ok + 1, bad)
            }
            Error(e) -> {
              io.println("  FAILED: " <> string.inspect(e) <> " " <> raw)
              #(ok, bad + 1)
            }
          }
        _ -> state
      }
      case state.0 + state.1 >= limit {
        True -> {
          process.send(done, state)
          stratus.stop()
        }
        False -> stratus.continue(state)
      }
    })
    |> stratus.start
  case process.receive(done, 60_000) {
    Ok(#(ok, bad)) ->
      io.println(
        int.to_string(ok) <> " parsed, " <> int.to_string(bad) <> " failed",
      )
    Error(_) -> io.println("timed out waiting for events")
  }
}

fn connect() -> log.Client {
  let assert Ok(client) =
    log.connect(host: "localhost", port: 19_092, client_id: "vindor_cli")
  client
}

/// Append every CSV row to `topic` as an envelope. Re-running appends
/// duplicates; that's fine because views upsert by id.
fn ingest_csv(
  path: String,
  topic: String,
  to_envelope: fn(dict.Dict(String, String), String) ->
    Result(#(String, String), Nil),
) -> Nil {
  let assert Ok(csv) = simplifile.read(path)
  let assert Ok(rows) = usaspending.parse_csv(csv)
  let now = timestamp.to_rfc3339(timestamp.system_time(), calendar.utc_offset)
  let client = connect()
  let #(produced, rejected) =
    list.fold(rows, #(0, 0), fn(acc, row) {
      case to_envelope(row, now) {
        Error(_) -> #(acc.0, acc.1 + 1)
        Ok(#(key, value)) -> {
          let assert Ok(Nil) = log.produce(client, topic, key, value)
          #(acc.0 + 1, acc.1)
        }
      }
    })
  io.println(
    int.to_string(produced)
    <> " envelopes appended to "
    <> topic
    <> " ("
    <> int.to_string(rejected)
    <> " rows rejected)",
  )
}

/// Kappa replay: read every partition of `gov.subaward.v1` from offset 0
/// and fold into the who-subs view (in memory for now; Postgres next).
fn replay_subawards() -> Nil {
  let client = connect()
  let assert Ok(partitions) = log.partitions(client, log.subaward_topic)
  let #(messages, edges) =
    int.range(from: 0, to: partitions, with: #(0, dict.new()), run: fn(acc, p) {
      replay_partition(client, p, 0, acc)
    })
  let suspect =
    dict.values(edges)
    |> list.count(fn(e: who_subs.Edge) { option.is_some(e.suspect) })
  io.println(
    int.to_string(messages)
    <> " messages replayed from "
    <> int.to_string(partitions)
    <> " partitions → "
    <> int.to_string(dict.size(edges))
    <> " unique edges ("
    <> int.to_string(suspect)
    <> " suspect)",
  )
}

fn replay_partition(
  client: log.Client,
  partition: Int,
  offset: Int,
  acc: #(Int, dict.Dict(String, who_subs.Edge)),
) -> #(Int, dict.Dict(String, who_subs.Edge)) {
  let assert Ok(#(high_watermark, messages)) =
    log.fetch(client, log.subaward_topic, partition, offset)
  let acc =
    list.fold(messages, acc, fn(acc, message) {
      let assert Ok(raw) = bit_array.to_string(message.value)
      let #(count, edges) = acc
      let edges = case envelope.parse(raw) {
        Ok(env) ->
          case who_subs.fold(env) {
            who_subs.UpsertEdge(edge) -> dict.insert(edges, edge.id, edge)
            who_subs.Skip(_) -> edges
          }
        Error(_) -> edges
      }
      #(count + 1, edges)
    })
  let next = case list.last(messages) {
    Ok(last) -> last.offset + 1
    Error(_) -> high_watermark
  }
  case next < high_watermark {
    True -> replay_partition(client, partition, next, acc)
    False -> acc
  }
}

/// Bring Postgres views up to date with the log. With `reset`, empty them
/// first so they are rebuilt from offset 0 (the Kappa reprocessing path).
fn consume(views: List(String), reset reset: Bool) -> Nil {
  let assert Ok(pg) = db.connect()
  let assert Ok(Nil) = db.migrate(pg)
  let client = connect()
  list.each(views, fn(view) {
    let #(topic, apply) = case view {
      "notices" -> #(log.opportunity_topic, store.apply_notice)
      "subs" -> #(log.subaward_topic, store.apply_sub)
      "teaming" -> #(log.record_topic, store.apply_teaming)
      other -> panic as { "unknown view " <> other }
    }
    case reset {
      True -> {
        let assert Ok(Nil) = db.reset_view(pg, view)
        Nil
      }
      False -> Nil
    }
    case consumer.catch_up(pg, client, view:, topic:, apply:) {
      Ok(stats) ->
        io.println(
          view
          <> ": "
          <> int.to_string(stats.messages)
          <> " messages from "
          <> topic
          <> case stats.undecodable {
            0 -> ""
            n -> " (" <> int.to_string(n) <> " undecodable)"
          },
        )
      Error(e) -> io.println(view <> ": FAILED " <> e)
    }
  })
}

/// Append Jetstream-shaped events from a JSONL file to `at.record.v1`, as
/// if they had arrived from the network. Used for synthetic demo data.
fn seed(path: String) -> Nil {
  let assert Ok(contents) = simplifile.read(path)
  let now = timestamp.to_rfc3339(timestamp.system_time(), calendar.utc_offset)
  let client = connect()
  let lines =
    string.split(contents, "\n")
    |> list.filter(fn(line) { string.trim(line) != "" })
  list.each(lines, fn(line) {
    let assert Ok(event) = jetstream.parse(line)
    let key = jetstream.key(event)
    let value =
      envelope.wrap_raw(
        source: "seed",
        kind: "jetstream",
        id: key,
        observed_at: now,
        raw_payload: line,
      )
    let assert Ok(Nil) = log.produce(client, log.record_topic, key, value)
  })
  io.println(
    int.to_string(list.length(lines))
    <> " events appended to "
    <> log.record_topic,
  )
}

/// Serve the XRPC query endpoints over the Postgres views.
fn serve(port: Int) -> Nil {
  wisp.configure_logger()
  let assert Ok(pg) = db.connect()
  let assert Ok(_) =
    wisp_mist.handler(router.handle(_, pg), wisp.random_string(64))
    |> mist.new
    |> mist.port(port)
    |> mist.start
  io.println("listening on http://localhost:" <> int.to_string(port))
  process.sleep_forever()
}
