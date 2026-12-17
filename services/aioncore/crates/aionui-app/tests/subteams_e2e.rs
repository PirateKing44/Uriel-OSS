//! Full application contracts; deterministic fixture assistant, no paid prompts.
mod common;
use aionui_app::{AppConfig, AppServices, create_router};
use aionui_db::{ITeamRepository, IWorktreeStore, SqliteProjectStore, SqliteTeamRepository, SubteamRecord};
use axum::{
    Router,
    body::Body,
    http::{Request, StatusCode},
};
use common::{body_json, get_request, get_with_token, json_with_token, setup_and_login};
use serde_json::{Value, json};
use tempfile::TempDir;
use tower::ServiceExt;
const USER: &str = "system_default_user";

async fn request(app: &Router, req: Request<Body>, status: StatusCode) -> Value {
    let path = req.uri().path().to_owned();
    let response = app.clone().oneshot(req).await.unwrap();
    let actual = response.status();
    let value = body_json(response).await;
    assert_eq!(actual, status, "{value}");
    if !status.is_success() {
        let expected_code = match status {
            StatusCode::UNAUTHORIZED => "UNAUTHORIZED",
            StatusCode::FORBIDDEN => "CSRF_INVALID",
            StatusCode::CONFLICT => "CONFLICT",
            StatusCode::NOT_FOUND if path.starts_with("/api/projects/") => "worktree_unavailable",
            StatusCode::NOT_FOUND => "NOT_FOUND",
            StatusCode::BAD_REQUEST if path.ends_with("/approve") => "approval_required",
            StatusCode::BAD_REQUEST => "BAD_REQUEST",
            _ => panic!("Add an explicit expected error-code contract for {path}"),
        };
        assert_eq!(value["code"], expected_code, "{value}");
    }
    value["data"].clone()
}

#[tokio::test]
async fn dynamically_added_child_member_keeps_the_original_snapshot_after_main_advances() {
    let (root, app, services, token, csrf, parent) = fixture().await;
    let id = parent["id"].as_str().unwrap();
    let child = request(
        &app,
        json_with_token(
            "POST",
            &format!("/api/teams/{id}/subteams"),
            body("request-dynamic"),
            &token,
            &csrf,
        ),
        StatusCode::CREATED,
    )
    .await;
    std::fs::write(root.path().join("project/later.txt"), "later main change").unwrap();
    commit(&root.path().join("project"), "later main checkpoint");
    let added = request(
        &app,
        json_with_token(
            "POST",
            &format!("/api/teams/{}/agents", child["id"].as_str().unwrap()),
            json!({"name":"Later worker","role":"teammate","model":"sonnet","assistant_id":"subteam-fixture"}),
            &token,
            &csrf,
        ),
        StatusCode::CREATED,
    )
    .await;
    let record = SqliteProjectStore::new(services.database.pool().clone())
        .get_worktree(USER, added["conversation_id"].as_str().unwrap())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(record.base_commit, child["subteam"]["base_commit"].as_str().unwrap());
    assert!(!std::path::Path::new(&record.worktree_path).join("later.txt").exists());
}
fn commit(path: &std::path::Path, name: &str) -> String {
    let repo = git2::Repository::open(path).unwrap();
    let mut index = repo.index().unwrap();
    index.add_all(["*"], git2::IndexAddOption::DEFAULT, None).unwrap();
    index.write().unwrap();
    let tree = repo.find_tree(index.write_tree().unwrap()).unwrap();
    let sig = git2::Signature::now("Fixture", "fixture@example.invalid").unwrap();
    let parent = repo.head().ok().and_then(|h| h.peel_to_commit().ok());
    repo.commit(
        Some("HEAD"),
        &sig,
        &sig,
        name,
        &tree,
        &parent.iter().collect::<Vec<_>>(),
    )
    .unwrap()
    .to_string()
}

