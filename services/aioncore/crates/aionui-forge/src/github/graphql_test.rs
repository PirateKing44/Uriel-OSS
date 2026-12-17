//! Ported from DeepSeek Harness `packages/experimental/forge-github/tests/graphql.spec.ts`
//! and `fixtures.ts` (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).
//! Check-page continuation tests are not ported (see the module doc).

use serde_json::{Value, json};

use super::*;

fn demo() -> ForgeRepository {
    ForgeRepository {
        forge: "github".into(),
        host: "github.com".into(),
        owner: "octo".into(),
        name: "demo".into(),
    }
}

fn pull(number: u64) -> ChangeRequestRef {
    ChangeRequestRef {
        repository: demo(),
        number,
    }
}

fn pull_in(number: u64, repository: ForgeRepository) -> ChangeRequestRef {
    ChangeRequestRef { repository, number }
}

fn other() -> ForgeRepository {
    ForgeRepository {
        name: "other".into(),
        ..demo()
    }
}

fn check_run(name: &str, status: &str, conclusion: Value, workflow: Option<&str>) -> Value {
    json!({
        "__typename": "CheckRun", "id": "check-1", "databaseId": 1, "name": name, "status": status,
        "conclusion": conclusion,
        "detailsUrl": format!("https://github.com/octo/demo/actions/runs/1/job/{name}"),
        "startedAt": if status == "QUEUED" { Value::Null } else { json!("2026-10-09T01:00:00Z") },
        "completedAt": if status == "COMPLETED" { json!("2026-10-09T01:02:07Z") } else { Value::Null },
        "checkSuite": { "app": { "id": "github-actions" },
            "workflowRun": workflow.map_or(Value::Null, |w| json!({ "event": "pull_request", "workflow": { "id": w, "name": w } })) },
    })
}

fn run(name: &str, status: &str, conclusion: Option<&str>) -> Value {
    check_run(name, status, conclusion.map_or(Value::Null, |c| json!(c)), Some("ci"))
}

fn status_context(context: &str, state: &str) -> Value {
    json!({ "__typename": "StatusContext", "context": context, "state": state, "targetUrl": null,
        "createdAt": "2026-10-09T01:00:00Z" })
}

fn settings(overrides: Value) -> Value {
    let mut base = json!({ "squashMergeAllowed": true, "mergeCommitAllowed": true, "rebaseMergeAllowed": false,
        "viewerPermission": "WRITE", "viewerDefaultMergeMethod": "MERGE" });
    merge(&mut base, overrides);
    base
}

fn merge(base: &mut Value, overrides: Value) {
    for (key, value) in overrides.as_object().cloned().unwrap_or_default() {
        base[key] = value;
    }
}

fn node(number: u64, overrides: Value, contexts: Vec<Value>, rollup_state: Option<&str>) -> Value {
    let mut node = json!({
        "number": number,
        "url": format!("https://github.com/octo/demo/pull/{number}"),
        "title": format!("Change {number}"),
        "state": "OPEN", "isDraft": false, "updatedAt": "2026-10-09T01:02:03Z", "closedAt": null,
        "author": { "login": "octo" },
        "headRefName": format!("topic-{number}"), "headRefOid": "f".repeat(40), "baseRefName": "master",
        "additions": 128, "deletions": 14, "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN",
        "reviewDecision": null,
        "reviewThreads": { "nodes": [{ "isResolved": true }, { "isResolved": false }, { "isResolved": false }] },
        "commits": { "nodes": [{ "commit": { "statusCheckRollup": rollup_state.map_or(Value::Null, |state| json!({
            "id": format!("rollup-{number}"), "state": state,
            "contexts": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": contexts },
        })) } }] },
    });
    merge(&mut node, overrides);
    node
}

fn single_result(node: Value, settings: Option<Value>) -> Result<ChangeRequestSnapshot, ForgeFailure> {
    let query = snapshot_query(&[pull(1)]).unwrap();
    let mut repository = settings.unwrap_or_else(|| json!({}));
    repository["p0"] = node;
    let body = json!({ "data": { "r0": repository } });
    map_snapshot_response(&body, &query).remove(0).1
}

fn single(node: Value) -> ChangeRequestSnapshot {
    single_result(node, Some(settings(json!({})))).expect("a snapshot")
}

fn plain(overrides: Value, contexts: Vec<Value>) -> ChangeRequestSnapshot {
    single(node(1, overrides, contexts, Some("SUCCESS")))
}

