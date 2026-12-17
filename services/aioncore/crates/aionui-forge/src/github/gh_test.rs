//! Ported from DeepSeek Harness `packages/experimental/forge-github/tests/gh.spec.ts`
//! (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159), using a
//! stand-in executable instead of mocking the process library.

use std::os::unix::fs::PermissionsExt;

use super::*;

fn script(dir: &tempfile::TempDir, body: &str) -> String {
    let path = dir.path().join("gh");
    std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    path.to_string_lossy().into_owned()
}

fn runner(command: String, timeout_ms: u64, max: usize) -> CliGhRunner {
    CliGhRunner::new(GhConfig {
        command,
        timeout: Duration::from_millis(timeout_ms),
        max_output_bytes: max,
    })
}

#[tokio::test]
async fn returns_exit_code_and_trimmed_streams() {
    let dir = tempfile::tempdir().unwrap();
    let gh = runner(script(&dir, "echo out; echo err >&2; exit 3"), 5000, 1024);
    let output = gh.run(&["pr".into()], None).await.unwrap();
    assert_eq!(
        output,
        GhOutput {
            exit_code: 3,
            stdout: "out".into(),
            stderr: "err".into()
        }
    );
}

#[tokio::test]
async fn passes_arguments_literally_and_disables_prompts() {
    let dir = tempfile::tempdir().unwrap();
    let gh = runner(
        script(&dir, "printf '%s|' \"$@\"; echo; echo \"$GH_PROMPT_DISABLED$NO_COLOR\""),
        5000,
        4096,
    );
    let output = gh
        .run(&["a b".into(), "$HOME".into(), "--x=;rm".into()], None)
        .await
        .unwrap();
    assert_eq!(output.stdout, "a b|$HOME|--x=;rm|\n11");
}

#[tokio::test]
async fn secret_looking_variables_do_not_reach_gh_but_its_own_tokens_do() {
    // SAFETY: this test process is the only writer of these names.
    unsafe {
        std::env::set_var("D23_TEST_API_KEY", "leak");
        std::env::set_var("GH_TOKEN", "gh-own");
    }
    let dir = tempfile::tempdir().unwrap();
    let gh = runner(script(&dir, "echo \"[$D23_TEST_API_KEY][$GH_TOKEN]\""), 5000, 1024);
    let output = gh.run(&[], None).await.unwrap();
    assert_eq!(output.stdout, "[][gh-own]");
}

#[tokio::test]
async fn reports_an_unstartable_executable() {
    let gh = runner("/nonexistent/gh-for-d23".into(), 1000, 1024);
    let error = gh.run(&["pr".into()], None).await.unwrap_err();
    assert!(matches!(error, GhError::Unavailable(message) if message.starts_with("gh could not start")));
}

#[tokio::test]
async fn kills_a_run_past_its_deadline() {
    let dir = tempfile::tempdir().unwrap();
    let gh = runner(script(&dir, "sleep 5"), 100, 1024);
    let error = gh.run(&["api".into()], None).await.unwrap_err();
    assert_eq!(error, GhError::Timeout("gh api timed out after 100ms".into()));
}

#[tokio::test]
async fn refuses_output_over_the_limit() {
    let dir = tempfile::tempdir().unwrap();
    let gh = runner(script(&dir, "head -c 5000 /dev/zero | tr '\\0' x"), 5000, 100);
    let error = gh.run(&["api".into()], None).await.unwrap_err();
    assert_eq!(
        error,
        GhError::OutputLimit("gh api output exceeds maxOutputBytes".into())
    );
}
