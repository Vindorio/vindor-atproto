//// Server-rendered HTML. The contract page is rendered here rather than in
//// the browser so that a link pasted into Reddit or Bluesky carries a real
//// title and summary: the page is what people share.

import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/uri
import vindor/api/finder.{type Comparable}
import vindor/api/search
import vindor/api/seo
import vindor/breakin.{type Found}
import vindor/match.{type Member, type Prime, type Scored}
import vindor/picks
import vindor/price
import vindor/setaside
import vindor/text.{capitalise, clip, long_date, soften}
import vindor/views/notices.{type Notice}
import wisp

pub type NoticePage {
  NoticePage(
    notice: Notice,
    found: Option(Found),
    comparables: List(Comparable),
    members: List(Scored(Member)),
    primes: List(Scored(Prime)),
    /// The visitor's state and certifications, carried in the query string.
    context: List(#(String, String)),
    /// The visitor has just posted on this notice.
    posted: Bool,
    /// Where this site lives, e.g. "https://vindor.io". Share links and
    /// preview images have to be absolute.
    site: String,
  )
}

pub fn notice(page: NoticePage) -> String {
  let n = page.notice
  let title = n.title <> " | vindor"
  let summary = summary(page)
  layout(
    title:,
    description: summary,
    social: Some(Social(
      url: picks.link(page.site, n.notice_id, None),
      image: card_image(page.site),
    )),
    // A closed notice stays up for its award history, but isn't a search
    // result anyone should land on.
    index: option.is_some(page.found),
    body: string.concat([
      "<p class=\"meta\" style=\"margin-top:28px\"><a href=\"/",
      query_string(page.context),
      "\">← Find contracts</a></p>",
      case page.posted {
        True ->
          "<p class=\"banner\" role=\"status\">You're in. Your post will show up under “Find a teammate” within a few seconds; reload to see it.</p>"
        False -> ""
      },
      "<h1 style=\"margin-top:8px\">",
      esc(n.title),
      "</h1>",
      "<p class=\"lede\">",
      esc(string.join(
        list.filter_map(
          [option.map(n.agency, text.agency), option.map(n.office, soften)],
          option.to_result(_, Nil),
        ),
        " · ",
      )),
      "</p>",
      facts(page),
      verdict(page),
      prices(page),
      teammates(page),
      share(page),
      primes(page),
      checklist(n),
      description(n),
    ]),
  )
}

pub fn not_found() -> String {
  layout(
    title: "Contract not found | vindor",
    description: "That contract isn't in today's data.",
    social: None,
    index: False,
    body: "<h1>We couldn't find that contract.</h1><p class=\"lede\">It may have closed and dropped out of the open list.</p><p><a class=\"button\" href=\"/\">Find open contracts</a></p>",
  )
}

/// The join page for a visitor who isn't signed in.
pub fn sign_in(
  notice notice: Option(Notice),
  error error: Option(String),
  return_to return_to: String,
  broad_access broad_access: Bool,
) -> String {
  layout(
    title: "Join vindor",
    description: "Sign in to find a teammate for a government contract.",
    index: False,
    social: None,
    body: string.concat([
      "<h1>Find a teammate for this contract.</h1>",
      going_for(notice),
      banner(error),
      "<form class=\"finder card\" method=\"post\" action=\"/oauth/login\">",
      "<input type=\"hidden\" name=\"return_to\" value=\"",
      esc(return_to),
      "\">",
      "<label class=\"field\">Your Bluesky handle",
      "<input type=\"text\" name=\"handle\" placeholder=\"you.bsky.social\" autocomplete=\"username\" autocapitalize=\"none\" spellcheck=\"false\" required></label>",
      "<div><button type=\"submit\">Sign in with Bluesky</button></div>",
      "<p class=\"hint\">You'll confirm on Bluesky's own page; we never see your password. ",
      case broad_access {
        True ->
          "Bluesky will ask for broad access to your account. vindor only uses it to save your vindor profile and posts."
        False ->
          "We ask for one permission: to save your vindor profile and posts to your account."
      },
      "</p>",
      "<p class=\"hint\">No account? <a href=\"https://bsky.app\" rel=\"noopener\">Create one free at bsky.app</a>, then come back.</p>",
      "</form>",
      "<p class=\"hint\" style=\"margin-top:16px\">Everything you post on vindor is public, so the right teammate can find you.</p>",
    ]),
  )
}

/// The join page for a signed-in member: say you're going for a contract.
/// New members also fill in a short profile.
pub fn join_form(
  handle handle: String,
  notice notice: Option(Notice),
  has_profile has_profile: Bool,
  error error: Option(String),
) -> String {
  let profile_fields = case has_profile {
    True -> ""
    False ->
      string.concat([
        "<label class=\"field\">Business name<input type=\"text\" name=\"name\" maxlength=\"64\" required></label>",
        "<label class=\"field\">What does your business do?<textarea name=\"capabilities\" rows=\"3\" maxlength=\"1000\" placeholder=\"Commercial cleaning for offices and clinics, 6 staff, bonded and insured.\"></textarea></label>",
        "<label class=\"field\">Home state (two letters)<input type=\"text\" name=\"state\" maxlength=\"2\" pattern=\"[A-Za-z]{2}\" style=\"max-width:6em\"></label>",
        "<fieldset><legend>Your business is…</legend><div class=\"chips\">",
        string.concat(
          list.map(certifications, fn(c) {
            "<label><input type=\"checkbox\" name=\"certifications\" value=\""
            <> c.0
            <> "\""
            <> case c.0 {
              "small" -> " checked"
              _ -> ""
            }
            <> ">"
            <> c.1
            <> "</label>"
          }),
        ),
        "</div></fieldset>",
      ])
  }
  layout(
    title: "Join vindor",
    description: "Say you're going for a government contract and find a teammate.",
    social: None,
    index: False,
    body: string.concat([
      "<h1>Tell people you're going for it.</h1>",
      going_for(notice),
      banner(error),
      "<form class=\"finder card\" method=\"post\" action=\"/join\">",
      case notice {
        Some(n) ->
          "<input type=\"hidden\" name=\"notice\" value=\""
          <> esc(n.notice_id)
          <> "\">"
        None -> ""
      },
      profile_fields,
      "<fieldset><legend>On this contract, I want to…</legend><div class=\"chips\">",
      "<label><input type=\"radio\" name=\"offering\" value=\"prime\">Lead the bid</label>",
      "<label><input type=\"radio\" name=\"offering\" value=\"sub\">Work under a lead</label>",
      "<label><input type=\"radio\" name=\"offering\" value=\"partner\" checked>Either: partner up</label>",
      "</div></fieldset>",
      "<label class=\"field\">What you bring, and who you're looking for<textarea name=\"summary\" rows=\"3\" maxlength=\"1000\" required placeholder=\"We can staff the day shift and supply equipment. Looking for a certified lead with federal experience.\"></textarea></label>",
      "<div><button type=\"submit\">Post it</button></div>",
      "<p class=\"hint\">This is public and saved to your own Bluesky account (@",
      esc(handle),
      "). Don't put prices in it: agree those privately, inside your team.</p>",
      "</form>",
      "<form method=\"post\" action=\"/signout\" style=\"margin-top:16px\"><button class=\"button quiet\" type=\"submit\">Sign out</button></form>",
    ]),
  )
}

const certifications = [
  #("small", "A small business"),
  #("wosb", "Woman-owned (WOSB)"),
  #("edwosb", "Econ. disadvantaged woman-owned (EDWOSB)"),
  #("sdvosb", "Service-disabled veteran-owned (SDVOSB)"),
  #("vosb", "Veteran-owned (VOSB)"),
  #("8a", "8(a)"),
  #("hubzone", "HUBZone"),
  #("indian", "Native American-owned"),
]

fn going_for(notice: Option(Notice)) -> String {
  case notice {
    Some(n) ->
      "<p class=\"lede\">You're going for: <a href=\"/notice/"
      <> esc(uri.percent_encode(n.notice_id))
      <> "\">"
      <> esc(n.title)
      <> "</a></p>"
    None -> ""
  }
}

fn banner(message: Option(String)) -> String {
  case message {
    Some(text) ->
      "<p class=\"banner warn\" role=\"alert\">" <> esc(text) <> "</p>"
    None -> ""
  }
}

// --- sections -------------------------------------------------------------------

fn facts(page: NoticePage) -> String {
  let n = page.notice
  let fact = fn(label, value) {
    case value {
      Some(v) ->
        "<div class=\"fact\"><b>" <> label <> "</b>" <> esc(v) <> "</div>"
      None -> ""
    }
  }
  let place = case n.city, n.state {
    Some(city), Some(state) -> Some(soften(city) <> ", " <> state)
    None, Some(state) -> Some(state)
    Some(city), None -> Some(soften(city))
    None, None -> None
  }
  string.concat([
    "<div class=\"facts\">",
    fact(
      "Closes",
      option.map(n.response_deadline, fn(d) {
        long_date(d)
        <> case option.then(page.found, fn(f) { f.days_left }) {
          Some(0) -> " (today)"
          Some(1) -> " (tomorrow)"
          Some(days) -> " (" <> int.to_string(days) <> " days)"
          None -> ""
        }
      }),
    ),
    fact("Stage", Some(n.notice_type)),
    fact(
      "Who can bid",
      Some(case n.set_aside {
        Some(code) -> capitalise(setaside.label(code))
        None -> "Any size company"
      }),
    ),
    fact("Where", place),
    case n.naics {
      Some(code) ->
        "<div class=\"fact\"><b>Industry code</b><a href=\"/trade/"
        <> esc(uri.percent_encode(code))
        <> "\">"
        <> esc(code)
        <> ": more like this</a></div>"
      None -> ""
    },
    fact("Solicitation", n.solicitation_number),
    "</div>",
  ])
}

fn verdict(page: NoticePage) -> String {
  case page.found {
    None ->
      "<h2>Not open for offers</h2><p>This notice is closed, or is a record of an award rather than a request for offers.</p>"
    Some(f) ->
      string.concat([
        "<h2>",
        case f.stage, f.needs_partner {
          breakin.BidNow, [] -> "Why a first-timer has a shot"
          breakin.BidNow, _ -> "How you could get in on this"
          breakin.Upcoming, _ -> "Why reply now"
        },
        "</h2><div class=\"card\">",
        case f.stage, f.reasons {
          breakin.Upcoming, _ ->
            "<p style=\"margin-top:0\">The agency is still planning this purchase. Replying is how a small business gets on its radar before the contract is written.</p>"
          breakin.BidNow, [] ->
            "<p style=\"margin-top:0\">Nothing in the notice summary makes this especially friendly to a first-time bidder.</p>"
          breakin.BidNow, _ -> ""
        },
        bullets("why", f.reasons),
        bullets("watch", f.cautions),
        "</div>",
      ])
  }
}

fn prices(page: NoticePage) -> String {
  let summary = case
    option.then(page.found, fn(f) { f.prices }),
    page.notice.naics
  {
    Some(p), Some(code) ->
      "<p>Across "
      <> int.to_string(p.count)
      <> " recent awards in industry code "
      <> esc(code)
      <> ", the median was <strong>"
      <> match.money(p.median)
      <> "</strong> (most between "
      <> match.money(p.low)
      <> " and "
      <> match.money(p.high)
      <> ").</p>"
    _, _ -> ""
  }
  case page.comparables {
    [] -> ""
    rows ->
      string.concat([
        "<h2>What similar work sold for</h2>",
        summary,
        "<div class=\"scroll\"><table><thead><tr><th>Awarded for</th><th>Winner</th><th class=\"num\">Amount</th><th class=\"num\">Date</th></tr></thead><tbody>",
        string.concat(
          list.map(rows, fn(c) {
            string.concat([
              "<tr><td>",
              case c.link {
                Some(link) ->
                  "<a href=\""
                  <> esc(link)
                  <> "\" rel=\"noopener\">"
                  <> esc(clip(c.title, 70))
                  <> "</a>"
                None -> esc(clip(c.title, 70))
              },
              case c.same_office {
                True -> " <span class=\"tag\">same office</span>"
                False -> ""
              },
              "</td><td>",
              esc(clip(soften(c.awardee), 40)),
              "</td><td class=\"num\">",
              match.money(c.amount),
              "</td><td class=\"num\">",
              esc(long_date(c.date)),
              "</td></tr>",
            ])
          }),
        ),
        "</tbody></table></div>",
        "<p class=\"hint\" style=\"margin-top:8px\">From award notices published on SAM.gov. Use them to judge the size of the job, not as a price to copy.</p>",
      ])
  }
}

fn teammates(page: NoticePage) -> String {
  let n = page.notice
  let on_notice =
    list.filter(page.members, fn(m) {
      m.candidate.notice_id == Some(n.notice_id)
    })
  let people = fn(members: List(Scored(Member))) {
    "<ul class=\"people\">"
    <> string.concat(
      list.map(members, fn(m) {
        "<li><strong>"
        <> esc(m.candidate.name)
        <> "</strong><span>"
        <> esc(string.join(m.reasons, " · "))
        <> "</span></li>"
      }),
    )
    <> "</ul>"
  }
  let partner_note = case option.map(page.found, fn(f) { f.needs_partner }) {
    Some([_, ..] as certs) ->
      "<p>To lead this bid you'd need a partner who is "
      <> esc(string.join(list.map(certs, breakin.cert_name), " or "))
      <> ". You can still be on the team.</p>"
    _ -> ""
  }
  string.concat([
    "<h2>Find a teammate</h2><div class=\"card cta\">",
    partner_note,
    case on_notice, page.members {
      [], [] ->
        "<p style=\"margin:0\">Nobody has said they're going for this one yet. Be the first, and anyone who finds this page can reach you.</p>"
      [], others ->
        "<p style=\"margin:0\">Nobody has said they're going for this one yet. These members do this kind of work:</p>"
        <> people(list.take(others, 4))
      going, _ ->
        "<p style=\"margin:0\">"
        <> int.to_string(list.length(going))
        <> case going {
          [_] -> " member is"
          _ -> " members are"
        }
        <> " looking to team on this:</p>"
        <> people(going)
    },
    "<a class=\"button\" href=\"/join?notice=",
    esc(uri.percent_encode(n.notice_id)),
    "\">I'm going for this. Find me a teammate</a>",
    "<p class=\"hint\">One team, one bid: teaming up to submit a single offer is normal and legal. Agreeing on prices with a company that is bidding separately is not.</p>",
    "</div>",
  ])
}

fn primes(page: NoticePage) -> String {
  case page.primes {
    [] -> ""
    rows ->
      "<h2>Companies already subcontracting this kind of work</h2><p class=\"group-note\" style=\"margin-top:0\">From public subaward reports. A subcontract counts as experience on your next bid.</p><ul class=\"people\">"
      <> string.concat(
        list.map(list.take(rows, 5), fn(p) {
          "<li><strong>"
          <> esc(soften(p.candidate.name))
          <> "</strong><span>"
          <> esc(string.join(p.reasons, " · "))
          <> "</span></li>"
        }),
      )
      <> "</ul>"
  }
}

fn checklist(n: Notice) -> String {
  string.concat([
    "<h2>What you need to bid</h2><ol class=\"steps\">",
    "<li>Register your business at <a href=\"https://sam.gov\" rel=\"noopener\">SAM.gov</a>. It's free and can take a few weeks, so start now.</li>",
    case n.set_aside {
      Some(code) ->
        "<li>Check that you (or your team's lead) qualify for the "
        <> esc(setaside.label(code))
        <> ".</li>"
      None -> ""
    },
    "<li>Read the full notice and every attachment. The summary here leaves things out.</li>",
    "<li>Note the deadline for questions and any site visit.</li>",
    "<li>Send your offer exactly the way the notice says, before the deadline.</li>",
    "</ol>",
  ])
}

fn description(n: Notice) -> String {
  let link = case n.link {
    Some(link) ->
      "<p><a class=\"button quiet\" href=\""
      <> esc(link)
      <> "\" rel=\"noopener\">Read the full notice on SAM.gov</a></p>"
    None -> ""
  }
  case n.description {
    Some(text) ->
      "<h2>From the notice</h2><p class=\"description\">"
      <> esc(clip(string.trim(text), 1500))
      <> "</p>"
      <> link
    None -> link
  }
}

/// One line for search results and link previews.
fn summary(page: NoticePage) -> String {
  let n = page.notice
  [
    option.map(n.set_aside, fn(code) { capitalise(setaside.label(code)) }),
    option.map(n.response_deadline, fn(d) { "closes " <> long_date(d) }),
    option.map(n.agency, text.agency),
  ]
  |> list.filter_map(option.to_result(_, Nil))
  |> string.join(" · ")
  |> string.append(
    ". Why a first-time contractor has a shot, what similar work sold for, and who's looking to team.",
  )
}

/// Buttons for passing the contract on. "Post on Bluesky" opens Bluesky's
/// own compose window with the text filled in: vindor posts nothing itself.
fn share(page: NoticePage) -> String {
  let n = page.notice
  let post =
    picks.bluesky(
      n,
      page.found,
      picks.link(page.site, n.notice_id, Some("bluesky")),
    )
  string.concat([
    "<div class=\"share\"><span class=\"hint\">Know someone who should bid on this?</span>",
    "<button type=\"button\" class=\"quiet\" data-copy=\"",
    esc(picks.link(page.site, n.notice_id, None)),
    "\">Copy link</button>",
    "<a class=\"button quiet\" target=\"_blank\" rel=\"noopener\" href=\"https://bsky.app/intent/compose?text=",
    esc(uri.percent_encode(post)),
    "\">Post on Bluesky</a></div>",
    "<script src=\"/static/share.js\" defer></script>",
  ])
}

/// The finder page's default title and summary.
pub const home_title = "vindor: find a government contract you can win first"

pub const home_description = "Type what you do. See today's open federal contracts a first-time contractor has a real shot at, why, and who you could team with."

/// Title and summary for a link to a search, so a shared search previews
/// as what it found. `None` when nothing is open for offers: a link to an
/// empty search gets the ordinary preview.
///
/// A preview is shown to people who never typed the search, so it only
/// repeats the searcher's words when an open contract's own title contains
/// them all. Otherwise it names the industry, or says nothing special.
pub fn search_preview(
  results: finder.Results,
  state: Option(String),
  limit: Int,
) -> Option(#(String, String)) {
  let open = list.filter(results.found, fn(f) { f.stage == breakin.BidNow })
  let in_state = case state {
    Some(code) -> list.filter(open, fn(f) { f.notice.state == Some(code) })
    None -> []
  }
  let #(shown, place) = case state, in_state {
    Some(code), [_, ..] -> #(in_state, " in " <> text.state_name(code))
    _, _ -> #(open, "")
  }
  let subject = case
    list.any(open, picks.on_topic(_, results.terms)),
    results.industries
  {
    True, _ -> Some(#(" " <> string.join(results.terms, " "), ""))
    False, [#(_, industry), ..] -> Some(#("", " for " <> industry))
    False, [] -> None
  }
  // Lead with a contract there is still time to go for.
  let top =
    list.find(shown, picks.worth_posting)
    |> result.lazy_or(fn() { list.first(shown) })
  case subject, top {
    Some(#(words, industry)), Ok(top) -> {
      let n = list.length(shown)
      let closes = case top.notice.response_deadline {
        Some(date) -> ", closes " <> long_date(date)
        None -> ""
      }
      Some(#(
        string.concat([
          int.to_string(n),
          case n >= limit {
            True -> "+"
            False -> ""
          },
          " open",
          words,
          case n {
            1 -> " contract"
            _ -> " contracts"
          },
          place,
          industry,
          ", ranked for first-time bidders | vindor",
        ]),
        "Top match: "
          <> clip(picks.headline(top.notice), 90)
          <> closes
          <> ". Each one comes with the reasons a company with no track record has a shot, and what similar work sold for.",
      ))
    }
    _, _ -> None
  }
}

// --- industry pages -------------------------------------------------------------

pub type TradePage {
  TradePage(
    trade: finder.Trade,
    /// Its listed contracts, best for a first-timer first.
    found: List(Found),
    prices: Option(price.Summary),
    site: String,
  )
}

/// Every open contract in one industry that a small business can bid on,
/// each with why a first-timer has a shot. Indexed once there are enough of
/// them to be worth a search result.
pub fn trade(page: TradePage) -> String {
  let t = page.trade
  let name = trade_name(t)
  let count = list.length(page.found)
  let contracts = case count {
    1 -> "1 open contract"
    n -> int.to_string(n) <> " open contracts"
  }
  layout(
    title: name <> " government contracts for small businesses | vindor",
    description: contracts
      <> " in "
      <> name
      <> " (industry code "
      <> t.code
      <> "), reserved for small businesses and ranked for first-time bidders, with what similar work sold for.",
    social: Some(Social(
      url: page.site <> "/trade/" <> uri.percent_encode(t.code),
      image: card_image(page.site),
    )),
    index: count >= seo.trade_min,
    body: string.concat([
      "<p class=\"meta\" style=\"margin-top:28px\"><a href=\"/\">← Find contracts</a></p>",
      "<h1 style=\"margin-top:8px\">",
      esc(name),
      " contracts open to small businesses</h1>",
      "<p class=\"lede\">",
      esc(contracts),
      " in industry code ",
      esc(t.code),
      ", reserved for small businesses and not promised to one company. Ranked for a company bidding for the first time.</p>",
      case page.prices {
        Some(p) ->
          "<p>Across "
          <> int.to_string(p.count)
          <> " recent awards in this industry, the median was <strong>"
          <> match.money(p.median)
          <> "</strong> (most between "
          <> match.money(p.low)
          <> " and "
          <> match.money(p.high)
          <> ").</p>"
        None -> ""
      },
      case page.found {
        [] ->
          "<p>Nothing in this industry is open to small businesses today. New contracts are posted every weekday.</p>"
        found ->
          "<div class=\"results\">"
          <> string.concat(list.map(found, trade_row))
          <> "</div>"
      },
      "<p style=\"margin-top:28px\"><a class=\"button\" href=\"/\">Search by what you do</a></p>",
    ]),
  )
}

fn trade_name(t: finder.Trade) -> String {
  case t.title {
    Some(title) -> title
    None -> "Industry " <> t.code
  }
}

fn trade_row(f: Found) -> String {
  let n = f.notice
  let place = case n.city, n.state {
    Some(city), Some(state) -> Some(soften(city) <> ", " <> state)
    None, Some(state) -> Some(state)
    _, None -> None
  }
  let closes =
    option.map(n.response_deadline, fn(d) {
      "Closes "
      <> long_date(d)
      <> case f.days_left {
        Some(0) -> " (today)"
        Some(1) -> " (tomorrow)"
        Some(days) -> " (" <> int.to_string(days) <> " days)"
        None -> ""
      }
    })
  string.concat([
    "<article class=\"card notice\"><h3><a href=\"/notice/",
    esc(uri.percent_encode(n.notice_id)),
    "\">",
    esc(soften(n.title)),
    "</a></h3><p class=\"meta\">",
    [
      option.map(n.agency, text.agency),
      place,
      closes,
    ]
      |> list.filter_map(option.to_result(_, Nil))
      |> list.map(esc)
      |> string.join(" · "),
    "</p>",
    // The industry's prices are stated once at the top of the page.
    bullets(
      "why",
      f.reasons
        |> list.filter(fn(r) { !string.starts_with(r, "Similar awards") })
        |> list.take(3),
    ),
    bullets("watch", list.take(f.cautions, 1)),
    "</article>",
  ])
}

// --- layout and helpers ---------------------------------------------------------

/// What a link preview needs beyond a title and a summary. Both absolute.
pub type Social {
  Social(url: String, image: String)
}

pub fn card_image(site: String) -> String {
  site <> "/static/card.png"
}

/// Title, summary and link-preview tags for the top of a page.
pub fn head_meta(
  title title: String,
  description description: String,
  social social: Option(Social),
  index index: Bool,
) -> String {
  string.concat([
    case index {
      True -> ""
      False -> "<meta name=\"robots\" content=\"noindex\">"
    },
    "<title>",
    esc(title),
    "</title><meta name=\"description\" content=\"",
    esc(description),
    "\"><meta property=\"og:title\" content=\"",
    esc(title),
    "\"><meta property=\"og:description\" content=\"",
    esc(description),
    "\"><meta property=\"og:site_name\" content=\"vindor\">",
    "<meta property=\"og:type\" content=\"website\">",
    case social {
      Some(Social(url:, image:)) ->
        string.concat([
          "<meta property=\"og:url\" content=\"",
          esc(url),
          "\"><link rel=\"canonical\" href=\"",
          esc(url),
          "\"><meta property=\"og:image\" content=\"",
          esc(image),
          "\"><meta property=\"og:image:width\" content=\"1200\">",
          "<meta property=\"og:image:height\" content=\"630\">",
          "<meta name=\"twitter:card\" content=\"summary_large_image\">",
        ])
      None -> ""
    },
  ])
}

fn layout(
  title title: String,
  description description: String,
  social social: Option(Social),
  index index: Bool,
  body body: String,
) -> String {
  string.concat([
    "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">",
    "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
    head_meta(title:, description:, social:, index:),
    "<link rel=\"stylesheet\" href=\"/static/app.css\"></head><body>",
    "<header class=\"site\"><a class=\"wordmark\" href=\"/\">vindor</a></header><main>",
    body,
    "</main><footer class=\"site\">Contract data: SAM.gov and USAspending.gov public files. Reasons describe what each notice says; they aren't a prediction of who will win. Always read the full notice before you bid.</footer></body></html>",
  ])
}

fn bullets(class: String, items: List(String)) -> String {
  case items {
    [] -> ""
    _ ->
      "<ul class=\""
      <> class
      <> "\">"
      <> string.concat(list.map(items, fn(i) { "<li>" <> esc(i) <> "</li>" }))
      <> "</ul>"
  }
}

fn query_string(params: List(#(String, String))) -> String {
  case params {
    [] -> ""
    _ -> "?" <> esc(uri.query_to_string(params))
  }
}

fn esc(text: String) -> String {
  wisp.escape_html(text)
}

/// Members and primes for a notice page.
pub fn partner_params(
  notice_id: String,
  certifications: List(String),
) -> search.Params {
  search.Params(
    notice: Some(notice_id),
    naics: [],
    states: [],
    seeking: None,
    certifications:,
    q: None,
    limit: 8,
  )
}
