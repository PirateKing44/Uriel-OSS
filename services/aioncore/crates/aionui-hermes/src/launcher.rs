//! Starting a dormant profile's gateway.
//!
//! Uses Hermes's documented client path, `hermes [--profile <name>] gateway
//! attach --start --json` (`website/docs/developer-guide/gateway-internals.md`
//! §"`hermes gateway attach`"): it runs an installed launchd service when there
//! is one, and otherwise starts an unmanaged gateway that stays up while its
//! messaging adapters (Telegram) or a client need it.
//!
//! The command is fixed: no shell, no user-supplied arguments beyond a profile
//! name already validated against the discovered profiles. Its stdout carries a
//! WebSocket ticket, so it is parsed for the verdict and never logged.

use std::path::PathBuf;
use std::time::Duration;

use serde_json::Value;

use crate::domain::HermesError;

/// The CLI can stall for minutes while a `hermes update` holds its lock
/// (observed 2026-11-19), so the start is bounded.
const START_TIMEOUT: Duration = Duration::from_secs(120);
const GATEWAY_START_DEADLINE_S: &str = "90";

#[derive(Debug, Clone)]
pub struct Launcher {
    bin: PathBuf,
}

impl Launcher {
    pub fn new(bin: PathBuf) -> Self {
        Self { bin }
    }

    /// `AION_HERMES_BIN`, else `~/.local/bin/hermes` (the installer's location),
    /// else `hermes` on PATH.
    pub fn from_env() -> Self {
        if let Some(bin) = std::env::var_os("AION_HERMES_BIN").filter(|v| !v.is_empty()) {
            return Self::new(PathBuf::from(bin));
        }
        let installed = dirs::home_dir().map(|home| home.join(".local/bin/hermes"));
        match installed {
            Some(path) if path.is_file() => Self::new(path),
            _ => Self::new(PathBuf::from("hermes")),
        }
    }

    pub fn args(profile: &str) -> Vec<String> {
        let mut args = Vec::new();
        if profile != "default" {
            args.push("--profile".to_string());
            args.push(profile.to_string());
        }
        args.extend(
            [
                "gateway",
                "attach",
                "--start",
                "--json",
                "--timeout",
                GATEWAY_START_DEADLINE_S,
            ]
            .into_iter()
            .map(str::to_string),
        );
        args
    }

    /// Start the profile's gateway. Returns Hermes's human verdict line.
    pub async fn start(&self, profile: &str) -> Result<String, HermesError> {
        let mut builder = aionui_runtime::Builder::clean_cli(&self.bin);
        builder.args(Self::args(profile));
        let output = tokio::time::timeout(START_TIMEOUT, builder.output())
            .await
            .map_err(|_| HermesError::Timeout)?
            .map_err(|_| HermesError::GatewayUnavailable("the hermes command could not be run".into()))?;
        let verdict = parse_attach_output(&output.stdout);
        tracing::info!(
            profile,
            exit = output.status.code().unwrap_or(-1),
            state = verdict.state.as_deref().unwrap_or(""),
            "hermes: gateway start finished"
        );
        if output.status.success() {
            Ok(verdict
                .state
                .map_or_else(|| "started".to_string(), |s| format!("gateway {s}")))
        } else {
            Err(HermesError::Refused(
                verdict
                    .message
                    .unwrap_or_else(|| "Hermes could not start this gateway".to_string()),
            ))
        }
    }
}

/// The parts of `attach --json` that are safe to surface: never the ticket.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct AttachVerdict {
    pub state: Option<String>,
    pub message: Option<String>,
}

pub fn parse_attach_output(stdout: &[u8]) -> AttachVerdict {
    let text = String::from_utf8_lossy(stdout);
    let Some(json) = text
        .lines()
        .rev()
        .find_map(|line| serde_json::from_str::<Value>(line.trim()).ok())
    else {
        return AttachVerdict::default();
    };
    AttachVerdict {
        state: json.get("state").and_then(Value::as_str).map(str::to_string),
        message: json
            .get("message")
            .and_then(Value::as_str)
            .map(|m| m.chars().take(500).collect()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_profile_takes_no_profile_flag() {
        assert_eq!(
            Launcher::args("default"),
            vec!["gateway", "attach", "--start", "--json", "--timeout", "90"]
        );
        assert_eq!(
            Launcher::args("atlas")[..2],
            ["--profile".to_string(), "atlas".to_string()]
        );
    }

    #[test]
    fn verdict_parsing_never_keeps_the_ticket() {
        let out = br#"{"state":"ready","url":"ws://127.0.0.1:1/api/ws","ticket":"SECRET","protocols":["a","hermes-gateway-ticket.SECRET"]}"#;
        let verdict = parse_attach_output(out);
        assert_eq!(verdict.state.as_deref(), Some("ready"));
        assert!(!format!("{verdict:?}").contains("SECRET"));
        let refused =
            parse_attach_output(b"noise\n{\"state\":\"absent\",\"message\":\"gateway absent: update_in_progress\"}\n");
        assert_eq!(refused.message.as_deref(), Some("gateway absent: update_in_progress"));
        assert_eq!(parse_attach_output(b"not json"), AttachVerdict::default());
    }

    #[tokio::test]
    async fn missing_binary_is_reported_without_detail() {
        let launcher = Launcher::new(PathBuf::from("/nonexistent/hermes"));
        assert!(matches!(
            launcher.start("atlas").await,
            Err(HermesError::GatewayUnavailable(_))
        ));
    }
}
