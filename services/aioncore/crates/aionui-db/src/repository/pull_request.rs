use std::sync::Arc;

use async_trait::async_trait;

use crate::models::{PullRequestLinkRow, ToolMessageRow};

/// Who owns a conversation and where its agent runs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConversationContext {
    pub user_id: String,
    pub workspace: Option<String>,
}

use crate::DbError;

/// Persistence for pull requests linked to a conversation, plus the one read of
/// the message log the linker needs.
#[async_trait]
pub trait IPullRequestStore: Send + Sync {
    /// Insert a link unless the conversation already has the same pull request.
    /// Returns the stored row and whether it was newly created.
    async fn upsert_link(&self, row: &PullRequestLinkRow) -> Result<(PullRequestLinkRow, bool), DbError>;
    async fn list_links(&self, user_id: &str, conversation_id: &str) -> Result<Vec<PullRequestLinkRow>, DbError>;
    async fn get_link(&self, user_id: &str, id: &str) -> Result<Option<PullRequestLinkRow>, DbError>;
    /// Links that still need polling (not merged, not dismissed), across users.
    async fn active_links(&self) -> Result<Vec<PullRequestLinkRow>, DbError>;
    async fn set_dismissed(&self, user_id: &str, id: &str, dismissed: bool, now: i64) -> Result<(), DbError>;
    /// Record a poll result. `snapshot_json` / `failure_json` replace the stored values.
    async fn record_poll(
        &self,
        id: &str,
        snapshot_json: Option<&str>,
        failure_json: Option<&str>,
        fetched_at: i64,
        failures: i64,
        terminal: bool,
    ) -> Result<(), DbError>;
    /// Read one tool-call message as merged across its streaming frames.
    async fn tool_message(&self, conversation_id: &str, id: &str) -> Result<Option<ToolMessageRow>, DbError>;
    /// A link by id regardless of owner (poller bookkeeping only; never expose directly).
    async fn get_link_by_id(&self, id: &str) -> Result<Option<PullRequestLinkRow>, DbError>;
    /// The owner and workspace folder of a conversation, or `None` when it no longer exists.
    async fn conversation_context(&self, conversation_id: &str) -> Result<Option<ConversationContext>, DbError>;
}

/// Told after a tool-call message row is written. Implementations must return
/// immediately (spawn their own work): the call sits on the streaming write path.
pub trait MessageObserver: Send + Sync {
    fn tool_message_written(&self, conversation_id: &str, message_id: &str);
}

/// Cheap clone-able, Debug-able holder so repositories can keep an optional observer.
#[derive(Clone, Default)]
pub struct ObserverSlot(Option<Arc<dyn MessageObserver>>);

impl ObserverSlot {
    pub fn new(observer: Arc<dyn MessageObserver>) -> Self {
        Self(Some(observer))
    }

    pub fn notify(&self, message: &crate::models::MessageRow) {
        if let Some(observer) = &self.0
            && matches!(message.r#type.as_str(), "tool_call" | "acp_tool_call")
        {
            observer.tool_message_written(&message.conversation_id, &message.id);
        }
    }
}

impl std::fmt::Debug for ObserverSlot {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(if self.0.is_some() {
            "ObserverSlot(set)"
        } else {
            "ObserverSlot(none)"
        })
    }
}