#[test]
fn snapshot_query_groups_by_repository_and_aliases_each_pull_request() {
    let upper = ForgeRepository {
        owner: "Octo".into(),
        name: "Demo".into(),
        ..demo()
    };
    let query = snapshot_query(&[
        pull(1),
        pull_in(2, upper.clone()),
        pull_in(1, upper.clone()),
        pull_in(7, other()),
    ])
    .unwrap();
    let aliases: Vec<(&str, u64)> = query.targets.iter().map(|(a, r)| (a.as_str(), r.number)).collect();
    assert_eq!(aliases, [("r0.p0", 1), ("r0.p1", 2), ("r1.p0", 7)]);
    assert!(query.document.contains(&format!(
        "r0: repository(owner: \"octo\", name: \"demo\") {{ {REPOSITORY_FIELDS} p0: pullRequest(number: 1) {{ ...ChangeRequestFields }} p1: pullRequest(number: 2) {{ ...ChangeRequestFields }} }}"
    )));
    assert!(
        query
            .document
            .contains("r1: repository(owner: \"octo\", name: \"other\")")
    );
    assert!(query.document.contains("fragment ChangeRequestFields on PullRequest {"));
}

#[test]
fn snapshot_query_refuses_what_cannot_be_inlined() {
    let bad_owner = ForgeRepository {
        owner: "oc\"to".into(),
        ..demo()
    };
    assert!(
        snapshot_query(&[pull_in(1, bad_owner)])
            .unwrap_err()
            .contains("invalid repository")
    );
    assert!(
        snapshot_query(&[pull(0)])
            .unwrap_err()
            .contains("invalid pull request number 0")
    );
}

#[test]
fn maps_the_pull_request_fields_into_a_snapshot() {
    let snapshot = plain(json!({}), vec![run("lint", "COMPLETED", Some("SUCCESS"))]);
    assert_eq!(snapshot.reference, pull(1));
    assert_eq!(snapshot.url, "https://github.com/octo/demo/pull/1");
    assert_eq!(snapshot.title, "Change 1");
    assert_eq!(snapshot.state, ChangeRequestState::Open);
    assert_eq!(snapshot.author.as_deref(), Some("octo"));
    assert_eq!(
        (snapshot.head_branch.as_str(), snapshot.base_branch.as_str()),
        ("topic-1", "master")
    );
    assert_eq!((snapshot.additions, snapshot.deletions), (128, 14));
    assert_eq!(snapshot.mergeability, Mergeability::Mergeable);
    assert!(snapshot.merge_ready);
    assert_eq!(snapshot.merge_methods, [MergeMethod::Merge, MergeMethod::Squash]);
    assert_eq!(snapshot.review_decision, ReviewDecision::None);
    assert_eq!(
        snapshot.checks,
        [ChangeRequestCheck {
            name: "lint".into(),
            state: CheckState::Success,
            url: Some("https://github.com/octo/demo/actions/runs/1/job/lint".into()),
            workflow: Some("ci".into()),
            started_at: Some("2026-10-09T01:00:00Z".into()),
            completed_at: Some("2026-10-09T01:02:07Z".into()),
        }]
    );
    assert_eq!(snapshot.checks_rollup, ChecksRollup::Success);
    assert!(!snapshot.checks_truncated);
    assert_eq!(snapshot.unresolved_threads, 2);
    assert_eq!(snapshot.closed_at, None);
}

#[test]
fn keeps_the_close_time_of_a_finished_pull_request() {
    let snapshot = plain(json!({ "state": "MERGED", "closedAt": "2026-10-09T02:00:00Z" }), vec![]);
    assert_eq!(snapshot.state, ChangeRequestState::Merged);
    assert_eq!(snapshot.closed_at.as_deref(), Some("2026-10-09T02:00:00Z"));
}

