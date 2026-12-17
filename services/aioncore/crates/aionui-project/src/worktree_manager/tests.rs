use std::path::Path;

use git2::{IndexAddOption, Repository, Signature};
use tempfile::TempDir;

use super::{CleanupBlocker, WorktreeError, WorktreeManager};

pub(super) fn init_repository(root: &Path) -> Repository {
    let repository = Repository::init(root).expect("initialize repository");
    std::fs::write(root.join("README.md"), "baseline\n").expect("write baseline");
    let mut index = repository.index().expect("open index");
    index
        .add_all(["README.md"], IndexAddOption::DEFAULT, None)
        .expect("stage baseline");
    index.write().expect("write index");
    let tree_id = index.write_tree().expect("write tree");
    {
        let tree = repository.find_tree(tree_id).expect("find tree");
        let signature = Signature::now("C+C Tests", "tests@command-center.local").expect("signature");
        repository
            .commit(Some("HEAD"), &signature, &signature, "initial", &tree, &[])
            .expect("initial commit");
    }
    repository
}

pub(super) fn commit_all(repository: &Repository, message: &str) {
    let mut index = repository.index().expect("open index");
    index
        .add_all(["*"], IndexAddOption::DEFAULT, None)
        .expect("stage changes");
    index.write().expect("write index");
    let tree_id = index.write_tree().expect("write tree");
    let tree = repository.find_tree(tree_id).expect("find tree");
    let parent = repository.head().unwrap().peel_to_commit().unwrap();
    let signature = Signature::now("C+C Tests", "tests@command-center.local").expect("signature");
    repository
        .commit(Some("HEAD"), &signature, &signature, message, &tree, &[&parent])
        .expect("commit changes");
}

#[tokio::test]
async fn allocates_an_isolated_conversation_worktree_from_the_current_branch() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    init_repository(source.path());
    let manager = WorktreeManager::new(storage.path().join("worktrees"));

    let allocation = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "conversation-1".into())
        .await
        .unwrap();

    assert!(!allocation.reused);
    assert_eq!(allocation.branch_name, "aion/chat/conversation-1");
    assert_eq!(allocation.base_ref, "refs/heads/master");
    assert!(allocation.worktree_path.join("README.md").is_file());
}

#[tokio::test]
async fn returns_the_same_matching_worktree_on_retry() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    init_repository(source.path());
    let manager = WorktreeManager::new(storage.path().join("worktrees"));

    let first = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "conversation-1".into())
        .await
        .unwrap();
    let second = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "conversation-1".into())
        .await
        .unwrap();

    assert!(second.reused);
    assert_eq!(second.worktree_path, first.worktree_path);
    assert_eq!(second.branch_name, first.branch_name);
}

#[tokio::test]
async fn rejects_a_non_git_workspace_without_initializing_it() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    let manager = WorktreeManager::new(storage.path().join("worktrees"));

    let error = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "conversation-1".into())
        .await
        .unwrap_err();

    assert!(matches!(error, WorktreeError::NotGitRepository { .. }));
    assert!(!source.path().join(".git").exists());
}

#[tokio::test]
async fn refuses_storage_inside_the_source_repository() {
    let source = TempDir::new().unwrap();
    init_repository(source.path());
    let manager = WorktreeManager::new(source.path().join(".aion-worktrees"));

    let error = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "conversation-1".into())
        .await
        .unwrap_err();

    assert!(matches!(error, WorktreeError::StorageInsideRepository { .. }));
}

#[tokio::test]
async fn allows_storage_under_an_ignored_folder_of_the_source_repository() {
    // The live host keeps its data in the ignored `.cc-command-center/`
    // folder of its own source checkout, so Uriel's own repository must still
    // get conversation worktrees.
    let source = TempDir::new().unwrap();
    let repository = init_repository(source.path());
    std::fs::write(source.path().join(".gitignore"), ".cc-command-center/\n").unwrap();
    commit_all(&repository, "ignore host data");
    let manager = WorktreeManager::new(source.path().join(".cc-command-center/runtime/host-data/worktrees"));

    let allocation = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "conversation-1".into())
        .await
        .unwrap();

    assert!(allocation.worktree_path.join("README.md").is_file());
    let mut options = git2::StatusOptions::new();
    options.include_untracked(true).include_ignored(false);
    let statuses = repository.statuses(Some(&mut options)).unwrap();
    let dirty: Vec<_> = statuses
        .iter()
        .map(|entry| (entry.path().map(str::to_owned), entry.status()))
        .collect();
    assert!(dirty.is_empty(), "source checkout must stay clean: {dirty:?}");
}

