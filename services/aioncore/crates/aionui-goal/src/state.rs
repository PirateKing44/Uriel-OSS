//! RouterState. Holds Arc-wrapped dependencies only; construction happens in
//! `aionui-app`.

use std::sync::Arc;

use aionui_ai_agent::RuntimeTokenService;

use crate::service::GoalService;
use crate::tool::GoalTools;

#[derive(Clone)]
pub struct GoalRouterState {
    pub service: Arc<GoalService>,
    pub tools: Arc<GoalTools>,
    pub runtime_token_service: Arc<RuntimeTokenService>,
}
