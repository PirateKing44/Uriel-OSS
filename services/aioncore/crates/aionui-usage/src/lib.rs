//! Usage and limits: token, cost and cache-savings summaries read from local Claude and
//! Codex transcripts, plus provider limit windows.
//!
//! Parsers, aggregation and pricing are ports of T3 Code (MIT, © 2026 T3 Tools Inc.),
//! commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`; each module names its upstream file.

mod aggregate;
mod claude;
mod codex;
mod codex_probe;
mod error;
mod limits;
mod pricing;
mod rates;
mod reader;
mod record;
mod service;
mod settings;

pub mod routes;

pub use codex_probe::{CodexAppServerProbe, CodexLimitsSource};
pub use error::UsageError;
pub use rates::{LITELLM_RATES_URL, RatesStore};
pub use routes::{UsageRouterState, usage_routes};
pub use service::{UsageRoots, UsageService};
pub use settings::UsageSettingsStore;
