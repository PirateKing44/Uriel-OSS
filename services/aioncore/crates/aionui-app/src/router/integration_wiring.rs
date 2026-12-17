//! Composition-layer adapters between the integration switches
//! (`aionui-integrations`) and the integrations they switch (`aionui-grokbot`,
//! `aionui-hermes`), plus the host-owner policy that Grok Bot, Hermes and the
//! integration switches ask (`aionui_auth::HostOwner`).
//! Domain crates cannot depend on each other, so the binding lives here.

use std::sync::Arc;

use aionui_auth::HostOwner;
use aionui_db::IUserRepository;
use aionui_grokbot::GrokBotService;
use aionui_hermes::HermesService;
use aionui_integrations::IntegrationSwitch;

pub(crate) struct GrokBotSwitch(pub Arc<GrokBotService>);

impl IntegrationSwitch for GrokBotSwitch {
    fn set_enabled(&self, enabled: bool) {
        self.0.set_enabled(enabled);
    }
}

pub(crate) struct HermesSwitch(pub Arc<HermesService>);

impl IntegrationSwitch for HermesSwitch {
    fn set_enabled(&self, enabled: bool) {
        self.0.set_enabled(enabled);
    }
}

/// The host owner is the account that owns the host's default data: the
/// primary WebUI user (the seeded `system_default_user`, or `admin`), or, in
/// external-identity mode, the account that adopted the default user's data.
/// Anything the lookup cannot confirm is not the owner.
pub(crate) struct HostOwnerFromUsers {
    pub user_repo: Arc<dyn IUserRepository>,
}

#[async_trait::async_trait]
impl HostOwner for HostOwnerFromUsers {
    async fn is_host_owner(&self, user_id: &str) -> bool {
        match self.user_repo.get_primary_webui_user().await {
            Ok(Some(primary)) if primary.id == user_id => return true,
            Ok(_) => {}
            Err(error) => {
                tracing::warn!(%error, "host owner lookup failed");
                return false;
            }
        }
        match self.user_repo.is_default_data_adopter(user_id).await {
            Ok(adopter) => adopter,
            Err(error) => {
                tracing::warn!(%error, "host owner lookup failed");
                false
            }
        }
    }
}
