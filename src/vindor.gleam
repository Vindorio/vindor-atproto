import argv
import envoy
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
import gleam/set
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import mist
import pog
import simplifile
import stratus
import vindor/api/finder
import vindor/api/router
import vindor/auth/oauth
import vindor/auth/sessions
import vindor/auth/vault
import vindor/breakin
import vindor/consumer
import vindor/db
import vindor/envelope
import vindor/ingest/jetstream_live
import vindor/ingest/sam_opportunities
import vindor/ingest/state
import vindor/ingest/usaspending
import vindor/jetstream
import vindor/log
import vindor/picks as post_drafts
import vindor/reference
import vindor/setaside
import vindor/signals
import vindor/stats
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
      ingest_opportunities(path, append: True)
    ["ingest", "opportunities", path, "--mark-seen"] ->
      ingest_opportunities(path, append: False)
    ["replay-subawards"] -> replay_subawards()
    ["seed", path] -> seed(path)
    ["serve"] -> serve(8080, live: True)
    ["serve", "--offline"] -> serve(8080, live: False)
    ["load-reference"] -> {
      let assert Ok(pg) = db.connect()
      let assert Ok(Nil) = reference.ensure(pg, reference_directory())
      io.println("reference data loaded")
    }
    ["picks", ..flags] -> picks(flags)
    ["numbers", ..trades] -> numbers(trades)
    ["stats"] -> stats()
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
        "usage:\n  gleam run -- fold-csv <All_Contracts_Subawards_*.csv>\n  gleam run -- ingest subawards <All_Contracts_Subawards_*.csv>\n  gleam run -- ingest opportunities <ContractOpportunitiesFullCSV.utf8.csv> [--mark-seen]\n  gleam run -- replay-subawards\n  gleam run -- seed seed/teaming.jsonl\n  gleam run -- serve [--offline]   (site and XRPC on :8080; --offline skips Jetstream)\n  gleam run -- picks --trade <words> [--state TX] [--cert sdvosb] [--count 3]   (post drafts for today's best first-timer contracts)\n  gleam run -- numbers <trade> [<trade> ...]   (today's counts per trade, for a numbers post)\n  gleam run -- stats   (arrivals, members and posts per source)\n  gleam run -- consume [notices|subs|teaming]\n  gleam run -- rebuild [notices|subs|teaming]   (reset, then replay from offset 0)\n  gleam run -- jetstream-probe <collection> <event-limit>",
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
  // Defaults match docker-compose.yml; a deployment overrides them.
  let host = envoy.get("VINDOR_KAFKA_HOST") |> result.unwrap("localhost")
  let port =
    envoy.get("VINDOR_KAFKA_PORT")
    |> result.try(int.parse)
    |> result.unwrap(19_092)
  let assert Ok(client) = log.connect(host:, port:, client_id: "vindor_cli")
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

