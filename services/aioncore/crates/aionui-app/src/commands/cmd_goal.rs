//! `aioncore goal` — the agent-facing CLI for THIS conversation's goal.
//!
//! The model-facing half of Goals (D20), ported from DeepSeek Harness
//! `packages/goal/tool-goal/src/index.ts` (https://github.com/deepseek-ai/deepseek-harness,
//! commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.
//!
//! Shaped like `cmd_session.rs`: stdin is a JSON object, the runtime token env
//! vars authenticate the call, and the host (`/api/runtime/goal/*`) enforces
//! the authority rules. This file only validates the shape of stdin and maps
//! the subcommand onto a route.

use std::io::{self, Read};
use std::process::ExitCode;

use aionui_api_types::{SessionToolErrorCode, SessionToolErrorPayload};
use serde_json::{Map, Value, json};

use crate::cli::{GoalArgs, GoalCommand};
use crate::commands::cmd_session::{print_failure, runtime_env, runtime_error, unknown_command};

pub(crate) async fn run_goal(args: GoalArgs) -> ExitCode {
    match run_goal_inner(args).await {
        Ok(()) => ExitCode::SUCCESS,
        Err(code) => code,
    }
}

async fn run_goal_inner(args: GoalArgs) -> Result<(), ExitCode> {
    let (name, command) = match args.command {
        GoalCommand::Capabilities => return print_capabilities(),
        GoalCommand::Get => ("get", "goal get"),
        GoalCommand::Create => ("create", "goal create"),
        GoalCommand::Update => ("update", "goal update"),
        GoalCommand::Complete => ("complete", "goal complete"),
        GoalCommand::Block => ("block", "goal block"),
        GoalCommand::Unknown(path) => return Err(unknown_command("goal", path, "unknown goal command")),
    };
    let env = runtime_env(command)?;
    let stdin = read_stdin(command)?;
    let (route, body) = build_request(name, stdin).map_err(|message| {
        print_failure(
            command,
            "GOAL_CLI_SCHEMA_VALIDATION_FAILED",
            SessionToolErrorPayload::new(SessionToolErrorCode::SchemaValidationFailed, message),
        )
    })?;
    let url = format!("{}/api/runtime/goal/{route}", env.base_url.trim_end_matches('/'));
    let response = reqwest::Client::new()
        .post(url)
        .headers(env.headers(command)?)
        .json(&body)
        .send()
        .await
        .map_err(|error| runtime_error(command, "GOAL_CLI_HTTP_BRIDGE_FAILED", error.to_string()))?;
    let status = response.status();
    let text = response
        .text()
        .await
        .map_err(|error| runtime_error(command, "GOAL_CLI_HTTP_RESPONSE_FAILED", error.to_string()))?;
    println!("{text}");
    if !status.is_success() {
        eprintln!("GOAL_CLI_HTTP_STATUS_ERROR command={command} status={status}");
        return Err(ExitCode::from(3));
    }
    // The host answers 200 with `ok: false` and a code for a refused call; the
    // exit code must say so too, or an agent that checks only `$?` would treat
    // a refused `complete` as done.
    if serde_json::from_str::<Value>(&text).is_ok_and(|v| v["ok"] == Value::Bool(false)) {
        return Err(ExitCode::from(3));
    }
    Ok(())
}

/// Static contract; reads no conversation data, so it needs no runtime env.
fn print_capabilities() -> Result<(), ExitCode> {
    let contract = json!({
        "contract": "agent-facing-goal-cli",
        "commands": [
            { "command": "goal get", "stdin": {} },
            { "command": "goal create", "stdin": { "objective": "string (required)", "maxGoalRounds": "integer (optional)" }, "when": "only if the user asked for a goal" },
            { "command": "goal update", "stdin": { "goalId": "string", "revision": "integer", "action": "edit | pause | complete | blocked", "objective": "string (edit)", "maxGoalRounds": "integer (edit)", "blockedReason": "string (blocked)" }, "when": "edit and pause only if the user asked" },
            { "command": "goal complete", "stdin": { "goalId": "string", "revision": "integer" }, "when": "only when the whole objective is verifiably achieved" },
            { "command": "goal block", "stdin": { "goalId": "string", "revision": "integer", "blockedReason": "string" }, "when": "only after the same blocker persisted for at least 3 consecutive rounds" }
        ],
        "errors": ["GOAL_TOOL_AUTHORITY_REQUIRED", "GOAL_TOOL_DRIVER_REQUIRED", "GOAL_TOOL_BLOCK_THRESHOLD", "GOAL_TOOL_INVALID_UPDATE", "GOAL_STALE_REVISION", "GOAL_NOT_FOUND", "GOAL_INVALID_TRANSITION"]
    });
    crate::commands::cmd_session::print_json(&contract)
}

