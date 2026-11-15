//// Scoring for `io.vindor.teaming.searchPartners`.
////
//// Pure functions: the API fetches candidate rows from Postgres, and these
//// decide the rank and explain it. Every point comes with a reason a person
//// can read, so nothing is a black box.

import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/order
import gleam/string
import gleam/time/timestamp
import vindor/setaside

pub type Notice {
  Notice(
    notice_id: String,
    title: String,
    naics: Option(String),
    set_aside: Option(String),
    state: Option(String),
  )
}

pub type Query {
  Query(
    notice: Option(Notice),
    naics: List(String),
    states: List(String),
    /// The role the searcher wants filled.
    seeking: Option(String),
    /// The searcher's own certifications.
    certifications: List(String),
    /// Lowercased free-text terms.
    terms: List(String),
    /// RFC 3339; posts that expired before this are excluded.
    now: String,
  )
}

/// A vindor member: a lookingFor post joined with the author's profile, or a
/// profile alone when the member hasn't posted.
pub type Member {
  Member(
    did: String,
    name: String,
    post: Option(String),
    offering: Option(String),
    notice_id: Option(String),
    naics: List(String),
    states: List(String),
    certifications: List(String),
    first_contract: Bool,
    text: String,
    expires_at: Option(String),
  )
}

/// A company from public subaward data that subcontracts work in a NAICS
/// code (aggregated per prime × NAICS).
pub type Prime {
  Prime(
    uei: Option(String),
    name: String,
    naics: String,
    subawards: Int,
    total: Float,
    small_subs: Int,
    sub_states: List(String),
  )
}

pub type Scored(a) {
  Scored(candidate: a, score: Int, reasons: List(String))
}

/// Build the effective query: a notice fills in NAICS and state when the
/// searcher didn't give them.
pub fn with_notice(query: Query, notice: Option(Notice)) -> Query {
  case notice {
    None -> query
    Some(n) ->
      Query(
        ..query,
        notice: Some(n),
        naics: case query.naics, n.naics {
          [], Some(code) -> [code]
          given, _ -> given
        },
        states: case query.states, n.state {
          [], Some(s) -> [s]
          given, _ -> given
        },
      )
  }
}

pub fn score_member(query: Query, m: Member) -> Option(Scored(Member)) {
  let notice = same_notice(query, m)
  let naics = naics_fit(query.naics, m.naics)
  let text = text_fit(query.terms, m.text)
  // Role, eligibility and location only boost a candidate that is relevant
  // in the first place: same notice, overlapping NAICS, or a text match.
  let relevant = notice.0 > 0 || naics.0 > 0 || text.0 > 0
  case is_expired(m.expires_at, query.now), relevant {
    True, _ | _, False -> None
    False, True ->
      finish(m, [
        notice,
        role_fit(query, m),
        naics,
        set_aside_fit(query, m),
        state_fit(query.states, m.states),
        text,
        case m.first_contract {
          True -> #(0, ["also working toward a first contract"])
          False -> #(0, [])
        },
      ])
  }
}

pub fn score_prime(query: Query, p: Prime) -> Option(Scored(Prime)) {
  // A prime company is only a useful lead if the searcher wants a prime
  // (or hasn't said).
  case query.seeking {
    Some("sub") | Some("protege") -> None
    _ -> {
      let #(naics_points, naics_reasons) = naics_fit(query.naics, [p.naics])
      case naics_points {
        0 -> None
        _ -> {
          let activity = #(int.min(10, p.subawards / 5), [
            "subcontracted "
            <> int.to_string(p.subawards)
            <> " time"
            <> plural(p.subawards)
            <> " ("
            <> money(p.total)
            <> ") in NAICS "
            <> p.naics,
          ])
          let small = case p.small_subs {
            0 -> #(0, [])
            n -> #(int.min(20, 2 * n), [
              "subbed to "
              <> int.to_string(n)
              <> " small business"
              <> case n {
                1 -> ""
                _ -> "es"
              },
            ])
          }
          finish(p, [
            #(naics_points, naics_reasons),
            activity,
            small,
            state_fit(query.states, p.sub_states),
          ])
        }
      }
    }
  }
}

pub fn rank(scored: List(Scored(a)), limit: Int) -> List(Scored(a)) {
  scored
  |> list.sort(fn(a, b) { int.compare(b.score, a.score) })
  |> list.take(limit)
}

// --- parts --------------------------------------------------------------------

