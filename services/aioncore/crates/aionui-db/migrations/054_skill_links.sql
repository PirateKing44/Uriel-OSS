-- Linked skill imports (onboarding "Import your skills").
--
-- A linked row keeps `path` pointing at the LIVE source directory in another
-- tool's folder (Claude, Codex, Hermes, ...), so edits there show up in Uriel
-- and delivery resolves to that directory. Nothing is copied.
--
--   link_source_tool  NULL for ordinary rows; otherwise the tool the primary
--                     source belongs to (claude, codex, hermes, claude-plugin,
--                     agents, gemini).
--   link_sources      JSON array of {"sourceTool","path"}: every place the same
--                     (byte-identical) skill was found, primary first.
--   content_hash      SHA-256 over the skill directory, used to merge
--                     byte-identical skills from several sources.
--   enabled_for_all   Delivered to every chat and model without per-chat
--                     selection. Off per skill from the Skills dashboard.
ALTER TABLE skills ADD COLUMN link_source_tool TEXT;
ALTER TABLE skills ADD COLUMN link_sources TEXT;
ALTER TABLE skills ADD COLUMN content_hash TEXT;
ALTER TABLE skills ADD COLUMN enabled_for_all INTEGER NOT NULL DEFAULT 0;