fn read_stdin(command: &str) -> Result<Value, ExitCode> {
    let mut input = String::new();
    io::stdin().read_to_string(&mut input).map_err(|error| {
        print_failure(
            command,
            "GOAL_CLI_STDIN_READ_FAILED",
            SessionToolErrorPayload::new(SessionToolErrorCode::SchemaValidationFailed, error.to_string()),
        )
    })?;
    if input.trim().is_empty() {
        return Ok(json!({}));
    }
    serde_json::from_str(&input).map_err(|error| {
        print_failure(
            command,
            "GOAL_CLI_STDIN_JSON_INVALID",
            SessionToolErrorPayload::new(SessionToolErrorCode::SchemaValidationFailed, error.to_string()),
        )
    })
}

/// Fields each subcommand accepts on stdin, and the ones it requires.
fn contract(name: &str) -> (&'static [&'static str], &'static [&'static str]) {
    match name {
        "get" => (&[], &[]),
        "create" => (&["objective", "maxGoalRounds"], &["objective"]),
        "update" => (
            &[
                "goalId",
                "revision",
                "action",
                "objective",
                "maxGoalRounds",
                "blockedReason",
            ],
            &["goalId", "revision", "action"],
        ),
        "complete" => (&["goalId", "revision"], &["goalId", "revision"]),
        "block" => (
            &["goalId", "revision", "blockedReason"],
            &["goalId", "revision", "blockedReason"],
        ),
        _ => (&[], &[]),
    }
}

/// Validate stdin for a subcommand and produce the route and JSON body.
/// `complete` and `block` are shortcuts for `update` with a fixed action.
fn build_request(name: &str, stdin: Value) -> Result<(&'static str, Value), String> {
    let object: &Map<String, Value> = stdin.as_object().ok_or("stdin JSON must be an object")?;
    let (allowed, required) = contract(name);
    for key in object.keys() {
        if !allowed.contains(&key.as_str()) {
            return Err(format!("unknown stdin field: {key}"));
        }
    }
    for key in required {
        if !object.contains_key(*key) {
            return Err(format!("missing required stdin field: {key}"));
        }
    }
    let mut body = object.clone();
    let route = match name {
        "get" => "get",
        "create" => "create",
        "update" => "update",
        "complete" => {
            body.insert("action".to_owned(), json!("complete"));
            "update"
        }
        "block" => {
            body.insert("action".to_owned(), json!("blocked"));
            "update"
        }
        other => return Err(format!("unknown goal command: {other}")),
    };
    Ok((route, Value::Object(body)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn capabilities_lists_every_wired_command() {
        let text = include_str!("cmd_goal.rs");
        for sub in ["goal get", "goal create", "goal update", "goal complete", "goal block"] {
            assert!(text.contains(&format!("\"command\": \"{sub}\"")), "{sub}");
        }
    }

    #[test]
    fn get_takes_no_fields() {
        assert_eq!(build_request("get", json!({})).unwrap(), ("get", json!({})));
        assert!(
            build_request("get", json!({ "x": 1 }))
                .unwrap_err()
                .contains("unknown stdin field: x")
        );
    }

    #[test]
    fn create_requires_an_objective_and_accepts_a_cap() {
        let (route, body) = build_request("create", json!({ "objective": "ship", "maxGoalRounds": 5 })).unwrap();
        assert_eq!(
            (route, body["objective"].as_str(), body["maxGoalRounds"].as_u64()),
            ("create", Some("ship"), Some(5))
        );
        assert!(
            build_request("create", json!({}))
                .unwrap_err()
                .contains("missing required stdin field: objective")
        );
    }

    #[test]
    fn complete_and_block_become_update_with_a_fixed_action() {
        let (route, body) = build_request("complete", json!({ "goalId": "g1", "revision": 3 })).unwrap();
        assert_eq!(route, "update");
        assert_eq!(body, json!({ "goalId": "g1", "revision": 3, "action": "complete" }));
        let (route, body) = build_request(
            "block",
            json!({ "goalId": "g1", "revision": 3, "blockedReason": "no key" }),
        )
        .unwrap();
        assert_eq!(route, "update");
        assert_eq!(body["action"], "blocked");
        assert_eq!(body["blockedReason"], "no key");
    }

    #[test]
    fn block_needs_a_reason_and_complete_cannot_smuggle_an_action() {
        assert!(
            build_request("block", json!({ "goalId": "g1", "revision": 3 }))
                .unwrap_err()
                .contains("blockedReason")
        );
        // The fixed action cannot be overridden from stdin.
        assert!(
            build_request("complete", json!({ "goalId": "g1", "revision": 3, "action": "edit" }))
                .unwrap_err()
                .contains("unknown stdin field: action")
        );
    }

    #[test]
    fn update_passes_the_action_and_edit_fields_through() {
        let (route, body) = build_request(
            "update",
            json!({ "goalId": "g1", "revision": 2, "action": "edit", "objective": "new" }),
        )
        .unwrap();
        assert_eq!(
            (route, body["action"].as_str(), body["objective"].as_str()),
            ("update", Some("edit"), Some("new"))
        );
        assert!(build_request("update", json!({ "goalId": "g1", "revision": 2 })).is_err());
    }

    #[test]
    fn non_object_stdin_is_rejected() {
        assert_eq!(
            build_request("create", json!(["x"])).unwrap_err(),
            "stdin JSON must be an object"
        );
    }
}
