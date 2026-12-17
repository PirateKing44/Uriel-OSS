use std::sync::Arc;

use crate::open_in::OpenInService;
use crate::service::ConversationService;
use aionui_ai_agent::{ActiveLeaseRegistry, IWorkerTaskManager};

/// Shared state for conversation route handlers.
#[derive(Clone)]
pub struct ConversationRouterState {
    pub service: ConversationService,
    pub task_manager: Arc<dyn IWorkerTaskManager>,
    pub active_leases: Arc<ActiveLeaseRegistry>,
    /// Launches applications on the host ("Open in"); built once by `aionui-app`.
    pub open_in: Arc<OpenInService>,
}
