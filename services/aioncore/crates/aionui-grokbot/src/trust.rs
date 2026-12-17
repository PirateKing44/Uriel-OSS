//! Deciding whether a debugger socket really is Grok Bot's.
//!
//! Commanding Grok Bot means talking to the Chrome DevTools Protocol, which has
//! no authentication of its own. Before Uriel types the user's text into a
//! debugger socket it checks, as far as Chromium allows, that the socket
//! belongs to the Grok Bot app:
//!
//! - the port is a random free loopback port picked when Uriel relaunches the
//!   app ([`pick_control_port`]), not a fixed, guessable one;
//! - every process listening on that port is the Grok Bot process named by
//!   the app's own `SingletonLock`, and that process runs the Grok Bot app
//!   bundle's executable ([`verify_listener`]);
//! - a page's `webSocketDebuggerUrl` is followed only when it points back at
//!   the same loopback port ([`is_loopback_debugger_url`]).
//!
//! Remaining risk, which no check here can remove: while control is on, the
//! debugger port is open to every process on this machine that can reach
//! loopback (Uriel's own agent processes and other macOS users included), and
//! any of them can attach to Grok Bot and act in its window as the user.
//! Chromium offers no authenticated alternative for a separately launched
//! app. Control is therefore opt-in, and switching the Grok Bot integration
//! off closes the port (`GrokBotService::set_enabled`).

use std::net::{Ipv4Addr, SocketAddrV4, TcpListener};
use std::path::{Path, PathBuf};
use std::time::Duration;

use crate::control::ControlError;

/// The listener lookup is one `lsof` run; it answers in well under a second.
const LSOF_TIMEOUT: Duration = Duration::from_secs(5);
/// Absolute, so a `PATH` entry cannot stand in for it.
const LSOF: &str = "/usr/sbin/lsof";
/// The app bundle's main executable, wherever the bundle is installed.
const EXECUTABLE_SUFFIX: &str = "Grok Bot.app/Contents/MacOS/Grok Bot";

/// A free loopback port for `--remote-debugging-port`, chosen by the OS.
pub fn pick_control_port() -> Result<u16, ControlError> {
    let listener = TcpListener::bind(SocketAddrV4::new(Ipv4Addr::LOCALHOST, 0))?;
    Ok(listener.local_addr()?.port())
}

/// `ws://127.0.0.1:<port>/…` or `ws://[::1]:<port>/…`, and nothing else: no
/// other host, no other port, no TLS hop to somewhere else.
pub fn is_loopback_debugger_url(url: &str, port: u16) -> bool {
    let Some(rest) = url.strip_prefix("ws://") else {
        return false;
    };
    let authority = rest.split('/').next().unwrap_or_default();
    if authority.len() == rest.len() || authority.contains('@') {
        return false; // no path, or userinfo smuggled in front of the host
    }
    authority == format!("127.0.0.1:{port}") || authority == format!("[::1]:{port}")
}

/// The Grok Bot app bundle's main executable.
pub fn is_grok_bot_executable(path: &Path) -> bool {
    path.is_absolute() && path.to_str().is_some_and(|path| path.ends_with(EXECUTABLE_SUFFIX))
}

/// Process ids in `lsof -F p` output (`p<pid>` lines; other fields ignored).
pub fn parse_lsof_pids(output: &str) -> Vec<u32> {
    let mut pids: Vec<u32> = output
        .lines()
        .filter_map(|line| line.strip_prefix('p'))
        .filter_map(|pid| pid.trim().parse().ok())
        .collect();
    pids.sort_unstable();
    pids.dedup();
    pids
}

/// Every process listening on TCP `port` that this user can see.
pub async fn listener_pids(port: u16) -> Result<Vec<u32>, ControlError> {
    let port_filter = format!("-iTCP:{port}");
    let mut command = aionui_runtime::Builder::clean_cli(LSOF);
    command.args(["-nP", port_filter.as_str(), "-sTCP:LISTEN", "-Fp"]);
    let output = tokio::time::timeout(LSOF_TIMEOUT, command.output())
        .await
        .map_err(|_| ControlError::Untrusted("listing the debugger port's owner timed out".into()))??;
    // `lsof` exits 1 when nothing matches; that is an empty answer, not a failure.
    Ok(parse_lsof_pids(&String::from_utf8_lossy(&output.stdout)))
}

/// Path of the executable `pid` runs.
#[cfg(target_os = "macos")]
pub fn executable_path(pid: u32) -> Option<PathBuf> {
    use std::os::unix::ffi::OsStringExt;
    let pid = libc::c_int::try_from(pid).ok()?;
    let mut buffer = vec![0u8; libc::PROC_PIDPATHINFO_MAXSIZE as usize];
    // SAFETY: the buffer is writable and exactly as long as the size passed.
    let len = unsafe { libc::proc_pidpath(pid, buffer.as_mut_ptr().cast(), buffer.len() as u32) };
    if len <= 0 {
        return None;
    }
    buffer.truncate(len as usize);
    Some(PathBuf::from(std::ffi::OsString::from_vec(buffer)))
}

