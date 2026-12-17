//! Which catalog models the installed CLI is too old to offer.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/provider/codexModelCatalog.ts` (`codexUpdateRequiredModels`),
//! `ClaudeModelCatalog.ts` (`resolveClaudeUpdateRequiredModels`,
//! `resolveClaudeModelsForVersion`, `formatClaudeVersionUpgradeMessage`) and tests
//! `codexModelCatalog.test.ts` / `ClaudeModelCatalog.test.ts` as the spec.

use std::cmp::Ordering;

use aionui_api_types::UpdateRequiredModel;
use serde_json::Value;

use crate::catalog::{ProviderCatalog, ProviderCatalogModel, codex_model_family};
use crate::manifest::ModelStatus;
use crate::semver::{compare_semver_versions, parse_semver};

fn adapter_version(adapter: Option<&Value>, runtime: &str, key: &str) -> Option<String> {
    adapter?
        .get(runtime)?
        .get(key)?
        .as_str()
        .map(str::to_string)
        .filter(|v| parse_semver(v).is_some())
}

fn required(entry: &ProviderCatalogModel, min_version: String) -> UpdateRequiredModel {
    UpdateRequiredModel {
        slug: entry.slug.clone(),
        name: entry.name.clone(),
        badge_new: entry.badge_new,
        min_version,
    }
}

/// Codex catalogs omit models released after the installed CLI: a current catalog model the CLI
/// did not report, whose `codex.minVersion` is above the installed version.
pub fn codex_update_required_models(
    catalog: Option<&ProviderCatalog>,
    installed_version: Option<&str>,
    discovered_slugs: &[String],
) -> Vec<UpdateRequiredModel> {
    let version = installed_version.map(|v| v.strip_prefix('v').unwrap_or(v));
    let (Some(catalog), Some(version)) = (catalog, version) else {
        return Vec::new();
    };
    if parse_semver(version).is_none() {
        return Vec::new();
    }
    let discovered: Vec<String> = discovered_slugs.iter().map(|s| codex_model_family(s)).collect();
    catalog
        .models
        .iter()
        .filter(|entry| entry.status == ModelStatus::Current)
        .filter(|entry| !discovered.contains(&codex_model_family(&entry.slug)))
        .filter_map(|entry| {
            let min = adapter_version(entry.adapter.as_ref(), "codex", "minVersion")?;
            (compare_semver_versions(version, &min) == Ordering::Less).then(|| required(entry, min))
        })
        .collect()
}

/// Non-legacy models whose `claudeCode.minVersion` is above the installed Claude Code.
pub fn claude_update_required_models(
    catalog: Option<&ProviderCatalog>,
    installed_version: Option<&str>,
) -> Vec<UpdateRequiredModel> {
    let (Some(catalog), Some(version)) = (catalog, installed_version) else {
        return Vec::new();
    };
    catalog
        .models
        .iter()
        .filter(|entry| entry.status != ModelStatus::Legacy)
        .filter_map(|entry| {
            let min = adapter_version(entry.adapter.as_ref(), "claudeCode", "minVersion")?;
            (compare_semver_versions(version, &min) == Ordering::Less).then(|| required(entry, min))
        })
        .collect()
}

/// Slugs of Claude models the installed version supports (a missing bound is open).
/// Ported with `resolveClaudeModelsForVersion`; not exposed over HTTP yet, so only tests use it.
#[cfg(test)]
pub fn claude_supported_slugs(catalog: &ProviderCatalog, installed_version: Option<&str>) -> Vec<String> {
    catalog
        .models
        .iter()
        .filter(|entry| {
            let min = adapter_version(entry.adapter.as_ref(), "claudeCode", "minVersion");
            let max = adapter_version(entry.adapter.as_ref(), "claudeCode", "maxVersionExclusive");
            if min.is_none() && max.is_none() {
                return true;
            }
            let Some(version) = installed_version else { return false };
            min.is_none_or(|m| compare_semver_versions(version, &m) != Ordering::Less)
                && max.is_none_or(|m| compare_semver_versions(version, &m) == Ordering::Less)
        })
        .map(|entry| entry.slug.clone())
        .collect()
}

