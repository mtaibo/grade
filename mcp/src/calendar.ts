import { authenticateWriter, jsonResponse } from "./channels.ts";
import { randomToken, sha256Hex } from "./crypto.ts";
import type { D1Database } from "./types.ts";

// The subscribable calendar: the app writes the whole .ics (it already knows how to, and every
// rule about what goes in stays in Swift), and anyone holding the feed's secret address reads it.
// Calendar apps poll the address, so it is a plain GET with no header: the secret is in the path.

const MAX_CALENDAR_BYTES = 2 * 1024 * 1024; // 2 MiB
const FEED_PATH = /^\/calendar\/(grc_[A-Za-z0-9_-]{20,})(?:\.ics)?$/;

export function isFeedPath(path: string): boolean {
  return FEED_PATH.test(path);
}

/** PUT /api/calendar: the app's .ics replaces the stored one. */
export async function handlePutCalendar(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);

  const ics = await request.text();
  if (new TextEncoder().encode(ics).byteLength > MAX_CALENDAR_BYTES) {
    return jsonResponse({ error: "payload_too_large" }, 413);
  }
  if (!ics.startsWith("BEGIN:VCALENDAR") || !ics.trimEnd().endsWith("END:VCALENDAR")) {
    return jsonResponse({ error: "invalid_calendar" }, 400);
  }
  await db
    .prepare("UPDATE channels SET calendar_ics = ?, calendar_updated_at = ? WHERE id = ?")
    .bind(ics, nowMs, auth.channelId)
    .run();
  return jsonResponse({ ok: true, updatedAt: nowMs });
}

/** POST /api/calendar/feed: a new secret address; the old one stops working at once. */
export async function handleCreateFeed(
  request: Request,
  db: D1Database,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  const token = randomToken("grc_", 32);
  await db
    .prepare("UPDATE channels SET calendar_token_hash = ? WHERE id = ?")
    .bind(await sha256Hex(token), auth.channelId)
    .run();
  return jsonResponse({ token }, 201);
}

/** DELETE /api/calendar: the calendar and its address are gone; subscribers get 404. */
export async function handleDeleteCalendar(
  request: Request,
  db: D1Database,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  await db
    .prepare(
      "UPDATE channels SET calendar_ics = NULL, calendar_updated_at = NULL, calendar_token_hash = NULL WHERE id = ?",
    )
    .bind(auth.channelId)
    .run();
  return jsonResponse({ ok: true });
}

/** GET /calendar/<token>.ics: what calendar apps subscribe to. */
export async function handleGetFeed(
  request: Request,
  db: D1Database,
  path: string,
): Promise<Response> {
  const token = FEED_PATH.exec(path)?.[1];
  if (!token) return jsonResponse({ error: "not_found" }, 404);
  const row = await db
    .prepare("SELECT calendar_ics, calendar_updated_at FROM channels WHERE calendar_token_hash = ?")
    .bind(await sha256Hex(token))
    .first<{ calendar_ics: string | null; calendar_updated_at: number | null }>();
  if (!row || !row.calendar_ics) {
    return new Response("Not found\n", { status: 404, headers: { "Content-Type": "text/plain; charset=utf-8" } });
  }
  const etag = `"${row.calendar_updated_at ?? 0}"`;
  if (request.headers.get("If-None-Match") === etag) {
    return new Response(null, { status: 304, headers: { ETag: etag } });
  }
  return new Response(request.method === "HEAD" ? null : row.calendar_ics, {
    status: 200,
    headers: {
      "Content-Type": "text/calendar; charset=utf-8",
      "Content-Disposition": 'inline; filename="Grade.ics"',
      ETag: etag,
      "Cache-Control": "no-cache",
      "X-Robots-Tag": "noindex",
    },
  });
}

/** DELETE /api/snapshot: «Conectar con IA» off while the calendar stays: the copy and every
 *  AI link go, the channel remains. */
export async function handleDeleteSnapshot(
  request: Request,
  db: D1Database,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  await db.prepare("DELETE FROM pairing_codes WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM oauth_codes WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM oauth_tokens WHERE channel_id = ?").bind(auth.channelId).run();
  await db
    .prepare("UPDATE channels SET snapshot_json = NULL, updated_at = NULL WHERE id = ?")
    .bind(auth.channelId)
    .run();
  return jsonResponse({ ok: true });
}
