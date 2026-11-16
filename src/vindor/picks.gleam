//// Ready-to-post text about one contract: a Bluesky post and a Reddit reply.
//// Used by `gleam run -- picks` and by the share button on the contract
//// page.
////
//// Same rule as the scorer: say what the notice says, never who will win.

import gleam/bool
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import vindor/breakin.{type Found, BidNow, Upcoming}
import vindor/setaside
import vindor/signals
import vindor/text
import vindor/views/notices.{type Notice}

/// Bluesky's limit on a post, in characters.
pub const max_post = 300

/// SAM.gov registration takes weeks, so a contract closing sooner than this
/// isn't one to send a newcomer after.
pub const min_days = 14

/// A deadline further out than this is an open-ended announcement, not a
/// job to bid on.
pub const max_days = 120

/// Is this one worth posting about? Open for offers, reserved for small
/// businesses, enough time left, and nothing a reader would need a partner
/// or a prior relationship for.
pub fn worth_posting(found: Found) -> Bool {
  let n = found.notice
  let enough_time = case found.days_left {
    Some(days) -> days >= min_days && days <= max_days
    None -> False
  }
  let reserved = case n.set_aside {
    Some(code) -> !list.contains(breakin.sole_source_codes, code)
    None -> False
  }
  found.stage == BidNow
  && enough_time
  && reserved
  && found.needs_partner == []
  && !n.signals.sole_source
}

/// The contract's page, tagged with where the link is being posted.
pub fn link(site: String, notice_id: String, from: Option(String)) -> String {
  site
  <> "/notice/"
  <> notice_id
  <> case from {
    Some(source) -> "?from=" <> source
    None -> ""
  }
}

/// A Bluesky post, at most `max_post` characters including the link.
pub fn bluesky(notice: Notice, found: Option(Found), link: String) -> String {
  let opening = case option.map(found, fn(f) { f.stage }) {
    Some(BidNow) -> "Open now: "
    Some(Upcoming) -> "Coming up: "
    None -> ""
  }
  let closing = case option.map(found, worth_posting) {
    Some(True) -> "\n\nThe reasons, and what similar work sold for:\n" <> link
    Some(False) ->
      "\n\nWhat to know before bidding, and what similar work sold for:\n"
      <> link
    None -> "\n\n" <> link
  }
  let place = case place(notice) {
    Some(place) -> " (" <> place <> ")"
    None -> ""
  }
  // The set-aside, the deadline and the past-performance line are the
  // post; a long title gives way to them.
  let #(key, extra) = facts(notice, found)
  let reserved =
    list.fold(key, 0, fn(total, sentence) {
      total + string.length(sentence) + 1
    })
  let fixed =
    string.length(opening) + string.length(place) + string.length(closing) + 1
  let title =
    text.clip(headline(notice), int.clamp(max_post - fixed - reserved, 24, 90))
  let head = opening <> title <> place <> "."
  let room = max_post - string.length(head) - string.length(closing)
  head <> fit(list.append(key, extra), room) <> closing
}

/// A Reddit reply (Markdown) to someone asking how to find a first contract.
pub fn reddit(notice: Notice, found: Found, link: String) -> String {
  let where = case place(notice) {
    Some(place) -> " (" <> place <> ")"
    None -> ""
  }
  let agency = case notice.agency {
    Some(agency) -> ", " <> text.agency(agency)
    None -> ""
  }
  let closes = case notice.response_deadline, found.days_left {
    Some(date), Some(days) -> [
      "Closes "
      <> text.long_date(date)
      <> " ("
      <> int.to_string(days)
      <> " days left)",
    ]
    Some(date), None -> ["Closes " <> text.long_date(date)]
    None, _ -> []
  }
  let points =
    list.flatten([
      // How the search matched is no use to the person being answered.
      found.reasons
        |> list.filter(fn(reason) {
          !string.starts_with(reason, "Title m")
          && !string.starts_with(reason, "Classed as")
        })
        |> list.take(3),
      list.take(found.cautions, 2),
      closes,
    ])
    |> list.map(fn(point) { "- " <> point })
    |> string.join("\n")
  string.concat([
    "There's one open right now that fits: **",
    headline(notice),
    "**",
    where,
    agency,
    ".\n\n",
    points,
    "\n\n",
    case notice.link {
      Some(sam) -> "The notice on SAM.gov: " <> sam <> "\n\n"
      None -> ""
    },
    "The reasons in full, what similar work was awarded for, and people looking to team on it: ",
    link,
    "\n\n",
    "(I built vindor. It's free, searching needs no login, and the data is SAM.gov's public file. Read the full notice before you bid.)",
  ])
}

/// The title as a person would say it.
pub fn headline(notice: Notice) -> String {
  notice.title |> string.trim |> text.without_code_prefix |> text.soften
}

/// A post about "hvac" should be about a contract that says HVAC: every
/// search word has to be in the title. Stricter than the finder, which also
/// lists contracts that are only classed in the right industry.
pub fn on_topic(found: Found, terms: List(String)) -> Bool {
  let title = string.lowercase(found.notice.title)
  terms != [] && list.all(terms, string.contains(title, _))
}

/// Where the work is, unless the title already says.
fn place(notice: Notice) -> Option(String) {
  let named = case notice.city {
    Some(city) ->
      string.contains(string.lowercase(notice.title), string.lowercase(city))
    None -> False
  }
  use <- bool.guard(named, None)
  case notice.city, notice.state {
    Some(city), Some(state) -> Some(text.soften(city) <> ", " <> state)
    None, Some(state) -> Some(state)
    Some(city), None -> Some(text.soften(city))
    None, None -> None
  }
}

/// Short factual sentences: the ones a post shouldn't go without, then
/// the ones to add if there's room.
fn facts(
  notice: Notice,
  found: Option(Found),
) -> #(List(String), List(String)) {
  let s = notice.signals
  let days = case found {
    Some(f) ->
      case f.days_left, f.stage {
        Some(days), BidNow if days >= 2 -> [
          int.to_string(days) <> " days left to bid.",
        ]
        Some(days), Upcoming if days >= 2 -> [
          int.to_string(days) <> " days left to respond.",
        ]
        _, _ -> []
      }
    None -> []
  }
  let key =
    list.flatten([
      case notice.set_aside {
        Some(code) -> [text.capitalise(setaside.label(code)) <> "."]
        None -> []
      },
      case found, s.past_performance, s.text_length >= signals.enough_text {
        Some(_), False, True -> [
          "The notice summary doesn't mention past performance.",
        ]
        _, _, _ -> []
      },
      days,
    ])
  let extra = case found, s.lowest_price {
    Some(_), True -> ["Award goes to the lowest acceptable price."]
    _, _ -> []
  }
  #(key, extra)
}

/// As many sentences as fit in `room` characters, each led by a space.
fn fit(sentences: List(String), room: Int) -> String {
  case sentences {
    [] -> ""
    [first, ..rest] ->
      case string.length(first) + 1 <= room {
        True -> " " <> first <> fit(rest, room - string.length(first) - 1)
        False -> fit(rest, room)
      }
  }
}
