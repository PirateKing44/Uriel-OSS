//! Routes the conversation runtime token may reach through `auth_middleware`.
//!
//! Every agent process holds `AIONUI_RUNTIME_TOKEN`. On routes behind
//! `auth_middleware` it authenticates as the signed-in user and skips CSRF, so
//! it reaches only the routes listed here; every other route (forge merge,
//! open-in, export, import-agent-sessions, usage and model-manifest settings,
//! Grok Bot, Hermes, and any route added later) answers 403
//! `RUNTIME_TOKEN_ROUTE_FORBIDDEN`. A listed route that names a conversation
//! must name the token's own (403 `RUNTIME_TOKEN_CONVERSATION_MISMATCH`).
//!
//! The list is exactly what the bundled helper CLIs send with the token
//! through this channel:
//! - `aioncore config` (`commands/cmd_config.rs`), used by the `aionui-config`
//!   and `cron` built-in skills;
//! - `aioncore diagnose` (`commands/cmd_diagnose.rs`), used by the
//!   `aionui-troubleshooting` built-in skill. Its `diagnose http get` escape
//!   hatch can read only the GET routes listed here.
//!
//! The other helpers (`aioncore team`, `skills`, `session`, `goal`) call
//! `/api/runtime/*` routes that check the token themselves and are not behind
//! `auth_middleware`, so they do not appear here.
//!
//! When a helper CLI gains a call, add its route here, in the same change.

use aionui_auth::{RuntimeRoute, RuntimeRouteAllowList};
use axum::http::Method;

/// Path parameter that holds the conversation id on `/api/conversations/{id}…`.
const CONVERSATION: &str = "id";

