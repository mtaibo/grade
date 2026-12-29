import { authenticateWriter, jsonResponse } from "./channels.ts";
import { checkRateLimit, clientIp, randomToken, readTextLimited, sha256Hex, timingSafeEqual } from "./crypto.ts";
import type { D1Database } from "./types.ts";

// Linking an AI by approving it in Grade. The authorize page opens a request and shows a number;
// the app opens it from a link or a QR code, and the user picks that number out of three, so
// approving a request that came from someone else's screen takes more than a careless tap. The page
// then collects the answer with a secret only it has: whoever sees the QR code can't.

const LINK_TTL_MS = 10 * 60 * 1000;
const AUTH_CODE_TTL_MS = 2 * 60 * 1000;
/** How long the page can ask again for an approval whose answer got lost on the way. */
const REDELIVERY_MS = 60 * 1000;
const MAX_BODY_BYTES = 2 * 1024;
const OPEN_LIMIT = 60;
const OPEN_WINDOW_MS = 15 * 60 * 1000;

export interface LinkRequest {
  id: string;
  secret: string;
  number: number;
}

export interface AuthorizeRequest {
  clientId: string;
  clientName: string;
  redirectUri: string;
  codeChallenge: string;
  state: string;
}

export function linkURL(id: string): string {
  return `grade://link?id=${id}`;
}

/** What the redirect goes to, as people should see it before approving. */
export function redirectHost(uri: string): string {
  const url = new URL(uri);
  if (url.protocol === "https:") return url.hostname;
  if (url.protocol === "http:") return "un programa de tu ordenador";
  return `la app «${url.protocol.slice(0, -1)}»`;
}

/** A new request for an authorize page; `null` when one address asks for too many. */
export async function openLinkRequest(
  request: Request,
  db: D1Database,
  params: AuthorizeRequest,
  nowMs: number,
): Promise<LinkRequest | null> {
  const rl = await checkRateLimit(db, `link:${clientIp(request)}`, OPEN_LIMIT, OPEN_WINDOW_MS, nowMs);
  if (!rl.allowed) return null;
  await db.prepare("DELETE FROM link_requests WHERE expires_at <= ?").bind(nowMs).run();

  const id = randomToken("", 16);
  const secret = randomToken("", 32);
  const choices = randomNumbers(3);
  const number = choices[randomBelow(3)];
  await db
    .prepare(
      "INSERT INTO link_requests (id_hash, poll_hash, client_id, client_name, redirect_uri, code_challenge, state, number, choices, expires_at, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
    )
    .bind(
      await sha256Hex(id),
      await sha256Hex(secret),
      params.clientId,
      params.clientName,
      params.redirectUri,
      params.codeChallenge,
      params.state,
      number,
      JSON.stringify(choices),
      nowMs + LINK_TTL_MS,
      nowMs,
    )
    .run();
  return { id, secret, number };
}

/** POST /oauth/link/status: the authorize page asking whether the user has answered. */
export async function handleLinkStatus(request: Request, db: D1Database, nowMs = Date.now()): Promise<Response> {
  const body = await readBody(request);
  if (!body || typeof body.id !== "string" || typeof body.secret !== "string") {
    return jsonResponse({ error: "invalid_request" }, 400);
  }
  const idHash = await sha256Hex(body.id);
  const row = await db
    .prepare(
      "SELECT poll_hash, client_id, client_name, redirect_uri, code_challenge, state, status, channel_id, scope, expires_at FROM link_requests WHERE id_hash = ?",
    )
    .bind(idHash)
    .first<{
      poll_hash: string;
      client_id: string;
      client_name: string;
      redirect_uri: string;
      code_challenge: string;
      state: string;
      status: string;
      channel_id: string | null;
      scope: string | null;
      expires_at: number;
    }>();
  if (!row || row.expires_at <= nowMs || !timingSafeEqual(row.poll_hash, await sha256Hex(body.secret))) {
    return jsonResponse({ status: "expired" });
  }
  if (row.status !== "approved" || !row.channel_id) return jsonResponse({ status: row.status });

  // Handed over to whoever has the secret, and for a minute only: each time with a code of its own,
  // good for one use.
  const taken = await db
    .prepare(
      `UPDATE link_requests SET delivered_at = COALESCE(delivered_at, ?)
       WHERE id_hash = ? AND status = 'approved' AND (delivered_at IS NULL OR delivered_at > ?)`,
    )
    .bind(nowMs, idHash, nowMs - REDELIVERY_MS)
    .run();
  if ((taken.meta.changes ?? 0) !== 1) return jsonResponse({ status: "expired" });
  const redirect = await issueAuthorizationCode(
    db,
    {
      clientId: row.client_id,
      clientName: row.client_name,
      redirectUri: row.redirect_uri,
      codeChallenge: row.code_challenge,
      state: row.state,
    },
    row.channel_id,
    row.scope ?? "read",
    nowMs,
  );
  return jsonResponse({ status: "approved", redirect });
}

