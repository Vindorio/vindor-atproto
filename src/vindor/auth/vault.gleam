//// Encryption for what sign-in has to keep: members' tokens and the keys
//// those tokens are bound to. They are stored in Postgres sealed with a key
//// derived from VINDOR_SECRET_KEY, so a copy of the database alone is not
//// enough to act as a member.

import gleam/bit_array
import gleam/result

pub opaque type Vault {
  Vault(key: BitArray)
}

pub fn from_secret(secret: String) -> Vault {
  Vault(sha256(<<"vindor vault v1:", secret:utf8>>))
}

pub fn seal(vault: Vault, text: String) -> String {
  "v1."
  <> bit_array.base64_url_encode(ffi_seal(vault.key, <<text:utf8>>), False)
}

/// Fails for anything not sealed with this vault's key, including values
/// stored before sealing existed. The caller treats that as "not signed in".
pub fn open(vault: Vault, sealed: String) -> Result(String, Nil) {
  case sealed {
    "v1." <> encoded -> {
      use bytes <- result.try(bit_array.base64_url_decode(encoded))
      use plain <- result.try(ffi_unseal(vault.key, bytes))
      bit_array.to_string(plain)
    }
    _ -> Error(Nil)
  }
}

@external(erlang, "vindor_auth_ffi", "sha256")
fn sha256(data: BitArray) -> BitArray

@external(erlang, "vindor_auth_ffi", "seal")
fn ffi_seal(key: BitArray, plain: BitArray) -> BitArray

@external(erlang, "vindor_auth_ffi", "unseal")
fn ffi_unseal(key: BitArray, sealed: BitArray) -> Result(BitArray, Nil)
