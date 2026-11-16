import gleam/list
import gleam/option.{None, Some}
import gleam/string
import vindor/api/finder
import vindor/breakin.{
  type Candidate, type Query, AllWords, Candidate, NoWords, Query, SomeWords,
}
import vindor/price
import vindor/signals
import vindor/views/notices.{type Notice, Notice}

const today = "2026-11-15"

// --- text signals (snippets from real SAM.gov notices) --------------------------

pub fn signals_find_lowest_price_and_simplified_wording_test() {
  let s =
    signals.detect(
      "This is a combined synopsis/solicitation for commercial services prepared in accordance with FAR Part 13 Simplified Acquisition Procedures. Award will be made to the Lowest Price\nTechnically Acceptable (LPTA) offeror. A site visit is scheduled for 20 November.",
    )
  assert s.lowest_price
  assert s.simplified
  assert s.site_visit
  assert !s.past_performance
  assert !s.brand_name
}

pub fn signals_match_a_phrase_split_across_a_line_break_test() {
  let s =
    signals.detect("Offers are evaluated on price and past\r\n   performance.")
  assert s.past_performance
}

pub fn signals_find_sole_source_wording_test() {
  let s =
    signals.detect(
      "Sole Source- Naval Academy Catering. The Government intends to negotiate with only one responsible source.",
    )
  assert s.sole_source
  assert !signals.detect("Janitorial services, small business set-aside").sole_source
}

pub fn signals_on_empty_text_are_all_off_test() {
  assert signals.detect("") == signals.none
}

// --- price history --------------------------------------------------------------

pub fn price_summary_ignores_implausible_amounts_test() {
  // 12.5 is a unit price and 9.2e12 a typo; neither should move the range.
  let assert Some(p) =
    price.summarize([12.5, 40_000.0, 60_000.0, 90_000.0, 9.2e12])
  assert p.count == 3
  assert p.low == 40_000.0
  assert p.median == 60_000.0
  assert p.high == 90_000.0
}

pub fn price_summary_needs_three_awards_test() {
  assert price.summarize([40_000.0, 60_000.0]) == None
  assert price.summarize([]) == None
}

pub fn price_range_is_the_middle_of_a_large_sample_test() {
  // 1K..20K in 1K steps, plus one huge outlier: the range drops the tails.
  let amounts = [
    1000.0, 2000.0, 3000.0, 4000.0, 5000.0, 6000.0, 7000.0, 8000.0, 9000.0,
    10_000.0, 11_000.0, 12_000.0, 13_000.0, 14_000.0, 15_000.0, 16_000.0,
    17_000.0, 18_000.0, 19_000.0, 900_000_000.0,
  ]
  let assert Some(p) = price.summarize(amounts)
  assert p.count == 20
  assert p.low == 2000.0
  assert p.high == 18_000.0
  assert p.median == 10_500.0
}

// --- search words ---------------------------------------------------------------

pub fn search_terms_drop_filler_and_punctuation_test() {
  assert finder.search_terms("Janitorial services, and floor-care!")
    == ["janitorial", "floor", "care"]
}

pub fn search_terms_spell_out_it_test() {
  assert finder.search_terms("IT support") == ["information", "technology"]
}

pub fn search_terms_keep_filler_when_it_is_all_there_is_test() {
  assert finder.search_terms("support services") == ["support", "services"]
  assert finder.search_terms("  ") == []
}

// --- scoring --------------------------------------------------------------------

fn notice() -> Notice {
  Notice(
    notice_id: "n1",
    title: "Janitorial Services, Pikes Peak National Cemetery",
    notice_type: "Combined Synopsis/Solicitation",
    solicitation_number: Some("36C78627Q0001"),
    agency: Some("VETERANS AFFAIRS, DEPARTMENT OF"),
    office: Some("NATIONAL CEMETERY ADMIN (36C786)"),
    naics: Some("561720"),
    psc: Some("S201"),
    set_aside: Some("SDVOSBC"),
    state: Some("CO"),
    city: Some("Colorado Springs"),
    response_deadline: Some("2026-12-01T17:00:00-07:00"),
    posted_date: Some("2026-11-10 09:00:00"),
    link: None,
    description: None,
    award: None,
    signals: signals.Signals(
      ..signals.none,
      text_length: 2000,
      lowest_price: True,
    ),
  )
}

fn candidate(n: Notice) -> Candidate {
  Candidate(
    notice: n,
    title: AllWords,
    in_industry: False,
    industry: Some("Janitorial Services"),
    prices: None,
  )
}

