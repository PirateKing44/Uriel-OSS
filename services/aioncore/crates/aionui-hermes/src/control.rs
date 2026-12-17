//! Hermes gateway control socket: discovery and WebSocket tickets.
//!
//! Contract: `website/docs/developer-guide/gateway-internals.md` §"Local control
//! socket: public client contract" in the Hermes checkout (verified 2026-11-19
//! against install `77458ec9416`). One connection carries one JSON line each way.
//! The socket is a same-user Unix socket, never a TCP port, and every rendezvous
//! file is checked for owner and mode before it is trusted.

use std::os::unix::fs::{FileTypeExt, MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::UnixStream;

use crate::domain::HermesError;

const SOCKET_FILENAME: &str = "gateway.sock";
const POINTER_FILENAME: &str = "gateway.sock.path";
const MAX_POINTER_BYTES: u64 = 4096;
const MAX_REPLY_BYTES: usize = 512 * 1024;
const CALL_TIMEOUT: Duration = Duration::from_secs(5);
/// The capability every canonical shared gateway advertises; without it the
/// socket is an older or different backend.
pub const REQUIRED_CAPABILITY: &str = "session-authority-v1";

/// Where `/api/ws` lives for one gateway instance.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Endpoint {
    pub ws_url: String,
    pub ws_protocol: String,
    pub ticket_protocol_prefix: String,
    pub profile_id: String,
    pub instance_id: String,
    #[serde(default)]
    pub code_sha: Option<String>,
    #[serde(default)]
    pub capabilities: Vec<String>,
}

/// The `resolve-profile` verdict.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Verdict {
    pub state: String,
    #[serde(default)]
    pub reason_code: Option<String>,
    #[serde(default)]
    pub detail: Option<String>,
    #[serde(default)]
    pub attachable: bool,
    #[serde(default)]
    pub update_fenced: bool,
    #[serde(default)]
    pub message: Option<String>,
    #[serde(default)]
    pub endpoint: Option<Endpoint>,
    #[serde(default)]
    pub install_code_sha: Option<String>,
}

impl Verdict {
    /// The running gateway outlived a `hermes update`.
    pub fn code_skew(&self) -> bool {
        match (&self.endpoint, &self.install_code_sha) {
            (Some(ep), Some(installed)) => ep.code_sha.as_deref().is_some_and(|sha| sha != installed),
            _ => false,
        }
    }
}

/// A discovery result: the socket that answered and its verdict.
#[derive(Debug, Clone)]
pub struct Resolution {
    pub socket: PathBuf,
    pub verdict: Verdict,
}

/// A single-use WebSocket credential. Never logged: `Debug` is redacted.
pub struct Ticket(String);

impl Ticket {
    pub fn expose(&self) -> &str {
        &self.0
    }
}

impl std::fmt::Debug for Ticket {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Ticket(<redacted>)")
    }
}

enum Located {
    Socket(PathBuf),
    Absent,
}

fn euid() -> u32 {
    // SAFETY: geteuid has no preconditions and cannot fail.
    unsafe { libc::geteuid() }
}

fn refuse(what: &str) -> HermesError {
    HermesError::Rendezvous(what.to_string())
}

/// `hermes-gw-<sha256 of the canonical home, 16 hex>`, as
/// `gateway/control_socket.py::_home_hash` computes it (normcase is identity on POSIX).
pub fn home_hash(canonical_home: &Path) -> String {
    let digest = Sha256::digest(canonical_home.to_string_lossy().as_bytes());
    hex::encode(digest)[..16].to_string()
}

fn check_socket(path: &Path, uid: u32) -> Result<Located, HermesError> {
    let meta = match std::fs::symlink_metadata(path) {
        Ok(meta) => meta,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(Located::Absent),
        Err(_) => return Err(refuse("socket is not readable")),
    };
    if !meta.file_type().is_socket() || meta.uid() != uid || meta.mode() & 0o077 != 0 {
        return Err(refuse("socket owner or mode is wrong"));
    }
    Ok(Located::Socket(path.to_path_buf()))
}

