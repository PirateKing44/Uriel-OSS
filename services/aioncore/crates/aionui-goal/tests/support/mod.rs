//! Shared fixtures: a real in-memory database, a recording broadcaster and a
//! scriptable round sender.
#![allow(dead_code)]

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use aionui_api_types::WebSocketMessage;
use aionui_db::{Database, SqliteConversationRepository, SqliteGoalRepository, init_database_memory};
use aionui_goal::{GoalDriver, GoalService, RoundSendError, RoundSender};
use aionui_realtime::EventBroadcaster;
use async_trait::async_trait;

pub const USER: &str = "system_default_user";

#[derive(Default)]
pub struct Recorder {
    pub events: Mutex<Vec<WebSocketMessage<serde_json::Value>>>,
}

impl EventBroadcaster for Recorder {
    fn broadcast(&self, event: WebSocketMessage<serde_json::Value>) {
        self.events.lock().unwrap().push(event);
    }
}

impl Recorder {
    pub fn names(&self) -> Vec<String> {
        self.events.lock().unwrap().iter().map(|e| e.name.clone()).collect()
    }
    pub fn last_goal_phase(&self) -> Option<String> {
        let events = self.events.lock().unwrap();
        let last = events.iter().rev().find(|e| e.name == "goal.changed")?;
        last.data["goal"]["phase"].as_str().map(str::to_owned)
    }
}

#[derive(Default)]
pub struct FakeSender {
    pub prompts: Mutex<Vec<(String, String)>>,
    pub active: AtomicBool,
    pub next_error: Mutex<Option<RoundSendError>>,
}

impl FakeSender {
    pub fn sent(&self) -> Vec<String> {
        self.prompts.lock().unwrap().iter().map(|(_, p)| p.clone()).collect()
    }
    pub fn fail_next(&self, error: RoundSendError) {
        *self.next_error.lock().unwrap() = Some(error);
    }
    pub fn set_active(&self, active: bool) {
        self.active.store(active, Ordering::SeqCst);
    }
}

#[async_trait]
impl RoundSender for FakeSender {
    fn turn_active(&self, _conversation_id: &str) -> bool {
        self.active.load(Ordering::SeqCst)
    }
    async fn send_round(&self, _user_id: &str, conversation_id: &str, prompt: String) -> Result<(), RoundSendError> {
        if let Some(error) = self.next_error.lock().unwrap().take() {
            return Err(error);
        }
        self.prompts.lock().unwrap().push((conversation_id.to_owned(), prompt));
        Ok(())
    }
}

pub struct Fixture {
    pub db: Database,
    pub service: Arc<GoalService>,
    pub driver: Arc<GoalDriver>,
    pub recorder: Arc<Recorder>,
    pub sender: Arc<FakeSender>,
}

pub async fn fixture(default_cap: u32) -> Fixture {
    let db = init_database_memory().await.unwrap();
    for id in ["conv_a", "conv_b"] {
        sqlx::query(
            "INSERT INTO conversations (id, user_id, name, type, created_at, updated_at) VALUES (?, ?, 'c', 'acp', 1, 1)",
        )
        .bind(id)
        .bind(USER)
        .execute(db.pool())
        .await
        .unwrap();
    }
    let recorder = Arc::new(Recorder::default());
    let service = Arc::new(GoalService::new(
        Arc::new(SqliteGoalRepository::new(db.pool().clone())),
        Arc::new(SqliteConversationRepository::new(db.pool().clone())),
        recorder.clone(),
        default_cap,
    ));
    let sender = Arc::new(FakeSender::default());
    let driver = Arc::new(GoalDriver::new(service.clone(), sender.clone(), Duration::ZERO));
    Fixture {
        db,
        service,
        driver,
        recorder,
        sender,
    }
}
