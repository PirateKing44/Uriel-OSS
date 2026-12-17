-- One goal per conversation (D20). A goal keeps a chat working across
-- automatic continuation rounds until it is complete, blocked, paused or
-- cleared. Every mutation is a compare-and-set on `revision`; clearing a goal
-- deletes its row. Whether a goal is armed to continue is process-local and
-- deliberately not stored: after a host restart no goal is armed.
CREATE TABLE IF NOT EXISTS conversation_goals (
    conversation_id TEXT    PRIMARY KEY NOT NULL,
    user_id         TEXT    NOT NULL,
    goal_id         TEXT    NOT NULL,
    revision        INTEGER NOT NULL CHECK (revision >= 1),
    objective       TEXT    NOT NULL,
    phase           TEXT    NOT NULL CHECK (phase IN ('active', 'paused', 'blocked', 'complete')),
    blocked_code    TEXT,
    blocked_message TEXT,
    max_goal_rounds INTEGER NOT NULL CHECK (max_goal_rounds >= 1),
    rounds_started  INTEGER NOT NULL DEFAULT 0 CHECK (rounds_started >= 0),
    created_at      INTEGER NOT NULL,
    updated_at      INTEGER NOT NULL,
    FOREIGN KEY (conversation_id) REFERENCES conversations(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_conversation_goals_phase
    ON conversation_goals(phase);
