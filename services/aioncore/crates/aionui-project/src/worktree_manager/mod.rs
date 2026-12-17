//! Conversation and team worktree lifecycle.
//!
//! This module owns linked-worktree allocation, seeding new worktrees from the
//! main checkout, and parking: a clean worktree whose conversation is archived
//! or deleted has its folder removed while its branch keeps every commit, and
//! an unarchived conversation's worktree is rebuilt from that branch.

mod activity;
mod changes;
mod handoff;
mod integration;
mod integration_service;
mod lifecycle;
mod manager;
mod parking;
mod parking_service;
mod seed;
mod types;

pub use activity::{WorktreeActivity, WorktreeReservation};
pub use changes::WorktreeChanges;
pub use integration::{IntegrationReview, IntegrationTarget, PreparedIntegration};
pub use integration_service::ReviewedIntegration;
pub use lifecycle::WorktreeRecovery;
pub use manager::WorktreeManager;
pub(crate) use manager::repository_id;
pub use parking::{ParkOutcome, ReleaseOutcome};
pub use parking_service::{WorktreeDeleteHook, WorktreeSyncReport};
pub use types::{
    CleanupBlocker, CleanupReadiness, WorkspaceAllocation, WorkspaceRepositoryAllocation, WorktreeAllocation,
    WorktreeError, WorktreeState,
};

#[cfg(test)]
mod changes_tests;
#[cfg(test)]
mod handoff_tests;
#[cfg(test)]
mod integration_service_tests;
#[cfg(test)]
mod integration_tests;
#[cfg(test)]
mod lifecycle_tests;
#[cfg(test)]
mod parking_tests;
#[cfg(test)]
mod seed_tests;
#[cfg(test)]
mod tests;
