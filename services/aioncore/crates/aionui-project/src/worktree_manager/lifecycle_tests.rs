use std::sync::Arc;

use aionui_db::{Database, IProjectStore, IWorktreeStore, SqliteProjectStore, init_database, init_database_memory};
use git2::Repository;
use tempfile::TempDir;

use crate::{ProjectService, WorkspaceAllocation, WorktreeAllocation, WorktreeError, WorktreeManager, canonical};

use super::manager::repository_id;
use super::tests::{commit_all, init_repository};

const USER: &str = "system_default_user";

pub(super) async fn service(db: &Database, root: &TempDir) -> (Arc<SqliteProjectStore>, ProjectService, String) {
    let store = Arc::new(SqliteProjectStore::new(db.pool().clone()));
    let service =
        ProjectService::new_with_worktree_root(store.clone(), root.path().join("temp"), root.path().join("worktrees"));
    let project = service
        .resolve_existing(USER, canonical::to_file_uri(&root.path().join("repo")).unwrap())
        .await
        .unwrap()
        .project
        .project_id;
    (store, service, project)
}

pub(super) async fn bind_conversation(db: &Database, a: &WorktreeAllocation) {
    let extra = serde_json::json!({"workspace_mode":"worktree", "workspace":a.worktree_path,
        "agent_id":"test-agent", "worktree": {"repository_root":a.repository_root,
        "path":a.worktree_path,"name":a.worktree_name,"branch":a.branch_name,
        "base_ref":a.base_ref,"base_commit":a.base_commit}});
    sqlx_insert_conversation(db, &a.conversation_id, &a.project_id, &extra.to_string()).await;
}

async fn bind_multi_root_conversation(db: &Database, workspace: &WorkspaceAllocation, project: &str, id: &str) {
    let worktrees = workspace
        .repositories
        .iter()
        .map(|repository| {
            let allocation = &repository.allocation;
            serde_json::json!({
                "relative_path": repository.relative_path,
                "repository_root": allocation.repository_root,
                "path": allocation.worktree_path,
                "name": allocation.worktree_name,
                "branch": allocation.branch_name,
                "base_ref": allocation.base_ref,
                "base_commit": allocation.base_commit,
            })
        })
        .collect::<Vec<_>>();
    let extra = serde_json::json!({
        "workspace_mode": "worktree",
        "workspace_kind": "multi_root",
        "workspace": workspace.workspace_path,
        "workspace_source_root": workspace.source_root,
        "agent_id": "test-agent",
        "worktrees": worktrees,
    });
    sqlx_insert_conversation(db, id, project, &extra.to_string()).await;
}

async fn sqlx_insert_conversation(db: &Database, id: &str, project: &str, extra: &str) {
    // Exercise real persisted legacy metadata; no hand-authored repository mocks.
    use aionui_db::models::ConversationRow;
    use aionui_db::{IConversationRepository, SqliteConversationRepository};
    let repo = SqliteConversationRepository::new(db.pool().clone());
    let row = ConversationRow {
        id: id.into(),
        user_id: USER.into(),
        name: "Trial agent".into(),
        r#type: "acp".into(),
        extra: extra.into(),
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
    };
    repo.create(&row).await.unwrap();
}

#[tokio::test]
async fn durable_allocation_retains_original_base_after_source_advances() {
    let root = TempDir::new().unwrap();
    let repo = init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (store, service, project) = service(&db, &root).await;
    let a = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project.clone(), "chat".into())
        .await
        .unwrap();
    std::fs::write(root.path().join("repo/next.txt"), "new main work").unwrap();
    commit_all(&repo, "advance source");
    let retry = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project, "chat".into())
        .await
        .unwrap();
    assert_eq!(retry.base_commit, a.base_commit);
    assert!(!retry.worktree_path.join("next.txt").exists());
    assert_eq!(store.get_worktree(USER, "chat").await.unwrap().unwrap().state, "ready");
}

