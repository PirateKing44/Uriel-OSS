//! The switches' business logic: read, partial update, persist, apply, push.

use std::path::Path;
use std::sync::{Arc, Mutex};

use aionui_api_types::{
    INTEGRATIONS_SETTINGS_CHANGED_EVENT, IntegrationsSettingsDto, UpdateIntegrationsRequest, WebSocketMessage,
};
use aionui_realtime::EventBroadcaster;

use crate::domain::{Integration, IntegrationSwitch, IntegrationsError};
use crate::store::SettingsFile;

pub struct IntegrationsService {
    file: SettingsFile,
    bus: Arc<dyn EventBroadcaster>,
    current: Mutex<IntegrationsSettingsDto>,
    switches: Mutex<Vec<(Integration, Arc<dyn IntegrationSwitch>)>>,
    /// Serialises updates, so two PUTs cannot interleave save and apply.
    updating: tokio::sync::Mutex<()>,
}

impl IntegrationsService {
    /// Load the persisted switches (both off when there is no valid file).
    pub fn load(file: SettingsFile, bus: Arc<dyn EventBroadcaster>) -> Self {
        let current = file.load();
        tracing::info!(
            grok_bot = current.grok_bot_enabled,
            hermes = current.hermes_enabled,
            "integrations: switches loaded"
        );
        Self {
            file,
            bus,
            current: Mutex::new(current),
            switches: Mutex::new(Vec::new()),
            updating: tokio::sync::Mutex::new(()),
        }
    }

    /// [`Self::load`] from `{data_dir}/integrations/settings.json`.
    pub fn in_data_dir(data_dir: &Path, bus: Arc<dyn EventBroadcaster>) -> Self {
        Self::load(SettingsFile::in_data_dir(data_dir), bus)
    }

