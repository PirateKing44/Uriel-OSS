//! Bundled-vs-cached-vs-fetched manifest with TTL, backoff and atomic cache writes.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `apps/server/src/provider/ModelManifest.ts`
//! (`make`: `ensureDiskCacheLoaded`, `refresh`, `isWithin`, `MANIFEST_TTL_MS`,
//! `MANIFEST_RETRY_MS`, `FETCH_TIMEOUT_MS`) with the fetch/cache cases of
//! `ModelManifest.test.ts` as the test spec.
//!
//! Difference from upstream: the remote URL is a setting that defaults to off (Uriel's repo is
//! private, so an anonymous fetch cannot work). With no URL, only the bundled copy and an
//! existing valid disk cache are used and the network is never touched.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex as StdMutex};
use std::time::Duration;

use chrono::Utc;
use serde::{Deserialize, Serialize};
use tokio::sync::Mutex;

use crate::manifest::ModelManifestData;

pub const MANIFEST_TTL_MS: i64 = 60 * 60 * 1000;
/// Back off failed fetches so offline status checks do not each wait on the network.
pub const MANIFEST_RETRY_MS: i64 = 5 * 60 * 1000;
const FETCH_TIMEOUT: Duration = Duration::from_secs(10);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum ManifestSource {
    Bundled,
    Cached,
    Remote,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ManifestCacheFile {
    fetched_at_ms: i64,
    manifest: serde_json::Value,
}

#[derive(Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct ManifestSettingsFile {
    #[serde(default)]
    remote_url: Option<String>,
}

struct State {
    manifest: Arc<ModelManifestData>,
    source: ManifestSource,
    fetched_at_ms: Option<i64>,
    last_attempt_ms: Option<i64>,
    loaded: bool,
    remote_url: Option<String>,
}

pub struct ManifestSnapshot {
    pub manifest: Arc<ModelManifestData>,
    pub source: ManifestSource,
    pub fetched_at_ms: Option<i64>,
    pub remote_url: Option<String>,
}

pub struct ManifestStore {
    cache_path: PathBuf,
    settings_path: PathBuf,
    client: reqwest::Client,
    bundled: Arc<ModelManifestData>,
    state: StdMutex<State>,
    /// Serializes refreshes; `current` never takes it, so reads never wait on the network.
    refresh_lock: Mutex<()>,
}

fn now_ms() -> i64 {
    Utc::now().timestamp_millis()
}

impl ManifestStore {
    pub fn new(cache_path: PathBuf, settings_path: PathBuf) -> Self {
        Self::with_bundled(cache_path, settings_path, ModelManifestData::bundled())
    }

