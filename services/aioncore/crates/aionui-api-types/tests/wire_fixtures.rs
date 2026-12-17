//! Golden-fixture tests for wire types the Swift client decodes.
//!
//! Each fixture in `fixtures/` is the contract: the Rust DTO must serialize to
//! it exactly, and it must deserialize back. The Swift test
//! `APIContractParityTests` decodes the same files, so a change to a DTO that
//! is not mirrored in Swift fails one side or the other. Update the fixture in
//! the same change as the DTO.

use std::fmt::Debug;
use std::path::PathBuf;

use aionui_api_types::{
    GrokBotAgentDto, GrokBotAttachmentDto, GrokBotControlChangedEvent, GrokBotControlDto, GrokBotMessageDto,
    GrokBotReactRequest, GrokBotReactResultDto, GrokBotReactionDto, GrokBotRosterChangedEvent, GrokBotRosterResponse,
    GrokBotSectionDto, GrokBotStatusResponse, GrokBotTranscriptChangedEvent, GrokBotTranscriptResponse,
    HermesSessionEventDto, MessageListResponse, MessageResponse, WebSocketMessage,
};
use aionui_common::{MessagePosition, MessageStatus, MessageType};
use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

fn fixture(name: &str) -> Value {
    let path: PathBuf = [env!("CARGO_MANIFEST_DIR"), "fixtures", name].iter().collect();
    let raw = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("read {}: {e}", path.display()));
    serde_json::from_str(&raw).unwrap_or_else(|e| panic!("parse {}: {e}", path.display()))
}

/// The DTO built in code must equal the fixture, and the fixture must round-trip.
fn assert_fixture<T>(name: &str, built: &T)
where
    T: Serialize + DeserializeOwned + Debug,
{
    let expected = fixture(name);
    let actual = serde_json::to_value(built).unwrap();
    assert_eq!(actual, expected, "{name}: serialized DTO differs from the fixture");

    let parsed: T = serde_json::from_value(expected.clone()).unwrap_or_else(|e| panic!("{name}: deserialize: {e}"));
    assert_eq!(
        serde_json::to_value(&parsed).unwrap(),
        expected,
        "{name}: round trip changed the value"
    );
}

fn reaction(emoji: &str, count: u32, mine: bool, reactors: &[&str]) -> GrokBotReactionDto {
    GrokBotReactionDto {
        emoji: emoji.into(),
        count,
        mine,
        reactor_ids: reactors.iter().map(|r| r.to_string()).collect(),
    }
}

fn attachment(index: u32, name: &str, size: i64, kind: &str, downloadable: bool) -> GrokBotAttachmentDto {
    GrokBotAttachmentDto {
        index,
        name: name.into(),
        size_bytes: Some(size),
        kind: kind.into(),
        downloadable,
    }
}

#[test]
fn grokbot_message_matches_fixture() {
    let message = GrokBotMessageDto {
        seq: 42,
        kind: "assistant_message".into(),
        role: "agent".into(),
        text: "Here is the report you asked for.".into(),
        at_ms: Some(1_767_225_600_123),
        streaming: true,
        id: Some("entry-abc123".into()),
        request_id: Some("req-789".into()),
        reply_to: Some("entry-prev001".into()),
        reply_quote: Some("the quarterly numbers".into()),
        reactions: vec![reaction("👍", 2, true, &["me", "bot-7"])],
        attachments: vec![attachment(3, "report.pdf", 20480, "pdf", true)],
        can_reply: true,
        can_react: true,
    };
    assert_fixture("grokbot_message.json", &message);
}

#[test]
fn grokbot_transcript_matches_fixture() {
    let transcript = GrokBotTranscriptResponse {
        agent_id: "agent-1".into(),
        entries: vec![
            GrokBotMessageDto {
                seq: 7,
                kind: "user_message".into(),
                role: "user".into(),
                text: "Send me the report.".into(),
                at_ms: Some(1_767_225_500_000),
                streaming: false,
                id: Some("entry-user-1".into()),
                request_id: Some("req-100".into()),
                reply_to: Some("entry-older".into()),
                reply_quote: Some("last week".into()),
                reactions: vec![reaction("🎉", 1, false, &["bot-2"])],
                attachments: vec![attachment(0, "photo.png", 512, "image", false)],
                can_reply: true,
                can_react: false,
            },
            GrokBotMessageDto {
                seq: 8,
                kind: "assistant_message".into(),
                role: "agent".into(),
                text: "On it.".into(),
                at_ms: Some(1_767_225_560_000),
                streaming: true,
                id: Some("entry-agent-1".into()),
                request_id: Some("req-100".into()),
                reply_to: Some("entry-user-1".into()),
                reply_quote: Some("Send me".into()),
                reactions: vec![reaction("👀", 3, true, &["me", "bot-3", "auth|u9"])],
                attachments: vec![attachment(1, "notes.md", 99, "markdown", true)],
                can_reply: true,
                can_react: true,
            },
        ],
        truncated: true,
        fingerprint: "fp-xyz".into(),
    };
    assert_fixture("grokbot_transcript.json", &transcript);
}

#[test]
fn grokbot_react_request_matches_fixture() {
    let request = GrokBotReactRequest { emoji: "👍".into() };
    assert_fixture("grokbot_react_request.json", &request);
}

#[test]
fn grokbot_react_result_matches_fixture() {
    let result = GrokBotReactResultDto {
        agent_id: "agent-1".into(),
        entry_id: "entry-abc123".into(),
        emoji: "👍".into(),
        now_mine: true,
        landed: true,
        waited_ms: 840,
    };
    assert_fixture("grokbot_react_result.json", &result);
}

