//! Cases adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/session-query/session-log-export/tests/markdown.host.spec.ts` and
//! `archive.host.spec.ts`. The inputs are Uriel's stored rows instead of
//! DeepSeek's session events; the expected Markdown is DeepSeek's.

use std::io::Read;

use aionui_db::models::MessageRow;
use serde_json::json;

use super::archive::{self, Member, Transcript};
use super::convert::{split_files_marker, turns_from_rows};
use super::markdown::{Attachment, Segment, ToolEntry, ToolResult, Turn, fenced, format_markdown};

fn row(n: i64, kind: &str, position: Option<&str>, content: serde_json::Value) -> MessageRow {
    MessageRow {
        id: format!("m{n}"),
        conversation_id: "c1".into(),
        msg_id: Some(format!("s{n}")),
        r#type: kind.into(),
        content: content.to_string(),
        position: position.map(str::to_owned),
        status: Some("finish".into()),
        hidden: false,
        created_at: n,
        backend_turn_id: None,
    }
}

fn user(n: i64, text: &str) -> MessageRow {
    row(n, "text", Some("right"), json!({ "content": text }))
}

fn assistant(n: i64, text: &str) -> MessageRow {
    row(n, "text", Some("left"), json!({ "content": text }))
}

fn tool(n: i64, name: &str, args: serde_json::Value, output: Option<&str>) -> MessageRow {
    let mut content = json!({ "call_id": format!("call-{n}"), "name": name, "args": args });
    if let Some(output) = output {
        content["output"] = json!(output);
        content["status"] = json!("completed");
    }
    row(n, "tool_call", Some("left"), content)
}

fn render(title: &str, rows: &[MessageRow]) -> String {
    format_markdown(title, &turns_from_rows(rows))
}

fn lines(parts: &[&str]) -> String {
    parts.join("\n")
}

#[test]
fn normalizes_blank_titles_and_title_newlines_and_exports_only_the_heading_for_a_blank_conversation() {
    assert_eq!(render("  ", &[]), "# Untitled conversation\n");
    assert_eq!(
        render("Line one\r\nline two\nthree", &[]),
        "# Line one line two three\n"
    );
}

#[test]
fn renders_a_turn_with_a_collapsible_commentary_and_tool_section_before_the_final_reply() {
    let markdown = render(
        "Turn layout",
        &[
            user(1, "Please inspect"),
            assistant(2, "I will inspect."),
            tool(3, "bash", json!({ "command": "echo hi" }), Some("hi\n")),
            assistant(4, "Done."),
        ],
    );
    assert_eq!(
        markdown,
        lines(&[
            "# Turn layout",
            "",
            "> Please inspect",
            "",
            "<details><summary>2 previous messages</summary>",
            "",
            "**Assistant**",
            "",
            "I will inspect.",
            "",
            "**Tool: `bash`**",
            "",
            "```json",
            "{",
            "  \"command\": \"echo hi\"",
            "}",
            "```",
            "",
            "**Result**",
            "",
            "```",
            "hi",
            "```",
            "",
            "</details>",
            "",
            "Done.",
            "",
        ])
    );
}

#[test]
fn keeps_a_mid_turn_steering_message_after_the_activity_that_preceded_it() {
    let markdown = render(
        "Steering order",
        &[
            user(1, "Start the task"),
            assistant(2, "Working."),
            tool(3, "bash", json!({ "command": "sleep 1" }), Some("ok")),
            user(4, "Actually, stop"),
            assistant(5, "Stopped."),
        ],
    );
    let quote_start = markdown.find("> Start the task").unwrap();
    let details = markdown.find("<details>").unwrap();
    let steer = markdown.find("> Actually, stop").unwrap();
    let end = markdown.find("Stopped.").unwrap();
    assert!(quote_start < details && details < steer && steer < end, "{markdown}");
    assert_eq!(markdown.matches("<details>").count(), 1, "one turn, one section");
}

#[test]
fn starts_a_new_turn_for_a_user_message_after_a_final_reply() {
    let turns = turns_from_rows(&[user(1, "one"), assistant(2, "A"), user(3, "two"), assistant(4, "B")]);
    assert_eq!(turns.len(), 2);
    assert_eq!(
        render(
            "T",
            &[user(1, "one"), assistant(2, "A"), user(3, "two"), assistant(4, "B")]
        ),
        "# T\n\n> one\n\nA\n\n> two\n\nB\n"
    );
}

