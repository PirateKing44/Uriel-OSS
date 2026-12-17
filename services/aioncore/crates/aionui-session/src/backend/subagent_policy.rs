//! Uriel subagent routing policy: which model a session's own subagents run on,
//! how many it may start, and the routing rules the lead agent is given.
//!
//! Incident (2026-09-16, conversation `d1842e6d`): a Fable lead on the `ultracode`
//! effort wrote a workflow of 24 sweep agents plus 90 verifiers. None named a
//! model, so all inherited Fable; 14 ran ~2.1M tokens before the account limit
//! failed the rest. Claude Code's built-in coordinator guidance tells the lead to
//! OMIT the model parameter so workers inherit the session model, so prompt rules
//! alone cannot fix this — the omitted-model default itself has to change.
//!
//! The policy is provider-scoped: a Claude session's subagents stay on Claude
//! models and a Codex session's stay on Codex models. Only the lead's own model
//! and effort (including `ultracode`) are left exactly as the user picked them.
//!
//! Claude Code levers (verified: Claude Code 2.1.311 bundled source,
//! `~/.local/share/claude/versions/2.1.311`):
//! - `CLAUDE_CODE_SUBAGENT_MODEL`: `Ude()` returns it (else "inherit") and `j2()`
//!   uses it as the Agent-tool model when the call omits `model`. Applies under
//!   ultracode too. An explicit per-call model still wins because
//!   `CLAUDE_CODE_SUBAGENT_MODEL_FORCE` is left unset.
//! - `CLAUDE_CODE_WORKFLOW_SUBAGENT_MODEL`: `LDe()` returns it as the default for
//!   workflow `agent()` calls.
//! - `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS`: `QUt()` (default 20) is enforced by
//!   `Zn()`, which refuses a launch with "Concurrent subagent limit reached… Do not
//!   retry" — EXCEPT while ultracode is active on the main model, which skips it.
//! - `workflowSizeGuideline` setting: its schema calls it "a guideline, not an
//!   enforced limit" ("medium" = fewer than 10 agents); the size warning `aU()`
//!   also returns early under ultracode.
//!
//! So under ultracode the hard protection is the cheaper default model; counts are
//! advisory (guideline + the rules below).
//!
//! Codex levers (verified: `codex -c <key>=<bad value> features list` on 0.153.4
//! fails with a typed config error, proving the key paths):
//! `agents.default_subagent_model` (string) and
//! `agents.max_concurrent_threads_per_session` (>= 1).
//!
//! A value the user already supplied (cc-switch env, an explicit `--settings`
//! flag, a `-c` override) is never overridden.

use super::SessionConfig;

/// Agent tool / workflow default for Claude sessions when the lead omits `model`.
pub const CLAUDE_DEFAULT_SUBAGENT_MODEL: &str = "sonnet";
/// Concurrent subagents a Claude session may run (enforced outside ultracode).
pub const CLAUDE_MAX_CONCURRENT_SUBAGENTS: u32 = 10;
/// Advisory workflow size: "medium" asks for fewer than 10 agents per workflow.
pub const CLAUDE_WORKFLOW_SIZE_GUIDELINE: &str = "medium";

/// Codex default when `spawn_agent` omits `model` ("balanced model for
/// straightforward work" in the Codex catalog).
pub const CODEX_DEFAULT_SUBAGENT_MODEL: &str = "gpt-5.6-terra";
/// Concurrent Codex subagent threads per session (Codex warns above 8).
pub const CODEX_MAX_CONCURRENT_SUBAGENTS: u32 = 4;

const CLAUDE_RULES: &str = "\
[Uriel subagent routing policy]
This policy overrides any default guidance to omit the model parameter so subagents inherit your model.
- Stay on Claude models. Never hand work to another provider's CLI or models.
- If Uriel team tools are available (team_* tools), hand independent work to your teammates first. Each teammate already runs on the model the user chose for it. Spawn your own subagents only for work no teammate covers.
- Subagents default to Sonnet when you omit the model. Set model \"haiku\" for search, lookup, file location, link checking and other mechanical work. Set your own model only for a subtask that genuinely needs frontier reasoning, and say why in the subagent's description.
- Keep fan-out small: at most 10 subagents running at once, and workflows under 10 agents, including when ultracode is on. Batch many small items into a few agents instead of one agent per item.
- If an agent fails for quota, budget or rate limits, stop spawning and report to the user; do not retry the same fan-out.";

