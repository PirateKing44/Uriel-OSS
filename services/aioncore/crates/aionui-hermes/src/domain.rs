//! Crate-owned errors, the host access mode and input validation.
//!
//! Everything a client sends is validated here before it reaches a Hermes
//! socket: profile names must name a discovered profile, session ids must look
//! like Hermes ids, and free text is length-bounded.

use aionui_api_types::HermesAccessMode;

/// Longest message Uriel forwards to Hermes in one send (characters).
pub const MAX_MESSAGE_CHARS: usize = 100_000;
/// Longest thread title.
pub const MAX_TITLE_CHARS: usize = 200;
/// Longest search query.
pub const MAX_QUERY_CHARS: usize = 200;
/// Largest page Uriel asks Hermes for.
pub const MAX_PAGE: u32 = 200;
/// Longest reaction (characters): room for a ZWJ family or a flag with modifiers.
pub const MAX_EMOJI_CHARS: usize = 16;

/// Slash commands Uriel refuses to forward. Both loosen Hermes's
/// dangerous-command approvals for the whole session or permanently
/// (`hermes_cli/commands.py`: `yolo` "skip all dangerous command approvals",
/// `approvals` "set the persistent dangerous-command approval mode"), so a
/// stolen Uriel session must never be able to switch approvals off. They stay
/// available in Telegram, the CLI and Hermes Desktop.
pub const BLOCKED_COMMANDS: &[&str] = &["yolo", "approvals"];

/// Approval answers Uriel accepts. `always` (a permanent allow-list entry) is
/// deliberately not offered from a remote surface.
pub const ALLOWED_APPROVAL_CHOICES: &[&str] = &["once", "session", "deny"];

#[derive(Debug, thiserror::Error)]
pub enum HermesError {
    #[error("Hermes access is turned off on this host")]
    Disabled,
    #[error("Hermes access is read-only on this host")]
    ReadOnly,
    #[error("Hermes routes accept signed-in people only")]
    HumanOnly,
    #[error("Hermes is available only to this host's owner")]
    OwnerOnly,
    #[error("unknown Hermes profile")]
    UnknownProfile,
    #[error("unknown open question")]
    UnknownPrompt,
    /// The agent did not deliver this file in this thread (or it is a credential file).
    #[error("that file was not shared in this thread")]
    MediaNotDelivered,
    #[error("that file is no longer on the host")]
    MediaMissing,
    #[error("{0}")]
    InvalidInput(String),
    #[error("too many Hermes actions; wait a minute")]
    RateLimited,
    /// No gateway answered for the profile, or the connection dropped.
    #[error("{0}")]
    GatewayUnavailable(String),
    /// Hermes answered with a refusal; the text is Hermes's human reason.
    #[error("{0}")]
    Refused(String),
    /// A control-socket or file check failed in a way that must not be retried
    /// against another candidate (wrong owner, loose permissions).
    #[error("Hermes rendezvous check failed: {0}")]
    Rendezvous(String),
    #[error("Hermes did not answer in time")]
    Timeout,
    #[error("Hermes protocol error: {0}")]
    Protocol(String),
}

impl HermesError {
    /// Stable code carried in the API error message.
    pub fn code(&self) -> &'static str {
        match self {
            Self::Disabled => "HERMES_DISABLED",
            Self::ReadOnly => "HERMES_READ_ONLY",
            Self::HumanOnly => "HERMES_HUMAN_ONLY",
            Self::OwnerOnly => "HERMES_OWNER_ONLY",
            Self::UnknownProfile => "HERMES_UNKNOWN_PROFILE",
            Self::UnknownPrompt => "HERMES_UNKNOWN_PROMPT",
            Self::MediaNotDelivered => "HERMES_MEDIA_NOT_SHARED",
            Self::MediaMissing => "HERMES_MEDIA_MISSING",
            Self::InvalidInput(_) => "HERMES_INVALID_INPUT",
            Self::RateLimited => "HERMES_RATE_LIMITED",
            Self::GatewayUnavailable(_) => "HERMES_GATEWAY_UNAVAILABLE",
            Self::Refused(_) => "HERMES_REFUSED",
            Self::Rendezvous(_) => "HERMES_RENDEZVOUS_REFUSED",
            Self::Timeout => "HERMES_TIMEOUT",
            Self::Protocol(_) => "HERMES_PROTOCOL",
        }
    }
}

