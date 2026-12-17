//! Push channel to Uriel clients for the `grokbot.*` events.
//!
//! The host's WebSocket bridge delivers an event only when it names a
//! `user_id` (anything else is dropped unless it is an allowlisted global
//! event), and only that per-user path is sequenced and replayed after a
//! reconnect. So, as for Hermes, every push is sent once per user who has
//! called a Grok Bot route since the host started, with that user's id added.

use std::collections::HashSet;
use std::sync::{Arc, Mutex};

use aionui_api_types::WebSocketMessage;
use aionui_realtime::EventBroadcaster;
use serde_json::Value;

/// Where the watcher's events go. Implemented over [`EventBroadcaster`] in
/// production, and by a recorder in tests.
pub trait EventSink: Send + Sync {
    fn emit(&self, name: &str, data: Value);

    /// A signed-in user called a Grok Bot route: pushes go to them from now on.
    fn note_viewer(&self, _user_id: &str) {}

    /// Someone would receive a push. The watcher does no work otherwise.
    fn has_viewers(&self) -> bool {
        true
    }
}

/// For the examples and any wiring without a bus: drops everything.
pub struct NoSink;

impl EventSink for NoSink {
    fn emit(&self, _name: &str, _data: Value) {}

    fn has_viewers(&self) -> bool {
        false
    }
}

/// The production sink: Uriel's realtime event bus, one copy per viewer.
pub struct BroadcastSink {
    bus: Arc<dyn EventBroadcaster>,
    viewers: Mutex<HashSet<String>>,
}

impl BroadcastSink {
    pub fn new(bus: Arc<dyn EventBroadcaster>) -> Self {
        Self {
            bus,
            viewers: Mutex::new(HashSet::new()),
        }
    }

    fn viewers(&self) -> std::sync::MutexGuard<'_, HashSet<String>> {
        self.viewers.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

impl EventSink for BroadcastSink {
    fn emit(&self, name: &str, data: Value) {
        let viewers: Vec<String> = self.viewers().iter().cloned().collect();
        for user_id in viewers {
            let mut scoped = data.clone();
            if let Some(object) = scoped.as_object_mut() {
                object.insert("user_id".into(), Value::String(user_id));
                self.bus.broadcast(WebSocketMessage::new(name, scoped));
            }
        }
    }

    fn note_viewer(&self, user_id: &str) {
        let mut viewers = self.viewers();
        if !viewers.contains(user_id) {
            viewers.insert(user_id.to_string());
        }
    }

    fn has_viewers(&self) -> bool {
        !self.viewers().is_empty()
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use serde_json::json;

    /// Records what reached the bus, as the WebSocket bridge would see it.
    #[derive(Default)]
    pub(crate) struct FakeBus(pub Mutex<Vec<WebSocketMessage<Value>>>);

    impl EventBroadcaster for FakeBus {
        fn broadcast(&self, event: WebSocketMessage<Value>) {
            self.0.lock().unwrap().push(event);
        }
    }

    impl FakeBus {
        pub(crate) fn names(&self) -> Vec<String> {
            self.0.lock().unwrap().iter().map(|event| event.name.clone()).collect()
        }
    }

    #[test]
    fn pushes_reach_each_viewer_with_their_user_id() {
        let bus = Arc::new(FakeBus::default());
        let sink = BroadcastSink::new(bus.clone());
        assert!(!sink.has_viewers());
        // Nobody has opened Grok Bots yet: the bridge would drop an event with
        // no `user_id`, so none is sent.
        sink.emit("grokbot.roster_changed", json!({"roster": {}}));
        assert!(bus.0.lock().unwrap().is_empty());

        sink.note_viewer("user-a");
        sink.note_viewer("user-a");
        sink.note_viewer("user-b");
        assert!(sink.has_viewers());
        sink.emit(
            "grokbot.transcript_changed",
            json!({"agentId": "a1", "fingerprint": "f"}),
        );
        let sent = bus.0.lock().unwrap();
        let mut users: Vec<&str> = sent.iter().map(|e| e.data["user_id"].as_str().unwrap()).collect();
        users.sort_unstable();
        assert_eq!(users, vec!["user-a", "user-b"]);
        assert!(sent.iter().all(|e| e.data["agentId"] == "a1"));
    }
}
