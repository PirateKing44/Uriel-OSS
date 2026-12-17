//! Commanding Grok Bot over the Chrome DevTools Protocol.
//!
//! Grok Bot's renderer talks to its cloud gateway itself — there is no "send
//! message" IPC method — so the honest command path is to drive the app's own
//! composer. That also means a send from Uriel behaves exactly like a human
//! keystroke: attachments, slash commands and model pickers keep working because
//! the app is doing the work, not us.
//!
//! Everything here is best-effort with verification. A send is never reported as
//! landed until the transcript replica confirms it, because a keystroke into a
//! window we cannot see is otherwise unfalsifiable.

use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use thiserror::Error;
use tokio::net::TcpStream;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream, connect_async};

use crate::status::http_get;
use crate::trust::is_loopback_debugger_url;

/// Single CDP call ceiling. Comfortably above a loopback round-trip, low enough
/// that a wedged debugger cannot hang a request.
const CALL_TIMEOUT: Duration = Duration::from_secs(5);
/// How long to wait for a window to appear after asking the app for one.
const WINDOW_WAIT: Duration = Duration::from_secs(4);
/// A click is a React round-trip; give the view a beat to actually change.
const VIEW_SETTLE: Duration = Duration::from_millis(600);
/// Creating a bot walks a dialog, so it may block well past a round-trip.
const CREATE_TIMEOUT: Duration = Duration::from_secs(20);
/// Reaching a message may scroll the app's virtualised transcript a page at a time.
const MESSAGE_ACTION_TIMEOUT: Duration = Duration::from_secs(20);
/// A file read goes to the bot's cloud box, so allow a slow link.
const FILE_READ_TIMEOUT: Duration = Duration::from_secs(60);
/// Bytes per devtools round-trip when pulling a file out of the page.
const FILE_CHUNK: usize = 1024 * 1024;

