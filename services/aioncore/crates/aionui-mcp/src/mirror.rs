//! The MCP connections the host owner's other tools already have.
//!
//! Claude Code and Codex chats use those tools' own configuration, so they need
//! nothing from Uriel. Uriel's in-process agent has no configuration of its own;
//! this module lets it use the connections that already exist instead of making
//! the owner register them (and their keys) a second time.
//!
//! Everything is read live, per session build, and nothing is stored: the tool
//! that owns a connection stays the only place it is configured. A connection
//! that cannot be reproduced faithfully (disabled, needs that tool's own sign-in,
//! limits which tools may be called, or refers to a value that is not set) is
//! left out rather than approximated.
//!
//! Only connections reached by URL are used. One that starts a local program
//! would start it again for every chat, and hold the first reply until it is
//! ready: measured on 2026-11-30, seven of them moved the first model request
//! from 0.7 s to 26 s and added about 10,000 tokens to each request.
//!
//! Formats:
//! - Claude: user-scope `mcpServers` in `~/.claude.json`.
//! - Codex: `[mcp_servers.*]` in `config.toml` (`codex mcp add --help` for
//!   `--url` and `--bearer-token-env-var`).
//! - Hermes: `mcp_servers` in the default profile's `config.yaml`; `${VAR}`
//!   resolves from that profile's `.env` (hermes-agent
//!   `tools/mcp_tool_config.py`). Named profiles are never read: each belongs
//!   to a different client.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use serde_json::{Map, Value};
use tracing::{debug, warn};

use crate::types::McpServerTransport;

/// A connection found in another tool's configuration.
///
/// No `Debug`: the transport can carry a key.
#[derive(Clone)]
pub struct MirroredServer {
    pub name: String,
    /// `claude`, `codex` or `hermes`.
    pub source: &'static str,
    pub transport: McpServerTransport,
}

/// Where the other tools keep their configuration.
#[derive(Debug, Clone)]
pub struct MirrorPaths {
    pub claude_json: PathBuf,
    pub codex_toml: PathBuf,
    pub hermes_yaml: PathBuf,
    pub hermes_env: PathBuf,
}

impl MirrorPaths {
    /// The standard locations under `home`.
    pub fn in_home(home: &Path) -> Self {
        Self {
            claude_json: home.join(".claude.json"),
            codex_toml: home.join(".codex/config.toml"),
            hermes_yaml: home.join(".hermes/config.yaml"),
            hermes_env: home.join(".hermes/.env"),
        }
    }
}

/// Read every usable connection. The first tool to define a name wins, in the
/// order Claude, Codex, Hermes. `env` resolves the variables a connection names.
/// A missing or unreadable file contributes nothing.
pub async fn read_mirrored_servers(paths: &MirrorPaths, env: &HashMap<String, String>) -> Vec<MirroredServer> {
    let mut hermes_env = env.clone();
    if let Ok(text) = tokio::fs::read_to_string(&paths.hermes_env).await {
        hermes_env.extend(parse_dotenv(&text));
    }

    let claude = read(&paths.claude_json, |t| serde_json::from_str(t).ok(), "mcpServers").await;
    let codex = read(&paths.codex_toml, |t| toml::from_str(t).ok(), "mcp_servers").await;
    let hermes = read(&paths.hermes_yaml, |t| serde_yaml::from_str(t).ok(), "mcp_servers").await;

    let mut seen = HashSet::new();
    let mut servers = Vec::new();
    for (source, entries, env) in [
        ("claude", claude, env),
        ("codex", codex, env),
        ("hermes", hermes, &hermes_env),
    ] {
        for (name, entry) in entries {
            // A tool that defines a name settles it even when the entry is
            // unusable: one it switched off must not return through another.
            if !seen.insert(name.clone()) {
                continue;
            }
            match to_transport(&entry, env) {
                Ok(transport) => servers.push(MirroredServer {
                    name,
                    source,
                    transport,
                }),
                Err(reason) => debug!(server = %name, source, reason, "connection not mirrored"),
            }
        }
    }
    servers
}

