//! Runs the GitHub CLI on the host with a scrubbed, non-interactive environment.
//!
//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/experimental/forge-github/src/gh.ts`. The spawn goes through
//! `aionui_runtime::Builder::clean_cli`, never a raw `Command`.
//!
//! Environment: like upstream, variables whose names contain KEY, PASSWORD,
//! SECRET or TOKEN are not passed on, so `gh` authenticates from its own
//! credential store. Uriel keeps `gh`'s own token variables (`GH_TOKEN`,
//! `GITHUB_TOKEN`, `GH_ENTERPRISE_TOKEN`, `GITHUB_ENTERPRISE_TOKEN`), since a
//! host that signs `gh` in that way would otherwise be unreadable.
//!
//! Callers cannot add variables: the only inputs are the host's own
//! environment and the fixed non-interactive settings, which are applied last
//! so nothing overrides them. Text an agent wrote (for example
//! `DYLD_INSERT_LIBRARIES=x gh pr view 1 -R o/n`) never reaches this spawn.

use std::path::PathBuf;
use std::time::Duration;

use async_trait::async_trait;
use tokio::io::AsyncReadExt;

/// Complete output of one `gh` invocation that ran to an exit code.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GhOutput {
    pub exit_code: i32,
    /// Standard output without its final newline.
    pub stdout: String,
    /// Standard error without its final newline.
    pub stderr: String,
}

/// Why `gh` produced no exit code.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum GhError {
    /// The executable cannot start, for example because it is not installed.
    #[error("{0}")]
    Unavailable(String),
    /// One invocation outlived its deadline; the process was killed.
    #[error("{0}")]
    Timeout(String),
    /// An output stream exceeded the byte limit; the process was killed.
    #[error("{0}")]
    OutputLimit(String),
}

/// Runs `gh` with literal arguments.
#[async_trait]
pub trait GhRunner: Send + Sync {
    /// `cwd` selects the repository `gh` infers when no `--repo` is given.
    async fn run(&self, args: &[String], cwd: Option<PathBuf>) -> Result<GhOutput, GhError>;
}

/// Executable and limits for `gh`.
#[derive(Debug, Clone)]
pub struct GhConfig {
    /// Executable name or absolute host path.
    pub command: String,
    pub timeout: Duration,
    /// Maximum captured bytes per output stream.
    pub max_output_bytes: usize,
}

impl Default for GhConfig {
    fn default() -> Self {
        Self {
            command: "gh".into(),
            timeout: Duration::from_secs(30),
            max_output_bytes: 8 * 1024 * 1024,
        }
    }
}

/// [`GhRunner`] backed by a real `gh` process.
pub struct CliGhRunner {
    config: GhConfig,
}

impl CliGhRunner {
    pub fn new(config: GhConfig) -> Self {
        Self { config }
    }
}

const KEEP: &[&str] = &[
    "GH_TOKEN",
    "GITHUB_TOKEN",
    "GH_ENTERPRISE_TOKEN",
    "GITHUB_ENTERPRISE_TOKEN",
];

fn is_secret_name(name: &str) -> bool {
    let upper = name.to_uppercase();
    !KEEP.contains(&upper.as_str())
        && ["KEY", "PASSWORD", "SECRET", "TOKEN"]
            .iter()
            .any(|word| upper.contains(word))
}

fn chomp(mut text: String) -> String {
    if text.ends_with('\n') {
        text.pop();
    }
    text
}

#[async_trait]
impl GhRunner for CliGhRunner {
    async fn run(&self, args: &[String], cwd: Option<PathBuf>) -> Result<GhOutput, GhError> {
        let label = format!("gh {}", args.first().map_or("", String::as_str));
        let mut builder = aionui_runtime::Builder::clean_cli(&self.config.command);
        builder.env_clear();
        for (name, value) in std::env::vars().filter(|(name, _)| !is_secret_name(name)) {
            builder.env(name, value);
        }
        builder
            .env("GH_PROMPT_DISABLED", "1")
            .env("GH_NO_UPDATE_NOTIFIER", "1")
            .env("GH_PAGER", "")
            .env("NO_COLOR", "1")
            .env("CLICOLOR", "0");
        if let Some(cwd) = cwd {
            builder.current_dir(cwd);
        }
        builder.args(args);
        let mut child = builder
            .spawn()
            .map_err(|error| GhError::Unavailable(format!("gh could not start: {error}")))?;
        let limit = self.config.max_output_bytes;
        let mut stdout = child.stdout.take().expect("stdout is piped");
        let mut stderr = child.stderr.take().expect("stderr is piped");
        let read = async {
            let (mut out, mut err) = (Vec::new(), Vec::new());
            let mut out_reader = (&mut stdout).take(limit as u64 + 1);
            let mut err_reader = (&mut stderr).take(limit as u64 + 1);
            let (a, b) = tokio::join!(out_reader.read_to_end(&mut out), err_reader.read_to_end(&mut err));
            a.and(b).map(|_| (out, err))
        };
        let outcome = tokio::time::timeout(self.config.timeout, async {
            let streams = read.await;
            let status = child.wait().await;
            (streams, status)
        })
        .await;
        let timeout_error =
            || GhError::Timeout(format!("{label} timed out after {}ms", self.config.timeout.as_millis()));
        let Ok((streams, status)) = outcome else {
            // kill_on_drop ends the process when `child` drops; do it now to stop reading.
            let _ = child.start_kill();
            return Err(timeout_error());
        };
        let (out, err) = streams.map_err(|error| GhError::Unavailable(format!("gh could not start: {error}")))?;
        if out.len() > limit || err.len() > limit {
            let _ = child.start_kill();
            return Err(GhError::OutputLimit(format!("{label} output exceeds maxOutputBytes")));
        }
        let status = status.map_err(|error| GhError::Unavailable(format!("gh could not start: {error}")))?;
        Ok(GhOutput {
            // A signal-terminated process has no code; report it as a failure.
            exit_code: status.code().unwrap_or(-1),
            stdout: chomp(String::from_utf8_lossy(&out).into_owned()),
            stderr: chomp(String::from_utf8_lossy(&err).into_owned()),
        })
    }
}

#[cfg(test)]
#[path = "gh_test.rs"]
mod tests;
