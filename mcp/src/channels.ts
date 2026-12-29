import {
  checkRateLimit,
  clientIp,
  formatPairingCode,
  matchesIfNoneMatch,
  randomPairingCode,
  randomToken,
  randomUUID,
  readTextLimited,
  sha256Hex,
} from "./crypto.ts";
import type { AISnapshot, D1Database } from "./types.ts";

const MAX_SNAPSHOT_BYTES = 2 * 1024 * 1024; // 2 MiB
const MAX_SMALL_BODY_BYTES = 8 * 1024; // 8 KiB
const PAIRING_TTL_MS = 5 * 60 * 1000; // 5 minutes
const MAX_TOKEN_NAME_LENGTH = 80;
const MAX_TOKENS_PER_CHANNEL = 30;
const MAX_CONNECTIONS_PER_CHANNEL = 50;
const LAST_USED_THROTTLE_MS = 60 * 1000; // 1 write per minute max per token
const CHANNEL_CREATE_LIMIT = 100; // a whole university can share an address
const CHANNEL_CREATE_WINDOW_MS = 60 * 60 * 1000; // 1 hour

export interface AuthenticatedChannel {
  channelId: string;
}

export interface AuthenticatedReader {
  tokenId: string;
  channelId: string;
  name: string;
  kind: "oauth" | "personal";
  scope: string;
  canWrite: boolean;
}

export function extractBearerToken(request: Request): string | null {
  const header = request.headers.get("Authorization") ?? "";
  const match = /^Bearer\s+(.+)$/i.exec(header.trim());
  return match ? match[1].trim() : null;
}

export function scopeAllowsWrite(scope: string): boolean {
  return scope.split(/\s+/).includes("write");
}

export async function authenticateWriter(
  request: Request,
  db: D1Database,
): Promise<AuthenticatedChannel | null> {
  const token = extractBearerToken(request);
  if (!token) return null;
  const hash = await sha256Hex(token);
  const row = await db
    .prepare("SELECT id FROM channels WHERE write_token_hash = ?")
    .bind(hash)
    .first<{ id: string }>();
  return row ? { channelId: row.id } : null;
}

