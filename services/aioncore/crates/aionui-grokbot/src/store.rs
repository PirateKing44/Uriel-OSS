//! Reader for Grok Bot's replica store.
//!
//! Discovery rule that matters: **the filename is the key**. Grok Bot names each
//! replica file with the base32 (RFC 4648, lowercased, unpadded) encoding of its
//! persistence key, and writes plain JSON into it. Keys are account-scoped, e.g.
//!
//! ```text
//! sand.client.slice.account.auth0%7Cuser_01JK…/roster.last-roster
//! ```
//!
//! so we locate entries by decoded-key **suffix**, newest writer wins when the
//! user has more than one account signed in.

use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::Value;

use crate::domain::GrokBotError;

/// Key suffixes we know about. Kept next to the reader so drift is one-file obvious.
pub mod keys {
    pub const ROSTER: &str = "roster.last-roster";
    pub const SECTIONS: &str = "sidebar.last-sections";
    pub const SELECTION: &str = "selection.last-agent";
    pub const TRANSCRIPT_PREFIX: &str = "transcript.replicas.";
    pub const SEND_JOURNAL: &str = "send-journal";
}

pub(crate) const B32_ALPHABET: &[u8; 32] = b"abcdefghijklmnopqrstuvwxyz234567";

/// One replica entry on disk.
#[derive(Debug, Clone)]
pub struct Leaf {
    pub key: String,
    pub path: PathBuf,
    pub len: u64,
    pub modified_ms: i64,
}

impl Leaf {
    /// Cheap identity used for change detection and client-side fingerprinting.
    pub fn identity(&self) -> String {
        format!("{}@{}", self.len, self.modified_ms)
    }
}

/// Handle onto the replica store directory.
#[derive(Debug, Clone)]
pub struct Store {
    dir: PathBuf,
    app_support: PathBuf,
}

impl Store {
    /// Default location, overridable for tests and non-standard installs.
    pub fn locate() -> Self {
        if let Some(dir) = std::env::var_os("AION_GROKBOT_STORE_DIR") {
            let dir = PathBuf::from(dir);
            let app_support = dir.parent().map(Path::to_path_buf).unwrap_or_else(|| dir.clone());
            return Self { dir, app_support };
        }
        let app_support = dirs::home_dir()
            .unwrap_or_else(|| PathBuf::from("."))
            .join("Library/Application Support/Grok Bot");
        Self {
            dir: app_support.join("sand-client-persistence"),
            app_support,
        }
    }

    pub fn at(dir: impl Into<PathBuf>) -> Self {
        let dir = dir.into();
        let app_support = dir.parent().map(Path::to_path_buf).unwrap_or_else(|| dir.clone());
        Self { dir, app_support }
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    pub fn app_support(&self) -> &Path {
        &self.app_support
    }

    /// Electron writes the debug port here on launch, but only when started with
    /// `--remote-debugging-port`. Absent means "mirrorable, not commandable".
    pub fn devtools_port_file(&self) -> PathBuf {
        self.app_support.join("DevToolsActivePort")
    }

    /// Electron single-instance lock. Symlink target ends in `-<pid>`.
    pub fn singleton_lock(&self) -> PathBuf {
        self.app_support.join("SingletonLock")
    }

    pub fn exists(&self) -> bool {
        self.dir.is_dir()
    }

    /// Every readable replica entry, key decoded. Unreadable names are skipped:
    /// a future Grok Bot key must never break the mirror.
    pub fn entries(&self) -> Result<Vec<Leaf>, GrokBotError> {
        if !self.exists() {
            return Err(GrokBotError::StoreMissing(self.dir.display().to_string()));
        }
        let mut leaves = Vec::new();
        for entry in std::fs::read_dir(&self.dir)? {
            let entry = entry?;
            let path = entry.path();
            if path.extension().and_then(|e| e.to_str()) != Some("blob") {
                continue;
            }
            let Some(stem) = path.file_stem().and_then(|s| s.to_str()) else {
                continue;
            };
            let Some(key) = decode_base32(stem) else {
                continue;
            };
            let meta = entry.metadata()?;
            let modified_ms = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0);
            leaves.push(Leaf {
                key,
                path,
                len: meta.len(),
                modified_ms,
            });
        }
        Ok(leaves)
    }

    /// Newest entry whose key ends with `marker` (multi-account safe).
    pub fn find(&self, marker: &str) -> Result<Option<Leaf>, GrokBotError> {
        let mut matches: Vec<Leaf> = self
            .entries()?
            .into_iter()
            .filter(|leaf| leaf.key.ends_with(marker))
            .collect();
        matches.sort_by_key(|leaf| leaf.modified_ms);
        Ok(matches.pop())
    }

    pub fn read_json(&self, leaf: &Leaf) -> Result<Value, GrokBotError> {
        let raw = std::fs::read_to_string(&leaf.path)?;
        serde_json::from_str(&raw).map_err(|source| GrokBotError::Malformed {
            path: leaf.path.display().to_string(),
            source,
        })
    }

