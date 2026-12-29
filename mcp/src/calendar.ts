import { authenticateWriter, jsonResponse } from "./channels.ts";
import { matchesIfNoneMatch, randomToken, randomUUID, readTextLimited, sha256Hex } from "./crypto.ts";
import type { D1Database } from "./types.ts";

// Subscribable calendars: a user can have several (one with everything, one with the timetable
// and exams, one with hand-ins…), each at its own secret address so calendar apps give each its
// own colour and show or hide it on its own. The app writes each whole .ics (every rule about what
// goes in stays in Swift); calendar apps poll the address, so the secret is in the path.

const MAX_CALENDAR_BYTES = 2 * 1024 * 1024; // 2 MiB
const MAX_CALENDARS = 12;
const FEED_PATH = /^\/calendar\/(grc_[A-Za-z0-9_-]{20,})(?:\.ics)?$/;
const CALENDAR_PATH = /^\/api\/calendars\/([0-9a-zA-Z-]{8,64})(\/token)?$/;

export function isFeedPath(path: string): boolean {
  return FEED_PATH.test(path);
}

export function calendarRoute(path: string): { id: string; token: boolean } | null {
  const match = CALENDAR_PATH.exec(path);
  return match ? { id: match[1], token: match[2] === "/token" } : null;
}

/** POST /api/calendars: a new, empty calendar and its address. */
export async function handleCreateCalendar(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  const count = await db
    .prepare("SELECT COUNT(*) AS n FROM calendars WHERE channel_id = ?")
    .bind(auth.channelId)
    .first<{ n: number }>();
  if ((count?.n ?? 0) >= MAX_CALENDARS) return jsonResponse({ error: "too_many_calendars" }, 409);
  const id = randomUUID();
  const token = randomToken("grc_", 32);
  await db
    .prepare(
      "INSERT INTO calendars (id, channel_id, token_hash, ics, updated_at, created_at) VALUES (?, ?, ?, NULL, NULL, ?)",
    )
    .bind(id, auth.channelId, await sha256Hex(token), nowMs)
    .run();
  return jsonResponse({ id, token }, 201);
}

/** PUT /api/calendars/<id>: the app's .ics replaces the stored one. */
export async function handlePutCalendar(
  request: Request,
  db: D1Database,
  id: string,
  nowMs = Date.now(),
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  const read = await readTextLimited(request, MAX_CALENDAR_BYTES);
  if ("tooLarge" in read) {
    return jsonResponse({ error: "payload_too_large" }, 413);
  }
  const ics = read.text;
  if (!ics.startsWith("BEGIN:VCALENDAR") || !ics.trimEnd().endsWith("END:VCALENDAR")) {
    return jsonResponse({ error: "invalid_calendar" }, 400);
  }
  const res = await db
    .prepare("UPDATE calendars SET ics = ?, updated_at = ? WHERE id = ? AND channel_id = ?")
    .bind(ics, nowMs, id, auth.channelId)
    .run();
  if ((res.meta.changes ?? 0) === 0) return jsonResponse({ error: "not_found" }, 404);
  return jsonResponse({ ok: true, updatedAt: nowMs });
}

/** POST /api/calendars/<id>/token: a new address for it; the old one stops working at once. */
export async function handleRenewCalendar(
  request: Request,
  db: D1Database,
  id: string,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  const token = randomToken("grc_", 32);
  const res = await db
    .prepare("UPDATE calendars SET token_hash = ? WHERE id = ? AND channel_id = ?")
    .bind(await sha256Hex(token), id, auth.channelId)
    .run();
  if ((res.meta.changes ?? 0) === 0) return jsonResponse({ error: "not_found" }, 404);
  return jsonResponse({ id, token });
}

/** DELETE /api/calendars/<id>: gone; subscribers get 404. Absent is fine. */
export async function handleDeleteCalendar(
  request: Request,
  db: D1Database,
  id: string,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  await db.prepare("DELETE FROM calendars WHERE id = ? AND channel_id = ?").bind(id, auth.channelId).run();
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
  const hash = await sha256Hex(token);

  // Avoid loading the full .ics blob on conditional 304 polling requests.
  const ifNoneMatch = request.headers.get("If-None-Match");
  if (ifNoneMatch) {
    const meta = await db
      .prepare("SELECT updated_at, ics IS NOT NULL AS has_ics FROM calendars WHERE token_hash = ?")
      .bind(hash)
      .first<{ updated_at: number | null; has_ics: number }>();
    if (!meta || !meta.has_ics) {
      return new Response("Not found\n", {
        status: 404,
        headers: { "Content-Type": "text/plain; charset=utf-8", "X-Content-Type-Options": "nosniff" },
      });
    }
    const etag = `"${meta.updated_at ?? 0}"`;
    if (matchesIfNoneMatch(ifNoneMatch, etag)) {
      return new Response(null, { status: 304, headers: { ETag: etag, "Cache-Control": "no-cache" } });
    }
  }

  const row = await db
    .prepare("SELECT ics, updated_at FROM calendars WHERE token_hash = ?")
    .bind(hash)
    .first<{ ics: string | null; updated_at: number | null }>();
  if (!row || !row.ics) {
    return new Response("Not found\n", {
      status: 404,
      headers: { "Content-Type": "text/plain; charset=utf-8", "X-Content-Type-Options": "nosniff" },
    });
  }
  const etag = `"${row.updated_at ?? 0}"`;
  return new Response(request.method === "HEAD" ? null : row.ics, {
    status: 200,
    headers: {
      "Content-Type": "text/calendar; charset=utf-8",
      "Content-Disposition": 'inline; filename="Grade.ics"',
      ETag: etag,
      "Cache-Control": "no-cache",
      "X-Robots-Tag": "noindex",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

/** DELETE /api/snapshot: «Conectar con IA» off while calendars stay: the copy, every AI link and
 *  any change an AI left pending go; the channel remains. */
export async function handleDeleteSnapshot(
  request: Request,
  db: D1Database,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  await db.prepare("DELETE FROM pairing_codes WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM link_requests WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM oauth_codes WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM oauth_tokens WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM operations WHERE channel_id = ?").bind(auth.channelId).run();
  await db
    .prepare("UPDATE channels SET snapshot_json = NULL, allows_changes = NULL, updated_at = NULL, ops_device = NULL, ops_lease_until = NULL WHERE id = ?")
    .bind(auth.channelId)
    .run();
  return jsonResponse({ ok: true });
}
