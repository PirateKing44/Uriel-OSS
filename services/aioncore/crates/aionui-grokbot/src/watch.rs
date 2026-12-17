//! Replica watcher: turns Grok Bot's own writes into `grokbot.*` pushes.
//!
//! Grok Bot rewrites one replica file per changed key. Each tick lists the
//! store directory (names, sizes and mtimes; no file is read) and compares it
//! with the previous tick, and every few ticks probes control and compares it
//! as the DTO `GET /status` serves. Only a difference is pushed: nothing on the
//! first tick (the baseline) and nothing on a tick where nothing changed.
//!
//! | Event | When | Payload |
//! | --- | --- | --- |
//! | `grokbot.roster_changed` | the roster, sections or selection entry was rewritten | `GrokBotRosterChangedEvent` (the roster `GET /roster` returns) |
//! | `grokbot.transcript_changed` | a bot's transcript replica was rewritten (or first appeared) | `GrokBotTranscriptChangedEvent` (`agentId`, the new `fingerprint`) |
//! | `grokbot.control_changed` | app started/quit, debugger socket or window came or went | `GrokBotControlChangedEvent` (the control DTO) |

use std::collections::BTreeMap;
use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Duration;

use aionui_api_types::{
    GROKBOT_CONTROL_CHANGED_EVENT, GROKBOT_ROSTER_CHANGED_EVENT, GROKBOT_TRANSCRIPT_CHANGED_EVENT,
    GrokBotControlChangedEvent, GrokBotControlDto, GrokBotRosterChangedEvent, GrokBotTranscriptChangedEvent,
};
use serde::Serialize;

use crate::domain::GrokBotError;
use crate::dto::{control_dto, roster_dto};
use crate::service::GrokBotService;
use crate::store::{Leaf, Store, keys};

/// How often the store directory is listed. A bot's reply is written to its
/// replica as it streams; one second keeps a phone's thread close behind it.
pub const WATCH_INTERVAL: Duration = Duration::from_secs(1);
/// Control is probed every this many ticks (a process check plus up to two
/// short loopback requests; the phone used to make the same probe every 2.5s).
pub(crate) const CONTROL_EVERY: u64 = 3;

/// The replica file identities the watcher compares between ticks.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ReplicaMarks {
    /// Roster, sections and selection: any of them changes what `GET /roster` returns.
    roster: [Option<String>; 3],
    /// Bot id → identity of its newest transcript replica (the transcript's `fingerprint`).
    transcripts: BTreeMap<String, String>,
}

impl ReplicaMarks {
    pub fn read(store: &Store) -> Result<Self, GrokBotError> {
        Ok(Self::from_leaves(&store.entries()?))
    }

    /// Newest writer wins, as in [`Store::find`], so a mark equals the
    /// fingerprint the matching `GET` returns.
    fn from_leaves(leaves: &[Leaf]) -> Self {
        let newest = |marker: &str| {
            leaves
                .iter()
                .filter(|leaf| leaf.key.ends_with(marker))
                .max_by_key(|leaf| leaf.modified_ms)
                .map(Leaf::identity)
        };
        let mut newest_transcript: BTreeMap<&str, &Leaf> = BTreeMap::new();
        for leaf in leaves {
            let Some((_, agent_id)) = leaf.key.split_once(keys::TRANSCRIPT_PREFIX) else {
                continue;
            };
            if agent_id.is_empty() {
                continue;
            }
            match newest_transcript.get(agent_id) {
                Some(current) if current.modified_ms > leaf.modified_ms => {}
                _ => {
                    newest_transcript.insert(agent_id, leaf);
                }
            }
        }
        Self {
            roster: [newest(keys::ROSTER), newest(keys::SECTIONS), newest(keys::SELECTION)],
            transcripts: newest_transcript
                .into_iter()
                .map(|(agent_id, leaf)| (agent_id.to_string(), leaf.identity()))
                .collect(),
        }
    }
}

/// What differs between two ticks.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReplicaChange {
    Roster,
    Transcript { agent_id: String, fingerprint: String },
}