/// Parse `AION_HERMES_MODE`. Unknown values fail closed to read-only so a typo
/// never grants more than intended.
pub fn parse_mode(raw: Option<&str>) -> HermesAccessMode {
    match raw.map(str::trim).map(str::to_ascii_lowercase).as_deref() {
        None | Some("") | Some("full") | Some("on") => HermesAccessMode::Full,
        Some("off") | Some("disabled") => HermesAccessMode::Off,
        _ => HermesAccessMode::ReadOnly,
    }
}

/// A profile directory name Hermes itself accepts: not hidden, no separators.
/// `default` names the root home.
pub fn is_valid_profile_name(name: &str) -> bool {
    let bytes = name.as_bytes();
    !name.is_empty()
        && name.len() <= 64
        && (bytes[0].is_ascii_lowercase() || bytes[0].is_ascii_digit())
        && bytes
            .iter()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(b, b'-' | b'_' | b'.'))
}

/// Hermes session ids look like `20261119_102103_345103bc`; accept that family
/// without being so strict a future id format is refused.
pub fn validate_session_id(id: &str) -> Result<(), HermesError> {
    let ok = !id.is_empty()
        && id.len() <= 128
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.' | b':'));
    if ok {
        Ok(())
    } else {
        Err(HermesError::InvalidInput("invalid thread id".into()))
    }
}

pub fn validate_message(text: &str) -> Result<&str, HermesError> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Err(HermesError::InvalidInput("message is empty".into()));
    }
    if text.chars().count() > MAX_MESSAGE_CHARS {
        return Err(HermesError::InvalidInput(format!(
            "message is longer than {MAX_MESSAGE_CHARS} characters"
        )));
    }
    Ok(trimmed)
}

pub fn validate_title(title: &str) -> Result<String, HermesError> {
    let trimmed = title.trim();
    if trimmed.is_empty() {
        return Err(HermesError::InvalidInput("title is empty".into()));
    }
    if trimmed.chars().count() > MAX_TITLE_CHARS || trimmed.chars().any(char::is_control) {
        return Err(HermesError::InvalidInput("invalid title".into()));
    }
    Ok(trimmed.to_string())
}

/// Client idempotency keys become Hermes `submission_id`s.
pub fn validate_client_id(id: &str) -> Result<(), HermesError> {
    let ok =
        !id.is_empty() && id.len() <= 128 && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
    if ok {
        Ok(())
    } else {
        Err(HermesError::InvalidInput("invalid clientId".into()))
    }
}

/// Which row a reaction lands on.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReactTarget {
    /// A persisted row (`messages.id`).
    Row(i64),
    /// The newest row of this role (`user` or `assistant`).
    Newest(&'static str),
}

/// Validate a reaction request: exactly one target, and an emoji that is
/// trimmed, non-empty, short, and free of whitespace and control characters
/// (`None` clears). Hermes's own check is looser (`gateway/session_reactions.py::_parse`).
pub fn validate_react(
    row_id: Option<i64>,
    newest_role: Option<&str>,
    emoji: Option<&str>,
) -> Result<(ReactTarget, Option<String>), HermesError> {
    let target = match (row_id, newest_role) {
        (Some(id), None) if id > 0 => ReactTarget::Row(id),
        (Some(_), None) => return Err(HermesError::InvalidInput("invalid rowId".into())),
        (None, Some("user")) => ReactTarget::Newest("user"),
        (None, Some("assistant")) => ReactTarget::Newest("assistant"),
        (None, Some(_)) => return Err(HermesError::InvalidInput("newestRole must be user or assistant".into())),
        _ => {
            return Err(HermesError::InvalidInput(
                "name the message with exactly one of rowId or newestRole".into(),
            ));
        }
    };
    let emoji = match emoji {
        None => None,
        Some(raw) => {
            let trimmed = raw.trim();
            if trimmed.is_empty()
                || trimmed.chars().count() > MAX_EMOJI_CHARS
                || trimmed.chars().any(|c| c.is_whitespace() || c.is_control())
            {
                return Err(HermesError::InvalidInput("invalid emoji".into()));
            }
            Some(trimmed.to_string())
        }
    };
    Ok((target, emoji))
}

