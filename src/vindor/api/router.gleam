//// The AppView's HTTP surface: XRPC query endpoints defined in
//// `lexicons/io/vindor/teaming/{searchPartners,getNotice}.json`.
//// Writes never come through here: users write records to their own PDS,
//// and we read them back off the firehose.

import gleam/http
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/uri
import pog
import simplifile
import vindor/api/account
import vindor/api/finder
import vindor/api/pages
import vindor/api/search
import vindor/api/seo
import vindor/auth/oauth
import vindor/auth/vault.{type Vault}
import vindor/stats
import wisp.{type Request, type Response}

pub type Context {
  Context(
    db: pog.Connection,
    /// Directory holding index.html, app.css and app.js.
    static: String,
    oauth: oauth.Config,
    /// Seals members' tokens before they are stored.
    keys: Vault,
    /// Where this site lives, e.g. "https://vindor.io", with no trailing
    /// slash. Share links and preview images have to be absolute.
    site: String,
  )
}

pub fn handle(request: Request, ctx: Context) -> Response {
  let db = ctx.db
  use <- wisp.log_request(request)
  use <- wisp.serve_static(request, under: "/static", from: ctx.static)
  use <- arrivals(request, db)
  case wisp.path_segments(request) {
    [] -> home(request, ctx)
    ["notice", id] -> notice_page(request, ctx, id)
    ["trade", code] -> trade_page(request, ctx, code)
    ["robots.txt"] -> seo.robots_response(ctx.site)
    ["sitemap.xml"] -> seo.index_response(db, ctx.site)
    ["sitemaps", "trades.xml"] -> seo.trades_response(db, ctx.site)
    ["sitemaps", "notices-" <> file] -> seo.notices_response(db, ctx.site, file)
    ["join"] ->
      case request.method {
        http.Post -> account.join(request, db, ctx.keys, ctx.oauth)
        _ -> account.join_page(request, db, ctx.keys, ctx.oauth)
      }
    ["signout"] -> account.signout(request, db, ctx.keys)
    ["oauth", "login"] -> account.login(request, db, ctx.keys, ctx.oauth)
    ["oauth", "callback"] -> account.callback(request, db, ctx.keys, ctx.oauth)
    ["oauth", "client-metadata.json"] -> ok(oauth.client_metadata(ctx.oauth))
    ["xrpc", ..] -> cors(xrpc(request, db))
    _ -> wisp.html_response(pages.not_found(), 404)
  }
}

/// Links we post carry `?from=reddit` and the like. Count the arrival, and
/// remember the first source a visitor came from until they sign in.
fn arrivals(
  request: Request,
  db: pog.Connection,
  next: fn() -> Response,
) -> Response {
  let response = next()
  let tagged =
    first(wisp.get_query(request), "from")
    |> option.to_result(Nil)
    |> result.try(stats.clean)
  case tagged, request.method {
    Ok(source), http.Get -> {
      // Counting is best effort: a failed count never fails the page.
      let _ = stats.record_landing(db, source)
      case wisp.get_cookie(request, stats.cookie, wisp.PlainText) {
        Ok(_) -> response
        Error(_) ->
          wisp.set_cookie(
            response,
            request,
            stats.cookie,
            source,
            wisp.PlainText,
            60 * 60 * 24 * 30,
          )
      }
    }
    _, _ -> response
  }
}