export async function authenticateReader(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<AuthenticatedReader | null> {
  const token = extractBearerToken(request);
  if (!token) return null;
  const hash = await sha256Hex(token);
  const row = await db
    .prepare("SELECT id, channel_id, name, kind, scope, last_used_at FROM oauth_tokens WHERE token_hash = ?")
    .bind(hash)
    .first<{
      id: string;
      channel_id: string;
      name: string;
      kind: "oauth" | "personal";
      scope: string | null;
      last_used_at: number | null;
    }>();
  if (!row) return null;

  // Throttle D1 write amplification: update last_used_at at most once per minute.
  if (row.last_used_at === null || nowMs - row.last_used_at >= LAST_USED_THROTTLE_MS) {
    await db
      .prepare("UPDATE oauth_tokens SET last_used_at = ? WHERE id = ?")
      .bind(nowMs, row.id)
      .run();
  }

  const scope = row.scope || "read";
  return {
    tokenId: row.id,
    channelId: row.channel_id,
    name: row.name,
    kind: row.kind,
    scope,
    canWrite: scopeAllowsWrite(scope),
  };
}

export interface ChannelFlags {
  hasSnapshot: boolean;
  allowsChanges: boolean;
  /** There's a timetable to read. */
  hasSchedules: boolean;
  /** The user's version of Grade has a timetable screen (absent in the copy: it does). */
  editsSchedule: boolean;
}

export async function loadChannelFlags(
  db: D1Database,
  channelId: string,
): Promise<ChannelFlags> {
  const row = await db
    .prepare(
      `SELECT allows_changes, snapshot_json IS NOT NULL AS has_snapshot,
         COALESCE(json_array_length(snapshot_json, '$.schedules'), 0) > 0 AS has_schedules,
         COALESCE(json_extract(snapshot_json, '$.editsSchedule'), 1) AS edits_schedule
       FROM channels WHERE id = ?`,
    )
    .bind(channelId)
    .first<{ allows_changes: number | null; has_snapshot: number; has_schedules: number; edits_schedule: number }>();
  if (!row) return { hasSnapshot: false, allowsChanges: false, hasSchedules: false, editsSchedule: false };
  return {
    hasSnapshot: Boolean(row.has_snapshot),
    allowsChanges: row.allows_changes === 1,
    hasSchedules: row.has_schedules === 1,
    editsSchedule: row.edits_schedule === 1,
  };
}

export async function loadSnapshot(
  db: D1Database,
  channelId: string,
): Promise<{ snapshot: AISnapshot | null; updatedAt: number | null; allowsChanges: boolean }> {
  const row = await db
    .prepare("SELECT snapshot_json, allows_changes, updated_at FROM channels WHERE id = ?")
    .bind(channelId)
    .first<{ snapshot_json: string | null; allows_changes: number | null; updated_at: number | null }>();
  if (!row || !row.snapshot_json) {
    return { snapshot: null, updatedAt: row?.updated_at ?? null, allowsChanges: false };
  }
  const snapshot = JSON.parse(row.snapshot_json) as AISnapshot;
  const allowsChanges =
    row.allows_changes !== null ? row.allows_changes === 1 : snapshot.allowsChanges !== false;
  return {
    snapshot,
    updatedAt: row.updated_at,
    allowsChanges,
  };
}

export async function handleCreateChannel(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  const rl = await checkRateLimit(
    db,
    `ch:${clientIp(request)}`,
    CHANNEL_CREATE_LIMIT,
    CHANNEL_CREATE_WINDOW_MS,
    nowMs,
  );
  if (!rl.allowed) {
    return jsonResponse(
      { error: "rate_limited", error_description: "Too many channels created. Try again later." },
      429,
      { "Retry-After": String(rl.retryAfterSeconds) },
    );
  }

  const channelId = randomUUID();
  const writeToken = randomToken("grw_", 32);
  const hash = await sha256Hex(writeToken);

  await db
    .prepare(
      "INSERT INTO channels (id, write_token_hash, snapshot_json, allows_changes, updated_at, created_at) VALUES (?, ?, NULL, NULL, NULL, ?)",
    )
    .bind(channelId, hash, nowMs)
    .run();

  return jsonResponse({ channelId, writeToken, createdAt: nowMs }, 201);
}

export async function handlePutSnapshot(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);

  const read = await readTextLimited(request, MAX_SNAPSHOT_BYTES);
  if ("tooLarge" in read) {
    return jsonResponse({ error: "payload_too_large" }, 413);
  }
  const raw = read.text;

  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }

  if (!isValidSnapshot(parsed)) {
    return jsonResponse({ error: "invalid_snapshot" }, 400);
  }

  const allowsChanges = parsed.allowsChanges === false ? 0 : 1;

  await db
    .prepare("UPDATE channels SET snapshot_json = ?, allows_changes = ?, updated_at = ? WHERE id = ?")
    .bind(raw, allowsChanges, nowMs, auth.channelId)
    .run();

  return jsonResponse({ ok: true, updatedAt: nowMs });
}

export async function handleGetSnapshot(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  const reader = await authenticateReader(request, db, nowMs);
  if (!reader) {
    return jsonResponse({ error: "unauthorized" }, 401);
  }

  // Fast path: check only `updated_at` before loading a multi-hundred-KiB snapshot blob on 304.
  const ifNoneMatch = request.headers.get("If-None-Match");
  if (ifNoneMatch) {
    const meta = await db
      .prepare("SELECT updated_at, snapshot_json IS NOT NULL AS has_snapshot FROM channels WHERE id = ?")
      .bind(reader.channelId)
      .first<{ updated_at: number | null; has_snapshot: number }>();
    if (!meta || !meta.has_snapshot) {
      return jsonResponse({ error: "no_snapshot" }, 404);
    }
    const etag = `"${meta.updated_at ?? 0}"`;
    if (matchesIfNoneMatch(ifNoneMatch, etag)) {
      return new Response(null, {
        status: 304,
        headers: { ETag: etag, "Cache-Control": "no-store" },
      });
    }
  }

  const row = await db
    .prepare("SELECT snapshot_json, updated_at FROM channels WHERE id = ?")
    .bind(reader.channelId)
    .first<{ snapshot_json: string | null; updated_at: number | null }>();

  if (!row || !row.snapshot_json) {
    return jsonResponse({ error: "no_snapshot" }, 404);
  }

  const etag = `"${row.updated_at ?? 0}"`;
  return new Response(row.snapshot_json, {
    status: 200,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      ETag: etag,
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      "X-Grade-Updated-At": String(row.updated_at ?? 0),
    },
  });
}