#[test]
fn preserves_authored_details_and_code_fences_in_the_final_reply() {
    let reply =
        "Use <details> wisely:\n\n<details><summary>x</summary>\nbody\n</details>\n\n```rust\nfn main() {}\n```";
    let markdown = render("T", &[user(1, "hi"), assistant(2, reply)]);
    assert!(markdown.ends_with(&format!("{reply}\n")), "{markdown}");
}

#[test]
fn emits_no_empty_assistant_section_and_exactly_one_trailing_newline() {
    let markdown = render("T", &[user(1, "hi"), assistant(2, "  \n\n  ")]);
    assert_eq!(markdown, "# T\n\n> hi\n");
    let markdown = render("T", &[user(1, "hi"), assistant(2, "Hello\n\n\n")]);
    assert_eq!(markdown, "# T\n\n> hi\n\nHello\n");
}

#[test]
fn preserves_four_space_and_tab_indentation_in_final_and_commentary_prose() {
    let markdown = render(
        "T",
        &[
            user(1, "q"),
            assistant(2, "\n    indented commentary\n\tTabbed\n"),
            tool(3, "ls", json!({}), Some("x")),
            assistant(4, "    code-like final\nplain"),
        ],
    );
    assert!(
        markdown.contains("**Assistant**\n\n    indented commentary\n\tTabbed\n\n**Tool: `ls`**"),
        "{markdown}"
    );
    assert!(markdown.ends_with("\n\n    code-like final\nplain\n"), "{markdown}");
}

#[test]
fn closes_unfinished_commentary_fences_before_the_generated_details_closer() {
    let markdown = render(
        "T",
        &[
            user(1, "q"),
            assistant(2, "Look:\n```sh\necho hi"),
            tool(3, "bash", json!({ "c": 1 }), Some("ok")),
            assistant(4, "Done"),
        ],
    );
    assert!(
        markdown.contains("```sh\necho hi\n```\n\n**Tool: `bash`**"),
        "{markdown}"
    );
    let markdown = render("T", &[user(1, "q"), assistant(2, "~~~~text\nopen")]);
    assert!(markdown.ends_with("~~~~text\nopen\n~~~~\n"), "{markdown}");
}

#[test]
fn does_not_treat_an_invalid_backtick_info_string_as_an_open_fence() {
    let markdown = render("T", &[user(1, "q"), assistant(2, "```not `a` fence\nplain text")]);
    assert!(markdown.ends_with("```not `a` fence\nplain text\n"), "{markdown}");
}

#[test]
fn closes_an_unfinished_final_fence_before_the_next_turn() {
    let markdown = render(
        "T",
        &[
            user(1, "q"),
            assistant(2, "```\nfinal"),
            user(3, "next"),
            assistant(4, "ok"),
        ],
    );
    assert!(markdown.contains("```\nfinal\n```\n\n> next"), "{markdown}");
}

#[test]
fn strips_blank_edge_lines_without_removing_indented_code_blank_lines() {
    let markdown = render("T", &[user(1, "q"), assistant(2, "\n\n    a\n\n    b\n\n\n")]);
    assert!(markdown.ends_with("\n\n    a\n\n    b\n"), "{markdown}");
}

#[test]
fn escapes_wrapper_tags_outside_fences_and_grows_fences_past_tool_backtick_runs() {
    let markdown = render(
        "T",
        &[
            user(1, "q"),
            assistant(2, "Close it </details> and <SUMMARY x> too\n```html\n</details>\n```"),
            tool(3, "ba<details>sh", json!({ "k": "v" }), Some("out ```` four ticks\n")),
            assistant(4, "done"),
        ],
    );
    assert!(
        markdown.contains("Close it &lt;/details> and &lt;SUMMARY x> too"),
        "{markdown}"
    );
    assert!(
        markdown.contains("```html\n</details>\n```"),
        "code keeps its exact text"
    );
    assert!(markdown.contains("**Tool: `ba&lt;details>sh`**"), "{markdown}");
    assert!(
        markdown.contains("`````\nout ```` four ticks\n`````"),
        "fence outgrows the run: {markdown}"
    );
    assert_eq!(fenced("a ``` b", "", true), "````\na ``` b\n````");
}