/// The finder page. The page itself is static; only its title and summary
/// are filled in here, so a shared link to a search previews as what the
/// search found.
fn home(request: Request, ctx: Context) -> Response {
  let params = finder_params(request, preview_limit)
  let query = wisp.get_query(request)
  let preview = case params.q {
    None -> None
    Some(_) ->
      finder.find(ctx.db, params)
      |> option.from_result
      |> option.then(pages.search_preview(_, params.state, preview_limit))
  }
  let #(title, description) =
    option.unwrap(preview, #(pages.home_title, pages.home_description))
  // The preview describes a search, so its address keeps the search and
  // drops everything else (such as the `from` tag).
  let search =
    list.filter(query, fn(kv) {
      option.is_some(preview)
      && list.contains(["q", "state", "certifications"], kv.0)
    })
  let url = case search {
    [] -> ctx.site <> "/"
    _ -> ctx.site <> "/?" <> uri.query_to_string(search)
  }
  let meta =
    pages.head_meta(
      title:,
      description:,
      social: Some(pages.Social(url:, image: pages.card_image(ctx.site))),
      // Searches are endless combinations of words; only the plain finder
      // is a page search engines should list.
      index: params.q == None,
    )
  case simplifile.read(ctx.static <> "/index.html") {
    Error(_) -> wisp.internal_server_error()
    Ok(html) -> wisp.html_response(with_meta(html, meta), 200)
  }
}

/// How many results a search preview counts before it says "100+".
const preview_limit = 100

/// Swap what sits between the `<!--meta-->` markers in index.html.
fn with_meta(html: String, meta: String) -> String {
  let filled = {
    use #(before, rest) <- result.try(string.split_once(html, "<!--meta-->"))
    use #(_, after) <- result.try(string.split_once(rest, "<!--/meta-->"))
    Ok(before <> meta <> after)
  }
  result.unwrap(filled, html)
}

fn xrpc(request: Request, db: pog.Connection) -> Response {
  case wisp.path_segments(request) {
    ["xrpc", "io.vindor.breakin.findNotices"] -> find_notices(request, db)
    ["xrpc", "io.vindor.teaming.searchPartners"] -> search_partners(request, db)
    ["xrpc", "io.vindor.teaming.getNotice"] -> get_notice(request, db)
    _ -> xrpc_error(404, "MethodNotImplemented", "unknown method")
  }
}

/// The query endpoints are public and read-only: any site may call them.
fn cors(response: Response) -> Response {
  wisp.set_header(response, "access-control-allow-origin", "*")
}

fn finder_params(request: Request, default_limit: Int) -> finder.Params {
  let params = wisp.get_query(request)
  finder.Params(
    q: first(params, "q"),
    naics: all(params, "naics"),
    state: first(params, "state") |> option.map(string.uppercase),
    certifications: all(params, "certifications"),
    limit: first(params, "limit")
      |> option.then(fn(s) { option.from_result(int.parse(s)) })
      |> option.unwrap(default_limit)
      |> int.clamp(1, 100),
  )
}

fn find_notices(request: Request, db: pog.Connection) -> Response {
  let params = finder_params(request, 25)
  case params.q, params.naics {
    None, [] -> xrpc_error(400, "InvalidRequest", "q or naics is required")
    _, _ ->
      case finder.find(db, params) {
        Error(_) -> xrpc_error(500, "InternalServerError", "query failed")
        Ok(results) -> ok(finder.results_json(results))
      }
  }
}

fn notice_page(request: Request, ctx: Context, id: String) -> Response {
  let db = ctx.db
  let params = finder_params(request, 25)
  let page = {
    use detail <- result.try(finder.detail(db, id, params))
    case detail {
      None -> Ok(None)
      Some(#(notice, found, comparables)) -> {
        use partners <- result.try(search.search_partners(
          db,
          pages.partner_params(id, params.certifications),
        ))
        Ok(
          Some(pages.NoticePage(
            notice:,
            found:,
            comparables:,
            members: partners.members,
            primes: partners.primes,
            context: list.filter(wisp.get_query(request), fn(kv) {
              kv.0 == "state" || kv.0 == "certifications"
            }),
            posted: first(wisp.get_query(request), "posted") == Some("1"),
            site: ctx.site,
          )),
        )
      }
    }
  }
  case page {
    Error(_) -> wisp.html_response(pages.not_found(), 500)
    Ok(None) -> wisp.html_response(pages.not_found(), 404)
    Ok(Some(page)) ->
      wisp.html_response(pages.notice(page), 200)
      |> cacheable(request, notice_max_age)
  }
}

fn trade_page(request: Request, ctx: Context, code: String) -> Response {
  case finder.trade(ctx.db, code) {
    Error(_) -> wisp.html_response(pages.not_found(), 500)
    Ok(None) -> wisp.html_response(pages.not_found(), 404)
    Ok(Some(#(trade, found, prices))) ->
      pages.TradePage(trade:, found:, prices:, site: ctx.site)
      |> pages.trade
      |> wisp.html_response(200)
      |> cacheable(request, trade_max_age)
  }
}

/// Seconds a contract page may be cached. Short, because a member's new
/// "looking for a teammate" post should show up soon.
const notice_max_age = 600

const trade_max_age = 3600

/// Let browsers and any CDN in front keep a page for a while, but only the
/// plain address: query strings carry the visitor's own state and the
/// `from` tag, which sets a cookie.
fn cacheable(response: Response, request: Request, max_age: Int) -> Response {
  case request.query {
    None | Some("") ->
      wisp.set_header(
        response,
        "cache-control",
        "public, max-age=" <> int.to_string(max_age),
      )
    Some(_) -> response
  }
}

fn search_partners(request: Request, db: pog.Connection) -> Response {
  let params = wisp.get_query(request)
  let limit =
    first(params, "limit")
    |> option.then(fn(s) { option.from_result(int.parse(s)) })
    |> option.unwrap(25)
    |> int.clamp(1, 100)
  let p =
    search.Params(
      notice: first(params, "notice"),
      naics: all(params, "naics"),
      states: all(params, "states"),
      seeking: first(params, "seeking"),
      certifications: all(params, "certifications"),
      q: first(params, "q"),
      limit:,
    )
  case search.search_partners(db, p) {
    Error(_) -> xrpc_error(500, "InternalServerError", "query failed")
    Ok(r) ->
      json.object(
        list.flatten([
          case r.notice {
            Some(n) -> [#("notice", search.notice_json(n))]
            None -> []
          },
          [
            #("members", json.array(r.members, search.member_json)),
            #("primes", json.array(r.primes, search.prime_json)),
          ],
        ]),
      )
      |> ok
  }
}

fn get_notice(request: Request, db: pog.Connection) -> Response {
  case first(wisp.get_query(request), "notice") {
    None -> xrpc_error(400, "InvalidRequest", "notice is required")
    Some(id) -> {
      let result = {
        use notice <- result.try(search.get_notice(db, id))
        use activity <- result.try(search.notice_activity(db, id))
        Ok(#(notice, activity))
      }
      case result {
        Error(_) -> xrpc_error(500, "InternalServerError", "query failed")
        Ok(#(None, _)) -> xrpc_error(400, "NotFound", "no such notice")
        Ok(#(Some(notice), #(posts, teams))) ->
          json.object([
            #("notice", search.notice_json(notice)),
            #("posts", json.array(posts, json.string)),
            #("teams", json.array(teams, json.string)),
          ])
          |> ok
      }
    }
  }
}

fn ok(body: json.Json) -> Response {
  wisp.json_response(json.to_string(body), 200)
}

/// XRPC error shape: {"error": ..., "message": ...}
fn xrpc_error(status: Int, error: String, message: String) -> Response {
  json.object([
    #("error", json.string(error)),
    #("message", json.string(message)),
  ])
  |> json.to_string
  |> wisp.json_response(status)
}

fn first(params: List(#(String, String)), key: String) -> Option(String) {
  list.key_find(params, key) |> option.from_result
}

/// XRPC encodes arrays as repeated keys: ?naics=541512&naics=541519
fn all(params: List(#(String, String)), key: String) -> List(String) {
  list.filter_map(params, fn(kv) {
    case kv.0 == key {
      True -> Ok(kv.1)
      False -> Error(Nil)
    }
  })
}
