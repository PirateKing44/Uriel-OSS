use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

use aionui_db::{
    Database, ISidebarStore, IWorktreeStore, SqliteProjectStore, SqliteSidebarStore, WorktreeIntegration,
    init_database_memory,
};
use git2::{BranchType, Repository};
use tempfile::TempDir;

use super::lifecycle_tests::{bind_conversation, service};
use super::tests::{commit_all, init_repository};
use super::{WorktreeActivity, WorktreeAllocation, WorktreeError, WorktreeReservation, WorktreeSyncReport};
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

struct Fixture {
    root: TempDir,
    db: Database,
    store: Arc<SqliteProjectStore>,
    service: ProjectService,
    activity: Arc<Activity>,
    chat: WorktreeAllocation,
}

impl Fixture {
    async fn new() -> Self {
        let root = TempDir::new().unwrap();
        let repository = init_repository(&root.path().join("repo"));
        std::fs::write(root.path().join("repo/.gitignore"), ".env*\n").unwrap();
        commit_all(&repository, "ignore env files");
        std::fs::write(root.path().join("repo/.env"), "TOKEN=1\n").unwrap();
        let db = init_database_memory().await.unwrap();
        let (store, service, project) = service(&db, &root).await;
        let activity = Arc::new(Activity::default());
        service.set_worktree_activity(activity.clone());
        let chat = service
            .allocate_conversation_worktree(USER, root.path().join("repo"), project, "chat".into())
            .await
            .unwrap();
        bind_conversation(&db, &chat).await;
        Self {
            root,
            db,
            store,
            service,
            activity,
            chat,
        }
    }

    async fn set_archived(&self, archived: bool) {
        let sidebar = SqliteSidebarStore::new(self.db.pool().clone());
        assert!(
            sidebar
                .set_conversation_archived(USER, "chat", archived.then_some(1))
                .await
                .unwrap()
        );
    }

    async fn state(&self) -> String {
        self.store.get_worktree(USER, "chat").await.unwrap().unwrap().state
    }

    fn repository(&self) -> Repository {
        Repository::open(self.root.path().join("repo")).unwrap()
    }

    fn branch_exists(&self) -> bool {
        self.repository()
            .find_branch(&self.chat.branch_name, BranchType::Local)
            .is_ok()
    }

    fn commit_in_worktree(&self) {
        std::fs::write(self.chat.worktree_path.join("feature.txt"), "work\n").unwrap();
        commit_all(&Repository::open(&self.chat.worktree_path).unwrap(), "chat work");
    }
}

#[tokio::test]
async fn archiving_parks_a_clean_worktree_and_unarchiving_rebuilds_it() {
    let f = Fixture::new().await;
    f.commit_in_worktree();
    f.set_archived(true).await;

    let parked = f.service.sync_archived_worktrees(Some(USER)).await.unwrap();

    assert_eq!(parked.parked, 1);
    assert!(!f.chat.worktree_path.exists());
    assert!(f.branch_exists(), "the branch keeps the chat's commits");
    assert_eq!(f.state().await, "parked");
    assert!(f.repository().find_worktree(&f.chat.worktree_name).is_err());

    f.set_archived(false).await;
    let restored = f.service.sync_archived_worktrees(Some(USER)).await.unwrap();

    assert_eq!(restored.restored, 1);
    assert_eq!(
        std::fs::read_to_string(f.chat.worktree_path.join("feature.txt")).unwrap(),
        "work\n"
    );
    assert_eq!(
        std::fs::read_to_string(f.chat.worktree_path.join(".env")).unwrap(),
        "TOKEN=1\n",
        "a rebuilt worktree is seeded again"
    );
    assert_eq!(f.state().await, "ready");
    f.service.validate_runtime_worktree(USER, "chat").await.unwrap();
}

#[tokio::test]
async fn archived_worktree_with_uncommitted_changes_stays_on_disk() {
    let f = Fixture::new().await;
    std::fs::write(f.chat.worktree_path.join("draft.txt"), "unsaved\n").unwrap();
    f.set_archived(true).await;

    let report = f.service.sync_archived_worktrees(Some(USER)).await.unwrap();

    assert_eq!(report.kept_uncommitted, 1);
    assert_eq!(report.parked, 0);
    assert!(f.chat.worktree_path.join("draft.txt").is_file());
    assert_eq!(f.state().await, "ready");
}

