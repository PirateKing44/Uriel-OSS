//! RouterState. Holds Arc-wrapped dependencies only; construction happens in
//! `aionui-app`.

use std::sync::Arc;

use aionui_auth::HostOwner;

use crate::service::GrokBotService;

#[derive(Clone)]
pub struct GrokBotRouterState {
    pub service: Arc<GrokBotService>,
    /// Only the host owner may use the mirror (`access.rs`, answered by the composition layer).
    pub owner: Arc<dyn HostOwner>,
}
