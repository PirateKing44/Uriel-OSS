//! Decides which pull requests and pushed branches a finished shell call binds.
//!
//! Adapted from the fold in DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/experimental/forge-session/src/projection.ts` (`applyResult`).
//! The event projection itself is not ported: Uriel persists tool calls as
//! message rows, so [`crate::service`] calls this once per finished call.

use aionui_api_types::PullRequestOrigin;

use crate::commands::{
    CommandEvidence, PushedRef, UrlEvidence, change_request_urls, own_change_request_urls, pushed_branches,
};

/// What one finished call binds.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Bindings {
    /// Pull request URLs and how they were found, in order, without repeats.
    pub urls: Vec<(String, PullRequestOrigin)>,
    pub pushes: Vec<PushedRef>,
}

/// `gh pr create` binds every pull request URL its output prints; the other
/// `gh pr` commands bind the URL the command names and the URL the output
/// prints for its own pull request; `git push` reports the branches pushed.
pub fn bindings(evidence: &CommandEvidence, output: &str) -> Bindings {
    let mut found = Bindings::default();
    if let Some(kind) = evidence.urls {
        let (printed, origin) = match kind {
            UrlEvidence::Created => (change_request_urls(output), PullRequestOrigin::Created),
            UrlEvidence::Referenced => (own_change_request_urls(output), PullRequestOrigin::Referenced),
        };
        for url in evidence.named.iter().cloned().chain(printed) {
            if !found
                .urls
                .iter()
                .any(|(existing, _)| crate::commands::same_change_request_url(existing, &url))
            {
                found.urls.push((url, origin));
            }
        }
    }
    if evidence.pushes {
        found.pushes = pushed_branches(output);
    }
    found
}

#[cfg(test)]
#[path = "linking_test.rs"]
mod tests;
