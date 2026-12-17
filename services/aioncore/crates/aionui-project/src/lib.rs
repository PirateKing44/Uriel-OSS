//! Project / Folder creation-binding authority.
//!
//! `aionui-project` is the single authority for the consistency of the three
//! project-bind tables (`projects` / `folders` / `project_explorer`) and for
//! resource identity + containment. It holds only logic: SQL and transactions
//! live in `aionui-db` behind `IProjectStore`, injected as `Arc<dyn IProjectStore>`.
//!
//! Two pure modules ([`canonical`], [`containment`]) are safety/correctness
//! critical and filesystem-free; the rest is service orchestration.

pub mod agent_history;
pub mod canonical;
pub mod chat_files;
pub mod containment;
pub mod monitor;
pub mod routes;
mod routes_worktree;
pub mod runtime;
pub mod scm;
mod service;
pub mod types;
#[path = "worktree_manager/mod.rs"]
pub mod worktree;

pub use chat_files::ResolvedChatMessage;
pub use routes::{ProjectRouterState, project_routes};
pub use service::ProjectService;
pub use types::{
    AttachInput, FileOp, FolderDto, ProjectDetail, ProjectError, ProjectExplorerEntry, ProjectExplorerView,
    ReferenceInput, ResolveOutput, ResolvedResource, RuntimeStatus,
};
pub use worktree::{
    CleanupBlocker, CleanupReadiness, WorkspaceAllocation, WorkspaceRepositoryAllocation, WorktreeAllocation,
    WorktreeError, WorktreeManager, WorktreeState,
};
