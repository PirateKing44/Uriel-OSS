//! RouterState. Holds Arc-wrapped dependencies only; construction happens in
//! `aionui-app`.

use std::sync::Arc;

use aionui_auth::HostOwner;

use crate::service::IntegrationsService;

#[derive(Clone)]
pub struct IntegrationsRouterState {
    pub service: Arc<IntegrationsService>,
    /// Only the host owner may flip the switches; everyone may read them.
    pub owner: Arc<dyn HostOwner>,
}