    /// Read a key by suffix, if Grok Bot has written it yet. Returns the
    /// *payload*: replica files are `{"schemaVersion":N,"value":…}` envelopes and
    /// no caller should have to know that.
    pub fn read_key(&self, marker: &str) -> Result<Option<(Leaf, Value)>, GrokBotError> {
        let Some(leaf) = self.find(marker)? else {
            return Ok(None);
        };
        let value = unwrap_envelope(self.read_json(&leaf)?);
        Ok(Some((leaf, value)))
    }

    /// The signed-in slice, e.g. `auth0%7Cuser_01JK…`, for surfacing account drift.
    pub fn account_slot(&self) -> Result<Option<String>, GrokBotError> {
        let Some(leaf) = self.find(keys::ROSTER)? else {
            return Ok(None);
        };
        Ok(account_slot_of(&leaf.key))
    }
}

/// Replica files wrap the payload: `{"schemaVersion": N, "value": …}`.
///
/// We unwrap when the file looks like nothing but an envelope, so a payload that
/// legitimately owns a `value` field of its own is not clobbered. Recognised
/// envelope metadata is listed explicitly rather than guessed at.
pub fn unwrap_envelope(mut value: Value) -> Value {
    const ENVELOPE_KEYS: [&str; 5] = ["schemaVersion", "value", "persistedAt", "epochHint", "updatedAt"];
    let Some(map) = value.as_object() else {
        return value;
    };
    let is_envelope = map.contains_key("value") && map.keys().all(|key| ENVELOPE_KEYS.contains(&key.as_str()));
    if is_envelope { value["value"].take() } else { value }
}

/// `sand.client.slice.account.auth0%7Cuser_X.roster.last-roster`
/// → `roster.last-roster`. A key with no account scope is returned unchanged.
pub fn key_tail(key: &str) -> &str {
    match key.split_once(".account.") {
        Some((_, rest)) => rest.split_once('.').map(|(_, tail)| tail).unwrap_or(rest),
        None => key,
    }
}

/// `sand.client.slice.account.auth0%7Cuser_X.roster.last-roster` → `auth0%7Cuser_X`.
pub fn account_slot_of(key: &str) -> Option<String> {
    let (_, rest) = key.split_once(".account.")?;
    rest.split_once('.').map(|(slot, _)| slot.to_string())
}

/// RFC 4648 base32, lowercased, unpadded. Hand-rolled so the crate needs no dep.
pub fn decode_base32(input: &str) -> Option<String> {
    let mut out = Vec::with_capacity(input.len() * 5 / 8);
    let mut buffer: u32 = 0;
    let mut bits: u32 = 0;
    for byte in input.bytes() {
        let byte = byte.to_ascii_lowercase();
        if byte == b'=' {
            continue;
        }
        let value = B32_ALPHABET.iter().position(|&c| c == byte)? as u32;
        buffer = (buffer << 5) | value;
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            out.push((buffer >> bits) as u8);
        }
    }
    // Non-UTF8 decodes are still useful, so don't reject them.
    Some(String::from_utf8_lossy(&out).into_owned())
}

/// RFC 4648 base32, lowercased, unpadded: how Grok Bot names a key's file.
/// Tests only; the crate never writes the store.
#[cfg(test)]
pub(crate) fn encode_base32(input: &str) -> String {
    let mut out = String::new();
    let (mut buffer, mut bits) = (0u32, 0u32);
    for byte in input.bytes() {
        buffer = (buffer << 8) | byte as u32;
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            out.push(B32_ALPHABET[((buffer >> bits) & 31) as usize] as char);
        }
    }
    if bits > 0 {
        out.push(B32_ALPHABET[((buffer << (5 - bits)) & 31) as usize] as char);
    }
    out
}

/// mtime in epoch ms. Used by the phase-2 watcher to order writers.
#[allow(dead_code)]
pub(crate) fn modified_ms(path: &Path) -> i64 {
    std::fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or_else(|| {
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0)
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_rfc4648_vectors() {
        assert_eq!(decode_base32("mzxw6").as_deref(), Some("foo"));
        assert_eq!(decode_base32("mzxw6ytboi").as_deref(), Some("foobar"));
        assert_eq!(decode_base32("MZXW6===").as_deref(), Some("foo"));
    }

    #[test]
    fn rejects_non_alphabet() {
        assert!(decode_base32("mzxw01").is_none()); // 0, 1, 8, 9 are not base32
    }

    #[test]
    fn key_tail_splits_account_scope() {
        let key = "sand.client.slice.account.auth0%7Cuser_01JK.roster.last-roster";
        assert_eq!(key_tail(key), "roster.last-roster");
        assert_eq!(key_tail("send-journal"), "send-journal");
    }

    #[test]
    fn account_slot_reads_between_markers() {
        let key = "sand.client.slice.account.auth0%7Cuser_01JK.transcript.replicas.abc";
        assert_eq!(account_slot_of(key).as_deref(), Some("auth0%7Cuser_01JK"));
        assert_eq!(account_slot_of("send-journal"), None);
    }
}
