import gleam/option.{Some}
import gleam/string
import vindor/jetstream
import vindor/views/teaming_board.{
  DeleteRecord, Ignore, SetAccountActive, UpsertInterest, UpsertLookingFor,
  UpsertProfile,
}

const did = "did:plc:abc123"

fn commit(
  op: String,
  collection: String,
  rkey: String,
  record: String,
) -> String {
  "{\"did\":\""
  <> did
  <> "\",\"time_us\":1794700000000000,\"kind\":\"commit\",\"commit\":{\"rev\":\"3l\",\"operation\":\""
  <> op
  <> "\",\"collection\":\""
  <> collection
  <> "\",\"rkey\":\""
  <> rkey
  <> "\",\"cid\":\"bafyrei\",\"record\":"
  <> record
  <> "}}"
}

fn fold(raw: String) -> teaming_board.Op {
  let assert Ok(event) = jetstream.parse(raw)
  teaming_board.fold(event)
}

const looking_for = "{\"$type\":\"io.vindor.teaming.lookingFor\",\"role\":\"prime\",\"summary\":\"New janitorial LLC in VA, SAM registered, looking for a prime to sub under on base facilities work.\",\"naics\":[\"561720\"],\"location\":{\"state\":\"VA\"},\"createdAt\":\"2026-11-14T12:00:00.000Z\"}"

pub fn valid_looking_for_is_upserted_by_at_uri_test() {
  let assert UpsertLookingFor(uri:, record:, ..) =
    fold(commit("create", "io.vindor.teaming.lookingFor", "3mabc", looking_for))
  assert uri == "at://did:plc:abc123/io.vindor.teaming.lookingFor/3mabc"
  assert record.role == "prime"
  assert record.naics == ["561720"]
}

pub fn junk_record_is_ignored_not_fixed_test() {
  let bad_naics =
    "{\"role\":\"sub\",\"summary\":\"x\",\"naics\":[\"ABC\"],\"createdAt\":\"2026-11-14T12:00:00Z\"}"
  let assert Ignore(_) =
    fold(commit("create", "io.vindor.teaming.lookingFor", "3m1", bad_naics))

  let too_long =
    "{\"role\":\"sub\",\"summary\":\""
    <> string.repeat("a", 1001)
    <> "\",\"createdAt\":\"2026-11-14T12:00:00Z\"}"
  let assert Ignore(_) =
    fold(commit("create", "io.vindor.teaming.lookingFor", "3m2", too_long))

  let bad_date =
    "{\"role\":\"sub\",\"summary\":\"x\",\"createdAt\":\"yesterday\"}"
  let assert Ignore(_) =
    fold(commit("update", "io.vindor.teaming.lookingFor", "3m3", bad_date))
}

pub fn delete_removes_by_at_uri_test() {
  let raw =
    "{\"did\":\""
    <> did
    <> "\",\"time_us\":1,\"kind\":\"commit\",\"commit\":{\"rev\":\"3l\",\"operation\":\"delete\",\"collection\":\"io.vindor.teaming.lookingFor\",\"rkey\":\"3mabc\"}}"
  let assert DeleteRecord(
    uri: "at://did:plc:abc123/io.vindor.teaming.lookingFor/3mabc",
    ..,
  ) = fold(raw)
}

pub fn profile_must_use_self_rkey_test() {
  let profile =
    "{\"name\":\"Acme Cleaning LLC\",\"firstContract\":true,\"createdAt\":\"2026-11-14T12:00:00Z\"}"
  let assert UpsertProfile(record:, ..) =
    fold(commit("create", "io.vindor.teaming.profile", "self", profile))
  assert record.first_contract == Some(True)
  let assert Ignore(_) =
    fold(commit("create", "io.vindor.teaming.profile", "3mxyz", profile))
}

pub fn interest_needs_an_at_uri_subject_test() {
  let ok =
    "{\"subject\":\"at://did:plc:zzz/io.vindor.teaming.lookingFor/3mabc\",\"createdAt\":\"2026-11-14T12:00:00Z\"}"
  let assert UpsertInterest(..) =
    fold(commit("create", "io.vindor.teaming.interest", "3mq", ok))
  let bad =
    "{\"subject\":\"https://example.com\",\"createdAt\":\"2026-11-14T12:00:00Z\"}"
  let assert Ignore(_) =
    fold(commit("create", "io.vindor.teaming.interest", "3mr", bad))
}

pub fn other_collections_are_ignored_test() {
  let assert Ignore(_) =
    fold(commit(
      "create",
      "app.bsky.feed.post",
      "3m",
      "{\"text\":\"hi\",\"createdAt\":\"2026-11-14T12:00:00Z\"}",
    ))
}

pub fn deactivated_account_is_hidden_test() {
  let raw =
    "{\"did\":\""
    <> did
    <> "\",\"time_us\":2,\"kind\":\"account\",\"account\":{\"active\":false,\"did\":\""
    <> did
    <> "\",\"seq\":1,\"time\":\"2026-11-14T12:00:00Z\",\"status\":\"deactivated\"}}"
  let assert SetAccountActive(did: "did:plc:abc123", active: False) = fold(raw)
}

pub fn subscribe_url_rewinds_cursor_test() {
  let url =
    jetstream.subscribe_url(
      host: "jetstream.example",
      collections: ["io.vindor.teaming.*"],
      cursor: Some(10_000_000),
    )
  assert url
    == "wss://jetstream.example/subscribe?wantedCollections=io.vindor.teaming.*&cursor=5000000"
}
