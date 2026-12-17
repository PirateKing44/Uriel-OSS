//! Which Hermes threads are working, waiting on a question, or finished while
//! nobody looked, across every profile.
//!
//! Hermes keeps no unread flag on the gateway socket, so the host derives one
//! from successive `session.active_list` answers
//! (`gateway/session_active_list.py`: rows `{id, session_key, status, title, …}`
//! with `status` one of `working`, `waiting`, `starting`, `idle`). Held in
//! memory only; a host restart starts empty. The poller lives in `service.rs`;
//! everything here is pure so the transitions are unit-tested.

use std::collections::{BTreeMap, HashMap, HashSet};

use aionui_api_types::{HermesActivityResponse, HermesThreadActivityDto};
use serde_json::Value;

/// Completed entries kept until seen; the oldest beyond this are dropped.
pub const COMPLETED_CAP: usize = 200;
/// A profile whose gateway stops answering keeps its working/waiting entries
/// this long, then they are dropped (not marked completed: nobody knows).
pub const FAIL_GRACE_MS: i64 = 60_000;

/// A thread's live state as `session.active_list` reports it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LiveStatus {
    /// `working`, or `starting` (admitted, the agent not yet running).
    Working,
    /// The running turn holds an approval or clarify question.
    Waiting,
    Idle,
}

impl LiveStatus {
    pub fn parse(status: &str) -> Self {
        match status {
            "working" | "starting" => Self::Working,
            "waiting" => Self::Waiting,
            _ => Self::Idle,
        }
    }
}

/// One `session.active_list` row.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LiveRow {
    pub session_id: String,
    /// Hermes reports it equal to `id` today; matched too in case it differs.
    pub session_key: Option<String>,
    pub status: LiveStatus,
    pub title: Option<String>,
}

fn text(value: &Value, key: &str) -> Option<String> {
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

/// The rows of a `session.active_list` reply (`{sessions: [...]}`,
/// `SessionActiveListResult` in `apps/shared/src/gateway-contract.openrpc.json`).
pub fn parse_active_list(result: &Value) -> Vec<LiveRow> {
    result
        .get("sessions")
        .and_then(Value::as_array)
        .map(|rows| {
            rows.iter()
                .filter_map(|row| {
                    let session_key = text(row, "session_key");
                    Some(LiveRow {
                        session_id: text(row, "id").or_else(|| session_key.clone())?,
                        session_key,
                        status: LiveStatus::parse(row.get("status").and_then(Value::as_str).unwrap_or("")),
                        title: text(row, "title"),
                    })
                })
                .collect()
        })
        .unwrap_or_default()
}

/// Live status by every id a row answers to (`id` and `session_key`). A
/// waiting row wins over a working one for the same id.
pub fn live_index(rows: &[LiveRow]) -> HashMap<String, LiveStatus> {
    let mut index = HashMap::new();
    for row in rows.iter().filter(|r| r.status != LiveStatus::Idle) {
        for key in std::iter::once(&row.session_id).chain(row.session_key.as_ref()) {
            let slot = index.entry(key.clone()).or_insert(row.status);
            if row.status == LiveStatus::Waiting {
                *slot = LiveStatus::Waiting;
            }
        }
    }
    index
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ActivityState {
    Working,
    Waiting,
    Completed,
}

impl ActivityState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Working => "working",
            Self::Waiting => "waiting",
            Self::Completed => "completed",
        }
    }

    fn live(self) -> bool {
        self != Self::Completed
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub state: ActivityState,
    pub title: Option<String>,
    /// When the thread entered `state`.
    pub at_ms: i64,
}

/// The tracked threads, keyed by `(profile, session_id)`.
#[derive(Debug, Default)]
pub struct ActivityBook {
    entries: BTreeMap<(String, String), Entry>,
    /// Profiles whose last poll failed, and since when.
    failing_since: HashMap<String, i64>,
}

