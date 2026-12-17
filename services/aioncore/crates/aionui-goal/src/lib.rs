#![warn(clippy::disallowed_types)]

//! Goals (D20): one goal per conversation, kept working across automatic
//! continuation rounds, plus the `/goal` command.
//!
//! Ported from DeepSeek Harness `packages/goal/*`
//! (https://github.com/deepseek-ai/deepseek-harness, commit
//! fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.

pub mod authority;
pub mod command;
pub mod domain;
pub mod driver;
pub mod prompt;
pub mod routes;
pub mod runtime_routes;
pub mod sender;
pub mod service;
pub mod state;
pub mod tool;

pub use command::{GoalCommand, execute_goal_command, parse_goal_command};
pub use domain::{Goal, GoalError};
pub use driver::{GoalDriver, RoundSendError, RoundSender};
pub use routes::goal_routes;
pub use runtime_routes::goal_runtime_routes;
pub use sender::ConversationRoundSender;
pub use service::{GoalService, RoundInFlight, RoundKicker};
pub use state::GoalRouterState;
pub use tool::{GoalTools, ToolOutcome, UpdateAction, UpdateGoalInput};
