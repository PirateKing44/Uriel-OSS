//! Per-user sequenced event log used to resume a WebSocket stream without gaps.
//!
//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/api/session-controller/src/history/listener.ts` (a cursor that
//! only accepts the next expected sequence) and
//! `packages/api/session-controller/src/web/controller.ts` (register the
//! listener before reading the baseline, then drain from the cut). DeepSeek
//! sequences one session's durable log. Uriel sequences each user's realtime
//! fan-out in memory, so a reconnecting or lagging client can catch up from
//! its last delivered event, and a host restart (new epoch) forces a resync.

use std::collections::VecDeque;
use std::sync::Arc;

/// Most frames retained per user for replay.
pub const MAX_REPLAY_FRAMES: usize = 4096;

/// Most serialized bytes retained per user for replay.
pub const MAX_REPLAY_BYTES: usize = 16 * 1024 * 1024;

/// One serialized, sequenced frame ready to write to a socket.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReplayFrame {
    /// Position in the user's stream. The first frame is 1.
    pub seq: u64,
    /// Complete JSON text, including `seq` and `epoch`.
    pub text: Arc<str>,
}

/// Result of asking for the frames after a cursor.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReplayRead {
    /// Frames after the cursor, oldest first. Empty when the cursor is current.
    Frames(Vec<ReplayFrame>),
    /// The cursor is older than the retained window; the client must resync.
    Evicted,
}

/// Bounded log of one user's recent frames.
#[derive(Debug)]
pub struct UserReplayLog {
    head: u64,
    frames: VecDeque<ReplayFrame>,
    bytes: usize,
    max_frames: usize,
    max_bytes: usize,
}

impl Default for UserReplayLog {
    fn default() -> Self {
        Self::with_limits(MAX_REPLAY_FRAMES, MAX_REPLAY_BYTES)
    }
}

impl UserReplayLog {
    /// Create a log with explicit retention limits.
    pub fn with_limits(max_frames: usize, max_bytes: usize) -> Self {
        Self {
            head: 0,
            frames: VecDeque::new(),
            bytes: 0,
            max_frames: max_frames.max(1),
            max_bytes,
        }
    }

    /// Sequence of the newest frame, or 0 before the first frame.
    pub fn head(&self) -> u64 {
        self.head
    }

    /// Reserve the next sequence number. Call [`Self::push`] with it next.
    pub fn next_seq(&self) -> u64 {
        self.head + 1
    }

    /// Append the frame for the sequence from [`Self::next_seq`], evicting the
    /// oldest frames beyond the retention limits. The newest frame is always kept.
    pub fn push(&mut self, text: Arc<str>) -> ReplayFrame {
        self.head += 1;
        let frame = ReplayFrame { seq: self.head, text };
        self.bytes += frame.text.len();
        self.frames.push_back(frame.clone());
        while self.frames.len() > 1 && (self.frames.len() > self.max_frames || self.bytes > self.max_bytes) {
            if let Some(evicted) = self.frames.pop_front() {
                self.bytes -= evicted.text.len();
            }
        }
        frame
    }

    /// Whether a client that has delivered everything up to `cursor` can be
    /// caught up from the retained window.
    pub fn can_resume_from(&self, cursor: u64) -> bool {
        if cursor > self.head {
            return false;
        }
        match self.frames.front() {
            Some(oldest) => cursor + 1 >= oldest.seq,
            None => cursor == self.head,
        }
    }

    /// Up to `limit` frames after `cursor`, oldest first.
    pub fn read_after(&self, cursor: u64, limit: usize) -> ReplayRead {
        if !self.can_resume_from(cursor) {
            return ReplayRead::Evicted;
        }
        let frames = self
            .frames
            .iter()
            .filter(|frame| frame.seq > cursor)
            .take(limit)
            .cloned()
            .collect();
        ReplayRead::Frames(frames)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(value: &str) -> Arc<str> {
        Arc::from(value)
    }

    fn seqs(read: ReplayRead) -> Vec<u64> {
        match read {
            ReplayRead::Frames(frames) => frames.into_iter().map(|frame| frame.seq).collect(),
            ReplayRead::Evicted => panic!("expected frames, got Evicted"),
        }
    }

    #[test]
    fn push_assigns_contiguous_sequences_from_one() {
        let mut log = UserReplayLog::default();
        assert_eq!(log.head(), 0);
        assert_eq!(log.next_seq(), 1);
        assert_eq!(log.push(text("a")).seq, 1);
        assert_eq!(log.push(text("b")).seq, 2);
        assert_eq!(log.head(), 2);
    }

    #[test]
    fn read_after_returns_only_newer_frames_in_order() {
        let mut log = UserReplayLog::default();
        for value in ["a", "b", "c", "d"] {
            log.push(text(value));
        }
        assert_eq!(seqs(log.read_after(1, 10)), vec![2, 3, 4]);
        assert_eq!(seqs(log.read_after(4, 10)), Vec::<u64>::new());
        assert_eq!(seqs(log.read_after(0, 2)), vec![1, 2]);
    }

    #[test]
    fn eviction_by_frame_count_makes_old_cursors_unresumable() {
        let mut log = UserReplayLog::with_limits(3, usize::MAX);
        for value in ["a", "b", "c", "d", "e"] {
            log.push(text(value));
        }
        // Frames 3..=5 remain, so a cursor at 2 still resumes and 1 does not.
        assert!(log.can_resume_from(2));
        assert_eq!(seqs(log.read_after(2, 10)), vec![3, 4, 5]);
        assert!(!log.can_resume_from(1));
        assert_eq!(log.read_after(1, 10), ReplayRead::Evicted);
    }

    #[test]
    fn eviction_by_bytes_keeps_the_newest_frame() {
        let mut log = UserReplayLog::with_limits(100, 4);
        log.push(text("aaa"));
        log.push(text("bbbbbbbb"));
        // The second frame alone exceeds the byte budget, but it is kept.
        assert_eq!(seqs(log.read_after(1, 10)), vec![2]);
        assert_eq!(log.read_after(0, 10), ReplayRead::Evicted);
    }

    #[test]
    fn cursor_ahead_of_head_is_rejected() {
        let mut log = UserReplayLog::default();
        log.push(text("a"));
        assert!(!log.can_resume_from(5));
        assert_eq!(log.read_after(5, 10), ReplayRead::Evicted);
    }

    #[test]
    fn empty_log_resumes_only_from_zero() {
        let log = UserReplayLog::default();
        assert!(log.can_resume_from(0));
        assert_eq!(seqs(log.read_after(0, 10)), Vec::<u64>::new());
        assert!(!log.can_resume_from(1));
    }
}
