use git2::{Repository, build::CheckoutBuilder};
use tempfile::TempDir;

use super::tests::{commit_all, init_repository};
use super::{IntegrationTarget, WorktreeError, WorktreeManager};

async fn fixture() -> (TempDir, WorktreeManager, IntegrationTarget, IntegrationTarget) {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let manager = WorktreeManager::new(root.path().join("worktrees"));
    let source = manager
        .allocate_conversation(root.path().join("repo"), "project".into(), "source".into())
        .await
        .unwrap();
    let target = manager
        .allocate_conversation(root.path().join("repo"), "project".into(), "leader".into())
        .await
        .unwrap();
    let src = IntegrationTarget {
        repository_root: source.repository_root,
        path: source.worktree_path,
        branch_ref: format!("refs/heads/{}", source.branch_name),
    };
    let dst = IntegrationTarget {
        repository_root: target.repository_root,
        path: target.worktree_path,
        branch_ref: format!("refs/heads/{}", target.branch_name),
    };
    std::fs::write(src.path.join("module.txt"), "teammate output\n").unwrap();
    commit_all(&Repository::open(&src.path).unwrap(), "teammate deliverable");
    (root, manager, src, dst)
}

fn head(target: &IntegrationTarget) -> String {
    Repository::open(&target.path)
        .unwrap()
        .head()
        .unwrap()
        .target()
        .unwrap()
        .to_string()
}

fn add_local_submodule(target: &IntegrationTarget) -> git2::Oid {
    let parent = Repository::open(&target.path).unwrap();
    let mut module = parent
        .submodule(
            "/unused/local-test-dependency",
            std::path::Path::new("dependency"),
            false,
        )
        .unwrap();
    let child = init_repository(&target.path.join("dependency"));
    let child_head = child.head().unwrap().target().unwrap();
    module.add_finalize().unwrap();
    commit_all(&parent, "record local dependency gitlink");
    child_head
}

#[tokio::test]
async fn integrating_a_submodule_records_its_gitlink_without_fetching_or_modifying_its_checkout() {
    let (root, manager, source, target) = fixture().await;
    let module_head = add_local_submodule(&source);
    let prepared = manager
        .prepare_integration(source.clone(), target.clone(), head(&source), head(&target))
        .await
        .unwrap();
    manager
        .apply_prepared_integration(target.clone(), prepared)
        .await
        .unwrap();
    let target_repo = Repository::open(&target.path).unwrap();
    let tree = target_repo.head().unwrap().peel_to_tree().unwrap();
    let gitlink = tree.get_path(std::path::Path::new("dependency")).unwrap();
    assert_eq!(gitlink.filemode(), 0o160000);
    assert_eq!(gitlink.id(), module_head);
    assert!(
        !target.path.join("dependency/README.md").exists(),
        "integration must not fetch/init a submodule"
    );
    assert!(!root.path().join("repo/.gitmodules").exists());
    assert_eq!(
        std::fs::read_to_string(source.path.join("dependency/README.md")).unwrap(),
        "baseline\n"
    );
}

#[tokio::test]
async fn dirty_initialized_submodule_blocks_review_and_preserves_nested_work() {
    let (_root, manager, source, target) = fixture().await;
    add_local_submodule(&source);
    let prepared = manager
        .prepare_integration(source.clone(), target.clone(), head(&source), head(&target))
        .await
        .unwrap();
    manager
        .apply_prepared_integration(target.clone(), prepared)
        .await
        .unwrap();
    // Local-only fixture initialization; no credentials, hooks, or network.
    Repository::clone(
        source.path.join("dependency").to_str().unwrap(),
        target.path.join("dependency"),
    )
    .unwrap();
    let before = head(&target);
    std::fs::write(target.path.join("dependency/README.md"), "unsaved nested work\n").unwrap();
    assert!(matches!(
        manager.review_integration(source, target.clone()).await,
        Err(WorktreeError::UncommittedChanges)
    ));
    assert_eq!(head(&target), before);
    assert_eq!(
        std::fs::read_to_string(target.path.join("dependency/README.md")).unwrap(),
        "unsaved nested work\n"
    );
}

