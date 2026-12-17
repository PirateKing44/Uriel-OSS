//! Cases from DeepSeek Harness `packages/experimental/forge-session/tests/projection.spec.ts`
//! (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).

use super::*;
use crate::commands::command_evidence;

const URL: &str = "https://github.com/octo/demo/pull/12";

fn bind(command: &str, output: &str) -> Bindings {
    bindings(&command_evidence(command).expect("evidence"), output)
}

#[test]
fn gh_pr_create_binds_every_url_it_prints_as_created() {
    let found = bind(
        "gh pr create --fill",
        "Creating pull request for feat into main\nhttps://github.com/octo/demo/pull/12\n",
    );
    assert_eq!(found.urls, [(URL.to_owned(), PullRequestOrigin::Created)]);
}

#[test]
fn gh_pr_view_binds_the_named_url_and_its_own_url_but_not_links_in_the_description() {
    let output = format!("title:\tAdd it\nurl:\t{URL}\n--\nStacked on https://github.com/octo/demo/pull/8\n");
    let found = bind(&format!("gh pr view {URL}"), &output);
    assert_eq!(found.urls, [(URL.to_owned(), PullRequestOrigin::Referenced)]);
}

#[test]
fn a_named_url_binds_even_when_the_output_is_empty() {
    let found = bind(&format!("gh pr checkout {URL}"), "");
    assert_eq!(found.urls, [(URL.to_owned(), PullRequestOrigin::Referenced)]);
}

#[test]
fn a_command_that_creates_and_pushes_binds_both() {
    let output =
        "To github.com:octo/demo.git\n * [new branch]      feat -> feat\nhttps://github.com/octo/demo/pull/12\n";
    let found = bind("git push -u origin feat && gh pr create --fill", output);
    assert_eq!(found.urls[0].1, PullRequestOrigin::Created);
    assert_eq!(
        found.pushes,
        [PushedRef {
            remote: "github.com:octo/demo.git".into(),
            branch: "feat".into()
        }]
    );
}

#[test]
fn a_view_of_a_number_without_a_repository_binds_nothing_from_a_quoted_mention() {
    // Textual classification (`gh pr view` in the command) with output that is not its own page.
    let found = bind(
        "echo 'gh pr view 12'",
        "see https://github.com/octo/demo/pull/9 for details",
    );
    assert!(found.urls.is_empty());
}

#[test]
fn a_push_without_ref_lines_binds_nothing() {
    assert_eq!(bind("git push", "Everything up-to-date\n"), Bindings::default());
}
