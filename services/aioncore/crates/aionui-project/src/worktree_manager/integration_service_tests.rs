use std::collections::HashSet;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, Ordering},
};

use aionui_db::{
    Database, ITeamRepository, IWorktreeStore, SqliteProjectStore, SqliteTeamRepository, init_database,
    init_database_memory,
};
use git2::{Repository, build::CheckoutBuilder};
use tempfile::TempDir;

use super::lifecycle_tests::{bind_conversation, service};
use super::tests::{commit_all, init_repository};
use super::{IntegrationTarget, WorktreeActivity, WorktreeAllocation, WorktreeError, WorktreeReservation};
use crate::ProjectService;

const USER: &str = "system_default_user";

#[derive(Default)]
struct Activity {
    busy: AtomicBool,
    quarantines: Mutex<HashSet<String>>,
}
struct Reservation;
impl WorktreeReservation for Reservation {}
impl WorktreeActivity for Activity {
    fn reserve(self: Arc<Self>, _op: &str, _ids: &[String]) -> Result<Box<dyn WorktreeReservation>, WorktreeError> {
        if self.busy.load(Ordering::SeqCst) {
            return Err(WorktreeError::IntegrationBusy);
        }
        Ok(Box::new(Reservation))
    }
    fn quarantine(&self, op: &str, _ids: &[String]) -> Result<(), WorktreeError> {
        self.quarantines.lock().unwrap().insert(op.into());
        Ok(())
    }
    fn release_quarantine(&self, op: &str) -> Result<(), WorktreeError> {
        self.quarantines.lock().unwrap().remove(op);
        Ok(())
    }
}

async fn setup(
    db: &Database,
    root: &TempDir,
) -> (
    Arc<SqliteProjectStore>,
    ProjectService,
    String,
    WorktreeAllocation,
    Arc<Activity>,
) {
    init_repository(&root.path().join("repo"));
    let (store, service, project) = service(db, root).await;
    let activity = Arc::new(Activity::default());
    service.set_worktree_activity(activity.clone());
    let source = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project.clone(), "source".into())
        .await
        .unwrap();
    bind_conversation(db, &source).await;
    std::fs::write(source.worktree_path.join("feature.txt"), "reviewed output\n").unwrap();
    commit_all(&Repository::open(&source.worktree_path).unwrap(), "feature");
    (store, service, project, source, activity)
}

#[tokio::test]
async fn base_requires_approval_and_concurrent_retries_share_one_receipt() {
    let root = TempDir::new().unwrap();
    let db = init_database_memory().await.unwrap();
    let (store, service, project, source, _) = setup(&db, &root).await;
    let preview = service
        .review_worktree_integration(USER, &project, "source", None, None)
        .await
        .unwrap();
    let id = &preview.receipt.integration_id;
    assert!(!source.repository_root.join("feature.txt").exists());
    assert!(matches!(
        service.approve_worktree_integration(USER, &project, id, false).await,
        Err(WorktreeError::ApprovalRequired)
    ));
    assert_eq!(
        store.get_integration(USER, id).await.unwrap().unwrap().state,
        "reviewed"
    );
    let (a, b) = tokio::join!(
        service.approve_worktree_integration(USER, &project, id, true),
        service.approve_worktree_integration(USER, &project, id, true)
    );
    let a = a.unwrap();
    let b = b.unwrap();
    assert_eq!(a.result_head, b.result_head);
    assert_eq!(a.state, "applied");
    assert_eq!(
        std::fs::read_to_string(source.repository_root.join("feature.txt")).unwrap(),
        "reviewed output\n"
    );
    assert_eq!(store.list_integrations(USER, &project).await.unwrap().len(), 1);
}

#[tokio::test]
async fn foreign_owner_project_and_busy_agents_cannot_apply_review() {
    let root = TempDir::new().unwrap();
    let db = init_database_memory().await.unwrap();
    let (_, service, project, source, activity) = setup(&db, &root).await;
    let preview = service
        .review_worktree_integration(USER, &project, "source", None, None)
        .await
        .unwrap();
    let id = &preview.receipt.integration_id;
    assert!(matches!(
        service
            .approve_worktree_integration("foreign", &project, id, true)
            .await,
        Err(WorktreeError::OwnershipMismatch)
    ));
    assert!(matches!(
        service
            .approve_worktree_integration(USER, "foreign-project", id, true)
            .await,
        Err(WorktreeError::OwnershipMismatch)
    ));
    activity.busy.store(true, Ordering::SeqCst);
    assert!(matches!(
        service.approve_worktree_integration(USER, &project, id, true).await,
        Err(WorktreeError::IntegrationBusy)
    ));
    assert!(!source.repository_root.join("feature.txt").exists());
}

