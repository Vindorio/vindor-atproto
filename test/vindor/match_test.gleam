import gleam/list
import gleam/option.{None, Some}
import vindor/match.{
  type Member, type Notice, type Prime, type Query, Member, Notice, Prime, Query,
  Scored,
}
import vindor/setaside

// --- set-aside eligibility ---------------------------------------------------

pub fn normalize_handles_extract_quirks_test() {
  assert setaside.normalize("[\"SBA\"]") == Some("SBA")
  assert setaside.normalize("[\"\"]") == None
  assert setaside.normalize("NONE") == None
  assert setaside.normalize(" WOSB ") == Some("WOSB")
}

pub fn edwosb_can_prime_wosb_but_not_the_reverse_test() {
  let assert setaside.Eligible("edwosb") =
    setaside.eligibility(["edwosb"], Some("WOSB"))
  let assert setaside.NotEligible(_) =
    setaside.eligibility(["wosb"], Some("EDWOSB"))
}

pub fn any_sba_certification_counts_as_small_test() {
  let assert setaside.Eligible("hubzone") =
    setaside.eligibility(["hubzone"], Some("SBA"))
  let assert setaside.NotEligible(_) = setaside.eligibility([], Some("SBA"))
  let assert setaside.Open = setaside.eligibility([], None)
  let assert setaside.Unknown("LAS") =
    setaside.eligibility(["small"], Some("LAS"))
}

// --- matching -----------------------------------------------------------------

const now = "2026-11-15T00:00:00Z"

fn notice() -> Notice {
  Notice(
    notice_id: "n1",
    title: "Facility janitorial services",
    naics: Some("561720"),
    set_aside: Some("WOSB"),
    state: Some("VA"),
  )
}

fn query(seeking: String) -> Query {
  Query(
    notice: None,
    naics: [],
    states: [],
    seeking: Some(seeking),
    certifications: [],
    terms: [],
    now:,
  )
  |> match.with_notice(Some(notice()))
}

fn member(offering: String, certs: List(String)) -> Member {
  Member(
    did: "did:plc:m",
    name: "M",
    post: Some("at://did:plc:m/io.vindor.teaming.lookingFor/1"),
    offering: Some(offering),
    notice_id: None,
    naics: ["561720"],
    states: ["VA"],
    certifications: certs,
    first_contract: True,
    text: "Commercial cleaning, floor care, day porters",
    expires_at: None,
  )
}

pub fn notice_fills_in_naics_and_state_test() {
  let q = query("prime")
  assert q.naics == ["561720"]
  assert q.states == ["VA"]
}

pub fn eligible_prime_outranks_ineligible_prime_test() {
  let assert Some(eligible) =
    match.score_member(query("prime"), member("prime", ["wosb"]))
  let assert Some(ineligible) =
    match.score_member(query("prime"), member("prime", ["8a"]))
  assert eligible.score > ineligible.score
  assert list.contains(eligible.reasons, "WOSB: can prime this WOSB set-aside")
  assert list.contains(
    ineligible.reasons,
    "not eligible to prime this WOSB set-aside",
  )
}

pub fn posting_on_the_same_notice_ranks_first_test() {
  let on_notice = Member(..member("prime", ["wosb"]), notice_id: Some("n1"))
  let assert Some(a) = match.score_member(query("prime"), on_notice)
  let assert Some(b) =
    match.score_member(query("prime"), member("prime", ["wosb"]))
  assert a.score - b.score == 50
  assert list.contains(a.reasons, "posted on this notice")
}

pub fn naics_tiers_test() {
  assert match.naics_fit(["561720"], ["561720"]).0 == 25
  assert match.naics_fit(["561720"], ["561790"]).0 == 15
  assert match.naics_fit(["561720"], ["562111"]).0 == 5
  assert match.naics_fit(["561720"], ["541512"]).0 == 0
  // The best overlap wins regardless of list order.
  assert match.naics_fit(["541512", "561720"], ["561790", "561720"]).0 == 25
}

pub fn role_and_eligibility_alone_do_not_make_a_match_test() {
  // An SDVOSB engineering firm in NY offering to prime is not a match for
  // janitorial work just because it could prime the set-aside.
  let unrelated =
    Member(
      ..member("prime", ["wosb"]),
      naics: ["541330"],
      states: ["NY"],
      text: "energy controls engineering",
    )
  assert match.score_member(query("prime"), unrelated) == None
}

pub fn expired_posts_are_excluded_test() {
  let expired =
    Member(
      ..member("prime", ["wosb"]),
      expires_at: Some("2026-11-01T00:00:00Z"),
    )
  assert match.score_member(query("prime"), expired) == None
}

pub fn free_text_terms_add_points_test() {
  let q = Query(..query("prime"), terms: ["floor care", "hvac"])
  let assert Some(Scored(reasons:, ..)) =
    match.score_member(q, member("prime", ["wosb"]))
  assert list.contains(reasons, "mentions floor care")
}

fn prime() -> Prime {
  Prime(
    uei: Some("PRIMEUEI0001"),
    name: "BIG FACILITIES INC",
    naics: "561720",
    subawards: 4,
    total: 1_250_000.0,
    small_subs: 3,
    sub_states: ["VA", "MD"],
  )
}

pub fn primes_from_public_data_explain_themselves_test() {
  let assert Some(Scored(reasons:, ..)) =
    match.score_prime(query("prime"), prime())
  assert reasons
    == [
      "same NAICS 561720",
      "subcontracted 4 times ($1.3M) in NAICS 561720",
      "subbed to 3 small businesses",
      "works in VA",
    ]
}

pub fn primes_are_not_suggested_when_seeking_subs_test() {
  assert match.score_prime(query("sub"), prime()) == None
}

pub fn primes_in_unrelated_naics_are_dropped_test() {
  assert match.score_prime(query("prime"), Prime(..prime(), naics: "336411"))
    == None
}

pub fn money_formatting_test() {
  assert match.money(950.0) == "$950"
  assert match.money(66_864.5) == "$67K"
  assert match.money(1_250_000.0) == "$1.3M"
  assert match.money(3_400_000_000.0) == "$3.4B"
}
