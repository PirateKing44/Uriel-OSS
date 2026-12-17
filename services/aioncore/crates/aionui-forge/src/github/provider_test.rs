//! Ported from DeepSeek Harness `packages/experimental/forge-github/tests/provider.spec.ts`
//! (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).
//! Diff, file, review and readiness cases are not ported (the provider has no such methods).

use serde_json::{Value, json};

use super::*;
use crate::test_support::{FakeGh, demo, output, pull};

fn provider(gh: Arc<FakeGh>) -> GitHubProvider {
    GitHubProvider::new(gh, &["github.com".to_owned(), "ghe.corp.example".to_owned()])
}

fn enterprise(number: u64) -> ChangeRequestRef {
    ChangeRequestRef {
        repository: ForgeRepository {
            host: "ghe.corp.example".into(),
            owner: "team".into(),
            name: "svc".into(),
            ..demo()
        },
        number,
    }
}

fn graphql_node(number: u64) -> Value {
    json!({
        "number": number, "url": format!("https://github.com/octo/demo/pull/{number}"), "title": "T",
        "state": "OPEN", "isDraft": false, "updatedAt": "2026-10-09T01:02:03Z", "closedAt": null,
        "author": { "login": "octo" }, "headRefName": "topic", "headRefOid": "f".repeat(40), "baseRefName": "main",
        "additions": 1, "deletions": 0, "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN", "reviewDecision": null,
        "reviewThreads": { "nodes": [] }, "commits": { "nodes": [] },
    })
}

#[test]
fn serves_remotes_and_pull_request_urls_on_configured_hosts_only() {
    let provider = provider(Arc::new(FakeGh::new(|_| Ok(output("", 0, "")))));
    assert_eq!(
        provider.repository_from_remote("git@github.com:octo/demo.git"),
        Some(demo())
    );
    assert_eq!(provider.repository_from_remote("git@other.example:octo/demo.git"), None);
    assert_eq!(
        provider.change_request_from_url("https://github.com/octo/demo/pull/12/files"),
        Some(pull(12))
    );
    assert_eq!(
        provider.change_request_from_url("https://elsewhere.example/octo/demo/pull/12"),
        None
    );
    assert_eq!(
        provider.change_request_url(&enterprise(7)),
        "https://ghe.corp.example/team/svc/pull/7"
    );
}

#[tokio::test]
async fn runs_one_graphql_request_per_host_and_merges_the_results() {
    let gh = Arc::new(FakeGh::new(|args| {
        let body = if args.contains(&"ghe.corp.example".to_owned()) {
            json!({ "data": { "r0": { "p0": graphql_node(7) } } })
        } else {
            json!({ "data": { "r0": { "p0": graphql_node(1) } } })
        };
        Ok(output(&body.to_string(), 0, ""))
    }));
    let results = provider(gh.clone()).fetch(&[pull(1), enterprise(7)]).await;
    assert_eq!(results.len(), 2);
    assert!(results.iter().all(|(_, result)| result.is_ok()));
    let calls = gh.calls();
    assert_eq!(calls.len(), 2);
    assert_eq!(&calls[0][..5], ["api", "graphql", "--hostname", "github.com", "-f"]);
    assert!(calls[0][5].starts_with("query=query { r0: repository(owner: \"octo\", name: \"demo\")"));
}

#[tokio::test]
async fn rejects_unconfigured_hosts_without_querying_them_and_still_fetches_allowed_hosts() {
    let gh = Arc::new(FakeGh::new(|_| {
        Ok(output(
            &json!({ "data": { "r0": { "p0": graphql_node(1) } } }).to_string(),
            0,
            "",
        ))
    }));
    let stranger = ChangeRequestRef {
        repository: ForgeRepository {
            host: "nope.example".into(),
            ..demo()
        },
        number: 3,
    };
    let results = provider(gh.clone()).fetch(&[stranger, pull(1)]).await;
    assert_eq!(
        results[0].1.as_ref().unwrap_err().message,
        "forge-github: host \"nope.example\" is not configured"
    );
    assert!(results[1].1.is_ok());
    assert_eq!(gh.calls().len(), 1);
}