fn query(certifications: List(String)) -> Query {
  Query(
    terms: ["janitorial"],
    industry_known: False,
    naics: [],
    state: Some("CO"),
    certifications:,
    today:,
  )
}

fn has(lines: List(String), text: String) -> Bool {
  list.any(lines, string.contains(_, text))
}

pub fn eligible_first_timer_gets_reasons_test() {
  let assert Some(f) = breakin.score(query(["sdvosb"]), candidate(notice()))
  assert f.stage == breakin.BidNow
  assert f.days_left == Some(16)
  assert f.needs_partner == []
  assert has(f.reasons, "Title matches \"janitorial\"")
  assert has(f.reasons, "Reserved for businesses like yours: SDVOSB set-aside")
  assert has(f.reasons, "doesn't mention past performance")
  assert has(f.reasons, "lowest acceptable price")
  assert has(f.reasons, "Work is in CO")
}

pub fn ineligible_searcher_is_told_which_partner_they_need_test() {
  let assert Some(eligible) =
    breakin.score(query(["sdvosb"]), candidate(notice()))
  let assert Some(f) = breakin.score(query(["wosb"]), candidate(notice()))
  assert f.needs_partner == ["sdvosb"]
  assert has(f.cautions, "you'd need a partner who is SDVOSB to lead the bid")
  assert f.score < eligible.score
}

pub fn small_business_set_aside_partner_is_just_small_business_test() {
  // A searcher who ticked nothing can't be assumed small.
  let n = Notice(..notice(), set_aside: Some("SBA"))
  let assert Some(f) = breakin.score(query([]), candidate(n))
  assert has(f.reasons, "Reserved for certain businesses")
  assert f.needs_partner == []
}

pub fn irrelevant_notice_is_excluded_however_friendly_test() {
  let c = Candidate(..candidate(notice()), title: NoWords)
  assert breakin.score(query(["sdvosb"]), c) == None
  // ...but it can still be assessed on its own page.
  let assert Some(_) = breakin.assess(query(["sdvosb"]), c)
}

pub fn shared_industry_code_counts_as_relevant_test() {
  let c = Candidate(..candidate(notice()), title: NoWords, in_industry: True)
  let assert Some(f) = breakin.score(query(["sdvosb"]), c)
  assert has(
    f.reasons,
    "Classed as Janitorial Services (561720), the industry for \"janitorial\"",
  )
}

pub fn a_partial_title_match_ranks_below_a_full_one_and_says_which_word_test() {
  let q = Query(..query(["sdvosb"]), terms: ["office", "cleaning"])
  let n = Notice(..notice(), title: "10--ROD,CLEANING,SMALL ARM")
  let assert Some(full) = breakin.score(q, candidate(n))
  let assert Some(partial) =
    breakin.score(q, Candidate(..candidate(n), title: SomeWords))
  assert has(full.reasons, "Title matches \"office cleaning\"")
  assert has(partial.reasons, "Title mentions \"cleaning\"")
  assert !has(partial.reasons, "office")
  assert partial.score < full.score
  // Classed in the industry the search is about, a partial match counts for more.
  let assert Some(in_code) =
    breakin.score(
      q,
      Candidate(..candidate(n), title: SomeWords, in_industry: True),
    )
  assert has(
    in_code.reasons,
    "Classed as Janitorial Services (561720); title mentions \"cleaning\"",
  )
  assert in_code.score > partial.score
}

pub fn a_title_match_outside_the_known_industry_ranks_below_one_inside_test() {
  // "Food Services for the Marine Security Guard Detachment" is not security
  // guard work, and its industry code says so.
  let q =
    Query(
      ..query(["sdvosb"]),
      terms: ["security", "guard"],
      industry_known: True,
    )
  let assert Some(outside) = breakin.score(q, candidate(notice()))
  let assert Some(inside) =
    breakin.score(
      q,
      Candidate(..candidate(notice()), title: NoWords, in_industry: True),
    )
  assert inside.score > outside.score
}

pub fn closed_and_non_actionable_notices_are_excluded_test() {
  let closed =
    Notice(..notice(), response_deadline: Some("2026-11-14T17:00:00-07:00"))
  assert breakin.score(query(["sdvosb"]), candidate(closed)) == None
  let award = Notice(..notice(), notice_type: "Award Notice")
  assert breakin.score(query(["sdvosb"]), candidate(award)) == None
}