const CODEX_RULES: &str = "\
[Uriel subagent routing policy]
- Stay on Codex models. Never hand work to another provider's CLI or models.
- If Uriel team tools are available (team_* tools), hand independent work to your teammates first. Each teammate already runs on the model the user chose for it. Spawn your own sub-agents only for work no teammate covers.
- Sub-agents default to gpt-5.6-terra when you omit the model. Use gpt-5.6-luna for search, lookup and other mechanical work. Use your own model only for a subtask that genuinely needs frontier reasoning.
- Keep fan-out small: at most 4 concurrent sub-agents. Batch many small items into a few agents instead of one agent per item.
- If an agent fails for quota, budget or rate limits, stop spawning and report to the user; do not retry the same fan-out.";

/// Apply the policy to a Claude session before its argv/env are built. Ephemeral
/// helper sessions (discovery, titles) are left untouched.
pub fn apply_claude(config: &mut SessionConfig) {
    if config.ephemeral {
        return;
    }
    set_env_if_absent(config, "CLAUDE_CODE_SUBAGENT_MODEL", CLAUDE_DEFAULT_SUBAGENT_MODEL);
    set_env_if_absent(
        config,
        "CLAUDE_CODE_WORKFLOW_SUBAGENT_MODEL",
        CLAUDE_DEFAULT_SUBAGENT_MODEL,
    );
    set_env_if_absent(
        config,
        "CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS",
        &CLAUDE_MAX_CONCURRENT_SUBAGENTS.to_string(),
    );
    if !config.extra_args.iter().any(|arg| arg == "--settings") {
        config.extra_args.push("--settings".to_owned());
        config
            .extra_args
            .push(serde_json::json!({ "workflowSizeGuideline": CLAUDE_WORKFLOW_SIZE_GUIDELINE }).to_string());
    }
    append_rules(config, CLAUDE_RULES);
}

/// Apply the policy to a Codex session before `codex app-server` is spawned.
pub fn apply_codex(config: &mut SessionConfig) {
    if config.ephemeral {
        return;
    }
    push_codex_override(
        config,
        "agents.default_subagent_model",
        &format!("\"{CODEX_DEFAULT_SUBAGENT_MODEL}\""),
    );
    push_codex_override(
        config,
        "agents.max_concurrent_threads_per_session",
        &CODEX_MAX_CONCURRENT_SUBAGENTS.to_string(),
    );
    append_rules(config, CODEX_RULES);
}

fn set_env_if_absent(config: &mut SessionConfig, name: &str, value: &str) {
    if config.spawn_env.iter().any(|entry| entry.name == name) {
        return;
    }
    config.spawn_env.push(aionui_common::EnvVar {
        name: name.to_owned(),
        value: value.to_owned(),
    });
}

/// Add `-c key=value` unless the caller already overrides that key.
fn push_codex_override(config: &mut SessionConfig, key: &str, value: &str) {
    let prefix = format!("{key}=");
    if config.extra_args.iter().any(|arg| arg.starts_with(&prefix)) {
        return;
    }
    config.extra_args.push("-c".to_owned());
    config.extra_args.push(format!("{key}={value}"));
}

