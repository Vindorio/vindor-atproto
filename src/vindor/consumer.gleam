//// Consume a Kafka topic into a Postgres view.
////
//// Each fetched batch is applied in one transaction together with the
//// view's new offset, so a crash mid-batch rolls back both: the view never
//// double-applies or skips an event. Because the source topics keep data
//// forever, resetting the offsets to 0 rebuilds the view from scratch.

import gleam/bit_array
import gleam/dynamic/decode
import gleam/int
import gleam/list
import gleam/result
import pog
import vindor/db
import vindor/envelope.{type Envelope}
import vindor/log

/// Apply one envelope to the view inside the batch transaction.
pub type Apply =
  fn(pog.Connection, Envelope) -> Result(Nil, pog.QueryError)

pub type Stats {
  Stats(messages: Int, undecodable: Int)
}

/// Consume every partition of `topic` until caught up with the high
/// watermark. Safe to call repeatedly: it resumes from stored offsets.
pub fn catch_up(
  db: pog.Connection,
  client: log.Client,
  view view: String,
  topic topic: String,
  apply apply: Apply,
) -> Result(Stats, String) {
  use partitions <- result.try(log.partitions(client, topic))
  int.range(from: 0, to: partitions, with: Ok(Stats(0, 0)), run: fn(acc, p) {
    use stats <- result.try(acc)
    use offset <- result.try(stored_offset(db, view, topic, p))
    consume_partition(db, client, view, topic, p, offset, apply, stats)
  })
}

fn consume_partition(
  db: pog.Connection,
  client: log.Client,
  view: String,
  topic: String,
  partition: Int,
  offset: Int,
  apply: Apply,
  stats: Stats,
) -> Result(Stats, String) {
  use #(high_watermark, messages) <- result.try(log.fetch(
    client,
    topic,
    partition,
    offset,
  ))
  case messages {
    [] -> Ok(stats)
    _ -> {
      let next = case list.last(messages) {
        Ok(last) -> last.offset + 1
        Error(_) -> offset
      }
      use undecodable <- result.try(
        pog.transaction(db, fn(tx) {
          use undecodable <- result.try(
            list.try_fold(messages, 0, fn(bad, message) {
              case decode_message(message) {
                Ok(env) -> apply(tx, env) |> result.replace(bad)
                Error(_) -> Ok(bad + 1)
              }
            }),
          )
          use _ <- result.try(store_offset(tx, view, topic, partition, next))
          Ok(undecodable)
        })
        |> result.map_error(fn(e) {
          "batch at "
          <> topic
          <> "/"
          <> int.to_string(partition)
          <> "@"
          <> int.to_string(offset)
          <> " failed: "
          <> describe(e)
        }),
      )
      let stats =
        Stats(
          messages: stats.messages + list.length(messages),
          undecodable: stats.undecodable + undecodable,
        )
      case next < high_watermark {
        True ->
          consume_partition(
            db,
            client,
            view,
            topic,
            partition,
            next,
            apply,
            stats,
          )
        False -> Ok(stats)
      }
    }
  }
}

fn decode_message(message: log.Message) -> Result(Envelope, Nil) {
  use raw <- result.try(bit_array.to_string(message.value))
  envelope.parse(raw) |> result.replace_error(Nil)
}

fn stored_offset(
  db: pog.Connection,
  view: String,
  topic: String,
  partition: Int,
) -> Result(Int, String) {
  pog.query(
    "select next_offset from view_offsets
     where view = $1 and topic = $2 and partition = $3",
  )
  |> pog.parameter(pog.text(view))
  |> pog.parameter(pog.text(topic))
  |> pog.parameter(pog.int(partition))
  |> pog.returning(decode.at([0], decode.int))
  |> pog.execute(db)
  |> result.map(fn(r) {
    case r.rows {
      [offset, ..] -> offset
      [] -> 0
    }
  })
  |> result.map_error(fn(e) { "reading offset: " <> describe_query(e) })
}

fn store_offset(
  tx: pog.Connection,
  view: String,
  topic: String,
  partition: Int,
  next: Int,
) -> Result(Nil, pog.QueryError) {
  db.exec(
    tx,
    "insert into view_offsets (view, topic, partition, next_offset)
     values ($1, $2, $3, $4)
     on conflict (view, topic, partition)
     do update set next_offset = excluded.next_offset",
    [pog.text(view), pog.text(topic), pog.int(partition), pog.int(next)],
  )
}

fn describe(e: pog.TransactionError(pog.QueryError)) -> String {
  case e {
    pog.TransactionRolledBack(q) -> describe_query(q)
    pog.TransactionQueryError(q) -> describe_query(q)
  }
}

pub fn describe_query(e: pog.QueryError) -> String {
  case e {
    pog.ConstraintViolated(message:, ..) -> "constraint: " <> message
    pog.PostgresqlError(code:, message:, ..) -> code <> " " <> message
    pog.UnexpectedArgumentCount(expected:, got:) ->
      "expected "
      <> int.to_string(expected)
      <> " args, got "
      <> int.to_string(got)
    pog.UnexpectedArgumentType(expected:, got:) ->
      "expected arg " <> expected <> ", got " <> got
    pog.UnexpectedResultType(_) -> "unexpected result type"
    pog.QueryTimeout -> "query timeout"
    pog.ConnectionUnavailable -> "connection unavailable"
  }
}
