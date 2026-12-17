#![warn(clippy::disallowed_types)]

//! Grok Bot mirror.
//!
//! The user runs the third-party "Grok Bot" app next to Uriel. Its agents ("bots")
//! and their runs live in Grok Bot's cloud; the app keeps a **replica store** on
//! this machine. This crate reads that store and nothing else.
//!
//! There is deliberately no table, no blob and no write path in phase 1: every
//! value served here is derived on demand from Grok Bot's own files, so the two
//! apps cannot drift. A watcher (`watch.rs`) compares the store's file
//! identities each second and pushes `grokbot.*` events when they change. See
//! `docs/grokbot-mirror.md`.

pub mod access;
pub mod control;
pub mod domain;
mod dto;
pub mod events;
pub mod files;
pub mod routes;
pub mod service;
pub mod state;
pub mod status;
pub mod store;
pub mod trust;
pub mod watch;

pub use access::{DISABLED_CODE, OWNER_ONLY_CODE};
pub use control::{CdpClient, ControlError};
pub use domain::{
    FileDownload, GrokBotError, ReactOutcome, ReplyMode, RosterSnapshot, SendOutcome, Transcript, TranscriptMessage,
};
pub use events::{BroadcastSink, EventSink, NoSink};
pub use routes::grokbot_routes;
pub use service::GrokBotService;
pub use state::GrokBotRouterState;
pub use status::{ControlStatus, probe_control};
pub use store::Store;