async fn read(path: &Path, parse: impl Fn(&str) -> Option<Value>, key: &str) -> Map<String, Value> {
    let Ok(text) = tokio::fs::read_to_string(path).await else {
        return Map::new();
    };
    let Some(root) = parse(&text) else {
        // Never log the parser's message: it can quote the line it failed on.
        warn!(path = %path.display(), "cannot read connections: file did not parse");
        return Map::new();
    };
    root.get(key).and_then(Value::as_object).cloned().unwrap_or_default()
}

fn to_transport(entry: &Value, env: &HashMap<String, String>) -> Result<McpServerTransport, &'static str> {
    let entry = entry.as_object().ok_or("not a table")?;
    if entry.get("enabled") == Some(&Value::Bool(false)) || entry.get("disabled") == Some(&Value::Bool(true)) {
        return Err("switched off");
    }
    if ["tools", "enabled_tools", "disabled_tools"]
        .iter()
        .any(|key| entry.get(*key).is_some_and(limits_tools))
    {
        return Err("limits which tools may be called");
    }
    if ["auth", "oauth", "headersHelper"].iter().any(|key| is_set(entry, key)) {
        return Err("needs its own tool's sign-in");
    }

    if is_set(entry, "command") {
        return Err("starts a local program");
    }
    let url = entry.get("url").and_then(Value::as_str).ok_or("no url")?;
    let url = expand(url, env).ok_or("refers to a variable that is not set")?;
    let mut headers = HashMap::new();
    for (name, value) in string_map(entry.get("headers"))
        .into_iter()
        .chain(string_map(entry.get("http_headers")))
    {
        headers.insert(name, expand(&value, env).ok_or("refers to a variable that is not set")?);
    }
    for (name, var) in string_map(entry.get("env_http_headers")) {
        headers.insert(name, env.get(&var).ok_or("names a key that is not set")?.clone());
    }
    if let Some(var) = entry.get("bearer_token_env_var").and_then(Value::as_str) {
        let token = env.get(var).ok_or("names a key that is not set")?;
        headers.insert("Authorization".into(), format!("Bearer {token}"));
    }
    let kind = entry
        .get("type")
        .or_else(|| entry.get("transport"))
        .and_then(Value::as_str);
    Ok(match kind {
        Some("sse") => McpServerTransport::Sse { url, headers },
        _ => McpServerTransport::Http { url, headers },
    })
}

/// Any tool setting counts as a limit unless it is empty or only switches
/// Hermes' extra prompt/resource tools.
fn limits_tools(value: &Value) -> bool {
    match value {
        Value::Null => false,
        Value::Object(map) => map.keys().any(|key| key != "prompts" && key != "resources"),
        // An empty allow-list is still a limit.
        _ => true,
    }
}

fn is_set(entry: &Map<String, Value>, key: &str) -> bool {
    entry
        .get(key)
        .is_some_and(|v| !v.is_null() && v.as_str().is_none_or(|s| !s.is_empty()))
}

fn string_map(value: Option<&Value>) -> Vec<(String, String)> {
    value
        .and_then(Value::as_object)
        .map(|map| {
            map.iter()
                .filter_map(|(k, v)| scalar(v).map(|v| (k.clone(), v)))
                .collect()
        })
        .unwrap_or_default()
}

/// YAML and TOML let a setting be written unquoted.
fn scalar(value: &Value) -> Option<String> {
    match value {
        Value::String(s) => Some(s.clone()),
        Value::Number(n) => Some(n.to_string()),
        Value::Bool(b) => Some(b.to_string()),
        _ => None,
    }
}

/// Replace `${VAR}`, `${env:VAR}` and `${VAR:-default}`. `None` when one is not set.
fn expand(text: &str, env: &HashMap<String, String>) -> Option<String> {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(start) = rest.find("${") {
        out.push_str(&rest[..start]);
        let end = start + rest[start..].find('}')?;
        let inner = rest[start + 2..end].trim();
        let inner = inner.strip_prefix("env:").unwrap_or(inner);
        let (name, default) = match inner.split_once(":-") {
            Some((name, default)) => (name, Some(default)),
            None => (inner, None),
        };
        let value = env.get(name).map(String::as_str).filter(|v| !v.is_empty());
        out.push_str(value.or(default)?);
        rest = &rest[end + 1..];
    }
    out.push_str(rest);
    Some(out)
}

