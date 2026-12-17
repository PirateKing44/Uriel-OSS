//! Model manifest business logic. No HTTP types here.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use aionui_api_types::{
    AnnotateModelsRequest, AnnotateModelsResponse, AnnotatedModel, ModelManifestSource, ModelManifestStatus,
};
use chrono::Utc;

use crate::catalog::{ServerModel, apply_model_catalog, codex_model_family};
use crate::compat::{MANIFEST_HOST_VERSION, resolve_provider_compatibility};
use crate::error::ModelManifestError;
use crate::manifest::resolve_provider_catalog;
use crate::store::{ManifestSnapshot, ManifestSource, ManifestStore};
use crate::update_required::{
    claude_update_required_models, codex_update_required_models, format_claude_version_upgrade_message,
};
use crate::versions::CliVersionSource;

const VERSION_TTL: Duration = Duration::from_secs(10 * 60);
const DRIVERS: [&str; 2] = ["claudeAgent", "codex"];

pub struct ModelManifestService {
    store: Arc<ManifestStore>,
    versions: Arc<dyn CliVersionSource>,
    version_cache: Mutex<HashMap<String, (Instant, Option<String>)>>,
}

impl ModelManifestService {
    pub fn new(store: Arc<ManifestStore>, versions: Arc<dyn CliVersionSource>) -> Self {
        Self {
            store,
            versions,
            version_cache: Mutex::new(HashMap::new()),
        }
    }

    fn status_of(snapshot: &ManifestSnapshot) -> ModelManifestStatus {
        ModelManifestStatus {
            source: match snapshot.source {
                ManifestSource::Bundled => ModelManifestSource::Bundled,
                ManifestSource::Cached => ModelManifestSource::Cached,
                ManifestSource::Remote => ModelManifestSource::Remote,
            },
            updated_at: snapshot.manifest.updated_at.clone(),
            fetched_at_ms: snapshot.fetched_at_ms,
            remote_url: snapshot.remote_url.clone(),
        }
    }

    pub fn status(&self) -> ModelManifestStatus {
        Self::status_of(&self.store.current())
    }

    pub async fn refresh(&self) -> ModelManifestStatus {
        Self::status_of(&self.store.refresh(true).await)
    }

    pub async fn set_remote_url(&self, url: Option<String>) -> Result<ModelManifestStatus, ModelManifestError> {
        let snapshot = self
            .store
            .set_remote_url(url)
            .await
            .map_err(ModelManifestError::Invalid)?;
        Ok(Self::status_of(&snapshot))
    }

    async fn installed_version(&self, driver: &str) -> Option<String> {
        {
            let cache = self.version_cache.lock().unwrap_or_else(|e| e.into_inner());
            if let Some((at, version)) = cache.get(driver)
                && at.elapsed() < VERSION_TTL
            {
                return version.clone();
            }
        }
        let version = self.versions.installed_version(driver).await;
        self.version_cache
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(driver.to_string(), (Instant::now(), version.clone()));
        version
    }

    /// Checks the picker's model list against the catalog: legacy/default/new marks, and the
    /// catalog models the installed CLI is too old to offer. Never waits on the network.
    pub async fn annotate(&self, request: AnnotateModelsRequest) -> Result<AnnotateModelsResponse, ModelManifestError> {
        if !DRIVERS.contains(&request.driver.as_str()) {
            return Err(ModelManifestError::Invalid(format!(
                "Unsupported driver {}. Use claudeAgent or codex.",
                request.driver
            )));
        }
        let snapshot = self.store.current();
        let catalog = resolve_provider_catalog(&snapshot.manifest, &request.driver, Utc::now().timestamp_millis());
        let version = self.installed_version(&request.driver).await;
        let is_codex = request.driver == "codex";

        let listed: Vec<ServerModel> = request
            .models
            .iter()
            .map(|m| ServerModel {
                slug: m.slug.clone(),
                name: if m.name.is_empty() {
                    m.slug.clone()
                } else {
                    m.name.clone()
                },
                ..Default::default()
            })
            .collect();
        let matching = is_codex.then_some(codex_model_family as crate::catalog::FamilyFn);
        let annotated = apply_model_catalog(&listed, catalog.as_ref(), matching);

        let update_required_models = if is_codex {
            let discovered: Vec<String> = request.models.iter().map(|m| m.slug.clone()).collect();
            codex_update_required_models(catalog.as_ref(), version.as_deref(), &discovered)
        } else {
            claude_update_required_models(catalog.as_ref(), version.as_deref())
        };
        let upgrade_message = if is_codex {
            None
        } else {
            catalog
                .as_ref()
                .and_then(|c| format_claude_version_upgrade_message(c, version.as_deref()))
        };
        let compatibility = resolve_provider_compatibility(
            snapshot.manifest.compatibility.as_deref(),
            &request.driver,
            version.as_deref(),
            MANIFEST_HOST_VERSION,
        );
        Ok(AnnotateModelsResponse {
            models: annotated
                .into_iter()
                .map(|m| AnnotatedModel {
                    is_default: m.is_default
                        || catalog.as_ref().and_then(|c| c.default_chat_model.as_deref()) == Some(m.slug.as_str()),
                    slug: m.slug,
                    is_legacy: m.is_legacy,
                    badge_new: m.badge_new,
                })
                .collect(),
            update_required_models,
            installed_version: version,
            compatibility,
            upgrade_message,
        })
    }
}

#[cfg(test)]
#[path = "service_test.rs"]
mod tests;