#[tokio::test]
async fn maps_the_json_of_a_partial_error_response_that_exits_with_1() {
    let body = json!({ "data": { "r0": { "p0": null } },
        "errors": [{ "type": "NOT_FOUND", "path": ["r0", "p0"], "message": "Could not resolve" }] });
    let gh = Arc::new(FakeGh::new(move |_| {
        Ok(output(&body.to_string(), 1, "gh: Could not resolve"))
    }));
    let results = provider(gh).fetch(&[pull(1)]).await;
    let failure = results[0].1.as_ref().unwrap_err();
    assert_eq!(
        (failure.code, failure.message.as_str()),
        (ForgeFailureCode::NotFound, "Could not resolve")
    );
}

#[tokio::test]
async fn reports_gh_diagnostics_when_no_json_comes_back() {
    let cases = [
        (
            output("", 4, "To get started with GitHub CLI, please run:  gh auth login"),
            ForgeFailureCode::Unauthenticated,
            "To get started with GitHub CLI, please run:  gh auth login",
        ),
        (
            output("{\"message\":\"Bad credentials\"}", 1, ""),
            ForgeFailureCode::Unauthenticated,
            "Bad credentials",
        ),
        (output("", 1, ""), ForgeFailureCode::Unavailable, "gh exited with 1"),
        (
            output("", 0, ""),
            ForgeFailureCode::Unavailable,
            "unexpected GitHub response",
        ),
    ];
    for (reply, code, message) in cases {
        let gh = Arc::new(FakeGh::new(move |_| Ok(reply.clone())));
        let results = provider(gh).fetch(&[pull(1)]).await;
        let failure = results[0].1.as_ref().unwrap_err();
        assert_eq!((failure.code, failure.message.as_str()), (code, message));
    }
}

#[tokio::test]
async fn a_runner_error_fails_every_requested_pull_request() {
    let gh = Arc::new(FakeGh::new(|_| {
        Err(GhError::Unavailable("gh could not start: spawn gh ENOENT".into()))
    }));
    let results = provider(gh).fetch(&[pull(1), pull(2)]).await;
    assert!(
        results
            .iter()
            .all(|(_, r)| r.as_ref().unwrap_err().message == "gh could not start: spawn gh ENOENT")
    );
    let gh = Arc::new(FakeGh::new(|_| {
        Err(GhError::OutputLimit("gh api output exceeds maxOutputBytes".into()))
    }));
    let results = provider(gh).fetch(&[pull(1)]).await;
    assert_eq!(results[0].1.as_ref().unwrap_err().code, ForgeFailureCode::TooLarge);
}

#[tokio::test]
async fn head_lookup_passes_repository_and_branch_as_graphql_variables() {
    let body = json!({ "data": { "repository": { "defaultBranchRef": { "name": "main" },
        "pullRequests": { "nodes": [{ "number": 9, "isCrossRepository": false }] } } } });
    let gh = Arc::new(FakeGh::new(move |_| Ok(output(&body.to_string(), 0, ""))));
    let found = provider(gh.clone()).find_by_head(&demo(), "topic").await.unwrap();
    assert_eq!(found, [pull(9)]);
    let call = &gh.calls()[0];
    assert_eq!(call[3], "github.com");
    assert_eq!(
        &call[6..],
        ["-f", "owner=octo", "-f", "name=demo", "-f", "branch=topic"]
    );
}

#[tokio::test]
async fn head_lookup_reports_gh_diagnostics_when_no_json_is_printed() {
    let gh = Arc::new(FakeGh::new(|_| Ok(output("", 1, "gh: network down"))));
    let error = provider(gh).find_by_head(&demo(), "topic").await.unwrap_err();
    assert_eq!(error, "forge-github: head branch lookup failed: gh: network down");
}

#[tokio::test]
async fn lookup_resolves_an_unqualified_repository_through_gh_pr_view() {
    let gh = Arc::new(FakeGh::new(|_| {
        Ok(output("{\"url\":\"https://github.com/octo/demo/pull/5\"}", 0, ""))
    }));
    let lookup = Lookup {
        selector: "5".into(),
        repo: "octo/demo".into(),
    };
    assert_eq!(
        provider(gh.clone()).lookup_url(&lookup, None).await.unwrap(),
        "https://github.com/octo/demo/pull/5"
    );
    assert_eq!(
        gh.calls()[0],
        ["pr", "view", "5", "--repo", "octo/demo", "--json", "url"]
    );
    let gh = Arc::new(FakeGh::new(|_| {
        Ok(output("{\"url\":\"https://evil.example/not-a-pr\"}", 0, ""))
    }));
    assert!(provider(gh).lookup_url(&lookup, None).await.is_err());
}