/// The changes from `before` to `after`. A transcript that disappeared is not
/// a change a client can act on (the bot is gone from the roster too).
pub fn replica_changes(before: &ReplicaMarks, after: &ReplicaMarks) -> Vec<ReplicaChange> {
    let mut changes = Vec::new();
    if before.roster != after.roster {
        changes.push(ReplicaChange::Roster);
    }
    for (agent_id, fingerprint) in &after.transcripts {
        if before.transcripts.get(agent_id) != Some(fingerprint) {
            changes.push(ReplicaChange::Transcript {
                agent_id: agent_id.clone(),
                fingerprint: fingerprint.clone(),
            });
        }
    }
    changes
}

/// The watcher's memory between ticks.
#[derive(Debug, Default)]
pub struct Watch {
    replica: Option<ReplicaMarks>,
    control: Option<GrokBotControlDto>,
    pub(crate) ticks: u64,
}

impl GrokBotService {
    /// Start watching the replica and control state, pushing what changes.
    /// Idempotent; a no-op outside a tokio runtime. Stops when the service is
    /// dropped or [`GrokBotService::stop_watcher`] is called.
    pub fn start_watcher(self: &Arc<Self>) {
        let Ok(runtime) = tokio::runtime::Handle::try_current() else {
            return;
        };
        if self.watching.swap(true, Ordering::SeqCst) {
            return;
        }
        let generation = self.watch_generation.load(Ordering::SeqCst);
        let service = Arc::downgrade(self);
        tracing::info!(store = %self.store().dir().display(), "grokbot: replica watcher started");
        runtime.spawn(async move {
            let mut watch = Watch::default();
            loop {
                tokio::time::sleep(WATCH_INTERVAL).await;
                let Some(service) = service.upgrade() else { break };
                if service.watch_generation.load(Ordering::SeqCst) != generation {
                    tracing::info!("grokbot: replica watcher stopped");
                    break;
                }
                // Directory listing and the control probe are blocking calls.
                let tick = tokio::task::spawn_blocking(move || {
                    service.watch_tick(&mut watch);
                    watch
                })
                .await;
                match tick {
                    Ok(next) => watch = next,
                    Err(error) => {
                        tracing::warn!(%error, "grokbot: watcher tick failed; starting a new baseline");
                        watch = Watch::default();
                    }
                }
            }
        });
    }

    /// Stop the watcher: it lists and probes nothing more, and no further
    /// `grokbot.*` event is pushed. Idempotent; `start_watcher` starts a fresh one.
    pub fn stop_watcher(&self) {
        self.watch_generation.fetch_add(1, Ordering::SeqCst);
        self.watching.store(false, Ordering::SeqCst);
    }

    /// One round: compare with the last round and push the differences.
    /// The baselines are kept current even while nobody watches, so the first
    /// viewer's first change is not swallowed as a baseline.
    pub(crate) fn watch_tick(&self, watch: &mut Watch) {
        let probe_control = watch.ticks.is_multiple_of(CONTROL_EVERY);
        watch.ticks = watch.ticks.wrapping_add(1);
        let viewers = self.sink.has_viewers();

        match ReplicaMarks::read(self.store()) {
            Ok(next) => {
                if let Some(before) = watch.replica.replace(next.clone())
                    && viewers
                {
                    for change in replica_changes(&before, &next) {
                        self.push_replica_change(change);
                    }
                }
            }
            // Not installed, or mid-rewrite: keep the last baseline so changes
            // are still found once the store reads again.
            Err(error) => tracing::debug!(%error, "grokbot: replica not readable this tick"),
        }

        if probe_control {
            let next = control_dto(&self.control());
            if let Some(before) = watch.control.replace(next.clone())
                && viewers
                && before != next
            {
                self.push(
                    GROKBOT_CONTROL_CHANGED_EVENT,
                    &GrokBotControlChangedEvent { control: next },
                );
            }
        }
    }

