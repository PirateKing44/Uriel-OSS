//! Which routes the conversation runtime token may reach.
//!
//! Every agent process gets a runtime token in its environment so the bundled
//! helper CLIs can call the host as the signed-in user. A prompt-injected agent
//! holds the same token, so the token must not open every authenticated route:
//! it reaches only the routes on an explicit allow-list, and a route that names
//! a conversation must name the one the token was issued for. Any route that is
//! not listed (including every route added later) refuses the token.
//!
//! The list itself is composition policy and is supplied by the application
//! when it builds [`crate::AuthState`]; this module only matches against it.

use std::sync::Arc;

use axum::http::Method;

/// Error code for a runtime-token request to a route that is not allow-listed.
pub const RUNTIME_TOKEN_ROUTE_FORBIDDEN: &str = "RUNTIME_TOKEN_ROUTE_FORBIDDEN";
/// Error code for a runtime-token request that names another conversation.
pub const RUNTIME_TOKEN_CONVERSATION_MISMATCH: &str = "RUNTIME_TOKEN_CONVERSATION_MISMATCH";

/// One route a runtime token may call: a method and the route template exactly
/// as registered with the router (for example `/api/assistants/{id}`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuntimeRoute {
    method: Method,
    path: &'static str,
    /// Path parameter that holds a conversation id, which must equal the
    /// conversation the token is bound to.
    conversation_param: Option<&'static str>,
}

impl RuntimeRoute {
    pub const fn new(method: Method, path: &'static str) -> Self {
        Self {
            method,
            path,
            conversation_param: None,
        }
    }

    /// A route whose `param` path parameter is a conversation id; the token may
    /// only use it for its own conversation.
    pub const fn bound(method: Method, path: &'static str, param: &'static str) -> Self {
        Self {
            method,
            path,
            conversation_param: Some(param),
        }
    }

    pub fn method(&self) -> &Method {
        &self.method
    }

    pub fn path(&self) -> &'static str {
        self.path
    }

    pub fn conversation_param(&self) -> Option<&'static str> {
        self.conversation_param
    }
}

/// The routes a runtime token may reach. The default list is empty, so a host
/// that supplies none refuses the token everywhere.
#[derive(Debug, Clone, Default)]
pub struct RuntimeRouteAllowList {
    routes: Arc<[RuntimeRoute]>,
}

/// Why a runtime-token request was refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RuntimeRouteDenial {
    /// The route is human-only (not on the list), or no route template matched.
    NotAllowed,
    /// The route is allowed, but names a conversation other than the token's.
    OtherConversation,
}

impl RuntimeRouteAllowList {
    pub fn new(routes: impl IntoIterator<Item = RuntimeRoute>) -> Self {
        Self {
            routes: routes.into_iter().collect(),
        }
    }

    pub fn routes(&self) -> &[RuntimeRoute] {
        &self.routes
    }

    /// Decide one request. `template` is the matched route template (`None`
    /// when the router recorded none, which is refused); `params` are the
    /// decoded path parameters; `conversation_id` is the token's binding.
    pub fn check(
        &self,
        method: &Method,
        template: Option<&str>,
        params: &[(&str, &str)],
        conversation_id: &str,
    ) -> Result<(), RuntimeRouteDenial> {
        let template = template.ok_or(RuntimeRouteDenial::NotAllowed)?;
        let route = self
            .routes
            .iter()
            .find(|route| route.method == *method && route.path == template)
            .ok_or(RuntimeRouteDenial::NotAllowed)?;
        if let Some(param) = route.conversation_param {
            let named = params.iter().find(|(name, _)| *name == param).map(|(_, value)| *value);
            if named != Some(conversation_id) {
                return Err(RuntimeRouteDenial::OtherConversation);
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn list() -> RuntimeRouteAllowList {
        RuntimeRouteAllowList::new([
            RuntimeRoute::new(Method::GET, "/api/assistants"),
            RuntimeRoute::bound(Method::PATCH, "/api/conversations/{id}", "id"),
        ])
    }

    #[test]
    fn allows_only_the_listed_method_and_template() {
        let list = list();
        assert_eq!(list.check(&Method::GET, Some("/api/assistants"), &[], "c1"), Ok(()));
        assert_eq!(
            list.check(&Method::POST, Some("/api/assistants"), &[], "c1"),
            Err(RuntimeRouteDenial::NotAllowed)
        );
        assert_eq!(
            list.check(&Method::GET, Some("/api/assistants/{id}"), &[("id", "a")], "c1"),
            Err(RuntimeRouteDenial::NotAllowed)
        );
        assert_eq!(
            list.check(&Method::GET, None, &[], "c1"),
            Err(RuntimeRouteDenial::NotAllowed)
        );
    }

    #[test]
    fn a_conversation_route_must_name_the_tokens_conversation() {
        let list = list();
        let template = Some("/api/conversations/{id}");
        assert_eq!(list.check(&Method::PATCH, template, &[("id", "c1")], "c1"), Ok(()));
        assert_eq!(
            list.check(&Method::PATCH, template, &[("id", "c2")], "c1"),
            Err(RuntimeRouteDenial::OtherConversation)
        );
        assert_eq!(
            list.check(&Method::PATCH, template, &[], "c1"),
            Err(RuntimeRouteDenial::OtherConversation)
        );
    }

    #[test]
    fn the_default_list_refuses_everything() {
        assert_eq!(
            RuntimeRouteAllowList::default().check(&Method::GET, Some("/api/assistants"), &[], "c1"),
            Err(RuntimeRouteDenial::NotAllowed)
        );
    }
}