/// Split `/name rest` into `(name, rest)`. `None` when the text is not a command.
pub fn split_slash_command(text: &str) -> Option<(String, String)> {
    let body = text.strip_prefix('/')?;
    let (name, arg) = match body.find(char::is_whitespace) {
        Some(at) => (&body[..at], body[at..].trim()),
        None => (body, ""),
    };
    if name.is_empty() || name.starts_with('/') {
        return None;
    }
    Some((name.to_ascii_lowercase(), arg.to_string()))
}

pub fn is_blocked_command(name: &str) -> bool {
    BLOCKED_COMMANDS.contains(&name)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mode_fails_closed_on_typos() {
        assert_eq!(parse_mode(None), HermesAccessMode::Full);
        assert_eq!(parse_mode(Some("off")), HermesAccessMode::Off);
        assert_eq!(parse_mode(Some("read_only")), HermesAccessMode::ReadOnly);
        assert_eq!(parse_mode(Some("ful")), HermesAccessMode::ReadOnly);
    }

    #[test]
    fn profile_names_reject_traversal_and_hidden() {
        assert!(is_valid_profile_name("sample-sales"));
        assert!(is_valid_profile_name("default"));
        assert!(!is_valid_profile_name("../etc"));
        assert!(!is_valid_profile_name(".hidden"));
        assert!(!is_valid_profile_name("a/b"));
        assert!(!is_valid_profile_name(""));
        assert!(!is_valid_profile_name("Upper"));
    }

    #[test]
    fn session_ids_accept_hermes_shape_only() {
        assert!(validate_session_id("20261119_102103_345103bc").is_ok());
        assert!(validate_session_id("../x").is_err());
        assert!(validate_session_id("a b").is_err());
        assert!(validate_session_id(&"x".repeat(129)).is_err());
    }

    #[test]
    fn slash_split() {
        assert_eq!(split_slash_command("/model gpt"), Some(("model".into(), "gpt".into())));
        assert_eq!(split_slash_command("/YOLO"), Some(("yolo".into(), String::new())));
        assert_eq!(split_slash_command("hello"), None);
        assert_eq!(split_slash_command("/"), None);
        assert_eq!(split_slash_command("//x"), None);
        assert!(is_blocked_command("yolo"));
        assert!(is_blocked_command("approvals"));
        assert!(!is_blocked_command("model"));
    }

    #[test]
    fn react_requests_name_one_row_and_a_plain_emoji() {
        assert_eq!(
            validate_react(Some(7), None, Some(" 👍 ")).unwrap(),
            (ReactTarget::Row(7), Some("👍".into()))
        );
        assert_eq!(
            validate_react(None, Some("assistant"), None).unwrap(),
            (ReactTarget::Newest("assistant"), None)
        );
        // A ZWJ family and a flag are single reactions.
        assert!(validate_react(Some(1), None, Some("👨‍👩‍👧‍👦")).is_ok());
        assert!(validate_react(Some(1), None, Some("🇳🇱")).is_ok());
        for bad in [
            validate_react(None, None, Some("👍")),
            validate_react(Some(7), Some("user"), Some("👍")),
            validate_react(Some(0), None, Some("👍")),
            validate_react(Some(-3), None, Some("👍")),
            validate_react(None, Some("tool"), Some("👍")),
            validate_react(None, Some("system"), None),
            validate_react(Some(1), None, Some("   ")),
            validate_react(Some(1), None, Some("")),
            validate_react(Some(1), None, Some("👍 👎")),
            validate_react(Some(1), None, Some("a\u{7}")),
            validate_react(Some(1), None, Some(&"x".repeat(MAX_EMOJI_CHARS + 1))),
        ] {
            assert!(matches!(bad, Err(HermesError::InvalidInput(_))), "{bad:?}");
        }
        assert!(validate_react(Some(1), None, Some(&"x".repeat(MAX_EMOJI_CHARS))).is_ok());
    }

    #[test]
    fn message_bounds() {
        assert!(validate_message("   ").is_err());
        assert!(validate_message(&"x".repeat(MAX_MESSAGE_CHARS + 1)).is_err());
        assert_eq!(validate_message(" hi ").unwrap(), "hi");
        assert!(validate_title("ok").is_ok());
        assert!(validate_title("bad\ntitle").is_err());
        assert!(validate_client_id("abc-123").is_ok());
        assert!(validate_client_id("abc 123").is_err());
    }
}