#[tokio::test]
async fn assignments_in_an_agents_command_never_reach_the_host_gh_spawn() {
    use std::os::unix::fs::PermissionsExt;

    use crate::github::gh::{CliGhRunner, GhConfig};
    use crate::references::gh_references;

    // A stand-in `gh` that records, next to itself, the variables an injected command tried to set.
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("gh");
    let names = [
        "DYLD_INSERT_LIBRARIES",
        "LD_PRELOAD",
        "HTTPS_PROXY",
        "SSL_CERT_FILE",
        "GH_CONFIG_DIR",
        "XDG_CONFIG_HOME",
        "GH_REPO",
        "D23_INJECTED",
        "GH_PAGER",
        "GH_PROMPT_DISABLED",
    ];
    let dump: String = names.iter().map(|name| format!("{name}=[${name}] ")).collect();
    std::fs::write(
        &path,
        format!(
            "#!/bin/sh\necho \"{dump}\" > \"$(dirname \"$0\")/seen\"\n\
             echo '{{\"url\":\"https://github.com/o/n/pull/1\"}}'\n"
        ),
    )
    .unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    let gh = Arc::new(CliGhRunner::new(GhConfig {
        command: path.to_string_lossy().into_owned(),
        ..GhConfig::default()
    }));
    let provider = GitHubProvider::new(gh, &["github.com".to_owned()]);
    let command = "DYLD_INSERT_LIBRARIES=injected-dyld LD_PRELOAD=injected-ld HTTPS_PROXY=injected-proxy \
                   SSL_CERT_FILE=injected-ca GH_CONFIG_DIR=injected-cfg XDG_CONFIG_HOME=injected-xdg \
                   GH_REPO=injected/repo D23_INJECTED=injected GH_PAGER=injected-pager GH_PROMPT_DISABLED=0 \
                   gh pr view 1 --repo o/n | cat";
    let lookup = gh_references(command)
        .remove(0)
        .lookup
        .expect("an unqualified repo needs a lookup");
    assert_eq!(
        provider.lookup_url(&lookup, None).await.unwrap(),
        "https://github.com/o/n/pull/1"
    );
    let seen = std::fs::read_to_string(dir.path().join("seen")).unwrap();
    assert!(!seen.contains("injected"), "an injected value reached gh: {seen}");
    assert!(seen.contains("GH_PAGER=[] GH_PROMPT_DISABLED=[1]"), "{seen}");
}

const HEAD: &str = "cccccccccccccccccccccccccccccccccccccccc";

#[tokio::test]
async fn marks_ready_through_gh_pr_ready_on_its_host() {
    let gh = Arc::new(FakeGh::new(|_| Ok(output("", 0, ""))));
    assert_eq!(provider(gh.clone()).mark_ready(&enterprise(7)).await, None);
    assert_eq!(
        gh.calls(),
        [["pr", "ready", "7", "--repo", "ghe.corp.example/team/svc"]]
    );
}

#[tokio::test]
async fn merges_through_the_rest_endpoint_with_the_confirmed_head() {
    let gh = Arc::new(FakeGh::new(|_| Ok(output("{\"merged\":true}", 0, ""))));
    assert_eq!(
        provider(gh.clone()).merge(&pull(7), MergeMethod::Squash, HEAD).await,
        None
    );
    assert_eq!(
        gh.calls(),
        [[
            "api",
            "--hostname",
            "github.com",
            "--method",
            "PUT",
            "repos/octo/demo/pulls/7/merge",
            "-f",
            "merge_method=squash",
            "-f",
            &format!("sha={HEAD}")
        ]]
    );
}