#[derive(Debug, Error)]
pub enum ControlError {
    #[error("Grok Bot is not commandable right now: {0}")]
    NotCommandable(String),
    #[error("no debugger page target appeared within {}s", WINDOW_WAIT.as_secs())]
    NoPageTarget,
    #[error("bot {0} is not in Grok Bot's sidebar")]
    AgentNotInSidebar(String),
    #[error("composer not found in Grok Bot's window")]
    NoComposer,
    #[error("could not focus bot {0} (view did not switch)")]
    ViewDidNotSwitch(String),
    #[error("could not create a bot: {0}")]
    CreateFailed(String),
    #[error("devtools: {0}")]
    Protocol(String),
    /// Boxed: `tungstenite::Error` is ~136 bytes, which would otherwise make every
    /// `Result<_, ControlError>` in this crate fat.
    #[error("devtools socket: {0}")]
    Socket(Box<tokio_tungstenite::tungstenite::Error>),
    #[error("devtools call timed out")]
    Timeout,
    /// Reading the store failed while confirming a send.
    #[error(transparent)]
    Store(#[from] crate::domain::GrokBotError),
    #[error("could not run a control command: {0}")]
    Io(#[from] std::io::Error),
    #[error("Grok Bot has no message {0} in this thread")]
    EntryNotFound(String),
    #[error("Grok Bot offers no such action on message {0}")]
    NotActionable(String),
    #[error("message {0} could not be reached in Grok Bot's window")]
    MessageNotReachable(String),
    #[error("Grok Bot did not offer the reaction {0}")]
    ReactionUnavailable(String),
    #[error("{0}")]
    InvalidInput(String),
    #[error("the file is not one this thread holds")]
    FileRefused,
    #[error("Grok Bot hands out no bytes for this file: {0}")]
    FileUnavailable(String),
    #[error("the file is {0} bytes, over the download limit")]
    FileTooLarge(u64),
    /// The debugger socket could not be confirmed as Grok Bot's (`trust.rs`).
    #[error("Grok Bot's debugger socket could not be trusted: {0}")]
    Untrusted(String),
}

impl From<tokio_tungstenite::tungstenite::Error> for ControlError {
    fn from(error: tokio_tungstenite::tungstenite::Error) -> Self {
        Self::Socket(Box::new(error))
    }
}

impl ControlError {
    pub const fn code(&self) -> &'static str {
        match self {
            Self::NotCommandable(_) => "GROKBOT_NOT_COMMANDABLE",
            Self::NoPageTarget => "GROKBOT_NO_PAGE_TARGET",
            Self::AgentNotInSidebar(_) => "GROKBOT_AGENT_NOT_IN_SIDEBAR",
            Self::NoComposer => "GROKBOT_NO_COMPOSER",
            Self::ViewDidNotSwitch(_) => "GROKBOT_VIEW_DID_NOT_SWITCH",
            Self::CreateFailed(_) => "GROKBOT_CREATE_FAILED",
            Self::Protocol(_) | Self::Socket(_) | Self::Timeout => "GROKBOT_PROTOCOL",
            Self::Store(_) => "GROKBOT_STORE",
            Self::Io(_) => "GROKBOT_IO",
            Self::EntryNotFound(_) => "GROKBOT_ENTRY_NOT_FOUND",
            Self::NotActionable(_) => "GROKBOT_NOT_ACTIONABLE",
            Self::MessageNotReachable(_) => "GROKBOT_MESSAGE_NOT_REACHABLE",
            Self::ReactionUnavailable(_) => "GROKBOT_REACTION_UNAVAILABLE",
            Self::InvalidInput(_) => "GROKBOT_INVALID_INPUT",
            Self::FileRefused => "GROKBOT_FILE_REFUSED",
            Self::FileUnavailable(_) => "GROKBOT_FILE_UNAVAILABLE",
            Self::FileTooLarge(_) => "GROKBOT_FILE_TOO_LARGE",
            Self::Untrusted(_) => "GROKBOT_CONTROL_UNTRUSTED",
        }
    }
}

/// One devtools page target: the app window we can type into.
#[derive(Debug, Clone)]
pub struct PageTarget {
    pub ws_url: String,
    pub url: String,
}

/// Find the app's window target. `None` means the app has no window.
pub fn page_target(port: u16) -> Option<PageTarget> {
    let body = http_get(port, "/json/list")?;
    // The response is raw HTTP: strip headers, keep the JSON array.
    let json_start = body.find('[')?;
    parse_page_target(&body[json_start..], port)
}

/// The Grok Bot window in a `/json/list` answer from `port`. A target whose
/// debugger URL leads anywhere but back to that loopback port is ignored, so a
/// forged list cannot point Uriel (and the user's text) at another host.
pub fn parse_page_target(list: &str, port: u16) -> Option<PageTarget> {
    let parsed: Value = serde_json::from_str(list).ok()?;
    parsed.as_array()?.iter().find_map(|target| {
        let kind = target.get("type")?.as_str()?;
        let title = target.get("title").and_then(Value::as_str).unwrap_or_default();
        if kind != "page" || title != "Grok Bot" {
            return None;
        }
        let ws_url = target.get("webSocketDebuggerUrl")?.as_str()?;
        if !is_loopback_debugger_url(ws_url, port) {
            tracing::warn!(
                port,
                "grokbot: ignoring a page target whose debugger URL leaves loopback"
            );
            return None;
        }
        Some(PageTarget {
            ws_url: ws_url.to_string(),
            url: target
                .get("url")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string(),
        })
    })
}

/// Wait for the window to exist, which it may not straight after a relaunch.
pub async fn wait_for_page_target(port: u16) -> Option<PageTarget> {
    let deadline = tokio::time::Instant::now() + WINDOW_WAIT;
    loop {
        if let Some(target) = page_target(port) {
            return Some(target);
        }
        if tokio::time::Instant::now() >= deadline {
            return None;
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
}

/// Minimal CDP client. Only the two domains we need, and a generic `call`.
pub struct CdpClient {
    socket: WebSocketStream<MaybeTlsStream<TcpStream>>,
    next_id: u64,
}

impl CdpClient {
    pub async fn attach(target: &PageTarget) -> Result<Self, ControlError> {
        let (socket, _) = connect_async(&target.ws_url).await?;
        Ok(Self { socket, next_id: 0 })
    }

    /// Send a command and await its reply, skipping the event stream in between.
    async fn call(&mut self, method: &str, params: Value) -> Result<Value, ControlError> {
        self.call_within(method, params, CALL_TIMEOUT).await
    }

    /// [`call`], but with a caller-chosen ceiling. Creating a bot blocks on a
    /// human-paced dialog, so it needs far longer than one round-trip.
    async fn call_within(&mut self, method: &str, params: Value, ceiling: Duration) -> Result<Value, ControlError> {
        self.next_id += 1;
        let id = self.next_id;
        let frame = json!({ "id": id, "method": method, "params": params }).to_string();
        self.socket.send(frame.into()).await?;

        loop {
            let reply = tokio::time::timeout(ceiling, self.socket.next())
                .await
                .map_err(|_| ControlError::Timeout)?;
            let Some(message) = reply else {
                return Err(ControlError::Protocol("socket closed".into()));
            };
            let text = message?
                .into_text()
                .map_err(|error| ControlError::Protocol(error.to_string()))?;
            let Ok(parsed) = serde_json::from_str::<Value>(text.as_str()) else {
                continue;
            };
            if parsed.get("id").and_then(Value::as_u64) != Some(id) {
                continue; // a CDP event, not our reply
            }
            if let Some(error) = parsed.get("error") {
                return Err(ControlError::Protocol(error.to_string()));
            }
            return Ok(parsed.get("result").cloned().unwrap_or(Value::Null));
        }
    }

    /// Evaluate in the page and return the value. Script exceptions surface as
    /// errors so a selector typo is loud rather than a silent `null`.
    pub async fn eval(&mut self, expression: &str) -> Result<Value, ControlError> {
        self.eval_within(expression, CALL_TIMEOUT).await
    }

    /// [`eval`] with a caller-chosen ceiling, for scripts that wait on the UI.
    async fn eval_within(&mut self, expression: &str, ceiling: Duration) -> Result<Value, ControlError> {
        let result = self
            .call_within(
                "Runtime.evaluate",
                json!({
                    "expression": expression,
                    "returnByValue": true,
                    "awaitPromise": true,
                    "userGesture": true,
                }),
                ceiling,
            )
            .await?;
        if let Some(exception) = result.get("exceptionDetails") {
            return Err(ControlError::Protocol(exception.to_string()));
        }
        Ok(result
            .get("result")
            .and_then(|inner| inner.get("value"))
            .cloned()
            .unwrap_or(Value::Null))
    }

    /// Bring a bot's thread to the front, if it is not already.
    ///
    /// Selecting the bot is a pure renderer concern: Grok Bot's `setViewingAgent`
    /// only *reports* what is being viewed, it does not navigate.
    pub async fn open_agent(&mut self, agent_id: &str) -> Result<bool, ControlError> {
        let script = format!(
            r#"(() => {{
                const item = document.querySelector('.sand-agent-item[data-agent-id="{agent_id}"]');
                if (!item) return 'missing';
                if (item.getAttribute('aria-current') === 'page') return 'already';
                item.scrollIntoView({{ block: 'center' }});
                item.click();
                return 'clicked';
            }})()"#
        );
        match self.eval(&script).await?.as_str() {
            Some("already") => Ok(false),
            Some("clicked") => {
                tokio::time::sleep(VIEW_SETTLE).await;
                let confirmed = self
                    .eval(
                        r#"(() => {
                            const current = document.querySelector('.sand-agent-item[aria-current="page"]');
                            return current ? current.getAttribute('data-agent-id') : null;
                        })()"#,
                    )
                    .await?;
                if confirmed.as_str() == Some(agent_id) {
                    Ok(true)
                } else {
                    Err(ControlError::ViewDidNotSwitch(agent_id.to_string()))
                }
            }
            _ => Err(ControlError::AgentNotInSidebar(agent_id.to_string())),
        }
    }

    /// Click a bot's sidebar row even when it already reads as current.
    ///
    /// [`open_agent`] short-circuits on `aria-current`, which is right for "show me
    /// this thread" but wrong for "read this thread": re-clicking is what makes the
    /// app clear an unread badge.
    pub async fn select_agent(&mut self, agent_id: &str) -> Result<(), ControlError> {
        let script = format!(
            r#"(() => {{
                const item = document.querySelector('.sand-agent-item[data-agent-id="{agent_id}"]');
                if (!item) return false;
                item.scrollIntoView({{ block: 'center' }});
                item.click();
                return true;
            }})()"#
        );
        match self.eval(&script).await?.as_bool() {
            Some(true) => {
                tokio::time::sleep(VIEW_SETTLE).await;
                Ok(())
            }
            _ => Err(ControlError::AgentNotInSidebar(agent_id.to_string())),
        }
    }

    /// Focus the composer, which is a tiptap/ProseMirror contenteditable.
    pub async fn focus_composer(&mut self) -> Result<(), ControlError> {
        let focused = self
            .eval(
                r#"(() => {
                    const box = document.querySelector('.ProseMirror');
                    if (!box) return false;
                    box.focus();
                    return true;
                })()"#,
            )
            .await?;
        match focused.as_bool() {
            Some(true) => Ok(()),
            _ => Err(ControlError::NoComposer),
        }
    }

    /// Insert text the way a paste would, which ProseMirror handles natively.
    pub async fn insert_text(&mut self, text: &str) -> Result<(), ControlError> {
        self.call("Input.insertText", json!({ "text": text })).await.map(|_| ())
    }

    /// Press Enter. Sent as rawKeyDown + keyUp so the app's keymap sees a real
    /// key, not a synthetic DOM event.
    pub async fn press_enter(&mut self) -> Result<(), ControlError> {
        let base = json!({
            "key": "Enter",
            "code": "Enter",
            "windowsVirtualKeyCode": 13,
            "nativeVirtualKeyCode": 13,
        });
        let mut down = base.clone();
        down["type"] = json!("rawKeyDown");
        let mut up = base;
        up["type"] = json!("keyUp");
        self.call("Input.dispatchKeyEvent", down).await?;
        self.call("Input.dispatchKeyEvent", up).await?;
        Ok(())
    }

    /// Create a bot by driving the app's own "New Bot" dialog, then return the id
    /// Grok Bot minted for it.
    /// Creation is the one write the app keeps off its IPC surface, so we do what a
    /// person does: open the dialog, name the bot, confirm, and read the new row
    /// back off the sidebar (`.sand-agent-item[data-agent-id]`). Driving the real
    /// dialog rather than writing the replica means Grok Bot owns the record and
    /// any future validation keeps applying.
    pub async fn create_agent(&mut self, name: &str) -> Result<String, ControlError> {
        let name_literal = serde_json::to_string(name).unwrap_or_else(|_| "\"\"".into());
        let script = format!(
            r#"(async () => {{
                const NAME = {name_literal};
                const norm = (b) => (b.getAttribute('aria-label') || b.textContent || '').trim();
                const ids = () => new Set(
                    [...document.querySelectorAll('.sand-agent-item[data-agent-id]')]
                        .map((i) => i.getAttribute('data-agent-id'))
                );
                const wait = (ms) => new Promise((r) => setTimeout(r, ms));

                const before = ids();
                const trigger = [...document.querySelectorAll('button,[role=button],a')]
                    .find((b) => norm(b) === 'New Bot');
                if (!trigger) return {{ ok: false, error: 'new bot button missing' }};
                trigger.click();

                let dialog = null;
                for (let i = 0; i < 40 && !dialog; i++) {{
                    await wait(50);
                    dialog = document.querySelector('[role=dialog]');
                }}
                if (!dialog) return {{ ok: false, error: 'create dialog did not open' }};

                const input = dialog.querySelector('input[aria-label="Bot name"]');
                if (!input) return {{ ok: false, error: 'name input missing' }};
                Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, NAME);
                input.dispatchEvent(new Event('input', {{ bubbles: true }}));
                input.dispatchEvent(new Event('change', {{ bubbles: true }}));
                await wait(120);

                const create = [...dialog.querySelectorAll('button')].find((b) => norm(b) === 'Create');
                if (!create) return {{ ok: false, error: 'create button missing' }};
                if (create.disabled) return {{ ok: false, error: 'create button stayed disabled' }};
                create.click();

                for (let i = 0; i < 80; i++) {{
                    await wait(100);
                    const added = [...ids()].filter((id) => !before.has(id));
                    if (added.length) return {{ ok: true, agentId: added[0] }};
                }}
                return {{ ok: false, error: 'bot never appeared in the sidebar' }};
            }})()"#
        );
        let result = self.eval_within(&script, CREATE_TIMEOUT).await?;
        if result.get("ok").and_then(Value::as_bool) == Some(true) {
            Ok(result
                .get("agentId")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string())
        } else {
            Err(ControlError::CreateFailed(
                result
                    .get("error")
                    .and_then(Value::as_str)
                    .unwrap_or("unknown")
                    .to_string(),
            ))
        }
    }

    /// Move a bot into a section by name, through the row's own context menu.
    ///
    /// Best-effort: creation always lands in Grok Bot's catch-all, and the menu can
    /// only offer sections that already exist, so a new name simply no-ops. Returns
    /// whether the menu acknowledged the move.
    pub async fn move_agent_to_section(&mut self, agent_id: &str, section_name: &str) -> Result<bool, ControlError> {
        let name_literal = serde_json::to_string(section_name).unwrap_or_else(|_| "\"\"".into());
        let agent_literal = serde_json::to_string(agent_id).unwrap_or_else(|_| "\"\"".into());
        let script = format!(
            r#"(async () => {{
                const NAME = {name_literal};
                const ID = {agent_literal};
                const norm = (b) => (b.getAttribute('aria-label') || b.textContent || '').trim();
                const wait = (ms) => new Promise((r) => setTimeout(r, ms));
                const esc = () => document.body.dispatchEvent(new KeyboardEvent('keydown', {{ key: 'Escape', bubbles: true }}));

                const item = document.querySelector(`.sand-agent-item[data-agent-id="${{ID}}"]`);
                if (!item) return {{ ok: false, error: 'row missing' }};
                const rect = item.getBoundingClientRect();
                item.dispatchEvent(new MouseEvent('contextmenu', {{
                    bubbles: true, cancelable: true,
                    clientX: rect.left + 10, clientY: rect.top + 10, button: 2, buttons: 2,
                }}));
                await wait(350);

                const moveTo = [...document.querySelectorAll('[role=menuitem]')].find((m) => norm(m) === 'Move to');
                if (!moveTo) {{ esc(); return {{ ok: false, error: 'no move-to item' }}; }}
                moveTo.dispatchEvent(new MouseEvent('pointerenter', {{ bubbles: true }}));
                await wait(250);
                moveTo.click();
                await wait(350);

                const target = [...document.querySelectorAll('[role=menuitem]')].find((m) => norm(m) === NAME);
                if (!target) {{ esc(); return {{ ok: false, error: 'section not offered' }}; }}
                target.click();
                await wait(400);
                return {{ ok: true }};
            }})()"#
        );
        let result = self.eval_within(&script, CREATE_TIMEOUT).await?;
        Ok(result.get("ok").and_then(Value::as_bool).unwrap_or(false))
    }
}

