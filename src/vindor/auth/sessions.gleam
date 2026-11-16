//// Where sign-ins are kept. Unlike every other table, these are not derived
//// from the log and can't be rebuilt: they hold a member's tokens and the
//// key the tokens are bound to. Losing them only means signing in again.
////
//// Tokens, keys and the PKCE verifier are sealed (`vindor/auth/vault`)
//// before they are written.

import gleam/dynamic/decode
import gleam/list
import gleam/option.{type Option}
import gleam/result
import pog
import vindor/auth/dpop
import vindor/auth/oauth.{type Pending, type Session, Pending, Session}
import vindor/auth/vault.{type Vault}
import vindor/db

pub const schema = [
  "create table if not exists oauth_requests (
    state text primary key, did text not null, handle text not null,
    pds text not null, issuer text not null, token_endpoint text not null,
    verifier text not null, dpop_private text not null, dpop_x text not null,
    dpop_y text not null, nonce text, return_to text not null,
    created_at timestamptz not null default now())",
  "create table if not exists oauth_sessions (
    id text primary key, did text not null, handle text not null,
    pds text not null, issuer text not null, token_endpoint text not null,
    access_token text not null, refresh_token text,
    dpop_private text not null, dpop_x text not null, dpop_y text not null,
    auth_nonce text, pds_nonce text, expires_at bigint not null,
    created_at timestamptz not null default now())",
]

pub fn migrate(pg: pog.Connection) -> Result(Nil, pog.QueryError) {
  list.try_each(schema, fn(sql) { db.exec(pg, sql, []) })
}

pub fn save_pending(
  pg: pog.Connection,
  keys: Vault,
  p: Pending,
) -> Result(Nil, pog.QueryError) {
  let #(private, x, y) = dpop.encode(p.key)
  // Sign-ins nobody came back from are dropped after an hour.
  use _ <- result.try(
    db.exec(
      pg,
      "delete from oauth_requests where created_at < now() - interval '1 hour'",
      [],
    ),
  )
  db.exec(
    pg,
    "insert into oauth_requests (state, did, handle, pds, issuer,
       token_endpoint, verifier, dpop_private, dpop_x, dpop_y, nonce, return_to)
     values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)",
    [
      pog.text(p.state),
      pog.text(p.did),
      pog.text(p.handle),
      pog.text(p.pds),
      pog.text(p.issuer),
      pog.text(p.token_endpoint),
      pog.text(vault.seal(keys, p.verifier)),
      pog.text(vault.seal(keys, private)),
      pog.text(x),
      pog.text(y),
      pog.nullable(pog.text, p.nonce),
      pog.text(p.return_to),
    ],
  )
}

/// Fetch and remove a pending sign-in: each `state` can be used once.
pub fn take_pending(
  pg: pog.Connection,
  keys: Vault,
  state: String,
) -> Result(Option(Pending), pog.QueryError) {
  pog.query(
    "delete from oauth_requests where state = $1
     returning state, did, handle, pds, issuer, token_endpoint, verifier,
               dpop_private, dpop_x, dpop_y, nonce, return_to",
  )
  |> pog.parameter(pog.text(state))
  |> pog.returning({
    use state <- decode.field(0, decode.string)
    use did <- decode.field(1, decode.string)
    use handle <- decode.field(2, decode.string)
    use pds <- decode.field(3, decode.string)
    use issuer <- decode.field(4, decode.string)
    use token_endpoint <- decode.field(5, decode.string)
    use verifier <- sealed_at(6, keys)
    use key <- key_at(7, keys)
    use nonce <- decode.field(10, decode.optional(decode.string))
    use return_to <- decode.field(11, decode.string)
    decode.success(Pending(
      state:,
      did:,
      handle:,
      pds:,
      issuer:,
      token_endpoint:,
      verifier:,
      key:,
      nonce:,
      return_to:,
    ))
  })
  |> pog.execute(pg)
  |> result.map(fn(r) { list.first(r.rows) |> option.from_result })
}