#[tokio::test]
async fn multi_root_workspace_allocates_every_repository_and_preserves_layout() {
    let root = TempDir::new().unwrap();
    let collection = root.path().join("collection");
    let first = collection.join("alpha");
    let second = collection.join("nested/beta");
    init_repository(&first);
    init_repository(&second);
    std::fs::write(collection.join("NOTES.md"), "shared notes\n").unwrap();

    let db = init_database_memory().await.unwrap();
    let store = Arc::new(SqliteProjectStore::new(db.pool().clone()));
    let service =
        ProjectService::new_with_worktree_root(store.clone(), root.path().join("temp"), root.path().join("worktrees"));
    let project = service
        .resolve_existing(USER, canonical::to_file_uri(&collection).unwrap())
        .await
        .unwrap()
        .project
        .project_id;

    let workspace = service
        .allocate_team_workspace(USER, collection.clone(), project.clone(), "multi-chat".into(), None)
        .await
        .unwrap();

    assert!(workspace.multi_root);
    assert_eq!(workspace.repositories.len(), 2);
    assert_eq!(workspace.shared_paths, vec![std::path::PathBuf::from("NOTES.md")]);
    assert!(workspace.workspace_path.join("alpha/README.md").is_file());
    assert!(workspace.workspace_path.join("nested/beta/README.md").is_file());
    assert_eq!(
        std::fs::read_to_string(workspace.workspace_path.join("NOTES.md")).unwrap(),
        "shared notes\n"
    );
    assert!(workspace.workspace_path.join(".uriel-multi-root.json").is_file());
    assert_eq!(store.get_worktrees(USER, "multi-chat").await.unwrap().len(), 2);

    let retry = service
        .allocate_team_workspace(USER, collection, project, "multi-chat".into(), None)
        .await
        .unwrap();
    assert_eq!(retry.workspace_path, workspace.workspace_path);
    assert!(retry.repositories.iter().all(|repository| repository.allocation.reused));
    assert_eq!(store.get_worktrees(USER, "multi-chat").await.unwrap().len(), 2);
}

#[tokio::test]
async fn multi_root_runtime_validation_checks_every_repository() {
    let root = TempDir::new().unwrap();
    let collection = root.path().join("collection");
    init_repository(&collection.join("alpha"));
    init_repository(&collection.join("beta"));
    let db = init_database_memory().await.unwrap();
    let store = Arc::new(SqliteProjectStore::new(db.pool().clone()));
    let service =
        ProjectService::new_with_worktree_root(store, root.path().join("temp"), root.path().join("worktrees"));
    let project = service
        .resolve_existing(USER, canonical::to_file_uri(&collection).unwrap())
        .await
        .unwrap()
        .project
        .project_id;
    let workspace = service
        .allocate_team_workspace(USER, collection, project.clone(), "multi-runtime".into(), None)
        .await
        .unwrap();
    bind_multi_root_conversation(&db, &workspace, &project, "multi-runtime").await;

    service.validate_runtime_worktree(USER, "multi-runtime").await.unwrap();
    let first = &workspace.repositories[0].allocation;
    std::fs::write(first.worktree_path.join("alpha-change.txt"), "alpha\n").unwrap();
    assert!(matches!(
        service.worktree_changes(USER, &project, "multi-runtime", None).await,
        Err(WorktreeError::OwnershipMismatch)
    ));
    let changes = service
        .worktree_changes(
            USER,
            &project,
            "multi-runtime",
            Some(&repository_id(&first.repository_root)),
        )
        .await
        .unwrap();
    assert_eq!(changes.files, vec!["alpha-change.txt"]);
    let missing = &workspace.repositories[1].allocation.worktree_path;
    std::fs::rename(missing, root.path().join("preserved-missing-worktree")).unwrap();
    assert!(matches!(
        service.validate_runtime_worktree(USER, "multi-runtime").await,
        Err(WorktreeError::Io { .. } | WorktreeError::ExistingWorktreeMismatch { .. })
    ));
}