impl ActivityBook {
    /// Fold one profile's `session.active_list` answer in. Returns whether the
    /// set clients see changed.
    pub fn apply(&mut self, profile: &str, rows: &[LiveRow], now: i64) -> bool {
        self.failing_since.remove(profile);
        let mut live: BTreeMap<&str, (ActivityState, Option<&str>)> = BTreeMap::new();
        for row in rows {
            let state = match row.status {
                LiveStatus::Working => ActivityState::Working,
                LiveStatus::Waiting => ActivityState::Waiting,
                LiveStatus::Idle => continue,
            };
            let slot = live
                .entry(row.session_id.as_str())
                .or_insert((state, row.title.as_deref()));
            if state == ActivityState::Waiting {
                slot.0 = state;
            }
        }
        let mut changed = false;
        for (session_id, (state, title)) in &live {
            let key = (profile.to_string(), (*session_id).to_string());
            match self.entries.get_mut(&key) {
                Some(entry) if entry.state == *state => {
                    if let Some(title) = title
                        && entry.title.as_deref() != Some(*title)
                    {
                        entry.title = Some((*title).to_string());
                        changed = true;
                    }
                }
                existing => {
                    let title = title
                        .map(str::to_string)
                        .or_else(|| existing.and_then(|e| e.title.clone()));
                    self.entries.insert(
                        key,
                        Entry {
                            state: *state,
                            title,
                            at_ms: now,
                        },
                    );
                    changed = true;
                }
            }
        }
        // Was running, now idle or gone: the job finished.
        for ((p, session_id), entry) in self.entries.iter_mut() {
            if p == profile && entry.state.live() && !live.contains_key(session_id.as_str()) {
                entry.state = ActivityState::Completed;
                entry.at_ms = now;
                changed = true;
            }
        }
        self.cap();
        changed
    }

    /// A profile did not answer this round. Its working/waiting entries stay
    /// until it has failed for [`FAIL_GRACE_MS`]; then they are dropped.
    /// Completed entries are kept either way.
    pub fn profile_failed(&mut self, profile: &str, now: i64) -> bool {
        let since = *self.failing_since.entry(profile.to_string()).or_insert(now);
        if now - since < FAIL_GRACE_MS {
            return false;
        }
        let before = self.entries.len();
        self.entries.retain(|(p, _), entry| p != profile || !entry.state.live());
        self.entries.len() != before
    }

    pub fn is_failing(&self, profile: &str) -> bool {
        self.failing_since.contains_key(profile)
    }

    /// Profiles that have a working or waiting entry.
    pub fn live_profiles(&self) -> HashSet<String> {
        self.entries
            .iter()
            .filter(|(_, e)| e.state.live())
            .map(|((p, _), _)| p.clone())
            .collect()
    }

    /// Clear a completed entry (the thread was seen). Working and waiting
    /// entries are left alone. Returns whether one was cleared.
    pub fn mark_seen(&mut self, profile: &str, session_id: &str) -> bool {
        let key = (profile.to_string(), session_id.to_string());
        if self
            .entries
            .get(&key)
            .is_some_and(|e| e.state == ActivityState::Completed)
        {
            self.entries.remove(&key);
            true
        } else {
            false
        }
    }

    pub fn get(&self, profile: &str, session_id: &str) -> Option<&Entry> {
        self.entries.get(&(profile.to_string(), session_id.to_string()))
    }

    /// Newest first.
    pub fn snapshot(&self, checked_at_ms: i64) -> HermesActivityResponse {
        let mut threads: Vec<HermesThreadActivityDto> = self
            .entries
            .iter()
            .map(|((profile, session_id), entry)| HermesThreadActivityDto {
                profile: profile.clone(),
                session_id: session_id.clone(),
                state: entry.state.as_str().to_string(),
                title: entry.title.clone(),
                at_ms: entry.at_ms,
            })
            .collect();
        threads.sort_by_key(|t| std::cmp::Reverse(t.at_ms));
        HermesActivityResponse { threads, checked_at_ms }
    }

