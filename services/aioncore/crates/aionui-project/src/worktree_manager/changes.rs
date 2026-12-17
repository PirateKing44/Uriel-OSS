use git2::{DiffFormat, DiffOptions, Repository, StatusOptions};

use super::lifecycle::allocation_from_record;
use super::manager::repository_id;
use super::{WorktreeAllocation, WorktreeError, WorktreeManager};
use crate::ProjectService;

#[derive(Debug)]
pub struct WorktreeChanges {
    pub head_commit: String,
    pub base_commit: String,
    pub dirty: bool,
    pub conflicted: bool,
    pub files: Vec<String>,
    pub patch: String,
    pub patch_truncated: bool,
}

impl WorktreeManager {
    pub async fn changes(&self, allocation: WorktreeAllocation) -> Result<WorktreeChanges, WorktreeError> {
        self.verify(allocation.clone()).await?;
        tokio::task::spawn_blocking(move || {
            let git = |error| WorktreeError::git("inspect worktree changes", error);
            let repo = Repository::open(&allocation.worktree_path).map_err(git)?;
            let head = repo.head().and_then(|head| head.peel_to_commit()).map_err(git)?.id();
            let base = repo
                .find_commit(allocation.base_commit.parse().map_err(git)?)
                .and_then(|c| c.tree())
                .map_err(git)?;
            let mut options = DiffOptions::new();
            options
                .include_untracked(true)
                .recurse_untracked_dirs(true)
                .show_untracked_content(true)
                .max_size(1024 * 1024);
            let diff = repo
                .diff_tree_to_workdir_with_index(Some(&base), Some(&mut options))
                .map_err(git)?;
            let (files, patch, patch_truncated) = describe_diff(&diff)?;
            let mut status_options = StatusOptions::new();
            status_options.include_untracked(true).recurse_untracked_dirs(true);
            let status = repo.statuses(Some(&mut status_options)).map_err(git)?;
            if repo.head().and_then(|h| h.peel_to_commit()).map_err(git)?.id() != head {
                return Err(WorktreeError::StaleReview);
            }
            Ok(WorktreeChanges {
                head_commit: head.to_string(),
                base_commit: allocation.base_commit,
                dirty: !status.is_empty(),
                conflicted: status.iter().any(|s| s.status().is_conflicted()),
                files,
                patch,
                patch_truncated,
            })
        })
        .await
        .map_err(|error| WorktreeError::TaskJoin {
            message: error.to_string(),
        })?
    }
}

impl ProjectService {
    pub async fn worktree_changes(
        &self,
        user: &str,
        project: &str,
        conversation: &str,
        requested_repository_id: Option<&str>,
    ) -> Result<WorktreeChanges, WorktreeError> {
        let _lock = self.worktree_lock.lock().await;
        self.store
            .get_project(user, project)
            .await?
            .ok_or(WorktreeError::OwnershipMismatch)?;
        self.reconcile_worktrees_locked().await?;
        let record = self
            .store
            .list_worktrees(user, project)
            .await?
            .into_iter()
            .filter(|record| record.conversation_id == conversation && record.state == "ready")
            .filter(|record| {
                requested_repository_id
                    .is_none_or(|requested| repository_id(std::path::Path::new(&record.repository_root)) == requested)
            })
            .collect::<Vec<_>>();
        let [record] = record.as_slice() else {
            return Err(WorktreeError::OwnershipMismatch);
        };
        let record = record.clone();
        self.worktree_manager.changes(allocation_from_record(&record)).await
    }
}

pub(super) fn describe_diff(diff: &git2::Diff<'_>) -> Result<(Vec<String>, String, bool), WorktreeError> {
    let files = diff
        .deltas()
        .filter_map(|delta| {
            delta
                .new_file()
                .path()
                .or(delta.old_file().path())
                .map(|path| path.to_string_lossy().into_owned())
        })
        .collect();
    let mut patch = Vec::new();
    let mut truncated = false;
    diff.print(DiffFormat::Patch, |_, _, line| {
        if truncated {
            return true;
        }
        if patch.len() + line.content().len() + 1 > 512 * 1024 {
            truncated = true;
            return true;
        }
        if matches!(line.origin(), '+' | '-' | ' ') {
            patch.push(line.origin() as u8);
        }
        patch.extend_from_slice(line.content());
        true
    })
    .map_err(|error| WorktreeError::git("render worktree diff", error))?;
    Ok((files, String::from_utf8_lossy(&patch).into_owned(), truncated))
}