#[tokio::test]
async fn refuses_storage_at_the_source_repository_root_or_git_directory() {
    let source = TempDir::new().unwrap();
    init_repository(source.path());

    for storage in [source.path().to_path_buf(), source.path().join(".git/aion-worktrees")] {
        let error = WorktreeManager::new(storage)
            .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "conversation-1".into())
            .await
            .unwrap_err();
        assert!(matches!(error, WorktreeError::StorageInsideRepository { .. }));
    }
}

#[tokio::test]
async fn dirty_unmerged_work_is_not_cleanup_eligible() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    init_repository(source.path());
    let manager = WorktreeManager::new(storage.path().join("worktrees"));
    let allocation = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "conversation-1".into())
        .await
        .unwrap();
    std::fs::write(
        allocation.worktree_path.join("README.md"),
        "changed but not committed\n",
    )
    .unwrap();

    let readiness = manager
        .cleanup_readiness(
            source.path().to_path_buf(),
            allocation.worktree_path,
            allocation.base_ref,
        )
        .await
        .unwrap();

    assert!(!readiness.can_remove);
    assert_eq!(readiness.blockers, vec![CleanupBlocker::Dirty]);
}

#[tokio::test]
async fn clean_unmerged_commit_is_not_cleanup_eligible() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    init_repository(source.path());
    let manager = WorktreeManager::new(storage.path().join("worktrees"));
    let allocation = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "conversation-1".into())
        .await
        .unwrap();
    let linked = Repository::open(&allocation.worktree_path).unwrap();
    std::fs::write(allocation.worktree_path.join("feature.txt"), "feature\n").unwrap();
    commit_all(&linked, "feature");

    let readiness = manager
        .cleanup_readiness(
            source.path().to_path_buf(),
            allocation.worktree_path,
            allocation.base_ref,
        )
        .await
        .unwrap();

    assert!(!readiness.can_remove);
    assert_eq!(readiness.blockers, vec![CleanupBlocker::Unmerged]);
}

#[tokio::test]
async fn clean_worktree_is_cleanup_eligible_after_its_commit_is_merged() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    let primary = init_repository(source.path());
    let manager = WorktreeManager::new(storage.path().join("worktrees"));
    let allocation = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "conversation-1".into())
        .await
        .unwrap();
    let linked = Repository::open(&allocation.worktree_path).unwrap();
    std::fs::write(allocation.worktree_path.join("feature.txt"), "feature\n").unwrap();
    commit_all(&linked, "feature");
    let feature_commit = linked.head().unwrap().peel_to_commit().unwrap();
    let mut base = primary.find_branch("master", git2::BranchType::Local).unwrap();
    base.get_mut()
        .set_target(feature_commit.id(), "merge test feature")
        .unwrap();
    primary.set_head("refs/heads/master").unwrap();
    primary
        .checkout_head(Some(git2::build::CheckoutBuilder::new().force()))
        .unwrap();

    let readiness = manager
        .cleanup_readiness(
            source.path().to_path_buf(),
            allocation.worktree_path,
            allocation.base_ref,
        )
        .await
        .unwrap();

    assert!(readiness.can_remove);
    assert!(readiness.blockers.is_empty());
}

#[test]
fn readable_label_keeps_names_and_rejects_opaque_ids() {
    use super::manager::readable_label;
    assert_eq!(readable_label("Sample Project").as_deref(), Some("sample-project"));
    assert_eq!(
        readable_label("  Example Studio / Dev!  ").as_deref(),
        Some("example-studio-dev")
    );
    assert_eq!(readable_label("Uriel").as_deref(), Some("uriel"));
    assert_eq!(
        readable_label("An extremely long project name that keeps going").as_deref(),
        Some("an-extremely-long-project-name-t")
    );
    assert_eq!(readable_label("0a88c3e3"), None);
    assert_eq!(readable_label("01a0a9e9-4eba"), None);
    assert_eq!(readable_label("---"), None);
    assert_eq!(readable_label(""), None);
}

