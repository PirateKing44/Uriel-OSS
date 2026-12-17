//! Who may use the mirror.
//!
//! The mirror reads and drives the Grok Bot app of the macOS user the host runs
//! as, so it belongs to the host's owner alone: in a multi-account host no
//! other Uriel account may read those transcripts, send as that user, or
//! receive the roster pushes. The host decides who its owner is
//! ([`aionui_auth::HostOwner`]); this crate only asks.

/// Every route answers this while the host's "Link Grok Bot" switch is off.
pub const DISABLED_CODE: &str = "GROKBOT_DISABLED";
/// Every route answers this to an account other than the host owner's.
pub const OWNER_ONLY_CODE: &str = "GROKBOT_OWNER_ONLY";