pub(super) const HELPER_ROUTES: &[RuntimeRoute] = &[
    // Conversations: the token's own conversation only. The list is metadata
    // for `diagnose overview` / `conversations list`.
    RuntimeRoute::new(Method::GET, "/api/conversations"),
    RuntimeRoute::bound(Method::GET, "/api/conversations/{id}", CONVERSATION),
    RuntimeRoute::bound(Method::PATCH, "/api/conversations/{id}", CONVERSATION),
    RuntimeRoute::bound(Method::GET, "/api/conversations/{id}/messages", CONVERSATION),
    // Teams (diagnose teams summary).
    RuntimeRoute::new(Method::GET, "/api/teams"),
    // Assistants.
    RuntimeRoute::new(Method::GET, "/api/assistants"),
    RuntimeRoute::new(Method::POST, "/api/assistants"),
    RuntimeRoute::new(Method::POST, "/api/assistants/import"),
    RuntimeRoute::new(Method::GET, "/api/assistants/{id}"),
    RuntimeRoute::new(Method::PUT, "/api/assistants/{id}"),
    RuntimeRoute::new(Method::DELETE, "/api/assistants/{id}"),
    RuntimeRoute::new(Method::PATCH, "/api/assistants/{id}/state"),
    // Assistant rules and assistant skills.
    RuntimeRoute::new(Method::POST, "/api/skills/assistant-rule/read"),
    RuntimeRoute::new(Method::POST, "/api/skills/assistant-rule/write"),
    RuntimeRoute::new(Method::DELETE, "/api/skills/assistant-rule/{id}"),
    RuntimeRoute::new(Method::POST, "/api/skills/assistant-skill/read"),
    RuntimeRoute::new(Method::POST, "/api/skills/assistant-skill/write"),
    RuntimeRoute::new(Method::DELETE, "/api/skills/assistant-skill/{id}"),
    // Skills.
    RuntimeRoute::new(Method::GET, "/api/skills"),
    RuntimeRoute::new(Method::POST, "/api/skills/info"),
    RuntimeRoute::new(Method::GET, "/api/skills/paths"),
    RuntimeRoute::new(Method::POST, "/api/skills/import"),
    RuntimeRoute::new(Method::POST, "/api/skills/scan"),
    RuntimeRoute::new(Method::GET, "/api/skills/external-paths"),
    RuntimeRoute::new(Method::POST, "/api/skills/external-paths"),
    RuntimeRoute::new(Method::DELETE, "/api/skills/external-paths"),
    RuntimeRoute::new(Method::POST, "/api/skills/market/enable"),
    RuntimeRoute::new(Method::POST, "/api/skills/market/disable"),
    RuntimeRoute::new(Method::DELETE, "/api/skills/{name}"),
    // MCP servers.
    RuntimeRoute::new(Method::GET, "/api/mcp/servers"),
    RuntimeRoute::new(Method::POST, "/api/mcp/servers"),
    RuntimeRoute::new(Method::POST, "/api/mcp/servers/import"),
    RuntimeRoute::new(Method::GET, "/api/mcp/servers/{id}"),
    RuntimeRoute::new(Method::PUT, "/api/mcp/servers/{id}"),
    RuntimeRoute::new(Method::DELETE, "/api/mcp/servers/{id}"),
    RuntimeRoute::new(Method::POST, "/api/mcp/servers/{id}/toggle"),
    RuntimeRoute::new(Method::POST, "/api/mcp/test-connection"),
    RuntimeRoute::new(Method::GET, "/api/mcp/agent-configs"),
    RuntimeRoute::new(Method::POST, "/api/mcp/oauth/check-status"),
    RuntimeRoute::new(Method::POST, "/api/mcp/oauth/login"),
    RuntimeRoute::new(Method::POST, "/api/mcp/oauth/logout"),
    RuntimeRoute::new(Method::GET, "/api/mcp/oauth/authenticated"),
    // Model providers.
    RuntimeRoute::new(Method::GET, "/api/providers"),
    RuntimeRoute::new(Method::POST, "/api/providers"),
    RuntimeRoute::new(Method::PUT, "/api/providers/{id}"),
    RuntimeRoute::new(Method::DELETE, "/api/providers/{id}"),
    RuntimeRoute::new(Method::POST, "/api/providers/detect-protocol"),
    RuntimeRoute::new(Method::POST, "/api/providers/fetch-models"),
    RuntimeRoute::new(Method::POST, "/api/providers/{id}/models"),
    // Settings.
    RuntimeRoute::new(Method::GET, "/api/settings"),
    RuntimeRoute::new(Method::PATCH, "/api/settings"),
    RuntimeRoute::new(Method::GET, "/api/settings/client"),
    RuntimeRoute::new(Method::PUT, "/api/settings/client"),
    // Agents.
    RuntimeRoute::new(Method::POST, "/api/agents/provider-health-check"),
    RuntimeRoute::new(Method::GET, "/api/agents/management"),
    RuntimeRoute::new(Method::PATCH, "/api/agents/{id}/enabled"),
    RuntimeRoute::new(Method::GET, "/api/agents/{id}/overrides"),
    RuntimeRoute::new(Method::PUT, "/api/agents/{id}/overrides"),
    RuntimeRoute::new(Method::POST, "/api/agents/custom"),
    RuntimeRoute::new(Method::PUT, "/api/agents/custom/{id}"),
    RuntimeRoute::new(Method::DELETE, "/api/agents/custom/{id}"),
    RuntimeRoute::new(Method::POST, "/api/agents/custom/try-connect"),
    // Scheduled tasks.
    RuntimeRoute::new(Method::GET, "/api/cron/jobs"),
    RuntimeRoute::new(Method::POST, "/api/cron/jobs"),
    RuntimeRoute::new(Method::GET, "/api/cron/jobs/{id}"),
    RuntimeRoute::new(Method::PUT, "/api/cron/jobs/{id}"),
    RuntimeRoute::new(Method::DELETE, "/api/cron/jobs/{id}"),
    RuntimeRoute::new(Method::POST, "/api/cron/jobs/{id}/run"),
    RuntimeRoute::new(Method::GET, "/api/cron/jobs/{id}/skill"),
    RuntimeRoute::new(Method::POST, "/api/cron/jobs/{id}/skill"),
    RuntimeRoute::new(Method::DELETE, "/api/cron/jobs/{id}/skill"),
    // The current conversation's scheduled task (`cron` skill). The handlers
    // take the conversation from the token-verified header.
    RuntimeRoute::new(Method::GET, "/api/internal/conversation-cron/list"),
    RuntimeRoute::new(Method::POST, "/api/internal/conversation-cron/create"),
    RuntimeRoute::new(Method::PUT, "/api/internal/conversation-cron/jobs/{id}"),
];

pub(super) fn helper_route_allow_list() -> RuntimeRouteAllowList {
    RuntimeRouteAllowList::new(HELPER_ROUTES.iter().cloned())
}

#[cfg(test)]
#[path = "runtime_helper_routes_test.rs"]
mod tests;