#[tokio::test]
async fn multi_root_workspace_rejects_more_than_five_repositories_without_initializing_parent() {
    let root = TempDir::new().unwrap();
    let collection = root.path().join("collection");
    for index in 0..6 {
        init_repository(&collection.join(format!("repo-{index}")));
    }
    let db = init_database_memory().await.unwrap();
    let store = Arc::new(SqliteProjectStore::new(db.pool().clone()));
    let service =
        ProjectService::new_with_worktree_root(store.clone(), root.path().join("temp"), root.path().join("worktrees"));
    let project = service
        .resolve_existing(USER, canonical::to_file_uri(&collection).unwrap())
        .await
        .unwrap()
        .project
        .project_id;

    assert!(matches!(
        service
            .allocate_team_workspace(USER, collection.clone(), project, "too-many".into(), None)
            .await,
        Err(WorktreeError::TooManyRepositories { limit: 5 })
    ));
    assert!(!collection.join(".git").exists());
    assert!(store.get_worktrees(USER, "too-many").await.unwrap().is_empty());
}

#[tokio::test]
async fn startup_adopts_legacy_worktree_and_detects_dirty_files_without_changing_them() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (_, service, project) = service(&db, &root).await;
    let a = WorktreeManager::new(root.path().join("worktrees"))
        .allocate_conversation(root.path().join("repo"), project, "legacy".into())
        .await
        .unwrap();
    bind_conversation(&db, &a).await;
    std::fs::write(a.worktree_path.join("unfinished.txt"), "keep this work").unwrap();
    let records = service.reconcile_worktrees().await.unwrap();
    assert_eq!(records[0].state, "ready");
    assert!(records[0].dirty);
    assert_eq!(
        std::fs::read_to_string(a.worktree_path.join("unfinished.txt")).unwrap(),
        "keep this work"
    );
    assert_eq!(records[0].agent_id.as_deref(), Some("test-agent"));
}

#[tokio::test]
async fn missing_worktree_is_reported_and_never_recreated_on_retry() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (_, service, project) = service(&db, &root).await;
    let a = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project.clone(), "chat".into())
        .await
        .unwrap();
    bind_conversation(&db, &a).await;
    std::fs::rename(&a.worktree_path, root.path().join("saved-worktree")).unwrap();
    let records = service.reconcile_worktrees().await.unwrap();
    assert_eq!(records[0].state, "missing");
    assert!(matches!(
        service
            .allocate_conversation_worktree(USER, root.path().join("repo"), project, "chat".into())
            .await,
        Err(WorktreeError::OwnershipMismatch)
    ));
    assert!(!a.worktree_path.exists());
}

#[tokio::test]
async fn changed_branch_keeps_the_chat_usable_without_checkout_or_reset() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (_, service, project) = service(&db, &root).await;
    let a = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project, "chat".into())
        .await
        .unwrap();
    bind_conversation(&db, &a).await;
    let linked = Repository::open(&a.worktree_path).unwrap();
    let head = linked.head().unwrap().peel_to_commit().unwrap();
    linked.branch("user-owned", &head, false).unwrap();
    linked.set_head("refs/heads/user-owned").unwrap();
    // An agent creating its own branch inside the worktree must not lock the
    // chat out on its next turn (the agent restart validates the worktree).
    service.validate_runtime_worktree(USER, "chat").await.unwrap();
    let records = service.reconcile_worktrees().await.unwrap();
    assert_eq!(records[0].state, "ready");
    assert_eq!(records[0].error_code, None);
    assert_eq!(linked.head().unwrap().shorthand().unwrap(), "user-owned");
}

#[tokio::test]
async fn orphaned_allocations_survive_project_deletion() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (store, service, project) = service(&db, &root).await;
    let a = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project.clone(), "chat".into())
        .await
        .unwrap();
    // Simulate allocation succeeding but conversation creation not completing.
    store.delete_project(USER, &project).await.unwrap();
    let records = service.reconcile_worktrees().await.unwrap();
    assert_eq!(records[0].state, "orphaned");
    assert!(a.worktree_path.join("README.md").is_file());
}

