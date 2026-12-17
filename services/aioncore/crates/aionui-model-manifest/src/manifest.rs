//! The model manifest document: schema, validation, bundled copy and catalog resolution.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `apps/server/src/provider/ModelManifest.ts`
//! (`ModelManifestSchema`, `hasValidProviderCatalogReferences`, `resolveProviderCatalog`,
//! `manifestUpdatedAtMs`), `ClaudeModelManifest.ts` (`hasValidClaudeManifestAdapters`) and
//! `providerCompatibility.ts` (`ProviderCompatibilityPolicy`). Tests follow `ModelManifest.test.ts`.
//!
//! The bundled `model-manifest.json` is t3code's, reduced to the `codex` and `claudeAgent`
//! entries and their compatibility rows. Its `updatedAt` is kept so fetched copies must be newer.

use std::collections::{BTreeMap, HashSet};

use chrono::{DateTime, NaiveDate};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::catalog::{ProviderCatalog, ProviderCatalogModel};
use crate::semver::{compare_semver_versions, parse_semver, satisfies_semver_range};

const BUNDLED_JSON: &str = include_str!("../model-manifest.json");
const MODEL_NEW_BADGE_DURATION_MS: i64 = 7 * 24 * 60 * 60 * 1000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ModelStatus {
    Current,
    Legacy,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestModel {
    pub slug: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub short_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sub_provider: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub aliases: Option<Vec<String>>,
    pub status: ModelStatus,
    /// ISO date or timestamp of the model's public release, as published by its provider.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub released_at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub profile: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub adapter: Option<Value>,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestProfile {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub capabilities: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub adapter: Option<Value>,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestDefaults {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chat: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestProviderCatalog {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub defaults: Option<ManifestDefaults>,
    pub profiles: BTreeMap<String, ManifestProfile>,
    pub models: Vec<ManifestModel>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CompatibilityStatus {
    Supported,
    Graceful,
    Unsupported,
    Broken,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CompatibilityRange {
    pub range: String,
    pub status: CompatibilityStatus,
}

/// `t3_code_range` selects the policy by the host release line; Uriel passes a fixed line
/// (see `compat::MANIFEST_HOST_VERSION`). `ranges` are CLI version ranges.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompatibilityPolicy {
    pub driver: String,
    #[serde(rename = "t3CodeRange")]
    pub t3_code_range: String,
    #[serde(rename = "recommendedRange", default, skip_serializing_if = "Option::is_none")]
    pub recommended_range: Option<String>,
    #[serde(rename = "recommendedVersion", default, skip_serializing_if = "Option::is_none")]
    pub recommended_version: Option<String>,
    pub ranges: Vec<CompatibilityRange>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelManifestData {
    pub version: u32,
    /// Older disk caches must not override bundled manifests; absent dates rank below any dated bundle.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub updated_at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub compatibility: Option<Vec<CompatibilityPolicy>>,
    pub current_models: BTreeMap<String, Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub providers: Option<BTreeMap<String, ManifestProviderCatalog>>,
}

impl ModelManifestData {
    /// The copy compiled into the binary. Panics only if the shipped JSON is invalid, which
    /// the `bundled_manifest_is_valid` test prevents.
    pub fn bundled() -> Self {
        Self::parse_and_validate(BUNDLED_JSON).expect("bundled model manifest is valid")
    }

    pub fn parse_and_validate(text: &str) -> Result<Self, String> {
        let manifest: Self = serde_json::from_str(text).map_err(|e| e.to_string())?;
        manifest.validate()?;
        Ok(manifest)
    }

    pub fn from_value(value: Value) -> Result<Self, String> {
        let manifest: Self = serde_json::from_value(value).map_err(|e| e.to_string())?;
        manifest.validate()?;
        Ok(manifest)
    }

    /// Epoch ms of `updatedAt`; absent or unparseable ranks as 0.
    pub fn updated_at_ms(&self) -> i64 {
        self.updated_at.as_deref().and_then(parse_instant_ms).unwrap_or(0)
    }

    pub fn validate(&self) -> Result<(), String> {
        if self.version != 1 {
            return Err("unsupported manifest version".to_string());
        }
        for (driver, catalog) in self.providers.iter().flatten() {
            validate_catalog(driver, catalog)?;
        }
        if let Some(catalog) = self.providers.as_ref().and_then(|p| p.get("claudeAgent")) {
            for profile in catalog.profiles.values() {
                validate_claude_profile_adapter(profile.adapter.as_ref())?;
            }
            for model in &catalog.models {
                validate_claude_model_adapter(model.adapter.as_ref())?;
            }
        }
        for policy in self.compatibility.iter().flatten() {
            validate_policy(policy)?;
        }
        Ok(())
    }
}

/// Date.parse-compatible: RFC 3339, or a bare `YYYY-MM-DD` read as UTC midnight.
pub fn parse_instant_ms(text: &str) -> Option<i64> {
    if let Ok(dt) = DateTime::parse_from_rfc3339(text) {
        return Some(dt.timestamp_millis());
    }
    NaiveDate::parse_from_str(text, "%Y-%m-%d")
        .ok()
        .and_then(|d| d.and_hms_opt(0, 0, 0))
        .map(|d| d.and_utc().timestamp_millis())
}

fn non_empty(text: &str) -> bool {
    !text.trim().is_empty()
}

fn validate_catalog(driver: &str, catalog: &ManifestProviderCatalog) -> Result<(), String> {
    let mut slugs = HashSet::new();
    for model in &catalog.models {
        if !non_empty(&model.slug) || !non_empty(&model.name) {
            return Err(format!("{driver}: model slug and name must be non-empty"));
        }
        if model.aliases.iter().flatten().any(|a| !non_empty(a)) {
            return Err(format!("{driver}: model aliases must be non-empty"));
        }
        if !slugs.insert(model.slug.as_str()) {
            return Err(format!("{driver}: duplicate model slug {}", model.slug));
        }
        if let Some(profile) = &model.profile
            && !catalog.profiles.contains_key(profile)
        {
            return Err(format!("{driver}: unknown profile {profile}"));
        }
    }
    if let Some(chat) = catalog.defaults.as_ref().and_then(|d| d.chat.as_deref())
        && !slugs.contains(chat)
    {
        return Err(format!("{driver}: default chat model {chat} is not in the catalog"));
    }
    Ok(())
}

fn as_object<'a>(value: &'a Value, what: &str) -> Result<&'a serde_json::Map<String, Value>, String> {
    value.as_object().ok_or_else(|| format!("{what} must be an object"))
}

/// `effortMap`: string -> string | null; `modelSuffixes`: string -> string -> string;
/// `contextWindowTokens`: string -> number; `fixedContextWindowTokens`: number.
fn validate_claude_profile_adapter(adapter: Option<&Value>) -> Result<(), String> {
    let Some(adapter) = adapter else { return Ok(()) };
    let Some(code) = as_object(adapter, "profile adapter")?.get("claudeCode") else {
        return Ok(());
    };
    let code = as_object(code, "claudeCode profile")?;
    if let Some(map) = code.get("effortMap") {
        for (key, value) in as_object(map, "effortMap")? {
            let valid = value.is_null() || value.as_str().is_some_and(non_empty);
            if !non_empty(key) || !valid {
                return Err("effortMap values must be non-empty strings or null".to_string());
            }
        }
    }
    if let Some(suffixes) = code.get("modelSuffixes") {
        for inner in as_object(suffixes, "modelSuffixes")?.values() {
            if !as_object(inner, "modelSuffixes entry")?
                .values()
                .all(|v| v.as_str().is_some_and(non_empty))
            {
                return Err("modelSuffixes values must be non-empty strings".to_string());
            }
        }
    }
    if let Some(tokens) = code.get("contextWindowTokens")
        && !as_object(tokens, "contextWindowTokens")?.values().all(Value::is_number)
    {
        return Err("contextWindowTokens values must be numbers".to_string());
    }
    if code.get("fixedContextWindowTokens").is_some_and(|v| !v.is_number()) {
        return Err("fixedContextWindowTokens must be a number".to_string());
    }
    Ok(())
}

fn validate_claude_model_adapter(adapter: Option<&Value>) -> Result<(), String> {
    let Some(adapter) = adapter else { return Ok(()) };
    let Some(code) = as_object(adapter, "model adapter")?.get("claudeCode") else {
        return Ok(());
    };
    let code = as_object(code, "claudeCode compatibility")?;
    let version = |key: &str| -> Result<Option<&str>, String> {
        match code.get(key) {
            None => Ok(None),
            Some(v) => v
                .as_str()
                .filter(|s| non_empty(s) && parse_semver(s).is_some())
                .map(Some)
                .ok_or_else(|| format!("{key} must be a supported semantic version")),
        }
    };
    let (min, max) = (version("minVersion")?, version("maxVersionExclusive")?);
    if let (Some(min), Some(max)) = (min, max)
        && compare_semver_versions(min, max) != std::cmp::Ordering::Less
    {
        return Err("minVersion must be below maxVersionExclusive".to_string());
    }
    Ok(())
}

fn is_version_range(value: &str) -> bool {
    !value.trim().is_empty()
        && value.split("||").all(|group| {
            let tokens: Vec<&str> = group.split_whitespace().collect();
            !tokens.is_empty()
                && tokens.iter().all(|token| {
                    let rest = ["^", ">=", ">", "<=", "<", "="]
                        .iter()
                        .find_map(|op| token.strip_prefix(op))
                        .unwrap_or(token);
                    let rest = rest.strip_prefix('v').unwrap_or(rest);
                    let parts: Vec<&str> = rest.split('.').collect();
                    (1..=3).contains(&parts.len())
                        && parts
                            .iter()
                            .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
                })
        })
}

fn is_stable_version(value: &str) -> bool {
    let parts: Vec<&str> = value.split('.').collect();
    parts.len() == 3
        && parts
            .iter()
            .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
}

fn validate_policy(policy: &CompatibilityPolicy) -> Result<(), String> {
    if !non_empty(&policy.driver) || !is_version_range(&policy.t3_code_range) {
        return Err("compatibility policy needs a driver and a valid host range".to_string());
    }
    if policy
        .recommended_range
        .as_deref()
        .is_some_and(|r| !is_version_range(r))
        || policy.ranges.iter().any(|r| !is_version_range(&r.range))
    {
        return Err("compatibility ranges must be valid version ranges".to_string());
    }
    if let Some(version) = policy.recommended_version.as_deref() {
        let in_recommended = policy
            .recommended_range
            .as_deref()
            .is_none_or(|range| satisfies_semver_range(version, range));
        let supported = policy
            .ranges
            .iter()
            .find(|entry| satisfies_semver_range(version, &entry.range))
            .is_some_and(|entry| entry.status == CompatibilityStatus::Supported);
        if !is_stable_version(version) || !in_recommended || !supported {
            return Err("a recommended version must sit in a supported range".to_string());
        }
    }
    Ok(())
}

/// `None` when the manifest has no such provider or its references are inconsistent.
pub fn resolve_provider_catalog(manifest: &ModelManifestData, driver: &str, now_ms: i64) -> Option<ProviderCatalog> {
    let catalog = manifest.providers.as_ref()?.get(driver)?;
    let mut seen = HashSet::new();
    let mut models = Vec::new();
    for entry in &catalog.models {
        if !seen.insert(entry.slug.as_str()) {
            return None;
        }
        let profile = match &entry.profile {
            Some(name) => Some(catalog.profiles.get(name)?),
            None => None,
        };
        let released_ms = entry.released_at.as_deref().and_then(parse_instant_ms);
        let show_new_badge = entry.status == ModelStatus::Current
            && released_ms
                .is_some_and(|released| now_ms >= released && now_ms - released < MODEL_NEW_BADGE_DURATION_MS);
        models.push(ProviderCatalogModel {
            slug: entry.slug.clone(),
            name: entry.name.clone(),
            short_name: entry.short_name.clone(),
            sub_provider: entry.sub_provider.clone(),
            aliases: entry.aliases.clone(),
            badge_new: show_new_badge,
            status: entry.status,
            capabilities: profile.and_then(|p| p.capabilities.clone()),
            adapter: entry.adapter.clone(),
            profile_adapter: profile.and_then(|p| p.adapter.clone()),
        });
    }
    let default_chat_model = catalog.defaults.as_ref().and_then(|d| d.chat.clone());
    if let Some(chat) = &default_chat_model
        && !seen.contains(chat.as_str())
    {
        return None;
    }
    Some(ProviderCatalog {
        models,
        default_chat_model,
    })
}

#[cfg(test)]
#[path = "manifest_test.rs"]
mod tests;
