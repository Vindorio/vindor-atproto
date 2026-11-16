import gleam/dict
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import vindor/api/finder
import vindor/api/pages
import vindor/breakin.{type Found, AllWords, Candidate, Query}
import vindor/picks
import vindor/signals
import vindor/stats
import vindor/text
import vindor/views/notices.{type Notice, Notice}

const today = "2026-11-15"

const link = "https://vindor.io/notice/42ac1dc2135f42c89a2be925fcc27038?from=bluesky"

fn notice(title: String, deadline: String) -> Notice {
  Notice(
    notice_id: "42ac1dc2135f42c89a2be925fcc27038",
    title:,
    notice_type: "Solicitation",
    solicitation_number: Some("FA251726Q0001"),
    agency: Some("INTERIOR, DEPARTMENT OF THE"),
    office: None,
    naics: Some("561720"),
    psc: None,
    set_aside: Some("SBA"),
    state: Some("CO"),
    city: Some("COLORADO SPRINGS"),
    response_deadline: Some(deadline),
    posted_date: None,
    link: Some("https://sam.gov/opp/42ac/view"),
    description: None,
    award: None,
    signals: signals.Signals(
      ..signals.none,
      text_length: 900,
      lowest_price: True,
    ),
  )
}

fn found(n: Notice) -> Found {
  let assert Some(found) =
    breakin.score(
      Query(
        terms: ["janitorial"],
        industry_known: True,
        naics: [],
        state: Some("CO"),
        certifications: ["small"],
        today:,
      ),
      Candidate(
        notice: n,
        title: AllWords,
        in_industry: True,
        industry: Some("Janitorial Services"),
        prices: None,
      ),
    )
  found
}

pub fn a_bluesky_post_states_facts_and_ends_with_the_link_test() {
  let n = notice("S201--PIKES PEAK JANITORIAL BASE PLUS 4", "2026-12-10")
  let post = picks.bluesky(n, Some(found(n)), link)
  assert string.starts_with(
    post,
    "Open now: Pikes Peak Janitorial Base Plus 4 (Colorado Springs, CO). Small business set-aside.",
  )
  assert string.contains(
    post,
    "The notice summary doesn't mention past performance.",
  )
  assert string.contains(post, "25 days left to bid.")
  assert string.ends_with(post, link)
  assert string.length(post) <= picks.max_post
}

pub fn a_bluesky_post_fits_however_long_the_title_is_test() {
  let n =
    notice(
      string.repeat("Janitorial and custodial services ", 12),
      "2026-12-10",
    )
  let post = picks.bluesky(n, Some(found(n)), link)
  assert string.length(post) <= picks.max_post
  assert string.ends_with(post, link)
  // The title gives way; the facts stay.
  assert string.contains(post, "…")
  assert string.contains(post, "Small business set-aside.")
  assert string.contains(post, "25 days left to bid.")
  // A notice that isn't open for offers still gets a short, plain post.
  let closed = picks.bluesky(n, None, link)
  assert string.length(closed) <= picks.max_post
  assert !string.contains(closed, "Open now")
}

/// Posts describe the notice. They never say who will win.
pub fn drafts_never_promise_a_win_test() {
  let n = notice("Janitorial services, Building 4", "2026-12-10")
  let f = found(n)
  let drafts =
    string.lowercase(
      picks.bluesky(n, Some(f), link) <> picks.reddit(n, f, link),
    )
  list.each(
    [
      "you'll win",
      "you will win",
      "guarantee",
      "easy win",
      "undercut",
      "sure thing",
    ],
    fn(promise) {
      assert !string.contains(drafts, promise)
    },
  )
}

pub fn a_reddit_reply_gives_the_reasons_not_how_the_search_matched_test() {
  let n = notice("Janitorial services, Building 4", "2026-12-10")
  let reply = picks.reddit(n, found(n), link)
  assert string.contains(reply, "**Janitorial services, Building 4**")
  assert string.contains(reply, "Department of the Interior")
  assert string.contains(reply, "- Closes Dec 10, 2026 (25 days left)")
  assert string.contains(reply, "https://sam.gov/opp/42ac/view")
  assert string.contains(reply, "I built vindor")
  assert !string.contains(reply, "Title matches")
}