#[tokio::test]
async fn project_name_makes_the_folder_and_branch_readable() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    init_repository(source.path());
    let manager = WorktreeManager::new(storage.path().join("worktrees"));

    let planned = manager
        .plan_conversation(
            source.path().to_path_buf(),
            "project-1".into(),
            "d1842e6d".into(),
            Some("Sample Project Outreach".into()),
        )
        .await
        .unwrap();
    assert_eq!(planned.branch_name, "uriel/sample-project-outreach/d1842e6d");
    assert_eq!(
        planned.worktree_path.file_name().unwrap().to_string_lossy(),
        "sample-project-outreach-d1842e6d"
    );
    assert_eq!(planned.worktree_name, "aion-project-1-chat-d1842e6d");

    let allocation = manager.allocate_planned(planned).await.unwrap();
    assert!(allocation.worktree_path.join("README.md").is_file());
    let linked = Repository::open(&allocation.worktree_path).unwrap();
    assert_eq!(
        linked.head().unwrap().shorthand().ok(),
        Some("uriel/sample-project-outreach/d1842e6d")
    );
}

#[tokio::test]
async fn opaque_project_name_falls_back_to_the_repository_folder() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    let repository_root = source.path().join("Sample Project");
    init_repository(&repository_root);
    let manager = WorktreeManager::new(storage.path().join("worktrees"));

    let planned = manager
        .plan_conversation(
            repository_root,
            "project-1".into(),
            "d1842e6d".into(),
            Some("0a88c3e3".into()),
        )
        .await
        .unwrap();
    assert_eq!(planned.branch_name, "uriel/sample-project/d1842e6d");
}

#[tokio::test]
async fn a_chat_with_a_legacy_branch_keeps_its_legacy_identity() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    let repository = init_repository(source.path());
    let head = repository.head().unwrap().peel_to_commit().unwrap();
    repository.branch("aion/chat/d1842e6d", &head, false).unwrap();
    let manager = WorktreeManager::new(storage.path().join("worktrees"));

    let planned = manager
        .plan_conversation(
            source.path().to_path_buf(),
            "project-1".into(),
            "d1842e6d".into(),
            Some("Sample Project".into()),
        )
        .await
        .unwrap();
    assert_eq!(planned.branch_name, "aion/chat/d1842e6d");
    assert_eq!(planned.worktree_path.file_name().unwrap().to_string_lossy(), "d1842e6d");
}

#[tokio::test]
async fn an_existing_legacy_worktree_is_reused_not_duplicated() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    init_repository(source.path());
    let manager = WorktreeManager::new(storage.path().join("worktrees"));
    let legacy = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "d1842e6d".into())
        .await
        .unwrap();
    assert_eq!(legacy.branch_name, "aion/chat/d1842e6d");

    let planned = manager
        .plan_conversation(
            source.path().to_path_buf(),
            "project-1".into(),
            "d1842e6d".into(),
            Some("Sample Project".into()),
        )
        .await
        .unwrap();
    let reused = manager.allocate_planned(planned).await.unwrap();
    assert!(reused.reused);
    assert_eq!(reused.branch_name, legacy.branch_name);
    assert_eq!(reused.worktree_path, legacy.worktree_path);
}

#[tokio::test]
async fn initialize_repository_commits_existing_files_so_worktrees_can_branch() {
    let root = TempDir::new().unwrap();
    let project = root.path().join("project");
    std::fs::create_dir_all(project.join("docs")).unwrap();
    std::fs::write(project.join("docs/notes.md"), "notes\n").unwrap();
    let manager = WorktreeManager::new(root.path().join("worktrees"));

    assert!(!manager.workspace_has_repository(project.clone()).await.unwrap());
    assert!(manager.initialize_repository(project.clone()).await.unwrap());
    assert!(manager.workspace_has_repository(project.clone()).await.unwrap());

    let repository = Repository::open(&project).unwrap();
    let tree = repository.head().unwrap().peel_to_tree().unwrap();
    assert!(tree.get_path(Path::new("docs/notes.md")).is_ok());
    manager
        .allocate_conversation(project.clone(), "project-1".into(), "conversation-1".into())
        .await
        .expect("initialized folder hosts a worktree");

    assert!(!manager.initialize_repository(project).await.unwrap());
}

#[tokio::test]
async fn initialize_repository_refuses_folders_inside_another_repository() {
    let root = TempDir::new().unwrap();
    let outer = root.path().join("outer");
    std::fs::create_dir_all(outer.join("inner")).unwrap();
    init_repository(&outer);
    let manager = WorktreeManager::new(root.path().join("worktrees"));

    let error = manager.initialize_repository(outer.join("inner")).await.unwrap_err();

    assert!(matches!(error, WorktreeError::InsideRepository { .. }));
    assert!(!outer.join("inner/.git").exists());
}