/// Find the control socket for one candidate home, enforcing the contract's
/// POSIX checks. `Absent` means "try the next candidate"; an error means stop.
fn locate(candidate: &Path, uid: u32) -> Result<Located, HermesError> {
    let dir = match std::fs::symlink_metadata(candidate) {
        Ok(meta) => meta,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(Located::Absent),
        Err(_) => return Err(refuse("home is not readable")),
    };
    if !dir.is_dir() || dir.uid() != uid || dir.mode() & 0o022 != 0 {
        return Err(refuse("home owner or mode is wrong"));
    }

    match check_socket(&candidate.join(SOCKET_FILENAME), uid)? {
        Located::Socket(path) => return Ok(Located::Socket(path)),
        Located::Absent => {}
    }

    let pointer = candidate.join(POINTER_FILENAME);
    let meta = match std::fs::symlink_metadata(&pointer) {
        Ok(meta) => meta,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(Located::Absent),
        Err(_) => return Err(refuse("socket pointer is not readable")),
    };
    if !meta.file_type().is_file()
        || meta.uid() != uid
        || meta.mode() & 0o777 != 0o600
        || meta.len() > MAX_POINTER_BYTES
    {
        return Err(refuse("socket pointer owner or mode is wrong"));
    }
    let text = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW)
        .open(&pointer)
        .and_then(std::io::read_to_string)
        .map_err(|_| refuse("socket pointer is not readable"))?;
    let target = PathBuf::from(text.trim().trim_start_matches('\u{feff}'));
    let expected_tail = Path::new(&format!("hermes-gw-{}", home_hash(candidate))).join("control.sock");
    if !target.is_absolute() || !target.ends_with(&expected_tail) {
        return Err(refuse("socket pointer target is not this home's"));
    }
    let Some(parent) = target.parent() else {
        return Err(refuse("socket pointer target has no directory"));
    };
    match std::fs::symlink_metadata(parent) {
        Ok(meta) if meta.is_dir() && meta.uid() == uid && meta.mode() & 0o777 == 0o700 => {}
        Ok(_) => return Err(refuse("socket directory owner or mode is wrong")),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(Located::Absent),
        Err(_) => return Err(refuse("socket directory is not readable")),
    }
    check_socket(&target, uid)
}

/// Outcome of one control-socket call. `Refused` (connection refused / gone)
/// means a crashed gateway's leftover and is "try the next candidate".
enum CallOutcome {
    Reply(Value),
    Refused,
}

async fn call_raw(socket: &Path, verb: &str, params: Value) -> Result<CallOutcome, HermesError> {
    let fut = async {
        let mut stream = match UnixStream::connect(socket).await {
            Ok(stream) => stream,
            Err(err)
                if matches!(
                    err.kind(),
                    std::io::ErrorKind::ConnectionRefused | std::io::ErrorKind::NotFound
                ) =>
            {
                return Ok(CallOutcome::Refused);
            }
            Err(_) => {
                return Err(HermesError::GatewayUnavailable(
                    "Hermes control socket is unreachable".into(),
                ));
            }
        };
        let mut line = serde_json::to_vec(&json!({"protocol": 1, "id": 1, "verb": verb, "params": params}))
            .map_err(|e| HermesError::Protocol(e.to_string()))?;
        line.push(b'\n');
        stream
            .write_all(&line)
            .await
            .map_err(|_| HermesError::GatewayUnavailable("Hermes control socket closed".into()))?;
        let mut reader = BufReader::new(stream).take(MAX_REPLY_BYTES as u64);
        let mut reply = String::new();
        reader
            .read_line(&mut reply)
            .await
            .map_err(|_| HermesError::GatewayUnavailable("Hermes control socket closed".into()))?;
        if !reply.ends_with('\n') {
            return Err(HermesError::Protocol("control reply was truncated".into()));
        }
        serde_json::from_str(&reply)
            .map(CallOutcome::Reply)
            .map_err(|e| HermesError::Protocol(format!("control reply is not JSON: {e}")))
    };
    tokio::time::timeout(CALL_TIMEOUT, fut)
        .await
        .map_err(|_| HermesError::Timeout)?
}

/// `{"ok": true, "result": …}` → result; `{"ok": false, "error": …}` → refusal.
fn unwrap_reply(reply: Value) -> Result<Value, HermesError> {
    if reply.get("ok").and_then(Value::as_bool) == Some(true) {
        return Ok(reply.get("result").cloned().unwrap_or(Value::Null));
    }
    let error = reply
        .get("error")
        .and_then(Value::as_str)
        .unwrap_or("control call refused");
    Err(HermesError::Refused(error.to_string()))
}