#[tokio::test]
async fn review_and_prepare_leave_both_checkouts_and_base_unchanged() {
    let (root, manager, source, target) = fixture().await;
    let before = head(&target);
    let review = manager
        .review_integration(source.clone(), target.clone())
        .await
        .unwrap();
    assert_eq!(review.files, vec!["module.txt"]);
    assert!(review.patch.contains("teammate output"));
    let prepared = manager
        .prepare_integration(source, target.clone(), review.source_head, review.target_head)
        .await
        .unwrap();
    assert_ne!(prepared.result_head, before);
    assert_eq!(head(&target), before);
    assert!(!target.path.join("module.txt").exists());
    assert!(!root.path().join("repo/module.txt").exists());
}

#[tokio::test]
async fn applies_to_leader_only_and_replay_does_not_create_duplicate_commits() {
    let (root, manager, source, target) = fixture().await;
    let source_head = head(&source);
    let prepared = manager
        .prepare_integration(source.clone(), target.clone(), source_head.clone(), head(&target))
        .await
        .unwrap();
    manager
        .apply_prepared_integration(target.clone(), prepared.clone())
        .await
        .unwrap();
    manager
        .apply_prepared_integration(target.clone(), prepared.clone())
        .await
        .unwrap();
    assert_eq!(head(&target), prepared.result_head);
    assert_eq!(head(&source), source_head);
    assert_eq!(
        std::fs::read_to_string(target.path.join("module.txt")).unwrap(),
        "teammate output\n"
    );
    assert!(!root.path().join("repo/module.txt").exists());
    assert!(
        manager
            .review_integration(source, target)
            .await
            .unwrap()
            .already_integrated
    );
}

#[tokio::test]
async fn stale_preview_cannot_integrate_newer_source_work() {
    let (_root, manager, source, target) = fixture().await;
    let review = manager
        .review_integration(source.clone(), target.clone())
        .await
        .unwrap();
    std::fs::write(source.path.join("later.txt"), "not approved").unwrap();
    commit_all(&Repository::open(&source.path).unwrap(), "later source commit");
    assert!(matches!(
        manager
            .prepare_integration(source, target.clone(), review.source_head, review.target_head.clone())
            .await,
        Err(WorktreeError::StaleReview)
    ));
    assert_eq!(head(&target), review.target_head);
}

#[tokio::test]
async fn stale_target_cannot_be_overwritten_after_preparation() {
    let (_root, manager, source, target) = fixture().await;
    let prepared = manager
        .prepare_integration(source.clone(), target.clone(), head(&source), head(&target))
        .await
        .unwrap();
    std::fs::write(target.path.join("other.txt"), "independent work").unwrap();
    commit_all(&Repository::open(&target.path).unwrap(), "independent target commit");
    let changed_head = head(&target);
    assert!(matches!(
        manager.apply_prepared_integration(target.clone(), prepared).await,
        Err(WorktreeError::StaleReview)
    ));
    assert_eq!(head(&target), changed_head);
}

#[tokio::test]
async fn dirty_target_is_preserved_even_after_a_valid_preview() {
    let (_root, manager, source, target) = fixture().await;
    let prepared = manager
        .prepare_integration(source.clone(), target.clone(), head(&source), head(&target))
        .await
        .unwrap();
    std::fs::write(target.path.join("README.md"), "unsaved user edit").unwrap();
    assert!(matches!(
        manager.apply_prepared_integration(target.clone(), prepared).await,
        Err(WorktreeError::UncommittedChanges)
    ));
    assert_eq!(
        std::fs::read_to_string(target.path.join("README.md")).unwrap(),
        "unsaved user edit"
    );
}

#[tokio::test]
async fn conflicting_edits_are_previewed_without_writing_conflict_markers() {
    let (_root, manager, source, target) = fixture().await;
    std::fs::write(source.path.join("README.md"), "source change\n").unwrap();
    commit_all(&Repository::open(&source.path).unwrap(), "source conflict");
    std::fs::write(target.path.join("README.md"), "leader change\n").unwrap();
    commit_all(&Repository::open(&target.path).unwrap(), "target conflict");
    let review = manager
        .review_integration(source.clone(), target.clone())
        .await
        .unwrap();
    assert_eq!(review.conflicts, vec!["README.md"]);
    assert!(matches!(
        manager
            .prepare_integration(source, target.clone(), review.source_head, review.target_head)
            .await,
        Err(WorktreeError::IntegrationConflict)
    ));
    assert_eq!(
        std::fs::read_to_string(target.path.join("README.md")).unwrap(),
        "leader change\n"
    );
}