/// Where a message sits in Grok Bot's virtualised transcript: the row keys it is
/// drawn under, its id prefix (sub-rows add `:run-1` and the like), and its seq,
/// which says which way to scroll when it is not on screen.
#[derive(Debug, Clone)]
pub struct MessageLocator {
    pub row_keys: Vec<String>,
    pub id: String,
    pub seq: i64,
}

/// Finds the message's row (scrolling the transcript a page at a time when it is
/// off screen) and opens its context menu, which holds the same actions as the
/// hover tray: quick reactions, Reply, Copy, Copy request ID. Verified read-only
/// against Grok Bot 1.2.3 (2026-11-21): rows carry `data-row-key="<id>@<seq>"`
/// (`nonce:<clientNonce>` for the user's own turns), and a `contextmenu` on the
/// row's `.sand-message-action-anchor` opens `[role=menu]` "Message actions".
/// Leaves `menu` bound for the action that follows.
fn message_menu_script(locator: &MessageLocator, action: &str) -> String {
    let keys = serde_json::to_string(&locator.row_keys).unwrap_or_else(|_| "[]".into());
    let prefix = serde_json::to_string(&format!("{}@", locator.id)).unwrap_or_else(|_| "\"\"".into());
    let seq = locator.seq;
    format!(
        r#"(async () => {{
            const KEYS = {keys};
            const PREFIX = {prefix};
            const SEQ = {seq};
            const wait = (ms) => new Promise((r) => setTimeout(r, ms));
            const label = (el) => (el.getAttribute('aria-label') || el.textContent || '').trim();
            const openMenu = () => [...document.querySelectorAll('[role=menu]')].find((m) => !m.hasAttribute('data-closed'));
            const dismiss = (menu) => {{
                for (const el of [menu || document.body, document]) {{
                    el.dispatchEvent(new KeyboardEvent('keydown', {{ key: 'Escape', bubbles: true }}));
                }}
            }};
            const findRow = () => {{
                for (const key of KEYS) {{
                    const row = document.querySelector(`[data-row-key="${{CSS.escape(key)}}"]`);
                    if (row) return row;
                }}
                return [...document.querySelectorAll('[data-row-key]')].find((row) => {{
                    const key = row.getAttribute('data-row-key') || '';
                    return key.startsWith(PREFIX) && !key.slice(PREFIX.length).includes(':');
                }}) || null;
            }};
            const scroller = () => {{
                let node = document.querySelector('[data-row-key]');
                while (node && node !== document.body) {{
                    const style = getComputedStyle(node);
                    if (/(auto|scroll)/.test(style.overflowY) && node.scrollHeight > node.clientHeight + 4) return node;
                    node = node.parentElement;
                }}
                return null;
            }};

            let row = findRow();
            const list = row ? null : scroller();
            for (let i = 0; !row && list && i < 60; i++) {{
                const seqs = [...document.querySelectorAll('[data-row-key]')]
                    .map((el) => Number((/@(\d+)/.exec(el.getAttribute('data-row-key') || '') || [])[1]))
                    .filter((n) => Number.isFinite(n));
                const up = !seqs.length || SEQ < Math.min(...seqs);
                const before = list.scrollTop;
                list.scrollTop = before + (up ? -1 : 1) * Math.max(120, list.clientHeight * 0.8);
                await wait(160);
                row = findRow();
                if (list.scrollTop === before) break;
            }}
            if (!row) return {{ ok: false, error: 'not-visible' }};
            const anchor = row.classList.contains('sand-message-action-anchor')
                ? row
                : row.querySelector('.sand-message-action-anchor');
            if (!anchor) return {{ ok: false, error: 'no-actions' }};
            anchor.scrollIntoView({{ block: 'center' }});
            await wait(120);
            const stale = openMenu();
            if (stale) {{ dismiss(stale); await wait(150); }}
            const rect = anchor.getBoundingClientRect();
            anchor.dispatchEvent(new MouseEvent('contextmenu', {{
                bubbles: true, cancelable: true, button: 2, buttons: 2,
                clientX: rect.left + Math.min(24, rect.width / 2),
                clientY: rect.top + Math.min(12, rect.height / 2),
            }}));
            let menu = null;
            for (let i = 0; i < 30 && !menu; i++) {{ await wait(50); menu = openMenu(); }}
            if (!menu) return {{ ok: false, error: 'menu-did-not-open' }};
            {action}
        }})()"#
    )
}

