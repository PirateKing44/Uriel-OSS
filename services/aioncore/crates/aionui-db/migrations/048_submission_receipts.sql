-- Durable HTTP idempotency receipts for authenticated command submissions.
--
-- A client retries with the same Idempotency-Key after a lost response. A
-- completed row replays the original response; a pending row is deliberately
-- not executed again because the first process may have crossed a side-effect
-- boundary before it stopped.
CREATE TABLE submission_receipts (
    user_id TEXT NOT NULL,
    submission_key TEXT NOT NULL,
    request_hash TEXT NOT NULL,
    request_route TEXT NOT NULL,
    state TEXT NOT NULL CHECK (state IN ('pending', 'completed')),
    response_status INTEGER,
    response_content_type TEXT,
    response_body BLOB,
    created_at INTEGER NOT NULL,
    completed_at INTEGER,
    PRIMARY KEY (user_id, submission_key)
);

CREATE INDEX idx_submission_receipts_created_at
    ON submission_receipts(created_at);