fn append_rules(config: &mut SessionConfig, rules: &str) {
    let preset = config.init.preset_context.take().unwrap_or_default();
    if preset.contains("[Uriel subagent routing policy]") {
        config.init.preset_context = Some(preset);
        return;
    }
    let preset = preset.trim_end();
    config.init.preset_context = Some(if preset.is_empty() {
        rules.to_owned()
    } else {
        format!("{preset}\n\n{rules}")
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn env(config: &SessionConfig, name: &str) -> Option<String> {
        config
            .spawn_env
            .iter()
            .find(|entry| entry.name == name)
            .map(|entry| entry.value.clone())
    }

    #[test]
    fn claude_sets_subagent_defaults_cap_and_workflow_size() {
        let mut config = SessionConfig::default();
        apply_claude(&mut config);
        assert_eq!(env(&config, "CLAUDE_CODE_SUBAGENT_MODEL").as_deref(), Some("sonnet"));
        assert_eq!(
            env(&config, "CLAUDE_CODE_WORKFLOW_SUBAGENT_MODEL").as_deref(),
            Some("sonnet")
        );
        assert_eq!(
            env(&config, "CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS").as_deref(),
            Some("10")
        );
        assert!(env(&config, "CLAUDE_CODE_SUBAGENT_MODEL_FORCE").is_none());
        assert_eq!(
            config.extra_args,
            vec![
                "--settings".to_owned(),
                r#"{"workflowSizeGuideline":"medium"}"#.to_owned()
            ]
        );
        let preset = config.init.preset_context.unwrap();
        assert!(preset.contains("Stay on Claude models"));
        assert!(preset.contains("team_* tools"));
    }

    #[test]
    fn claude_keeps_user_supplied_env_and_settings() {
        let mut config = SessionConfig {
            spawn_env: vec![aionui_common::EnvVar {
                name: "CLAUDE_CODE_SUBAGENT_MODEL".into(),
                value: "opus".into(),
            }],
            extra_args: vec!["--settings".into(), "/tmp/mine.json".into()],
            ..Default::default()
        };
        apply_claude(&mut config);
        assert_eq!(env(&config, "CLAUDE_CODE_SUBAGENT_MODEL").as_deref(), Some("opus"));
        assert_eq!(
            config.extra_args,
            vec!["--settings".to_owned(), "/tmp/mine.json".to_owned()]
        );
    }

    #[test]
    fn claude_appends_rules_after_existing_preset_once() {
        let mut config = SessionConfig::default();
        config.init.preset_context = Some("[Assistant Rules]\nBe concise.\n".into());
        apply_claude(&mut config);
        apply_claude(&mut config);
        let preset = config.init.preset_context.unwrap();
        assert!(preset.starts_with("[Assistant Rules]\nBe concise.\n\n[Uriel subagent routing policy]"));
        assert_eq!(preset.matches("[Uriel subagent routing policy]").count(), 1);
    }

    #[test]
    fn codex_sets_default_model_and_concurrency() {
        let mut config = SessionConfig::default();
        apply_codex(&mut config);
        assert_eq!(
            config.extra_args,
            vec![
                "-c".to_owned(),
                r#"agents.default_subagent_model="gpt-5.6-terra""#.to_owned(),
                "-c".to_owned(),
                "agents.max_concurrent_threads_per_session=4".to_owned(),
            ]
        );
        let preset = config.init.preset_context.unwrap();
        assert!(preset.contains("Stay on Codex models"));
        assert!(!preset.contains("Sonnet"));
        assert!(config.spawn_env.is_empty());
    }

    #[test]
    fn codex_keeps_caller_override() {
        let mut config = SessionConfig {
            extra_args: vec!["-c".into(), "agents.default_subagent_model=\"gpt-6-astra\"".into()],
            ..Default::default()
        };
        apply_codex(&mut config);
        assert_eq!(
            config
                .extra_args
                .iter()
                .filter(|arg| arg.starts_with("agents.default_subagent_model="))
                .count(),
            1
        );
        assert!(config.extra_args.iter().any(|arg| arg.ends_with("\"gpt-6-astra\"")));
    }

    #[test]
    fn ephemeral_sessions_are_untouched() {
        let mut claude = SessionConfig {
            ephemeral: true,
            ..Default::default()
        };
        apply_claude(&mut claude);
        assert_eq!(
            claude,
            SessionConfig {
                ephemeral: true,
                ..Default::default()
            }
        );
        let mut codex = SessionConfig {
            ephemeral: true,
            ..Default::default()
        };
        apply_codex(&mut codex);
        assert_eq!(
            codex,
            SessionConfig {
                ephemeral: true,
                ..Default::default()
            }
        );
    }
}