    pub fn with_bundled(cache_path: PathBuf, settings_path: PathBuf, bundled: ModelManifestData) -> Self {
        let remote_url = std::fs::read(&settings_path)
            .ok()
            .and_then(|b| serde_json::from_slice::<ManifestSettingsFile>(&b).ok())
            .and_then(|s| s.remote_url)
            .filter(|u| valid_url(u));
        let bundled = Arc::new(bundled);
        Self {
            cache_path,
            settings_path,
            client: reqwest::Client::builder()
                .timeout(FETCH_TIMEOUT)
                .build()
                .unwrap_or_default(),
            state: StdMutex::new(State {
                manifest: bundled.clone(),
                source: ManifestSource::Bundled,
                fetched_at_ms: None,
                last_attempt_ms: None,
                loaded: false,
                remote_url,
            }),
            bundled,
            refresh_lock: Mutex::new(()),
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    // A disk cache older than the bundled manifest must not override it.
    fn ensure_disk_cache_loaded(&self) {
        let mut state = self.lock();
        if state.loaded {
            return;
        }
        state.loaded = true;
        let cached = std::fs::read(&self.cache_path)
            .ok()
            .and_then(|b| serde_json::from_slice::<ManifestCacheFile>(&b).ok())
            .and_then(|file| {
                ModelManifestData::from_value(file.manifest)
                    .ok()
                    .map(|m| (m, file.fetched_at_ms))
            });
        let Some((manifest, fetched_at_ms)) = cached else {
            return;
        };
        if self.bundled.updated_at_ms() > manifest.updated_at_ms() {
            return;
        }
        state.manifest = Arc::new(manifest);
        state.source = ManifestSource::Cached;
        state.fetched_at_ms = Some(fetched_at_ms);
    }

    pub fn current(&self) -> ManifestSnapshot {
        self.ensure_disk_cache_loaded();
        let state = self.lock();
        ManifestSnapshot {
            manifest: state.manifest.clone(),
            source: state.source,
            fetched_at_ms: state.fetched_at_ms,
            remote_url: state.remote_url.clone(),
        }
    }

    pub async fn refresh(&self, force: bool) -> ManifestSnapshot {
        self.refresh_at(now_ms(), force).await
    }

    pub async fn refresh_at(&self, now: i64, force: bool) -> ManifestSnapshot {
        let _guard = self.refresh_lock.lock().await;
        self.ensure_disk_cache_loaded();
        let url = match self.plan_refresh(now, force) {
            Ok(url) => url,
            Err(current) => return current,
        };
        let fetched = self.fetch(&url).await;
        // Reject stale CDN edits just like stale disk caches to preserve bundled version gates.
        let (snap, raw_to_cache) = self.apply_fetched(fetched, now);
        if let Some(raw) = raw_to_cache
            && let Err(error) = write_cache(&self.cache_path, now, raw).await
        {
            tracing::warn!(%error, "model manifest: could not write the cache");
        }
        snap
    }

    /// `Ok(url)` when a fetch should happen now, else the current snapshot. Synchronous so the
    /// state guard is never held across an await.
    fn plan_refresh(&self, now: i64, force: bool) -> Result<String, ManifestSnapshot> {
        // Expire future timestamps after a clock rollback; disk caches cross restarts, which
        // rules out monotonic time.
        let within = |since: Option<i64>, window: i64| since.is_some_and(|s| now >= s && now - s < window);
        let mut state = self.lock();
        if !force && within(state.fetched_at_ms, MANIFEST_TTL_MS) {
            return Err(snapshot(&state));
        }
        if !force && within(state.last_attempt_ms, MANIFEST_RETRY_MS) {
            return Err(snapshot(&state));
        }
        let Some(url) = state.remote_url.clone() else {
            return Err(snapshot(&state));
        };
        state.last_attempt_ms = Some(now);
        Ok(url)
    }

    /// Synchronous so the state guard is never held across an await.
    fn apply_fetched(
        &self,
        fetched: Option<(ModelManifestData, serde_json::Value)>,
        now: i64,
    ) -> (ManifestSnapshot, Option<serde_json::Value>) {
        let mut state = self.lock();
        let Some((manifest, raw)) = fetched else {
            return (snapshot(&state), None);
        };
        if manifest.updated_at_ms() < state.manifest.updated_at_ms() {
            return (snapshot(&state), None);
        }
        state.manifest = Arc::new(manifest);
        state.source = ManifestSource::Remote;
        state.fetched_at_ms = Some(now);
        (snapshot(&state), Some(raw))
    }

    async fn fetch(&self, url: &str) -> Option<(ModelManifestData, serde_json::Value)> {
        let response = self.client.get(url).send().await.ok()?;
        if !response.status().is_success() {
            return None;
        }
        let raw: serde_json::Value = response.json().await.ok()?;
        match ModelManifestData::from_value(raw.clone()) {
            Ok(manifest) => Some((manifest, raw)),
            Err(reason) => {
                tracing::warn!(%reason, "model manifest: ignoring an invalid remote manifest");
                None
            }
        }
    }

    /// `None` turns remote refresh off. Persisted so it survives restarts.
    pub async fn set_remote_url(&self, url: Option<String>) -> Result<ManifestSnapshot, String> {
        let url = url.map(|u| u.trim().to_string()).filter(|u| !u.is_empty());
        if url.as_deref().is_some_and(|u| !valid_url(u)) {
            return Err("The manifest URL must start with https:// (or http://localhost for testing).".to_string());
        }
        let file = ManifestSettingsFile {
            remote_url: url.clone(),
        };
        write_json(&self.settings_path, &file)
            .await
            .map_err(|e| e.to_string())?;
        {
            let mut state = self.lock();
            state.remote_url = url;
            state.last_attempt_ms = None;
        }
        Ok(self.current())
    }
}

fn snapshot(state: &State) -> ManifestSnapshot {
    ManifestSnapshot {
        manifest: state.manifest.clone(),
        source: state.source,
        fetched_at_ms: state.fetched_at_ms,
        remote_url: state.remote_url.clone(),
    }
}

fn valid_url(url: &str) -> bool {
    url.starts_with("https://") || url.starts_with("http://localhost") || url.starts_with("http://127.0.0.1")
}

async fn write_cache(path: &Path, fetched_at_ms: i64, manifest: serde_json::Value) -> std::io::Result<()> {
    write_json(
        path,
        &ManifestCacheFile {
            fetched_at_ms,
            manifest,
        },
    )
    .await
}

/// Write to a sibling temp file and rename, so a crash never leaves a torn file.
async fn write_json<T: Serialize>(path: &Path, value: &T) -> std::io::Result<()> {
    if let Some(parent) = path.parent() {
        tokio::fs::create_dir_all(parent).await?;
    }
    let tmp = path.with_extension("json.tmp");
    tokio::fs::write(&tmp, serde_json::to_vec(value)?).await?;
    tokio::fs::rename(&tmp, path).await
}

#[cfg(test)]
#[path = "store_test.rs"]
mod tests;
