//! Refresh the model picker through the native conversation backends.
//! No prompt is dispatched; the temporary backend is terminated after discovery.
use crate::error::AgentError;
use crate::session_agent::{catalog_partial_from_caps, resolve_session_cli_program};
use aionui_api_types::{AgentHandshake, AgentMetadata};
use aionui_process::Spawner;
use aionui_session::{
    BackendConnection, ClaudeConnection, CodexConnection, SessionBackend, SessionConfig, SessionSpec,
};
use std::sync::Arc;
use std::time::Duration;

pub(super) async fn discover(meta: &AgentMetadata, spawner: Arc<dyn Spawner>) -> Result<AgentHandshake, AgentError> {
    let backend_name = meta.backend.as_deref().unwrap_or_default();
    let connection: Box<dyn BackendConnection> = match backend_name {
        "claude" => Box::new(ClaudeConnection::new(spawner)),
        "codex" => Box::new(CodexConnection::new(spawner)),
        _ => return Err(AgentError::bad_request("Model discovery requires Claude or Codex")),
    };
    let workspace = tempfile::tempdir().map_err(|_| AgentError::internal("Cannot create model discovery workspace"))?;
    let mut config = SessionConfig {
        ephemeral: true,
        cwd: Some(workspace.path().to_string_lossy().into_owned()),
        cli_program: resolve_session_cli_program(backend_name, meta),
        spawn_env: meta
            .env
            .iter()
            .map(|entry| aionui_common::EnvVar {
                name: entry.name.clone(),
                value: entry.value.clone(),
            })
            .collect(),
        sandbox_mode: Some("read-only".into()),
        ..Default::default()
    };
    // Match the conversation's explicit provider configuration, including relays.
    if backend_name == "claude" {
        config.spawn_env.extend(
            crate::cc_switch::read_claude_provider_env()
                .into_iter()
                .map(|(name, value)| aionui_common::EnvVar { name, value }),
        );
    }
    let backend = connection
        .open_session(
            SessionSpec::Fresh {
                session_id: format!("model-discovery-{}", uuid::Uuid::now_v7()),
            },
            config,
        )
        .await
        .map_err(|_| AgentError::bad_gateway("Unable to start model discovery; check the agent connection"))?;
    let result = wait_for_models(backend.as_ref(), Duration::from_secs(35)).await;
    backend.terminate().await;
    match &result {
        Ok(_) => tracing::info!(agent_id = %meta.id, backend = backend_name, "Model catalog refreshed"),
        Err(_) => {
            tracing::warn!(agent_id = %meta.id, backend = backend_name, "Model discovery failed; retaining previous catalog")
        }
    }
    result
}

async fn wait_for_models(backend: &dyn SessionBackend, budget: Duration) -> Result<AgentHandshake, AgentError> {
    tokio::time::timeout(budget, async {
        loop {
            let mut caps = backend.capabilities();
            // A discovery session's read-only policy must not become a project default.
            caps.available_modes.clear();
            caps.current_mode = None;
            if !caps.available_models.is_empty()
                && let Some(catalog) = catalog_partial_from_caps(&caps)
            {
                return catalog;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    })
    .await
    .map_err(|_| AgentError::timeout("Model discovery timed out; previous model choices were retained"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use aionui_session::{BackendError, Capabilities, Command, CommandReceipt, ModelInfo, SessionEnvelope};
    use futures_util::stream::{self, BoxStream};
    use std::sync::atomic::{AtomicUsize, Ordering};

    struct DelayedCatalog {
        reads: AtomicUsize,
        ready_after: usize,
    }
    #[async_trait::async_trait]
    impl SessionBackend for DelayedCatalog {
        async fn dispatch(&self, _: Command) -> Result<CommandReceipt, BackendError> {
            panic!("model discovery must never dispatch a prompt")
        }
        fn events(&self) -> BoxStream<'static, SessionEnvelope> {
            Box::pin(stream::empty())
        }
        fn capabilities(&self) -> Capabilities {
            let mut caps = Capabilities {
                available_modes: vec![aionui_session::ModeInfo {
                    id: "read-only".into(),
                    name: "Read only".into(),
                    ..Default::default()
                }],
                current_mode: Some("read-only".into()),
                ..Default::default()
            };
            if self.reads.fetch_add(1, Ordering::SeqCst) >= self.ready_after {
                caps.available_models = vec![
                    ModelInfo {
                        id: "gpt-6-astra".into(),
                        name: "GPT 6 Astra".into(),
                        ..Default::default()
                    },
                    ModelInfo {
                        id: "future-model".into(),
                        name: "Future model".into(),
                        ..Default::default()
                    },
                ];
            }
            caps
        }
    }

    #[tokio::test]
    async fn waits_for_late_models_and_preserves_unknown_future_ids() {
        let backend = DelayedCatalog {
            reads: AtomicUsize::new(0),
            ready_after: 2,
        };
        let catalog = wait_for_models(&backend, Duration::from_secs(1)).await.unwrap();
        assert!(catalog.available_modes.is_none());
        let models = catalog.available_models.unwrap();
        assert_eq!(models["available_models"][0]["id"], "gpt-6-astra");
        assert_eq!(models["available_models"][1]["id"], "future-model");
    }

    #[tokio::test]
    async fn empty_catalog_is_an_explicit_timeout_not_a_successful_replacement() {
        let backend = DelayedCatalog {
            reads: AtomicUsize::new(0),
            ready_after: usize::MAX,
        };
        let error = wait_for_models(&backend, Duration::from_millis(10)).await.unwrap_err();
        assert!(
            matches!(error, AgentError::Timeout(message) if message.contains("previous model choices were retained"))
        );
    }

    // No prompt or inference. Explicit opt-in against the installed, authenticated CLIs.
    #[tokio::test]
    #[ignore = "requires locally authenticated Claude and Codex CLIs"]
    async fn live_native_model_catalogs() {
        for name in ["claude", "codex"] {
            let dir = tempfile::tempdir().unwrap();
            let spawner = Arc::new(aionui_process::RealSpawner::new(
                Arc::new(aionui_process::FileRegistryStore::new(dir.path())),
                uuid::Uuid::now_v7(),
                "model-discovery-test",
            ));
            let connection: Box<dyn BackendConnection> = match name {
                "claude" => Box::new(ClaudeConnection::new(spawner)),
                _ => Box::new(CodexConnection::new(spawner)),
            };
            let backend = connection
                .open_session(
                    SessionSpec::Fresh {
                        session_id: format!("catalog-test-{}", uuid::Uuid::now_v7()),
                    },
                    SessionConfig {
                        ephemeral: true,
                        cwd: Some(dir.path().to_string_lossy().into_owned()),
                        sandbox_mode: Some("read-only".into()),
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            let result = wait_for_models(backend.as_ref(), Duration::from_secs(35)).await;
            backend.terminate().await;
            let catalog = result.unwrap();
            let models = catalog.available_models.unwrap();
            let expected = if name == "claude" {
                "claude-fable-5-1[1m]"
            } else {
                "gpt-6-astra"
            };
            assert!(
                models["available_models"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|model| model["id"] == expected),
                "{name} did not advertise {expected}: {models}"
            );
            eprintln!("{name}: {models}");
        }
    }
}