/// Insert or update a session (tokens and nonces change as it is used).
pub fn save(
  pg: pog.Connection,
  keys: Vault,
  s: Session,
) -> Result(Nil, pog.QueryError) {
  let #(private, x, y) = dpop.encode(s.key)
  db.exec(
    pg,
    "insert into oauth_sessions (id, did, handle, pds, issuer, token_endpoint,
       access_token, refresh_token, dpop_private, dpop_x, dpop_y, auth_nonce,
       pds_nonce, expires_at)
     values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14)
     on conflict (id) do update set
       access_token = excluded.access_token,
       refresh_token = excluded.refresh_token,
       auth_nonce = excluded.auth_nonce, pds_nonce = excluded.pds_nonce,
       expires_at = excluded.expires_at",
    [
      pog.text(s.id),
      pog.text(s.did),
      pog.text(s.handle),
      pog.text(s.pds),
      pog.text(s.issuer),
      pog.text(s.token_endpoint),
      pog.text(vault.seal(keys, s.access_token)),
      pog.nullable(pog.text, option.map(s.refresh_token, vault.seal(keys, _))),
      pog.text(vault.seal(keys, private)),
      pog.text(x),
      pog.text(y),
      pog.nullable(pog.text, s.auth_nonce),
      pog.nullable(pog.text, s.pds_nonce),
      pog.int(s.expires_at),
    ],
  )
}

pub fn get(
  pg: pog.Connection,
  keys: Vault,
  id: String,
) -> Result(Option(Session), pog.QueryError) {
  pog.query(
    "select id, did, handle, pds, issuer, token_endpoint, access_token,
            refresh_token, dpop_private, dpop_x, dpop_y, auth_nonce, pds_nonce,
            expires_at
     from oauth_sessions where id = $1",
  )
  |> pog.parameter(pog.text(id))
  |> pog.returning({
    use id <- decode.field(0, decode.string)
    use did <- decode.field(1, decode.string)
    use handle <- decode.field(2, decode.string)
    use pds <- decode.field(3, decode.string)
    use issuer <- decode.field(4, decode.string)
    use token_endpoint <- decode.field(5, decode.string)
    use access_token <- sealed_at(6, keys)
    use sealed_refresh <- decode.field(7, decode.optional(decode.string))
    // A refresh token that can't be opened is treated as absent: the
    // session then simply ends when its access token does.
    let refresh_token =
      option.then(sealed_refresh, fn(sealed) {
        option.from_result(vault.open(keys, sealed))
      })
    use key <- key_at(8, keys)
    use auth_nonce <- decode.field(11, decode.optional(decode.string))
    use pds_nonce <- decode.field(12, decode.optional(decode.string))
    use expires_at <- decode.field(13, decode.int)
    decode.success(Session(
      id:,
      did:,
      handle:,
      pds:,
      issuer:,
      token_endpoint:,
      access_token:,
      refresh_token:,
      key:,
      auth_nonce:,
      pds_nonce:,
      expires_at:,
    ))
  })
  |> pog.execute(pg)
  |> result.map(fn(r) { list.first(r.rows) |> option.from_result })
}

pub fn delete(pg: pog.Connection, id: String) -> Result(Nil, pog.QueryError) {
  db.exec(pg, "delete from oauth_sessions where id = $1", [pog.text(id)])
}

/// Decode a sealed text column. A value that can't be opened fails the
/// row, which callers treat as "no such sign-in".
fn sealed_at(
  index: Int,
  keys: Vault,
  next: fn(String) -> decode.Decoder(a),
) -> decode.Decoder(a) {
  use sealed <- decode.field(index, decode.string)
  case vault.open(keys, sealed) {
    Ok(text) -> next(text)
    Error(_) -> decode.failure("", "a sealed value") |> decode.then(next)
  }
}

/// Decode the three key columns starting at `index`. The private part is
/// sealed.
fn key_at(
  index: Int,
  keys: Vault,
  next: fn(dpop.Key) -> decode.Decoder(a),
) -> decode.Decoder(a) {
  use private <- sealed_at(index, keys)
  use x <- decode.field(index + 1, decode.string)
  use y <- decode.field(index + 2, decode.string)
  case dpop.decode(private, x, y) {
    Ok(key) -> next(key)
    Error(_) ->
      decode.failure(dpop.Key(<<>>, <<>>, <<>>), "a stored key")
      |> decode.then(next)
  }
}
