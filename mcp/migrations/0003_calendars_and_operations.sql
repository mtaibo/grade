-- Several subscribable calendars per channel, and changes asked for by AIs (2026-12-13).
CREATE TABLE IF NOT EXISTS calendars (
  id TEXT PRIMARY KEY,
  channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
  token_hash TEXT NOT NULL UNIQUE,
  ics TEXT,
  updated_at INTEGER,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_calendars_channel ON calendars(channel_id);
-- The single calendar of 0002 becomes the channel's first one, same address.
INSERT OR IGNORE INTO calendars (id, channel_id, token_hash, ics, updated_at, created_at)
  SELECT 'legacy-' || id, id, calendar_token_hash, calendar_ics, calendar_updated_at, created_at
  FROM channels WHERE calendar_token_hash IS NOT NULL;
CREATE TABLE IF NOT EXISTS operations (
  id TEXT PRIMARY KEY,
  channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
  tool TEXT NOT NULL,
  args_json TEXT NOT NULL,
  summary TEXT NOT NULL,
  client_name TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'applied', 'failed')),
  message TEXT,
  created_at INTEGER NOT NULL,
  applied_at INTEGER
);
CREATE INDEX IF NOT EXISTS idx_operations_channel ON operations(channel_id, status);