export async function handleCreatePairingCode(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);

  // What the AI may do, chosen in the app. Versions before that choice send no body and have a
  // switch of their own for changes, which the copy carries.
  const read = await readTextLimited(request, MAX_SMALL_BODY_BYTES);
  if ("tooLarge" in read) return jsonResponse({ error: "payload_too_large" }, 413);
  let canWrite = true;
  try {
    if (read.text.trim()) canWrite = JSON.parse(read.text)?.canWrite !== false;
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }

  // Clean up expired codes globally and replace any prior unused code for this channel.
  await db
    .prepare("DELETE FROM pairing_codes WHERE expires_at <= ? OR channel_id = ?")
    .bind(nowMs, auth.channelId)
    .run();

  const expiresAt = nowMs + PAIRING_TTL_MS;
  for (let attempt = 0; attempt < 5; attempt++) {
    const code = randomPairingCode();
    const hash = await sha256Hex(code);
    try {
      await db
        .prepare(
          "INSERT INTO pairing_codes (code_hash, channel_id, expires_at, created_at, scope) VALUES (?, ?, ?, ?, ?)",
        )
        .bind(hash, auth.channelId, expiresAt, nowMs, canWrite ? "read write" : "read")
        .run();
      return jsonResponse({
        code,
        formattedCode: formatPairingCode(code),
        expiresAt,
      }, 201);
    } catch {
      // Retry in the astronomically unlikely event of a hash collision.
    }
  }
  return jsonResponse({ error: "could_not_generate_code" }, 500);
}

export async function handleListTokens(
  request: Request,
  db: D1Database,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);

  const { results } = await db
    .prepare(
      "SELECT id, name, kind, scope, created_at, last_used_at FROM oauth_tokens WHERE channel_id = ? ORDER BY created_at DESC",
    )
    .bind(auth.channelId)
    .all<{
      id: string;
      name: string;
      kind: "oauth" | "personal";
      scope: string | null;
      created_at: number;
      last_used_at: number | null;
    }>();

  return jsonResponse({
    tokens: results.map((t) => ({
      id: t.id,
      name: t.name,
      kind: t.kind,
      scope: t.scope || "read",
      createdAt: t.created_at,
      lastUsedAt: t.last_used_at,
    })),
  });
}

export async function handleCreatePersonalToken(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);

  const count = await db
    .prepare("SELECT COUNT(*) AS n FROM oauth_tokens WHERE channel_id = ? AND kind = 'personal'")
    .bind(auth.channelId)
    .first<{ n: number }>();
  if ((count?.n ?? 0) >= MAX_TOKENS_PER_CHANNEL) {
    return jsonResponse({ error: "too_many_tokens" }, 409);
  }

  const read = await readTextLimited(request, MAX_SMALL_BODY_BYTES);
  if ("tooLarge" in read) {
    return jsonResponse({ error: "payload_too_large" }, 413);
  }

  let body: { name?: unknown; scope?: unknown; canWrite?: unknown } = {};
  try {
    if (read.text.trim()) body = JSON.parse(read.text);
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }

  const rawName = typeof body.name === "string" ? body.name.trim() : "";
  const name = rawName ? rawName.slice(0, MAX_TOKEN_NAME_LENGTH) : "Token personal";

  // Explicit scope / canWrite supported; default to "read write" (still gated by channel allows_changes)
  // for backwards compatibility with existing app builds.
  let scope = "read write";
  if (body.scope === "read" || body.canWrite === false) {
    scope = "read";
  } else if (body.scope === "read write" || body.canWrite === true) {
    scope = "read write";
  } else if (body.scope !== undefined) {
    return jsonResponse({ error: "invalid_scope" }, 400);
  }

  const id = randomUUID();
  const token = randomToken("grt_", 32);
  const hash = await sha256Hex(token);

  await db
    .prepare(
      "INSERT INTO oauth_tokens (id, token_hash, channel_id, client_id, name, kind, scope, created_at, last_used_at) VALUES (?, ?, ?, NULL, ?, 'personal', ?, ?, NULL)",
    )
    .bind(id, hash, auth.channelId, name, scope, nowMs)
    .run();

  return jsonResponse({ id, name, kind: "personal", scope, token, createdAt: nowMs }, 201);
}

