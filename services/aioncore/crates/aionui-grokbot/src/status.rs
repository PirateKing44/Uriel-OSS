//! Is Grok Bot running, and can we command it?
//!
//! Reading the replica works whatever the answer is, so the mirror degrades to
//! read-only instead of failing. Commanding needs two things: the app running
//! *with a debugger socket* (Electron only opens one when launched with
//! `--remote-debugging-port`), and a window to type into — the app happily keeps
//! running with zero windows, and with no window it exposes zero page targets.
//!
//! Nothing here persists a state machine. It is a probe.

use std::io::{Read, Write};
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4, TcpStream};
use std::time::Duration;

use aionui_process::{ObservedLiveness, probe};

use crate::store::Store;

const PROBE_TIMEOUT: Duration = Duration::from_millis(700);
/// Ceiling on a probe response body. `/json/list` is a few KB; this stops a
/// chatty port from making a status call unbounded.
const MAX_BODY: usize = 64 * 1024;

/// Identity marker confirmed before trusting a debug port, so the user's Chrome
/// squatting the same port is not mistaken for the app. `/json/version` always
/// reports a User-Agent carrying the product name, even with no windows.
const USER_AGENT_MARKER: &str = "GrokBot/";
/// A real page target, i.e. the app currently has a window.
const PAGE_TARGET: &str = "/devtools/page/";

#[derive(Debug, Clone, Default)]
pub struct ControlStatus {
    /// The Grok Bot app process is up.
    pub app_running: bool,
    /// Its pid, from the app's `SingletonLock`, while it is up.
    pub app_pid: Option<u32>,
    /// A live debugger socket answered *as Grok Bot*, so a send will land.
    pub controllable: bool,
    pub control_port: Option<u16>,
    /// The app has a window, so there is something to type into.
    pub window_present: bool,
    /// Why control is unavailable, ready to show in the UI.
    pub blocked_reason: Option<ControlBlocker>,
}