#[test]
fn keeps_the_newest_run_and_separates_workflows_events_apps_and_status_contexts() {
    let old = run("build", "COMPLETED", Some("FAILURE"));
    let mut newer = run("build", "QUEUED", None);
    newer["databaseId"] = json!(9);
    let mut second = old.clone();
    second["databaseId"] = json!(2);
    let suite = |app: &str, workflow: &str, event: &str| json!({ "app": { "id": app }, "workflowRun": { "event": event, "workflow": { "id": workflow, "name": "CI" } } });
    let with_suite = |suite: Value| {
        let mut run = old.clone();
        run["checkSuite"] = suite;
        run
    };
    let mut newer_status = status_context("build", "SUCCESS");
    newer_status["createdAt"] = json!("2026-10-10T00:00:00Z");
    let result = plain(
        json!({}),
        vec![
            old.clone(),
            newer,
            second,
            with_suite(suite("github-actions", "ci", "push")),
            with_suite(suite("github-actions", "other-workflow", "pull_request")),
            with_suite(suite("other-app", "ci", "pull_request")),
            status_context("build", "FAILURE"),
            newer_status,
        ],
    );
    let states: Vec<CheckState> = result.checks.iter().map(|c| c.state).collect();
    assert_eq!(
        states,
        [
            CheckState::Pending,
            CheckState::Failure,
            CheckState::Failure,
            CheckState::Failure,
            CheckState::Success
        ]
    );
}

#[test]
fn run_id_chooses_the_newer_run_when_start_times_are_equal() {
    let mut passing = run("test", "COMPLETED", Some("SUCCESS"));
    passing["databaseId"] = json!(2);
    let result = plain(json!({}), vec![run("test", "COMPLETED", Some("FAILURE")), passing]);
    assert_eq!(
        result.checks.iter().map(|c| c.state).collect::<Vec<_>>(),
        [CheckState::Success]
    );
}

#[test]
fn rollup_follows_the_latest_run_instead_of_a_superseded_failure() {
    for (status, conclusion, expected) in [
        ("QUEUED", None, ChecksRollup::Pending),
        ("COMPLETED", Some("SUCCESS"), ChecksRollup::Success),
        ("COMPLETED", Some("CANCELLED"), ChecksRollup::Failure),
        ("COMPLETED", Some("ACTION_REQUIRED"), ChecksRollup::Failure),
    ] {
        let mut latest = run("build", status, conclusion);
        latest["databaseId"] = json!(2);
        let result = single(node(
            1,
            json!({}),
            vec![run("build", "COMPLETED", Some("FAILURE")), latest],
            Some("FAILURE"),
        ));
        assert_eq!(result.checks.len(), 1);
        assert_eq!(result.checks_rollup, expected, "{status}/{conclusion:?}");
    }
}

#[test]
fn completed_runs_without_a_known_conclusion_do_not_pass() {
    for conclusion in [Some("STALE"), None, Some("FUTURE_CONCLUSION")] {
        let result = single(node(
            1,
            json!({}),
            vec![run("build", "COMPLETED", conclusion)],
            Some("SUCCESS"),
        ));
        assert_eq!(result.checks_rollup, ChecksRollup::Pending, "{conclusion:?}");
    }
}

#[test]
fn unranked_runs_are_kept_by_node_id() {
    let mut queued = run("build", "QUEUED", None);
    queued["id"] = json!("queued");
    queued["databaseId"] = Value::Null;
    let mut failed = run("build", "COMPLETED", Some("FAILURE"));
    failed["id"] = json!("failed");
    failed["databaseId"] = Value::Null;
    let mut passed = run("build", "COMPLETED", Some("SUCCESS"));
    passed["databaseId"] = json!(9);
    let result = plain(
        json!({}),
        vec![queued.clone(), failed.clone(), queued.clone(), passed.clone()],
    );
    assert_eq!(
        result.checks.iter().map(|c| c.state).collect::<Vec<_>>(),
        [CheckState::Pending, CheckState::Failure, CheckState::Success]
    );
    assert_eq!(result.checks_rollup, ChecksRollup::Failure);
    assert_eq!(
        plain(json!({}), vec![queued, passed]).checks_rollup,
        ChecksRollup::Pending
    );
    assert_eq!(plain(json!({}), vec![failed]).checks_rollup, ChecksRollup::Failure);
}

#[test]
fn a_malformed_known_check_id_is_reported_instead_of_publishing_a_smaller_count() {
    for bad in [json!(-1), json!("1")] {
        let mut malformed = run("build", "COMPLETED", Some("SUCCESS"));
        malformed["databaseId"] = bad;
        let error = single_result(
            node(1, json!({}), vec![malformed], Some("SUCCESS")),
            Some(settings(json!({}))),
        )
        .unwrap_err();
        assert_eq!(error.message, "unexpected GitHub check fields");
    }
}