#[tokio::test]
async fn ownership_reads_and_allocation_are_user_scoped() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (store, service, project) = service(&db, &root).await;
    service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project.clone(), "chat".into())
        .await
        .unwrap();
    assert!(store.list_worktrees("other-user", &project).await.unwrap().is_empty());
    assert!(store.get_worktree("other-user", "chat").await.unwrap().is_none());
    assert!(
        service
            .allocate_conversation_worktree("other-user", root.path().join("repo"), project, "foreign".into())
            .await
            .is_err()
    );
    assert_eq!(store.all_worktrees_for_recovery().await.unwrap().len(), 1);
}

#[tokio::test]
async fn allocation_and_ownership_survive_real_database_reopen() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db_path = root.path().join("state.db");
    let db = init_database(&db_path).await.unwrap();
    let (_, first, project) = service(&db, &root).await;
    let a = first
        .allocate_conversation_worktree(USER, root.path().join("repo"), project, "persisted".into())
        .await
        .unwrap();
    bind_conversation(&db, &a).await;
    drop(first);
    db.close().await;
    let reopened = init_database(&db_path).await.unwrap();
    let (_, second, _) = service(&reopened, &root).await;
    let records = second.reconcile_worktrees().await.unwrap();
    assert_eq!(records[0].state, "ready");
    assert_eq!(records[0].base_commit, a.base_commit);
    assert_eq!(records[0].conversation_id, "persisted");
}

#[tokio::test]
async fn retry_uses_recorded_base_even_if_original_checkout_is_detached() {
    let root = TempDir::new().unwrap();
    let repo = init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (_, service, project) = service(&db, &root).await;
    let a = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project.clone(), "chat".into())
        .await
        .unwrap();
    repo.set_head_detached(repo.head().unwrap().target().unwrap()).unwrap();
    let retry = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project, "chat".into())
        .await
        .unwrap();
    assert_eq!(retry.base_ref, a.base_ref);
    assert_eq!(retry.base_commit, a.base_commit);
    assert!(repo.head_detached().unwrap());
}

#[tokio::test]
async fn runtime_refuses_redirected_workspaces_without_repair() {
    use aionui_db::{ConversationRowUpdate, IConversationRepository, SqliteConversationRepository};
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (_, service, project) = service(&db, &root).await;
    let a = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project, "chat".into())
        .await
        .unwrap();
    bind_conversation(&db, &a).await;
    service.validate_runtime_worktree(USER, "chat").await.unwrap();
    let repo = SqliteConversationRepository::new(db.pool().clone());
    let row = repo.get(USER, "chat").await.unwrap().unwrap();
    let mut extra: serde_json::Value = serde_json::from_str(&row.extra).unwrap();
    extra["workspace"] = serde_json::json!(a.repository_root);
    repo.update(
        USER,
        "chat",
        &ConversationRowUpdate {
            extra: Some(extra.to_string()),
            ..Default::default()
        },
    )
    .await
    .unwrap();
    assert!(matches!(
        service.validate_runtime_worktree(USER, "chat").await,
        Err(WorktreeError::OwnershipMismatch)
    ));
    assert_eq!(service.reconcile_worktrees().await.unwrap()[0].state, "mismatch");
    assert!(a.worktree_path.join("README.md").is_file());
}

#[tokio::test]
async fn runtime_refuses_a_missing_worktree_without_recreating_it() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (_, service, project) = service(&db, &root).await;
    let allocation = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project, "missing".into())
        .await
        .unwrap();
    bind_conversation(&db, &allocation).await;
    std::fs::rename(&allocation.worktree_path, root.path().join("preserved")).unwrap();
    assert!(matches!(
        service.validate_runtime_worktree(USER, "missing").await,
        Err(WorktreeError::ExistingWorktreeMismatch { .. })
    ));
    assert!(!allocation.worktree_path.exists());
    assert!(root.path().join("preserved/README.md").is_file());
}