async fn configure_fixture_assistant(app: &Router, services: &AppServices, token: &str, csrf: &str) {
    let exe = std::env::current_exe().unwrap().to_string_lossy().into_owned();
    sqlx::query("UPDATE agent_metadata SET agent_source='custom',agent_source_info=?,command=?,args='[]',env='[]' WHERE agent_id='2d23ff1c'")
        .bind(json!({"binary_name":exe}).to_string()).bind(&exe).execute(services.database.pool()).await.unwrap();
    services.agent_registry.reload_one("2d23ff1c").await.unwrap();
    request(
        app,
        json_with_token(
            "POST",
            "/api/assistants",
            json!({"id":"subteam-fixture","name":"Fixture","agent_id":"2d23ff1c"}),
            token,
            csrf,
        ),
        StatusCode::CREATED,
    )
    .await;
}

async fn fixture() -> (TempDir, Router, AppServices, String, String, Value) {
    let _ = tracing_subscriber::fmt()
        .with_env_filter("warn")
        .with_test_writer()
        .try_init();
    let root = TempDir::new().unwrap();
    let config = AppConfig {
        data_dir: root.path().join("data"),
        work_dir: root.path().join("work"),
        ..Default::default()
    };
    let services = AppServices::from_config(aionui_db::init_database_memory().await.unwrap(), &config)
        .await
        .unwrap();
    let mut app = create_router(&services).await.unwrap();
    let (token, csrf) = setup_and_login(&mut app, &services, "admin", "TestPassword!42").await;
    let repo = root.path().join("project");
    std::fs::create_dir(&repo).unwrap();
    git2::Repository::init_opts(&repo, git2::RepositoryInitOptions::new().initial_head("main")).unwrap();
    std::fs::write(repo.join("README.md"), "fixture\n").unwrap();
    commit(&repo, "base");
    configure_fixture_assistant(&app, &services, &token, &csrf).await;
    let parent = request(
        &app,
        json_with_token(
            "POST",
            "/api/teams",
            json!({"name":"Test parent","workspace":repo,"workspace_mode":"isolated","agents":[
                {"name":"Leader","role":"lead","model":"claude","assistant_id":"subteam-fixture"},
                {"name":"Worker","role":"teammate","model":"sonnet","assistant_id":"subteam-fixture"}
            ]}),
            &token,
            &csrf,
        ),
        StatusCode::CREATED,
    )
    .await;
    (root, app, services, token, csrf, parent)
}

