//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/host/open-in-app/src/resolver.ts` (macOS parts: `app`, `xcode`,
//! `fixed` locators, argv/shell-open launching with fallback and outcome
//! classification).
//!
//! Each catalog entry's locator chain resolves to a verified
//! [`ResolvedLaunch`], a launcher this host actually holds. One pass yields the
//! map the routes serve and launch from, so a click never re-runs detection.
//! Host probing and process launching are traits so tests inject fakes; the
//! real implementations spawn through `aionui_runtime::Builder`.

use std::path::{Path, PathBuf};
use std::time::Duration;

use aionui_runtime::Builder;
use async_trait::async_trait;

use super::catalog::{AppEntry, Launch, Locator, OPEN_IN_CATALOG};

/// Launch-args token carrying the directory (`--cd={path}`); without one the directory is appended.
pub const PATH_TOKEN: &str = "{path}";

/// One entry's verified launchers and icon source on this host.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedLaunch {
    pub launch: Launch,
    pub fallback_launch: Option<Launch>,
    /// The `.app` bundle whose icon represents the entry.
    pub icon_bundle: Option<PathBuf>,
}

/// How one launch attempt ended; `Missing` marks a stale resolution (ENOENT).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LaunchOutcome {
    Launched,
    Missing,
    Failed,
}

/// Why a detached launch did not count as launched.
#[derive(Debug)]
pub enum LaunchError {
    /// The executable does not exist.
    Missing,
    /// Spawn failure or nonzero exit inside the watch window.
    Failed(String),
}

/// Host facts the resolver needs, injectable for deterministic tests.
#[async_trait]
pub trait HostProbe: Send + Sync {
    /// Whether `path` exists and is a directory.
    async fn is_dir(&self, path: &Path) -> bool;
    /// Run one bounded host command (argv, never a shell); stdout on exit 0, `None` on any failure.
    async fn run(&self, command: &str, args: &[String], timeout: Duration) -> Option<String>;
}

/// Starts one launcher detached from this process.
#[async_trait]
pub trait Launcher: Send + Sync {
    /// Spawn `command args`, then watch `watch` for early failure. A child still
    /// running when the window closes counts as launched and keeps running.
    async fn launch(&self, command: &str, args: &[String], watch: Duration) -> Result<(), LaunchError>;
}

/// Probe backed by the real file system and `aionui_runtime::Builder`.
pub struct SystemProbe;

#[async_trait]
impl HostProbe for SystemProbe {
    async fn is_dir(&self, path: &Path) -> bool {
        tokio::fs::metadata(path).await.map(|m| m.is_dir()).unwrap_or(false)
    }

    async fn run(&self, command: &str, args: &[String], timeout: Duration) -> Option<String> {
        let mut builder = Builder::clean_cli(command);
        builder.args(args);
        let output = tokio::time::timeout(timeout, builder.output()).await.ok()?.ok()?;
        output
            .status
            .success()
            .then(|| String::from_utf8_lossy(&output.stdout).into_owned())
    }
}

/// Environment variable names that look like credentials; scrubbed from launched apps.
fn is_credential_name(name: &str) -> bool {
    let upper = name.to_ascii_uppercase();
    ["KEY", "SECRET", "TOKEN", "PASSWORD", "CREDENTIAL"]
        .iter()
        .any(|needle| upper.contains(needle))
}

/// Names in `names` that must not reach a launched application (the host's `*KEY*`/`*SECRET*`
/// variables, which belong to Uriel's own providers and not to the editor).
pub fn credential_env_names<I, S>(names: I) -> Vec<String>
where
    I: IntoIterator<Item = S>,
    S: AsRef<str>,
{
    names
        .into_iter()
        .filter(|name| is_credential_name(name.as_ref()))
        .map(|name| name.as_ref().to_owned())
        .collect()
}

/// Launcher spawning through `aionui_runtime::Builder` with a credential-scrubbed environment.
pub struct DetachedLauncher;

#[async_trait]
impl Launcher for DetachedLauncher {
    async fn launch(&self, command: &str, args: &[String], watch: Duration) -> Result<(), LaunchError> {
        let mut builder = Builder::new(command);
        builder
            .args(args)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null());
        for name in credential_env_names(std::env::vars_os().filter_map(|(k, _)| k.into_string().ok())) {
            builder.env_remove(name);
        }
        let mut child = builder.spawn().map_err(|error| {
            if error.kind() == std::io::ErrorKind::NotFound {
                LaunchError::Missing
            } else {
                LaunchError::Failed(error.to_string())
            }
        })?;
        match tokio::time::timeout(watch, child.wait()).await {
            Ok(Ok(status)) if status.success() => Ok(()),
            Ok(Ok(status)) => Err(LaunchError::Failed(format!("launcher exited with {status}"))),
            Ok(Err(error)) => Err(LaunchError::Failed(error.to_string())),
            Err(_) => {
                // Still running when the window closed: launchers such as kitty or the
                // JetBrains IDEs stay in the foreground for their whole window lifetime.
                // Keep owning the child (kill_on_drop would otherwise kill the app) and reap it later.
                tokio::spawn(async move {
                    let _ = child.wait().await;
                });
                Ok(())
            }
        }
    }
}

