//! Reader tests, modelled on the cases in t3code `usageTranscriptReader.test.ts` and
//! `usageTranscriptStreaming.test.ts` (MIT, © 2026 T3 Tools Inc., commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`) that apply to a whole-file line reader.

use std::fs;
use std::io::Cursor;

use serde_json::json;
use tempfile::tempdir;

use super::*;

fn claude_line(id: &str, output: u64) -> String {
    json!({"type": "assistant", "timestamp": "2026-08-01T05:17:49.919Z", "sessionId": "s", "requestId": "r",
        "message": {"id": id, "model": "claude-x", "usage": {"output_tokens": output}}})
    .to_string()
}

#[test]
fn lists_only_recent_jsonl_files_in_name_order() {
    let dir = tempdir().unwrap();
    fs::create_dir_all(dir.path().join("proj-b")).unwrap();
    fs::create_dir_all(dir.path().join("proj-a")).unwrap();
    fs::write(dir.path().join("proj-b/two.jsonl"), "{}").unwrap();
    fs::write(dir.path().join("proj-a/one.jsonl"), "{}").unwrap();
    fs::write(dir.path().join("proj-a/notes.txt"), "x").unwrap();

    let listed = list_transcript_files(dir.path(), 0);
    let names: Vec<_> = listed
        .files
        .iter()
        .map(|f| f.path.strip_prefix(dir.path()).unwrap().to_string_lossy().into_owned())
        .collect();
    assert_eq!(names, vec!["proj-a/one.jsonl", "proj-b/two.jsonl"]);
    assert_eq!(listed.failed_paths, 0);

    let future = list_transcript_files(dir.path(), i64::MAX);
    assert!(future.files.is_empty());
}

#[test]
fn a_missing_root_counts_as_a_failed_path_not_a_panic() {
    let dir = tempdir().unwrap();
    let listed = list_transcript_files(&dir.path().join("absent"), 0);
    assert!(listed.files.is_empty());
    assert_eq!(listed.failed_paths, 1);
}

#[test]
fn reads_claude_records_skipping_lines_without_usage_and_garbage() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("a.jsonl");
    let body = [
        json!({"type": "user", "message": {"content": "hi"}}).to_string(),
        "not json but \"usage\"".to_string(),
        claude_line("m1", 5),
        String::new(),
        claude_line("m2", 7),
    ]
    .join("\r\n");
    fs::write(&path, body).unwrap();
    let parsed = read_transcript_records(&path, TranscriptFormat::Claude).unwrap();
    let outputs: Vec<u64> = parsed.records.iter().map(|r| r.totals.output_tokens).collect();
    assert_eq!(outputs, vec![5, 7]);
}

#[test]
fn an_unterminated_final_line_is_still_parsed() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("a.jsonl");
    fs::write(&path, format!("{}\n{}", claude_line("m1", 1), claude_line("m2", 2))).unwrap();
    assert_eq!(
        read_transcript_records(&path, TranscriptFormat::Claude)
            .unwrap()
            .records
            .len(),
        2
    );
}

#[test]
fn reads_a_very_long_line_that_carries_usage() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("big.jsonl");
    let padding = "x".repeat(10 * 1024 * 1024);
    let big = json!({"type": "assistant", "timestamp": "2026-08-01T05:17:49.919Z", "pad": padding,
        "message": {"id": "big", "model": "claude-x", "usage": {"output_tokens": 9}}})
    .to_string();
    fs::write(&path, format!("{big}\n{}\n", claude_line("after", 3))).unwrap();
    let parsed = read_transcript_records(&path, TranscriptFormat::Claude).unwrap();
    assert_eq!(parsed.records.len(), 2);
    assert_eq!(parsed.records[0].totals.output_tokens, 9);
}

#[test]
fn reads_codex_rollouts_with_state_across_lines_and_reports_malformed_records() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("rollout.jsonl");
    let usage = json!({"input_tokens": 100, "cached_input_tokens": 0, "cache_write_input_tokens": 0,
        "output_tokens": 20, "reasoning_output_tokens": 0, "total_tokens": 120});
    let lines = [
        json!({"type": "session_meta", "timestamp": "2026-08-01T05:17:41.289Z", "payload": {"id": "sess"}}),
        json!({"type": "turn_context", "payload": {"model": "gpt-6"}}),
        json!({"type": "event_msg", "timestamp": "2026-08-01T05:17:49.919Z", "payload": {"type": "token_count",
            "info": {"last_token_usage": usage, "total_token_usage": usage}}}),
        // total != input + output: malformed.
        json!({"type": "event_msg", "timestamp": "2026-08-01T05:18:49.919Z", "payload": {"type": "token_count",
            "info": {"last_token_usage": {"input_tokens": 1, "output_tokens": 1, "total_tokens": 9}}}}),
    ]
    .map(|v| v.to_string())
    .join("\n");
    fs::write(&path, lines).unwrap();
    let parsed = read_transcript_records(&path, TranscriptFormat::Codex).unwrap();
    assert_eq!(parsed.records.len(), 1);
    assert_eq!(parsed.records[0].session_id, "sess");
    assert_eq!(parsed.records[0].model, "gpt-6");
    assert_eq!(parsed.malformed_records, 1);
}

#[test]
fn an_unreadable_file_returns_none_instead_of_an_empty_result() {
    let dir = tempdir().unwrap();
    assert!(read_transcript_records(&dir.path().join("missing.jsonl"), TranscriptFormat::Claude).is_none());
}

#[test]
fn reads_lines_across_small_buffer_boundaries() {
    let mut reader = BufReader::with_capacity(8, Cursor::new(b"abcdefghijklmnop\nshort\n".to_vec()));
    let mut line = Vec::new();
    assert!(matches!(
        read_line_capped(&mut reader, &mut line).unwrap(),
        LineRead::Line
    ));
    assert_eq!(trim_line_end(&line), b"abcdefghijklmnop");
    line.clear();
    assert!(matches!(
        read_line_capped(&mut reader, &mut line).unwrap(),
        LineRead::Line
    ));
    assert_eq!(trim_line_end(&line), b"short");
    line.clear();
    assert!(matches!(
        read_line_capped(&mut reader, &mut line).unwrap(),
        LineRead::Eof
    ));
}
