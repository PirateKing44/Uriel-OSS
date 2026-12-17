#![warn(clippy::disallowed_types)]

//! Host integration switches.
//!
//! Grok Bot and Hermes are opt-in per host and off by default. This crate owns
//! the two switches: where they persist (`{data_dir}/integrations/settings.json`),
//! the `GET`/`PUT /api/integrations` routes, the
//! `integrations.settingsChanged` push, and telling each integration when its
//! switch flips. The integrations themselves enforce the switch (their routes
//! refuse requests and their background work stops); they are reached only
//! through [`IntegrationSwitch`], so this crate depends on neither of them.

pub mod domain;
pub mod routes;
pub mod service;
pub mod state;
pub mod store;

pub use domain::{Integration, IntegrationSwitch, IntegrationsError};
pub use routes::integrations_routes;
pub use service::IntegrationsService;
pub use state::IntegrationsRouterState;
pub use store::SettingsFile;
