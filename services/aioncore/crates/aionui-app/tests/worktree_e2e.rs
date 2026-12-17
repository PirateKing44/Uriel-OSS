//! Full router security gates for worktree read/review/apply routes.
mod common;

use aionui_app::{AppConfig, AppServices, create_router};
use axum::{
    body::Body,
    http::{Request, StatusCode},
};
use common::{body_json, get_request, get_with_token, setup_and_login};
use tempfile::TempDir;
use tower::ServiceExt;

fn post_json_with_token(uri: &str, body: &str, token: &str, csrf: &str) -> Request<Body> {
    common::json_with_token("POST", uri, serde_json::from_str(body).unwrap(), token, csrf)
}

async fn fixture() -> (TempDir, axum::Router, AppServices, String, String, String) {
    fixture_with_storage(false).await
}

async fn fixture_with_storage(on_disk: bool) -> (TempDir, axum::Router, AppServices, String, String, String) {
    let root = TempDir::new().unwrap();
    let config = AppConfig {
        data_dir: root.path().join("data"),
        work_dir: root.path().join("work"),
        ..Default::default()
    };
    let db = if on_disk {
        std::fs::create_dir_all(&config.data_dir).unwrap();
        aionui_db::init_database(&config.database_path()).await.unwrap()
    } else {
        aionui_db::init_database_memory().await.unwrap()
    };
    let services = AppServices::from_config(db, &config).await.unwrap();
    let mut app = create_router(&services).await.unwrap();
    let (token, csrf) = setup_and_login(&mut app, &services, "admin", "TestPassword!42").await;
    let folder = root.path().join("project");
    std::fs::create_dir(&folder).unwrap();
    let project = services
        .project_service
        .resolve_existing(
            "system_default_user",
            aionui_project::canonical::to_file_uri(&folder).unwrap(),
        )
        .await
        .unwrap()
        .project
        .project_id;
    (root, app, services, token, csrf, project)
}

