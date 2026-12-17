//! Ported from DeepSeek Harness `packages/experimental/forge-session/tests/commands.spec.ts`
//! (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).

use super::*;

const URL: &str = "https://github.com/octo/demo/pull/12";

fn evidence(urls: Option<UrlEvidence>, pushes: bool, named: &[&str]) -> Option<CommandEvidence> {
    Some(CommandEvidence {
        urls,
        pushes,
        named: named.iter().map(|s| (*s).to_owned()).collect(),
    })
}

#[test]
fn classifies_commands() {
    let created = evidence(Some(UrlEvidence::Created), false, &[]);
    let pushed = evidence(None, true, &[]);
    let referenced = |named: &[&str], pushes| evidence(Some(UrlEvidence::Referenced), pushes, named);
    let cases: Vec<(String, Option<CommandEvidence>)> = vec![
        ("gh pr create --fill".into(), created.clone()),
        ("gh pr new -t title -b body".into(), created),
        ("git push".into(), pushed.clone()),
        ("git push -u origin HEAD".into(), pushed.clone()),
        ("git -C ../checkout push origin feat".into(), pushed.clone()),
        ("git -c credential.helper= push".into(), pushed.clone()),
        ("git --no-pager push --force-with-lease".into(), pushed),
        (
            "cd repo && git push && gh pr create --fill".into(),
            evidence(Some(UrlEvidence::Created), true, &[]),
        ),
        ("gh pr view 12 --json url".into(), referenced(&[], false)),
        (
            "gh pr view 12 --repo octo/demo --json number".into(),
            referenced(&[], false),
        ),
        (format!("gh pr view '{URL}' --json title"), referenced(&[URL], false)),
        (
            format!("gh pr edit {URL}/files --add-label bug"),
            referenced(&[URL], false),
        ),
        (format!("gh pr checkout {URL} && git push"), referenced(&[URL], true)),
        (format!("gh pr view --json url {URL}"), referenced(&[URL], false)),
        (
            format!("gh pr create --fill && gh pr view {URL}"),
            evidence(Some(UrlEvidence::Created), false, &[URL]),
        ),
    ];
    for (command, expected) in cases {
        assert_eq!(command_evidence(&command), expected, "{command}");
    }
}

#[test]
fn ignores_unrelated_commands() {
    for command in [
        "git commit -m \"push the fix\"",
        "git stash push -m wip",
        "gh pr list --head feat",
        "gh pr status",
        "git-push origin",
    ] {
        assert_eq!(command_evidence(command), None, "{command}");
    }
}

#[test]
fn classifies_through_the_codex_shell_wrapper() {
    assert_eq!(
        command_evidence("/bin/zsh -lc 'gh pr create --fill'"),
        evidence(Some(UrlEvidence::Created), false, &[])
    );
    assert_eq!(
        command_evidence(&format!("/bin/bash -lc \"gh pr view '{URL}'\"")),
        evidence(Some(UrlEvidence::Referenced), false, &[URL])
    );
    assert_eq!(command_evidence("/bin/zsh -lc 'bun run build'"), None);
}

fn pull(number: u32) -> String {
    format!("https://github.com/octo/demo/pull/{number}")
}

#[test]
fn own_urls_read_the_url_field_a_lone_url_and_json_members() {
    let view = [
        "title:\tAdd it",
        "state:\tOPEN",
        &format!("url:\t{}", pull(7)),
        "--",
        &format!("Stacked on {}", pull(8)),
        &pull(9),
    ]
    .join("\n");
    assert_eq!(own_change_request_urls(&view), vec![pull(7)]);
    assert_eq!(own_change_request_urls(&format!("{}\n", pull(5))), vec![pull(5)]);
    let members = serde_json::json!({
        "number": 6, "url": pull(6), "body": format!("see {}", pull(8)),
        "comments": [{ "url": format!("{}#issuecomment-1", pull(6)) }]
    })
    .to_string();
    assert_eq!(own_change_request_urls(&members), vec![pull(6)]);
    assert_eq!(
        own_change_request_urls(&format!("{{\n  \"url\": \"{}/\"\n}}", pull(4))),
        vec![pull(4)]
    );
}