/// The reaction half: the menu's quick bar first (buttons whose text is the
/// emoji), then Grok Bot's full picker searched by name. Picker cells select on
/// `pointerdown`, not `click` (verified in the app's `RX` cell).
fn react_action(emoji: &str, search: &str) -> String {
    let emoji = serde_json::to_string(emoji).unwrap_or_else(|_| "\"\"".into());
    let search = serde_json::to_string(search).unwrap_or_else(|_| "\"\"".into());
    format!(
        r#"const EMOJI = {emoji};
            const SEARCH = {search};
            const quick = [...menu.querySelectorAll('[role=menuitemcheckbox], button')]
                .find((b) => (b.textContent || '').trim() === EMOJI);
            if (quick) {{ quick.click(); await wait(250); return {{ ok: true, via: 'quick' }}; }}
            const more = [...menu.querySelectorAll('button, [role=menuitem]')].find((b) => label(b) === 'More emoji');
            if (!more) {{ dismiss(menu); return {{ ok: false, error: 'reaction-unavailable' }}; }}
            more.click();
            let search = null;
            for (let i = 0; i < 30 && !search; i++) {{
                await wait(60);
                search = document.querySelector('input[aria-label="Search emoji"]');
            }}
            if (!search) {{ dismiss(openMenu()); return {{ ok: false, error: 'picker-did-not-open' }}; }}
            Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(search, SEARCH);
            search.dispatchEvent(new Event('input', {{ bubbles: true }}));
            let cell = null;
            for (let i = 0; i < 30 && !cell; i++) {{
                await wait(60);
                cell = [...document.querySelectorAll('.sand-emoji-cell')].find((c) => (c.textContent || '').trim() === EMOJI);
            }}
            if (!cell) {{
                search.dispatchEvent(new KeyboardEvent('keydown', {{ key: 'Escape', bubbles: true }}));
                return {{ ok: false, error: 'reaction-unavailable' }};
            }}
            cell.dispatchEvent(new PointerEvent('pointerdown', {{
                bubbles: true, cancelable: true, button: 0, pointerType: 'mouse', isPrimary: true,
            }}));
            await wait(250);
            return {{ ok: true, via: 'picker' }};"#
    )
}

