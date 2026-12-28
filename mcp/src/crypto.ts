import type { D1Database } from "./types.ts";

const encoder = new TextEncoder();

// 32 unambiguous symbols (no 0/O, 1/I): 8 chars = 40 bits (~1.1 trillion combinations), zero modulo bias.
const PAIRING_ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ";
export const PAIRING_CODE_LENGTH = 8;
export const PAIRING_CODE_PATTERN = /^[23456789A-HJ-NP-Z]{8}$/;

export async function sha256Hex(input: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(input));
  return bytesToHex(new Uint8Array(digest));
}

export async function sha256Base64Url(input: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(input));
  return bytesToBase64Url(new Uint8Array(digest));
}

export function randomToken(prefix: string, byteLength = 32): string {
  const bytes = new Uint8Array(byteLength);
  crypto.getRandomValues(bytes);
  return `${prefix}${bytesToBase64Url(bytes)}`;
}

export function randomUUID(): string {
  return crypto.randomUUID();
}

export function randomPairingCode(): string {
  const bytes = new Uint8Array(PAIRING_CODE_LENGTH);
  crypto.getRandomValues(bytes);
  let out = "";
  for (let i = 0; i < PAIRING_CODE_LENGTH; i++) {
    out += PAIRING_ALPHABET[bytes[i] & 31];
  }
  return out;
}

export function formatPairingCode(code: string): string {
  return code.length === 8 ? `${code.slice(0, 4)}-${code.slice(4)}` : code;
}

export function normalizePairingCode(raw: string): string {
  return raw.replace(/[\s-]+/g, "").trim().toUpperCase();
}

export function timingSafeEqual(a: string, b: string): boolean {
  const aBytes = encoder.encode(a);
  const bBytes = encoder.encode(b);
  if (aBytes.length !== bBytes.length) return false;
  let diff = 0;
  for (let i = 0; i < aBytes.length; i++) {
    diff |= aBytes[i] ^ bBytes[i];
  }
  return diff === 0;
}

export function fold(text: string): string {
  return text
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase();
}

export function safeDecodeURIComponent(value: string): string | null {
  try {
    return decodeURIComponent(value);
  } catch {
    return null;
  }
}

/** RFC 9110 §13.1.2 weak ETag comparison (handles Cloudflare's `W/` prefix on compressed responses). */
export function matchesIfNoneMatch(header: string | null, etag: string): boolean {
  if (!header) return false;
  const stripWeak = (tag: string) =>
    tag.startsWith("W/") || tag.startsWith("w/") ? tag.slice(2).trim() : tag;
  const target = stripWeak(etag);
  return header.split(",").some((part) => {
    const trimmed = part.trim();
    return trimmed === "*" || stripWeak(trimmed) === target;
  });
}

export function clientIp(request: Request): string {
  const cf = request.headers.get("CF-Connecting-IP")?.trim();
  if (cf) return cf.slice(0, 64);
  const xff = request.headers.get("X-Forwarded-For")?.split(",")[0]?.trim();
  if (xff) return xff.slice(0, 64);
  return "local";
}

export async function readTextLimited(
  request: Request,
  maxBytes: number,
): Promise<{ text: string } | { tooLarge: true }> {
  const contentLength = request.headers.get("Content-Length");
  if (contentLength) {
    const declared = Number(contentLength);
    if (Number.isFinite(declared) && declared > maxBytes) {
      return { tooLarge: true };
    }
  }
  const text = await request.text();
  if (encoder.encode(text).byteLength > maxBytes) {
    return { tooLarge: true };
  }
  return { text };
}

/**
 * Fixed-window atomic rate limiter backed by D1 `rate_limits`.
 * Returns `{ allowed, remaining, retryAfterSeconds }`.
 */
export async function checkRateLimit(
  db: D1Database,
  key: string,
  limit: number,
  windowMs: number,
  nowMs = Date.now(),
): Promise<{ allowed: boolean; remaining: number; retryAfterSeconds: number }> {
  const row = await db
    .prepare(
      `INSERT INTO rate_limits (key, count, window_start) VALUES (?, 1, ?)
       ON CONFLICT(key) DO UPDATE SET
         count = CASE WHEN ? - window_start >= ? THEN 1 ELSE count + 1 END,
         window_start = CASE WHEN ? - window_start >= ? THEN ? ELSE window_start END
       RETURNING count, window_start`,
    )
    .bind(key, nowMs, nowMs, windowMs, nowMs, windowMs, nowMs)
    .first<{ count: number; window_start: number }>();

  const count = row?.count ?? 1;
  const windowStart = row?.window_start ?? nowMs;
  const allowed = count <= limit;
  const retryAfterSeconds = allowed
    ? 0
    : Math.max(1, Math.ceil((windowStart + windowMs - nowMs) / 1000));

  // The keys carry IP addresses: windows over a day old go as soon as a new one opens.
  if (count === 1) {
    await db
      .prepare("DELETE FROM rate_limits WHERE window_start < ?")
      .bind(nowMs - 24 * 60 * 60 * 1000)
      .run();
  }

  return {
    allowed,
    remaining: Math.max(0, limit - count),
    retryAfterSeconds,
  };
}

function bytesToHex(bytes: Uint8Array): string {
  let out = "";
  for (const b of bytes) out += b.toString(16).padStart(2, "0");
  return out;
}

function bytesToBase64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}