#[tokio::test]
async fn unauthenticated_worktree_and_receipt_reads_are_rejected() {
    let (_root, app, _, _, _, project) = fixture().await;
    for suffix in ["worktrees", "integrations", "worktrees/source/changes"] {
        let response = app
            .clone()
            .oneshot(get_request(&format!("/api/projects/{project}/{suffix}")))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
    }
    let response = app.oneshot(get_request("/api/worktrees/recovery")).await.unwrap();
    assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn recovery_endpoint_keeps_deleted_project_work_visible_only_to_its_owner() {
    use aionui_db::{IProjectStore, IWorktreeStore, SqliteProjectStore};
    let (root, mut app, services, token, _, project) = fixture().await;
    let allocations = seed_team(&services, &project, &root.path().join("project")).await;
    let store = SqliteProjectStore::new(services.database.pool().clone());
    // A prepared receipt must remain discoverable too, even if the project is
    // deleted before explicit recovery. Do not apply or recreate anything.
    let mut pending = services
        .project_service
        .review_worktree_integration("system_default_user", &project, "member", Some("leader"), None)
        .await
        .unwrap()
        .receipt;
    let target = |allocation: &aionui_project::WorktreeAllocation| aionui_project::worktree::IntegrationTarget {
        repository_root: allocation.repository_root.clone(),
        path: allocation.worktree_path.clone(),
        branch_ref: format!("refs/heads/{}", allocation.branch_name),
    };
    let prepared = aionui_project::WorktreeManager::new(root.path().join("unused-storage"))
        .prepare_integration(
            target(&allocations[1]),
            target(&allocations[0]),
            pending.source_head.clone(),
            pending.target_head.clone(),
        )
        .await
        .unwrap();
    pending.result_head = Some(prepared.result_head.clone());
    pending.approved_at = Some(1);
    pending.state = "prepared".into();
    store.transition_integration(&pending, "reviewed").await.unwrap();
    // Persist an unverified diagnostic too; no arbitrary extra/secret fields
    // belong to this owner-facing contract.
    store
        .record_worktree_issue(&aionui_db::WorktreeRecoveryIssue {
            user_id: "system_default_user".into(),
            conversation_id: "legacy-missing".into(),
            project_id: Some(project.clone()),
            agent_name: Some("Old teammate".into()),
            reported_path: Some("/unverified/location".into()),
            error_code: "worktree_metadata_incomplete".into(),
            created_at: 1,
            checked_at: 1,
            resolved_at: None,
        })
        .await
        .unwrap();
    store.delete_project("system_default_user", &project).await.unwrap();
    let response = app
        .clone()
        .oneshot(get_with_token("/api/worktrees/recovery", &token))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let json = body_json(response).await;
    assert_eq!(json["data"]["worktrees"].as_array().unwrap().len(), 2);
    assert_eq!(json["data"]["worktrees"][0]["state"], "orphaned");
    assert_eq!(json["data"]["issues"][0]["error_code"], "worktree_metadata_incomplete");
    assert_eq!(json["data"]["unavailable_projects"], serde_json::json!([project]));
    assert_eq!(
        json["data"]["integrations"][0]["receipt"]["result_head"],
        prepared.result_head
    );
    assert!(json["data"]["integrations"][0]["receipt"].get("user_id").is_none());
    assert!(json["data"]["integrations"][0]["receipt"].get("target_path").is_none());
    assert!(!allocations[0].worktree_path.join("feature.txt").exists());
    for row in json["data"]["worktrees"].as_array().unwrap() {
        assert!(row.get("user_id").is_none());
        assert!(row.get("repository_root").is_none());
    }
    assert!(json["data"]["issues"][0].get("user_id").is_none());
    assert!(allocations[1].worktree_path.join("feature.txt").is_file());
    let (foreign, _) = setup_and_login(&mut app, &services, "foreign", "TestPassword!43").await;
    let response = app
        .oneshot(get_with_token("/api/worktrees/recovery", &foreign))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let foreign = body_json(response).await;
    for key in ["worktrees", "issues", "integrations", "unavailable_projects"] {
        assert_eq!(foreign["data"][key], serde_json::json!([]));
    }
}

#[tokio::test]
async fn plain_folder_can_be_checked_and_initialized_for_worktrees() {
    let (root, app, _, token, csrf, _) = fixture().await;
    let folder = root.path().join("project");
    std::fs::write(folder.join("notes.md"), "notes\n").unwrap();
    let body = serde_json::json!({ "path": folder.to_str().unwrap() }).to_string();

    let status = request_json(
        &app,
        post_json_with_token("/api/worktrees/repository-status", &body, &token, &csrf),
        StatusCode::OK,
    )
    .await;
    assert_eq!(status["data"]["has_repository"], false);

    let initialized = request_json(
        &app,
        post_json_with_token("/api/worktrees/initialize-repository", &body, &token, &csrf),
        StatusCode::OK,
    )
    .await;
    assert_eq!(initialized["data"]["initialized"], true);
    assert!(folder.join(".git").exists());

    let status = request_json(
        &app,
        post_json_with_token("/api/worktrees/repository-status", &body, &token, &csrf),
        StatusCode::OK,
    )
    .await;
    assert_eq!(status["data"]["has_repository"], true);

    let relative = serde_json::json!({ "path": "project" }).to_string();
    request_json(
        &app,
        post_json_with_token("/api/worktrees/initialize-repository", &relative, &token, &csrf),
        StatusCode::BAD_REQUEST,
    )
    .await;
}

#[tokio::test]
async fn initializing_a_repository_requires_csrf() {
    let (root, app, _, token, csrf, _) = fixture().await;
    let folder = root.path().join("project");
    let body = serde_json::json!({ "path": folder.to_str().unwrap() }).to_string();
    let request = Request::builder()
        .method("POST")
        .uri("/api/worktrees/initialize-repository")
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/json")
        .header("cookie", format!("aionui-csrf-token={csrf}"))
        .header("x-csrf-token", "wrong")
        .body(Body::from(body))
        .unwrap();

    let response = app.oneshot(request).await.unwrap();

    assert_eq!(response.status(), StatusCode::FORBIDDEN);
    assert!(!folder.join(".git").exists());
}

#[tokio::test]
async fn foreign_owner_cannot_read_worktree_ledger_or_history() {
    let (_root, mut app, services, _, _, project) = fixture().await;
    let (foreign, _) = setup_and_login(&mut app, &services, "foreign", "TestPassword!43").await;
    for suffix in ["worktrees", "integrations", "worktrees/source/changes"] {
        let response = app
            .clone()
            .oneshot(get_with_token(&format!("/api/projects/{project}/{suffix}"), &foreign))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
        let json = body_json(response).await;
        assert_eq!(json["code"], "worktree_unavailable");
    }
}

#[tokio::test]
async fn review_and_approval_require_valid_csrf() {
    let (_root, app, _, token, csrf, project) = fixture().await;
    for (suffix, body) in [
        ("integrations/review", r#"{"source_conversation_id":"source"}"#),
        ("integrations/receipt/approve", r#"{"approved":true}"#),
    ] {
        for bad_token in [None, Some("wrong")] {
            let mut request = Request::builder()
                .method("POST")
                .uri(format!("/api/projects/{project}/{suffix}"))
                .header("authorization", format!("Bearer {token}"))
                .header("content-type", "application/json")
                .header("cookie", format!("aionui-csrf-token={csrf}"));
            if let Some(bad) = bad_token {
                request = request.header("x-csrf-token", bad);
            }
            let response = app
                .clone()
                .oneshot(request.body(Body::from(body)).unwrap())
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::FORBIDDEN);
        }
        let response = app
            .clone()
            .oneshot(post_json_with_token(
                &format!("/api/projects/{project}/{suffix}"),
                body,
                &token,
                &csrf,
            ))
            .await
            .unwrap();
        // Valid CSRF reaches domain checks, but missing IDs remain inaccessible.
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
        assert_eq!(body_json(response).await["code"], "worktree_unavailable");
    }
}

#[tokio::test]
async fn approval_cannot_be_omitted_or_false() {
    let (_root, app, _, token, csrf, project) = fixture().await;
    let url = format!("/api/projects/{project}/integrations/receipt/approve");
    let response = app
        .clone()
        .oneshot(post_json_with_token(&url, r#"{"approved":false}"#, &token, &csrf))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    assert_eq!(body_json(response).await["code"], "approval_required");
    let response = app
        .clone()
        .oneshot(post_json_with_token(&url, "{}", &token, &csrf))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
}

fn commit_files(repo: &git2::Repository, message: &str) -> String {
    let mut index = repo.index().unwrap();
    index.add_all(["*"], git2::IndexAddOption::DEFAULT, None).unwrap();
    index.write().unwrap();
    let tree = repo.find_tree(index.write_tree().unwrap()).unwrap();
    let parent = repo.head().ok().and_then(|h| h.peel_to_commit().ok());
    let parents: Vec<_> = parent.iter().collect();
    let signature = git2::Signature::now("Worktree tests", "test@command-center.local").unwrap();
    repo.commit(Some("HEAD"), &signature, &signature, message, &tree, &parents)
        .unwrap()
        .to_string()
}

async fn seed_team(
    services: &AppServices,
    project: &str,
    folder: &std::path::Path,
) -> Vec<aionui_project::WorktreeAllocation> {
    use aionui_db::{ITeamRepository, SqliteTeamRepository, models::ConversationRow};
    let repo = git2::Repository::init(folder).unwrap();
    std::fs::write(folder.join("README.md"), "baseline\n").unwrap();
    commit_files(&repo, "baseline");
    let mut allocations = Vec::new();
    for id in ["leader", "member"] {
        let a = services
            .project_service
            .allocate_conversation_worktree("system_default_user", folder.into(), project.into(), id.into())
            .await
            .unwrap();
        let extra = serde_json::json!({"workspace_mode":"worktree","workspace":a.worktree_path,
            "agent_id":"test-agent","worktree":{"repository_root":a.repository_root,
            "path":a.worktree_path,"name":a.worktree_name,"branch":a.branch_name,
            "base_ref":a.base_ref,"base_commit":a.base_commit}});
        services
            .conversation_repo
            .create(&ConversationRow {
                id: id.into(),
                user_id: "system_default_user".into(),
                name: id.into(),
                r#type: "acp".into(),
                extra: extra.to_string(),
                model: None,
                status: Some("finished".into()),
                source: None,
                channel_chat_id: None,
                pinned: false,
                pinned_at: None,
                created_at: 1,
                updated_at: 1,
                project_id: Some(project.into()),
                folder_id: None,
                name_source: None,
            })
            .await
            .unwrap();
        allocations.push(a);
    }
    let team_repo = SqliteTeamRepository::new(services.database.pool().clone());
    team_repo
        .create_team(&aionui_db::models::TeamRow {
            id: "review-team".into(),
            user_id: "system_default_user".into(),
            name: "Review team".into(),
            workspace: folder.to_string_lossy().into_owned(),
            workspace_mode: "isolated".into(),
            agents: serde_json::json!([
                {"slot_id":"lead-slot","conversation_id":"leader","name":"Claude leader","role":"lead","backend":"claude"},
                {"slot_id":"member-slot","conversation_id":"member","name":"Codex teammate","role":"teammate","backend":"codex"}
            ])
            .to_string(),
            lead_agent_id: Some("lead-slot".into()),
            session_mode: None,
            agents_version: "1".into(),
            project_id: Some(project.into()),
            folder_id: None,
            created_at: 1,
            updated_at: 1,
        })
        .await
        .unwrap();
    let member = &allocations[1];
    std::fs::write(member.worktree_path.join("feature.txt"), "teammate output\n").unwrap();
    commit_files(
        &git2::Repository::open(&member.worktree_path).unwrap(),
        "teammate feature",
    );
    team_repo
        .create_task(
            "system_default_user",
            &aionui_db::models::TeamTaskRow {
                id: "feature-task".into(),
                team_id: "review-team".into(),
                subject: "Implement teammate feature".into(),
                description: Some(
                    "Add feature.txt in the teammate checkout; hand back the branch and validation notes.".into(),
                ),
                status: "completed".into(),
                owner: Some("member-slot".into()),
                blocked_by: "[]".into(),
                blocks: "[]".into(),
                metadata: None,
                created_at: 1,
                updated_at: 2,
            },
        )
        .await
        .unwrap();
    team_repo.write_message("system_default_user", &aionui_db::models::MailboxMessageRow {
        id: "feature-handoff".into(), team_id: "review-team".into(), to_agent_id: "lead-slot".into(),
        from_agent_id: "member-slot".into(), msg_type: "message".into(),
        content: format!("Task: feature-task\nBranch: {}\nValidation: file inspected; automated tests not run.\nBlockers: none reported.", member.branch_name),
        summary: Some("Feature ready for leader review".into()), files: Some("[\"feature.txt\"]".into()), read: true, created_at: 3,
    }).await.unwrap();
    allocations
}

async fn request_json(app: &axum::Router, request: Request<Body>, expected: StatusCode) -> serde_json::Value {
    let response = app.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let json = body_json(response).await;
    assert_eq!(status, expected, "response: {json}");
    json
}

#[tokio::test]
async fn authenticated_team_review_integrates_to_leader_then_base_once_with_real_runtime_gates() {
    let (root, app, services, token, csrf, project) = fixture().await;
    let allocations = seed_team(&services, &project, &root.path().join("project")).await;
    let base = &allocations[0].repository_root;
    let leader = &allocations[0].worktree_path;
    let prefix = format!("/api/projects/{project}");
    let records = request_json(
        &app,
        get_with_token(&format!("{prefix}/worktrees"), &token),
        StatusCode::OK,
    )
    .await;
    assert_eq!(records["data"].as_array().unwrap().len(), 2);
    assert!(!records.to_string().contains("user_id"));
    let diff = request_json(
        &app,
        get_with_token(&format!("{prefix}/worktrees/member/changes"), &token),
        StatusCode::OK,
    )
    .await;
    assert!(diff["data"]["patch"].as_str().unwrap().contains("+teammate output"));
    let review_url = format!("{prefix}/integrations/review");
    let review_body = r#"{"source_conversation_id":"member","target_conversation_id":"leader"}"#;
    let active = services
        .conversation_runtime_state
        .try_claim_turn("member", "working")
        .unwrap();
    let busy = request_json(
        &app,
        post_json_with_token(&review_url, review_body, &token, &csrf),
        StatusCode::CONFLICT,
    )
    .await;
    assert_eq!(busy["code"], "integration_busy");
    drop(active);
    let preview = request_json(
        &app,
        post_json_with_token(&review_url, review_body, &token, &csrf),
        StatusCode::OK,
    )
    .await;
    let id = preview["data"]["receipt"]["integration_id"].as_str().unwrap();
    assert!(!leader.join("feature.txt").exists());
    let apply_url = format!("{prefix}/integrations/{id}/approve");
    let leader_repo = git2::Repository::open(leader).unwrap();
    let leader_ref = format!("refs/heads/{}", allocations[0].branch_name);
    let mut external_git_operation = leader_repo.transaction().unwrap();
    external_git_operation.lock_ref(&leader_ref).unwrap();
    let locked = request_json(
        &app,
        post_json_with_token(&apply_url, r#"{"approved":true}"#, &token, &csrf),
        StatusCode::CONFLICT,
    )
    .await;
    assert_eq!(locked["code"], "integration_recovery_required");
    assert!(leader_repo.commondir().join(format!("{leader_ref}.lock")).is_file());
    assert!(!leader.join("feature.txt").exists());
    assert!(!base.join("feature.txt").exists());
    let pending = request_json(
        &app,
        get_with_token(&format!("{prefix}/integrations"), &token),
        StatusCode::OK,
    )
    .await;
    assert_eq!(pending["data"][0]["state"], "needs_recovery");
    let prepared_result = pending["data"][0]["result_head"].clone();
    assert!(prepared_result.is_string());
    // Only the holder releases its lock; retry uses the same durable receipt.
    drop(external_git_operation);
    let applied = request_json(
        &app,
        post_json_with_token(&apply_url, r#"{"approved":true}"#, &token, &csrf),
        StatusCode::OK,
    )
    .await;
    assert_eq!(applied["data"]["state"], "applied");
    assert_eq!(applied["data"]["result_head"], prepared_result);
    assert_eq!(
        std::fs::read_to_string(leader.join("feature.txt")).unwrap(),
        "teammate output\n"
    );
    assert!(!base.join("feature.txt").exists());
    let retry = request_json(
        &app,
        post_json_with_token(&apply_url, r#"{"approved":true}"#, &token, &csrf),
        StatusCode::OK,
    )
    .await;
    assert_eq!(retry["data"]["result_head"], applied["data"]["result_head"]);

    let base_preview = request_json(
        &app,
        post_json_with_token(&review_url, r#"{"source_conversation_id":"leader"}"#, &token, &csrf),
        StatusCode::OK,
    )
    .await;
    let base_id = base_preview["data"]["receipt"]["integration_id"].as_str().unwrap();
    let base_url = format!("{prefix}/integrations/{base_id}/approve");
    let rejected = request_json(
        &app,
        post_json_with_token(&base_url, r#"{"approved":false}"#, &token, &csrf),
        StatusCode::BAD_REQUEST,
    )
    .await;
    assert_eq!(rejected["code"], "approval_required");
    assert!(!base.join("feature.txt").exists());
    request_json(
        &app,
        post_json_with_token(&base_url, r#"{"approved":true}"#, &token, &csrf),
        StatusCode::OK,
    )
    .await;
    assert_eq!(
        std::fs::read_to_string(base.join("feature.txt")).unwrap(),
        "teammate output\n"
    );
    let history = request_json(
        &app,
        get_with_token(&format!("{prefix}/integrations"), &token),
        StatusCode::OK,
    )
    .await;
    assert_eq!(history["data"].as_array().unwrap().len(), 2);
    assert!(
        history["data"]
            .as_array()
            .unwrap()
            .iter()
            .all(|r| r["state"] == "applied")
    );
    // Both members still have independent preserved checkouts after integration.
    assert!(allocations.iter().all(|a| a.worktree_path.join("feature.txt").exists()));
    assert!(
        services
            .conversation_runtime_state
            .try_claim_turn("member", "after-integration")
            .is_ok()
    );
}

#[tokio::test]
async fn repeated_review_submission_replays_one_durable_receipt() {
    let (root, app, services, token, csrf, project) = fixture().await;
    seed_team(&services, &project, &root.path().join("project")).await;
    let review_url = format!("/api/projects/{project}/integrations/review");
    let body = r#"{"source_conversation_id":"member","target_conversation_id":"leader"}"#;
    let key = "9f0442ad-1c7c-4af8-8798-c29e4db7e321";

    let mut first_request = post_json_with_token(&review_url, body, &token, &csrf);
    first_request
        .headers_mut()
        .insert("idempotency-key", key.parse().unwrap());
    let first = request_json(&app, first_request, StatusCode::OK).await;

    let mut retry_request = post_json_with_token(&review_url, body, &token, &csrf);
    retry_request
        .headers_mut()
        .insert("idempotency-key", key.parse().unwrap());
    let retry = request_json(&app, retry_request, StatusCode::OK).await;

    assert_eq!(
        first["data"]["receipt"]["integration_id"],
        retry["data"]["receipt"]["integration_id"]
    );
    assert_eq!(first, retry, "the completed response must replay byte-for-byte");
    let history = request_json(
        &app,
        get_with_token(&format!("/api/projects/{project}/integrations"), &token),
        StatusCode::OK,
    )
    .await;
    assert_eq!(history["data"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn a_review_cannot_apply_commits_created_after_the_user_preview() {
    let (root, app, services, token, csrf, project) = fixture().await;
    let allocations = seed_team(&services, &project, &root.path().join("project")).await;
    let prefix = format!("/api/projects/{project}/integrations");
    let preview = request_json(
        &app,
        post_json_with_token(
            &format!("{prefix}/review"),
            r#"{"source_conversation_id":"member","target_conversation_id":"leader"}"#,
            &token,
            &csrf,
        ),
        StatusCode::OK,
    )
    .await;
    let member = &allocations[1].worktree_path;
    std::fs::write(member.join("later.txt"), "not reviewed\n").unwrap();
    commit_files(&git2::Repository::open(member).unwrap(), "later output");
    let id = preview["data"]["receipt"]["integration_id"].as_str().unwrap();
    let response = request_json(
        &app,
        post_json_with_token(&format!("{prefix}/{id}/approve"), r#"{"approved":true}"#, &token, &csrf),
        StatusCode::CONFLICT,
    )
    .await;
    assert_eq!(response["code"], "stale_review");
    assert!(!allocations[0].worktree_path.join("feature.txt").exists());
    assert!(!allocations[0].repository_root.join("later.txt").exists());
}

#[tokio::test]
async fn conflicting_team_handoff_is_rejected_without_touching_either_worktree() {
    let (root, app, services, token, csrf, project) = fixture().await;
    let allocations = seed_team(&services, &project, &root.path().join("project")).await;
    let leader = &allocations[0].worktree_path;
    let member = &allocations[1].worktree_path;

    std::fs::write(leader.join("README.md"), "leader decision\n").unwrap();
    let leader_head = commit_files(&git2::Repository::open(leader).unwrap(), "leader changes readme");
    std::fs::write(member.join("README.md"), "member decision\n").unwrap();
    let member_head = commit_files(&git2::Repository::open(member).unwrap(), "member changes readme");

    let prefix = format!("/api/projects/{project}/integrations");
    let preview = request_json(
        &app,
        post_json_with_token(
            &format!("{prefix}/review"),
            r#"{"source_conversation_id":"member","target_conversation_id":"leader"}"#,
            &token,
            &csrf,
        ),
        StatusCode::OK,
    )
    .await;
    assert_eq!(preview["data"]["conflicts"], serde_json::json!(["README.md"]));
    assert_eq!(preview["data"]["receipt"]["state"], "reviewed");

    let id = preview["data"]["receipt"]["integration_id"].as_str().unwrap();
    let refused = request_json(
        &app,
        post_json_with_token(&format!("{prefix}/{id}/approve"), r#"{"approved":true}"#, &token, &csrf),
        StatusCode::CONFLICT,
    )
    .await;
    assert_eq!(refused["code"], "integration_conflict");

    let history = request_json(&app, get_with_token(&prefix, &token), StatusCode::OK).await;
    assert_eq!(history["data"][0]["state"], "rejected");
    assert_eq!(history["data"][0]["error_code"], "integration_conflict");
    assert_eq!(
        git2::Repository::open(leader)
            .unwrap()
            .head()
            .unwrap()
            .target()
            .unwrap()
            .to_string(),
        leader_head
    );
    assert_eq!(
        git2::Repository::open(member)
            .unwrap()
            .head()
            .unwrap()
            .target()
            .unwrap()
            .to_string(),
        member_head
    );
    assert_eq!(
        std::fs::read_to_string(leader.join("README.md")).unwrap(),
        "leader decision\n"
    );
    assert_eq!(
        std::fs::read_to_string(member.join("README.md")).unwrap(),
        "member decision\n"
    );
    assert!(
        !std::fs::read_to_string(leader.join("README.md"))
            .unwrap()
            .contains("<<<<<<<")
    );
    assert!(
        !std::fs::read_to_string(member.join("README.md"))
            .unwrap()
            .contains("<<<<<<<")
    );
}

async fn start_disposable_host(root: &std::path::Path) -> (tokio::process::Child, String) {
    // Reserve a random loopback port, then let the real binary bind it. The
    // child has no inherited provider credentials and never sends an agent prompt.
    let port = std::net::TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let mut builder = aionui_runtime::Builder::new(env!("CARGO_BIN_EXE_aioncore"));
    builder
        .env_clear()
        .env("PATH", std::env::var_os("PATH").unwrap_or_default())
        .current_dir(root)
        .args([
            "--host",
            "127.0.0.1",
            "--port",
            &port.to_string(),
            "--managed-resources-mode",
            "bundled",
        ])
        .arg("--data-dir")
        .arg(root.join("data"))
        .arg("--work-dir")
        .arg(root.join("work"))
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null());
    let mut child = builder.spawn().unwrap();
    let base = format!("http://127.0.0.1:{port}");
    let client = reqwest::Client::builder()
        .no_proxy()
        .timeout(std::time::Duration::from_secs(1))
        .build()
        .unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(30), async {
        loop {
            assert!(
                child.try_wait().unwrap().is_none(),
                "disposable host exited before health readiness"
            );
            if client
                .get(format!("{base}/health"))
                .send()
                .await
                .is_ok_and(|response| response.status().is_success())
            {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
    })
    .await
    .expect("disposable host should become healthy");
    (child, base)
}

async fn seed_interrupted_merge(
    services: &AppServices,
    project: &str,
    root: &std::path::Path,
    allocations: &[aionui_project::WorktreeAllocation],
) -> (
    aionui_db::WorktreeIntegration,
    aionui_project::worktree::PreparedIntegration,
) {
    use aionui_db::{IWorktreeStore, SqliteProjectStore};
    let mut receipt = services
        .project_service
        .review_worktree_integration("system_default_user", project, "member", Some("leader"), None)
        .await
        .unwrap()
        .receipt;
    let target = |allocation: &aionui_project::WorktreeAllocation| aionui_project::worktree::IntegrationTarget {
        repository_root: allocation.repository_root.clone(),
        path: allocation.worktree_path.clone(),
        branch_ref: format!("refs/heads/{}", allocation.branch_name),
    };
    let prepared = aionui_project::WorktreeManager::new(root.join("unused-storage"))
        .prepare_integration(
            target(&allocations[1]),
            target(&allocations[0]),
            receipt.source_head.clone(),
            receipt.target_head.clone(),
        )
        .await
        .unwrap();
    receipt.result_head = Some(prepared.result_head.clone());
    receipt.state = "prepared".into();
    receipt.approved_at = Some(1);
    let store = SqliteProjectStore::new(services.database.pool().clone());
    store.transition_integration(&receipt, "reviewed").await.unwrap();
    // Fault injection: persist the exact prepared result and materialize its
    // index/workdir, but do not advance HEAD or finalize the journal.
    {
        let repo = git2::Repository::open(&allocations[0].worktree_path).unwrap();
        let commit = repo.find_commit(prepared.result_head.parse().unwrap()).unwrap();
        repo.checkout_tree(commit.as_object(), Some(git2::build::CheckoutBuilder::new().safe()))
            .unwrap();
    }
    (receipt, prepared)
}

#[tokio::test]
async fn real_host_restart_preserves_interrupted_receipt_and_lost_response_retry() {
    let (root, app, services, token, csrf, project) = fixture_with_storage(true).await;
    let allocations = seed_team(&services, &project, &root.path().join("project")).await;
    let (receipt, prepared) = seed_interrupted_merge(&services, &project, root.path(), &allocations).await;
    drop(app);
    services.database.close().await;
    drop(services);

    let client = reqwest::Client::builder()
        .no_proxy()
        .timeout(std::time::Duration::from_secs(10))
        .build()
        .unwrap();
    let (mut first, first_url) = start_disposable_host(root.path()).await;
    let first_history: serde_json::Value = client
        .get(format!("{first_url}/api/projects/{project}/integrations"))
        .bearer_auth(&token)
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(first_history["data"][0]["state"], "needs_recovery");
    assert_eq!(
        git2::Repository::open(&allocations[0].worktree_path)
            .unwrap()
            .head()
            .unwrap()
            .target()
            .unwrap()
            .to_string(),
        receipt.target_head
    );
    first.kill().await.unwrap();
    first.wait().await.unwrap();

    let (mut second, second_url) = start_disposable_host(root.path()).await;
    let inventory: serde_json::Value = client
        .get(format!("{second_url}/api/worktrees/recovery"))
        .bearer_auth(&token)
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(
        inventory["data"]["integrations"][0]["receipt"]["integration_id"],
        receipt.integration_id
    );
    assert_eq!(
        inventory["data"]["integrations"][0]["receipt"]["state"],
        "needs_recovery"
    );
    assert!(!allocations[0].repository_root.join("feature.txt").exists());
    let post = |url: String| {
        client
            .post(url)
            .bearer_auth(&token)
            .header("cookie", format!("aionui-csrf-token={csrf}"))
            .header("x-csrf-token", &csrf)
    };
    // A restart must restore quarantine before the public runtime endpoint can attach an agent.
    let blocked = post(format!("{second_url}/api/conversations/member/runtime/ensure"))
        .json(&serde_json::json!({}))
        .send()
        .await
        .unwrap();
    // Conversation runtime validation maps WorktreeError to BadRequest; this
    // is distinct from the integration route's 409 recovery contract.
    assert_eq!(blocked.status(), reqwest::StatusCode::BAD_REQUEST);
    let blocked: serde_json::Value = blocked.json().await.unwrap();
    assert_eq!(blocked["code"], "BAD_REQUEST");
    assert!(
        blocked["error"]
            .as_str()
            .unwrap()
            .contains("this integration requires recovery; work is preserved")
    );
    // The full Team Mode endpoint refuses startup too. Its public failure is
    // deliberately sanitized, so this alone does not identify the failed stage;
    // the instrumented worker-factory test separately proves quarantine gating.
    let team_start = post(format!("{second_url}/api/teams/review-team/session"))
        .json(&serde_json::json!({}))
        .send()
        .await
        .unwrap();
    let team_status = team_start.status();
    let team_start: serde_json::Value = team_start.json().await.unwrap();
    assert_eq!(team_status, reqwest::StatusCode::CONFLICT, "{team_start}");
    assert_eq!(team_start["code"], "TEAM_MEMBER_RUNTIME_FAILED");
    assert_eq!(team_start["details"]["conversation_id"], "leader");
    assert_eq!(team_start["details"]["reason"], "Agent runtime failed to start");
    let activity: serde_json::Value = client
        .get(format!("{second_url}/api/teams/review-team/activity"))
        .bearer_auth(&token)
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(activity["data"]["items"].as_array().unwrap().len(), 2);
    let roster: serde_json::Value = client
        .get(format!("{second_url}/api/teams/review-team"))
        .bearer_auth(&token)
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(roster["data"]["assistants"][1]["slot_id"], "member-slot");
    let apply_url = format!(
        "{second_url}/api/projects/{project}/integrations/{}/approve",
        receipt.integration_id
    );
    let response = post(apply_url.clone())
        .json(&serde_json::json!({"approved":true}))
        .send()
        .await
        .unwrap();
    assert_eq!(response.status(), reqwest::StatusCode::OK);
    // Discard the success body, as a mobile client losing its response would.
    drop(response);
    second.kill().await.unwrap();
    second.wait().await.unwrap();

    let (mut third, third_url) = start_disposable_host(root.path()).await;
    let retry: serde_json::Value = post(format!(
        "{third_url}/api/projects/{project}/integrations/{}/approve",
        receipt.integration_id
    ))
    .json(&serde_json::json!({"approved":true}))
    .send()
    .await
    .unwrap()
    .error_for_status()
    .unwrap()
    .json()
    .await
    .unwrap();
    assert_eq!(retry["data"]["state"], "applied");
    assert_eq!(retry["data"]["result_head"], prepared.result_head);
    assert_eq!(
        std::fs::read_to_string(allocations[0].worktree_path.join("feature.txt")).unwrap(),
        "teammate output\n"
    );
    assert!(!allocations[0].repository_root.join("feature.txt").exists());
    let leader_repo = git2::Repository::open(&allocations[0].worktree_path).unwrap();
    assert!(leader_repo.statuses(None).unwrap().is_empty());
    assert_eq!(
        leader_repo.head().unwrap().target().unwrap().to_string(),
        prepared.result_head
    );
    third.kill().await.unwrap();
    third.wait().await.unwrap();
}

#[tokio::test]
async fn team_leader_warmup_cannot_reach_worker_factory_until_integration_is_recovered() {
    use aionui_ai_agent::{AgentError, AgentInstance, WorkerTaskManagerImpl, types::BuildTaskOptions};
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    let (root, original_app, services, token, csrf, project) = fixture().await;
    drop(original_app);
    let starts = Arc::new(AtomicUsize::new(0));
    let observed = starts.clone();
    let factory: Arc<
        dyn Fn(BuildTaskOptions) -> futures_util::future::BoxFuture<'static, Result<AgentInstance, AgentError>>
            + Send
            + Sync,
    > = Arc::new(move |_| {
        observed.fetch_add(1, Ordering::SeqCst);
        Box::pin(async {
            Err(AgentError::Internal(
                "instrumented test factory; no provider is launched".into(),
            ))
        })
    });
    let services = services.with_worker_task_manager(Arc::new(WorkerTaskManagerImpl::new(factory)));
    let app = create_router(&services).await.unwrap();
    let allocations = seed_team(&services, &project, &root.path().join("project")).await;
    // Use installed metadata so a missing provider cannot accidentally make the
    // negative test pass. The injected worker factory NEVER runs this executable.
    let command = std::env::current_exe().unwrap().to_string_lossy().into_owned();
    sqlx::query("UPDATE agent_metadata SET agent_source='custom', agent_source_info=?, command=?, args='[]', env='[]' WHERE agent_id='2d23ff1c'")
        .bind(serde_json::json!({"binary_name":command}).to_string())
        .bind(&command)
        .execute(services.database.pool()).await.unwrap();
    services.agent_registry.reload_one("2d23ff1c").await.unwrap();
    request_json(
        &app,
        post_json_with_token(
            "/api/assistants",
            r#"{"id":"recovery-test-assistant","name":"Test assistant","agent_id":"2d23ff1c"}"#,
            &token,
            &csrf,
        ),
        StatusCode::CREATED,
    )
    .await;
    sqlx::query(
        "UPDATE conversations SET extra=json_set(extra,'$.agent_id','2d23ff1c') WHERE id IN ('leader','member')",
    )
    .execute(services.database.pool())
    .await
    .unwrap();
    let (receipt, prepared) = seed_interrupted_merge(&services, &project, root.path(), &allocations).await;
    services.project_service.recover_integration_journal().await.unwrap();
    let start = || post_json_with_token("/api/teams/review-team/session", "{}", &token, &csrf);
    let add = |name: &str| {
        common::json_with_token(
            "POST",
            "/api/teams/review-team/agents",
            serde_json::json!({"name":name,"role":"teammate","model":"claude","assistant_id":"recovery-test-assistant"}),
            &token,
            &csrf,
        )
    };
    let (blocked, first_add, second_add) = tokio::join!(
        request_json(&app, start(), StatusCode::CONFLICT),
        request_json(&app, add("New one"), StatusCode::CREATED),
        request_json(&app, add("New two"), StatusCode::CREATED),
    );
    assert_eq!(blocked["code"], "TEAM_MEMBER_RUNTIME_FAILED");
    // Roster edits and independent checkout allocation may finish while recovery
    // is pending. Even these NEW IDs (absent from the original quarantine set)
    // must not be able to start a worker in the affected repository.
    for added in [&first_add, &second_add] {
        let id = added["data"]["conversation_id"].as_str().unwrap();
        let rejected = request_json(
            &app,
            post_json_with_token(&format!("/api/conversations/{id}/runtime/ensure"), "{}", &token, &csrf),
            StatusCode::CONFLICT,
        )
        .await;
        assert_eq!(rejected["code"], "TEAM_RUNTIME_REQUIRED");
        // Team members cannot bypass their team with the standalone endpoint.
        // Exercise the exact warmup service used by TeamConversationAdapters.
        let warmup = services
            .conversation_service
            .warmup("system_default_user", id, &services.worker_task_manager)
            .await
            .unwrap_err();
        assert!(
            matches!(&warmup, aionui_conversation::ConversationError::BadRequest { reason } if reason == "this integration requires recovery; work is preserved"),
            "{warmup}"
        );
    }
    let roster = request_json(&app, get_with_token("/api/teams/review-team", &token), StatusCode::OK).await;
    assert_eq!(roster["data"]["assistants"].as_array().unwrap().len(), 4);
    let worktrees_url = format!("/api/projects/{project}/worktrees");
    let records = request_json(&app, get_with_token(&worktrees_url, &token), StatusCode::OK).await;
    assert_eq!(records["data"].as_array().unwrap().len(), 4);
    let paths: std::collections::BTreeSet<_> = records["data"]
        .as_array()
        .unwrap()
        .iter()
        .map(|row| row["worktree_path"].as_str().unwrap())
        .collect();
    assert_eq!(paths.len(), 4, "each concurrent roster member owns its own checkout");
    assert_eq!(
        starts.load(Ordering::SeqCst),
        0,
        "quarantine must reject before worker creation"
    );
    let applied = request_json(
        &app,
        post_json_with_token(
            &format!(
                "/api/projects/{project}/integrations/{}/approve",
                receipt.integration_id
            ),
            r#"{"approved":true}"#,
            &token,
            &csrf,
        ),
        StatusCode::OK,
    )
    .await;
    assert_eq!(applied["data"]["result_head"], prepared.result_head);
    let after = request_json(&app, get_with_token(&worktrees_url, &token), StatusCode::OK).await;
    let after_paths: std::collections::BTreeSet<_> = after["data"]
        .as_array()
        .unwrap()
        .iter()
        .map(|row| row["worktree_path"].as_str().unwrap())
        .collect();
    assert_eq!(paths, after_paths, "recovery must not reallocate newly added members");
    let resumed = request_json(&app, start(), StatusCode::CONFLICT).await;
    assert_eq!(resumed["code"], "TEAM_MEMBER_RUNTIME_FAILED");
    assert_eq!(
        starts.load(Ordering::SeqCst),
        1,
        "after recovery the same team reaches only the instrumented factory"
    );
    for (offset, added) in [&first_add, &second_add].into_iter().enumerate() {
        let id = added["data"]["conversation_id"].as_str().unwrap();
        services
            .conversation_service
            .warmup("system_default_user", id, &services.worker_task_manager)
            .await
            .unwrap_err();
        assert_eq!(
            starts.load(Ordering::SeqCst),
            offset + 2,
            "new teammate can reach the test factory only after recovery"
        );
    }
    assert!(!allocations[0].repository_root.join("feature.txt").exists());
}

/// Opt-in rendered verification against the actual API and built AionUI. All
/// data/repositories are temporary; no real provider is launched by this fixture.
#[tokio::test]
#[ignore = "manual browser verification: build apps/aionui first; stop with Ctrl+C"]
async fn serve_worktree_browser_fixture() {
    let (root, app, services, _token, _csrf, project) = fixture().await;
    let allocations = seed_team(&services, &project, &root.path().join("project")).await;
    if std::env::var("AIONUI_WORKTREE_FIXTURE_INTERRUPTED").as_deref() == Ok("1") {
        seed_interrupted_merge(&services, &project, root.path(), &allocations).await;
        services.project_service.recover_integration_journal().await.unwrap();
    }
    use aionui_db::{IProjectStore, IWorktreeStore, SqliteProjectStore};
    let old_path = root.path().join("former-project");
    let old_repo = git2::Repository::init(&old_path).unwrap();
    std::fs::write(old_path.join("README.md"), "preserved old project\n").unwrap();
    commit_files(&old_repo, "original work");
    let old_project = services
        .project_service
        .resolve_existing(
            "system_default_user",
            aionui_project::canonical::to_file_uri(&old_path).unwrap(),
        )
        .await
        .unwrap()
        .project
        .project_id;
    services
        .project_service
        .allocate_conversation_worktree(
            "system_default_user",
            old_path.clone(),
            old_project.clone(),
            "former-chat".into(),
        )
        .await
        .unwrap();
    let store = SqliteProjectStore::new(services.database.pool().clone());
    store.delete_project("system_default_user", &old_project).await.unwrap();
    store
        .record_worktree_issue(&aionui_db::WorktreeRecoveryIssue {
            user_id: "system_default_user".into(),
            conversation_id: "unverified-legacy".into(),
            project_id: Some(old_project),
            agent_name: Some("Former teammate".into()),
            reported_path: Some(old_path.to_string_lossy().into_owned()),
            error_code: "worktree_metadata_incomplete".into(),
            created_at: 1,
            checked_at: 1,
            resolved_at: None,
        })
        .await
        .unwrap();
    let renderer = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../apps/aionui/out/renderer");
    assert!(renderer.join("index.html").is_file(), "build the renderer first");
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    eprintln!(
        "Worktree browser fixture: http://{}; project={project}; login admin / TestPassword!42",
        listener.local_addr().unwrap()
    );
    axum::serve(
        listener,
        app.fallback_service(tower_http::services::ServeDir::new(renderer)),
    )
    .with_graceful_shutdown(async {
        tokio::signal::ctrl_c().await.unwrap();
    })
    .await
    .unwrap();
}