fn finish(
  candidate: a,
  parts: List(#(Int, List(String))),
) -> Option(Scored(a)) {
  let score = list.fold(parts, 0, fn(acc, p) { acc + p.0 })
  let reasons = list.flat_map(parts, fn(p) { p.1 })
  case score > 0 {
    True -> Some(Scored(candidate:, score:, reasons:))
    False -> None
  }
}

fn same_notice(query: Query, m: Member) -> #(Int, List(String)) {
  case query.notice, m.notice_id {
    Some(n), Some(id) if n.notice_id == id -> #(50, ["posted on this notice"])
    _, _ -> #(0, [])
  }
}

fn role_fit(query: Query, m: Member) -> #(Int, List(String)) {
  case query.seeking, m.offering {
    Some(wanted), Some(offered) if wanted == offered -> #(30, [
      "offers to be " <> article(offered) <> " " <> offered,
    ])
    _, _ -> #(0, [])
  }
}

/// Best NAICS overlap: exact 6-digit, same 4-digit industry group, or same
/// 2-digit sector.
pub fn naics_fit(
  wanted: List(String),
  have: List(String),
) -> #(Int, List(String)) {
  let best =
    list.fold(wanted, #(0, []), fn(best, w) {
      list.fold(have, best, fn(best, h) {
        let candidate = case
          w == h,
          prefix(w, 4) == prefix(h, 4),
          prefix(w, 2) == prefix(h, 2)
        {
          True, _, _ -> #(25, ["same NAICS " <> h])
          False, True, _ if w != "" -> #(15, [
            "related NAICS " <> h <> " (same industry group as " <> w <> ")",
          ])
          False, False, True if w != "" -> #(5, [
            "same NAICS sector " <> prefix(h, 2),
          ])
          _, _, _ -> #(0, [])
        }
        case candidate.0 > best.0 {
          True -> candidate
          False -> best
        }
      })
    })
  best
}

fn set_aside_fit(query: Query, m: Member) -> #(Int, List(String)) {
  let set_aside = option.then(query.notice, fn(n) { n.set_aside })
  case m.offering, set_aside {
    // Eligibility only matters for whoever primes.
    Some("prime"), Some(code) ->
      case setaside.eligibility(m.certifications, Some(code)) {
        setaside.Eligible(cert) -> #(20, [
          string.uppercase(cert) <> ": can prime this " <> setaside.label(code),
        ])
        setaside.NotEligible(_) -> #(-15, [
          "not eligible to prime this " <> setaside.label(code),
        ])
        setaside.Open | setaside.Unknown(_) -> #(0, [])
      }
    _, _ -> #(0, [])
  }
}

fn state_fit(wanted: List(String), have: List(String)) -> #(Int, List(String)) {
  case list.find(wanted, list.contains(have, _)) {
    Ok(state) -> #(10, ["works in " <> state])
    Error(_) -> #(0, [])
  }
}

fn text_fit(terms: List(String), text: String) -> #(Int, List(String)) {
  let text = string.lowercase(text)
  let hits = list.filter(terms, string.contains(text, _))
  case hits {
    [] -> #(0, [])
    _ -> #(int.min(15, 5 * list.length(hits)), [
      "mentions " <> string.join(hits, ", "),
    ])
  }
}

fn is_expired(expires_at: Option(String), now: String) -> Bool {
  case expires_at {
    None -> False
    Some(exp) ->
      case timestamp.parse_rfc3339(exp), timestamp.parse_rfc3339(now) {
        Ok(e), Ok(n) -> timestamp.compare(e, n) == order.Lt
        _, _ -> False
      }
  }
}

// --- formatting -----------------------------------------------------------------

fn prefix(code: String, n: Int) -> String {
  case string.length(code) >= n {
    True -> string.slice(code, 0, n)
    False -> code
  }
}

fn article(role: String) -> String {
  case role {
    "a" <> _ | "e" <> _ | "i" <> _ | "o" <> _ | "u" <> _ -> "an"
    _ -> "a"
  }
}

fn plural(n: Int) -> String {
  case n {
    1 -> ""
    _ -> "s"
  }
}

/// $950, $12K, $1.2M, $3.4B
pub fn money(amount: Float) -> String {
  let abs = float.absolute_value(amount)
  case abs >=. 1.0e9, abs >=. 1.0e6, abs >=. 1.0e3 {
    True, _, _ -> "$" <> one_decimal(amount /. 1.0e9) <> "B"
    _, True, _ -> "$" <> one_decimal(amount /. 1.0e6) <> "M"
    _, _, True -> "$" <> int.to_string(float.round(amount /. 1.0e3)) <> "K"
    _, _, _ -> "$" <> int.to_string(float.round(amount))
  }
}

fn one_decimal(x: Float) -> String {
  let tenths = float.round(x *. 10.0)
  let whole = tenths / 10
  let frac = int.absolute_value(tenths % 10)
  case frac {
    0 -> int.to_string(whole)
    _ -> int.to_string(whole) <> "." <> int.to_string(frac)
  }
}