#[test]
fn an_unknown_context_keeps_the_raw_rollup() {
    for (state, expected) in [("FAILURE", ChecksRollup::Failure), ("PENDING", ChecksRollup::Pending)] {
        let result = single(node(
            1,
            json!({}),
            vec![
                run("build", "COMPLETED", Some("SUCCESS")),
                json!({ "__typename": "FutureContext" }),
            ],
            Some(state),
        ));
        assert_eq!(result.checks_rollup, expected);
        assert!(!result.checks_truncated);
    }
}

#[test]
fn maps_state_mergeability_and_review_decision() {
    for (raw, expected) in [
        ("OPEN", ChangeRequestState::Open),
        ("CLOSED", ChangeRequestState::Closed),
        ("MERGED", ChangeRequestState::Merged),
    ] {
        assert_eq!(plain(json!({ "state": raw }), vec![]).state, expected);
    }
    for (raw, expected) in [
        ("MERGEABLE", Mergeability::Mergeable),
        ("CONFLICTING", Mergeability::Conflicting),
        ("UNKNOWN", Mergeability::Unknown),
    ] {
        assert_eq!(plain(json!({ "mergeable": raw }), vec![]).mergeability, expected);
    }
    for (raw, expected) in [
        (json!("APPROVED"), ReviewDecision::Approved),
        (json!("CHANGES_REQUESTED"), ReviewDecision::ChangesRequested),
        (json!("REVIEW_REQUIRED"), ReviewDecision::ReviewRequired),
        (Value::Null, ReviewDecision::None),
    ] {
        assert_eq!(
            plain(json!({ "reviewDecision": raw }), vec![]).review_decision,
            expected
        );
    }
}

#[test]
fn maps_check_run_conclusions() {
    for (status, conclusion, expected) in [
        ("COMPLETED", Some("SUCCESS"), CheckState::Success),
        ("COMPLETED", Some("FAILURE"), CheckState::Failure),
        ("COMPLETED", Some("TIMED_OUT"), CheckState::Failure),
        ("COMPLETED", Some("STARTUP_FAILURE"), CheckState::Failure),
        ("COMPLETED", Some("ACTION_REQUIRED"), CheckState::Failure),
        ("COMPLETED", Some("CANCELLED"), CheckState::Cancelled),
        ("COMPLETED", Some("SKIPPED"), CheckState::Skipped),
        ("COMPLETED", Some("NEUTRAL"), CheckState::Neutral),
        ("COMPLETED", Some("STALE"), CheckState::Pending),
        ("COMPLETED", None, CheckState::Pending),
        ("COMPLETED", Some("FUTURE_CONCLUSION"), CheckState::Pending),
        ("IN_PROGRESS", None, CheckState::Pending),
        ("QUEUED", None, CheckState::Pending),
    ] {
        let result = plain(json!({}), vec![run("build", status, conclusion)]);
        assert_eq!(result.checks[0].state, expected, "{status}/{conclusion:?}");
    }
}

#[test]
fn keeps_start_time_of_a_running_check_and_none_for_a_queued_one() {
    let mut test = run("test", "QUEUED", None);
    test["databaseId"] = json!(2);
    let result = plain(json!({}), vec![run("build", "IN_PROGRESS", None), test]);
    let times: Vec<_> = result
        .checks
        .iter()
        .map(|c| (c.started_at.clone(), c.completed_at.clone()))
        .collect();
    assert_eq!(times, [(Some("2026-10-09T01:00:00Z".into()), None), (None, None)]);
}

#[test]
fn maps_status_contexts_and_rollups() {
    for (state, expected) in [
        ("SUCCESS", CheckState::Success),
        ("FAILURE", CheckState::Failure),
        ("ERROR", CheckState::Failure),
        ("PENDING", CheckState::Pending),
        ("EXPECTED", CheckState::Pending),
    ] {
        let result = plain(json!({}), vec![status_context("deploy", state)]);
        assert_eq!(
            result.checks,
            [ChangeRequestCheck {
                name: "deploy".into(),
                state: expected,
                url: None,
                workflow: None,
                started_at: None,
                completed_at: None
            }]
        );
    }
    for (state, expected) in [
        (Some("SUCCESS"), ChecksRollup::Success),
        (Some("FAILURE"), ChecksRollup::Failure),
        (Some("ERROR"), ChecksRollup::Failure),
        (Some("PENDING"), ChecksRollup::Pending),
        (Some("EXPECTED"), ChecksRollup::Pending),
        (None, ChecksRollup::None),
    ] {
        assert_eq!(
            single(node(1, json!({}), vec![], state)).checks_rollup,
            expected,
            "{state:?}"
        );
    }
}