#[tokio::test]
async fn integration_reservation_accounts_for_shared_subdirectory_conversations() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (store, service, project) = service(&db, &root).await;
    let a = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project.clone(), "chat".into())
        .await
        .unwrap();
    bind_conversation(&db, &a).await;
    let shared = serde_json::json!({"workspace": a.repository_root.join("nested")});
    // No project binding: exercise path containment, not the project-ID join.
    use aionui_db::{IConversationRepository, SqliteConversationRepository};
    let conversations = SqliteConversationRepository::new(db.pool().clone());
    let mut shared_row = conversations.get(USER, "chat").await.unwrap().unwrap();
    shared_row.id = "nested-shared".into();
    shared_row.extra = shared.to_string();
    shared_row.project_id = None;
    conversations.create(&shared_row).await.unwrap();
    let mut ids = store
        .repository_conversations(a.repository_root.to_str().unwrap())
        .await
        .unwrap();
    ids.sort();
    assert_eq!(ids, ["chat", "nested-shared"]);
}

#[tokio::test]
async fn new_runtime_preflight_waits_for_inflight_integration_lock() {
    use std::time::Duration;
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (_, service, project) = service(&db, &root).await;
    let lock = service.worktree_lock.lock().await;
    assert!(
        tokio::time::timeout(
            Duration::from_millis(20),
            service.validate_workspace_integration(Some(&project), None)
        )
        .await
        .is_err()
    );
    drop(lock);
    tokio::time::timeout(
        Duration::from_secs(1),
        service.validate_workspace_integration(Some(&project), None),
    )
    .await
    .unwrap()
    .unwrap();
}

#[tokio::test]
async fn incomplete_metadata_diagnostics_survive_deletion_and_database_reopen() {
    use aionui_db::{IConversationRepository, SqliteConversationRepository};
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db_path = root.path().join("issues.db");
    let db = init_database(&db_path).await.unwrap();
    let (store, first, project) = service(&db, &root).await;
    let unverified = root.path().join("unverified-path");
    let extra = serde_json::json!({"workspace_mode":"worktree", "workspace":unverified,
        "unrelated_secret":"must-not-be-copied"});
    sqlx_insert_conversation(&db, "incomplete", &project, &extra.to_string()).await;
    let initial = first.worktree_recovery(USER).await.unwrap();
    assert!(initial.worktrees.is_empty());
    assert_eq!(initial.issues[0].error_code, "worktree_metadata_incomplete");
    let conversations = SqliteConversationRepository::new(db.pool().clone());
    conversations.delete(USER, "incomplete").await.unwrap();
    store.delete_project(USER, &project).await.unwrap();
    drop(first);
    db.close().await;

    let reopened = init_database(&db_path).await.unwrap();
    // Do not recreate the deleted project while constructing the restarted service.
    let second = ProjectService::new_with_worktree_root(
        Arc::new(SqliteProjectStore::new(reopened.pool().clone())),
        root.path().join("temp"),
        root.path().join("worktrees"),
    );
    let result = second.worktree_recovery(USER).await.unwrap();
    assert_eq!(result.issues, initial.issues);
    assert_eq!(result.unavailable_projects, [project]);
    assert!(!unverified.exists());
    let foreign = second.worktree_recovery("other-user").await.unwrap();
    assert!(foreign.issues.is_empty() && foreign.worktrees.is_empty() && foreign.unavailable_projects.is_empty());
}

