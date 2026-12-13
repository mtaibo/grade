import {
  randomPairingCode,
  randomToken,
  randomUUID,
  sha256Hex,
} from "./crypto.ts";
import type { AISnapshot, D1Database } from "./types.ts";

const MAX_SNAPSHOT_BYTES = 2 * 1024 * 1024; // 2 MiB
const PAIRING_TTL_MS = 5 * 60 * 1000; // 5 minutes
const MAX_TOKEN_NAME_LENGTH = 80;

export interface AuthenticatedChannel {
  channelId: string;
}

export interface AuthenticatedReader {
  tokenId: string;
  channelId: string;
  name: string;
  kind: "oauth" | "personal";
}

export function extractBearerToken(request: Request): string | null {
  const header = request.headers.get("Authorization") ?? "";
  const match = /^Bearer\s+(.+)$/i.exec(header.trim());
  return match ? match[1].trim() : null;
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
    .prepare("SELECT id, channel_id, name, kind FROM oauth_tokens WHERE token_hash = ?")
    .bind(hash)
    .first<{ id: string; channel_id: string; name: string; kind: "oauth" | "personal" }>();
  if (!row) return null;
  await db
    .prepare("UPDATE oauth_tokens SET last_used_at = ? WHERE id = ?")
    .bind(nowMs, row.id)
    .run();
  return {
    tokenId: row.id,
    channelId: row.channel_id,
    name: row.name,
    kind: row.kind,
  };
}

export async function loadSnapshot(
  db: D1Database,
  channelId: string,
): Promise<{ snapshot: AISnapshot | null; updatedAt: number | null }> {
  const row = await db
    .prepare("SELECT snapshot_json, updated_at FROM channels WHERE id = ?")
    .bind(channelId)
    .first<{ snapshot_json: string | null; updated_at: number | null }>();
  if (!row || !row.snapshot_json) {
    return { snapshot: null, updatedAt: row?.updated_at ?? null };
  }
  return {
    snapshot: JSON.parse(row.snapshot_json) as AISnapshot,
    updatedAt: row.updated_at,
  };
}

export async function handleCreateChannel(
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  const channelId = randomUUID();
  const writeToken = randomToken("grw_", 32);
  const hash = await sha256Hex(writeToken);

  await db
    .prepare(
      "INSERT INTO channels (id, write_token_hash, snapshot_json, updated_at, created_at) VALUES (?, ?, NULL, NULL, ?)",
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

  const raw = await request.text();
  if (new TextEncoder().encode(raw).byteLength > MAX_SNAPSHOT_BYTES) {
    return jsonResponse({ error: "payload_too_large" }, 413);
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }

  if (!isValidSnapshot(parsed)) {
    return jsonResponse({ error: "invalid_snapshot" }, 400);
  }

  await db
    .prepare("UPDATE channels SET snapshot_json = ?, updated_at = ? WHERE id = ?")
    .bind(raw, nowMs, auth.channelId)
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

  const row = await db
    .prepare("SELECT snapshot_json, updated_at FROM channels WHERE id = ?")
    .bind(reader.channelId)
    .first<{ snapshot_json: string | null; updated_at: number | null }>();

  if (!row || !row.snapshot_json) {
    return jsonResponse({ error: "no_snapshot" }, 404);
  }

  const etag = `"${row.updated_at ?? 0}"`;
  if (request.headers.get("If-None-Match") === etag) {
    return new Response(null, { status: 304, headers: { ETag: etag } });
  }

  return new Response(row.snapshot_json, {
    status: 200,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      ETag: etag,
      "Cache-Control": "no-store",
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

  // Clean up expired codes for this channel.
  await db
    .prepare("DELETE FROM pairing_codes WHERE channel_id = ? AND expires_at <= ?")
    .bind(auth.channelId, nowMs)
    .run();

  const expiresAt = nowMs + PAIRING_TTL_MS;
  for (let attempt = 0; attempt < 5; attempt++) {
    const code = randomPairingCode();
    const hash = await sha256Hex(code);
    try {
      await db
        .prepare(
          "INSERT INTO pairing_codes (code_hash, channel_id, expires_at, created_at) VALUES (?, ?, ?, ?)",
        )
        .bind(hash, auth.channelId, expiresAt, nowMs)
        .run();
      return jsonResponse({
        code,
        formattedCode: `${code.slice(0, 3)}-${code.slice(3)}`,
        expiresAt,
      }, 201);
    } catch {
      // Retry in the unlikely case of a collision on an active 6-digit code.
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
      "SELECT id, name, kind, created_at, last_used_at FROM oauth_tokens WHERE channel_id = ? ORDER BY created_at DESC",
    )
    .bind(auth.channelId)
    .all<{
      id: string;
      name: string;
      kind: "oauth" | "personal";
      created_at: number;
      last_used_at: number | null;
    }>();

  return jsonResponse({
    tokens: results.map((t) => ({
      id: t.id,
      name: t.name,
      kind: t.kind,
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

  let body: { name?: unknown } = {};
  try {
    const text = await request.text();
    if (text.trim()) body = JSON.parse(text);
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }

  const rawName = typeof body.name === "string" ? body.name.trim() : "";
  const name = rawName ? rawName.slice(0, MAX_TOKEN_NAME_LENGTH) : "Token personal";

  const id = randomUUID();
  const token = randomToken("grt_", 32);
  const hash = await sha256Hex(token);

  await db
    .prepare(
      "INSERT INTO oauth_tokens (id, token_hash, channel_id, client_id, name, kind, created_at, last_used_at) VALUES (?, ?, ?, NULL, ?, 'personal', ?, NULL)",
    )
    .bind(id, hash, auth.channelId, name, nowMs)
    .run();

  return jsonResponse({ id, name, kind: "personal", token, createdAt: nowMs }, 201);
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
  return jsonResponse({ ok: true });
}

export async function handleDeleteChannel(
  request: Request,
  db: D1Database,
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);

  // Explicit cleanup in addition to ON DELETE CASCADE, in case foreign keys are ever off.
  await db.prepare("DELETE FROM pairing_codes WHERE channel_id = ?").bind(auth.channelId).run();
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
    Array.isArray(obj.courses) &&
    Array.isArray(obj.dates) &&
    (obj.schedules === undefined || Array.isArray(obj.schedules))
  );
}

export function jsonResponse(body: unknown, status = 200, extraHeaders?: Record<string, string>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      ...extraHeaders,
    },
  });
}