/// Discover the gateway serving `home`: the profile's own socket first, then
/// (for a named profile) the root multiplexer. `Ok(None)` means no gateway runs.
pub async fn resolve(root: &Path, home: &Path) -> Result<Option<Resolution>, HermesError> {
    let uid = euid();
    let mut candidates = vec![home.to_path_buf()];
    if home != root {
        candidates.push(root.to_path_buf());
    }
    for candidate in &candidates {
        let Located::Socket(socket) = locate(candidate, uid)? else {
            continue;
        };
        let params = json!({"home": home.to_string_lossy()});
        let CallOutcome::Reply(reply) = call_raw(&socket, "resolve-profile", params).await? else {
            continue;
        };
        let verdict: Verdict = serde_json::from_value(unwrap_reply(reply)?)
            .map_err(|e| HermesError::Protocol(format!("resolve-profile reply: {e}")))?;
        if candidate == home && home != root && verdict.reason_code.as_deref() == Some("profile_mismatch") {
            continue;
        }
        return Ok(Some(Resolution { socket, verdict }));
    }
    Ok(None)
}

/// Mint a single-use, 30-second WebSocket ticket on the socket that resolved
/// the endpoint, and check the reply is bound to that profile and instance.
pub async fn mint_ticket(socket: &Path, endpoint: &Endpoint) -> Result<Ticket, HermesError> {
    let params = json!({
        "profile_id": endpoint.profile_id,
        "instance_id": endpoint.instance_id,
        "purpose": "interactive",
    });
    let CallOutcome::Reply(reply) = call_raw(socket, "session-ticket", params).await? else {
        return Err(HermesError::GatewayUnavailable("Hermes gateway stopped".into()));
    };
    let result = unwrap_reply(reply)?;
    let echoed = |key: &str| result.get(key).and_then(Value::as_str);
    if echoed("profile_id") != Some(endpoint.profile_id.as_str())
        || echoed("instance_id") != Some(endpoint.instance_id.as_str())
        || result.get("runtime_protocol").and_then(Value::as_i64) != Some(1)
    {
        return Err(HermesError::Protocol(
            "ticket reply is not bound to this gateway".into(),
        ));
    }
    let ticket = echoed("ticket")
        .filter(|t| !t.is_empty())
        .ok_or_else(|| HermesError::Protocol("ticket reply has no ticket".into()))?;
    Ok(Ticket(ticket.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;
    use tokio::net::UnixListener;

    fn private_dir() -> tempfile::TempDir {
        let dir = tempfile::tempdir().unwrap();
        std::fs::set_permissions(dir.path(), std::fs::Permissions::from_mode(0o700)).unwrap();
        dir
    }

    /// One-shot fake control socket answering each connection with `reply(request)`.
    fn serve(path: &Path, reply: impl Fn(Value) -> Value + Send + 'static) {
        let listener = UnixListener::bind(path).unwrap();
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600)).unwrap();
        tokio::spawn(async move {
            while let Ok((stream, _)) = listener.accept().await {
                let (read, mut write) = stream.into_split();
                let mut line = String::new();
                BufReader::new(read).read_line(&mut line).await.unwrap();
                let answer = reply(serde_json::from_str(&line).unwrap());
                write.write_all(format!("{answer}\n").as_bytes()).await.unwrap();
            }
        });
    }

    fn endpoint() -> Value {
        json!({"ws_url": "ws://127.0.0.1:1/api/ws", "ws_protocol": "hermes-gateway-v1",
               "ticket_protocol_prefix": "hermes-gateway-ticket.", "profile_id": "/p", "instance_id": "i1",
               "code_sha": "a", "capabilities": [REQUIRED_CAPABILITY]})
    }

    #[test]
    fn home_hash_matches_python() {
        // Reference value from Python, the same way `gateway/control_socket.py::_home_hash` computes it:
        // python3 -c "import hashlib;print(hashlib.sha256(b'/Users/example/.hermes').hexdigest()[:16])"
        assert_eq!(home_hash(Path::new("/Users/example/.hermes")), "f5531c8b5456f8e8");
    }

    #[test]
    fn ticket_debug_is_redacted() {
        assert_eq!(format!("{:?}", Ticket("secret".into())), "Ticket(<redacted>)");
    }

    #[test]
    fn world_writable_home_is_refused() {
        let dir = private_dir();
        std::fs::set_permissions(dir.path(), std::fs::Permissions::from_mode(0o777)).unwrap();
        assert!(matches!(locate(dir.path(), euid()), Err(HermesError::Rendezvous(_))));
    }

    #[test]
    fn loose_pointer_is_refused_and_missing_is_absent() {
        let dir = private_dir();
        assert!(matches!(locate(dir.path(), euid()), Ok(Located::Absent)));
        let pointer = dir.path().join(POINTER_FILENAME);
        std::fs::write(&pointer, "/tmp/elsewhere/control.sock").unwrap();
        std::fs::set_permissions(&pointer, std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(matches!(locate(dir.path(), euid()), Err(HermesError::Rendezvous(_))));
        std::fs::set_permissions(&pointer, std::fs::Permissions::from_mode(0o600)).unwrap();
        // Right mode, wrong target: a pointer at another home's socket is refused.
        assert!(matches!(locate(dir.path(), euid()), Err(HermesError::Rendezvous(_))));
    }

    #[test]
    fn regular_file_posing_as_socket_is_refused() {
        let dir = private_dir();
        let fake = dir.path().join(SOCKET_FILENAME);
        std::fs::write(&fake, "").unwrap();
        std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o600)).unwrap();
        assert!(matches!(locate(dir.path(), euid()), Err(HermesError::Rendezvous(_))));
    }

    #[tokio::test]
    async fn resolves_and_mints_a_bound_ticket() {
        let dir = private_dir();
        let home = dir.path().canonicalize().unwrap();
        serve(&home.join(SOCKET_FILENAME), |req| match req["verb"].as_str() {
            Some("resolve-profile") => json!({"ok": true, "protocol": 1, "id": 1, "result": {
                "state": "ready", "attachable": true, "update_fenced": false,
                "endpoint": endpoint(), "install_code_sha": "b"}}),
            Some("session-ticket") => {
                assert_eq!(req["params"]["purpose"], "interactive");
                json!({"ok": true, "result": {"profile_id": "/p", "instance_id": "i1", "runtime_protocol": 1, "ticket": "t"}})
            }
            _ => json!({"ok": false, "error": "unknown verb"}),
        });
        let resolution = resolve(&home, &home).await.unwrap().expect("socket answers");
        assert!(resolution.verdict.attachable);
        assert!(resolution.verdict.code_skew());
        let endpoint = resolution.verdict.endpoint.clone().unwrap();
        let ticket = mint_ticket(&resolution.socket, &endpoint).await.unwrap();
        assert_eq!(ticket.expose(), "t");
    }

    #[tokio::test]
    async fn ticket_for_another_instance_is_rejected() {
        let dir = private_dir();
        let home = dir.path().canonicalize().unwrap();
        let socket = home.join(SOCKET_FILENAME);
        serve(
            &socket,
            |_| json!({"ok": true, "result": {"profile_id": "/p", "instance_id": "other", "runtime_protocol": 1, "ticket": "t"}}),
        );
        let endpoint: Endpoint = serde_json::from_value(endpoint()).unwrap();
        assert!(matches!(
            mint_ticket(&socket, &endpoint).await,
            Err(HermesError::Protocol(_))
        ));
    }

    #[tokio::test]
    async fn refusal_text_is_surfaced() {
        let dir = private_dir();
        let home = dir.path().canonicalize().unwrap();
        let socket = home.join(SOCKET_FILENAME);
        serve(
            &socket,
            |_| json!({"ok": false, "error": "PermissionError: stale runtime instance"}),
        );
        let endpoint: Endpoint = serde_json::from_value(endpoint()).unwrap();
        match mint_ticket(&socket, &endpoint).await {
            Err(HermesError::Refused(text)) => assert!(text.contains("stale runtime instance")),
            other => panic!("unexpected {other:?}"),
        }
    }

    #[tokio::test]
    async fn no_socket_means_no_gateway() {
        let dir = private_dir();
        let home = dir.path().canonicalize().unwrap();
        assert!(resolve(&home, &home).await.unwrap().is_none());
    }
}
