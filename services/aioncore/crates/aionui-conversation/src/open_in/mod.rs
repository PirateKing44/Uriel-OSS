//! "Open in": launch a conversation's folder or one of its files in an installed
//! application on the host machine, whatever client asks for it.
//!
//! The catalog, resolver and icon extraction are adapted from DeepSeek Harness
//! (MIT, © 2026 DeepSeek, commit `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`,
//! `packages/host/open-in-app`). The launcher runs here, in the backend, because a
//! phone or remote browser cannot start a Mac application itself.

pub mod catalog;
pub mod icons;
pub mod resolver;
mod routes;
mod target;

use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use tokio::sync::Mutex;

pub use routes::open_in_routes;
pub use target::{TargetError, resolve_target};

use catalog::find_app;
use resolver::{
    DetachedLauncher, HostProbe, LaunchOutcome, Launcher, ResolvedLaunch, SystemProbe, default_application_roots,
    launch_resolved, resolve_catalog, resolve_launch,
};

/// Per-command deadline for resolution host commands (`xcode-select`).
const PROBE_TIMEOUT: Duration = Duration::from_secs(5);
/// Per-command deadline for icon conversion (`plutil`, `sips`).
const ICON_TIMEOUT: Duration = Duration::from_secs(10);
/// Early-failure watch window per launcher.
const LAUNCH_WATCH: Duration = Duration::from_millis(1500);

/// Why an open request could not be carried out.
#[derive(Debug, PartialEq, Eq)]
pub enum OpenInError {
    /// The id is not a catalog entry.
    UnknownApp,
    /// The entry exists but is not installed on this host (or vanished since resolution).
    NotInstalled,
    /// The launcher ran and failed.
    LaunchFailed,
}

type Resolution = Vec<(&'static str, ResolvedLaunch)>;

/// Resolves the catalog once, serves icons from a cache, and launches from the same resolution.
pub struct OpenInService {
    probe: Arc<dyn HostProbe>,
    launcher: Arc<dyn Launcher>,
    roots: Vec<PathBuf>,
    resolution: Mutex<Option<Resolution>>,
    icons: Mutex<std::collections::HashMap<&'static str, Option<Arc<Vec<u8>>>>>,
}

impl OpenInService {
    /// Service over the real host: `/Applications` and `~/Applications`, real processes.
    pub fn new() -> Self {
        Self::with_parts(
            Arc::new(SystemProbe),
            Arc::new(DetachedLauncher),
            default_application_roots(),
        )
    }

    /// Service over injected host facts (tests).
    pub fn with_parts(probe: Arc<dyn HostProbe>, launcher: Arc<dyn Launcher>, roots: Vec<PathBuf>) -> Self {
        Self {
            probe,
            launcher,
            roots,
            resolution: Mutex::new(None),
            icons: Mutex::new(std::collections::HashMap::new()),
        }
    }

    /// Ids of the installed applications, in menu order. The first call resolves; later calls share the pass.
    /// Empty off macOS: the catalog's locators prove nothing on other hosts.
    pub async fn apps(&self) -> Vec<&'static str> {
        let mut guard = self.resolution.lock().await;
        if guard.is_none() {
            *guard = Some(if cfg!(target_os = "macos") {
                resolve_catalog(self.probe.as_ref(), &self.roots, PROBE_TIMEOUT).await
            } else {
                Vec::new()
            });
        }
        guard
            .as_ref()
            .map(|resolution| resolution.iter().map(|(id, _)| *id).collect())
            .unwrap_or_default()
    }

    async fn resolved(&self, id: &str) -> Option<ResolvedLaunch> {
        self.apps().await;
        let guard = self.resolution.lock().await;
        guard
            .as_ref()?
            .iter()
            .find(|(candidate, _)| *candidate == id)
            .map(|(_, launch)| launch.clone())
    }

    /// The PNG icon of an installed application, cached per id.
    pub async fn icon(&self, id: &str) -> Option<Arc<Vec<u8>>> {
        let app = find_app(id)?;
        let resolved = self.resolved(app.id).await?;
        if let Some(cached) = self.icons.lock().await.get(app.id) {
            return cached.clone();
        }
        let bundle = resolved.icon_bundle?;
        let bytes = icons::extract_bundle_icon_png(&bundle, ICON_TIMEOUT, self.probe.as_ref())
            .await
            .map(Arc::new);
        self.icons.lock().await.insert(app.id, bytes.clone());
        bytes
    }

    /// Re-resolve one entry after a stale launch; drop it when it no longer resolves.
    async fn refresh(&self, id: &'static str) -> Option<ResolvedLaunch> {
        let app = find_app(id)?;
        let fresh = resolve_launch(app, self.probe.as_ref(), &self.roots, PROBE_TIMEOUT).await;
        self.icons.lock().await.remove(id);
        let mut guard = self.resolution.lock().await;
        let resolution = guard.get_or_insert_with(Vec::new);
        match &fresh {
            Some(launch) => {
                if let Some(slot) = resolution.iter_mut().find(|(candidate, _)| *candidate == id) {
                    slot.1 = launch.clone();
                }
            }
            None => resolution.retain(|(candidate, _)| *candidate != id),
        }
        fresh
    }

    /// Launch application `id` on an already validated absolute `path` (a folder, or a file when `is_file`).
    pub async fn open(&self, id: &str, path: &str, is_file: bool) -> Result<(), OpenInError> {
        let app = find_app(id).ok_or(OpenInError::UnknownApp)?;
        let resolved = self.resolved(app.id).await.ok_or(OpenInError::NotInstalled)?;
        let mut outcome = launch_resolved(&resolved, path, is_file, LAUNCH_WATCH, self.launcher.as_ref()).await;
        if outcome == LaunchOutcome::Missing {
            // The resolution went stale (app moved or removed): look again once.
            let fresh = self.refresh(app.id).await.ok_or(OpenInError::NotInstalled)?;
            outcome = launch_resolved(&fresh, path, is_file, LAUNCH_WATCH, self.launcher.as_ref()).await;
        }
        match outcome {
            LaunchOutcome::Launched => Ok(()),
            LaunchOutcome::Missing => Err(OpenInError::NotInstalled),
            LaunchOutcome::Failed => Err(OpenInError::LaunchFailed),
        }
    }
}

impl Default for OpenInService {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests;
