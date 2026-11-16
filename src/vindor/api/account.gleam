//// Joining: Sign in with Bluesky, then one form that says "I'm going for
//// this contract". Both records are written to the member's own repo and
//// come back to us through Jetstream like anyone else's.

import gleam/dynamic/decode
import gleam/http
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import gleam/uri
import pog
import vindor/api/pages
import vindor/api/search
import vindor/auth/identity
import vindor/auth/oauth.{type Session}
import vindor/auth/sessions
import vindor/auth/vault.{type Vault}
import vindor/stats
import vindor/teaming
import vindor/views/notices.{type Notice}
import wisp.{type Request, type Response}

const cookie = "vindor_session"

/// Thirty days.
const cookie_age = 2_592_000

pub fn current(
  request: Request,
  db: pog.Connection,
  keys: Vault,
) -> Option(Session) {
  wisp.get_cookie(request, cookie, wisp.Signed)
  |> result.try(fn(id) {
    sessions.get(db, keys, id) |> result.replace_error(Nil)
  })
  |> result.unwrap(None)
}

/// GET /join?notice=<id>
pub fn join_page(
  request: Request,
  db: pog.Connection,
  keys: Vault,
  config: oauth.Config,
) -> Response {
  let query = wisp.get_query(request)
  let notice = find_notice(db, list.key_find(query, "notice"))
  // The address carries a code; the sentence shown comes from our own list.
  let error =
    list.key_find(query, "error")
    |> option.from_result
    |> option.map(problem_message)
  render_join(request, db, keys, config, notice, error, 200)
}

fn render_join(
  request: Request,
  db: pog.Connection,
  keys: Vault,
  config: oauth.Config,
  notice: Option(Notice),
  error: Option(String),
  status: Int,
) -> Response {
  let html = case current(request, db, keys) {
    None ->
      pages.sign_in(
        notice:,
        error:,
        return_to: return_path(notice),
        broad_access: string.contains(config.scope, "transition:generic"),
      )
    Some(session) ->
      pages.join_form(
        handle: session.handle,
        notice:,
        has_profile: has_profile(db, session.did),
        error:,
      )
  }
  wisp.html_response(html, status)
}

/// POST /oauth/login  (handle, return_to)
pub fn login(
  request: Request,
  db: pog.Connection,
  keys: Vault,
  config: oauth.Config,
) -> Response {
  use <- wisp.require_method(request, http.Post)
  use form <- wisp.require_form(request)
  let return_to =
    list.key_find(form.values, "return_to")
    |> result.try(local_path)
    |> result.unwrap("/")
  let started = {
    use handle <- result.try(
      list.key_find(form.values, "handle")
      |> result.try(identity.normalize_handle)
      |> result.replace_error(
        "That doesn't look like a handle. It should look like you.bsky.social.",
      ),
    )
    use #(url, pending) <- result.try(oauth.begin(config, handle, return_to))
    use _ <- result.try(
      sessions.save_pending(db, keys, pending)
      |> result.replace_error("We couldn't start the sign-in. Try again."),
    )
    Ok(url)
  }
  case started {
    Ok(url) -> wisp.redirect(url)
    Error(message) -> wisp.redirect(with_error("/join", return_to, message))
  }
}