#[test]
fn reads_workflows_only_when_reported_and_skips_unknown_contexts() {
    let mut without_suite = run("b", "COMPLETED", Some("SUCCESS"));
    without_suite["checkSuite"] = Value::Null;
    let result = plain(
        json!({}),
        vec![
            check_run("a", "COMPLETED", json!("SUCCESS"), None),
            without_suite,
            json!({ "__typename": "FutureContext", "name": "c" }),
        ],
    );
    let workflows: Vec<_> = result
        .checks
        .iter()
        .map(|c| (c.name.as_str(), c.workflow.clone()))
        .collect();
    assert_eq!(workflows, [("a", None), ("b", None)]);
}

#[test]
fn offers_a_merge_only_when_github_would_merge_it_now() {
    let cases: Vec<(Value, Value, bool)> = vec![
        (json!({}), json!({}), true),
        (json!({ "mergeStateStatus": "HAS_HOOKS" }), json!({}), true),
        (json!({ "mergeStateStatus": "UNSTABLE" }), json!({}), true),
        (json!({ "mergeStateStatus": "BLOCKED" }), json!({}), false),
        (json!({ "mergeStateStatus": "BEHIND" }), json!({}), false),
        (json!({ "mergeStateStatus": "DIRTY" }), json!({}), false),
        (json!({ "mergeStateStatus": "UNKNOWN" }), json!({}), false),
        (json!({ "isDraft": true }), json!({}), false),
        (json!({ "state": "MERGED" }), json!({}), false),
        (json!({ "state": "CLOSED" }), json!({}), false),
        (json!({}), json!({ "viewerPermission": "MAINTAIN" }), true),
        (json!({}), json!({ "viewerPermission": "ADMIN" }), true),
        (json!({}), json!({ "viewerPermission": "TRIAGE" }), false),
        (json!({}), json!({ "viewerPermission": "READ" }), false),
        (json!({}), json!({ "viewerPermission": null }), false),
    ];
    for (overrides, repository, ready) in cases {
        let result = single_result(
            node(1, overrides.clone(), vec![], Some("SUCCESS")),
            Some(settings(repository.clone())),
        )
        .unwrap();
        assert_eq!(result.merge_ready, ready, "{overrides} {repository}");
    }
}

#[test]
fn lists_the_merge_methods_the_repository_allows_with_the_usual_one_first() {
    use MergeMethod::{Merge, Rebase, Squash};
    let cases: Vec<(Value, Vec<MergeMethod>)> = vec![
        (
            json!({ "rebaseMergeAllowed": true, "viewerDefaultMergeMethod": "REBASE" }),
            vec![Rebase, Squash, Merge],
        ),
        (
            json!({ "rebaseMergeAllowed": true, "viewerDefaultMergeMethod": "SQUASH" }),
            vec![Squash, Merge, Rebase],
        ),
        (
            json!({ "mergeCommitAllowed": false, "rebaseMergeAllowed": true }),
            vec![Squash, Rebase],
        ),
        (
            json!({ "squashMergeAllowed": false, "mergeCommitAllowed": false }),
            vec![],
        ),
    ];
    for (overrides, methods) in cases {
        let result = single_result(
            node(1, json!({}), vec![], Some("SUCCESS")),
            Some(settings(overrides.clone())),
        )
        .unwrap();
        assert_eq!(result.merge_methods, methods, "{overrides}");
    }
}

#[test]
fn offers_no_merge_when_merge_settings_are_unreadable() {
    for unreadable in [None, Some(json!({ "squashMergeAllowed": "yes" }))] {
        let result = single_result(node(1, json!({}), vec![], Some("SUCCESS")), unreadable).unwrap();
        assert!(!result.merge_ready);
        assert!(result.merge_methods.is_empty());
    }
}

#[test]
fn keeps_a_hidden_author_drafts_and_a_commit_without_rollup() {
    let draft = plain(json!({ "isDraft": true, "author": null }), vec![]);
    assert!(draft.draft);
    assert_eq!(draft.author, None);
    let bare = plain(json!({ "commits": { "nodes": [] } }), vec![]);
    assert!(bare.checks.is_empty());
    assert_eq!(bare.checks_rollup, ChecksRollup::None);
}