/// The reply half: the menu's Reply item, then wait for the composer's reply bar
/// (its "Cancel reply" control) so we only type once the app has armed it.
const REPLY_ACTION: &str = r#"const item = [...menu.querySelectorAll('[role=menuitem]')].find((m) => label(m) === 'Reply');
            if (!item) { dismiss(menu); return { ok: false, error: 'no-reply' }; }
            item.click();
            for (let i = 0; i < 30; i++) {
                await wait(60);
                if (document.querySelector('[aria-label="Cancel reply"]')) return { ok: true };
            }
            return { ok: false, error: 'reply-not-armed' };"#;

impl CdpClient {
    /// Toggle the user's reaction on a message through the app's own menu.
    pub async fn react(&mut self, locator: &MessageLocator, emoji: &str, search: &str) -> Result<(), ControlError> {
        let script = message_menu_script(locator, &react_action(emoji, search));
        let result = self.eval_within(&script, MESSAGE_ACTION_TIMEOUT).await?;
        if result.get("ok").and_then(Value::as_bool) == Some(true) {
            return Ok(());
        }
        match result.get("error").and_then(Value::as_str) {
            Some("reaction-unavailable" | "picker-did-not-open") => {
                Err(ControlError::ReactionUnavailable(emoji.into()))
            }
            _ => Err(ControlError::MessageNotReachable(locator.id.clone())),
        }
    }

