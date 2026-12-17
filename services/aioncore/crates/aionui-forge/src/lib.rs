//! GitHub pull requests linked to a conversation.
//!
//! Linking reads the conversation's own shell tool calls (`gh pr create/view/
//! checkout`, `git push`); a poller reads status through the `gh` CLI; two
//! actions, mark ready and merge, run only on an explicit user click.
//!
//! Ported from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`, `packages/experimental/forge*`.
//! Each module names the upstream file it adapts.

pub mod commands;
mod error;
pub mod github;
pub mod linking;
pub mod poller;
pub mod references;
mod routes;
pub mod schedule;
mod service;
pub mod shell;
pub mod tool_calls;

#[cfg(test)]
mod test_support;

pub use error::ForgeError;
pub use github::gh::{CliGhRunner, GhConfig, GhRunner};
pub use github::provider::{ForgeProvider, GitHubProvider};
pub use routes::{ForgeRouterState, forge_routes};
pub use service::{ForgeConfig, PullRequestService, ToolMessageLinker, link_of};