    fn cap(&mut self) {
        let mut completed: Vec<(i64, (String, String))> = self
            .entries
            .iter()
            .filter(|(_, e)| e.state == ActivityState::Completed)
            .map(|(k, e)| (e.at_ms, k.clone()))
            .collect();
        if completed.len() <= COMPLETED_CAP {
            return;
        }
        completed.sort();
        let excess = completed.len() - COMPLETED_CAP;
        for (_, key) in completed.into_iter().take(excess) {
            self.entries.remove(&key);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn row(id: &str, status: LiveStatus) -> LiveRow {
        LiveRow {
            session_id: id.into(),
            session_key: Some(id.into()),
            status,
            title: Some(format!("title {id}")),
        }
    }

    fn state(book: &ActivityBook, id: &str) -> Option<(ActivityState, i64)> {
        book.get("demo-agent", id).map(|e| (e.state, e.at_ms))
    }

    #[test]
    fn active_list_rows_parse_from_hermes_shape() {
        // Shape from `gateway/session_active_list.py::active_list`.
        let rows = parse_active_list(&json!({"sessions": [
            {"current": false, "id": "s1", "session_key": "s1", "last_active": 1.0, "started_at": 1.0,
             "message_count": 3, "model": "m", "preview": "", "title": "Fix the build", "source": "telegram",
             "status": "working"},
            {"id": "s2", "session_key": "s2", "title": "", "status": "starting"},
            {"id": "s3", "session_key": "s3", "status": "waiting"},
            {"id": "s4", "status": "idle"},
            {"session_key": "s5", "status": "weird"},
            {"status": "working"},
        ]}));
        assert_eq!(rows.len(), 5);
        assert_eq!(rows[0].title.as_deref(), Some("Fix the build"));
        assert_eq!(rows[1].status, LiveStatus::Working, "starting counts as working");
        assert_eq!(rows[1].title, None);
        assert_eq!(rows[2].status, LiveStatus::Waiting);
        assert_eq!(rows[3].status, LiveStatus::Idle);
        assert_eq!((rows[4].session_id.as_str(), rows[4].status), ("s5", LiveStatus::Idle));
        assert!(parse_active_list(&json!({})).is_empty());

        let index = live_index(&rows);
        assert_eq!(index.get("s1"), Some(&LiveStatus::Working));
        assert_eq!(index.get("s3"), Some(&LiveStatus::Waiting));
        assert!(!index.contains_key("s4"));
    }

    #[test]
    fn working_then_gone_completes() {
        let mut book = ActivityBook::default();
        assert!(book.apply("demo-agent", &[row("s1", LiveStatus::Working)], 10));
        assert_eq!(state(&book, "s1"), Some((ActivityState::Working, 10)));
        assert!(
            !book.apply("demo-agent", &[row("s1", LiveStatus::Working)], 20),
            "unchanged"
        );
        assert_eq!(
            state(&book, "s1"),
            Some((ActivityState::Working, 10)),
            "keeps its start"
        );
        assert!(book.apply("demo-agent", &[], 30));
        assert_eq!(state(&book, "s1"), Some((ActivityState::Completed, 30)));
        assert_eq!(book.get("demo-agent", "s1").unwrap().title.as_deref(), Some("title s1"));
        assert!(!book.apply("demo-agent", &[], 40), "completed stays until seen");
    }

    #[test]
    fn waiting_then_idle_completes() {
        let mut book = ActivityBook::default();
        book.apply("demo-agent", &[row("s1", LiveStatus::Working)], 10);
        assert!(book.apply("demo-agent", &[row("s1", LiveStatus::Waiting)], 20));
        assert_eq!(state(&book, "s1"), Some((ActivityState::Waiting, 20)));
        assert!(book.apply("demo-agent", &[row("s1", LiveStatus::Idle)], 30));
        assert_eq!(state(&book, "s1"), Some((ActivityState::Completed, 30)));
    }

    #[test]
    fn idle_threads_never_seen_running_are_not_tracked() {
        let mut book = ActivityBook::default();
        assert!(!book.apply("demo-agent", &[row("s1", LiveStatus::Idle)], 10));
        assert!(book.snapshot(0).threads.is_empty());
    }

    #[test]
    fn completed_runs_again_then_seen_clears() {
        let mut book = ActivityBook::default();
        book.apply("demo-agent", &[row("s1", LiveStatus::Working)], 10);
        book.apply("demo-agent", &[], 20);
        assert!(book.apply("demo-agent", &[row("s1", LiveStatus::Working)], 30));
        assert_eq!(state(&book, "s1"), Some((ActivityState::Working, 30)));
        assert!(!book.mark_seen("demo-agent", "s1"), "a running thread is not cleared");
        book.apply("demo-agent", &[], 40);
        assert!(book.mark_seen("demo-agent", "s1"));
        assert_eq!(state(&book, "s1"), None);
        assert!(!book.mark_seen("demo-agent", "s1"));
    }

    #[test]
    fn profiles_are_independent() {
        let mut book = ActivityBook::default();
        book.apply("demo-agent", &[row("s1", LiveStatus::Working)], 10);
        book.apply("default", &[row("s9", LiveStatus::Working)], 10);
        book.apply("default", &[], 20);
        assert_eq!(state(&book, "s1"), Some((ActivityState::Working, 10)));
        assert_eq!(book.live_profiles(), HashSet::from(["demo-agent".to_string()]));
        let snapshot = book.snapshot(99);
        assert_eq!(snapshot.checked_at_ms, 99);
        assert_eq!(snapshot.threads[0].session_id, "s9", "newest first");
        assert_eq!(snapshot.threads[0].state, "completed");
    }

    #[test]
    fn a_failing_profile_keeps_live_entries_for_a_grace_period() {
        let mut book = ActivityBook::default();
        book.apply(
            "demo-agent",
            &[row("s1", LiveStatus::Working), row("s2", LiveStatus::Working)],
            0,
        );
        book.apply("demo-agent", &[row("s1", LiveStatus::Working)], 1);
        assert!(!book.profile_failed("demo-agent", 1_000));
        assert!(book.is_failing("demo-agent"));
        assert!(!book.profile_failed("demo-agent", 1_000 + FAIL_GRACE_MS - 1));
        assert_eq!(state(&book, "s1").map(|s| s.0), Some(ActivityState::Working));
        assert!(book.profile_failed("demo-agent", 1_000 + FAIL_GRACE_MS));
        assert_eq!(state(&book, "s1"), None, "dropped, not marked completed");
        assert_eq!(state(&book, "s2").map(|s| s.0), Some(ActivityState::Completed));
        // Answering again resets the clock.
        book.apply("demo-agent", &[row("s3", LiveStatus::Working)], 5_000_000);
        assert!(!book.is_failing("demo-agent"));
        assert!(!book.profile_failed("demo-agent", 5_000_001));
    }

    #[test]
    fn completed_entries_are_capped_oldest_first() {
        let mut book = ActivityBook::default();
        let total = COMPLETED_CAP + 5;
        for i in 0..total {
            let id = format!("s{i:04}");
            book.apply("demo-agent", &[row(&id, LiveStatus::Working)], i as i64 * 10);
            book.apply("demo-agent", &[], i as i64 * 10 + 1);
        }
        let snapshot = book.snapshot(0);
        assert_eq!(snapshot.threads.len(), COMPLETED_CAP);
        assert!(state(&book, "s0000").is_none());
        assert!(state(&book, "s0004").is_none());
        assert!(state(&book, "s0005").is_some());
        assert!(state(&book, &format!("s{:04}", total - 1)).is_some());
    }
}