#[tokio::test]
async fn multi_root_team_and_subteam_receive_one_worktree_per_repository() {
    let root = TempDir::new().unwrap();
    let config = AppConfig {
        data_dir: root.path().join("data"),
        work_dir: root.path().join("work"),
        ..Default::default()
    };
    let services = AppServices::from_config(aionui_db::init_database_memory().await.unwrap(), &config)
        .await
        .unwrap();
    let mut app = create_router(&services).await.unwrap();
    let (token, csrf) = setup_and_login(&mut app, &services, "admin", "TestPassword!42").await;
    configure_fixture_assistant(&app, &services, &token, &csrf).await;

    let collection = root.path().join("Uriel");
    for name in ["frontend", "services/backend"] {
        let repository = collection.join(name);
        std::fs::create_dir_all(&repository).unwrap();
        git2::Repository::init_opts(&repository, git2::RepositoryInitOptions::new().initial_head("main")).unwrap();
        std::fs::write(repository.join("README.md"), format!("{name}\n")).unwrap();
        commit(&repository, "base");
    }
    std::fs::write(collection.join("WORKSPACE-NOTES.md"), "shared reference\n").unwrap();

    let parent = request(
        &app,
        json_with_token(
            "POST",
            "/api/teams",
            json!({"name":"Uriel multi-root","workspace":collection,"workspace_mode":"isolated","agents":[
                {"name":"Leader","role":"lead","model":"claude","assistant_id":"subteam-fixture"},
                {"name":"Worker","role":"teammate","model":"sonnet","assistant_id":"subteam-fixture"}
            ]}),
            &token,
            &csrf,
        ),
        StatusCode::CREATED,
    )
    .await;
    let store = SqliteProjectStore::new(services.database.pool().clone());
    for member in parent["assistants"].as_array().unwrap() {
        let conversation = member["conversation_id"].as_str().unwrap();
        let records = store.get_worktrees(USER, conversation).await.unwrap();
        assert_eq!(records.len(), 2);
        let row = services
            .conversation_repo
            .get(USER, conversation)
            .await
            .unwrap()
            .unwrap();
        let extra: Value = serde_json::from_str(&row.extra).unwrap();
        assert_eq!(extra["workspace_kind"], "multi_root");
        assert_eq!(extra["worktrees"].as_array().unwrap().len(), 2);
        let workspace = std::path::Path::new(extra["workspace"].as_str().unwrap());
        assert!(workspace.join("frontend/README.md").is_file());
        assert!(workspace.join("services/backend/README.md").is_file());
        assert_eq!(
            std::fs::read_to_string(workspace.join("WORKSPACE-NOTES.md")).unwrap(),
            "shared reference\n"
        );
    }

    let team_row = SqliteTeamRepository::new(services.database.pool().clone())
        .get_team(USER, parent["id"].as_str().unwrap())
        .await
        .unwrap()
        .unwrap();
    let project = team_row.project_id.unwrap();
    let inventory = request(
        &app,
        get_with_token(&format!("/api/projects/{project}/worktrees"), &token),
        StatusCode::OK,
    )
    .await;
    assert_eq!(inventory.as_array().unwrap().len(), 4);
    assert!(inventory.as_array().unwrap().iter().all(|record| {
        record.get("repository_id").is_some()
            && record.get("repository_name").is_some()
            && record.get("repository_root").is_none()
    }));

    let child = request(
        &app,
        json_with_token(
            "POST",
            &format!("/api/teams/{}/subteams", parent["id"].as_str().unwrap()),
            body("multi-root-child"),
            &token,
            &csrf,
        ),
        StatusCode::CREATED,
    )
    .await;
    let parent_lead = parent["assistants"][0]["conversation_id"].as_str().unwrap();
    let parent_bases = store
        .get_worktrees(USER, parent_lead)
        .await
        .unwrap()
        .into_iter()
        .map(|record| (record.repository_root, record.head_commit.unwrap()))
        .collect::<std::collections::BTreeMap<_, _>>();
    for member in child["assistants"].as_array().unwrap() {
        let records = store
            .get_worktrees(USER, member["conversation_id"].as_str().unwrap())
            .await
            .unwrap();
        assert_eq!(records.len(), 2);
        for record in records {
            assert_eq!(Some(&record.base_commit), parent_bases.get(&record.repository_root));
        }
    }

    let parent_frontend = store
        .get_worktrees(USER, parent_lead)
        .await
        .unwrap()
        .into_iter()
        .find(|record| record.repository_root.ends_with("/frontend"))
        .unwrap();
    std::fs::write(
        std::path::Path::new(&parent_frontend.worktree_path).join("parent-later.txt"),
        "newer parent work\n",
    )
    .unwrap();
    commit(
        std::path::Path::new(&parent_frontend.worktree_path),
        "newer parent frontend checkpoint",
    );
    let later = request(
        &app,
        json_with_token(
            "POST",
            &format!("/api/teams/{}/agents", child["id"].as_str().unwrap()),
            json!({"name":"Later multi-root worker","role":"teammate","model":"sonnet","assistant_id":"subteam-fixture"}),
            &token,
            &csrf,
        ),
        StatusCode::CREATED,
    )
    .await;
    let later_records = store
        .get_worktrees(USER, later["conversation_id"].as_str().unwrap())
        .await
        .unwrap();
    assert_eq!(later_records.len(), 2);
    for record in later_records {
        assert_eq!(Some(&record.base_commit), parent_bases.get(&record.repository_root));
        if record.repository_root.ends_with("/frontend") {
            assert!(
                !std::path::Path::new(&record.worktree_path)
                    .join("parent-later.txt")
                    .exists()
            );
        }
    }
}
fn body(key: &str) -> Value {
    json!({"request_id":key,"name":"Independent work","brief":"Review this isolated fixture only. Do not modify the parent."})
}

