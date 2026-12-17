//! CLI version compatibility advisory from the manifest's compatibility rows.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/provider/providerCompatibility.ts` (`resolveProviderCompatibility`).
//! Cursor, Antigravity and Muse version-string cleanup is dropped with those providers.

use aionui_api_types::CompatibilityAdvisory;

use crate::manifest::{CompatibilityPolicy, CompatibilityStatus};
use crate::semver::satisfies_semver_range;

/// The `t3CodeRange` rows select a policy by the host's release line. Uriel is not t3code, so it
/// matches them against this fixed line: the newest range in the adopted manifest.
/// Unverified: whether Uriel should track its own line; the ranges that matter are the CLI ones.
pub const MANIFEST_HOST_VERSION: &str = "0.0.46";

fn is_stable(version: &str) -> bool {
    let parts: Vec<&str> = version.split('.').collect();
    parts.len() == 3
        && parts
            .iter()
            .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
}

pub fn resolve_provider_compatibility(
    policies: Option<&[CompatibilityPolicy]>,
    driver: &str,
    version: Option<&str>,
    host_version: &str,
) -> Option<CompatibilityAdvisory> {
    let policy = policies?
        .iter()
        .find(|p| p.driver == driver && satisfies_semver_range(host_version, &p.t3_code_range))?;
    let stable = version
        .map(|v| v.strip_prefix('v').unwrap_or(v))
        .filter(|v| is_stable(v));
    let status = stable
        .and_then(|v| policy.ranges.iter().find(|r| satisfies_semver_range(v, &r.range)))
        .map_or(CompatibilityStatus::Unknown, |r| r.status);
    let message = match status {
        CompatibilityStatus::Broken => {
            Some("This provider version is known to be incompatible with this Uriel release.")
        }
        CompatibilityStatus::Unsupported => {
            Some("This provider version is outside the supported range for this Uriel release.")
        }
        CompatibilityStatus::Graceful => {
            Some("This provider version has limited compatibility with this Uriel release.")
        }
        _ => None,
    };
    let recommended_version = policy.recommended_version.clone();
    let recommended_range = policy.recommended_range.clone();
    let recommendation = recommended_version.clone().or_else(|| recommended_range.clone());
    Some(CompatibilityAdvisory {
        status: format!("{status:?}").to_lowercase(),
        message: message.map(|m| match &recommendation {
            Some(r) => format!("{m} Use {r}."),
            None => m.to_string(),
        }),
        recommended_version,
        recommended_range,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::manifest::ModelManifestData;

    fn policies() -> Vec<CompatibilityPolicy> {
        ModelManifestData::bundled().compatibility.unwrap()
    }

    #[test]
    fn classifies_cli_versions_by_range() {
        let p = policies();
        let status = |driver, v| {
            resolve_provider_compatibility(Some(&p), driver, Some(v), MANIFEST_HOST_VERSION)
                .unwrap()
                .status
        };
        assert_eq!(status("codex", "0.160.0"), "supported");
        assert_eq!(status("codex", "v0.150.0"), "unsupported");
        assert_eq!(status("codex", "0.100.0"), "broken");
        assert_eq!(status("claudeAgent", "2.1.200"), "graceful");
        assert_eq!(status("claudeAgent", "2.1.0"), "unsupported");
        assert_eq!(status("codex", "0.160.0-beta.1"), "unknown");
    }

    #[test]
    fn messages_carry_the_recommendation_and_unknown_drivers_have_no_advisory() {
        let p = policies();
        let advisory =
            resolve_provider_compatibility(Some(&p), "codex", Some("0.100.0"), MANIFEST_HOST_VERSION).unwrap();
        assert_eq!(
            advisory.message.as_deref(),
            Some("This provider version is known to be incompatible with this Uriel release. Use >=0.159.0.")
        );
        assert!(resolve_provider_compatibility(Some(&p), "gemini", Some("1.0.0"), MANIFEST_HOST_VERSION).is_none());
        assert!(resolve_provider_compatibility(None, "codex", None, MANIFEST_HOST_VERSION).is_none());
        let missing = resolve_provider_compatibility(Some(&p), "codex", None, MANIFEST_HOST_VERSION).unwrap();
        assert_eq!(missing.status, "unknown");
        assert!(missing.message.is_none());
    }
}