#[test]
fn grokbot_status_matches_fixture() {
    let status = GrokBotStatusResponse {
        store_present: true,
        store_dir: "/Users/me/Library/Application Support/Grok Bot/sand-client-persistence".into(),
        account_slot: Some("auth0%7Cuser_01".into()),
        control: GrokBotControlDto {
            app_running: true,
            controllable: false,
            control_port: Some(9334),
            window_present: false,
            blocked_reason: Some("GROKBOT_NO_WINDOW".into()),
            remedy: Some("open_window".into()),
        },
        checked_at_ms: 1_767_225_600_999,
        push_events: true,
    };
    assert_fixture("grokbot_status.json", &status);
}

#[test]
fn grokbot_status_from_an_older_host_has_no_push_events() {
    let mut older = fixture("grokbot_status.json");
    older.as_object_mut().unwrap().remove("pushEvents");
    let status: GrokBotStatusResponse = serde_json::from_value(older).unwrap();
    assert!(!status.push_events);
}

#[test]
fn grokbot_roster_changed_matches_fixture() {
    let event = GrokBotRosterChangedEvent {
        roster: GrokBotRosterResponse {
            sections: vec![GrokBotSectionDto {
                id: "s1".into(),
                name: "SampleWorkspace".into(),
                agent_count: 1,
                unread_count: 2,
            }],
            agents: vec![GrokBotAgentDto {
                id: "agent-1".into(),
                name: "SampleAgent".into(),
                description: "SampleWorkspace Social".into(),
                section_id: "s1".into(),
                avatar_shape: Some("blob".into()),
                avatar_color: Some("#33aaff".into()),
                has_unread: true,
                unread_count: 2,
                last_message_preview: Some("shipped the thing".into()),
                last_activity_at_ms: Some(1_767_225_600_321),
                awaiting_user_response: true,
                harness: Some("grok".into()),
                visibility: Some("private".into()),
            }],
            selected_agent_id: Some("agent-1".into()),
            unread_total: 2,
            fingerprint: "4096@1767225600321".into(),
            live: true,
        },
    };
    assert_fixture("grokbot_roster_changed.json", &event);
}

#[test]
fn grokbot_transcript_changed_matches_fixture() {
    let event = GrokBotTranscriptChangedEvent {
        agent_id: "agent-1".into(),
        fingerprint: "2048@1767225600123".into(),
    };
    assert_fixture("grokbot_transcript_changed.json", &event);
}

#[test]
fn grokbot_control_changed_matches_fixture() {
    let event = GrokBotControlChangedEvent {
        control: GrokBotControlDto {
            app_running: true,
            controllable: false,
            control_port: Some(9335),
            window_present: false,
            blocked_reason: Some("GROKBOT_PORT_UNUSABLE".into()),
            remedy: Some("relaunch_with_control".into()),
        },
    };
    assert_fixture("grokbot_control_changed.json", &event);
}

#[test]
fn hermes_session_event_matches_fixture() {
    let event = HermesSessionEventDto {
        profile: "default".into(),
        session_id: "sess-001".into(),
        seq: 15,
        event_type: "message.complete".into(),
        payload: json!({
            "text": "done",
            "urielText": "done",
            "urielSilent": false,
            "urielMedia": ["a.png"],
        }),
        at_ms: 1_767_225_600_456,
    };
    assert_fixture("hermes_session_event.json", &event);
}

#[allow(clippy::too_many_arguments)]
fn message(
    id: &str,
    msg_id: &str,
    r#type: MessageType,
    content: Value,
    position: MessagePosition,
    status: MessageStatus,
    hidden: bool,
    created_at: i64,
    turn: &str,
) -> MessageResponse {
    MessageResponse {
        id: id.into(),
        conversation_id: "conv-1".into(),
        msg_id: Some(msg_id.into()),
        r#type,
        content,
        position: Some(position),
        status: Some(status),
        hidden,
        created_at,
        backend_turn_id: Some(turn.into()),
    }
}

#[test]
fn conversation_message_matches_fixture() {
    let built = message(
        "msg-row-1",
        "wire-msg-1",
        MessageType::ToolCall,
        json!({ "name": "read_file", "args": { "path": "a.txt" } }),
        MessagePosition::Left,
        MessageStatus::Finish,
        true,
        1_767_225_600_789,
        "turn-55",
    );
    assert_fixture("conversation_message.json", &built);
}

#[test]
fn conversation_message_page_matches_fixture() {
    let page = MessageListResponse {
        items: vec![
            message(
                "msg-row-1",
                "wire-msg-1",
                MessageType::Text,
                json!({ "content": "hello" }),
                MessagePosition::Right,
                MessageStatus::Work,
                false,
                1_767_225_600_000,
                "turn-1",
            ),
            message(
                "msg-row-2",
                "wire-msg-2",
                MessageType::Thinking,
                json!({ "content": "hmm" }),
                MessagePosition::Center,
                MessageStatus::Pending,
                true,
                1_767_225_601_000,
                "turn-2",
            ),
        ],
        oldest_cursor: Some("cur-old".into()),
        newest_cursor: Some("cur-new".into()),
        has_more_before: true,
        has_more_after: true,
    };
    assert_fixture("conversation_message_page.json", &page);
}

#[test]
fn realtime_ready_matches_fixture() {
    let frame = WebSocketMessage::new(
        "realtime.ready",
        json!({ "epoch": "epoch-1", "seq": 12, "resumed": true }),
    );
    assert_fixture("realtime_ready.json", &frame);
}

#[test]
fn realtime_ping_matches_fixture() {
    let frame = WebSocketMessage::new("ping", Value::Null);
    assert_fixture("realtime_ping.json", &frame);
}