/// Grok Bot is a macOS app; elsewhere nothing can be confirmed, so nothing is.
#[cfg(not(target_os = "macos"))]
pub fn executable_path(_pid: u32) -> Option<PathBuf> {
    None
}

/// Refuse the socket unless every listener on `port` is `app_pid` and
/// `app_pid` runs the Grok Bot app.
pub async fn verify_listener(app_pid: u32, port: u16) -> Result<(), ControlError> {
    let listeners = listener_pids(port).await?;
    if listeners.is_empty() || listeners.iter().any(|pid| *pid != app_pid) {
        tracing::warn!(
            port,
            app_pid,
            ?listeners,
            "grokbot: debugger port is not held by Grok Bot"
        );
        return Err(ControlError::Untrusted(format!(
            "port {port} is not held by the Grok Bot app"
        )));
    }
    match executable_path(app_pid) {
        Some(path) if is_grok_bot_executable(&path) => Ok(()),
        path => {
            tracing::warn!(app_pid, ?path, "grokbot: debugger port owner is not the Grok Bot app");
            Err(ControlError::Untrusted(format!(
                "process {app_pid} is not the Grok Bot app"
            )))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_same_port_loopback_debugger_urls_are_followed() {
        let ok = [
            "ws://127.0.0.1:41234/devtools/page/ABC",
            "ws://[::1]:41234/devtools/page/ABC",
        ];
        for url in ok {
            assert!(is_loopback_debugger_url(url, 41234), "{url}");
        }
        let refused = [
            "ws://127.0.0.1:41235/devtools/page/ABC",
            "ws://127.0.0.1:41234",
            "wss://127.0.0.1:41234/devtools/page/ABC",
            "ws://localhost:41234/devtools/page/ABC",
            "ws://evil.example:41234/devtools/page/ABC",
            "ws://127.0.0.1.evil.example:41234/devtools/page/ABC",
            "ws://user@127.0.0.1:41234/devtools/page/ABC",
            "ws://127.0.0.1:41234@evil.example/devtools/page/ABC",
            "ws://10.0.0.1:41234/devtools/page/ABC",
            "http://127.0.0.1:41234/devtools/page/ABC",
            "",
        ];
        for url in refused {
            assert!(!is_loopback_debugger_url(url, 41234), "{url}");
        }
    }

    #[test]
    fn only_the_app_bundles_executable_counts() {
        assert!(is_grok_bot_executable(Path::new(
            "/Applications/Grok Bot.app/Contents/MacOS/Grok Bot"
        )));
        assert!(is_grok_bot_executable(Path::new(
            "/Users/someone/Applications/Grok Bot.app/Contents/MacOS/Grok Bot"
        )));
        for path in [
            "/Applications/Grok Bot.app/Contents/Frameworks/Grok Bot Helper.app/Contents/MacOS/Grok Bot Helper",
            "/tmp/Grok Bot",
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "Grok Bot.app/Contents/MacOS/Grok Bot",
            "/usr/bin/python3",
        ] {
            assert!(!is_grok_bot_executable(Path::new(path)), "{path}");
        }
    }

    #[test]
    fn lsof_pid_fields_are_read() {
        assert_eq!(parse_lsof_pids("p4390\nf34\n"), vec![4390]);
        assert_eq!(parse_lsof_pids("p12\nf3\np9\nf4\np12\nf5\n"), vec![9, 12]);
        assert!(parse_lsof_pids("").is_empty());
        assert!(parse_lsof_pids("pnot-a-pid\n").is_empty());
    }

    #[test]
    fn picked_ports_are_free_and_vary() {
        let ports: std::collections::HashSet<u16> = (0..8).map(|_| pick_control_port().unwrap()).collect();
        assert!(ports.iter().all(|port| *port > 0));
        assert!(ports.len() > 1, "the OS should not hand out one fixed port");
        let port = *ports.iter().next().unwrap();
        TcpListener::bind(SocketAddrV4::new(Ipv4Addr::LOCALHOST, port)).expect("the picked port is bindable");
    }

    /// A process that is not Grok Bot holding the port (here: this test) is
    /// refused, both when it claims Grok Bot's pid and when it is the pid.
    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn a_squatter_on_the_port_is_refused() {
        let listener = TcpListener::bind(SocketAddrV4::new(Ipv4Addr::LOCALHOST, 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        let me = std::process::id();
        assert_eq!(listener_pids(port).await.unwrap(), vec![me], "lsof finds the listener");

        // The port's owner is not the app's pid.
        let error = verify_listener(me + 1, port).await.unwrap_err();
        assert_eq!(error.code(), "GROKBOT_CONTROL_UNTRUSTED");
        // The owner is the named pid, but it is not the Grok Bot executable.
        let error = verify_listener(me, port).await.unwrap_err();
        assert_eq!(error.code(), "GROKBOT_CONTROL_UNTRUSTED");
        assert!(executable_path(me).is_some_and(|path| path.is_absolute()));

        // Nobody listening is refused too.
        drop(listener);
        assert!(verify_listener(me, port).await.is_err());
    }
}
