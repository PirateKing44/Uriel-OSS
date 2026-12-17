//! The integrations this host can switch, and the port each one implements.

use aionui_api_types::IntegrationsSettingsDto;
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Integration {
    GrokBot,
    Hermes,
}

impl Integration {
    pub const ALL: [Integration; 2] = [Integration::GrokBot, Integration::Hermes];

    /// Whether `settings` has this integration switched on.
    pub fn enabled_in(self, settings: &IntegrationsSettingsDto) -> bool {
        match self {
            Self::GrokBot => settings.grok_bot_enabled,
            Self::Hermes => settings.hermes_enabled,
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::GrokBot => "grokbot",
            Self::Hermes => "hermes",
        }
    }
}

/// Implemented (in the composition layer) over each integration's service.
///
/// Called synchronously, so a request made after `PUT /api/integrations`
/// answers already sees the new state. Slow teardown (closing a debugger
/// socket, dropping gateway connections) must be spawned, not awaited.
pub trait IntegrationSwitch: Send + Sync {
    fn set_enabled(&self, enabled: bool);
}

#[derive(Debug, Error)]
pub enum IntegrationsError {
    #[error("integration settings could not be saved: {0}")]
    Storage(String),
}

impl IntegrationsError {
    pub const fn code(&self) -> &'static str {
        match self {
            Self::Storage(_) => "INTEGRATIONS_STORAGE",
        }
    }
}