pub fn only_contracts_with_time_to_respond_are_worth_posting_test() {
  assert picks.worth_posting(found(notice("Janitorial", "2026-12-10")))
  // 13 days: SAM.gov registration alone can take longer.
  assert !picks.worth_posting(found(notice("Janitorial", "2026-11-28")))
  // A year out is an open-ended announcement, not a job.
  assert !picks.worth_posting(found(notice("Janitorial", "2027-11-10")))
  // Open to companies of any size: not the one to send a newcomer after.
  assert !picks.worth_posting(found(
    Notice(..notice("Janitorial", "2026-12-10"), set_aside: None),
  ))
  // Sole-source wording: the agency already has a company in mind.
  let wired =
    Notice(
      ..notice("Janitorial", "2026-12-10"),
      signals: signals.Signals(..signals.none, sole_source: True),
    )
  assert !picks.worth_posting(found(wired))
  // Reserved for a certification the searcher doesn't hold.
  let reserved =
    Notice(..notice("Janitorial", "2026-12-10"), set_aside: Some("SDVOSBC"))
  assert !picks.worth_posting(found(reserved))
}

pub fn a_search_link_previews_as_what_it_found_test() {
  let in_colorado = found(notice("PIKES PEAK JANITORIAL", "2026-12-10"))
  let elsewhere =
    found(
      Notice(..notice("Cottonwood janitorial", "2026-12-15"), state: Some("AZ")),
    )
  let results = fn(found) {
    finder.Results(
      terms: ["janitorial"],
      industries: [],
      found:,
      teammates: dict.new(),
    )
  }
  let assert Some(#(title, description)) =
    pages.search_preview(results([elsewhere, in_colorado]), Some("CO"), 100)
  assert title
    == "1 open janitorial contract in Colorado, ranked for first-time bidders | vindor"
  assert string.starts_with(
    description,
    "Top match: Pikes Peak Janitorial, closes Dec 10, 2026.",
  )
  // No state, or nothing in the state: count everything open.
  let assert Some(#(title, _)) =
    pages.search_preview(results([elsewhere, in_colorado]), Some("TX"), 100)
  assert title
    == "2 open janitorial contracts, ranked for first-time bidders | vindor"
  // At the limit the count is a floor.
  let assert Some(#(title, _)) =
    pages.search_preview(results([elsewhere, in_colorado]), None, 2)
  assert string.starts_with(title, "2+ open janitorial contracts")
  // Words no open contract's title contains are not repeated to strangers:
  // the preview names the industry instead, or stays ordinary.
  let odd = fn(industries) {
    finder.Results(
      terms: ["rude", "janitorial"],
      industries:,
      found: [in_colorado],
      teammates: dict.new(),
    )
  }
  let assert Some(#(title, _)) =
    pages.search_preview(
      odd([#("561720", "Janitorial Services")]),
      Some("CO"),
      100,
    )
  assert title
    == "1 open contract in Colorado for Janitorial Services, ranked for first-time bidders | vindor"
  assert pages.search_preview(odd([]), Some("CO"), 100) == None
  // Nothing open: the ordinary preview.
  assert pages.search_preview(results([]), Some("CO"), 100) == None
}

pub fn source_tags_are_short_plain_words_test() {
  assert stats.clean("Reddit") == Ok("reddit")
  assert stats.clean(" bluesky-launch ") == Ok("bluesky-launch")
  assert stats.clean("") == Error(Nil)
  assert stats.clean("<script>") == Error(Nil)
  assert stats.clean("two words") == Error(Nil)
  assert stats.clean(string.repeat("a", 25)) == Error(Nil)
}

pub fn text_reads_like_a_person_wrote_it_test() {
  assert text.soften("BARSTOW/DUMONT JANITORIAL SERVICES")
    == "Barstow/Dumont Janitorial Services"
  assert text.soften("Already Mixed Case") == "Already Mixed Case"
  assert text.agency("INTERIOR, DEPARTMENT OF THE")
    == "Department of the Interior"
  assert text.agency("VETERANS AFFAIRS, DEPARTMENT OF")
    == "Department of Veterans Affairs"
  assert text.agency("GENERAL SERVICES ADMINISTRATION")
    == "General Services Administration"
  assert text.without_code_prefix("S201--Janitorial Services")
    == "Janitorial Services"
  assert text.without_code_prefix("Design--build of a warehouse annex")
    == "Design--build of a warehouse annex"
  assert text.state_name("co") == "Colorado"
  assert text.clip("abcdef", 4) == "abc…"
}

pub fn a_pick_names_the_trade_and_the_place_once_test() {
  let named = found(notice("HVAC replacement, Colorado Springs", "2026-12-10"))
  assert picks.on_topic(named, ["hvac"])
  assert !picks.on_topic(
    found(notice("Cattle dip vat drip pad", "2026-12-10")),
    [
      "hvac",
    ],
  )
  assert !picks.on_topic(named, [])
  let post = picks.bluesky(named.notice, Some(named), link)
  assert string.starts_with(
    post,
    "Open now: HVAC replacement, Colorado Springs. Small business",
  )
}