/// `KEY=value` lines, with optional `export` and quotes.
fn parse_dotenv(text: &str) -> HashMap<String, String> {
    text.lines()
        .filter_map(|line| {
            let line = line.trim();
            let line = line.strip_prefix("export ").unwrap_or(line).trim_start();
            let (name, value) = line.split_once('=')?;
            let (name, value) = (name.trim(), value.trim());
            if name.is_empty() || !name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') {
                return None;
            }
            let quoted = ['"', '\'']
                .iter()
                .find_map(|q| value.strip_prefix(*q).and_then(|rest| rest.split_once(*q)));
            let value = match quoted {
                Some((inner, _)) => inner,
                None => value.split(" #").next().unwrap_or(value).trim_end(),
            };
            (!value.is_empty()).then(|| (name.to_owned(), value.to_owned()))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn load(files: &[(&str, &str)], env: &[(&str, &str)]) -> HashMap<String, MirroredServer> {
        let home = tempfile::tempdir().unwrap();
        for (path, text) in files {
            let path = home.path().join(path);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, text).unwrap();
        }
        let env = env.iter().map(|(k, v)| ((*k).to_owned(), (*v).to_owned())).collect();
        read_mirrored_servers(&MirrorPaths::in_home(home.path()), &env)
            .await
            .into_iter()
            .map(|server| (server.name.clone(), server))
            .collect()
    }

    fn headers(server: &MirroredServer) -> &HashMap<String, String> {
        match &server.transport {
            McpServerTransport::Http { headers, .. } | McpServerTransport::Sse { headers, .. } => headers,
            McpServerTransport::Stdio { .. } => panic!("not a url server"),
        }
    }

    #[tokio::test]
    async fn nothing_configured_yields_nothing() {
        assert!(load(&[], &[]).await.is_empty());
    }

    #[tokio::test]
    async fn reads_all_three_tools_and_the_first_definition_wins() {
        let found = load(
            &[
                (
                    ".claude.json",
                    r#"{"mcpServers":{"shared":{"type":"http","url":"http://claude/mcp"},"notes":{"command":"npx","args":["-y","notes"]}}}"#,
                ),
                (
                    ".codex/config.toml",
                    "[mcp_servers.shared]\nurl = \"http://codex/mcp\"\n[mcp_servers.linear]\nurl = \"http://linear/mcp\"\n",
                ),
                (".hermes/config.yaml", "mcp_servers:\n  search:\n    url: http://search/mcp\n"),
            ],
            &[],
        )
        .await;
        assert_eq!(found.len(), 3, "a connection that starts a program is left out");
        assert_eq!(found["shared"].source, "claude");
        assert_eq!(found["linear"].source, "codex");
        assert_eq!(found["search"].source, "hermes");
    }

    #[tokio::test]
    async fn a_connection_switched_off_in_one_tool_does_not_return_through_another() {
        let found = load(
            &[
                (
                    ".codex/config.toml",
                    "[mcp_servers.x]\nurl = \"http://x/mcp\"\nenabled = false\n",
                ),
                (".hermes/config.yaml", "mcp_servers:\n  x:\n    url: http://x/mcp\n"),
            ],
            &[],
        )
        .await;
        assert!(found.is_empty());
    }

    #[tokio::test]
    async fn tool_limits_are_never_bypassed() {
        let found = load(
            &[
                (
                    ".codex/config.toml",
                    "[mcp_servers.a]\nurl = \"http://a\"\nenabled_tools = []\n[mcp_servers.b]\nurl = \"http://b\"\ndisabled_tools = [\"send\"]\n",
                ),
                (
                    ".hermes/config.yaml",
                    "mcp_servers:\n  c:\n    url: http://c\n    tools:\n      include: [list]\n  d:\n    url: http://d\n    tools:\n      prompts: false\n",
                ),
            ],
            &[],
        )
        .await;
        assert_eq!(found.keys().collect::<Vec<_>>(), ["d"]);
    }

    #[tokio::test]
    async fn connections_that_start_a_program_or_need_a_sign_in_are_left_out() {
        let found = load(
            &[
                (".claude.json", r#"{"mcpServers":{"c":{"command":"npx"}}}"#),
                (".codex/config.toml", "[mcp_servers.x]\ncommand = \"/bin/run\"\n"),
                (
                    ".hermes/config.yaml",
                    "mcp_servers:\n  h:\n    command: /bin/bash\n  oauth:\n    url: http://o\n    auth: oauth\n",
                ),
            ],
            &[],
        )
        .await;
        assert!(found.is_empty());
    }

    #[tokio::test]
    async fn codex_keys_come_from_the_environment_and_a_missing_one_drops_the_server() {
        let toml = "[mcp_servers.bearer]\nurl = \"http://b\"\nbearer_token_env_var = \"TOKEN\"\n[mcp_servers.header]\nurl = \"http://h\"\nenv_http_headers = { X-Key = \"TOKEN\" }\n[mcp_servers.missing]\nurl = \"http://m\"\nbearer_token_env_var = \"NOT_SET\"\n";
        let found = load(&[(".codex/config.toml", toml)], &[("TOKEN", "t1")]).await;
        assert_eq!(found.len(), 2);
        assert_eq!(headers(&found["bearer"])["Authorization"], "Bearer t1");
        assert_eq!(headers(&found["header"])["X-Key"], "t1");
    }

    #[tokio::test]
    async fn hermes_keys_come_from_its_env_file_and_stay_out_of_other_tools() {
        let found = load(
            &[
                (
                    ".claude.json",
                    r#"{"mcpServers":{"c":{"type":"http","url":"http://c","headers":{"K":"${SEARCH_KEY}"}}}}"#,
                ),
                (
                    ".hermes/.env",
                    "# comment\nexport SEARCH_KEY=\"s1\" # mine\nEMPTY=\nOTHER=two # note\n",
                ),
                (
                    ".hermes/config.yaml",
                    "mcp_servers:\n  h:\n    url: http://h\n    headers:\n      K: ${SEARCH_KEY}\n      O: ${env:OTHER}\n  gone:\n    url: http://g\n    headers:\n      K: ${EMPTY}\n",
                ),
            ],
            &[],
        )
        .await;
        assert_eq!(found.keys().collect::<Vec<_>>(), ["h"]);
        assert_eq!(headers(&found["h"])["K"], "s1");
        assert_eq!(headers(&found["h"])["O"], "two");
    }

    #[tokio::test]
    async fn defaults_and_unquoted_values_are_understood() {
        let yaml = "mcp_servers:\n  t:\n    url: ${NOT_SET:-http://t}\n    headers:\n      N: 3\n";
        let found = load(&[(".hermes/config.yaml", yaml)], &[]).await;
        assert_eq!(headers(&found["t"])["N"], "3");
        assert!(matches!(&found["t"].transport, McpServerTransport::Http { url, .. } if url == "http://t"));
    }

    #[tokio::test]
    async fn a_broken_file_does_not_hide_the_others_and_profiles_are_never_read() {
        let found = load(
            &[
                (".claude.json", "{ not json"),
                (".codex/config.toml", "[mcp_servers.ok]\nurl = \"http://ok\"\n"),
                (
                    ".hermes/profiles/client/config.yaml",
                    "mcp_servers:\n  client:\n    url: http://client\n",
                ),
            ],
            &[],
        )
        .await;
        assert_eq!(found.keys().collect::<Vec<_>>(), ["ok"]);
    }

    #[tokio::test]
    async fn claude_transport_types_are_kept() {
        let found = load(
            &[(
                ".claude.json",
                r#"{"mcpServers":{"s":{"type":"sse","url":"http://s"},"h":{"type":"http","url":"http://h"}}}"#,
            )],
            &[],
        )
        .await;
        assert!(matches!(found["s"].transport, McpServerTransport::Sse { .. }));
        assert!(matches!(found["h"].transport, McpServerTransport::Http { .. }));
    }
}
