//! Who owns this host.
//!
//! Some integrations act as the macOS user the host runs as (the Grok Bot
//! mirror drives that user's Grok Bot app; Hermes drives that user's Hermes
//! gateways; the integration switches turn them on). In a multi-account host
//! they belong to the host's owner alone. The composition layer decides who
//! the owner is from the host's user records; domain crates only ask, through
//! this trait, so they need no dependency on each other or on the user store.

/// Answered by the composition layer from the host's user records.
#[async_trait::async_trait]
pub trait HostOwner: Send + Sync {
    async fn is_host_owner(&self, user_id: &str) -> bool;
}

/// A fixed answer, for tests and single-user wiring.
pub struct FixedOwner(pub Option<String>);

#[async_trait::async_trait]
impl HostOwner for FixedOwner {
    async fn is_host_owner(&self, user_id: &str) -> bool {
        self.0.as_deref() == Some(user_id)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn fixed_owner_matches_only_its_user() {
        let owner = FixedOwner(Some("owner-1".into()));
        assert!(owner.is_host_owner("owner-1").await);
        assert!(!owner.is_host_owner("someone-else").await);
        assert!(!owner.is_host_owner("").await);
        assert!(!FixedOwner(None).is_host_owner("owner-1").await);
    }
}
