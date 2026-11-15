//// SAM.gov set-aside codes vs. the certifications a company holds.
////
//// Codes are the real `SetASideCode` values from the SAM.gov opportunities
//// extract. Certifications are `io.vindor.teaming.defs#certification`.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string

pub type Eligibility {
  /// The notice isn't set aside; anyone can prime it.
  Open
  /// The company holds `cert`, which this set-aside accepts.
  Eligible(cert: String)
  /// The set-aside needs one of `accepts`, and the company holds none.
  NotEligible(accepts: List(String))
  /// A code we don't map (e.g. local-area set-asides).
  Unknown(code: String)
}

/// The extract sometimes writes codes as JSON-ish lists (`["SBA"]`, `[""]`)
/// and uses `NONE` for "no set-aside". Normalize all of that.
pub fn normalize(raw: String) -> Option(String) {
  let code =
    raw
    |> string.replace("[", "")
    |> string.replace("]", "")
    |> string.replace("\"", "")
    |> string.trim
  case code {
    "" | "NONE" -> None
    _ -> Some(code)
  }
}

/// Every SBA program certification also makes a company small.
const small_business_certs = [
  "small", "8a", "wosb", "edwosb", "sdvosb", "vosb", "hubzone", "indian", "sdb",
]

/// Which certifications can prime a notice with this set-aside code.
pub fn accepted(code: String) -> Result(List(String), Nil) {
  case code {
    "SBA" | "SBP" | "ESB" -> Ok(small_business_certs)
    "8A" | "8AN" -> Ok(["8a"])
    "SDVOSBC" | "SDVOSBS" -> Ok(["sdvosb"])
    "HZC" | "HZS" -> Ok(["hubzone"])
    // EDWOSB is a subset of WOSB, so it qualifies for WOSB set-asides.
    "WOSB" | "WOSBSS" -> Ok(["wosb", "edwosb"])
    "EDWOSB" | "EDWOSBSS" -> Ok(["edwosb"])
    // VA veteran set-asides accept both VOSB and SDVOSB.
    "VSA" | "VSS" -> Ok(["vosb", "sdvosb"])
    "ISBEE" | "IEE" | "BICiv" -> Ok(["indian"])
    _ -> Error(Nil)
  }
}

pub fn eligibility(
  certifications: List(String),
  set_aside: Option(String),
) -> Eligibility {
  case set_aside {
    None -> Open
    Some(code) ->
      case accepted(code) {
        Error(_) -> Unknown(code)
        Ok(accepts) ->
          case list.find(certifications, list.contains(accepts, _)) {
            Ok(cert) -> Eligible(cert)
            Error(_) -> NotEligible(accepts)
          }
      }
  }
}

/// Short human label for a code, for match reasons.
pub fn label(code: String) -> String {
  case code {
    "SBA" -> "small business set-aside"
    "SBP" -> "partial small business set-aside"
    "8A" -> "8(a) set-aside"
    "8AN" -> "8(a) sole source"
    "SDVOSBC" -> "SDVOSB set-aside"
    "SDVOSBS" -> "SDVOSB sole source"
    "HZC" -> "HUBZone set-aside"
    "HZS" -> "HUBZone sole source"
    "WOSB" -> "WOSB set-aside"
    "WOSBSS" -> "WOSB sole source"
    "EDWOSB" -> "EDWOSB set-aside"
    "EDWOSBSS" -> "EDWOSB sole source"
    "VSA" -> "VA veteran-owned set-aside"
    "ISBEE" -> "Indian small business set-aside"
    "IEE" -> "Indian economic enterprise set-aside"
    "BICiv" -> "Buy Indian set-aside"
    "LAS" -> "local area set-aside"
    "ESB" -> "emerging small business set-aside"
    other -> other <> " set-aside"
  }
}