#[tokio::test]
async fn subteam_creation_is_isolated_idempotent_and_pins_the_parent_commit() {
    let (root, app, services, token, csrf, parent) = fixture().await;
    let id = parent["id"].as_str().unwrap();
    let url = format!("/api/teams/{id}/subteams");
    let store = SqliteProjectStore::new(services.database.pool().clone());
    let lead = parent["assistants"][0]["conversation_id"].as_str().unwrap();
    let leader = store.get_worktree(USER, lead).await.unwrap().unwrap();
    let _parent_turn = services
        .conversation_runtime_state
        .try_claim_turn(lead, "parent-active")
        .unwrap();
    std::fs::write(
        std::path::Path::new(&leader.worktree_path).join("parent.txt"),
        "committed parent output",
    )
    .unwrap();
    let start = commit(std::path::Path::new(&leader.worktree_path), "parent checkpoint");
    std::fs::write(
        std::path::Path::new(&leader.worktree_path).join("dirty.txt"),
        "must not copy",
    )
    .unwrap();
    let source_repo = git2::Repository::open(root.path().join("project")).unwrap();
    let source_head = source_repo.head().unwrap().peel_to_commit().unwrap();
    source_repo.branch("other-checkout", &source_head, false).unwrap();
    source_repo.set_head("refs/heads/other-checkout").unwrap();
    services
        .conversation_service
        .update_extra(
            USER,
            lead,
            json!({"session_mode":"old-mode","current_mode_id":"old-mode","thought_level":"low","access_token":"fixture-never-copy","acp_session_id":"old-provider-session"}),
        )
        .await
        .unwrap();
    let mut events = services.event_bus.subscribe();
    sqlx::query("UPDATE conversation_assistant_snapshots SET resolved_permission_value='plan',resolved_thought_level_value='high',resolved_model_id='switched-model' WHERE conversation_id=?").bind(lead).execute(services.database.pool()).await.unwrap();
    let child = request(
        &app,
        json_with_token("POST", &url, body("request-0001"), &token, &csrf),
        StatusCode::CREATED,
    )
    .await;
    let retry = request(
        &app,
        json_with_token("POST", &url, body("request-0001"), &token, &csrf),
        StatusCode::CREATED,
    )
    .await;
    assert_eq!(child["id"], retry["id"]);
    assert_eq!(child["subteam"]["base_commit"], start);
    assert_eq!(child["subteam"]["parent_team_id"], id);
    let mut created = Vec::new();
    while let Ok(event) = events.try_recv() {
        if event.name == "team.created" {
            created.push(event);
        }
    }
    assert_eq!(created.len(), 1, "idempotent retry must not rebroadcast creation");
    assert_eq!(created[0].data["user_id"], USER);
    assert_eq!(created[0].data["team_id"], child["id"]);
    for member in child["assistants"].as_array().unwrap() {
        let conversation = member["conversation_id"].as_str().unwrap();
        assert!(
            !parent["assistants"]
                .as_array()
                .unwrap()
                .iter()
                .any(|a| a["conversation_id"] == conversation)
        );
        let worktree = store.get_worktree(USER, conversation).await.unwrap().unwrap();
        assert_eq!(worktree.base_commit, start);
        assert_eq!(worktree.base_ref, "refs/heads/main");
        assert!(
            std::path::Path::new(&worktree.worktree_path)
                .join("parent.txt")
                .exists()
        );
        assert!(!std::path::Path::new(&worktree.worktree_path).join("dirty.txt").exists());
    }
    let child_lead = child["assistants"][0]["conversation_id"].as_str().unwrap();
    let child_turn = services
        .conversation_runtime_state
        .try_claim_turn(child_lead, "child-active")
        .unwrap();
    drop(child_turn);
    assert_eq!(
        services.conversation_runtime_state.active_turn_id_for(lead).as_deref(),
        Some("parent-active")
    );
    let row = services.conversation_repo.get(USER, child_lead).await.unwrap().unwrap();
    let extra: Value = serde_json::from_str(&row.extra).unwrap();
    assert_eq!(extra["session_mode"], "plan");
    assert_eq!(extra["thought_level"], "high");
    assert_eq!(extra["current_model_id"], "switched-model");
    let snapshot = services
        .conversation_repo
        .get_assistant_snapshot(USER, child_lead)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(snapshot.resolved_permission_value.as_deref(), Some("plan"));
    assert_eq!(snapshot.resolved_thought_level_value.as_deref(), Some("high"));
    assert!(extra.get("access_token").is_none());
    assert!(extra.get("acp_session_id").is_none());
    assert!(
        extra["preset_context"]
            .as_str()
            .unwrap()
            .contains("Review this isolated fixture only")
    );
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM messages")
        .fetch_one(services.database.pool())
        .await
        .unwrap();
    assert_eq!(count, 0, "creating a child must not prompt either team");
    assert!(!root.path().join("project/parent.txt").exists());
    let repo = git2::Repository::open(&leader.worktree_path).unwrap();
    assert_eq!(repo.head().unwrap().target().unwrap().to_string(), start);
    assert!(std::path::Path::new(&leader.worktree_path).join("dirty.txt").exists());
}

