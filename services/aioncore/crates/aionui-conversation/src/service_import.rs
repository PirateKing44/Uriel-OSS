//! Import recent Claude Code and Codex sessions of a project as Uriel
//! conversations that can be continued.
//!
//! Ported from t3code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/project/AgentSessionImporter.ts`
//! (`importRecentAgentThreads`). t3 writes orchestration events and a provider
//! runtime row whose `resumeCursor` holds the Claude session UUID or the Codex
//! thread id. Uriel's equivalent is an ACP conversation (`backend` `claude` or
//! `codex`) whose `acp_session.session_id` is the same value: the next turn
//! resumes that session through the agent CLI.
//!
//! Differences from upstream: no runtime-mode ceiling (Uriel's runtime state
//! belongs to the agent's own settings), and a session counts as imported when
//! any of the user's conversations already holds its id, so a chat that was
//! imported and then continued is never imported twice.

use std::path::{Path, PathBuf};
use std::sync::LazyLock;

use aionui_api_types::{CreateConversationRequest, ImportAgentSessionsResponse};
use aionui_common::{AgentType, now_ms};
use aionui_db::ConversationRowUpdate;
use aionui_db::models::MessageRow;
use aionui_project::agent_history::{
    AgentHomes, AgentSource, ImportableThread, MessageRole, RecentThreads, recent_threads,
};
use regex::Regex;
use tracing::warn;

use crate::error::ConversationError;
use crate::service::ConversationService;

/// Claude sessions resume by UUID; anything else cannot be resumed.
fn is_claude_session_id(id: &str) -> bool {
    static PATTERN: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
            .expect("static regex")
    });
    PATTERN.is_match(id)
}

fn user_home() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
}

fn omitted_notice(count: usize) -> String {
    let (noun, verb) = if count == 1 {
        ("message", "was")
    } else {
        ("messages", "were")
    };
    format!(
        "{count} earlier {noun} {verb} not imported. This chat keeps the first user message and the most recent history. The original session transcript is unchanged."
    )
}

/// Rows for the imported messages. Timestamps never go backwards so the chat
/// keeps transcript order even when two records share a millisecond.
fn message_rows(conversation_id: &str, imported: &ImportableThread) -> Vec<MessageRow> {
    let thread = &imported.thread;
    let mut rows = Vec::with_capacity(thread.messages.len() + 1);
    let mut at = thread.created_at_ms.max(0);
    if thread.omitted_message_count > 0 {
        let id = ConversationService::mint_msg_id();
        rows.push(MessageRow {
            id: id.clone(),
            conversation_id: conversation_id.to_owned(),
            msg_id: Some(id),
            r#type: "tips".into(),
            content: serde_json::json!({
                "content": omitted_notice(thread.omitted_message_count),
                "type": "info",
                "source": "agent_session_import",
            })
            .to_string(),
            position: Some("center".into()),
            status: Some("finish".into()),
            hidden: false,
            created_at: at,
            backend_turn_id: None,
        });
        at += 1;
    }
    for message in &thread.messages {
        at = at.max(message.created_at_ms);
        let id = ConversationService::mint_msg_id();
        rows.push(MessageRow {
            id: id.clone(),
            conversation_id: conversation_id.to_owned(),
            msg_id: Some(id),
            r#type: "text".into(),
            content: serde_json::json!({ "content": message.text }).to_string(),
            position: Some(
                match message.role {
                    MessageRole::User => "right",
                    MessageRole::Assistant => "left",
                }
                .into(),
            ),
            status: Some("finish".into()),
            hidden: false,
            created_at: at,
            backend_turn_id: None,
        });
        at += 1;
    }
    rows
}

impl ConversationService {
    /// Import the last 30 days of Claude Code and Codex sessions that ran in
    /// `workspace` as conversations, each resumable from its stored session id.
    pub async fn import_agent_sessions(
        &self,
        user_id: &str,
        workspace: &str,
    ) -> Result<ImportAgentSessionsResponse, ConversationError> {
        let workspace = workspace.trim();
        if workspace.is_empty() || !Path::new(workspace).is_absolute() {
            return Err(ConversationError::BadRequest {
                reason: "workspace must be an absolute folder path".into(),
            });
        }
        let home = user_home().ok_or_else(|| ConversationError::internal("home directory is unknown"))?;
        let homes = AgentHomes::resolve(&home);
        let root = PathBuf::from(workspace);
        let found: RecentThreads = tokio::task::spawn_blocking(move || recent_threads(&homes, &home, &root, now_ms()))
            .await
            .map_err(|e| ConversationError::internal(format!("agent session scan failed: {e}")))?;

        let mut response = ImportAgentSessionsResponse {
            skipped: u32::try_from(found.skipped).unwrap_or(u32::MAX),
            ..ImportAgentSessionsResponse::default()
        };
        for imported in found.threads {
            let thread = &imported.thread;
            if thread.source == AgentSource::Claude && !is_claude_session_id(&thread.session_id) {
                response.skipped += 1;
                continue;
            }
            let existing = self
                .acp_session_repo()
                .find_conversation_id_by_session_id_for_user(user_id, &thread.session_id)
                .await
                .map_err(|e| ConversationError::internal(format!("imported session lookup failed: {e}")))?;
            if existing.is_some() {
                response.already_imported += 1;
                continue;
            }
            match self.import_one(user_id, workspace, &imported).await {
                Ok(conversation_id) => {
                    response.imported += 1;
                    response.conversation_ids.push(conversation_id);
                }
                Err(error) => {
                    warn!(
                        provider = thread.source.as_str(),
                        session_id = %thread.session_id,
                        error = %error,
                        "Could not import an agent session"
                    );
                    response.skipped += 1;
                }
            }
        }
        Ok(response)
    }

