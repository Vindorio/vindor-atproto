//// The AppView's HTTP surface: XRPC query endpoints defined in
//// `lexicons/io/vindor/teaming/{searchPartners,getNotice}.json`.
//// Writes never come through here: users write records to their own PDS,
//// and we read them back off the firehose.

import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import pog
import vindor/api/search
import wisp.{type Request, type Response}

pub fn handle(request: Request, db: pog.Connection) -> Response {
  use <- wisp.log_request(request)
  case wisp.path_segments(request) {
    ["xrpc", "io.vindor.teaming.searchPartners"] -> search_partners(request, db)
    ["xrpc", "io.vindor.teaming.getNotice"] -> get_notice(request, db)
    _ -> xrpc_error(404, "MethodNotImplemented", "unknown method")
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