#[tokio::test]
async fn teammate_integration_preserves_main_and_requires_same_team_leader() {
    let root = TempDir::new().unwrap();
    let db = init_database_memory().await.unwrap();
    let (store, service, project, source, _) = setup(&db, &root).await;
    let leader = service
        .allocate_conversation_worktree(USER, source.repository_root.clone(), project.clone(), "leader".into())
        .await
        .unwrap();
    bind_conversation(&db, &leader).await;
    let team = aionui_db::models::TeamRow {
        id: "team".into(),
        user_id: USER.into(),
        name: "Team".into(),
        workspace: source.repository_root.to_string_lossy().into_owned(),
        workspace_mode: "worktree".into(),
        agents: serde_json::json!([
            {"conversation_id":"source","name":"Member","role":"teammate"},
            {"conversation_id":"leader","name":"Leader","role":"lead"}
        ])
        .to_string(),
        lead_agent_id: Some("leader-agent".into()),
        session_mode: None,
        agents_version: "1".into(),
        project_id: Some(project.clone()),
        folder_id: None,
        created_at: 1,
        updated_at: 1,
    };
    SqliteTeamRepository::new(db.pool().clone())
        .create_team(&team)
        .await
        .unwrap();
    let preview = service
        .review_worktree_integration(USER, &project, "source", Some("leader"), None)
        .await
        .unwrap();
    assert_eq!(
        store
            .get_worktree(USER, "source")
            .await
            .unwrap()
            .unwrap()
            .agent_role
            .as_deref(),
        Some("teammate")
    );
    assert!(matches!(
        service
            .review_worktree_integration(USER, &project, "source", None, None)
            .await,
        Err(WorktreeError::OwnershipMismatch)
    ));
    assert!(matches!(
        service
            .review_worktree_integration(USER, &project, "leader", Some("source"), None)
            .await,
        Err(WorktreeError::OwnershipMismatch)
    ));
    service
        .approve_worktree_integration(USER, &project, &preview.receipt.integration_id, true)
        .await
        .unwrap();
    assert!(leader.worktree_path.join("feature.txt").exists());
    assert!(!source.repository_root.join("feature.txt").exists());
}

#[tokio::test]
async fn removed_teammate_keeps_team_ownership_and_cannot_bypass_leader() {
    let root = TempDir::new().unwrap();
    let db = init_database_memory().await.unwrap();
    let (store, service, project, source, _) = setup(&db, &root).await;
    let teams = SqliteTeamRepository::new(db.pool().clone());
    teams
        .create_team(&aionui_db::models::TeamRow {
            id: "team".into(),
            user_id: USER.into(),
            name: "Team".into(),
            workspace: source.repository_root.to_string_lossy().into_owned(),
            workspace_mode: "worktree".into(),
            agents: serde_json::json!([{"conversation_id":"source","name":"Member","role":"teammate"}]).to_string(),
            lead_agent_id: None,
            session_mode: None,
            agents_version: "1".into(),
            project_id: Some(project.clone()),
            folder_id: None,
            created_at: 1,
            updated_at: 1,
        })
        .await
        .unwrap();
    service.reconcile_worktrees().await.unwrap();
    teams
        .update_team(
            USER,
            "team",
            &aionui_db::UpdateTeamParams {
                agents: Some("[]".into()),
                ..Default::default()
            },
        )
        .await
        .unwrap();
    // Repeated reconciliation must not erase the historical owner or role.
    service.reconcile_worktrees().await.unwrap();
    service.reconcile_worktrees().await.unwrap();
    let record = store.get_worktree(USER, "source").await.unwrap().unwrap();
    assert_eq!(record.team_id.as_deref(), Some("team"));
    assert_eq!(record.agent_role.as_deref(), Some("teammate"));
    assert_eq!(record.state, "orphaned");
    assert_eq!(record.error_code.as_deref(), Some("worktree_team_membership_missing"));
    assert!(matches!(
        service
            .review_worktree_integration(USER, &project, "source", None, None)
            .await,
        Err(WorktreeError::OwnershipMismatch)
    ));
    assert!(matches!(
        service.validate_runtime_worktree(USER, "source").await,
        Err(WorktreeError::OwnershipMismatch)
    ));
    assert!(source.worktree_path.join("feature.txt").exists());
    assert!(!source.repository_root.join("feature.txt").exists());
}