pub fn past_performance_wording_is_a_caution_not_a_reason_test() {
  let n =
    Notice(
      ..notice(),
      signals: signals.Signals(
        ..signals.none,
        text_length: 2000,
        past_performance: True,
      ),
    )
  let assert Some(f) = breakin.score(query(["sdvosb"]), candidate(n))
  assert has(f.cautions, "Mentions past performance")
  assert !has(f.reasons, "past performance")
}

pub fn short_summary_says_nothing_about_past_performance_test() {
  let n =
    Notice(
      ..notice(),
      signals: signals.Signals(..signals.none, text_length: 40),
    )
  let assert Some(f) = breakin.score(query(["sdvosb"]), candidate(n))
  assert !has(f.reasons, "past performance")
  assert !has(f.cautions, "past performance")
}

pub fn sole_source_is_flagged_and_ranked_below_a_real_competition_test() {
  let assert Some(open) = breakin.score(query(["sdvosb"]), candidate(notice()))
  let n = Notice(..notice(), set_aside: Some("SDVOSBS"))
  let assert Some(f) = breakin.score(query(["sdvosb"]), candidate(n))
  assert has(f.cautions, "one company it has already chosen")
  assert f.score < open.score
}

pub fn sole_source_wording_is_a_caution_and_costs_points_test() {
  let assert Some(plain) = breakin.score(query(["sdvosb"]), candidate(notice()))
  let n =
    Notice(
      ..notice(),
      signals: signals.Signals(..notice().signals, sole_source: True),
    )
  let assert Some(f) = breakin.score(query(["sdvosb"]), candidate(n))
  assert has(f.cautions, "may already have one company in mind")
  assert f.score < plain.score
}

pub fn undecided_sources_sought_explains_how_set_asides_happen_test() {
  let n = Notice(..notice(), notice_type: "Sources Sought", set_aside: None)
  let assert Some(f) = breakin.score(query(["small"]), candidate(n))
  assert f.stage == breakin.Upcoming
  assert has(f.reasons, "No set-aside decided yet")
}

pub fn small_typical_awards_are_a_reason_test() {
  let prices =
    Some(price.Summary(count: 14, low: 12_000.0, median: 85_000.0, high: 1.4e6))
  let c = Candidate(..candidate(notice()), prices:)
  let assert Some(f) = breakin.score(query(["sdvosb"]), c)
  assert has(f.reasons, "Similar awards are small: median $85K across 14")
  let big =
    Some(price.Summary(count: 14, low: 1.0e6, median: 4.0e6, high: 9.0e6))
  let assert Some(f) =
    breakin.score(query(["sdvosb"]), Candidate(..c, prices: big))
  assert !has(f.reasons, "Similar awards")
  assert f.prices == big
}

pub fn a_set_aside_for_your_program_beats_a_general_one_test() {
  let general = Notice(..notice(), set_aside: Some("SBA"))
  let assert Some(narrow) =
    breakin.score(query(["sdvosb", "small"]), candidate(notice()))
  let assert Some(wide) =
    breakin.score(query(["sdvosb", "small"]), candidate(general))
  assert narrow.score > wide.score
  assert has(wide.reasons, "(you: small business)")
  assert has(narrow.reasons, "(you: SDVOSB)")
}

pub fn more_time_to_respond_ranks_higher_test() {
  let soon =
    Notice(..notice(), response_deadline: Some("2026-11-19T17:00:00-07:00"))
  let assert Some(later) = breakin.score(query(["sdvosb"]), candidate(notice()))
  let assert Some(f) = breakin.score(query(["sdvosb"]), candidate(soon))
  assert f.days_left == Some(4)
  assert has(f.cautions, "only realistic if you're already registered")
  assert f.score < later.score
}

pub fn closing_soon_is_a_caution_test() {
  let n =
    Notice(..notice(), response_deadline: Some("2026-11-16T17:00:00-07:00"))
  let assert Some(f) = breakin.score(query(["sdvosb"]), candidate(n))
  assert f.days_left == Some(1)
  assert has(f.cautions, "Closes tomorrow")
}

pub fn rank_orders_by_score_test() {
  let assert Some(a) = breakin.score(query(["sdvosb"]), candidate(notice()))
  let assert Some(b) = breakin.score(query(["wosb"]), candidate(notice()))
  let assert [first, _] = breakin.rank([b, a], 10)
  assert first.score == a.score
  assert list.length(breakin.rank([b, a], 1)) == 1
}