/// Ingest a SAM.gov opportunities snapshot. Only notices that are new or
/// changed since the last run are appended, and notices that have dropped
/// out of the extract get an `opportunity_gone` event. With `append` off
/// nothing is written to the log: the snapshot is only recorded as seen
/// (for a snapshot that was already ingested before this bookkeeping existed).
fn ingest_opportunities(path: String, append append: Bool) -> Nil {
  let assert Ok(csv) = simplifile.read(path)
  let assert Ok(rows) = usaspending.parse_csv(csv)
  let now = timestamp.to_rfc3339(timestamp.system_time(), calendar.utc_offset)
  let assert Ok(pg) = db.connect()
  let assert Ok(Nil) = state.migrate(pg)
  let topic = log.opportunity_topic
  let assert Ok(seen) = state.load(pg, topic)
  let client = connect()
  let produce = fn(message: #(String, String)) {
    case append {
      True -> {
        let assert Ok(Nil) = log.produce(client, topic, message.0, message.1)
        Nil
      }
      False -> Nil
    }
  }
  let #(current, changed, rejected) =
    list.fold(rows, #(set.new(), [], 0), fn(acc, row) {
      // Hash the envelope without its timestamp, so the same row hashes the
      // same every day.
      case sam_opportunities.row_to_envelope(row, observed_at: "") {
        Error(_) -> #(acc.0, acc.1, acc.2 + 1)
        Ok(#(key, stable)) -> {
          let hash = state.hash(stable)
          let current = set.insert(acc.0, key)
          case dict.get(seen, key) == Ok(hash) {
            True -> #(current, acc.1, acc.2)
            False -> {
              let assert Ok(message) =
                sam_opportunities.row_to_envelope(row, observed_at: now)
              produce(message)
              #(current, [#(key, hash), ..acc.1], acc.2)
            }
          }
        }
      }
    })
  let assert Ok(Nil) = state.save(pg, topic, changed)
  let gone =
    dict.keys(seen) |> list.filter(fn(key) { !set.contains(current, key) })
  // A truncated download looks like thousands of notices vanishing. Refuse
  // to retire more than a fifth of what we know in one run.
  let retired = case list.length(gone) * 5 > dict.size(seen) {
    True -> {
      io.println(
        "WARNING: "
        <> int.to_string(list.length(gone))
        <> " notices missing from this snapshot, too many to believe; none retired",
      )
      0
    }
    False -> {
      list.each(gone, fn(key) {
        produce(sam_opportunities.gone_envelope(id: key, observed_at: now))
      })
      let assert Ok(Nil) = state.forget(pg, topic, gone)
      list.length(gone)
    }
  }
  io.println(
    int.to_string(list.length(rows))
    <> " notices in snapshot: "
    <> int.to_string(list.length(changed))
    <> " new or changed, "
    <> int.to_string(retired)
    <> " gone, "
    <> int.to_string(rejected)
    <> " rejected"
    <> case append {
      True -> " → " <> topic
      False -> " (recorded as seen; nothing appended)"
    },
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

/// Where a view is being folded.
type Target {
  InPlace
  /// A rebuild copy, swapped in once caught up.
  Shadow(pog.Connection)
}

/// Bring Postgres views up to date with the log. With `reset`, empty them
/// first so they are rebuilt from offset 0 (the Kappa reprocessing path).
fn consume(views: List(String), reset reset: Bool) -> Nil {
  let assert Ok(pg) = db.connect()
  let assert Ok(Nil) = db.migrate(pg)
  let client = connect()
  list.each(views, fn(view) {
    let #(topic, apply) = view_source(view)
    // Notices back the public contract pages, so they are rebuilt in a copy
    // and swapped in; the other views are small enough to empty and refill.
    let target = case reset, view {
      True, "notices" -> {
        let assert Ok(shadow) = db.connect_shadow()
        let assert Ok(Nil) = db.start_shadow(pg, shadow)
        Shadow(shadow)
      }
      True, _ -> {
        let assert Ok(Nil) = db.reset_view(pg, view)
        InPlace
      }
      False, _ -> InPlace
    }
    let into = case target {
      Shadow(shadow) -> shadow
      InPlace -> pg
    }
    let folded = consumer.catch_up(into, client, view:, topic:, apply:)
    let folded = case folded, target {
      Ok(stats), Shadow(_) ->
        db.swap_shadow(pg)
        |> result.map_error(fn(e) { "swap: " <> consumer.describe_query(e) })
        |> result.replace(stats)
      _, _ -> folded
    }
    case folded {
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

/// Serve the finder site and the XRPC query endpoints over the Postgres
/// views. With `live`, also ingest our records from Jetstream and keep the
/// teaming view following the log, so a member's post shows up on its own.
fn serve(port: Int, live live: Bool) -> Nil {
  wisp.configure_logger()
  let assert Ok(pg) = db.connect()
  let assert Ok(Nil) = db.migrate(pg)
  let assert Ok(Nil) = sessions.migrate(pg)
  let assert Ok(Nil) = stats.migrate(pg)
  let assert Ok(Nil) = reference.ensure(pg, reference_directory())
  let assert Ok(static) = wisp.priv_directory("vindor")
  // VINDOR_PUBLIC_URL (e.g. https://vindor.io) switches sign-in from the
  // localhost development client to the hosted one.
  let oauth_config =
    oauth.config(
      option.from_result(envoy.get("VINDOR_PUBLIC_URL")),
      port,
      envoy.get("VINDOR_OAUTH_SCOPE") |> result.unwrap(oauth.default_scope()),
    )
  // Sessions are signed with this; without a fixed key every restart signs
  // everyone out.
  let secret =
    envoy.get("VINDOR_SECRET_KEY") |> result.unwrap(wisp.random_string(64))
  let ctx =
    router.Context(
      db: pg,
      static: static <> "/static",
      oauth: oauth_config,
      keys: vault.from_secret(secret),
      site: site("http://127.0.0.1:" <> int.to_string(port)),
    )
  let assert Ok(_) =
    wisp_mist.handler(router.handle(_, ctx), secret)
    |> mist.new
    // Loopback unless told otherwise: in a container it has to be 0.0.0.0
    // for the proxy in front to reach it.
    |> mist.bind(envoy.get("VINDOR_BIND") |> result.unwrap("127.0.0.1"))
    |> mist.port(port)
    |> mist.start
  io.println("listening on http://127.0.0.1:" <> int.to_string(port))
  case live {
    False -> Nil
    True -> {
      let client = connect()
      process.spawn(fn() { jetstream_live.run(client, pg) })
      process.spawn(fn() {
        jetstream_live.supervise("teaming view", fn() {
          follow(pg, client, "teaming", every: 1500)
        })
      })
      // Government data changes once a day; `scripts/refresh.sh` appends it
      // and these pick it up.
      process.spawn(fn() {
        jetstream_live.supervise("notices view", fn() {
          follow(pg, client, "notices", every: 30_000)
        })
      })
      Nil
    }
  }
  process.sleep_forever()
}

/// Post drafts: today's strongest first-timer contracts for one trade, as a
/// Bluesky post and a Reddit reply each. Nothing is posted; a person
/// copies the text.
fn picks(flags: List(String)) -> Nil {
  case flag(flags, "--trade") {
    None -> io.println("picks needs --trade, e.g. --trade janitorial")
    Some(trade) -> {
      let state = flag(flags, "--state") |> option.map(string.uppercase)
      let count =
        flag(flags, "--count")
        |> option.then(fn(n) { option.from_result(int.parse(n)) })
        |> option.unwrap(3)
      let certifications = case flag(flags, "--cert") {
        Some(cert) -> [string.lowercase(cert)]
        None -> ["small"]
      }
      let assert Ok(pg) = db.connect()
      let assert Ok(results) =
        finder.find(
          pg,
          finder.Params(
            q: Some(trade),
            naics: [],
            state:,
            certifications:,
            limit: 200,
          ),
        )
      let site = site("https://vindor.io")
      let chosen =
        results.found
        |> list.filter(post_drafts.worth_posting)
        |> list.filter(post_drafts.on_topic(_, results.terms))
        |> list.filter(fn(f) { state == None || f.notice.state == state })
        |> list.take(count)
      case chosen {
        [] ->
          io.println(
            "No small-business set-aside naming \""
            <> trade
            <> "\" in its title is open with "
            <> int.to_string(post_drafts.min_days)
            <> "+ days left"
            <> case state {
              Some(code) -> " in " <> code <> ". Try without --state."
              None -> "."
            },
          )
        _ ->
          list.each(chosen, fn(found) {
            let n = found.notice
            let bluesky =
              post_drafts.bluesky(
                n,
                Some(found),
                post_drafts.link(site, n.notice_id, Some("bluesky")),
              )
            io.println(
              string.concat([
                "\n================================================================\n",
                n.title,
                "\n",
                option.unwrap(n.link, ""),
                "\n\n--- Bluesky (",
                int.to_string(string.length(bluesky)),
                " of ",
                int.to_string(post_drafts.max_post),
                " characters) ---\n",
                bluesky,
                "\n\n--- Reddit reply ---\n",
                post_drafts.reddit(
                  n,
                  found,
                  post_drafts.link(site, n.notice_id, Some("reddit")),
                ),
              ]),
            )
          })
      }
    }
  }
}

/// Today's counts for a numbers post: per trade, how many contracts are
/// open for offers, how many of those are reserved for small businesses,
/// and how many of those never mention past performance.
fn numbers(trades: List(String)) -> Nil {
  let assert Ok(pg) = db.connect()
  io.println(
    "trade: open for offers / reserved for small businesses / of those, no mention of past performance",
  )
  list.each(trades, fn(trade) {
    let assert Ok(results) =
      finder.find(
        pg,
        finder.Params(
          q: Some(trade),
          naics: [],
          state: None,
          certifications: [],
          limit: 1000,
        ),
      )
    let open =
      list.filter(results.found, fn(f) { f.stage == breakin.BidNow })
      |> list.map(fn(f) { f.notice })
    let reserved =
      list.filter(open, fn(n) {
        case n.set_aside {
          Some(code) ->
            !list.contains(breakin.sole_source_codes, code)
            && result.unwrap(setaside.accepted(code), []) != []
          None -> False
        }
      })
    let no_track_record =
      list.filter(reserved, fn(n) {
        !n.signals.past_performance
        && n.signals.text_length >= signals.enough_text
      })
    io.println(
      trade
      <> ": "
      <> int.to_string(list.length(open))
      <> " / "
      <> int.to_string(list.length(reserved))
      <> " / "
      <> int.to_string(list.length(no_track_record))
      // Say what was counted, so the post can word it accurately.
      <> case results.industries {
        [] -> "   (title matches only)"
        industries ->
          "   (counted: "
          <> string.join(list.map(industries, fn(i) { i.1 }), "; ")
          <> ")"
      },
    )
  })
}

/// Which posts bring members: arrivals on tagged links, members whose first
/// sign-in came from each source, and the posts those members have up.
fn stats() -> Nil {
  let assert Ok(pg) = db.connect()
  let assert Ok(Nil) = stats.migrate(pg)
  let assert Ok(rows) = stats.report(pg)
  let cell = fn(text: String, width: Int) { string.pad_end(text, width, " ") }
  io.println(
    cell("source", 16) <> cell("arrivals", 10) <> cell("members", 10) <> "posts",
  )
  case rows {
    [] -> io.println("(nothing recorded yet)")
    _ ->
      list.each(rows, fn(row) {
        io.println(
          cell(row.source, 16)
          <> cell(int.to_string(row.landings), 10)
          <> cell(int.to_string(row.members), 10)
          <> int.to_string(row.posts),
        )
      })
  }
}

/// The value after `name` in a list of command-line flags.
fn flag(flags: List(String), name: String) -> option.Option(String) {
  case flags {
    [first, value, ..] if first == name -> Some(value)
    [_, ..rest] -> flag(rest, name)
    [] -> None
  }
}

/// Where the site lives, without a trailing slash: VINDOR_PUBLIC_URL, or
/// `default` when that isn't set.
fn site(default: String) -> String {
  let url = envoy.get("VINDOR_PUBLIC_URL") |> result.unwrap(default)
  case string.ends_with(url, "/") {
    True -> string.drop_end(url, 1)
    False -> url
  }
}

fn reference_directory() -> String {
  let assert Ok(priv) = wisp.priv_directory("vindor")
  priv <> "/reference"
}

/// Keep one view caught up with its topic.
fn follow(
  pg: pog.Connection,
  client: log.Client,
  view: String,
  every interval: Int,
) -> Nil {
  let #(topic, apply) = view_source(view)
  let assert Ok(_) = consumer.catch_up(pg, client, view:, topic:, apply:)
  process.sleep(interval)
  follow(pg, client, view, every: interval)
}

fn view_source(view: String) -> #(String, consumer.Apply) {
  case view {
    "notices" -> #(log.opportunity_topic, store.apply_notice)
    "subs" -> #(log.subaward_topic, store.apply_sub)
    "teaming" -> #(log.record_topic, store.apply_teaming)
    other -> panic as { "unknown view " <> other }
  }
}