#[tokio::test]
async fn stale_approval_is_persistently_rejected() {
    let root = TempDir::new().unwrap();
    let db = init_database_memory().await.unwrap();
    let (store, service, project, source, _) = setup(&db, &root).await;
    let preview = service
        .review_worktree_integration(USER, &project, "source", None, None)
        .await
        .unwrap();
    std::fs::write(source.worktree_path.join("later.txt"), "unreviewed").unwrap();
    commit_all(&Repository::open(&source.worktree_path).unwrap(), "later");
    let id = &preview.receipt.integration_id;
    assert!(matches!(
        service.approve_worktree_integration(USER, &project, id, true).await,
        Err(WorktreeError::StaleReview)
    ));
    assert_eq!(
        store.get_integration(USER, id).await.unwrap().unwrap().state,
        "rejected"
    );
    assert!(!source.repository_root.join("later.txt").exists());
}

#[tokio::test]
async fn durable_receipt_recovers_checkout_interruption_after_database_reopen() {
    let root = TempDir::new().unwrap();
    let path = root.path().join("journal.db");
    let db = init_database(&path).await.unwrap();
    let (store, first, project, source, _) = setup(&db, &root).await;
    let preview = first
        .review_worktree_integration(USER, &project, "source", None, None)
        .await
        .unwrap();
    let mut receipt = preview.receipt;
    let target = IntegrationTarget {
        repository_root: source.repository_root.clone(),
        path: source.repository_root.clone(),
        branch_ref: source.base_ref.clone(),
    };
    let prepared = first
        .worktree_manager
        .prepare_integration(
            IntegrationTarget {
                repository_root: source.repository_root.clone(),
                path: source.worktree_path.clone(),
                branch_ref: format!("refs/heads/{}", source.branch_name),
            },
            target.clone(),
            receipt.source_head.clone(),
            receipt.target_head.clone(),
        )
        .await
        .unwrap();
    receipt.result_head = Some(prepared.result_head.clone());
    receipt.state = "prepared".into();
    receipt.approved_at = Some(1);
    store.transition_integration(&receipt, "reviewed").await.unwrap();
    let repo = Repository::open(&target.path).unwrap();
    let commit = repo.find_commit(prepared.result_head.parse().unwrap()).unwrap();
    repo.checkout_tree(commit.as_object(), Some(CheckoutBuilder::new().safe()))
        .unwrap();
    drop(commit);
    drop(repo);
    drop(first);
    drop(store);
    db.close().await;
    let reopened = init_database(&path).await.unwrap();
    let (store, second, _) = service(&reopened, &root).await;
    let activity = Arc::new(Activity::default());
    second.set_worktree_activity(activity.clone());
    second.recover_integration_journal().await.unwrap();
    // A newly created shared chat was not in the startup reservation's ID set.
    // Repository-level preflight must still keep it out of interrupted work.
    assert!(matches!(
        second.validate_workspace_integration(None, target.path.to_str()).await,
        Err(WorktreeError::RecoveryRequired)
    ));
    assert!(matches!(
        second.validate_workspace_integration(Some(&project), None).await,
        Err(WorktreeError::RecoveryRequired)
    ));
    second
        .validate_workspace_integration(Some("unrelated-project"), root.path().to_str())
        .await
        .unwrap();
    assert!(activity.quarantines.lock().unwrap().contains(&receipt.integration_id));
    assert_eq!(
        store
            .get_integration(USER, &receipt.integration_id)
            .await
            .unwrap()
            .unwrap()
            .state,
        "needs_recovery"
    );
    // Startup did not move the branch or replay approval.
    assert_eq!(
        Repository::open(&target.path)
            .unwrap()
            .head()
            .unwrap()
            .target()
            .unwrap()
            .to_string(),
        receipt.target_head
    );
    let result = second
        .approve_worktree_integration(USER, &project, &receipt.integration_id, true)
        .await
        .unwrap();
    assert_eq!(result.result_head.as_deref(), Some(prepared.result_head.as_str()));
    assert_eq!(result.state, "applied");
    assert!(activity.quarantines.lock().unwrap().is_empty());
    second
        .validate_workspace_integration(Some(&project), target.path.to_str())
        .await
        .unwrap();
    assert!(
        Repository::open(&target.path)
            .unwrap()
            .statuses(None)
            .unwrap()
            .is_empty()
    );
}