/// The directories searched for `.app` bundles.
pub fn default_application_roots() -> Vec<PathBuf> {
    let mut roots = vec![PathBuf::from("/Applications")];
    if let Some(home) = std::env::var_os("HOME") {
        roots.push(PathBuf::from(home).join("Applications"));
    }
    roots
}

/// Resolve one locator to a verified launch, or `None` when it proves nothing.
async fn locate(
    locator: &Locator,
    probe: &dyn HostProbe,
    roots: &[PathBuf],
    probe_timeout: Duration,
) -> Option<ResolvedLaunch> {
    match locator {
        Locator::Fixed { launch, icon_path } => Some(ResolvedLaunch {
            // A fixed entry ships with its OS, so the icon path is trusted rather than probed.
            launch: launch.to_launch(),
            fallback_launch: None,
            icon_bundle: Some(PathBuf::from(icon_path)),
        }),
        Locator::App { fs_names } => {
            for root in roots {
                for fs_name in *fs_names {
                    let bundle = root.join(fs_name);
                    if probe.is_dir(&bundle).await {
                        return Some(ResolvedLaunch {
                            launch: open_app(&bundle),
                            fallback_launch: None,
                            icon_bundle: Some(bundle),
                        });
                    }
                }
            }
            None
        }
        Locator::Xcode => {
            let developer = probe.run("xcode-select", &["-p".to_owned()], probe_timeout).await?;
            // `<bundle>/Contents/Developer` -> `<bundle>`.
            let bundle = Path::new(developer.trim()).parent()?.parent()?.to_path_buf();
            if bundle.extension().is_none_or(|ext| ext != "app") || !probe.is_dir(&bundle).await {
                return None;
            }
            Some(ResolvedLaunch {
                launch: Launch::Argv {
                    command: "xed".to_owned(),
                    args: Vec::new(),
                },
                fallback_launch: Some(open_app(&bundle)),
                icon_bundle: Some(bundle),
            })
        }
    }
}

fn open_app(bundle: &Path) -> Launch {
    Launch::Argv {
        command: "open".to_owned(),
        args: vec!["-a".to_owned(), bundle.to_string_lossy().into_owned()],
    }
}

/// Resolve one catalog entry on this host: the locators are tried in order and the first verified launcher wins.
pub async fn resolve_launch(
    app: &AppEntry,
    probe: &dyn HostProbe,
    roots: &[PathBuf],
    probe_timeout: Duration,
) -> Option<ResolvedLaunch> {
    for locator in app.locators {
        if let Some(found) = locate(locator, probe, roots, probe_timeout).await {
            return Some(found);
        }
    }
    None
}

/// Resolve the whole catalog once: every installed entry's verified launcher, in menu order.
/// Off macOS the catalog's locators prove nothing, so the result is empty.
pub async fn resolve_catalog(
    probe: &dyn HostProbe,
    roots: &[PathBuf],
    probe_timeout: Duration,
) -> Vec<(&'static str, ResolvedLaunch)> {
    let mut resolved = Vec::new();
    for app in OPEN_IN_CATALOG {
        if let Some(launch) = resolve_launch(app, probe, roots, probe_timeout).await {
            resolved.push((app.id, launch));
        }
    }
    resolved
}

/// Substitute the directory token into one launch argv, appending the directory when no arg carries one.
pub fn launch_args(args: &[String], path: &str) -> Vec<String> {
    if args.iter().any(|arg| arg.contains(PATH_TOKEN)) {
        args.iter().map(|arg| arg.replace(PATH_TOKEN, path)).collect()
    } else {
        let mut out = args.to_vec();
        out.push(path.to_owned());
        out
    }
}

async fn run_launch(
    launch: &Launch,
    path: &str,
    reveal: bool,
    watch: Duration,
    launcher: &dyn Launcher,
) -> LaunchOutcome {
    let (command, args) = match launch {
        // A file manager shows a file selected in its folder (`open -R`) and opens a folder.
        Launch::ShellOpen if reveal => ("open", vec!["-R".to_owned(), path.to_owned()]),
        Launch::ShellOpen => ("open", vec![path.to_owned()]),
        Launch::Argv { command, args } => (command.as_str(), launch_args(args, path)),
    };
    match launcher.launch(command, &args, watch).await {
        Ok(()) => LaunchOutcome::Launched,
        Err(LaunchError::Missing) => LaunchOutcome::Missing,
        Err(LaunchError::Failed(_)) => LaunchOutcome::Failed,
    }
}

/// Launch one resolved application on a path: the primary launcher, then the fallback
/// when the primary fails inside the watch window. `Missing` tells the caller to re-resolve once.
/// `reveal` makes a shell-open launch select a file in its folder instead of opening it.
pub async fn launch_resolved(
    resolved: &ResolvedLaunch,
    path: &str,
    reveal: bool,
    watch: Duration,
    launcher: &dyn Launcher,
) -> LaunchOutcome {
    let primary = run_launch(&resolved.launch, path, reveal, watch, launcher).await;
    let Some(fallback) = resolved.fallback_launch.as_ref() else {
        return primary;
    };
    if primary == LaunchOutcome::Launched {
        return primary;
    }
    let second = run_launch(fallback, path, reveal, watch, launcher).await;
    if second == LaunchOutcome::Launched {
        return LaunchOutcome::Launched;
    }
    if primary == LaunchOutcome::Missing || second == LaunchOutcome::Missing {
        LaunchOutcome::Missing
    } else {
        LaunchOutcome::Failed
    }
}
