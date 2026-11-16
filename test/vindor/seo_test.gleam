import gleam/list
import gleam/option.{None, Some}
import gleam/string
import vindor/api/finder
import vindor/api/pages
import vindor/api/seo
import vindor/breakin.{type Found, Candidate, NoWords, Query}
import vindor/signals
import vindor/views/notices.{type Notice, Notice}

const site = "https://find.vindor.io"

fn notice(id: String, deadline: String) -> Notice {
  Notice(
    notice_id: id,
    title: "JANITORIAL SERVICES, BUILDING 12",
    notice_type: "Solicitation",
    solicitation_number: Some("FA251726Q0001"),
    agency: Some("INTERIOR, DEPARTMENT OF THE"),
    office: None,
    naics: Some("561720"),
    psc: None,
    set_aside: Some("SBA"),
    state: Some("CO"),
    city: Some("DENVER"),
    response_deadline: Some(deadline),
    posted_date: Some("2026-11-02 09:15:00"),
    link: None,
    description: None,
    award: None,
    signals: signals.Signals(..signals.none, text_length: 900),
  )
}

fn assessed(n: Notice) -> Found {
  let assert Some(found) =
    breakin.assess(
      Query(
        terms: [],
        industry_known: False,
        naics: [],
        state: None,
        certifications: [],
        today: "2026-11-15",
      ),
      Candidate(
        notice: n,
        title: NoWords,
        in_industry: True,
        industry: None,
        prices: None,
      ),
    )
  found
}

fn trade_page(count: Int) -> String {
  let found =
    list.repeat(Nil, count)
    |> list.index_map(fn(_, i) {
      assessed(notice("id" <> string.inspect(i), "2026-12-10"))
    })
  pages.trade(pages.TradePage(
    trade: finder.Trade(
      code: "561720",
      title: Some("Janitorial Services"),
      open: count,
      latest: None,
    ),
    found:,
    prices: None,
    site:,
  ))
}

const noindex = "<meta name=\"robots\" content=\"noindex\">"

pub fn robots_allows_pages_and_points_at_the_sitemap_test() {
  let robots = seo.robots(site)
  assert string.contains(robots, "User-agent: *\nAllow: /\n")
  assert string.contains(robots, "Disallow: /join\n")
  assert string.contains(robots, "Disallow: /oauth/\n")
  assert string.contains(robots, "Disallow: /signout\n")
  assert string.contains(robots, "Sitemap: https://find.vindor.io/sitemap.xml")
  // Contract and industry pages must not be blocked.
  assert !string.contains(robots, "Disallow: /notice")
  assert !string.contains(robots, "Disallow: /trade")
}

pub fn contracts_split_into_files_of_at_most_50_000_test() {
  assert seo.max_urls == 50_000
  assert seo.files_needed(0, seo.max_urls) == 1
  assert seo.files_needed(3159, seo.max_urls) == 1
  assert seo.files_needed(50_000, seo.max_urls) == 1
  assert seo.files_needed(50_001, seo.max_urls) == 2
  assert seo.files_needed(120_000, seo.max_urls) == 3
}

pub fn the_index_lists_every_file_then_industries_test() {
  let index = seo.index(site, 2, "2026-11-15")
  assert string.contains(
    index,
    "<sitemap><loc>https://find.vindor.io/sitemaps/notices-1.xml</loc><lastmod>2026-11-15</lastmod></sitemap><sitemap><loc>https://find.vindor.io/sitemaps/notices-2.xml</loc>",
  )
  assert string.contains(index, "/sitemaps/trades.xml</loc>")
  assert !string.contains(index, "notices-3.xml")
}

pub fn urls_are_escaped_and_bad_dates_left_out_test() {
  let set =
    seo.urlset([
      #(site <> "/notice/a&b", Some("2026-11-02 09:15:00")),
      #(site <> "/notice/c", Some("11/02/2026")),
      #(site <> "/notice/d", None),
    ])
  assert string.starts_with(set, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
  assert string.contains(
    set,
    "<url><loc>https://find.vindor.io/notice/a&amp;b</loc><lastmod>2026-11-02</lastmod></url>",
  )
  assert string.contains(
    set,
    "<url><loc>https://find.vindor.io/notice/c</loc></url>",
  )
  assert string.contains(
    set,
    "<url><loc>https://find.vindor.io/notice/d</loc></url>",
  )
}

pub fn industry_pages_are_indexed_only_with_enough_contracts_test() {
  let thin = trade_page(seo.trade_min - 1)
  let full = trade_page(seo.trade_min)
  assert string.contains(thin, noindex)
  assert !string.contains(full, noindex)
  assert string.contains(
    full,
    "<link rel=\"canonical\" href=\"https://find.vindor.io/trade/561720\">",
  )
  // Every contract on the page links to its own page.
  assert list.length(string.split(full, "<a href=\"/notice/")) - 1
    == seo.trade_min
}

pub fn closed_contracts_are_not_indexed_test() {
  let n = notice("42ac1dc2135f42c89a2be925fcc27038", "2026-12-10")
  let page = fn(found) {
    pages.notice(pages.NoticePage(
      notice: n,
      found:,
      comparables: [],
      members: [],
      primes: [],
      context: [],
      posted: False,
      site:,
    ))
  }
  let open = page(Some(assessed(n)))
  assert !string.contains(open, noindex)
  assert string.contains(open, "<a href=\"/trade/561720\">")
  assert string.contains(page(None), noindex)
}

pub fn sign_in_and_missing_pages_are_not_indexed_test() {
  assert string.contains(pages.not_found(), noindex)
}
