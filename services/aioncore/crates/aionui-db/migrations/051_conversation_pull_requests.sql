-- GitHub pull requests linked to a conversation. A link is found from the
-- conversation's own tool calls (gh pr create/view/checkout, git push) or added
-- by hand. `snapshot_json` / `failure_json` hold the last poll result so the
-- chat card renders without waiting for GitHub; `terminal` stops polling once
-- the request is merged.
CREATE TABLE IF NOT EXISTS conversation_pull_requests (
    id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL,
    conversation_id TEXT NOT NULL,
    url TEXT NOT NULL,
    host TEXT NOT NULL,
    owner TEXT NOT NULL,
    name TEXT NOT NULL,
    number INTEGER NOT NULL,
    origin TEXT NOT NULL CHECK(origin IN ('created','referenced','discovered','tracked')),
    dismissed INTEGER NOT NULL DEFAULT 0,
    snapshot_json TEXT,
    failure_json TEXT,
    fetched_at INTEGER,
    failures INTEGER NOT NULL DEFAULT 0,
    terminal INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    UNIQUE(conversation_id, host, owner, name, number),
    FOREIGN KEY (conversation_id) REFERENCES conversations(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_conversation_pull_requests_conversation
    ON conversation_pull_requests(user_id, conversation_id);
CREATE INDEX IF NOT EXISTS idx_conversation_pull_requests_active
    ON conversation_pull_requests(terminal, dismissed);