#[tokio::test]
async fn recorded_result_resumes_after_checkout_before_reference_update() {
    let (_root, manager, source, target) = fixture().await;
    let prepared = manager
        .prepare_integration(source.clone(), target.clone(), head(&source), head(&target))
        .await
        .unwrap();
    let repo = Repository::open(&target.path).unwrap();
    let result = repo
        .find_commit(git2::Oid::from_str(&prepared.result_head).unwrap())
        .unwrap();
    // Simulate interruption between the two non-atomic Git stages.
    repo.checkout_tree(result.as_object(), Some(CheckoutBuilder::new().safe()))
        .unwrap();
    assert_eq!(head(&target), prepared.target_head);
    manager
        .apply_prepared_integration(target.clone(), prepared.clone())
        .await
        .unwrap();
    assert_eq!(head(&target), prepared.result_head);
    assert!(repo.statuses(None).unwrap().is_empty());
}

#[tokio::test]
async fn recovery_never_overwrites_user_edits_after_interrupted_checkout() {
    let (_root, manager, source, target) = fixture().await;
    let prepared = manager
        .prepare_integration(source.clone(), target.clone(), head(&source), head(&target))
        .await
        .unwrap();
    let repo = Repository::open(&target.path).unwrap();
    let result = repo
        .find_commit(git2::Oid::from_str(&prepared.result_head).unwrap())
        .unwrap();
    repo.checkout_tree(result.as_object(), Some(CheckoutBuilder::new().safe()))
        .unwrap();
    std::fs::write(target.path.join("module.txt"), "new user work").unwrap();
    assert!(matches!(
        manager
            .apply_prepared_integration(target.clone(), prepared.clone())
            .await,
        Err(WorktreeError::UncommittedChanges)
    ));
    assert_eq!(head(&target), prepared.target_head);
    assert_eq!(
        std::fs::read_to_string(target.path.join("module.txt")).unwrap(),
        "new user work"
    );
}

#[tokio::test]
async fn integration_never_overwrites_an_ignored_local_file() {
    let (_root, manager, source, target) = fixture().await;
    let repo = Repository::open(&target.path).unwrap();
    // Ignored files are not reported by ordinary Git status, but can still be
    // valuable local data. The teammate has committed a file at the same path.
    std::fs::create_dir_all(repo.commondir().join("info")).unwrap();
    std::fs::write(repo.commondir().join("info/exclude"), "module.txt\n").unwrap();
    std::fs::write(target.path.join("module.txt"), "local ignored data").unwrap();
    let before = head(&target);
    let prepared = manager
        .prepare_integration(source.clone(), target.clone(), head(&source), before.clone())
        .await
        .unwrap();
    assert!(matches!(
        manager.apply_prepared_integration(target.clone(), prepared).await,
        Err(WorktreeError::Git {
            operation: "reviewed integration",
            ..
        })
    ));
    assert_eq!(head(&target), before);
    assert_eq!(
        std::fs::read_to_string(target.path.join("module.txt")).unwrap(),
        "local ignored data"
    );
}

#[tokio::test]
async fn an_existing_git_branch_lock_preserves_work_and_allows_exact_receipt_retry() {
    let (root, manager, source, target) = fixture().await;
    let before = head(&target);
    let prepared = manager
        .prepare_integration(source.clone(), target.clone(), head(&source), before.clone())
        .await
        .unwrap();
    let repo = Repository::open(&target.path).unwrap();
    let mut external_operation = repo.transaction().unwrap();
    external_operation.lock_ref(&target.branch_ref).unwrap();
    assert!(matches!(
        manager
            .apply_prepared_integration(target.clone(), prepared.clone())
            .await,
        Err(WorktreeError::Git {
            operation: "reviewed integration",
            ..
        })
    ));
    assert_eq!(head(&target), before);
    assert!(!target.path.join("module.txt").exists());
    assert!(!root.path().join("repo/module.txt").exists());
    // Only the operation that acquired the lock releases it. Integration must
    // never unlink another Git process's lock to make a retry succeed.
    assert!(repo.commondir().join(format!("{}.lock", target.branch_ref)).exists());
    drop(external_operation);
    manager
        .apply_prepared_integration(target.clone(), prepared.clone())
        .await
        .unwrap();
    assert_eq!(head(&target), prepared.result_head);
    assert_eq!(head(&source), prepared.source_head);
    assert!(repo.statuses(None).unwrap().is_empty());
}
