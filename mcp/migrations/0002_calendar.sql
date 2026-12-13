-- The subscribable calendar (2026-12-13). schema.sql has these for a new database.
ALTER TABLE channels ADD COLUMN calendar_ics TEXT;
ALTER TABLE channels ADD COLUMN calendar_updated_at INTEGER;
ALTER TABLE channels ADD COLUMN calendar_token_hash TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS idx_channels_calendar_token ON channels(calendar_token_hash);
