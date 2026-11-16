//// Wording in a notice's text that tells a first-time bidder how the award
//// will be decided. Plain phrase matching: cheap, explainable, and easy to
//// test against real notice text.
////
//// These read only the notice summary published in the SAM.gov extract, not
//// the attached solicitation documents, so "not mentioned" means "not
//// mentioned in the summary".

import gleam/list
import gleam/string

pub type Signals {
  Signals(
    /// Characters of text examined. A signal being absent means little when
    /// there was almost no text to read.
    text_length: Int,
    past_performance: Bool,
    lowest_price: Bool,
    simplified: Bool,
    site_visit: Bool,
    brand_name: Bool,
    /// The agency says it means to buy from one particular company.
    sole_source: Bool,
  )
}

pub const none = Signals(
  text_length: 0,
  past_performance: False,
  lowest_price: False,
  simplified: False,
  site_visit: False,
  brand_name: False,
  sole_source: False,
)

/// Below this much text, absence of a phrase isn't evidence of anything.
pub const enough_text = 200

const past_performance_phrases = [
  "past performance", "past-performance", "cpars", "performance questionnaire",
]

const lowest_price_phrases = [
  "lowest price", "lowest-price", "lowest priced", "lowest-priced", "lpta",
  "price alone", "lowest total price", "lowest evaluated price",
  "lowest overall price", "lowest quote",
]

const simplified_phrases = [
  "simplified acquisition", "far part 13", "far subpart 13", "far 13.",
]

const site_visit_phrases = ["site visit", "site-visit"]

const brand_name_phrases = ["brand name", "brand-name"]

const sole_source_phrases = [
  "sole source", "sole-source", "only one responsible source",
]

pub fn detect(text: String) -> Signals {
  let text = normalize(text)
  let has = fn(phrases) { list.any(phrases, string.contains(text, _)) }
  Signals(
    text_length: string.length(text),
    past_performance: has(past_performance_phrases),
    lowest_price: has(lowest_price_phrases),
    simplified: has(simplified_phrases),
    site_visit: has(site_visit_phrases),
    brand_name: has(brand_name_phrases),
    sole_source: has(sole_source_phrases),
  )
}

/// Lowercase, with every run of whitespace collapsed to one space, so a
/// phrase split across a line break still matches.
fn normalize(text: String) -> String {
  text
  |> string.lowercase
  // "\r\n" is a single grapheme, so it has to be replaced as a pair.
  |> string.replace("\r\n", " ")
  |> string.replace("\r", " ")
  |> string.replace("\n", " ")
  |> string.replace("\t", " ")
  |> string.replace("\u{00A0}", " ")
  |> string.split(" ")
  |> list.filter(fn(word) { word != "" })
  |> string.join(" ")
}