/** An AI makes a new connection each time it's linked: past the limit, the longest unused go. */
export async function pruneConnections(db: D1Database, channelId: string): Promise<void> {
  await db
    .prepare(
      `DELETE FROM oauth_tokens
       WHERE channel_id = ? AND kind = 'oauth' AND id NOT IN (
         SELECT id FROM oauth_tokens
         WHERE channel_id = ? AND kind = 'oauth'
         ORDER BY COALESCE(last_used_at, created_at) DESC, rowid DESC LIMIT ?
       )`,
    )
    .bind(channelId, channelId, MAX_CONNECTIONS_PER_CHANNEL)
    .run();
}

export async function handleRevokeToken(
  request: Request,
  db: D1Database,
  tokenId: string,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);

  const res = await db
    .prepare("DELETE FROM oauth_tokens WHERE id = ? AND channel_id = ?")
    .bind(tokenId, auth.channelId)
    .run();

  if ((res.meta.changes ?? 0) === 0) {
    return jsonResponse({ error: "not_found" }, 404);
  }
  await dropPendingChanges(db, auth.channelId, tokenId);
  return jsonResponse({ ok: true });
}

/** PATCH /api/tokens/<id>: lets a connection change Grade, or only read it. */
export async function handleUpdateToken(
  request: Request,
  db: D1Database,
  tokenId: string,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  const read = await readTextLimited(request, MAX_SMALL_BODY_BYTES);
  if ("tooLarge" in read) return jsonResponse({ error: "payload_too_large" }, 413);
  let canWrite: unknown;
  try {
    canWrite = JSON.parse(read.text)?.canWrite;
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }
  if (typeof canWrite !== "boolean") return jsonResponse({ error: "invalid_request" }, 400);
  const res = await db
    .prepare("UPDATE oauth_tokens SET scope = ? WHERE id = ? AND channel_id = ?")
    .bind(canWrite ? "read write" : "read", tokenId, auth.channelId)
    .run();
  if ((res.meta.changes ?? 0) === 0) return jsonResponse({ error: "not_found" }, 404);
  if (!canWrite) await dropPendingChanges(db, auth.channelId, tokenId);
  return jsonResponse({ ok: true });
}

/** What a connection asked for and Grade hasn't applied yet doesn't outlive its permission. */
async function dropPendingChanges(db: D1Database, channelId: string, tokenId: string): Promise<void> {
  await db
    .prepare("DELETE FROM operations WHERE channel_id = ? AND token_id = ? AND status = 'pending'")
    .bind(channelId, tokenId)
    .run();
}

export async function handleDeleteChannel(
  request: Request,
  db: D1Database,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);

  // Explicit cleanup in addition to ON DELETE CASCADE, in case foreign keys are ever off.
  await db.prepare("DELETE FROM pairing_codes WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM link_requests WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM oauth_codes WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM oauth_tokens WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM calendars WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM operations WHERE channel_id = ?").bind(auth.channelId).run();
  await db.prepare("DELETE FROM channels WHERE id = ?").bind(auth.channelId).run();

  return jsonResponse({ ok: true });
}

function isValidSnapshot(value: unknown): value is AISnapshot {
  if (!value || typeof value !== "object") return false;
  const obj = value as Record<string, unknown>;
  return (
    typeof obj.version === "number" &&
    typeof obj.generatedAt === "string" &&
    typeof obj.hasStudy === "boolean" &&
    typeof obj.study === "object" &&
    obj.study !== null &&
    typeof obj.record === "object" &&
    obj.record !== null &&
    Array.isArray((obj.record as Record<string, unknown>).byYear) &&
    Array.isArray(obj.courses) &&
    Array.isArray(obj.dates) &&
    (obj.schedules === undefined || Array.isArray(obj.schedules)) &&
    (obj.archives === undefined || Array.isArray(obj.archives))
  );
}

export function jsonResponse(body: unknown, status = 200, extraHeaders?: Record<string, string>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      ...extraHeaders,
    },
  });
}
