//// What search engines read: robots.txt and the sitemaps.
////
//// Only contract pages worth landing on are listed: open, reserved for small
//// business, and not already promised to one company (`finder.listed`).
//// Industry pages are listed once they have enough of those to be useful.
//// Closed contracts drop out of the sitemap on the next request, and their
//// pages say `noindex`.

import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleam/uri
import pog
import vindor/api/finder
import wisp.{type Response}

/// The most URLs one sitemap file may hold (sitemaps.org).
pub const max_urls = 50_000

/// An industry page is listed and indexed once it has this many contracts.
/// Fewer than that and the page is too thin to be worth a search result.
pub const trade_min = 5

/// How long a sitemap may be cached: the contract list changes daily.
const sitemap_max_age = 86_400

pub fn robots(site: String) -> String {
  string.join(
    [
      "User-agent: *",
      "Allow: /",
      "Disallow: /join",
      "Disallow: /oauth/",
      "Disallow: /signout",
      "Disallow: /xrpc/",
      "",
      "Sitemap: " <> site <> "/sitemap.xml",
      "",
    ],
    "\n",
  )
}

/// How many contract sitemap files `count` contracts need. Always at least
/// one, so the index never points at nothing.
pub fn files_needed(count: Int, size: Int) -> Int {
  int.max(1, { count + size - 1 } / size)
}

/// The sitemap index: one file per `max_urls` contracts, then industries.
pub fn index(site: String, notice_files: Int, today: String) -> String {
  let entry = fn(path) {
    "<sitemap><loc>"
    <> xml(site <> path)
    <> "</loc><lastmod>"
    <> today
    <> "</lastmod></sitemap>"
  }
  string.concat([
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
    "<sitemapindex xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">",
    string.concat(
      int.range(from: notice_files, to: 0, with: [], run: fn(acc, n) {
        [entry("/sitemaps/notices-" <> int.to_string(n) <> ".xml"), ..acc]
      }),
    ),
    entry("/sitemaps/trades.xml"),
    "</sitemapindex>\n",
  ])
}

/// A sitemap file: absolute URLs, each with the day it last changed when
/// known.
pub fn urlset(entries: List(#(String, Option(String)))) -> String {
  string.concat([
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
    "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">",
    string.concat(
      list.map(entries, fn(entry) {
        string.concat([
          "<url><loc>",
          xml(entry.0),
          "</loc>",
          case option.then(entry.1, day) {
            Some(d) -> "<lastmod>" <> d <> "</lastmod>"
            None -> ""
          },
          "</url>",
        ])
      }),
    ),
    "</urlset>\n",
  ])
}

pub fn notice_url(site: String, notice_id: String) -> String {
  site <> "/notice/" <> uri.percent_encode(notice_id)
}

pub fn trade_url(site: String, code: String) -> String {
  site <> "/trade/" <> uri.percent_encode(code)
}

// --- handlers -------------------------------------------------------------------

pub fn robots_response(site: String) -> Response {
  wisp.response(200)
  |> wisp.set_header("content-type", "text/plain; charset=utf-8")
  |> wisp.set_header("cache-control", "public, max-age=86400")
  |> wisp.string_body(robots(site))
}

pub fn index_response(db: pog.Connection, site: String) -> Response {
  case finder.listed_count(db) {
    Error(_) -> wisp.internal_server_error()
    Ok(count) ->
      xml_response(index(site, files_needed(count, max_urls), finder.today()))
  }
}

/// `file` is the part of `notices-<n>.xml` after the dash. A number past
/// the last file is a 404, so a stale index never serves an empty file.
pub fn notices_response(
  db: pog.Connection,
  site: String,
  file: String,
) -> Response {
  let number = case string.split_once(file, ".xml") {
    Ok(#(n, "")) -> int.parse(n)
    _ -> Error(Nil)
  }
  case number {
    Ok(n) if n >= 1 ->
      case finder.listed(db, page: n, size: max_urls) {
        Error(_) -> wisp.internal_server_error()
        Ok([]) if n > 1 -> wisp.not_found()
        Ok(rows) ->
          rows
          |> list.map(fn(row) { #(notice_url(site, row.0), row.1) })
          |> urlset
          |> xml_response
      }
    _ -> wisp.not_found()
  }
}

pub fn trades_response(db: pog.Connection, site: String) -> Response {
  case finder.trades(db, min: trade_min) {
    Error(_) -> wisp.internal_server_error()
    Ok(trades) ->
      trades
      |> list.map(fn(t) { #(trade_url(site, t.code), t.latest) })
      |> urlset
      |> xml_response
  }
}

fn xml_response(body: String) -> Response {
  wisp.response(200)
  |> wisp.set_header("content-type", "application/xml; charset=utf-8")
  |> wisp.set_header(
    "cache-control",
    "public, max-age=" <> int.to_string(sitemap_max_age),
  )
  |> wisp.string_body(body)
}

// --- helpers --------------------------------------------------------------------

/// A YYYY-MM-DD day, or nothing: a malformed lastmod makes Google reject
/// the whole file.
fn day(value: String) -> Option(String) {
  let d = string.slice(value, 0, 10)
  case string.to_graphemes(d) {
    [y1, y2, y3, y4, "-", m1, m2, "-", d1, d2] ->
      case
        list.all([y1, y2, y3, y4, m1, m2, d1, d2], fn(g) {
          string.contains("0123456789", g)
        })
      {
        True -> Some(d)
        False -> None
      }
    _ -> None
  }
}

/// Escape text for an XML element.
pub fn xml(text: String) -> String {
  text
  |> string.replace("&", "&amp;")
  |> string.replace("<", "&lt;")
  |> string.replace(">", "&gt;")
  |> string.replace("\"", "&quot;")
  |> string.replace("'", "&apos;")
}