#[tokio::test]
async fn archived_worktree_on_another_branch_stays_on_disk() {
    let f = Fixture::new().await;
    let linked = Repository::open(&f.chat.worktree_path).unwrap();
    let head = linked.head().unwrap().peel_to_commit().unwrap();
    linked.branch("feature-pr", &head, false).unwrap();
    linked.set_head("refs/heads/feature-pr").unwrap();
    f.set_archived(true).await;

    let report = f.service.sync_archived_worktrees(Some(USER)).await.unwrap();

    assert_eq!(report.kept_off_branch, 1);
    assert_eq!(report.parked, 0);
    assert!(f.chat.worktree_path.join("README.md").is_file());
    assert_eq!(linked.head().unwrap().shorthand().unwrap(), "feature-pr");
    assert_eq!(f.state().await, "ready");
}

#[tokio::test]
async fn a_busy_chat_is_not_parked() {
    let f = Fixture::new().await;
    f.activity.busy.store(true, Ordering::SeqCst);
    f.set_archived(true).await;

    let report = f.service.sync_archived_worktrees(Some(USER)).await.unwrap();

    assert_eq!(report.deferred, 1);
    assert!(f.chat.worktree_path.is_dir());
    assert_eq!(f.state().await, "ready");
}

#[tokio::test]
async fn parking_fails_closed_without_the_runtime_gate() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (_store, service, project) = service(&db, &root).await;
    let chat = service
        .allocate_conversation_worktree(USER, root.path().join("repo"), project, "chat".into())
        .await
        .unwrap();
    bind_conversation(&db, &chat).await;
    let sidebar = SqliteSidebarStore::new(db.pool().clone());
    sidebar.set_conversation_archived(USER, "chat", Some(1)).await.unwrap();

    let report = service.sync_archived_worktrees(None).await.unwrap();

    assert_eq!(
        report,
        WorktreeSyncReport {
            deferred: 1,
            ..Default::default()
        }
    );
    assert!(chat.worktree_path.is_dir());
}

#[tokio::test]
async fn active_chats_are_left_alone() {
    let f = Fixture::new().await;

    let report = f.service.sync_archived_worktrees(None).await.unwrap();

    assert_eq!(report, WorktreeSyncReport::default());
    assert!(f.chat.worktree_path.is_dir());
}

#[tokio::test]
async fn reconciliation_keeps_a_parked_worktree_parked() {
    let f = Fixture::new().await;
    f.set_archived(true).await;
    f.service.sync_archived_worktrees(None).await.unwrap();

    let recovery = f.service.worktree_recovery(USER).await.unwrap();

    assert_eq!(recovery.worktrees[0].state, "parked");
    assert_eq!(recovery.worktrees[0].error_code, None);
}

#[tokio::test]
async fn starting_an_unarchived_chat_rebuilds_a_parked_worktree() {
    let f = Fixture::new().await;
    f.set_archived(true).await;
    f.service.sync_archived_worktrees(None).await.unwrap();
    // Unarchived without the eager sync having run.
    f.set_archived(false).await;

    f.service.validate_runtime_worktree(USER, "chat").await.unwrap();

    assert!(f.chat.worktree_path.join("README.md").is_file());
    assert_eq!(f.state().await, "ready");
}

#[tokio::test]
async fn a_missing_branch_is_recreated_at_the_recorded_commit() {
    let f = Fixture::new().await;
    f.commit_in_worktree();
    f.set_archived(true).await;
    f.service.sync_archived_worktrees(None).await.unwrap();
    f.repository()
        .find_branch(&f.chat.branch_name, BranchType::Local)
        .unwrap()
        .delete()
        .unwrap();
    f.set_archived(false).await;

    f.service.sync_archived_worktrees(None).await.unwrap();

    assert!(f.chat.worktree_path.join("feature.txt").is_file());
    assert_eq!(f.state().await, "ready");
}

#[tokio::test]
async fn deleting_a_chat_without_its_own_commits_removes_folder_and_branch() {
    let f = Fixture::new().await;

    f.service.release_conversation_worktrees(USER, "chat").await.unwrap();

    assert!(!f.chat.worktree_path.exists());
    assert!(!f.branch_exists());
    assert_eq!(f.state().await, "parked", "the ledger row survives the delete");
}

