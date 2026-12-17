//! Host integration switches (Grok Bot, Hermes).
//!
//! Both integrations are opt-in per host and off by default. The host enforces
//! the switch: while one is off its routes refuse requests and its background
//! work is stopped.

use serde::{Deserialize, Serialize};

/// Broadcast to every signed-in user when the switches change. Data:
/// [`IntegrationsSettingsDto`].
pub const INTEGRATIONS_SETTINGS_CHANGED_EVENT: &str = "integrations.settingsChanged";

/// `GET /api/integrations`, and the answer to `PUT /api/integrations`.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IntegrationsSettingsDto {
    pub grok_bot_enabled: bool,
    pub hermes_enabled: bool,
}

/// `GET /api/integrations` and the answer to `PUT /api/integrations`: the
/// switches, plus whether the caller is the host owner. Only the owner may
/// flip the switches or use either integration, so clients hide the tabs and
/// disable the switches when `isOwner` is false. `isOwner` is per caller, so
/// the `integrations.settingsChanged` push carries the bare
/// [`IntegrationsSettingsDto`] instead.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IntegrationsStateResponse {
    #[serde(flatten)]
    pub settings: IntegrationsSettingsDto,
    pub is_owner: bool,
}

/// `PUT /api/integrations`: a partial update; an absent field keeps its value.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateIntegrationsRequest {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub grok_bot_enabled: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hermes_enabled: Option<bool>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn settings_are_camel_case() {
        let dto = IntegrationsSettingsDto {
            grok_bot_enabled: true,
            hermes_enabled: false,
        };
        assert_eq!(
            serde_json::to_value(dto).unwrap(),
            json!({"grokBotEnabled": true, "hermesEnabled": false})
        );
    }

    #[test]
    fn state_response_flattens_the_settings_beside_is_owner() {
        let state = IntegrationsStateResponse {
            settings: IntegrationsSettingsDto {
                grok_bot_enabled: false,
                hermes_enabled: true,
            },
            is_owner: false,
        };
        let value = serde_json::to_value(state).unwrap();
        assert_eq!(
            value,
            json!({"grokBotEnabled": false, "hermesEnabled": true, "isOwner": false})
        );
        assert_eq!(
            serde_json::from_value::<IntegrationsStateResponse>(value).unwrap(),
            state
        );
    }

    #[test]
    fn update_is_partial() {
        let only_hermes: UpdateIntegrationsRequest = serde_json::from_value(json!({"hermesEnabled": true})).unwrap();
        assert_eq!(only_hermes.grok_bot_enabled, None);
        assert_eq!(only_hermes.hermes_enabled, Some(true));
        let empty: UpdateIntegrationsRequest = serde_json::from_value(json!({})).unwrap();
        assert_eq!(empty, UpdateIntegrationsRequest::default());
        assert!(serde_json::from_value::<UpdateIntegrationsRequest>(json!({"grokBotEnabled": "yes"})).is_err());
    }
}
