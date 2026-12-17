//! Custom per-model prices and "Map to" model aliases, stored as one JSON file.
//!
//! Replaces t3code's `usagePriceOverrides` / `usageModelAliases` entries in its server
//! settings (`packages/contracts/src/settings.ts`, MIT, © 2026 T3 Tools Inc., commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`): Uriel has no equivalent settings document,
//! so the usage feature owns its file. A patch value of `null` removes an entry, as upstream.

use std::path::PathBuf;

use aionui_api_types::{UsageModelPriceOverride, UsageSettings, UsageSettingsPatch};
use tokio::sync::Mutex;

use crate::error::UsageError;

pub struct UsageSettingsStore {
    path: PathBuf,
    inner: Mutex<UsageSettings>,
}

impl UsageSettingsStore {
    /// Loads the file when present; a missing or unreadable file starts empty.
    pub fn load(path: PathBuf) -> Self {
        let settings = std::fs::read(&path)
            .ok()
            .and_then(|bytes| serde_json::from_slice::<UsageSettings>(&bytes).ok())
            .unwrap_or_default();
        Self {
            path,
            inner: Mutex::new(settings),
        }
    }

    pub async fn get(&self) -> UsageSettings {
        self.inner.lock().await.clone()
    }

    pub async fn patch(&self, patch: UsageSettingsPatch) -> Result<UsageSettings, UsageError> {
        let mut guard = self.inner.lock().await;
        let mut next = guard.clone();
        for (model, price) in patch.price_overrides.unwrap_or_default() {
            let model = model.trim().to_string();
            if model.is_empty() {
                return Err(UsageError::Invalid("A custom price needs a model id.".to_string()));
            }
            match price {
                None => {
                    next.price_overrides.remove(&model);
                }
                Some(price) => {
                    validate_price(&model, &price)?;
                    next.price_overrides.insert(model, price);
                }
            }
        }
        for (model, target) in patch.model_aliases.unwrap_or_default() {
            let model = model.trim().to_string();
            if model.is_empty() {
                return Err(UsageError::Invalid("A model mapping needs a model id.".to_string()));
            }
            match target.map(|t| t.trim().to_string()) {
                None => {
                    next.model_aliases.remove(&model);
                }
                Some(target) if target.is_empty() || target == model => {
                    return Err(UsageError::Invalid(format!(
                        "Model {model} must map to a different, non-empty model id."
                    )));
                }
                Some(target) => {
                    next.model_aliases.insert(model, target);
                }
            }
        }
        if next != *guard {
            self.persist(&next).await?;
            *guard = next.clone();
        }
        Ok(next)
    }

    async fn persist(&self, settings: &UsageSettings) -> Result<(), UsageError> {
        let storage = |e: &dyn std::fmt::Display| UsageError::Storage(e.to_string());
        if let Some(parent) = self.path.parent() {
            tokio::fs::create_dir_all(parent).await.map_err(|e| storage(&e))?;
        }
        let bytes = serde_json::to_vec_pretty(settings).map_err(|e| storage(&e))?;
        let tmp = self.path.with_extension("json.tmp");
        tokio::fs::write(&tmp, bytes).await.map_err(|e| storage(&e))?;
        tokio::fs::rename(&tmp, &self.path).await.map_err(|e| storage(&e))
    }
}

fn validate_price(model: &str, price: &UsageModelPriceOverride) -> Result<(), UsageError> {
    let values = [
        Some(price.input_cost_per_million_tokens),
        Some(price.output_cost_per_million_tokens),
        price.cache_read_cost_per_million_tokens,
        price.cache_write_cost_per_million_tokens,
    ];
    if values.iter().flatten().any(|v| !v.is_finite() || *v < 0.0) {
        return Err(UsageError::Invalid(format!(
            "Prices for {model} must be finite, non-negative numbers."
        )));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;

    use tempfile::tempdir;

    use super::*;

    fn price(input: f64) -> UsageModelPriceOverride {
        UsageModelPriceOverride {
            input_cost_per_million_tokens: input,
            output_cost_per_million_tokens: input * 5.0,
            cache_read_cost_per_million_tokens: None,
            cache_write_cost_per_million_tokens: None,
        }
    }

    #[tokio::test]
    async fn patches_persist_and_null_removes() {
        let dir = tempdir().unwrap();
        let path = dir.path().join("usage/settings.json");
        let store = UsageSettingsStore::load(path.clone());
        let patch = UsageSettingsPatch {
            price_overrides: Some(BTreeMap::from([(" m1 ".to_string(), Some(price(2.0)))])),
            model_aliases: Some(BTreeMap::from([("a".to_string(), Some("b".to_string()))])),
        };
        let saved = store.patch(patch).await.unwrap();
        assert_eq!(saved.price_overrides["m1"], price(2.0));
        assert_eq!(saved.model_aliases["a"], "b");

        let reloaded = UsageSettingsStore::load(path);
        assert_eq!(reloaded.get().await, saved);

        let removal = UsageSettingsPatch {
            price_overrides: Some(BTreeMap::from([("m1".to_string(), None)])),
            model_aliases: Some(BTreeMap::from([("a".to_string(), None)])),
        };
        let cleared = reloaded.patch(removal).await.unwrap();
        assert!(cleared.price_overrides.is_empty() && cleared.model_aliases.is_empty());
    }

    #[tokio::test]
    async fn rejects_bad_prices_and_self_aliases_without_changing_anything() {
        let dir = tempdir().unwrap();
        let store = UsageSettingsStore::load(dir.path().join("s.json"));
        let bad_price = UsageSettingsPatch {
            price_overrides: Some(BTreeMap::from([("m".to_string(), Some(price(-1.0)))])),
            model_aliases: None,
        };
        let err = store.patch(bad_price).await.unwrap_err();
        assert_eq!(err.to_string(), "Prices for m must be finite, non-negative numbers.");

        let self_alias = UsageSettingsPatch {
            price_overrides: None,
            model_aliases: Some(BTreeMap::from([("m".to_string(), Some("m".to_string()))])),
        };
        let err = store.patch(self_alias).await.unwrap_err();
        assert_eq!(err.to_string(), "Model m must map to a different, non-empty model id.");
        assert_eq!(store.get().await, UsageSettings::default());
    }
}