#[test]
fn labels_attachments_and_omits_reasoning_status_and_runtime_rows() {
    let rows = [
        user(1, "see this\n[[AION_FILES]]\n/work/shot.png\n/work/notes.txt"),
        row(2, "thinking", Some("left"), json!({ "content": "secret reasoning" })),
        row(
            3,
            "agent_status",
            Some("center"),
            json!({ "backend": "claude", "status": "connected" }),
        ),
        row(4, "tips", Some("center"), json!({ "content": "a tip", "type": "info" })),
        row(5, "plan", Some("left"), json!({ "update": { "entries": [] } })),
        assistant(6, "Got both."),
    ];
    let markdown = render("T", &rows);
    assert_eq!(
        markdown,
        "# T\n\n> see this\n>\n> [Image: shot.png]\n>\n> [File: notes.txt]\n\nGot both.\n"
    );
    assert!(!markdown.contains("secret reasoning") && !markdown.contains("a tip"));
}

#[test]
fn skips_hidden_rows() {
    let mut hidden = assistant(2, "hidden reply");
    hidden.hidden = true;
    assert_eq!(render("T", &[user(1, "q"), hidden]), "# T\n\n> q\n");
}

#[test]
fn renders_tool_only_and_incomplete_turns_predictably() {
    let markdown = render("T", &[tool(1, "bash", json!({ "command": "x" }), None)]);
    assert_eq!(
        markdown,
        lines(&[
            "# T",
            "",
            "<details><summary>1 previous message</summary>",
            "",
            "**Tool: `bash`**",
            "",
            "```json",
            "{",
            "  \"command\": \"x\"",
            "}",
            "```",
            "",
            "**Result**",
            "",
            "(no result recorded)",
            "",
            "</details>",
            "",
        ])
    );
}

#[test]
fn renders_errors_empty_outputs_and_missing_arguments() {
    let mut errored = tool(1, "bash", json!({}), None);
    errored.content = json!({ "name": "bash", "args": {}, "error": "boom", "output": "partial" }).to_string();
    let empty = tool(2, "noop", json!({}), Some(""));
    let markdown = render("T", &[user(0, "q"), errored, empty, assistant(3, "ok")]);
    assert!(
        markdown
            .contains("**Tool: `bash`**\n\n(no arguments)\n\n**Result (error)**\n\nError: boom\n\n```\npartial\n```"),
        "{markdown}"
    );
    assert!(
        markdown.contains("**Tool: `noop`**\n\n(no arguments)\n\n**Result**\n\n(no output)"),
        "{markdown}"
    );
}

#[test]
fn renders_user_and_assistant_only_conversations_and_malformed_content() {
    assert_eq!(render("T", &[user(1, "only me")]), "# T\n\n> only me\n");
    assert_eq!(render("T", &[assistant(1, "only it")]), "# T\n\nonly it\n");
    let mut bad = assistant(1, "x");
    bad.content = "not json".into();
    let mut no_content = assistant(2, "y");
    no_content.content = json!({ "other": 1 }).to_string();
    assert_eq!(render("T", &[bad, no_content]), "# T\n");
}

#[test]
fn quotes_blank_lines_and_normalizes_carriage_returns() {
    assert_eq!(render("T", &[user(1, "a\r\n\r\nb\r\n\r\n")]), "# T\n\n> a\n>\n> b\n");
}

