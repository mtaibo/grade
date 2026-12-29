-- One device at a time applies changes, and an approved link can be collected again if the answer
-- got lost on the way (2026-12-30). Run it before deploying the Worker that uses it.
ALTER TABLE channels ADD COLUMN ops_device TEXT;
ALTER TABLE channels ADD COLUMN ops_lease_until INTEGER;
ALTER TABLE link_requests ADD COLUMN delivered_at INTEGER;
