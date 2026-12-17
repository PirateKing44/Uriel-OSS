//! Export a conversation as Markdown (copy) or ZIP (download), from Uriel's stored messages.
//!
//! The Markdown rules and the ZIP layout idea come from DeepSeek Harness (MIT,
//! © 2026 DeepSeek, commit `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`,
//! `packages/session-query/session-log-export`); see `markdown.rs` and `archive.rs`.

mod archive;
mod convert;
pub mod markdown;
mod routes;
#[cfg(test)]
mod tests;

use std::path::PathBuf;

use aionui_db::models::{ConversationRow, MessageRow};
use aionui_db::{MessagePageCursor, MessagePageDirection, MessagePageParams};

pub use routes::export_routes;

use crate::ConversationError;
use crate::service::ConversationService;
use crate::session_mentions::{team_id_from_extra_str, workspace_from_extra};
use archive::{Member, Transcript};

const PAGE_LIMIT: u32 = 200;
/// Most messages read for one conversation.
const MAX_EXPORT_MESSAGES: usize = 100_000;
/// Most related conversations packed into one archive.
const MAX_MEMBERS: usize = 32;

/// Markdown text of one conversation.
pub struct MarkdownExport {
    pub title: String,
    pub markdown: String,
}

/// A finished ZIP archive.
pub struct ZipExport {
    pub file_name: String,
    pub bytes: Vec<u8>,
}

impl ConversationService {
    /// Every message of a conversation owned by `user_id`, oldest first.
    async fn export_rows(&self, user_id: &str, conversation_id: &str) -> Result<Vec<MessageRow>, ConversationError> {
        let repo = self.conversation_repo();
        let mut pages: Vec<Vec<MessageRow>> = Vec::new();
        let mut total = 0usize;
        let mut direction = MessagePageDirection::InitialLatest;
        loop {
            let page = repo
                .list_messages_page(
                    user_id,
                    conversation_id,
                    &MessagePageParams {
                        limit: PAGE_LIMIT,
                        direction,
                    },
                )
                .await?;
            let Some(first) = page.items.first() else { break };
            let cursor = MessagePageCursor::from(first);
            total += page.items.len();
            let more = page.has_more_before;
            pages.push(page.items);
            if !more || total >= MAX_EXPORT_MESSAGES {
                break;
            }
            direction = MessagePageDirection::Before { cursor };
        }
        pages.reverse();
        Ok(pages.into_iter().flatten().collect())
    }

    async fn export_conversation(
        &self,
        user_id: &str,
        conversation_id: &str,
    ) -> Result<(ConversationRow, Vec<MessageRow>), ConversationError> {
        let row = self
            .conversation_repo()
            .get(user_id, conversation_id)
            .await?
            .ok_or_else(|| ConversationError::NotFound {
                id: conversation_id.to_owned(),
            })?;
        let rows = self.export_rows(user_id, conversation_id).await?;
        Ok((row, rows))
    }

    /// The conversation as Markdown.
    pub async fn export_markdown(
        &self,
        user_id: &str,
        conversation_id: &str,
    ) -> Result<MarkdownExport, ConversationError> {
        let (row, rows) = self.export_conversation(user_id, conversation_id).await?;
        let turns = convert::turns_from_rows(&rows);
        Ok(MarkdownExport {
            markdown: markdown::format_markdown(&row.name, &turns),
            title: row.name,
        })
    }

    /// The conversation as a ZIP: Markdown, attachments, and the transcripts of `member_ids`
    /// (conversations of the same user that belong to the same team).
    pub async fn export_zip(
        &self,
        user_id: &str,
        conversation_id: &str,
        member_ids: &[String],
    ) -> Result<ZipExport, ConversationError> {
        let (row, rows) = self.export_conversation(user_id, conversation_id).await?;
        let mut turns = convert::turns_from_rows(&rows);
        let roots = attachment_roots(&row);
        let planned = archive::plan_attachments(&mut turns, &roots);

        let team_id = team_id_from_extra_str(&row.extra);
        let mut members = Vec::new();
        for member_id in member_ids
            .iter()
            .filter(|id| id.as_str() != conversation_id)
            .take(MAX_MEMBERS)
        {
            let Some(member_row) = self.conversation_repo().get(user_id, member_id).await? else {
                continue;
            };
            // Only conversations of the same team are packed; anything else is silently skipped.
            if team_id.is_none() || team_id_from_extra_str(&member_row.extra) != team_id {
                continue;
            }
            let member_rows = self.export_rows(user_id, member_id).await?;
            members.push(Member {
                id: member_row.id.clone(),
                transcript: Transcript {
                    title: member_row.name,
                    turns: convert::turns_from_rows(&member_rows),
                },
            });
        }

        let transcript = Transcript {
            title: row.name.clone(),
            turns,
        };
        let bytes = tokio::task::spawn_blocking(move || archive::build_zip(&transcript, &planned, &members))
            .await
            .map_err(|e| ConversationError::internal(format!("export task failed: {e}")))?
            .map_err(|e| ConversationError::internal(format!("export failed: {e}")))?;
        Ok(ZipExport {
            file_name: format!("{}.zip", archive::slug(&row.name)),
            bytes,
        })
    }
}

/// Directories an attachment may be read from: the conversation's workspace and its upload folders.
fn attachment_roots(row: &ConversationRow) -> Vec<PathBuf> {
    let mut roots = Vec::new();
    if let Some(workspace) = workspace_from_extra(&row.extra)
        && let Ok(canonical) = PathBuf::from(workspace).canonicalize()
    {
        roots.push(canonical);
    }
    // Uploads land in `<tmp>/aionui/<conversation id>` (or `general`) before they are sent.
    let uploads = std::env::temp_dir().join("aionui");
    for name in [row.id.as_str(), "general"] {
        if let Ok(canonical) = uploads.join(name).canonicalize() {
            roots.push(canonical);
        }
    }
    roots
}