#[tokio::test]
async fn failed_intent_without_allocated_artifacts_retries_with_the_same_child_identity() {
    let (_root, app, services, token, csrf, parent) = fixture().await;
    let parent_id = parent["id"].as_str().unwrap();
    let lead = parent["assistants"][0]["conversation_id"].as_str().unwrap();
    let base = SqliteProjectStore::new(services.database.pool().clone())
        .get_worktree(USER, lead)
        .await
        .unwrap()
        .unwrap();
    let child_id = "retry-child-without-artifacts";
    let now = aionui_common::now_ms();
    let team_repo = SqliteTeamRepository::new(services.database.pool().clone());
    team_repo
        .claim_subteam(&SubteamRecord {
            child_team_id: child_id.into(),
            parent_team_id: parent_id.into(),
            user_id: USER.into(),
            project_id: base.project_id.clone(),
            request_id: "request-safe-retry".into(),
            name: "Independent work".into(),
            brief: "Review this isolated fixture only. Do not modify the parent.".into(),
            base_ref: base.base_ref,
            base_commit: base.head_commit.unwrap(),
            base_commits_json: None,
            state: "provisioning".into(),
            created_at: now,
            updated_at: now,
        })
        .await
        .unwrap();
    team_repo.finish_subteam(USER, child_id, "failed").await.unwrap();

    let child = request(
        &app,
        json_with_token(
            "POST",
            &format!("/api/teams/{parent_id}/subteams"),
            json!({
                "request_id":"request-safe-retry",
                "name":"Independent work",
                "brief":"Review this isolated fixture only. Do not modify the parent."
            }),
            &token,
            &csrf,
        ),
        StatusCode::CREATED,
    )
    .await;

    assert_eq!(child["id"], child_id);
    assert_eq!(child["subteam"]["state"], "ready");
}

#[tokio::test]
async fn incomplete_creation_is_visible_and_blocks_runtime_and_duplicate_retries() {
    let (_root, app, services, token, csrf, parent) = fixture().await;
    let id = parent["id"].as_str().unwrap();
    let url = format!("/api/teams/{id}/subteams");
    let child = request(
        &app,
        json_with_token("POST", &url, body("request-interrupted"), &token, &csrf),
        StatusCode::CREATED,
    )
    .await;
    let child_id = child["id"].as_str().unwrap();
    let conversation = child["assistants"][0]["conversation_id"].as_str().unwrap();
    // Fault injection: persisted intent after a process interruption, with
    // already-created conversations/worktrees. Never auto-replay the request.
    sqlx::query("UPDATE subteams SET state='provisioning' WHERE child_team_id=?")
        .bind(child_id)
        .execute(services.database.pool())
        .await
        .unwrap();
    let restarted_router = create_router(&services).await.unwrap();
    request(
        &restarted_router,
        json_with_token("POST", &url, body("request-interrupted"), &token, &csrf),
        StatusCode::CONFLICT,
    )
    .await;
    assert!(matches!(
        services
            .project_service
            .validate_runtime_worktree(USER, conversation)
            .await,
        Err(aionui_project::WorktreeError::OwnershipMismatch)
    ));
    let inventory = request(&restarted_router, get_with_token(&url, &token), StatusCode::OK).await;
    assert_eq!(inventory.as_array().unwrap().len(), 1);
    assert_eq!(inventory[0]["state"], "provisioning");
    let repo = SqliteTeamRepository::new(services.database.pool().clone());
    repo.finish_subteam(USER, child_id, "failed").await.unwrap();
    request(
        &restarted_router,
        json_with_token("POST", &url, body("request-interrupted"), &token, &csrf),
        StatusCode::CONFLICT,
    )
    .await;
    let record = SqliteProjectStore::new(services.database.pool().clone())
        .get_worktree(USER, conversation)
        .await
        .unwrap()
        .unwrap();
    assert!(std::path::Path::new(&record.worktree_path).exists());
}

