//! RouterState. Holds Arc-wrapped dependencies only; construction happens in
//! `aionui-app`.

use std::sync::Arc;

use aionui_auth::HostOwner;

use crate::service::HermesService;

#[derive(Clone)]
pub struct HermesRouterState {
    pub service: Arc<HermesService>,
    /// Hermes drives the gateways of the macOS user the host runs as, so only
    /// the host owner may use it (answered by the composition layer).
    pub owner: Arc<dyn HostOwner>,
}