#[test]
fn maps_path_scoped_and_global_errors_from_a_partial_response() {
    let query = snapshot_query(&[pull(1), pull(2), pull_in(7, other())]).unwrap();
    let body = json!({
        "data": { "r0": { "p0": node(1, json!({}), vec![], Some("SUCCESS")), "p1": null }, "r1": null },
        "errors": [
            { "type": "NOT_FOUND", "path": ["r0", "p1"], "message": "Could not resolve to a PullRequest with the number of 2." },
            { "type": "FORBIDDEN", "path": ["r1"], "message": "Resource not accessible by integration" },
        ],
    });
    let results = map_snapshot_response(&body, &query);
    assert_eq!(results[0].1.as_ref().unwrap().state, ChangeRequestState::Open);
    assert_eq!(
        results[1].1,
        Err(ForgeFailure {
            code: ForgeFailureCode::NotFound,
            message: "Could not resolve to a PullRequest with the number of 2.".into()
        })
    );
    assert_eq!(
        results[2].1,
        Err(ForgeFailure {
            code: ForgeFailureCode::Unavailable,
            message: "Resource not accessible by integration".into()
        })
    );
}

#[test]
fn applies_an_error_without_a_path_to_every_unresolved_pull_request() {
    let query = snapshot_query(&[pull(1), pull(2)]).unwrap();
    let results = map_snapshot_response(
        &json!({ "data": null, "errors": [{ "message": "API rate limit exceeded" }] }),
        &query,
    );
    let expected = Err(ForgeFailure {
        code: ForgeFailureCode::Unavailable,
        message: "API rate limit exceeded".into(),
    });
    assert_eq!(
        results.iter().map(|r| r.1.clone()).collect::<Vec<_>>(),
        [expected.clone(), expected]
    );
}

#[test]
fn reports_a_validation_error_whose_path_names_a_fragment() {
    let query = snapshot_query(&[pull(1)]).unwrap();
    let body = json!({ "errors": [{ "path": ["fragment ChangeRequestFields", "invalidField"], "message": "Field invalidField does not exist" }] });
    assert_eq!(
        map_snapshot_response(&body, &query)[0].1,
        Err(ForgeFailure {
            code: ForgeFailureCode::Unavailable,
            message: "Field invalidField does not exist".into()
        })
    );
}

#[test]
fn reports_missing_nodes_malformed_nodes_and_malformed_bodies() {
    let query = snapshot_query(&[pull(1), pull(2)]).unwrap();
    let results = map_snapshot_response(
        &json!({ "data": { "r0": { "p0": null, "p1": { "title": 7 } } } }),
        &query,
    );
    assert_eq!(results[0].1.as_ref().unwrap_err().message, "pull request not found");
    assert_eq!(results[0].1.as_ref().unwrap_err().code, ForgeFailureCode::NotFound);
    assert_eq!(
        results[1].1.as_ref().unwrap_err().message,
        "unexpected pull request fields"
    );
    for body in [json!({}), json!("not json")] {
        let results = map_snapshot_response(&body, &query);
        assert!(
            results
                .iter()
                .all(|r| r.1.as_ref().unwrap_err().message == "unexpected GitHub response")
        );
    }
}

fn head_body(default_branch: Option<&str>, nodes: Value) -> Value {
    json!({ "data": { "repository": {
        "defaultBranchRef": default_branch.map_or(Value::Null, |name| json!({ "name": name })),
        "pullRequests": { "nodes": nodes } } } })
}

#[test]
fn head_lookup_returns_same_repository_pull_requests_for_the_branch() {
    let nodes = json!([{ "number": 9, "isCrossRepository": false }, { "number": 8, "isCrossRepository": true }]);
    assert_eq!(
        map_head_response(&head_body(Some("master"), nodes), &demo(), "topic").unwrap(),
        [pull(9)]
    );
    let one = json!([{ "number": 9, "isCrossRepository": false }]);
    assert_eq!(
        map_head_response(&head_body(None, one.clone()), &demo(), "topic").unwrap(),
        [pull(9)]
    );
    assert!(
        map_head_response(&head_body(Some("master"), one), &demo(), "master")
            .unwrap()
            .is_empty()
    );
}

#[test]
fn head_lookup_throws_for_an_invisible_repository_or_a_malformed_response() {
    assert!(
        map_head_response(&json!({ "data": { "repository": null } }), &demo(), "topic")
            .unwrap_err()
            .contains("repository octo/demo is not visible")
    );
    assert!(
        map_head_response(&json!({ "data": {} }), &demo(), "topic")
            .unwrap_err()
            .contains("unexpected GitHub response to the head branch lookup")
    );
}
