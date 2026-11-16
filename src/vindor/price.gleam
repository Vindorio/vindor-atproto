//// What similar work was awarded for, from published award notices.
////
//// Award data is messy (unit prices entered as totals, typos, multi-vendor
//// totals), so amounts are bounded before any statistic is taken, and the
//// range shown is the middle of the distribution rather than its extremes.

import gleam/float
import gleam/list
import gleam/option.{type Option, None, Some}

pub type Summary {
  Summary(count: Int, low: Float, median: Float, high: Float)
}

/// Below this an "award" is almost always a unit price or a placeholder.
pub const min_amount = 1000.0

/// Above this it is a multi-year vehicle ceiling, not a price to bid against.
pub const max_amount = 1.0e9

/// Fewer comparable awards than this say nothing about a typical price.
pub const min_count = 3

pub fn plausible(amount: Float) -> Bool {
  amount >=. min_amount && amount <=. max_amount
}

/// Median and typical range of the plausible amounts. With ten or more
/// awards the range is the 10th to 90th percentile; with fewer it is the
/// minimum and maximum.
pub fn summarize(amounts: List(Float)) -> Option(Summary) {
  let sorted = amounts |> list.filter(plausible) |> list.sort(float.compare)
  let count = list.length(sorted)
  case count >= min_count {
    False -> None
    True -> {
      let #(low, high) = case count >= 10 {
        True -> #(percentile(sorted, count, 10), percentile(sorted, count, 90))
        False -> #(at(sorted, 0), at(sorted, count - 1))
      }
      Some(Summary(count:, low:, median: median(sorted, count), high:))
    }
  }
}

fn median(sorted: List(Float), count: Int) -> Float {
  case count % 2 {
    1 -> at(sorted, count / 2)
    _ -> { at(sorted, count / 2 - 1) +. at(sorted, count / 2) } /. 2.0
  }
}

/// Nearest-rank percentile of an ascending list.
fn percentile(sorted: List(Float), count: Int, p: Int) -> Float {
  let rank = { p * count + 99 } / 100
  at(sorted, rank - 1)
}

fn at(sorted: List(Float), index: Int) -> Float {
  case list.drop(sorted, index) {
    [value, ..] -> value
    [] -> 0.0
  }
}
