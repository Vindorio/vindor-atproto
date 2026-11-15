//// View: the teaming board.
////
//// A pure fold from Jetstream events (topic `at.record.v1`) to SQL
//// operations, following the ingester pattern from Dan Abramov's
//// "A Social Filesystem" (Sidetrail): account events toggle visibility,
//// commits are filtered by collection, deletes remove by at-uri, and
//// creates/updates upsert by at-uri after validate-on-read.

import gleam/list
import gleam/option.{None, Some}
import vindor/jetstream.{
  type Event, Account, Commit, Create, Delete, Identity, Update,
}
import vindor/teaming

pub type Op {
  UpsertLookingFor(
    uri: String,
    did: String,
    cid: String,
    record: teaming.LookingFor,
  )
  UpsertProfile(uri: String, did: String, cid: String, record: teaming.Profile)
  UpsertInterest(
    uri: String,
    did: String,
    cid: String,
    record: teaming.Interest,
  )
  UpsertTeam(uri: String, did: String, cid: String, record: teaming.Team)
  UpsertMembership(
    uri: String,
    did: String,
    cid: String,
    record: teaming.Membership,
  )
  /// Delete from whichever table holds this at-uri.
  DeleteRecord(uri: String, collection: String)
  /// Hide (or re-show) everything an account has posted.
  SetAccountActive(did: String, active: Bool)
  SetHandle(did: String, handle: String)
  Ignore(reason: String)
}

pub fn fold(event: Event) -> Op {
  case event {
    Account(did:, active:, ..) -> SetAccountActive(did:, active:)
    Identity(did:, handle: Some(handle), ..) -> SetHandle(did:, handle:)
    Identity(handle: None, ..) -> Ignore("identity event without handle")
    Commit(operation: Delete, did:, collection:, rkey:, ..) ->
      case is_ours(collection) {
        True ->
          DeleteRecord(jetstream.at_uri(did, collection, rkey), collection)
        False -> Ignore("not our collection")
      }
    Commit(operation: Create, ..) | Commit(operation: Update, ..) ->
      upsert(event)
  }
}

fn upsert(event: Event) -> Op {
  let assert Commit(did:, collection:, rkey:, cid:, record:, ..) = event
  let uri = jetstream.at_uri(did, collection, rkey)
  case record, cid {
    None, _ -> Ignore("commit without record")
    _, None -> Ignore("commit without cid")
    Some(data), Some(cid) ->
      case collection {
        c if c == teaming.nsid_looking_for ->
          case teaming.looking_for(data) {
            Ok(r) -> UpsertLookingFor(uri:, did:, cid:, record: r)
            Error(_) -> Ignore("invalid lookingFor")
          }
        c if c == teaming.nsid_profile ->
          case rkey, teaming.profile(data) {
            "self", Ok(r) -> UpsertProfile(uri:, did:, cid:, record: r)
            "self", Error(_) -> Ignore("invalid profile")
            _, _ -> Ignore("profile rkey must be self")
          }
        c if c == teaming.nsid_interest ->
          case teaming.interest(data) {
            Ok(r) -> UpsertInterest(uri:, did:, cid:, record: r)
            Error(_) -> Ignore("invalid interest")
          }
        c if c == teaming.nsid_team ->
          case teaming.team(data) {
            Ok(r) -> UpsertTeam(uri:, did:, cid:, record: r)
            Error(_) -> Ignore("invalid team")
          }
        c if c == teaming.nsid_membership ->
          case teaming.membership(data) {
            Ok(r) -> UpsertMembership(uri:, did:, cid:, record: r)
            Error(_) -> Ignore("invalid membership")
          }
        _ -> Ignore("not our collection")
      }
  }
}

fn is_ours(collection: String) -> Bool {
  list.contains(teaming.collections, collection)
}
