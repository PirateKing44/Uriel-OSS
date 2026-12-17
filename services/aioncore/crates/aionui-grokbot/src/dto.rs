//! Wire shapes from the crate's domain types, shared by the routes and the
//! watcher's pushes so a pushed roster is byte-for-byte what `GET` returns.

use aionui_api_types::{
    GrokBotAgentDto, GrokBotAttachmentDto, GrokBotControlDto, GrokBotMessageDto, GrokBotReactionDto,
    GrokBotRosterResponse, GrokBotSectionDto, GrokBotTranscriptResponse,
};

use crate::domain::{Agent, RosterSnapshot, Transcript};
use crate::status::ControlStatus;

pub(crate) fn control_dto(status: &ControlStatus) -> GrokBotControlDto {
    GrokBotControlDto {
        app_running: status.app_running,
        controllable: status.controllable,
        control_port: status.control_port,
        window_present: status.window_present,
        blocked_reason: status.blocked_reason.map(|reason| reason.code().to_string()),
        remedy: status.blocked_reason.map(|reason| reason.remedy().to_string()),
    }
}

pub(crate) fn roster_dto(roster: RosterSnapshot) -> GrokBotRosterResponse {
    GrokBotRosterResponse {
        sections: roster
            .sections
            .into_iter()
            .map(|section| GrokBotSectionDto {
                id: section.id,
                name: section.name,
                agent_count: section.agent_count,
                unread_count: section.unread_count,
            })
            .collect(),
        agents: roster.agents.into_iter().map(agent_dto).collect(),
        selected_agent_id: roster.selected_agent_id,
        unread_total: roster.unread_total,
        fingerprint: roster.fingerprint,
        live: roster.live,
    }
}

pub(crate) fn agent_dto(agent: Agent) -> GrokBotAgentDto {
    GrokBotAgentDto {
        id: agent.id,
        name: agent.name,
        description: agent.description,
        section_id: agent.section_id,
        avatar_shape: agent.avatar_shape,
        avatar_color: agent.avatar_color,
        has_unread: agent.has_unread,
        unread_count: agent.unread_count,
        last_message_preview: agent.last_message_preview,
        last_activity_at_ms: agent.last_activity_at_ms,
        awaiting_user_response: agent.awaiting_user_response,
        harness: agent.harness,
        visibility: agent.visibility,
    }
}

pub(crate) fn transcript_dto(transcript: Transcript) -> GrokBotTranscriptResponse {
    GrokBotTranscriptResponse {
        agent_id: transcript.agent_id,
        entries: transcript
            .entries
            .into_iter()
            .map(|entry| GrokBotMessageDto {
                can_reply: entry.replyable(),
                can_react: entry.reactable(),
                seq: entry.seq,
                kind: entry.kind,
                role: entry.role,
                text: entry.text,
                at_ms: entry.at_ms,
                streaming: entry.streaming,
                id: entry.id,
                request_id: entry.request_id,
                reply_to: entry.reply_to,
                reply_quote: entry.reply_quote,
                reactions: entry
                    .reactions
                    .into_iter()
                    .map(|reaction| GrokBotReactionDto {
                        emoji: reaction.emoji,
                        count: reaction.count,
                        mine: reaction.mine,
                        reactor_ids: reaction.reactor_ids,
                    })
                    .collect(),
                attachments: entry
                    .attachments
                    .into_iter()
                    .map(|file| GrokBotAttachmentDto {
                        downloadable: file.downloadable(),
                        index: file.index,
                        name: file.name,
                        size_bytes: file.size_bytes,
                        kind: file.kind.as_str().to_string(),
                    })
                    .collect(),
            })
            .collect(),
        truncated: transcript.truncated,
        fingerprint: transcript.fingerprint,
    }
}