/// GET /oauth/callback?code=…&state=…&iss=…
pub fn callback(
  request: Request,
  db: pog.Connection,
  keys: Vault,
  config: oauth.Config,
) -> Response {
  let query = wisp.get_query(request)
  let finished = {
    use state <- result.try(
      list.key_find(query, "state")
      |> result.replace_error("The sign-in link was incomplete."),
    )
    use pending <- result.try(
      sessions.take_pending(db, keys, state)
      |> result.replace_error(Nil)
      |> result.try(option.to_result(_, Nil))
      |> result.replace_error("That sign-in has expired. Start again."),
    )
    let failed = fn(message) { #(pending.return_to, message) }
    use code <- result.try(
      list.key_find(query, "code")
      |> result.replace_error(
        failed(case list.key_find(query, "error") {
          Ok("access_denied") -> "Sign-in was cancelled."
          _ -> "The sign-in didn't complete."
        }),
      )
      |> result.map_error(fn(e) { e.1 }),
    )
    use iss <- result.try(
      list.key_find(query, "iss")
      |> result.replace_error("The sign-in didn't complete."),
    )
    use session <- result.try(oauth.complete(config, pending, code:, iss:))
    use _ <- result.try(
      sessions.save(db, keys, session)
      |> result.replace_error("We couldn't save the sign-in. Try again."),
    )
    Ok(#(session, pending.return_to))
  }
  case finished {
    Ok(#(session, return_to)) -> {
      // Best effort: which post brought this member (see `vindor/stats`).
      let source =
        wisp.get_cookie(request, stats.cookie, wisp.PlainText)
        |> result.try(stats.clean)
        |> result.unwrap(stats.direct)
      let _ = stats.record_signup(db, session.did, source)
      wisp.redirect(return_to)
      |> wisp.set_cookie(request, cookie, session.id, wisp.Signed, cookie_age)
    }
    Error(message) -> wisp.redirect(with_error("/join", "/", message))
  }
}

/// POST /signout
pub fn signout(request: Request, db: pog.Connection, keys: Vault) -> Response {
  use <- wisp.require_method(request, http.Post)
  case current(request, db, keys) {
    Some(session) -> {
      let _ = sessions.delete(db, session.id)
      Nil
    }
    None -> Nil
  }
  wisp.redirect("/") |> wisp.set_cookie(request, cookie, "", wisp.Signed, 0)
}

/// POST /join  (notice, offering, summary, and for new members: name,
/// capabilities, state, certifications…)
pub fn join(
  request: Request,
  db: pog.Connection,
  keys: Vault,
  config: oauth.Config,
) -> Response {
  use <- wisp.require_method(request, http.Post)
  use form <- wisp.require_form(request)
  let field = fn(name) {
    list.key_find(form.values, name)
    |> result.map(string.trim)
    |> result.try(fn(v) {
      case v {
        "" -> Error(Nil)
        _ -> Ok(v)
      }
    })
    |> option.from_result
  }
  let notice = find_notice(db, option.to_result(field("notice"), Nil))
  case current(request, db, keys) {
    None -> wisp.redirect(return_path(notice))
    Some(session) -> {
      let now =
        timestamp.to_rfc3339(timestamp.system_time(), calendar.utc_offset)
      let written = {
        use session <- result.try(case has_profile(db, session.did) {
          True -> Ok(session)
          False -> {
            use name <- result.try(option.to_result(
              field("name"),
              "Tell us your business name.",
            ))
            write(config, session, "com.atproto.repo.putRecord", [
              #("repo", json.string(session.did)),
              #("collection", json.string(teaming.nsid_profile)),
              #("rkey", json.string("self")),
              #(
                "record",
                profile_record(
                  name: string.slice(name, 0, 64),
                  capabilities: field("capabilities"),
                  naics: naics_of(notice),
                  state: field("state"),
                  certifications: list.filter_map(form.values, fn(kv) {
                    case kv.0 == "certifications" {
                      True -> Ok(kv.1)
                      False -> Error(Nil)
                    }
                  }),
                  now:,
                ),
              ),
            ])
          }
        })
        let offering = case field("offering") {
          Some("prime") -> "prime"
          Some("sub") -> "sub"
          _ -> "partner"
        }
        use summary <- result.try(option.to_result(
          field("summary"),
          "Say a little about what you bring.",
        ))
        write(config, session, "com.atproto.repo.createRecord", [
          #("repo", json.string(session.did)),
          #("collection", json.string(teaming.nsid_looking_for)),
          #(
            "record",
            looking_for_record(
              offering:,
              summary: string.slice(summary, 0, 1000),
              notice:,
              state: field("state"),
              now:,
            ),
          ),
        ])
      }
      case written {
        Ok(session) -> {
          let _ = sessions.save(db, keys, session)
          wisp.redirect(case notice {
            Some(n) ->
              "/notice/" <> uri.percent_encode(n.notice_id) <> "?posted=1"
            None -> "/"
          })
        }
        Error(message) ->
          render_join(request, db, keys, config, notice, Some(message), 400)
      }
    }
  }
}

fn write(
  config: oauth.Config,
  session: Session,
  nsid: String,
  body: List(#(String, Json)),
) -> Result(Session, String) {
  oauth.procedure(config, session, nsid, json.object(body))
  |> result.map(fn(done) { done.1 })
}

// --- records (shapes from lexicons/io/vindor/teaming) --------------------------

pub fn profile_record(
  name name: String,
  capabilities capabilities: Option(String),
  naics naics: List(String),
  state state: Option(String),
  certifications certifications: List(String),
  now now: String,
) -> Json {
  json.object(
    list.flatten([
      [
        #("$type", json.string(teaming.nsid_profile)),
        #("name", json.string(name)),
      ],
      case capabilities {
        Some(text) -> [
          #("capabilities", json.string(string.slice(text, 0, 1000))),
        ]
        None -> []
      },
      [
        #("naics", json.array(naics, json.string)),
        #(
          "certifications",
          json.array(list.take(certifications, 10), json.string),
        ),
        #("states", json.array(option.values([state]), json.string)),
        #("firstContract", json.bool(True)),
        #("createdAt", json.string(now)),
      ],
    ]),
  )
}