/** Stores a one-use authorization code and returns where to send the browser with it. */
export async function issueAuthorizationCode(
  db: D1Database,
  params: AuthorizeRequest,
  channelId: string,
  scope: string,
  nowMs: number,
): Promise<string> {
  const code = randomToken("grc_", 32);
  await db
    .prepare(
      "INSERT INTO oauth_codes (code_hash, channel_id, client_id, client_name, redirect_uri, code_challenge, scope, expires_at, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
    )
    .bind(
      await sha256Hex(code),
      channelId,
      params.clientId,
      params.clientName,
      params.redirectUri,
      params.codeChallenge,
      scope,
      nowMs + AUTH_CODE_TTL_MS,
      nowMs,
    )
    .run();
  const redirect = new URL(params.redirectUri);
  redirect.searchParams.set("code", code);
  if (params.state) redirect.searchParams.set("state", params.state);
  return redirect.toString();
}

/** GET /api/links/<id>: who's asking, for the app to show. */
export async function handleGetLink(db: D1Database, id: string, nowMs = Date.now()): Promise<Response> {
  const row = await db
    .prepare("SELECT client_name, redirect_uri, choices, expires_at FROM link_requests WHERE id_hash = ? AND status = 'pending' AND expires_at > ?")
    .bind(await sha256Hex(id), nowMs)
    .first<{ client_name: string; redirect_uri: string; choices: string; expires_at: number }>();
  if (!row) return jsonResponse({ error: "not_found" }, 404);
  return jsonResponse({
    clientName: row.client_name,
    destination: redirectHost(row.redirect_uri),
    choices: JSON.parse(row.choices),
    expiresAt: row.expires_at,
  });
}

/** POST /api/links/<id>: the user's answer. A wrong number turns the request down for good. */
export async function handleAnswerLink(
  request: Request,
  db: D1Database,
  id: string,
  nowMs = Date.now(),
): Promise<Response> {
  const body = await readBody(request);
  const auth = await authenticateWriter(request, db);
  // Saying no needs no account: whoever turned it down may never have used «Conectar con IA».
  if (!auth && body?.approve !== false) return jsonResponse({ error: "unauthorized" }, 401);
  if (!body || typeof body.approve !== "boolean") return jsonResponse({ error: "invalid_request" }, 400);

  const idHash = await sha256Hex(id);
  const row = await db
    .prepare("SELECT number, status, channel_id FROM link_requests WHERE id_hash = ? AND expires_at > ?")
    .bind(idHash, nowMs)
    .first<{ number: number; status: string; channel_id: string | null }>();
  if (!row) return jsonResponse({ error: "not_found" }, 404);

  const matches = body.number === row.number;
  const approved = Boolean(auth) && body.approve && matches;
  if (row.status !== "pending") {
    // The same yes again, because the app didn't get the answer to the first one.
    const isRepeated = approved && row.status === "approved" && row.channel_id === auth?.channelId;
    return isRepeated ? jsonResponse({ ok: true }) : jsonResponse({ error: "not_found" }, 404);
  }
  const res = await db
    .prepare("UPDATE link_requests SET status = ?, channel_id = ?, scope = ? WHERE id_hash = ? AND status = 'pending'")
    .bind(
      approved ? "approved" : "denied",
      approved && auth ? auth.channelId : null,
      approved ? (body.canWrite === true ? "read write" : "read") : null,
      idHash,
    )
    .run();
  if ((res.meta.changes ?? 0) !== 1) return jsonResponse({ error: "not_found" }, 404);
  if (body.approve && !matches) return jsonResponse({ error: "wrong_number" }, 409);
  return jsonResponse({ ok: true });
}

async function readBody(request: Request): Promise<Record<string, unknown> | null> {
  const read = await readTextLimited(request, MAX_BODY_BYTES);
  if ("tooLarge" in read) return null;
  try {
    const value = JSON.parse(read.text);
    return value && typeof value === "object" && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

function randomBelow(limit: number): number {
  const ceiling = Math.floor(0x1_0000_0000 / limit) * limit;
  for (;;) {
    const [value] = crypto.getRandomValues(new Uint32Array(1));
    if (value < ceiling) return value % limit;
  }
}

/** Different two-digit numbers. */
function randomNumbers(count: number): number[] {
  const numbers = new Set<number>();
  while (numbers.size < count) numbers.add(10 + randomBelow(90));
  return [...numbers];
}