    pub fn settings(&self) -> IntegrationsSettingsDto {
        *self.current.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// Register an integration and apply its current switch to it at once, so
    /// it never runs while switched off.
    pub fn attach(&self, integration: Integration, switch: Arc<dyn IntegrationSwitch>) {
        switch.set_enabled(integration.enabled_in(&self.settings()));
        self.switches
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .push((integration, switch));
    }

    /// Apply a partial update. The new state is saved first; only once it is on
    /// disk are the integrations told and every signed-in client pushed
    /// `integrations.settingsChanged`. Nothing is pushed when nothing changed.
    pub async fn update(
        &self,
        request: UpdateIntegrationsRequest,
    ) -> Result<IntegrationsSettingsDto, IntegrationsError> {
        let _serial = self.updating.lock().await;
        let before = self.settings();
        let next = IntegrationsSettingsDto {
            grok_bot_enabled: request.grok_bot_enabled.unwrap_or(before.grok_bot_enabled),
            hermes_enabled: request.hermes_enabled.unwrap_or(before.hermes_enabled),
        };
        if next == before {
            return Ok(next);
        }
        self.file.save(&next).await?;
        *self.current.lock().unwrap_or_else(|p| p.into_inner()) = next;

        let switches: Vec<(Integration, Arc<dyn IntegrationSwitch>)> =
            self.switches.lock().unwrap_or_else(|p| p.into_inner()).clone();
        for integration in Integration::ALL {
            let enabled = integration.enabled_in(&next);
            if integration.enabled_in(&before) == enabled {
                continue;
            }
            tracing::info!(
                integration = integration.as_str(),
                enabled,
                "integrations: switch changed"
            );
            for (_, switch) in switches.iter().filter(|(kind, _)| *kind == integration) {
                switch.set_enabled(enabled);
            }
        }

        match serde_json::to_value(next) {
            Ok(data) => self
                .bus
                .broadcast(WebSocketMessage::new(INTEGRATIONS_SETTINGS_CHANGED_EVENT, data)),
            Err(error) => tracing::error!(%error, "integrations: settings event did not serialize"),
        }
        Ok(next)
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use serde_json::{Value, json};

    use super::*;

    #[derive(Default)]
    struct FakeBus(Mutex<Vec<WebSocketMessage<Value>>>);

    impl EventBroadcaster for FakeBus {
        fn broadcast(&self, event: WebSocketMessage<Value>) {
            self.0.lock().unwrap().push(event);
        }
    }

    /// Records every call, as the integration would see it.
    #[derive(Default)]
    struct FakeSwitch {
        calls: Mutex<Vec<bool>>,
        count: AtomicUsize,
    }

    impl IntegrationSwitch for FakeSwitch {
        fn set_enabled(&self, enabled: bool) {
            self.count.fetch_add(1, Ordering::SeqCst);
            self.calls.lock().unwrap().push(enabled);
        }
    }

    fn setup(dir: &Path) -> (IntegrationsService, Arc<FakeBus>, Arc<FakeSwitch>, Arc<FakeSwitch>) {
        let bus = Arc::new(FakeBus::default());
        let service = IntegrationsService::in_data_dir(dir, bus.clone());
        let grok = Arc::new(FakeSwitch::default());
        let hermes = Arc::new(FakeSwitch::default());
        service.attach(Integration::GrokBot, grok.clone());
        service.attach(Integration::Hermes, hermes.clone());
        (service, bus, grok, hermes)
    }

    #[tokio::test]
    async fn off_by_default_and_applied_on_attach() {
        let dir = tempfile::tempdir().unwrap();
        let (service, bus, grok, hermes) = setup(dir.path());
        assert_eq!(service.settings(), IntegrationsSettingsDto::default());
        assert_eq!(*grok.calls.lock().unwrap(), vec![false]);
        assert_eq!(*hermes.calls.lock().unwrap(), vec![false]);
        assert!(bus.0.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn partial_update_persists_applies_and_pushes_once() {
        let dir = tempfile::tempdir().unwrap();
        let (service, bus, grok, hermes) = setup(dir.path());

        let next = service
            .update(UpdateIntegrationsRequest {
                grok_bot_enabled: Some(true),
                hermes_enabled: None,
            })
            .await
            .unwrap();
        assert!(next.grok_bot_enabled && !next.hermes_enabled);
        assert_eq!(*grok.calls.lock().unwrap(), vec![false, true]);
        assert_eq!(
            *hermes.calls.lock().unwrap(),
            vec![false],
            "an untouched switch is not re-applied"
        );

        let events = std::mem::take(&mut *bus.0.lock().unwrap());
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].name, INTEGRATIONS_SETTINGS_CHANGED_EVENT);
        assert_eq!(events[0].data, json!({"grokBotEnabled": true, "hermesEnabled": false}));

        // The same value again changes nothing and pushes nothing.
        service
            .update(UpdateIntegrationsRequest {
                grok_bot_enabled: Some(true),
                hermes_enabled: Some(false),
            })
            .await
            .unwrap();
        assert!(bus.0.lock().unwrap().is_empty());
        assert_eq!(grok.count.load(Ordering::SeqCst), 2);

        // A restart reads the saved state back.
        let reloaded = IntegrationsService::in_data_dir(dir.path(), Arc::new(FakeBus::default()));
        assert_eq!(reloaded.settings(), next);
    }

    #[tokio::test]
    async fn a_failed_save_changes_nothing() {
        let dir = tempfile::tempdir().unwrap();
        // A file where the directory should be: the save cannot create it.
        std::fs::write(dir.path().join("integrations"), b"").unwrap();
        let (service, bus, grok, _hermes) = setup(dir.path());
        let error = service
            .update(UpdateIntegrationsRequest {
                grok_bot_enabled: Some(true),
                hermes_enabled: None,
            })
            .await
            .unwrap_err();
        assert_eq!(error.code(), "INTEGRATIONS_STORAGE");
        assert_eq!(service.settings(), IntegrationsSettingsDto::default());
        assert_eq!(*grok.calls.lock().unwrap(), vec![false]);
        assert!(bus.0.lock().unwrap().is_empty());
    }
}
