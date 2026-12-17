use std::path::PathBuf;

/// Result of allocating a linked worktree for a conversation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorktreeAllocation {
    pub project_id: String,
    pub conversation_id: String,
    pub repository_root: PathBuf,
    pub worktree_path: PathBuf,
    pub worktree_name: String,
    pub branch_name: String,
    pub base_ref: String,
    pub base_commit: String,
    pub reused: bool,
}

/// One repository exposed inside a composite multi-root workspace.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorkspaceRepositoryAllocation {
    pub relative_path: PathBuf,
    pub allocation: WorktreeAllocation,
}

/// Runtime workspace for either one Git repository or a container of them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorkspaceAllocation {
    pub source_root: PathBuf,
    pub workspace_path: PathBuf,
    pub repositories: Vec<WorkspaceRepositoryAllocation>,
    pub shared_paths: Vec<PathBuf>,
    pub multi_root: bool,
}

/// Current observable state of a linked worktree.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorktreeState {
    pub worktree_path: PathBuf,
    pub branch_name: Option<String>,
    pub head_commit: String,
    pub dirty: bool,
    pub conflicted: bool,
}

/// A reason automatic cleanup must not proceed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CleanupBlocker {
    Dirty,
    Conflicted,
    Unmerged,
}

/// Conservative cleanup decision for a linked worktree.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CleanupReadiness {
    pub can_remove: bool,
    pub blockers: Vec<CleanupBlocker>,
    pub state: WorktreeState,
}

#[derive(Debug, thiserror::Error)]
pub enum WorktreeError {
    #[error("explicit approval of this integration preview is required")]
    ApprovalRequired,
    #[error("this integration requires recovery; work is preserved")]
    RecoveryRequired,
    #[error("the reviewed commits changed; refresh the preview before integrating")]
    StaleReview,
    #[error("integration has conflicts; both worktrees were preserved")]
    IntegrationConflict,
    #[error("commit or preserve uncommitted changes before integrating")]
    UncommittedChanges,
    #[error("a Git operation is already in progress")]
    IntegrationBusy,
    #[error("worktree persistence failed")]
    Persistence(#[from] aionui_db::DbError),
    #[error("worktree ownership or identity requires review")]
    OwnershipMismatch,
    #[error("worktree identifier is empty after normalization: {field}")]
    InvalidIdentifier { field: &'static str },
    #[error("repository path does not exist or is not a directory: {path}")]
    RepositoryUnavailable { path: PathBuf },
    #[error("path is not a Git repository root: {path}")]
    NotGitRepository { path: PathBuf },
    #[error("workspace contains more than {limit} Git repositories; select a smaller folder")]
    TooManyRepositories { limit: usize },
    #[error("folder is inside an existing Git repository: {path}")]
    InsideRepository { path: PathBuf },
    #[error("bare Git repositories cannot host coding worktrees: {path}")]
    BareRepository { path: PathBuf },
    #[error("the source repository has no commit to use as a worktree base")]
    UnbornHead,
    #[error("the source repository is detached; select a branch before creating a coding worktree")]
    DetachedHead,
    #[error("the configured worktree storage is inside the source repository: {path}")]
    StorageInsideRepository { path: PathBuf },
    #[error("the target path is occupied by something other than the expected worktree: {path}")]
    TargetOccupied { path: PathBuf },
    #[error("the expected worktree branch already exists without its recorded worktree: {branch}")]
    OrphanedBranch { branch: String },
    #[error("the existing worktree does not match the requested repository, path, or branch: {path}")]
    ExistingWorktreeMismatch { path: PathBuf },
    #[error("Git operation failed during {operation}: {message}")]
    Git { operation: &'static str, message: String },
    #[error("filesystem operation failed during {operation}: {message}")]
    Io { operation: &'static str, message: String },
    #[error("worktree operation task failed: {message}")]
    TaskJoin { message: String },
}

impl WorktreeError {
    pub(super) fn git(operation: &'static str, error: git2::Error) -> Self {
        Self::Git {
            operation,
            message: error.message().to_owned(),
        }
    }

    pub(super) fn io(operation: &'static str, error: std::io::Error) -> Self {
        Self::Io {
            operation,
            message: error.to_string(),
        }
    }
}