impl ControlStatus {
    fn blocked(reason: ControlBlocker, app_pid: Option<u32>) -> Self {
        Self {
            app_running: app_pid.is_some(),
            app_pid,
            controllable: false,
            control_port: None,
            window_present: false,
            blocked_reason: Some(reason),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ControlBlocker {
    /// The app is not up. Nothing to command.
    NotRunning,
    /// Running, but launched plainly, so Electron opened no debugger socket.
    NoControlPort,
    /// A port is advertised but something else owns it, or it is not Grok Bot.
    PortUnusable,
    /// Reachable, but the app has no window, so there is nothing to type into.
    NoWindow,
}

impl ControlBlocker {
    pub const fn code(self) -> &'static str {
        match self {
            Self::NotRunning => "GROKBOT_NOT_RUNNING",
            Self::NoControlPort => "GROKBOT_NO_CONTROL_PORT",
            Self::PortUnusable => "GROKBOT_PORT_UNUSABLE",
            Self::NoWindow => "GROKBOT_NO_WINDOW",
        }
    }

    /// The one-click fix a client should offer.
    pub const fn remedy(self) -> &'static str {
        match self {
            Self::NotRunning => "launch",
            Self::NoControlPort | Self::PortUnusable => "relaunch_with_control",
            Self::NoWindow => "open_window",
        }
    }
}

/// Probe the app and its debugger socket. Bounded: one symlink read, one file
/// read, and at most two short loopback round-trips.
///
/// This is a probe for the UI, not a trust decision: before any command is sent
/// the socket's owner is confirmed (`trust::verify_listener`).
pub fn probe_control(store: &Store) -> ControlStatus {
    let app_pid = singleton_pid(store).filter(|pid| {
        matches!(
            probe(*pid),
            ObservedLiveness::Alive { .. } | ObservedLiveness::EpermAlive
        )
    });

    if app_pid.is_none() {
        return ControlStatus::blocked(ControlBlocker::NotRunning, None);
    }

    let Some(port) = advertised_port(store) else {
        return ControlStatus::blocked(ControlBlocker::NoControlPort, app_pid);
    };

    let Some(version) = http_get(port, "/json/version") else {
        return ControlStatus::blocked(ControlBlocker::PortUnusable, app_pid);
    };
    if !version.contains(USER_AGENT_MARKER) {
        return ControlStatus::blocked(ControlBlocker::PortUnusable, app_pid);
    }

    let window_present = http_get(port, "/json/list").is_some_and(|targets| targets.contains(PAGE_TARGET));

    ControlStatus {
        app_running: true,
        app_pid,
        controllable: window_present,
        control_port: Some(port),
        window_present,
        blocked_reason: (!window_present).then_some(ControlBlocker::NoWindow),
    }
}

/// Electron's `SingletonLock` is a symlink whose target ends in `-<pid>`, e.g.
/// `example-host.local-4390`.
fn singleton_pid(store: &Store) -> Option<u32> {
    let target = std::fs::read_link(store.singleton_lock()).ok()?;
    target.file_name()?.to_str()?.rsplit_once('-')?.1.parse().ok()
}

/// Electron writes the debug port here on launch, but only when the flag was
/// passed. A stale file from an earlier launch is why we still probe the port.
fn advertised_port(store: &Store) -> Option<u16> {
    let raw = std::fs::read_to_string(store.devtools_port_file()).ok()?;
    raw.lines().next()?.trim().parse().ok()
}

/// Raw HTTP over loopback — one request, no client dependency.
///
/// The devtools endpoint answers chunked and keeps the socket open, so we read
/// until the body stops growing rather than waiting the timeout out.
pub(crate) fn http_get(port: u16, path: &str) -> Option<String> {
    let addr = SocketAddr::V4(SocketAddrV4::new(Ipv4Addr::LOCALHOST, port));
    let mut stream = TcpStream::connect_timeout(&addr, PROBE_TIMEOUT).ok()?;
    let _ = stream.set_read_timeout(Some(PROBE_TIMEOUT));
    let _ = stream.set_write_timeout(Some(PROBE_TIMEOUT));
    let request = format!("GET {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n");
    stream.write_all(request.as_bytes()).ok()?;

    let mut raw = Vec::new();
    let mut chunk = [0u8; 4096];
    while raw.len() < MAX_BODY {
        match stream.read(&mut chunk) {
            Ok(0) => break,
            Ok(read) => raw.extend_from_slice(&chunk[..read]),
            // A timeout is normal: the socket stays open after the body.
            Err(_) => break,
        }
    }
    (!raw.is_empty()).then(|| String::from_utf8_lossy(&raw).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn temp_store(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("grokbot-status-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn singleton_pid_reads_trailing_pid() {
        let dir = temp_store("lock");
        let store = Store::at(dir.join("sand-client-persistence"));
        std::fs::create_dir_all(store.dir()).unwrap();
        std::os::unix::fs::symlink("example-host.local-4390", store.singleton_lock()).unwrap();
        assert_eq!(singleton_pid(&store), Some(4390));
    }

    #[test]
    fn advertised_port_reads_first_line() {
        let dir = temp_store("port");
        let store = Store::at(dir.join("sand-client-persistence"));
        std::fs::create_dir_all(store.dir()).unwrap();
        std::fs::write(store.devtools_port_file(), "9334\n/devtools/browser/abc\n").unwrap();
        assert_eq!(advertised_port(&store), Some(9334));
    }

    #[test]
    fn a_port_nobody_listens_on_is_not_controllable() {
        let dir = temp_store("dead-port");
        let store = Store::at(dir.join("sand-client-persistence"));
        std::fs::create_dir_all(store.dir()).unwrap();
        std::os::unix::fs::symlink(format!("host-{}", std::process::id()), store.singleton_lock()).unwrap();
        std::fs::write(store.devtools_port_file(), "59999\n").unwrap();

        let status = probe_control(&store);
        assert!(status.app_running, "our own pid is alive");
        assert!(!status.controllable);
        assert_eq!(status.blocked_reason, Some(ControlBlocker::PortUnusable));
    }

    #[test]
    fn remedies_match_their_blockers() {
        assert_eq!(ControlBlocker::NotRunning.remedy(), "launch");
        assert_eq!(ControlBlocker::NoWindow.remedy(), "open_window");
        assert_eq!(ControlBlocker::NoControlPort.remedy(), "relaunch_with_control");
    }
}