#[tokio::test]
async fn child_handoff_rejects_unauthorized_dirty_and_sibling_destinations() {
    let (_root, mut app, services, token, csrf, parent) = fixture().await;
    let parent_id = parent["id"].as_str().unwrap();
    let url = format!("/api/teams/{parent_id}/subteams");
    let child = request(
        &app,
        json_with_token("POST", &url, body("request-source"), &token, &csrf),
        StatusCode::CREATED,
    )
    .await;
    let sibling = request(
        &app,
        json_with_token("POST", &url, body("request-sibling"), &token, &csrf),
        StatusCode::CREATED,
    )
    .await;
    let source = child["assistants"][0]["conversation_id"].as_str().unwrap();
    let target = sibling["assistants"][0]["conversation_id"].as_str().unwrap();
    let child_id = child["id"].as_str().unwrap();
    let project = child["subteam"]["project_id"].as_str().unwrap();
    let handoff = format!("/api/teams/{child_id}/handoff");
    let mut unauthorized = json_with_token("POST", &handoff, json!({"summary":"Review"}), &token, &csrf);
    unauthorized.headers_mut().remove("authorization");
    request(&app, unauthorized, StatusCode::UNAUTHORIZED).await;
    let mut invalid_csrf = json_with_token("POST", &handoff, json!({"summary":"Review"}), &token, &csrf);
    invalid_csrf.headers_mut().remove("x-csrf-token");
    request(&app, invalid_csrf, StatusCode::FORBIDDEN).await;
    let (foreign, foreign_csrf) = setup_and_login(&mut app, &services, "other", "TestPassword!43").await;
    request(
        &app,
        json_with_token("POST", &handoff, json!({"summary":"Review"}), &foreign, &foreign_csrf),
        StatusCode::NOT_FOUND,
    )
    .await;
    request(
        &app,
        json_with_token(
            "POST",
            &format!("/api/projects/{project}/integrations/review"),
            json!({"source_conversation_id":source,"target_conversation_id":target}),
            &token,
            &csrf,
        ),
        StatusCode::NOT_FOUND,
    )
    .await;
    let record = SqliteProjectStore::new(services.database.pool().clone())
        .get_worktree(USER, source)
        .await
        .unwrap()
        .unwrap();
    std::fs::write(
        std::path::Path::new(&record.worktree_path).join("dirty.txt"),
        "unfinished",
    )
    .unwrap();
    request(
        &app,
        json_with_token("POST", &handoff, json!({"summary":"Review"}), &token, &csrf),
        StatusCode::BAD_REQUEST,
    )
    .await;
    assert!(
        SqliteTeamRepository::new(services.database.pool().clone())
            .list_tasks(USER, parent_id)
            .await
            .unwrap()
            .is_empty()
    );
}

#[tokio::test]
async fn subteams_enforce_auth_csrf_ownership_depth_and_request_identity() {
    let (_root, mut app, services, token, csrf, parent) = fixture().await;
    let id = parent["id"].as_str().unwrap();
    let url = format!("/api/teams/{id}/subteams");
    request(&app, get_request(&url), StatusCode::UNAUTHORIZED).await;
    let mut invalid_csrf = json_with_token("POST", &url, body("request-0002"), &token, &csrf);
    invalid_csrf
        .headers_mut()
        .insert("x-csrf-token", "wrong".parse().unwrap());
    request(&app, invalid_csrf, StatusCode::FORBIDDEN).await;
    let (foreign, fcsrf) = setup_and_login(&mut app, &services, "foreign", "TestPassword!43").await;
    request(
        &app,
        json_with_token("POST", &url, body("request-0002"), &foreign, &fcsrf),
        StatusCode::NOT_FOUND,
    )
    .await;
    let child = request(
        &app,
        json_with_token("POST", &url, body("request-0002"), &token, &csrf),
        StatusCode::CREATED,
    )
    .await;
    let mut different = body("request-0002");
    different["name"] = json!("different");
    request(
        &app,
        json_with_token("POST", &url, different, &token, &csrf),
        StatusCode::CONFLICT,
    )
    .await;
    let nested = format!("/api/teams/{}/subteams", child["id"].as_str().unwrap());
    request(
        &app,
        json_with_token("POST", &nested, body("request-0003"), &token, &csrf),
        StatusCode::BAD_REQUEST,
    )
    .await;
    for key in ["request-0003", "request-0004"] {
        request(
            &app,
            json_with_token("POST", &url, body(key), &token, &csrf),
            StatusCode::CREATED,
        )
        .await;
    }
    request(
        &app,
        json_with_token("POST", &url, body("request-0005"), &token, &csrf),
        StatusCode::CONFLICT,
    )
    .await;
}

