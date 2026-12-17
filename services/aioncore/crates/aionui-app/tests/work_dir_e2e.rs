//! Integration tests verifying that --work-dir is used for conversation workspace creation.

use aionui_api_types::CreateConversationRequest;
use aionui_app::{AppConfig, AppServices, build_conversation_state};
use aionui_common::AgentType;
use git2::{IndexAddOption, Repository, Signature};

fn initialize_git_repository(path: &std::path::Path) {
    let repository = Repository::init(path).unwrap();
    std::fs::write(path.join("README.md"), "baseline\n").unwrap();
    let mut index = repository.index().unwrap();
    index.add_all(["README.md"], IndexAddOption::DEFAULT, None).unwrap();
    index.write().unwrap();
    let tree_id = index.write_tree().unwrap();
    let tree = repository.find_tree(tree_id).unwrap();
    let signature = Signature::now("C+C Tests", "tests@command-center.local").unwrap();
    repository
        .commit(Some("HEAD"), &signature, &signature, "initial", &tree, &[])
        .unwrap();
}

#[tokio::test]
async fn conversation_workspace_uses_work_dir() {
    let data_dir = tempfile::TempDir::new().unwrap();
    let work_dir = tempfile::TempDir::new().unwrap();

    let db = aionui_db::init_database_memory().await.unwrap();
    let config = AppConfig {
        data_dir: data_dir.path().to_path_buf(),
        work_dir: work_dir.path().to_path_buf(),
        local: true,
        ..Default::default()
    };
    let services = AppServices::from_config(db, &config).await.unwrap();
    let state = build_conversation_state(&services, None, None);

    let request = CreateConversationRequest {
        r#type: Some(AgentType::Acp),
        name: Some("test".to_string()),
        model: None,
        assistant: None,
        source: None,
        channel_chat_id: None,
        extra: serde_json::json!({}),
    };
    let response = state.service.create("system_default_user", request).await.unwrap();

    let workspace = response.extra.get("workspace").and_then(|v| v.as_str()).unwrap();
    assert!(
        workspace.starts_with(work_dir.path().to_str().unwrap()),
        "workspace should be under work_dir, got: {workspace}"
    );
    assert!(
        !workspace.starts_with(data_dir.path().to_str().unwrap()),
        "workspace should NOT be under data_dir, got: {workspace}"
    );
}

#[tokio::test]
async fn user_specified_workspace_is_not_overridden() {
    let data_dir = tempfile::TempDir::new().unwrap();
    let work_dir = tempfile::TempDir::new().unwrap();
    let custom_workspace = tempfile::TempDir::new().unwrap();

    let db = aionui_db::init_database_memory().await.unwrap();
    let config = AppConfig {
        data_dir: data_dir.path().to_path_buf(),
        work_dir: work_dir.path().to_path_buf(),
        local: true,
        ..Default::default()
    };
    let services = AppServices::from_config(db, &config).await.unwrap();
    let state = build_conversation_state(&services, None, None);

    let request = CreateConversationRequest {
        r#type: Some(AgentType::Acp),
        name: Some("test".to_string()),
        model: None,
        assistant: None,
        source: None,
        channel_chat_id: None,
        extra: serde_json::json!({
            "workspace": custom_workspace.path().to_str().unwrap()
        }),
    };
    let response = state.service.create("system_default_user", request).await.unwrap();

    let workspace = response.extra.get("workspace").and_then(|v| v.as_str()).unwrap();
    assert!(
        workspace.starts_with(custom_workspace.path().to_str().unwrap()),
        "workspace should use user-specified path, got: {workspace}"
    );
}

#[tokio::test]
async fn workspace_defaults_to_data_dir_when_work_dir_equals_data_dir() {
    let data_dir = tempfile::TempDir::new().unwrap();

    let db = aionui_db::init_database_memory().await.unwrap();
    let config = AppConfig {
        data_dir: data_dir.path().to_path_buf(),
        work_dir: data_dir.path().to_path_buf(),
        local: true,
        ..Default::default()
    };
    let services = AppServices::from_config(db, &config).await.unwrap();
    let state = build_conversation_state(&services, None, None);

    let request = CreateConversationRequest {
        r#type: Some(AgentType::Acp),
        name: Some("test".to_string()),
        model: None,
        assistant: None,
        source: None,
        channel_chat_id: None,
        extra: serde_json::json!({}),
    };
    let response = state.service.create("system_default_user", request).await.unwrap();

    let workspace = response.extra.get("workspace").and_then(|v| v.as_str()).unwrap();
    assert!(
        workspace.starts_with(data_dir.path().to_str().unwrap()),
        "workspace should be under data_dir when work_dir == data_dir, got: {workspace}"
    );
}