    async fn import_one(
        &self,
        user_id: &str,
        workspace: &str,
        imported: &ImportableThread,
    ) -> Result<String, ConversationError> {
        let thread = &imported.thread;
        let conversation = self
            .create(
                user_id,
                CreateConversationRequest {
                    r#type: Some(AgentType::Acp),
                    name: Some(thread.title.clone()),
                    model: None,
                    assistant: None,
                    source: None,
                    channel_chat_id: None,
                    extra: serde_json::json!({
                        "workspace": workspace,
                        "backend": thread.source.as_str(),
                        "agent_source": "builtin",
                        "workspace_mode": "shared",
                        "imported_agent_session": {
                            "provider": thread.source.as_str(),
                            "session_id": thread.session_id,
                            "transcript": imported.transcript.path.to_string_lossy(),
                        },
                    }),
                },
            )
            .await?;
        let filled = self
            .fill_imported_conversation(user_id, &conversation.id, imported)
            .await;
        match filled {
            Ok(()) => Ok(conversation.id),
            Err(error) => {
                // No half-imported chat: it would resume without its history.
                if let Err(cleanup) = self.delete(user_id, &conversation.id).await {
                    warn!(conversation_id = %conversation.id, error = %cleanup, "Could not remove a failed import");
                }
                Err(error)
            }
        }
    }

    async fn fill_imported_conversation(
        &self,
        user_id: &str,
        conversation_id: &str,
        imported: &ImportableThread,
    ) -> Result<(), ConversationError> {
        for row in message_rows(conversation_id, imported) {
            self.conversation_repo().insert_message(user_id, &row).await?;
        }
        let stored = self
            .acp_session_repo()
            .update_session_id_for_user(user_id, conversation_id, &imported.thread.session_id)
            .await
            .map_err(|e| ConversationError::internal(format!("storing the resume cursor failed: {e}")))?;
        if !stored {
            return Err(ConversationError::internal("conversation has no agent session row"));
        }
        self.conversation_repo()
            .update(
                user_id,
                conversation_id,
                &ConversationRowUpdate {
                    status: Some("finished".into()),
                    updated_at: Some(imported.thread.updated_at_ms),
                    ..ConversationRowUpdate::default()
                },
            )
            .await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use aionui_project::agent_history::{AgentThread, ThreadMessage, TranscriptFile};

    fn imported(omitted: usize, messages: &[(MessageRole, &str, i64)]) -> ImportableThread {
        ImportableThread {
            thread: AgentThread {
                source: AgentSource::Codex,
                session_id: "thread-1".into(),
                title: "Title".into(),
                model: None,
                created_at_ms: messages.first().map_or(0, |m| m.2),
                updated_at_ms: 99,
                messages: messages
                    .iter()
                    .map(|(role, text, at)| ThreadMessage {
                        role: *role,
                        text: (*text).into(),
                        created_at_ms: *at,
                    })
                    .collect(),
                omitted_message_count: omitted,
            },
            transcript: TranscriptFile {
                path: "/x/rollout.jsonl".into(),
                mtime_ms: 1,
                size: 1,
            },
        }
    }

    #[test]
    fn claude_session_ids_must_be_uuids() {
        assert!(is_claude_session_id("11111111-1111-4111-8111-111111111111"));
        assert!(!is_claude_session_id("claude-session"));
        assert!(!is_claude_session_id("agent-a1b2c3"));
        assert!(!is_claude_session_id(""));
    }

    #[test]
    fn rows_alternate_sides_keep_order_and_note_omitted_history() {
        let rows = message_rows(
            "conv-1",
            &imported(
                3,
                &[
                    (MessageRole::User, "Fix it", 1_000),
                    (MessageRole::Assistant, "Fixed", 1_000),
                    (MessageRole::User, "Thanks", 500),
                ],
            ),
        );
        assert_eq!(rows.len(), 4);
        assert_eq!(rows[0].r#type, "tips");
        assert!(rows[0].content.contains("3 earlier messages were not imported"));
        let sides: Vec<_> = rows[1..].iter().map(|r| r.position.as_deref().unwrap()).collect();
        assert_eq!(sides, ["right", "left", "right"]);
        assert!(rows.windows(2).all(|pair| pair[0].created_at < pair[1].created_at));
        assert_eq!(rows[1].content, r#"{"content":"Fix it"}"#);
        assert!(
            rows.iter()
                .all(|r| r.conversation_id == "conv-1" && r.status.as_deref() == Some("finish"))
        );
    }

    #[test]
    fn a_complete_history_gets_no_notice() {
        let rows = message_rows("c", &imported(0, &[(MessageRole::User, "Hi", 5)]));
        assert_eq!(rows.len(), 1);
        assert_eq!(
            omitted_notice(1),
            "1 earlier message was not imported. This chat keeps the first user message and the most recent history. The original session transcript is unchanged."
        );
    }
}