#[tokio::test]
async fn corrected_legacy_metadata_resolves_diagnostic_only_after_git_identity_is_verified() {
    use aionui_db::{ConversationRowUpdate, IConversationRepository, SqliteConversationRepository};
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (_, service, project) = service(&db, &root).await;
    let allocation = WorktreeManager::new(root.path().join("worktrees"))
        .allocate_conversation(root.path().join("repo"), project, "legacy".into())
        .await
        .unwrap();
    bind_conversation(&db, &allocation).await;
    let conversations = SqliteConversationRepository::new(db.pool().clone());
    let original = conversations.get(USER, "legacy").await.unwrap().unwrap().extra;
    conversations
        .update(
            USER,
            "legacy",
            &ConversationRowUpdate {
                extra: Some(serde_json::json!({"workspace_mode":"worktree"}).to_string()),
                ..Default::default()
            },
        )
        .await
        .unwrap();
    let before = service.worktree_recovery(USER).await.unwrap();
    assert!(before.issues[0].resolved_at.is_none());
    conversations
        .update(
            USER,
            "legacy",
            &ConversationRowUpdate {
                extra: Some(original),
                ..Default::default()
            },
        )
        .await
        .unwrap();
    // Correct-looking metadata still cannot resolve a missing checkout.
    let saved = root.path().join("saved-work");
    std::fs::rename(&allocation.worktree_path, &saved).unwrap();
    let missing = service.worktree_recovery(USER).await.unwrap();
    assert_eq!(missing.worktrees[0].state, "missing");
    assert!(missing.issues[0].resolved_at.is_none());
    std::fs::rename(saved, &allocation.worktree_path).unwrap();
    let repaired = service.worktree_recovery(USER).await.unwrap();
    assert_eq!(repaired.worktrees[0].state, "ready");
    assert!(repaired.issues[0].resolved_at.is_some());
    assert_eq!(repaired.issues[0].created_at, before.issues[0].created_at);
}

#[tokio::test]
async fn adoption_collision_is_durable_without_transferring_existing_ownership() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (store, service, project) = service(&db, &root).await;
    let allocation = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project, "original".into())
        .await
        .unwrap();
    bind_conversation(&db, &allocation).await;
    let mut colliding = allocation.clone();
    colliding.conversation_id = "collision".into();
    bind_conversation(&db, &colliding).await;
    let result = service.worktree_recovery(USER).await.unwrap();
    assert_eq!(result.worktrees.len(), 1);
    assert_eq!(result.worktrees[0].conversation_id, "original");
    assert_eq!(result.issues[0].error_code, "worktree_adoption_collision");
    assert!(store.get_worktree(USER, "collision").await.unwrap().is_none());
    assert!(matches!(
        service.validate_runtime_worktree(USER, "collision").await,
        Err(WorktreeError::OwnershipMismatch)
    ));
    assert!(allocation.worktree_path.join("README.md").is_file());
}

#[tokio::test]
async fn recovery_lists_owned_work_even_after_project_is_removed() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (store, service, project) = service(&db, &root).await;
    let allocation = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project.clone(), "preserved".into())
        .await
        .unwrap();
    bind_conversation(&db, &allocation).await;
    store.delete_project(USER, &project).await.unwrap();
    let result = service.worktree_recovery(USER).await.unwrap();
    assert_eq!(result.worktrees[0].state, "orphaned");
    assert_eq!(result.unavailable_projects, [project]);
    assert!(
        service
            .worktree_recovery("other-user")
            .await
            .unwrap()
            .worktrees
            .is_empty()
    );
    assert!(allocation.worktree_path.join("README.md").is_file());
}

#[tokio::test]
async fn service_allocation_names_the_worktree_after_the_project() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (store, service, project) = service(&db, &root).await;
    let allocation = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project, "chat".into())
        .await
        .unwrap();
    assert_eq!(allocation.branch_name, "uriel/repo/chat");
    assert_eq!(
        allocation.worktree_path.file_name().unwrap().to_string_lossy(),
        "repo-chat"
    );
    let record = store.get_worktree(USER, "chat").await.unwrap().unwrap();
    assert_eq!(record.branch_name, "uriel/repo/chat");
}
