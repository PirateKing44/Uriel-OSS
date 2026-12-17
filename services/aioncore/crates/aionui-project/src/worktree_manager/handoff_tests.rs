use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

use aionui_db::{
    Database, ISidebarStore, IWorktreeStore, SqliteProjectStore, SqliteSidebarStore, WorktreeIntegration,
    init_database_memory,
};
use tempfile::TempDir;

use super::lifecycle_tests::{bind_conversation, service};
use super::tests::init_repository;
use super::{WorktreeActivity, WorktreeAllocation, WorktreeError, WorktreeReservation};
use crate::ProjectService;

const USER: &str = "system_default_user";

#[derive(Default)]
struct Activity {
    busy: AtomicBool,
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
    fn quarantine(&self, _op: &str, _ids: &[String]) -> Result<(), WorktreeError> {
        Ok(())
    }
    fn release_quarantine(&self, _op: &str) -> Result<(), WorktreeError> {
        Ok(())
    }
}

/// An old chat ("chat") that owns a worktree, and the new chat ("next")
/// that continues on it: same folder and branch, persisted the way the
/// conversation service writes it.
struct Fixture {
    _root: TempDir,
    db: Database,
    store: Arc<SqliteProjectStore>,
    service: ProjectService,
    activity: Arc<Activity>,
    chat: WorktreeAllocation,
}

impl Fixture {
    async fn new() -> Self {
        let root = TempDir::new().unwrap();
        init_repository(&root.path().join("repo"));
        let db = init_database_memory().await.unwrap();
        let (store, service, project) = service(&db, &root).await;
        let activity = Arc::new(Activity::default());
        service.set_worktree_activity(activity.clone());
        let chat = service
            .allocate_conversation_worktree(USER, root.path().join("repo"), project, "chat".into())
            .await
            .unwrap();
        bind_conversation(&db, &chat).await;
        let mut next = chat.clone();
        next.conversation_id = "next".into();
        bind_conversation(&db, &next).await;
        Self {
            _root: root,
            db,
            store,
            service,
            activity,
            chat,
        }
    }

    async fn hand_off(&self) -> Result<usize, WorktreeError> {
        self.service.hand_off_conversation_worktrees(USER, "chat", "next").await
    }

    async fn archive(&self, id: &str) {
        let sidebar = SqliteSidebarStore::new(self.db.pool().clone());
        assert!(sidebar.set_conversation_archived(USER, id, Some(1)).await.unwrap());
    }
}

#[tokio::test]
async fn the_new_chat_takes_over_the_worktree() {
    let f = Fixture::new().await;

    assert_eq!(f.hand_off().await.unwrap(), 1);

    assert!(f.store.get_worktrees(USER, "chat").await.unwrap().is_empty());
    let moved = f.store.get_worktree(USER, "next").await.unwrap().unwrap();
    assert_eq!(moved.worktree_path, f.chat.worktree_path.to_string_lossy());
    assert_eq!(moved.branch_name, f.chat.branch_name);
    f.service.validate_runtime_worktree(USER, "next").await.unwrap();
}

#[tokio::test]
async fn archiving_the_old_chat_leaves_the_new_chat_folder_alone() {
    let f = Fixture::new().await;
    f.hand_off().await.unwrap();
    f.archive("chat").await;

    let report = f.service.sync_archived_worktrees(None).await.unwrap();

    assert_eq!(report.parked, 0);
    assert!(f.chat.worktree_path.join("README.md").is_file());
}

#[tokio::test]
async fn deleting_the_old_chat_leaves_the_new_chat_folder_alone() {
    let f = Fixture::new().await;
    f.hand_off().await.unwrap();

    f.service.release_conversation_worktrees(USER, "chat").await.unwrap();

    assert!(f.chat.worktree_path.join("README.md").is_file());
    assert_eq!(
        f.store.get_worktree(USER, "next").await.unwrap().unwrap().state,
        "ready"
    );
}

#[tokio::test]
async fn a_parked_worktree_is_rebuilt_when_the_new_chat_starts() {
    let f = Fixture::new().await;
    f.archive("chat").await;
    f.service.sync_archived_worktrees(None).await.unwrap();
    assert!(!f.chat.worktree_path.exists());

    f.hand_off().await.unwrap();
    f.service.validate_runtime_worktree(USER, "next").await.unwrap();

    assert!(f.chat.worktree_path.join("README.md").is_file());
}

#[tokio::test]
async fn a_running_turn_blocks_the_hand_off() {
    let f = Fixture::new().await;
    f.activity.busy.store(true, Ordering::SeqCst);

    assert!(matches!(f.hand_off().await, Err(WorktreeError::IntegrationBusy)));
    assert_eq!(f.store.get_worktrees(USER, "chat").await.unwrap().len(), 1);
    assert!(f.store.get_worktrees(USER, "next").await.unwrap().is_empty());
}

#[tokio::test]
async fn a_chat_without_a_worktree_cannot_hand_off() {
    let f = Fixture::new().await;

    let result = f.service.hand_off_conversation_worktrees(USER, "next", "chat").await;

    assert!(matches!(result, Err(WorktreeError::OwnershipMismatch)));
}

#[tokio::test]
async fn the_old_chat_integration_preview_is_closed() {
    let f = Fixture::new().await;
    let head = f.chat.base_commit.clone();
    let review = WorktreeIntegration {
        integration_id: "review-1".into(),
        user_id: USER.into(),
        project_id: f.chat.project_id.clone(),
        source_conversation_id: "chat".into(),
        target_conversation_id: None,
        repository_root: f.chat.repository_root.to_string_lossy().into_owned(),
        target_path: f.chat.repository_root.to_string_lossy().into_owned(),
        target_branch_ref: f.chat.base_ref.clone(),
        source_head: head.clone(),
        target_head: head,
        result_head: None,
        state: "reviewed".into(),
        error_code: None,
        approved_at: None,
        created_at: 1,
        updated_at: 1,
    };
    f.store.create_integration_review(&review).await.unwrap();

    f.hand_off().await.unwrap();

    let closed = f.store.get_integration(USER, "review-1").await.unwrap().unwrap();
    assert_eq!(closed.state, "rejected");
    assert_eq!(closed.error_code.as_deref(), Some("worktree_handed_off"));
}
