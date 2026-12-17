use serde_json::json;

use super::*;

fn row(kind: &str, status: &str, content: Value) -> ToolMessageRow {
    ToolMessageRow {
        id: "t1".into(),
        r#type: kind.into(),
        content: content.to_string(),
        status: Some(status.into()),
    }
}

#[test]
fn reads_a_claude_bash_call() {
    let call = json!({ "call_id": "t1", "name": "Bash", "status": "completed",
        "args": { "command": "gh pr create --fill" }, "input": { "command": "gh pr create --fill" },
        "output": "https://github.com/octo/demo/pull/12" });
    assert_eq!(
        shell_result(&row("tool_call", "finish", call)),
        Some(ShellResult {
            command: "gh pr create --fill".into(),
            output: "https://github.com/octo/demo/pull/12".into()
        })
    );
}

#[test]
fn reads_a_codex_command_execution_call() {
    let call = json!({ "call_id": "t2", "name": "commandExecution", "status": "completed",
        "input": { "type": "commandExecution", "command": "/bin/zsh -lc 'git push'", "status": "completed" },
        "output": "To github.com:octo/demo.git\n * [new branch]      feat -> feat" });
    let result = shell_result(&row("tool_call", "finish", call)).unwrap();
    assert_eq!(result.command, "/bin/zsh -lc 'git push'");
    assert!(result.output.contains("feat -> feat"));
}

#[test]
fn reads_an_acp_execute_call_from_raw_and_content_text() {
    let call = json!({ "session_id": "s", "update": { "tool_call_id": "t3", "status": "completed", "kind": "execute",
        "raw_input": { "command": "gh pr view 5 --json url" },
        "raw_output": { "stdout": "{\"url\":\"https://github.com/octo/demo/pull/5\"}" },
        "content": [{ "type": "content", "content": { "type": "text", "text": "ok" } }] } });
    let result = shell_result(&row("acp_tool_call", "finish", call)).unwrap();
    assert_eq!(result.command, "gh pr view 5 --json url");
    assert!(result.output.contains("pull/5") && result.output.ends_with("ok"));
}

#[test]
fn ignores_running_failed_and_non_shell_calls() {
    let bash = json!({ "name": "Bash", "status": "completed", "input": { "command": "git push" }, "output": "" });
    assert_eq!(shell_result(&row("tool_call", "work", bash.clone())), None);
    assert_eq!(shell_result(&row("tool_call", "error", bash)), None);
    let canceled = json!({ "name": "Bash", "status": "canceled", "input": { "command": "git push" }, "output": "" });
    assert_eq!(shell_result(&row("tool_call", "finish", canceled)), None);
    let read = json!({ "name": "Read", "status": "completed", "input": { "command": "git push" }, "output": "x" });
    assert_eq!(shell_result(&row("tool_call", "finish", read)), None);
    let edit = json!({ "update": { "status": "completed", "kind": "edit", "raw_input": { "command": "git push" } } });
    assert_eq!(shell_result(&row("acp_tool_call", "finish", edit)), None);
    assert_eq!(shell_result(&row("tool_call", "finish", json!("not an object"))), None);
}