pub fn looking_for_record(
  offering offering: String,
  summary summary: String,
  notice notice: Option(Notice),
  state state: Option(String),
  now now: String,
) -> Json {
  let seeking = case offering {
    "prime" -> "sub"
    "sub" -> "prime"
    _ -> "partner"
  }
  let states = case option.then(notice, fn(n) { n.state }), state {
    Some(s), _ -> [s]
    None, Some(s) -> [s]
    None, None -> []
  }
  json.object(
    list.flatten([
      [
        #("$type", json.string(teaming.nsid_looking_for)),
        #("offering", json.string(offering)),
        #("seeking", json.string(seeking)),
        #("summary", json.string(summary)),
        #("naics", json.array(naics_of(notice), json.string)),
        #("states", json.array(states, json.string)),
        #("createdAt", json.string(now)),
      ],
      case notice {
        None -> []
        Some(n) ->
          list.flatten([
            [
              #(
                "notice",
                json.object(
                  list.flatten([
                    [#("noticeId", json.string(n.notice_id))],
                    case n.solicitation_number {
                      Some(number) -> [
                        #("solicitationNumber", json.string(number)),
                      ]
                      None -> []
                    },
                  ]),
                ),
              ),
            ],
            // The post stops being useful when the notice closes.
            case n.response_deadline {
              Some(deadline) ->
                case timestamp.parse_rfc3339(deadline) {
                  Ok(_) -> [#("expiresAt", json.string(deadline))]
                  Error(_) -> []
                }
              None -> []
            },
          ])
      },
    ]),
  )
}

// --- helpers --------------------------------------------------------------------

fn naics_of(notice: Option(Notice)) -> List(String) {
  option.then(notice, fn(n) { n.naics })
  |> option.map(fn(code) { [code] })
  |> option.unwrap([])
}

fn find_notice(db: pog.Connection, id: Result(String, Nil)) -> Option(Notice) {
  case id {
    Ok(id) -> search.get_notice(db, id) |> result.unwrap(None)
    Error(_) -> None
  }
}

fn has_profile(db: pog.Connection, did: String) -> Bool {
  pog.query("select 1 from profiles where did = $1")
  |> pog.parameter(pog.text(did))
  |> pog.returning(decode.at([0], decode.int))
  |> pog.execute(db)
  |> result.map(fn(r) { r.rows != [] })
  |> result.unwrap(False)
}

fn return_path(notice: Option(Notice)) -> String {
  case notice {
    Some(n) -> "/join?notice=" <> uri.percent_encode(n.notice_id)
    None -> "/join"
  }
}

/// Only paths on this site: never redirect somewhere a form told us to.
fn local_path(path: String) -> Result(String, Nil) {
  case path {
    "//" <> _ -> Error(Nil)
    "/" <> _ -> Ok(path)
    _ -> Error(Nil)
  }
}

/// `return_to` is a /join path that may already carry `?notice=…`.
fn with_error(default: String, return_to: String, message: String) -> String {
  let base = case string.starts_with(return_to, "/join") {
    True -> return_to
    False -> default
  }
  let separator = case string.contains(base, "?") {
    True -> "&"
    False -> "?"
  }
  base <> separator <> "error=" <> problem_code(message)
}

/// What can go wrong signing in: a code for the address bar, how the
/// internal message starts, and the sentence shown for it. The join page
/// never displays text taken from the address, so a crafted link can't put
/// words in vindor's mouth.
const problems = [
  #(
    "handle",
    "That doesn't look like a handle",
    "That doesn't look like a handle. It should look like you.bsky.social.",
  ),
  #(
    "unknown",
    "We couldn't find the account",
    "We couldn't find that account. Check the handle and try again.",
  ),
  #(
    "unclaimed",
    "The account behind",
    "That account doesn't claim that handle.",
  ),
  #(
    "identity",
    "We couldn't read the account's identity",
    "We couldn't read the account's identity document.",
  ),
  #(
    "start",
    "We couldn't start the sign-in",
    "We couldn't start the sign-in. Try again.",
  ),
  #(
    "incomplete",
    "The sign-in link was incomplete",
    "The sign-in link was incomplete.",
  ),
  #(
    "expired",
    "That sign-in has expired",
    "That sign-in has expired. Start again.",
  ),
  #("cancelled", "Sign-in was cancelled", "Sign-in was cancelled."),
  #(
    "save",
    "We couldn't save the sign-in",
    "We couldn't save the sign-in. Try again.",
  ),
  #(
    "server",
    "The sign-in came back from an unexpected server",
    "The sign-in came back from an unexpected server.",
  ),
  #(
    "account",
    "The sign-in was for a different account",
    "The sign-in was for a different account.",
  ),
  #(
    "unreachable",
    "We couldn't reach the account's",
    "We couldn't reach the account's server. Try again in a minute.",
  ),
]

const unknown_problem = "The sign-in didn't complete. Try again."

pub fn problem_code(message: String) -> String {
  list.find(problems, fn(p) { string.starts_with(message, p.1) })
  |> result.map(fn(p) { p.0 })
  |> result.unwrap("failed")
}

pub fn problem_message(code: String) -> String {
  list.find(problems, fn(p) { p.0 == code })
  |> result.map(fn(p) { p.2 })
  |> result.unwrap(unknown_problem)
}