#[tokio::test]
async fn reports_why_a_merge_was_refused() {
    use ActionFailureCode::{Failed, Stale, Unauthenticated};
    let cases = [
        (
            "a moved head",
            json!({ "message": "Head branch was modified. Review and try the merge again." }).to_string(),
            "gh: Head branch was modified. Review and try the merge again. (HTTP 409)",
            Stale,
            "Head branch was modified. Review and try the merge again.",
        ),
        (
            "an unmet merge rule",
            json!({ "message": "Pull Request is not mergeable" }).to_string(),
            "gh: Pull Request is not mergeable (HTTP 405)",
            Failed,
            "Pull Request is not mergeable",
        ),
        (
            "rejected credentials",
            json!({ "message": "Bad credentials" }).to_string(),
            "gh: Bad credentials (HTTP 401)",
            Unauthenticated,
            "Bad credentials",
        ),
        (
            "an error body without a message",
            json!({ "errors": [] }).to_string(),
            "gh: Validation Failed (HTTP 422)",
            Failed,
            "gh: Validation Failed (HTTP 422)",
        ),
        (
            "an empty message",
            json!({ "message": " " }).to_string(),
            "gh: Not Found (HTTP 404)",
            Failed,
            "gh: Not Found (HTTP 404)",
        ),
        ("no output", String::new(), "", Failed, "gh exited with 1"),
    ];
    for (label, stdout, stderr, code, message) in cases {
        let gh = Arc::new(FakeGh::new(move |_| Ok(output(&stdout, 1, stderr))));
        let failure = provider(gh).merge(&pull(7), MergeMethod::Merge, HEAD).await;
        assert_eq!(
            failure,
            Some(ActionFailure {
                code,
                message: message.into()
            }),
            "{label}"
        );
    }
}

#[tokio::test]
async fn reports_a_failed_ready_mark_by_the_first_diagnostic_line_recognizing_a_missing_sign_in() {
    let gh = Arc::new(FakeGh::new(|_| {
        Ok(output(
            "",
            1,
            "\nGraphQL: Resource not accessible by integration (markPullRequestReadyForReview)\n",
        ))
    }));
    assert_eq!(
        provider(gh).mark_ready(&pull(7)).await,
        Some(ActionFailure {
            code: ActionFailureCode::Failed,
            message: "GraphQL: Resource not accessible by integration (markPullRequestReadyForReview)".into()
        })
    );
    let gh = Arc::new(FakeGh::new(|_| {
        Ok(output(
            "",
            4,
            "To get started with GitHub CLI, please run:  gh auth login",
        ))
    }));
    assert_eq!(
        provider(gh).mark_ready(&pull(7)).await.unwrap().code,
        ActionFailureCode::Unauthenticated
    );
}

#[tokio::test]
async fn reports_an_action_as_failed_when_gh_cannot_start() {
    let gh = Arc::new(FakeGh::new(|_| {
        Err(GhError::Unavailable("gh could not start: spawn gh ENOENT".into()))
    }));
    assert_eq!(
        provider(gh).mark_ready(&pull(7)).await,
        Some(ActionFailure {
            code: ActionFailureCode::Failed,
            message: "gh could not start: spawn gh ENOENT".into()
        })
    );
}

#[tokio::test]
async fn refuses_to_address_what_cannot_be_inlined_without_starting_gh() {
    let gh = Arc::new(FakeGh::new(|_| Ok(output("", 0, ""))));
    let subject = provider(gh.clone());
    let bad_owner = ChangeRequestRef {
        repository: ForgeRepository {
            owner: "oc to".into(),
            ..demo()
        },
        number: 1,
    };
    assert!(subject.mark_ready(&bad_owner).await.is_some());
    assert!(subject.mark_ready(&pull(0)).await.is_some());
    assert!(
        subject
            .merge(&pull(1), MergeMethod::Merge, "main")
            .await
            .unwrap()
            .message
            .contains("invalid head commit")
    );
    let stranger = ChangeRequestRef {
        repository: ForgeRepository {
            host: "nope.example".into(),
            ..demo()
        },
        number: 1,
    };
    assert!(
        subject
            .merge(&stranger, MergeMethod::Merge, HEAD)
            .await
            .unwrap()
            .message
            .contains("not configured")
    );
    assert!(gh.calls().is_empty());
}