#[test]
fn renders_an_orphan_tool_group_and_acp_tool_calls() {
    let group = row(
        1,
        "tool_group",
        Some("left"),
        json!([
            { "call_id": "a", "name": "Edit", "description": "edit src/a.rs", "status": "Success",
              "result_display": { "file_name": "src/a.rs", "file_diff": "-old\n+new" } },
            { "call_id": "b", "name": "Shell", "description": "{\"cmd\":\"ls\"}", "status": "Error", "result_display": "nope" },
            { "call_id": "c", "name": "Wait", "description": "", "status": "Executing" },
        ]),
    );
    let acp = row(
        2,
        "acp_tool_call",
        Some("left"),
        json!({ "session_id": "s", "update": { "sessionUpdate": "tool_call", "tool_call_id": "t", "status": "completed",
            "title": "Read file", "kind": "read", "rawInput": { "path": "a" },
            "content": [{ "type": "content", "content": { "type": "text", "text": "hello" } }] } }),
    );
    let markdown = render("T", &[group, acp]);
    assert!(
        markdown.contains(
            "**Tool: `Edit`**\n\n```text\nedit src/a.rs\n```\n\n**Result**\n\n```\nsrc/a.rs\n-old\n+new\n```"
        ),
        "{markdown}"
    );
    assert!(
        markdown.contains(
            "**Tool: `Shell`**\n\n```json\n{\n  \"cmd\": \"ls\"\n}\n```\n\n**Result (error)**\n\n```\nnope\n```"
        ),
        "{markdown}"
    );
    assert!(
        markdown.contains("**Tool: `Wait`**\n\n(no arguments)\n\n**Result**\n\n(no result recorded)"),
        "{markdown}"
    );
    assert!(
        markdown.contains(
            "**Tool: `Read file`**\n\n```json\n{\n  \"path\": \"a\"\n}\n```\n\n**Result**\n\n```\nhello\n```"
        ),
        "{markdown}"
    );
}

#[test]
fn splits_the_files_marker_only_when_every_line_is_a_path() {
    let (text, files) = split_files_marker("hello\n[[AION_FILES]]\n/a/b.png\n./c/d.txt");
    assert_eq!(text, "hello");
    assert_eq!(
        files.iter().map(|f| f.name.as_str()).collect::<Vec<_>>(),
        ["b.png", "d.txt"]
    );
    assert!(files[0].is_image && !files[1].is_image);
    // A prose line abandons the parse, so nothing is eaten.
    let mixed = "see [[AION_FILES]] block\n[[AION_FILES]]\nthis is not a path at all";
    assert_eq!(split_files_marker(mixed), (mixed.to_owned(), Vec::new()));
    // Content after a following marker block survives.
    let (text, files) = split_files_marker("hi\n[[AION_FILES]]\n/a/b.txt\n[[AION_SESSIONS]]\nS");
    assert_eq!(text, "hi\n[[AION_SESSIONS]]\nS");
    assert_eq!(files.len(), 1);
    // URLs are not local files.
    let url = "hi\n[[AION_FILES]]\nhttps://example.com/a.png";
    assert_eq!(split_files_marker(url), (url.to_owned(), Vec::new()));
}

// ── archive ─────────────────────────────────────────────────────────

fn read_zip(bytes: &[u8]) -> Vec<(String, Vec<u8>)> {
    let mut archive = zip::ZipArchive::new(std::io::Cursor::new(bytes)).unwrap();
    (0..archive.len())
        .map(|i| {
            let mut file = archive.by_index(i).unwrap();
            let mut data = Vec::new();
            file.read_to_end(&mut data).unwrap();
            (file.name().expect("valid entry name").into_owned(), data)
        })
        .collect()
}

fn turn_with_attachment(path: &str, name: &str) -> Vec<Turn> {
    vec![Turn {
        segments: vec![Segment::User {
            text: "see".into(),
            attachments: vec![Attachment {
                path: path.into(),
                name: name.into(),
                is_image: false,
                bytes: None,
                href: None,
            }],
        }],
    }]
}

#[test]
fn packs_the_markdown_attachments_and_member_transcripts() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    std::fs::write(root.join("notes.txt"), "NOTES").unwrap();
    let mut turns = turn_with_attachment(root.join("notes.txt").to_str().unwrap(), "notes.txt");
    // The same file referenced twice is packed once.
    let duplicate = turns[0].segments[0].clone();
    turns[0].segments.push(duplicate);

    let planned = archive::plan_attachments(&mut turns, std::slice::from_ref(&root));
    assert_eq!(planned.len(), 1);
    assert_eq!(planned[0].0, "attachments/001-notes.txt");

    let member = Member {
        id: "abc-123-def".into(),
        transcript: Transcript {
            title: "Reviewer / Bot".into(),
            turns: vec![Turn {
                segments: vec![Segment::Assistant { text: "LGTM".into() }],
            }],
        },
    };
    let transcript = Transcript {
        title: "Main chat".into(),
        turns,
    };
    let bytes = archive::build_zip(&transcript, &planned, &[member]).unwrap();
    let files = read_zip(&bytes);
    let names: Vec<_> = files.iter().map(|(n, _)| n.as_str()).collect();
    assert_eq!(
        names,
        [
            "conversation.md",
            "attachments/001-notes.txt",
            "members/reviewer-bot-abc123de.md"
        ]
    );
    let markdown = String::from_utf8(files[0].1.clone()).unwrap();
    assert!(markdown.starts_with("# Main chat\n"));
    assert!(
        markdown.contains("[File: notes.txt (5 bytes)](attachments/001-notes.txt)"),
        "{markdown}"
    );
    assert_eq!(files[1].1, b"NOTES");
    assert_eq!(
        String::from_utf8(files[2].1.clone()).unwrap(),
        "# Reviewer / Bot\n\nLGTM\n"
    );
}

