//! Active ArkWeb engine kernel-generation query (`OH_NativeArkWeb_GetActiveWebEngineVersion`).

use napi_ohos::{Error, Result};

/// Returns the active ArkWeb engine version, e.g. `"M132"` / `"M132 (evergreen)"`.
///
/// Requires the `api-20` crate feature (and `api-23` for the evergreen probe). Builds without
/// `api-20` never reference the eager musl symbol and return an error.
pub fn arkweb_engine_version() -> Result<String> {
    engine_version().map_err(Error::from_reason)
}

#[cfg(feature = "api-20")]
use ohos_web_binding::WebEngine;

#[cfg_attr(not(feature = "api-20"), allow(dead_code))]
pub(crate) fn version_name(version: i32) -> String {
    match version {
        1 => "M114".to_string(),
        2 => "M132".to_string(),
        3 => "M144".to_string(),
        0 => "SYSTEM_DEFAULT".to_string(),
        99999 => "ARKWEB_EVERGREEN".to_string(),
        other => format!("ArkWebEngineVersion({other})"),
    }
}

#[cfg(not(feature = "api-20"))]
fn engine_version() -> std::result::Result<String, String> {
    Err("ArkWeb engine version requires API level 20+ and the `api-20` crate feature".to_string())
}

#[cfg(feature = "api-20")]
fn engine_version() -> std::result::Result<String, String> {
    let version = u32::from(WebEngine::active_version());
    let name = version_name(version as i32);
    #[cfg(feature = "api-23")]
    let name = if WebEngine::is_evergreen() {
        format!("{name} (evergreen)")
    } else {
        name
    };
    Ok(name)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn arkweb_version_name_maps_official_enum_values() {
        assert_eq!(version_name(0), "SYSTEM_DEFAULT");
        assert_eq!(version_name(1), "M114");
        assert_eq!(version_name(2), "M132");
        assert_eq!(version_name(3), "M144");
        assert_eq!(version_name(99999), "ARKWEB_EVERGREEN");
    }

    #[test]
    fn arkweb_version_name_reports_future_generations_losslessly() {
        assert_eq!(version_name(4), "ArkWebEngineVersion(4)");
        assert_eq!(version_name(-1), "ArkWebEngineVersion(-1)");
    }

    #[test]
    fn arkweb_engine_version_returns_a_known_generation_label() {
        let Ok(version) = arkweb_engine_version() else {
            let err = arkweb_engine_version().unwrap_err();
            assert!(
                err.to_string().contains("API level 20"),
                "unexpected error: {err}"
            );
            return;
        };
        let base = version.strip_suffix(" (evergreen)").unwrap_or(&version);
        assert!(
            matches!(
                base,
                "M114" | "M132" | "M144" | "ARKWEB_EVERGREEN" | "SYSTEM_DEFAULT"
            ),
            "arkweb_engine_version returned an unrecognized label: {version}"
        );
    }
}
