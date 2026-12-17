//! Polls watched pull requests: one batched fetch per round, each request on
//! its own cadence.
//!
//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/experimental/forge/src/index.ts` (the watch loop) and
//! `schedule.ts`. DeepSeek runs a Cordis service with Effect fibers and
//! per-listener subscriptions; here a single tokio task owns the schedule and
//! reports every result to a [`PollSink`].
//!
//! Behaviour kept from upstream: a new watch is fetched at once; requests that
//! are due together share one fetch; a failed fetch backs off exponentially
//! and resets on success; a merged request stops polling; a refresh while a
//! fetch is running becomes one more fetch right after it; a fetch that
//! outlives its deadline reports every request as unavailable.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use aionui_api_types::{ChangeRequestRef, ChangeRequestSnapshot, ForgeFailure, ForgeFailureCode};
use async_trait::async_trait;
use tokio::sync::mpsc;
use tokio::time::Instant;

use crate::github::provider::ForgeProvider;
use crate::schedule::{PollIntervals, next_poll_delay};

/// One settled poll of one watched pull request.
#[derive(Debug, Clone)]
pub struct PollUpdate {
    pub id: String,
    pub result: Result<ChangeRequestSnapshot, ForgeFailure>,
    /// Consecutive failures, counting this one.
    pub failures: u32,
    /// The pull request is merged; polling has stopped.
    pub terminal: bool,
}

/// Receives every poll result.
#[async_trait]
pub trait PollSink: Send + Sync {
    async fn publish(&self, update: PollUpdate);
}

enum Command {
    Watch {
        id: String,
        reference: ChangeRequestRef,
        failures: u32,
    },
    Unwatch {
        id: String,
    },
    Refresh {
        id: String,
    },
}

struct Entry {
    reference: ChangeRequestRef,
    due: Instant,
    failures: u32,
    terminal: bool,
}

/// Handle to the polling task. Dropping every handle stops the task.
#[derive(Clone)]
pub struct Poller {
    commands: mpsc::UnboundedSender<Command>,
}

impl Poller {
    pub fn spawn(
        provider: Arc<dyn ForgeProvider>,
        sink: Arc<dyn PollSink>,
        intervals: PollIntervals,
        fetch_timeout: Duration,
    ) -> Self {
        let (commands, receiver) = mpsc::unbounded_channel();
        tokio::spawn(run(provider, sink, intervals, fetch_timeout, receiver));
        Self { commands }
    }

    /// Start polling `reference` at once. `failures` resumes a backoff.
    pub fn watch(&self, id: &str, reference: ChangeRequestRef, failures: u32) {
        let _ = self.commands.send(Command::Watch {
            id: id.to_owned(),
            reference,
            failures,
        });
    }

    pub fn unwatch(&self, id: &str) {
        let _ = self.commands.send(Command::Unwatch { id: id.to_owned() });
    }

    /// Fetch `id` now, even after a terminal state.
    pub fn refresh(&self, id: &str) {
        let _ = self.commands.send(Command::Refresh { id: id.to_owned() });
    }
}

async fn run(
    provider: Arc<dyn ForgeProvider>,
    sink: Arc<dyn PollSink>,
    intervals: PollIntervals,
    fetch_timeout: Duration,
    mut receiver: mpsc::UnboundedReceiver<Command>,
) {
    let mut entries: HashMap<String, Entry> = HashMap::new();
    loop {
        let next_due = entries.values().filter(|e| !e.terminal).map(|e| e.due).min();
        tokio::select! {
            command = receiver.recv() => {
                let Some(command) = command else { return };
                apply(&mut entries, command);
                // Take everything already queued so a burst of watches shares one fetch.
                while let Ok(command) = receiver.try_recv() {
                    apply(&mut entries, command);
                }
            }
            () = sleep_until(next_due), if next_due.is_some() => {}
        }
        let now = Instant::now();
        let due: Vec<String> = entries
            .iter()
            .filter(|(_, e)| !e.terminal && e.due <= now)
            .map(|(id, _)| id.clone())
            .collect();
        if due.is_empty() {
            continue;
        }
        let refs: Vec<ChangeRequestRef> = due.iter().map(|id| entries[id].reference.clone()).collect();
        let fetched = match tokio::time::timeout(fetch_timeout, provider.fetch(&refs)).await {
            Ok(results) => results,
            Err(_) => refs
                .iter()
                .map(|r| {
                    let failure = ForgeFailure {
                        code: ForgeFailureCode::Unavailable,
                        message: format!("fetch timed out after {}ms", fetch_timeout.as_millis()),
                    };
                    (r.clone(), Err(failure))
                })
                .collect(),
        };
        for id in due {
            let Some(entry) = entries.get_mut(&id) else { continue };
            let result = fetched
                .iter()
                .find(|(r, _)| *r == entry.reference)
                .map(|(_, result)| result.clone())
                .unwrap_or_else(|| {
                    Err(ForgeFailure {
                        code: ForgeFailureCode::Unavailable,
                        message: "no result for pull request".into(),
                    })
                });
            entry.failures = if result.is_err() {
                entry.failures.saturating_add(1)
            } else {
                0
            };
            match next_poll_delay(&result, entry.failures, &intervals) {
                Some(delay) => entry.due = Instant::now() + delay,
                None => entry.terminal = true,
            }
            let update = PollUpdate {
                id: id.clone(),
                result,
                failures: entry.failures,
                terminal: entry.terminal,
            };
            sink.publish(update).await;
        }
    }
}

async fn sleep_until(due: Option<Instant>) {
    match due {
        Some(due) => tokio::time::sleep_until(due).await,
        None => std::future::pending().await,
    }
}

fn apply(entries: &mut HashMap<String, Entry>, command: Command) {
    match command {
        Command::Watch {
            id,
            reference,
            failures,
        } => {
            entries.insert(
                id,
                Entry {
                    reference,
                    due: Instant::now(),
                    failures,
                    terminal: false,
                },
            );
        }
        Command::Unwatch { id } => {
            entries.remove(&id);
        }
        Command::Refresh { id } => {
            if let Some(entry) = entries.get_mut(&id) {
                entry.due = Instant::now();
                entry.terminal = false;
            }
        }
    }
}

#[cfg(test)]
#[path = "poller_test.rs"]
mod tests;
