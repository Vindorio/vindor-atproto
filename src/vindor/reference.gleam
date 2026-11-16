//// Reference data: the Census Bureau's NAICS 2022 index, which maps about
//// twenty thousand plain phrases ("office cleaning services") to industry
//// codes, and the official title of each code.
////
//// This is how "what do you do?" becomes an industry code without the
//// searcher knowing what NAICS is. The files in `priv/reference/` are
//// converted from the spreadsheets at https://www.census.gov/naics/ and
//// loaded into Postgres once, when the tables are empty.

import gleam/dynamic/decode
import gleam/list
import gleam/result
import gleam/string
import pog
import simplifile
import vindor/db

const schema = [
  "create table if not exists naics_index (
    code text not null, phrase text not null,
    tsv tsvector generated always as (to_tsvector('english', phrase)) stored)",
  "create index if not exists naics_index_tsv on naics_index using gin (tsv)",
  "create table if not exists naics_titles (
    code text primary key, title text not null)",
]

/// Create the tables and load them from `directory` if they are empty.
pub fn ensure(pg: pog.Connection, directory: String) -> Result(Nil, String) {
  use _ <- result.try(
    list.try_each(schema, fn(sql) { db.exec(pg, sql, []) })
    |> result.replace_error("could not create reference tables"),
  )
  use _ <- result.try(load(
    pg,
    table: "naics_index",
    columns: "code, phrase",
    path: directory <> "/naics_index_2022.tsv",
  ))
  load(
    pg,
    table: "naics_titles",
    columns: "code, title",
    path: directory <> "/naics_titles_2022.tsv",
  )
}

fn load(
  pg: pog.Connection,
  table table: String,
  columns columns: String,
  path path: String,
) -> Result(Nil, String) {
  use empty <- result.try(
    pog.query("select not exists (select 1 from " <> table <> ")")
    |> pog.returning(decode.at([0], decode.bool))
    |> pog.execute(pg)
    |> result.map(fn(r) { r.rows == [True] })
    |> result.replace_error("could not read " <> table),
  )
  case empty {
    False -> Ok(Nil)
    True -> {
      use contents <- result.try(
        simplifile.read(path) |> result.replace_error("could not read " <> path),
      )
      let rows =
        string.split(contents, "\n")
        |> list.filter_map(string.split_once(_, "\t"))
      db.exec(
        pg,
        "insert into "
          <> table
          <> " ("
          <> columns
          <> ") select * from unnest($1::text[], $2::text[])
             on conflict do nothing",
        [
          pog.array(pog.text, list.map(rows, fn(row) { row.0 })),
          pog.array(pog.text, list.map(rows, fn(row) { row.1 })),
        ],
      )
      |> result.replace_error("could not load " <> table)
    }
  }
}