#[tokio::test]
async fn child_handoff_does_not_prompt_parent_and_only_parent_leader_can_receive_integration() {
    let (root, app, services, token, csrf, parent) = fixture().await;
    let id = parent["id"].as_str().unwrap();
    let child = request(
        &app,
        json_with_token(
            "POST",
            &format!("/api/teams/{id}/subteams"),
            body("request-0006"),
            &token,
            &csrf,
        ),
        StatusCode::CREATED,
    )
    .await;
    let child_id = child["id"].as_str().unwrap();
    let source = child["assistants"][0]["conversation_id"].as_str().unwrap();
    let target = parent["assistants"][0]["conversation_id"].as_str().unwrap();
    let project = child["subteam"]["project_id"].as_str().unwrap();
    let store = SqliteProjectStore::new(services.database.pool().clone());
    let record = store.get_worktree(USER, source).await.unwrap().unwrap();
    std::fs::write(
        std::path::Path::new(&record.worktree_path).join("child.txt"),
        "child result",
    )
    .unwrap();
    commit(std::path::Path::new(&record.worktree_path), "child output");
    let url = format!("/api/teams/{child_id}/handoff");
    let handoff = request(
        &app,
        json_with_token(
            "POST",
            &url,
            json!({"summary":"Fixture output; tests not claimed."}),
            &token,
            &csrf,
        ),
        StatusCode::OK,
    )
    .await;
    let retry = request(
        &app,
        json_with_token(
            "POST",
            &url,
            json!({"summary":"Fixture output; tests not claimed."}),
            &token,
            &csrf,
        ),
        StatusCode::OK,
    )
    .await;
    assert_eq!(handoff["id"], retry["id"]);
    assert_eq!(handoff["team_id"], id);
    let repo = SqliteTeamRepository::new(services.database.pool().clone());
    assert!(repo.list_messages_by_team(id, 100).await.unwrap().is_empty());
    let review_url = format!("/api/projects/{project}/integrations/review");
    request(
        &app,
        json_with_token(
            "POST",
            &review_url,
            json!({"source_conversation_id":source,"target_conversation_id":null}),
            &token,
            &csrf,
        ),
        StatusCode::NOT_FOUND,
    )
    .await;
    let review = request(
        &app,
        json_with_token(
            "POST",
            &review_url,
            json!({"source_conversation_id":source,"target_conversation_id":target}),
            &token,
            &csrf,
        ),
        StatusCode::OK,
    )
    .await;
    let receipt = review["receipt"]["integration_id"].as_str().unwrap();
    let apply = format!("/api/projects/{project}/integrations/{receipt}/approve");
    request(
        &app,
        json_with_token("POST", &apply, json!({"approved":false}), &token, &csrf),
        StatusCode::BAD_REQUEST,
    )
    .await;
    request(
        &app,
        json_with_token("POST", &apply, json!({"approved":true}), &token, &csrf),
        StatusCode::OK,
    )
    .await;
    let target = store.get_worktree(USER, target).await.unwrap().unwrap();
    assert!(std::path::Path::new(&target.worktree_path).join("child.txt").exists());
    assert!(!root.path().join("project/child.txt").exists());
    let status = request(
        &app,
        get_with_token(&format!("/api/projects/{project}/worktrees"), &token),
        StatusCode::OK,
    )
    .await;
    assert_eq!(
        status
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["conversation_id"] == source)
            .unwrap()["parent_team_id"],
        id
    );
}