#[tokio::test]
async fn worktree_mode_routes_the_conversation_to_an_isolated_linked_checkout() {
    let data_dir = tempfile::TempDir::new().unwrap();
    let work_dir = tempfile::TempDir::new().unwrap();
    let project_parent = tempfile::TempDir::new().unwrap();
    // A named folder so the readable branch/folder label is deterministic.
    let project = NamedProject(project_parent.path().join("SampleProject"));
    std::fs::create_dir(project.path()).unwrap();
    initialize_git_repository(project.path());

    let db = aionui_db::init_database_memory().await.unwrap();
    let config = AppConfig {
        data_dir: data_dir.path().to_path_buf(),
        work_dir: work_dir.path().to_path_buf(),
        local: true,
        ..Default::default()
    };
    let services = AppServices::from_config(db, &config).await.unwrap();
    let state = build_conversation_state(&services, None, None);

    let request = CreateConversationRequest {
        r#type: Some(AgentType::Acp),
        name: Some("isolated".to_string()),
        model: None,
        assistant: None,
        source: None,
        channel_chat_id: None,
        extra: serde_json::json!({
            "workspace": project.path().to_str().unwrap(),
            "workspace_mode": "worktree"
        }),
    };
    let response = state.service.create("system_default_user", request).await.unwrap();

    let workspace = response.extra["workspace"].as_str().unwrap();
    let expected_root = work_dir.path().canonicalize().unwrap().join("worktrees");
    assert!(workspace.starts_with(expected_root.to_str().unwrap()));
    assert_ne!(workspace, project.path().to_str().unwrap());
    assert_eq!(response.extra["workspace_mode"], "worktree");
    assert_eq!(
        response.extra["worktree"]["repository_root"],
        project.path().canonicalize().unwrap().to_string_lossy().as_ref()
    );
    assert!(response.project_id.is_some());

    let linked = Repository::open(workspace).unwrap();
    assert!(linked.is_worktree());
    assert_eq!(
        linked.head().unwrap().shorthand().unwrap(),
        format!("uriel/sample-project/{}", response.id)
    );
    assert!(
        workspace.ends_with(&format!("/sample-project-{}", response.id)),
        "worktree folder names the project, got: {workspace}"
    );
}

/// A fixed-name project folder inside a temporary parent (removed with it).
struct NamedProject(std::path::PathBuf);

impl NamedProject {
    fn path(&self) -> &std::path::Path {
        &self.0
    }
}

#[tokio::test]
async fn worktree_mode_uses_non_git_projects_in_place_without_initializing_them() {
    let data_dir = tempfile::TempDir::new().unwrap();
    let work_dir = tempfile::TempDir::new().unwrap();
    let project = tempfile::TempDir::new().unwrap();

    let db = aionui_db::init_database_memory().await.unwrap();
    let config = AppConfig {
        data_dir: data_dir.path().to_path_buf(),
        work_dir: work_dir.path().to_path_buf(),
        local: true,
        ..Default::default()
    };
    let services = AppServices::from_config(db, &config).await.unwrap();
    let state = build_conversation_state(&services, None, None);
    let request = CreateConversationRequest {
        r#type: Some(AgentType::Acp),
        name: Some("not git".to_string()),
        model: None,
        assistant: None,
        source: None,
        channel_chat_id: None,
        extra: serde_json::json!({
            "workspace": project.path().to_str().unwrap(),
            "workspace_mode": "worktree"
        }),
    };

    let response = state.service.create("system_default_user", request).await.unwrap();

    assert_eq!(response.extra["workspace"], project.path().to_str().unwrap());
    assert_eq!(response.extra["workspace_mode"], "shared");
    assert!(response.extra.get("worktree").is_none());
    assert!(!project.path().join(".git").exists());
}