#[test]
fn leaves_files_outside_the_allowed_roots_unpacked_and_unlinked() {
    let allowed = tempfile::tempdir().unwrap();
    let elsewhere = tempfile::tempdir().unwrap();
    std::fs::write(elsewhere.path().join("secret.txt"), "S").unwrap();
    let mut turns = turn_with_attachment(elsewhere.path().join("secret.txt").to_str().unwrap(), "secret.txt");
    let planned = archive::plan_attachments(&mut turns, &[allowed.path().canonicalize().unwrap()]);
    assert!(planned.is_empty());
    let Segment::User { attachments, .. } = &turns[0].segments[0] else {
        panic!()
    };
    assert_eq!(attachments[0].href, None);
    assert_eq!(
        attachments[0].bytes, None,
        "an unreadable-by-policy file is not even stat-leaked"
    );

    // Relative paths, missing files and directories are skipped too.
    let root = allowed.path().canonicalize().unwrap();
    std::fs::create_dir(root.join("dir")).unwrap();
    for path in [
        "rel/x.txt",
        root.join("missing").to_str().unwrap(),
        root.join("dir").to_str().unwrap(),
    ] {
        let mut turns = turn_with_attachment(path, "x");
        assert!(
            archive::plan_attachments(&mut turns, std::slice::from_ref(&root)).is_empty(),
            "{path}"
        );
    }
    #[cfg(unix)]
    {
        // A symlink inside the root that points out of it is refused.
        std::os::unix::fs::symlink(elsewhere.path().join("secret.txt"), root.join("link.txt")).unwrap();
        let mut turns = turn_with_attachment(root.join("link.txt").to_str().unwrap(), "link.txt");
        assert!(archive::plan_attachments(&mut turns, std::slice::from_ref(&root)).is_empty());
    }
}

#[test]
fn sanitizes_entry_names_and_deduplicates_them() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    std::fs::write(root.join("a.txt"), "1").unwrap();
    std::fs::write(root.join("b.txt"), "2").unwrap();
    let mut turns = vec![Turn {
        segments: ["a.txt", "b.txt"]
            .iter()
            .map(|file| Segment::User {
                text: String::new(),
                attachments: vec![Attachment {
                    path: root.join(file).to_string_lossy().into_owned(),
                    name: "../../etc/pass wd.txt".into(),
                    is_image: false,
                    bytes: None,
                    href: None,
                }],
            })
            .collect(),
    }];
    let planned = archive::plan_attachments(&mut turns, std::slice::from_ref(&root));
    let names: Vec<_> = planned.iter().map(|(n, _)| n.as_str()).collect();
    assert_eq!(
        names,
        [
            "attachments/001-_.._etc_pass wd.txt",
            "attachments/002-_.._etc_pass wd.txt"
        ]
    );
    assert!(
        names
            .iter()
            .all(|n| !n.trim_start_matches("attachments/").contains('/'))
    );
}

#[test]
fn slugs_are_ascii_bounded_and_never_empty() {
    assert_eq!(archive::slug("Hello, World!"), "hello-world");
    assert_eq!(archive::slug("日本語"), "untitled");
    assert_eq!(archive::slug(&"a".repeat(100)).len(), 40);
    assert_eq!(archive::slug("--x--"), "x");
}

#[test]
fn keeps_tool_entries_typed() {
    let entry = ToolEntry {
        name: "n".into(),
        arguments: String::new(),
        result: Some(ToolResult {
            text: String::new(),
            is_error: false,
            reason: None,
        }),
    };
    assert_eq!(entry.clone(), entry);
}