#[tokio::test]
async fn deleting_a_chat_with_unmerged_commits_keeps_its_branch() {
    let f = Fixture::new().await;
    f.commit_in_worktree();

    f.service.release_conversation_worktrees(USER, "chat").await.unwrap();

    assert!(!f.chat.worktree_path.exists());
    assert!(f.branch_exists());
}

#[tokio::test]
async fn deleting_a_chat_with_uncommitted_changes_keeps_the_folder() {
    let f = Fixture::new().await;
    std::fs::write(f.chat.worktree_path.join("draft.txt"), "unsaved\n").unwrap();

    f.service.release_conversation_worktrees(USER, "chat").await.unwrap();

    assert!(f.chat.worktree_path.join("draft.txt").is_file());
    assert_eq!(f.state().await, "ready");
}

#[tokio::test]
async fn parking_closes_unapproved_integration_previews() {
    let f = Fixture::new().await;
    f.commit_in_worktree();
    let head = f
        .repository()
        .head()
        .unwrap()
        .peel_to_commit()
        .unwrap()
        .id()
        .to_string();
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
    f.set_archived(true).await;

    f.service.sync_archived_worktrees(None).await.unwrap();

    let closed = f.store.get_integration(USER, "review-1").await.unwrap().unwrap();
    assert_eq!(closed.state, "rejected");
    assert_eq!(closed.error_code.as_deref(), Some("worktree_parked"));
}

#[tokio::test]
async fn a_worktree_that_hosts_another_chat_worktree_is_not_parked() {
    let f = Fixture::new().await;
    // A second chat whose worktree was cut from inside the first chat's
    // worktree folder, as happens when a chat is started in that folder.
    let mut nested = f.store.get_worktree(USER, "chat").await.unwrap().unwrap();
    nested.conversation_id = "inner".into();
    nested.repository_root = f.chat.worktree_path.to_string_lossy().into_owned();
    nested.worktree_path = format!("{}-inner", nested.worktree_path);
    nested.branch_name = format!("{}-inner", nested.branch_name);
    f.store.claim_worktree(&nested).await.unwrap();
    f.set_archived(true).await;

    let report = f.service.sync_archived_worktrees(None).await.unwrap();

    assert_eq!(report.parked, 0);
    assert!(f.chat.worktree_path.join("README.md").is_file());
    assert_eq!(f.state().await, "ready");
}

#[tokio::test]
async fn an_edited_ignored_env_file_blocks_archiving_and_survives() {
    let f = Fixture::new().await;
    std::fs::write(f.chat.worktree_path.join(".env"), "TOKEN=edited-in-chat\n").unwrap();
    f.set_archived(true).await;

    let report = f.service.sync_archived_worktrees(Some(USER)).await.unwrap();

    assert_eq!(report.parked, 0);
    assert_eq!(report.kept_uncommitted, 1);
    assert_eq!(
        std::fs::read_to_string(f.chat.worktree_path.join(".env")).unwrap(),
        "TOKEN=edited-in-chat\n"
    );
}

#[tokio::test]
async fn an_ignored_file_only_the_chat_has_blocks_archiving() {
    let f = Fixture::new().await;
    std::fs::write(f.chat.worktree_path.join(".git/../.git/info/exclude"), "").ok();
    let exclude = Repository::open(&f.chat.worktree_path)
        .unwrap()
        .path()
        .join("info/exclude");
    let _ = exclude;
    std::fs::write(f.root.path().join("repo/.git/info/exclude"), "*.db\n").unwrap();
    std::fs::write(f.chat.worktree_path.join("local.db"), "rows").unwrap();
    f.set_archived(true).await;

    let report = f.service.sync_archived_worktrees(Some(USER)).await.unwrap();

    assert_eq!(report.parked, 0);
    assert!(f.chat.worktree_path.join("local.db").exists());
}

#[tokio::test]
async fn ignored_folders_and_desktop_litter_do_not_block_archiving() {
    let f = Fixture::new().await;
    std::fs::write(f.root.path().join("repo/.git/info/exclude"), "target/\n.DS_Store\n").unwrap();
    std::fs::create_dir_all(f.chat.worktree_path.join("target")).unwrap();
    std::fs::write(f.chat.worktree_path.join("target/out.bin"), "x").unwrap();
    std::fs::write(f.chat.worktree_path.join(".DS_Store"), "x").unwrap();
    f.set_archived(true).await;

    let report = f.service.sync_archived_worktrees(Some(USER)).await.unwrap();

    assert_eq!(report.parked, 1);
}