/// The earliest-unlocking model the installed Claude Code cannot use, as a user-facing sentence.
pub fn format_claude_version_upgrade_message(
    catalog: &ProviderCatalog,
    installed_version: Option<&str>,
) -> Option<String> {
    let mut blocked: Vec<(&ProviderCatalogModel, String)> = catalog
        .models
        .iter()
        .filter_map(|entry| {
            let min = adapter_version(entry.adapter.as_ref(), "claudeCode", "minVersion")?;
            let too_old = installed_version.is_none_or(|v| compare_semver_versions(v, &min) == Ordering::Less);
            too_old.then_some((entry, min))
        })
        .collect();
    blocked.sort_by(|a, b| compare_semver_versions(&a.1, &b.1));
    let (entry, min) = blocked.into_iter().next()?;
    let label = installed_version.map_or_else(|| "the installed version".to_string(), |v| format!("v{v}"));
    Some(format!(
        "Claude Code {label} is too old for {}. Upgrade to v{min} or newer to access it.",
        entry.name
    ))
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use crate::manifest::{ModelManifestData, resolve_provider_catalog};

    fn bundled(driver: &str) -> ProviderCatalog {
        resolve_provider_catalog(&ModelManifestData::bundled(), driver, 0).unwrap()
    }

    fn slugs(models: &[UpdateRequiredModel]) -> Vec<&str> {
        models.iter().map(|m| m.slug.as_str()).collect()
    }

    fn entry(slug: &str, status: ModelStatus, adapter: Option<Value>) -> ProviderCatalogModel {
        ProviderCatalogModel {
            slug: slug.to_string(),
            name: slug.to_uppercase(),
            short_name: None,
            sub_provider: None,
            aliases: None,
            status,
            badge_new: false,
            capabilities: None,
            adapter,
            profile_adapter: None,
        }
    }

    #[test]
    fn codex_flags_current_models_the_old_cli_did_not_report() {
        let catalog = bundled("codex");
        let discovered = vec!["gpt-6-astra".to_string()];
        let result = codex_update_required_models(Some(&catalog), Some("0.152.0"), &discovered);
        // astra is discovered; sol (0.153.0) and luna (0.155.0) need a newer CLI.
        assert_eq!(slugs(&result), vec!["gpt-6.1-sol", "gpt-6-luna"]);
        assert_eq!(result[0].min_version, "0.153.0");
        // A new enough CLI that simply did not list them is not flagged.
        assert!(codex_update_required_models(Some(&catalog), Some("0.160.0"), &discovered).is_empty());
        // `v` prefix tolerated; the family prefix maps `openai.gpt-*` onto catalog slugs.
        let prefixed = vec!["openai.gpt-6.1-sol".to_string(), "gpt-6-astra".to_string()];
        assert_eq!(
            slugs(&codex_update_required_models(
                Some(&catalog),
                Some("v0.152.0"),
                &prefixed
            )),
            vec!["gpt-6-luna"]
        );
    }

    #[test]
    fn codex_without_a_usable_version_or_catalog_flags_nothing() {
        let catalog = bundled("codex");
        assert!(codex_update_required_models(Some(&catalog), None, &[]).is_empty());
        assert!(codex_update_required_models(Some(&catalog), Some("garbage"), &[]).is_empty());
        assert!(codex_update_required_models(None, Some("0.1.0"), &[]).is_empty());
    }

    #[test]
    fn codex_ignores_legacy_models_and_invalid_min_versions() {
        let catalog = ProviderCatalog {
            models: vec![
                entry(
                    "old",
                    ModelStatus::Legacy,
                    Some(json!({"codex": {"minVersion": "9.0.0"}})),
                ),
                entry(
                    "bad",
                    ModelStatus::Current,
                    Some(json!({"codex": {"minVersion": "soon"}})),
                ),
                entry("none", ModelStatus::Current, None),
            ],
            default_chat_model: None,
        };
        assert!(codex_update_required_models(Some(&catalog), Some("0.1.0"), &[]).is_empty());
    }

    #[test]
    fn claude_flags_non_legacy_models_above_the_installed_version() {
        let catalog = bundled("claudeAgent");
        let result = claude_update_required_models(Some(&catalog), Some("2.1.281"));
        assert!(slugs(&result).contains(&"claude-sonnet-5-5"));
        assert!(!slugs(&result).contains(&"claude-opus-5-5"));
        assert!(claude_update_required_models(Some(&catalog), Some("99.0.0")).is_empty());
        assert!(claude_update_required_models(Some(&catalog), None).is_empty());
    }

    #[test]
    fn claude_supported_models_respect_min_and_max_bounds() {
        let catalog = ProviderCatalog {
            models: vec![
                entry("open", ModelStatus::Current, None),
                entry(
                    "min",
                    ModelStatus::Current,
                    Some(json!({"claudeCode": {"minVersion": "2.0.0"}})),
                ),
                entry(
                    "capped",
                    ModelStatus::Legacy,
                    Some(json!({"claudeCode": {"maxVersionExclusive": "3.0.0"}})),
                ),
            ],
            default_chat_model: None,
        };
        assert_eq!(
            claude_supported_slugs(&catalog, Some("2.5.0")),
            vec!["open", "min", "capped"]
        );
        assert_eq!(claude_supported_slugs(&catalog, Some("3.0.0")), vec!["open", "min"]);
        assert_eq!(claude_supported_slugs(&catalog, Some("1.0.0")), vec!["open", "capped"]);
        assert_eq!(claude_supported_slugs(&catalog, None), vec!["open"]);
    }

    #[test]
    fn upgrade_message_names_the_earliest_blocked_model() {
        let catalog = ProviderCatalog {
            models: vec![
                entry(
                    "b",
                    ModelStatus::Current,
                    Some(json!({"claudeCode": {"minVersion": "2.3.0"}})),
                ),
                entry(
                    "a",
                    ModelStatus::Current,
                    Some(json!({"claudeCode": {"minVersion": "2.2.0"}})),
                ),
            ],
            default_chat_model: None,
        };
        assert_eq!(
            format_claude_version_upgrade_message(&catalog, Some("2.1.0")).as_deref(),
            Some("Claude Code v2.1.0 is too old for A. Upgrade to v2.2.0 or newer to access it.")
        );
        assert_eq!(
            format_claude_version_upgrade_message(&catalog, None).as_deref(),
            Some("Claude Code the installed version is too old for A. Upgrade to v2.2.0 or newer to access it.")
        );
        assert!(format_claude_version_upgrade_message(&catalog, Some("2.9.0")).is_none());
    }
}