#[tokio::test]
async fn a_new_chat_continues_on_the_same_worktree_branch() {
    let data_dir = tempfile::TempDir::new().unwrap();
    let work_dir = tempfile::TempDir::new().unwrap();
    let project_parent = tempfile::TempDir::new().unwrap();
    let project = NamedProject(project_parent.path().join("SampleProject"));
    std::fs::create_dir(project.path()).unwrap();
    initialize_git_repository(project.path());

    let db = aionui_db::init_database_memory().await.unwrap();
    let config = AppConfig {
        data_dir: data_dir.path().to_path_buf(),
        work_dir: work_dir.path().to_path_buf(),
        local: true,
        ..Default::default()
    };
    let services = AppServices::from_config(db, &config).await.unwrap();
    let state = build_conversation_state(&services, None, None);
    let user = "system_default_user";
    let request = CreateConversationRequest {
        r#type: Some(AgentType::Acp),
        name: Some("long task".to_string()),
        model: None,
        assistant: None,
        source: None,
        channel_chat_id: None,
        extra: serde_json::json!({
            "workspace": project.path().to_str().unwrap(),
            "workspace_mode": "worktree",
            "last_context_limit": 200000,
            "pinned": true
        }),
    };
    let old = state.service.create(user, request).await.unwrap();
    let workspace = old.extra["workspace"].as_str().unwrap().to_owned();
    let branch = old.extra["worktree"]["branch"].as_str().unwrap().to_owned();

    let next = state
        .service
        .continue_on_branch(
            user,
            &old.id,
            aionui_api_types::ContinueOnBranchRequest {
                name: Some("long task (continued)".into()),
            },
        )
        .await
        .unwrap();

    assert_ne!(next.id, old.id);
    assert_eq!(next.name, "long task (continued)");
    assert_eq!(next.extra["workspace"], workspace.as_str());
    assert_eq!(next.extra["workspace_mode"], "worktree");
    assert_eq!(next.extra["worktree"]["branch"], branch.as_str());
    assert_eq!(next.extra["continued_from"]["conversation_id"], old.id.as_str());
    assert!(
        next.extra.get("last_context_limit").is_none(),
        "context usage starts fresh"
    );
    assert!(next.extra.get("pinned").is_none());
    assert_eq!(next.project_id, old.project_id);
    let messages = state
        .service
        .list_messages(user, &next.id, Default::default())
        .await
        .unwrap();
    assert!(messages.items.is_empty(), "no history is copied");

    // The old chat keeps its folder as a shared-workspace chat.
    let old_after = state.service.get(user, &old.id).await.unwrap();
    assert_eq!(old_after.extra["workspace_mode"], "shared");
    assert_eq!(old_after.extra["workspace"], workspace.as_str());
    assert_eq!(old_after.extra["continued_in"]["conversation_id"], next.id.as_str());

    // The new chat owns the worktree and passes the runtime check.
    let records = services
        .project_service
        .recorded_worktrees(user, old.project_id.as_deref().unwrap())
        .await
        .unwrap();
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].conversation_id, next.id);
    assert_eq!(records[0].state, "ready");
    services
        .project_service
        .validate_runtime_worktree(user, &next.id)
        .await
        .unwrap();

    // Deleting the old chat must not remove the folder the new chat uses.
    state.service.delete(user, &old.id).await.unwrap();
    assert!(std::path::Path::new(&workspace).join("README.md").is_file());

    // A chat that no longer owns a branch cannot continue again.
    let shared = state
        .service
        .create(
            user,
            CreateConversationRequest {
                r#type: Some(AgentType::Acp),
                name: Some("shared".to_string()),
                model: None,
                assistant: None,
                source: None,
                channel_chat_id: None,
                extra: serde_json::json!({ "workspace": project.path().to_str().unwrap() }),
            },
        )
        .await
        .unwrap();
    let refused = state
        .service
        .continue_on_branch(user, &shared.id, Default::default())
        .await
        .unwrap_err();
    assert!(refused.to_string().contains("CONTINUE_NOT_WORKTREE"), "{refused}");
}