    /// Arm the app's Reply on a message. `false` means the message could not be
    /// reached, so the caller should fall back to a quoted reply.
    pub async fn start_reply(&mut self, locator: &MessageLocator) -> Result<bool, ControlError> {
        let script = message_menu_script(locator, REPLY_ACTION);
        let result = self.eval_within(&script, MESSAGE_ACTION_TIMEOUT).await?;
        Ok(result.get("ok").and_then(Value::as_bool) == Some(true))
    }

    /// Ask the app for a `sand-media://` URL for an image, video or audio file.
    /// Read-only: the same call the app makes to draw the file in its thread.
    pub async fn resolve_media(&mut self, source: &str, view_slot: &str) -> Result<Option<String>, ControlError> {
        let source = serde_json::to_string(source).unwrap_or_else(|_| "\"\"".into());
        let slot = serde_json::to_string(view_slot).unwrap_or_else(|_| "\"\"".into());
        let script = format!(
            r#"(async () => {{
                const media = await window.desktop.main.resolveAttachmentMedia({{ source: {source}, viewSlot: {slot} }});
                return media && typeof media.src === 'string' ? media.src : null;
            }})()"#
        );
        let value = self.eval_within(&script, FILE_READ_TIMEOUT).await?;
        Ok(value.as_str().map(str::to_string))
    }

    /// Load a URL through the page's own network stack (which knows the app's
    /// `sand-media:` scheme) and stream it back. Returns the content type and bytes.
    pub async fn load_resource(&mut self, url: &str, cap: u64) -> Result<(Option<String>, Vec<u8>), ControlError> {
        let tree = self.call("Page.getFrameTree", json!({})).await?;
        let frame_id = tree
            .pointer("/frameTree/frame/id")
            .and_then(Value::as_str)
            .ok_or_else(|| ControlError::Protocol("no main frame".into()))?
            .to_string();
        let loaded = self
            .call_within(
                "Network.loadNetworkResource",
                json!({
                    "frameId": frame_id,
                    "url": url,
                    "options": { "disableCache": false, "includeCredentials": false },
                }),
                FILE_READ_TIMEOUT,
            )
            .await?;
        let resource = loaded.get("resource").cloned().unwrap_or(Value::Null);
        if resource.get("success").and_then(Value::as_bool) != Some(true) {
            let status = resource.get("httpStatusCode").and_then(Value::as_i64).unwrap_or(0);
            return Err(ControlError::FileUnavailable(format!("the app answered {status}")));
        }
        let header = |name: &str| {
            resource
                .get("headers")
                .and_then(Value::as_object)
                .and_then(|headers| {
                    headers
                        .iter()
                        .find(|(key, _)| key.eq_ignore_ascii_case(name))
                        .and_then(|(_, value)| value.as_str())
                })
                .map(str::to_string)
        };
        let content_type = header("content-type");
        let stream = resource
            .get("stream")
            .and_then(Value::as_str)
            .ok_or_else(|| ControlError::Protocol("no stream handle".into()))?
            .to_string();
        if let Some(length) = header("content-length").and_then(|raw| raw.parse::<u64>().ok())
            && length > cap
        {
            let _ = self.call("IO.close", json!({ "handle": stream })).await;
            return Err(ControlError::FileTooLarge(length));
        }

        let mut bytes = Vec::new();
        let outcome = loop {
            let chunk = match self
                .call_within(
                    "IO.read",
                    json!({ "handle": stream, "size": FILE_CHUNK }),
                    FILE_READ_TIMEOUT,
                )
                .await
            {
                Ok(chunk) => chunk,
                Err(error) => break Err(error),
            };
            let data = chunk.get("data").and_then(Value::as_str).unwrap_or_default();
            if chunk.get("base64Encoded").and_then(Value::as_bool) == Some(true) {
                match BASE64.decode(data) {
                    Ok(decoded) => bytes.extend_from_slice(&decoded),
                    Err(error) => break Err(ControlError::Protocol(error.to_string())),
                }
            } else {
                bytes.extend_from_slice(data.as_bytes());
            }
            if bytes.len() as u64 > cap {
                break Err(ControlError::FileTooLarge(bytes.len() as u64));
            }
            if chunk.get("eof").and_then(Value::as_bool) == Some(true) {
                break Ok(());
            }
        };
        let _ = self.call("IO.close", json!({ "handle": stream })).await;
        outcome.map(|()| (content_type, bytes))
    }

    /// Read a document's bytes the way the app reads them for its preview pane
    /// (`readAttachmentBytes`), then pull them out of the page in chunks so no
    /// single devtools message gets large.
    pub async fn read_bytes(
        &mut self,
        source: &str,
        agent_id: &str,
        view_slot: &str,
        cap: u64,
    ) -> Result<Vec<u8>, ControlError> {
        let source = serde_json::to_string(source).unwrap_or_else(|_| "\"\"".into());
        let agent = serde_json::to_string(agent_id).unwrap_or_else(|_| "\"\"".into());
        let slot = serde_json::to_string(view_slot).unwrap_or_else(|_| "\"\"".into());
        let script = format!(
            r#"(async () => {{
                const read = await window.desktop.main.readAttachmentBytes({{
                    path: {source}, agentId: {agent}, maxBytes: {cap}, viewSlot: {slot},
                }});
                if (!read) return {{ ok: false, error: 'unavailable' }};
                if (read.kind !== 'bytes') return {{ ok: false, error: read.kind, size: read.size ?? null }};
                const token = crypto.randomUUID();
                (window.__urielGrokBotReads ||= new Map()).set(token, read.bytes);
                setTimeout(() => window.__urielGrokBotReads?.delete(token), 120000);
                return {{ ok: true, token, size: read.bytes.byteLength }};
            }})()"#
        );
        let opened = self.eval_within(&script, FILE_READ_TIMEOUT).await?;
        if opened.get("ok").and_then(Value::as_bool) != Some(true) {
            return match opened.get("error").and_then(Value::as_str) {
                Some("too-large") => Err(ControlError::FileTooLarge(
                    opened.get("size").and_then(Value::as_u64).unwrap_or(cap + 1),
                )),
                _ => Err(ControlError::FileUnavailable("the app returned nothing".into())),
            };
        }
        let token = opened
            .get("token")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string();
        let size = opened.get("size").and_then(Value::as_u64).unwrap_or(0);
        let token_literal = serde_json::to_string(&token).unwrap_or_else(|_| "\"\"".into());

        let mut bytes = Vec::with_capacity(size as usize);
        let mut result = Ok(());
        while (bytes.len() as u64) < size {
            let script = format!(
                r#"(() => {{
                    const all = window.__urielGrokBotReads?.get({token_literal});
                    if (!all) return null;
                    const part = all.subarray({offset}, {offset} + {FILE_CHUNK});
                    let raw = '';
                    for (let i = 0; i < part.length; i += 0x8000) {{
                        raw += String.fromCharCode.apply(null, part.subarray(i, i + 0x8000));
                    }}
                    return btoa(raw);
                }})()"#,
                offset = bytes.len(),
            );
            let chunk = match self.eval_within(&script, FILE_READ_TIMEOUT).await {
                Ok(chunk) => chunk,
                Err(error) => {
                    result = Err(error);
                    break;
                }
            };
            let Some(encoded) = chunk.as_str() else {
                result = Err(ControlError::FileUnavailable("the read expired".into()));
                break;
            };
            match BASE64.decode(encoded) {
                Ok(decoded) if !decoded.is_empty() => bytes.extend_from_slice(&decoded),
                Ok(_) => break,
                Err(error) => {
                    result = Err(ControlError::Protocol(error.to_string()));
                    break;
                }
            }
        }
        let _ = self
            .eval(&format!("window.__urielGrokBotReads?.delete({token_literal})"))
            .await;
        result.map(|()| bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn page_target_parses_a_chunked_devtools_body() {
        let body = concat!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n",
            "[{\"description\":\"\",\"type\":\"page\",\"title\":\"Grok Bot\",",
            "\"url\":\"file:///Applications/Grok%20Bot.app/\",",
            "\"webSocketDebuggerUrl\":\"ws://127.0.0.1:9334/devtools/page/ABC\"}]"
        );
        let start = body.find('[').unwrap();
        let parsed: Value = serde_json::from_str(&body[start..]).unwrap();
        let target = parsed.as_array().unwrap().first().unwrap();
        assert_eq!(target.get("title").unwrap().as_str(), Some("Grok Bot"));
        assert!(
            target
                .get("webSocketDebuggerUrl")
                .unwrap()
                .as_str()
                .unwrap()
                .contains("/devtools/page/")
        );
    }

    #[test]
    fn page_targets_must_point_back_at_the_probed_loopback_port() {
        let list = |url: &str| {
            json!([{"type": "page", "title": "Grok Bot", "url": "file:///x", "webSocketDebuggerUrl": url}]).to_string()
        };
        let target = parse_page_target(&list("ws://127.0.0.1:41234/devtools/page/ABC"), 41234).unwrap();
        assert_eq!(target.ws_url, "ws://127.0.0.1:41234/devtools/page/ABC");
        assert!(parse_page_target(&list("ws://[::1]:41234/devtools/page/ABC"), 41234).is_some());
        // A forged list cannot send Uriel elsewhere.
        for url in [
            "ws://127.0.0.1:9999/devtools/page/ABC",
            "ws://attacker.example:41234/devtools/page/ABC",
            "wss://attacker.example/devtools/page/ABC",
        ] {
            assert!(parse_page_target(&list(url), 41234).is_none(), "{url}");
        }
        // Not the app's window.
        let other =
            json!([{"type": "page", "title": "Other", "webSocketDebuggerUrl": "ws://127.0.0.1:41234/devtools/page/A"}]);
        assert!(parse_page_target(&other.to_string(), 41234).is_none());
    }

    #[test]
    fn error_codes_are_stable() {
        assert_eq!(ControlError::NoComposer.code(), "GROKBOT_NO_COMPOSER");
        assert_eq!(
            ControlError::AgentNotInSidebar("x".into()).code(),
            "GROKBOT_AGENT_NOT_IN_SIDEBAR"
        );
        assert_eq!(
            ControlError::ViewDidNotSwitch("x".into()).code(),
            "GROKBOT_VIEW_DID_NOT_SWITCH"
        );
        assert_eq!(ControlError::CreateFailed("x".into()).code(), "GROKBOT_CREATE_FAILED");
        assert_eq!(ControlError::Untrusted("x".into()).code(), "GROKBOT_CONTROL_UNTRUSTED");
    }
}