    fn push_replica_change(&self, change: ReplicaChange) {
        match change {
            ReplicaChange::Roster => match self.roster() {
                Ok(roster) => self.push(
                    GROKBOT_ROSTER_CHANGED_EVENT,
                    &GrokBotRosterChangedEvent {
                        roster: roster_dto(roster),
                    },
                ),
                Err(error) => tracing::debug!(%error, "grokbot: roster changed but does not read yet"),
            },
            ReplicaChange::Transcript { agent_id, fingerprint } => self.push(
                GROKBOT_TRANSCRIPT_CHANGED_EVENT,
                &GrokBotTranscriptChangedEvent { agent_id, fingerprint },
            ),
        }
    }

    fn push(&self, name: &str, payload: &impl Serialize) {
        // A tick that was already running when the integration was switched
        // off must not push.
        if !self.is_enabled() {
            return;
        }
        match serde_json::to_value(payload) {
            Ok(data) => self.sink.emit(name, data),
            Err(error) => tracing::error!(%error, event = name, "grokbot: push payload did not serialize"),
        }
    }
}

#[cfg(test)]
mod tests {
    use std::path::{Path, PathBuf};

    use serde_json::{Value, json};

    use super::*;
    use crate::events::BroadcastSink;
    use crate::events::tests::FakeBus;
    use crate::store::encode_base32;

    const ACCOUNT: &str = "sand.client.slice.account.auth0%7Cuser_test";

    fn write(dir: &Path, key: &str, value: Value) {
        let encoded = encode_base32(&format!("{ACCOUNT}.{key}"));
        std::fs::write(
            dir.join(format!("{encoded}.blob")),
            json!({"schemaVersion": 1, "value": value}).to_string(),
        )
        .unwrap();
    }

    fn roster(names: &[&str]) -> Value {
        let rows: Vec<Value> = names
            .iter()
            .enumerate()
            .map(|(i, name)| json!({"id": format!("a{}", i + 1), "name": name, "unreadCount": i}))
            .collect();
        json!({"rows": rows, "removedIds": []})
    }

    fn transcript(texts: &[&str]) -> Value {
        let entries: Vec<Value> = texts
            .iter()
            .enumerate()
            .map(|(i, text)| json!({"seq": i + 1, "kind": "message", "role": "user", "content": text}))
            .collect();
        json!({"entries": entries})
    }