#[test]
fn own_urls_find_nothing_in_unrelated_output() {
    assert!(own_change_request_urls("Switched to branch 'feat'\n").is_empty());
    assert!(own_change_request_urls(&format!("see {} for details", pull(3))).is_empty());
}

#[test]
fn finds_distinct_pull_request_urls_in_order() {
    let text = [
        "https://github.com/octo/demo/pull/12",
        "see (https://github.com/octo/demo/pull/3/files) and https://github.com/octo/demo/pull/12",
        "[link](http://ghe.corp.example/team/svc/pull/7)",
    ]
    .join("\n");
    assert_eq!(
        change_request_urls(&text),
        vec![
            "https://github.com/octo/demo/pull/12",
            "https://github.com/octo/demo/pull/3",
            "http://ghe.corp.example/team/svc/pull/7"
        ]
    );
}

#[test]
fn ignores_compare_links_and_malformed_numbers() {
    assert!(
        change_request_urls("https://github.com/octo/demo/pull/new/feat https://github.com/octo/demo/pull/12abc")
            .is_empty()
    );
}

fn pushed(remote: &str, branch: &str) -> PushedRef {
    PushedRef {
        remote: remote.into(),
        branch: branch.into(),
    }
}

#[test]
fn pushed_branches_read_created_updated_forced_and_current_refs() {
    let text = [
        "To github.com:octo/demo.git",
        " * [new branch]      feat -> feat",
        "   1a2b3c4..5d6e7f8  main -> main",
        " + 1a2b3c4...5d6e7f8 topic -> topic (forced update)",
        " = [up to date]      stable -> stable",
        " * [new branch]      HEAD -> refs/heads/review",
    ]
    .join("\n");
    let remote = "github.com:octo/demo.git";
    assert_eq!(
        pushed_branches(&text),
        vec![
            pushed(remote, "feat"),
            pushed(remote, "main"),
            pushed(remote, "topic"),
            pushed(remote, "stable"),
            pushed(remote, "review")
        ]
    );
}

#[test]
fn pushed_branches_exclude_rejected_deleted_tag_and_non_branch_refs() {
    let text = [
        "To https://github.com/octo/demo.git",
        " ! [rejected]        feat -> feat (fetch first)",
        " ! [remote rejected] main -> main (protected branch hook declined)",
        " - [deleted]         old",
        " * [new tag]         v1.0 -> v1.0",
        " * [new reference]   HEAD -> refs/for/main",
        "error: failed to push some refs to 'https://github.com/octo/demo.git'",
    ]
    .join("\n");
    assert!(pushed_branches(&text).is_empty());
}

#[test]
fn pushed_branches_belong_to_the_nearest_preceding_remote() {
    let text = [
        " * [new branch]      orphan -> orphan",
        "To fake.test:octo/one.git\r",
        " * [new branch]      feat -> feat\r",
        "To fake.test:octo/two.git",
        " * [new branch]      feat -> feat",
        " * [new branch]      feat -> feat",
    ]
    .join("\n");
    assert_eq!(
        pushed_branches(&text),
        vec![
            pushed("fake.test:octo/one.git", "feat"),
            pushed("fake.test:octo/two.git", "feat")
        ]
    );
}

#[test]
fn same_url_ignores_scheme_case_query_fragment_and_trailing_slash() {
    assert!(same_change_request_url(
        "https://github.com/Octo/Demo/pull/1/",
        "http://github.com/octo/demo/pull/1?tab=checks#top"
    ));
    assert!(!same_change_request_url(
        "https://github.com/octo/demo/pull/1",
        "https://github.com/octo/demo/pull/10"
    ));
    assert!(!same_change_request_url(
        "https://github.com/octo/demo/pull/1",
        "https://github.com/octo/other/pull/1"
    ));
}
