#![warn(clippy::disallowed_types)]

//! Hermes Agent command center.
//!
//! The user runs Hermes Agent (Nous Research) on this host as one gateway per
//! profile, with Telegram as its usual chat surface. This crate attaches to each
//! gateway's session WebSocket the way Hermes Desktop does, so Uriel becomes one
//! more window onto the same live conversations: threads started in Telegram
//! show and stream here, and a thread started here can be handed off to
//! Telegram with its full context. Uriel stores nothing. See
//! `docs/hermes-command-center.md`.

pub mod activity;
pub mod attachments;
pub mod connection;
pub mod control;
pub mod domain;
pub mod hub;
pub mod launcher;
pub mod media;
pub mod notice;
pub mod routes;
pub mod service;
pub mod state;

pub use domain::HermesError;
pub use hub::{BroadcastSink, EventSink};
pub use routes::hermes_routes;
pub use service::HermesService;
pub use state::HermesRouterState;