    /// A store in a fresh temp dir; returns (app support dir, store dir).
    fn fixture(name: &str) -> (PathBuf, PathBuf) {
        let root = std::env::temp_dir().join(format!("grokbot-watch-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let dir = root.join("sand-client-persistence");
        std::fs::create_dir_all(&dir).unwrap();
        write(&dir, keys::ROSTER, roster(&["SampleAgent"]));
        write(&dir, &format!("{}a1", keys::TRANSCRIPT_PREFIX), transcript(&["hi"]));
        (root, dir)
    }

    fn watched(dir: &Path) -> (Arc<GrokBotService>, Arc<FakeBus>) {
        let bus = Arc::new(FakeBus::default());
        let sink = Arc::new(BroadcastSink::new(bus.clone()));
        let service = Arc::new(GrokBotService::with_sink(Store::at(dir), sink));
        service.note_viewer("user-a");
        (service, bus)
    }

    fn take(bus: &FakeBus) -> Vec<(String, Value)> {
        std::mem::take(&mut *bus.0.lock().unwrap())
            .into_iter()
            .map(|event| (event.name, event.data))
            .collect()
    }

    #[test]
    fn each_change_is_pushed_once_under_its_own_name() {
        let (root, dir) = fixture("names");
        let (service, bus) = watched(&dir);
        let mut watch = Watch::default();

        // Baseline, then a quiet tick: nothing is pushed.
        service.watch_tick(&mut watch);
        service.watch_tick(&mut watch);
        assert!(take(&bus).is_empty(), "no push without a change");

        write(
            &dir,
            &format!("{}a1", keys::TRANSCRIPT_PREFIX),
            transcript(&["hi", "a longer reply"]),
        );
        service.watch_tick(&mut watch);
        let pushed = take(&bus);
        assert_eq!(pushed.len(), 1);
        let (name, data) = &pushed[0];
        assert_eq!(name, GROKBOT_TRANSCRIPT_CHANGED_EVENT);
        assert_eq!(data["agentId"], "a1");
        assert_eq!(data["user_id"], "user-a");
        assert_eq!(
            data["fingerprint"].as_str(),
            Some(service.transcript("a1").unwrap().fingerprint.as_str()),
            "the pushed fingerprint is what GET transcript returns"
        );
        service.watch_tick(&mut watch);
        assert!(take(&bus).is_empty(), "an unchanged replica is not pushed again");

        write(&dir, keys::ROSTER, roster(&["SampleAgent", "Olive"]));
        service.watch_tick(&mut watch);
        let pushed = take(&bus);
        assert_eq!(pushed.len(), 1);
        let (name, data) = &pushed[0];
        assert_eq!(name, GROKBOT_ROSTER_CHANGED_EVENT);
        let agents: Vec<&str> = data["roster"]["agents"]
            .as_array()
            .unwrap()
            .iter()
            .map(|agent| agent["name"].as_str().unwrap())
            .collect();
        assert_eq!(agents, vec!["SampleAgent", "Olive"]);

        // The app comes up (our own pid holds the lock), launched without a
        // debugger port: control goes from not running to no control port.
        std::os::unix::fs::symlink(format!("host-{}", std::process::id()), root.join("SingletonLock")).unwrap();
        watch.ticks = CONTROL_EVERY; // the next tick probes control
        service.watch_tick(&mut watch);
        let pushed = take(&bus);
        assert_eq!(pushed.len(), 1);
        let (name, data) = &pushed[0];
        assert_eq!(name, GROKBOT_CONTROL_CHANGED_EVENT);
        assert_eq!(data["control"]["appRunning"], true);
        assert_eq!(data["control"]["blockedReason"], "GROKBOT_NO_CONTROL_PORT");
        watch.ticks = CONTROL_EVERY;
        service.watch_tick(&mut watch);
        assert!(take(&bus).is_empty(), "unchanged control is not pushed again");
    }

    #[test]
    fn only_the_three_grokbot_names_reach_the_bus() {
        let (root, dir) = fixture("only-three");
        let (service, bus) = watched(&dir);
        let mut watch = Watch::default();
        service.watch_tick(&mut watch);

        write(
            &dir,
            keys::SECTIONS,
            json!({"sections": [{"id": "s1", "name": "Work", "agentIds": ["a1"]}]}),
        );
        write(
            &dir,
            &format!("{}a2", keys::TRANSCRIPT_PREFIX),
            transcript(&["first message"]),
        );
        std::os::unix::fs::symlink(format!("host-{}", std::process::id()), root.join("SingletonLock")).unwrap();
        watch.ticks = CONTROL_EVERY;
        service.watch_tick(&mut watch);

        let mut names = bus.names();
        names.sort();
        assert_eq!(
            names,
            vec![
                GROKBOT_CONTROL_CHANGED_EVENT.to_string(),
                GROKBOT_ROSTER_CHANGED_EVENT.to_string(),
                GROKBOT_TRANSCRIPT_CHANGED_EVENT.to_string(),
            ]
        );
    }

    #[test]
    fn nothing_is_pushed_before_anyone_uses_the_routes_but_the_baseline_moves() {
        let (_root, dir) = fixture("no-viewers");
        let bus = Arc::new(FakeBus::default());
        let service = GrokBotService::with_sink(Store::at(&dir), Arc::new(BroadcastSink::new(bus.clone())));
        let mut watch = Watch::default();
        service.watch_tick(&mut watch);
        write(
            &dir,
            &format!("{}a1", keys::TRANSCRIPT_PREFIX),
            transcript(&["while nobody watched"]),
        );
        service.watch_tick(&mut watch);
        assert!(take(&bus).is_empty());

        // The first viewer is not handed a change from before they arrived.
        service.note_viewer("user-a");
        service.watch_tick(&mut watch);
        assert!(take(&bus).is_empty());
    }

    #[test]
    fn marks_follow_the_newest_writer_per_bot() {
        let leaf = |key: &str, len: u64, modified_ms: i64| Leaf {
            key: format!("{ACCOUNT}.{key}"),
            path: PathBuf::new(),
            len,
            modified_ms,
        };
        let marks = ReplicaMarks::from_leaves(&[
            leaf("transcript.replicas.a1", 10, 5),
            leaf("transcript.replicas.a1", 20, 9),
            leaf("transcript.replicas.a2", 30, 1),
            leaf("roster.last-roster", 40, 2),
        ]);
        assert_eq!(marks.transcripts["a1"], "20@9");
        assert_eq!(marks.transcripts["a2"], "30@1");
        assert_eq!(marks.roster[0].as_deref(), Some("40@2"));
        assert_eq!(marks.roster[1], None);

        let mut later = marks.clone();
        later.transcripts.insert("a2".into(), "31@3".into());
        later.transcripts.remove("a1");
        assert_eq!(
            replica_changes(&marks, &later),
            vec![ReplicaChange::Transcript {
                agent_id: "a2".into(),
                fingerprint: "31@3".into(),
            }]
        );
        assert!(replica_changes(&later, &later).is_empty());
    }

    #[test]
    fn nothing_is_pushed_while_the_integration_is_off() {
        let (_root, dir) = fixture("switched-off");
        let (service, bus) = watched(&dir);
        let mut watch = Watch::default();
        service.watch_tick(&mut watch);

        // No runtime here, so only the flag and the watcher state change.
        service.set_enabled(false);
        write(
            &dir,
            &format!("{}a1", keys::TRANSCRIPT_PREFIX),
            transcript(&["hi", "while off"]),
        );
        service.watch_tick(&mut watch);
        assert!(take(&bus).is_empty(), "a tick still in flight pushes nothing while off");

        service.set_enabled(true);
        write(
            &dir,
            &format!("{}a1", keys::TRANSCRIPT_PREFIX),
            transcript(&["hi", "while off", "on again"]),
        );
        service.watch_tick(&mut watch);
        let names: Vec<String> = take(&bus).into_iter().map(|(name, _)| name).collect();
        assert_eq!(names, vec![GROKBOT_TRANSCRIPT_CHANGED_EVENT.to_string()]);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_stopped_watcher_pushes_nothing_until_started_again() {
        let (_root, dir) = fixture("stop-start");
        let (service, bus) = watched(&dir);
        let change = |texts: &[&str]| write(&dir, &format!("{}a1", keys::TRANSCRIPT_PREFIX), transcript(texts));
        let wait_for_push = || async {
            let deadline = tokio::time::Instant::now() + WATCH_INTERVAL * 5;
            while bus.0.lock().unwrap().is_empty() {
                assert!(tokio::time::Instant::now() < deadline, "no push arrived");
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        };

        service.start_watcher();
        tokio::time::sleep(WATCH_INTERVAL * 2).await; // the baseline is taken
        change(&["hi", "one"]);
        wait_for_push().await;
        take(&bus);

        service.stop_watcher();
        assert!(!service.pushes_events());
        tokio::time::sleep(WATCH_INTERVAL * 2).await; // the task notices and exits
        change(&["hi", "one", "two"]);
        tokio::time::sleep(WATCH_INTERVAL * 3).await;
        assert!(take(&bus).is_empty(), "a stopped watcher pushes nothing");

        service.start_watcher();
        assert!(service.pushes_events());
        tokio::time::sleep(WATCH_INTERVAL * 2).await;
        change(&["hi", "one", "two", "three"]);
        wait_for_push().await;
    }

    #[tokio::test]
    async fn the_watcher_starts_once_and_says_so() {
        let (_root, dir) = fixture("start");
        let (service, _bus) = watched(&dir);
        assert!(!service.pushes_events());
        service.start_watcher();
        service.start_watcher();
        assert!(service.pushes_events());
    }
}
