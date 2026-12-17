//! Installed CLI versions, read from `claude --version` and `codex --version`.
//!
//! Output formats checked by running both installed CLIs (`codex-cli 0.167.0`-style and
//! `2.1.x (Claude Code)`-style lines): the version is the first `N.N.N` token.

use std::time::Duration;

use aionui_runtime::Builder;

#[async_trait::async_trait]
pub trait CliVersionSource: Send + Sync {
    /// `driver` is `claudeAgent` or `codex`. `None` when not installed or unreadable.
    async fn installed_version(&self, driver: &str) -> Option<String>;
}

pub struct CliVersionProbe;

#[async_trait::async_trait]
impl CliVersionSource for CliVersionProbe {
    async fn installed_version(&self, driver: &str) -> Option<String> {
        let program = match driver {
            "claudeAgent" => "claude",
            "codex" => "codex",
            _ => return None,
        };
        let mut builder = Builder::clean_cli(program);
        builder.arg("--version");
        let output = tokio::time::timeout(Duration::from_secs(10), builder.output())
            .await
            .ok()?
            .ok()?;
        if !output.status.success() {
            return None;
        }
        extract_version(&String::from_utf8_lossy(&output.stdout))
    }
}

/// The first whitespace-separated token that looks like `N.N.N` (optionally `v`-prefixed).
pub fn extract_version(text: &str) -> Option<String> {
    text.split_whitespace().find_map(|token| {
        let token = token.trim_matches(|c: char| !c.is_ascii_alphanumeric() && c != '.' && c != '-');
        let token = token.strip_prefix('v').unwrap_or(token);
        let core = token.split('-').next()?;
        let parts: Vec<&str> = core.split('.').collect();
        (parts.len() == 3
            && parts
                .iter()
                .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit())))
        .then(|| token.to_string())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_the_version_from_cli_banners() {
        assert_eq!(extract_version("codex-cli 0.167.0\n").as_deref(), Some("0.167.0"));
        assert_eq!(extract_version("2.1.301 (Claude Code)").as_deref(), Some("2.1.301"));
        assert_eq!(
            extract_version("tool v1.2.3-beta.1 build").as_deref(),
            Some("1.2.3-beta.1")
        );
        assert_eq!(extract_version("no version here"), None);
        assert_eq!(extract_version(""), None);
    }
}
