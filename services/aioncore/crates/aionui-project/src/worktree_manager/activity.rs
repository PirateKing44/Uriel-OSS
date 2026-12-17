use std::sync::Arc;

use super::WorktreeError;

/// Composition supplies the runtime's atomic idle check + turn-start gate.
/// Missing injection must fail closed, never assume agents are idle.
pub trait WorktreeActivity: Send + Sync {
    fn reserve(
        self: Arc<Self>,
        operation: &str,
        conversations: &[String],
    ) -> Result<Box<dyn WorktreeReservation>, WorktreeError>;
    fn quarantine(&self, operation: &str, conversations: &[String]) -> Result<(), WorktreeError>;
    fn release_quarantine(&self, operation: &str) -> Result<(), WorktreeError>;
}

/// Kept alive for the entire owned operation, including spawned Git work.
pub trait WorktreeReservation: Send + Sync {}
