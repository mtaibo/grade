import {
  checkRateLimit,
  clientIp,
  normalizePairingCode,
  PAIRING_CODE_PATTERN,
  randomToken,
  randomUUID,
  readTextLimited,
  sha256Base64Url,
  sha256Hex,
  timingSafeEqual,
} from "./crypto.ts";
import { jsonResponse } from "./channels.ts";
import type { D1Database } from "./types.ts";

const AUTH_CODE_TTL_MS = 2 * 60 * 1000; // 2 minutes
const MAX_OAUTH_BODY_BYTES = 8 * 1024; // 8 KiB
const MAX_REDIRECT_URIS = 10;
const MAX_REDIRECT_URI_LENGTH = 512;

const DCR_LIMIT = 20;
const DCR_WINDOW_MS = 60 * 60 * 1000; // 1 hour
const AUTHORIZE_LIMIT = 10;
const AUTHORIZE_WINDOW_MS = 15 * 60 * 1000; // 15 minutes
const TOKEN_LIMIT = 30;
const TOKEN_WINDOW_MS = 15 * 60 * 1000; // 15 minutes

const BLOCKED_CUSTOM_SCHEMES = new Set([
  "http:",
  "https:",
  "javascript:",
  "data:",
  "vbscript:",
  "file:",
  "blob:",
  "about:",
  "ftp:",
  "ws:",
  "wss:",
]);

export function handleProtectedResourceMetadata(origin: string): Response {
  return jsonResponse({
    resource: `${origin}/mcp`,
    authorization_servers: [origin],
    bearer_methods_supported: ["header"],
    scopes_supported: ["read", "write"],
  });
}

export function handleAuthorizationServerMetadata(origin: string): Response {
  return jsonResponse({
    issuer: origin,
    authorization_endpoint: `${origin}/oauth/authorize`,
    token_endpoint: `${origin}/oauth/token`,
    registration_endpoint: `${origin}/oauth/register`,
    response_types_supported: ["code"],
    grant_types_supported: ["authorization_code"],
    code_challenge_methods_supported: ["S256"],
    token_endpoint_auth_methods_supported: ["none"],
    scopes_supported: ["read", "write"],
  });
}

export async function handleRegisterClient(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  const rl = await checkRateLimit(db, `dcr:${clientIp(request)}`, DCR_LIMIT, DCR_WINDOW_MS, nowMs);
  if (!rl.allowed) {
    return jsonResponse(
      { error: "rate_limited", error_description: "Too many client registrations. Try again later." },
      429,
      { "Retry-After": String(rl.retryAfterSeconds) },
    );
  }

  const read = await readTextLimited(request, MAX_OAUTH_BODY_BYTES);
  if ("tooLarge" in read) {
    return jsonResponse({ error: "invalid_client_metadata", error_description: "Payload too large" }, 413);
  }

  let body: Record<string, unknown>;
  try {
    const parsed = JSON.parse(read.text);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return jsonResponse({ error: "invalid_client_metadata" }, 400);
    }
    body = parsed as Record<string, unknown>;
  } catch {
    return jsonResponse({ error: "invalid_client_metadata" }, 400);
  }

  const rawUris = body.redirect_uris;
  if (!Array.isArray(rawUris) || rawUris.length === 0 || rawUris.length > MAX_REDIRECT_URIS) {
    return jsonResponse(
      { error: "invalid_redirect_uri", error_description: `redirect_uris must have 1..${MAX_REDIRECT_URIS} entries` },
      400,
    );
  }

  const redirectUris: string[] = [];
  for (const item of rawUris) {
    if (
      typeof item !== "string" ||
      item.length > MAX_REDIRECT_URI_LENGTH ||
      !isAllowedRedirectUri(item)
    ) {
      return jsonResponse(
        { error: "invalid_redirect_uri", error_description: "Invalid redirect_uri" },
        400,
      );
    }
    redirectUris.push(item);
  }

  const rawName = typeof body.client_name === "string" ? body.client_name.trim() : "";
  const clientName = rawName ? rawName.slice(0, 80) : "Cliente MCP";
  const clientId = randomToken("cli_", 16);

  await db
    .prepare(
      "INSERT INTO oauth_clients (client_id, client_name, redirect_uris, created_at) VALUES (?, ?, ?, ?)",
    )
    .bind(clientId, clientName, JSON.stringify(redirectUris), nowMs)
    .run();

  return jsonResponse(
    {
      client_id: clientId,
      client_name: clientName,
      redirect_uris: redirectUris,
      grant_types: ["authorization_code"],
      response_types: ["code"],
      token_endpoint_auth_method: "none",
      client_id_issued_at: Math.floor(nowMs / 1000),
    },
    201,
  );
}

interface AuthorizeParams {
  clientId: string;
  redirectUri: string;
  codeChallenge: string;
  state: string;
  allowWrite?: boolean;
}

export async function handleAuthorizeGet(
  request: Request,
  db: D1Database,
): Promise<Response> {
  const url = new URL(request.url);
  const validation = await validateAuthorizeRequest(
    {
      clientId: url.searchParams.get("client_id") ?? "",
      redirectUri: url.searchParams.get("redirect_uri") ?? "",
      codeChallenge: url.searchParams.get("code_challenge") ?? "",
      state: url.searchParams.get("state") ?? "",
    },
    url.searchParams.get("response_type") ?? "",
    url.searchParams.get("code_challenge_method") ?? "",
    db,
  );
  if ("error" in validation) {
    return htmlResponse(renderErrorPage(validation.error), 400);
  }
  const nonce = randomToken("", 16);
  return htmlResponse(
    renderAuthorizePage(validation.clientName, validation.params, undefined, nonce),
    200,
    nonce,
  );
}

export async function handleAuthorizePost(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  // Reject cross-origin form submissions when Origin is sent by browsers.
  const requestOrigin = request.headers.get("Origin");
  const expectedOrigin = new URL(request.url).origin;
  if (requestOrigin && requestOrigin !== expectedOrigin) {
    return htmlResponse(renderErrorPage("Solicitud no permitida desde otro origen."), 403);
  }

  const rl = await checkRateLimit(
    db,
    `auth:${clientIp(request)}`,
    AUTHORIZE_LIMIT,
    AUTHORIZE_WINDOW_MS,
    nowMs,
  );
  if (!rl.allowed) {
    return htmlResponse(
      renderErrorPage("Demasiados intentos. Espera unos minutos antes de volver a intentarlo."),
      429,
      undefined,
      { "Retry-After": String(rl.retryAfterSeconds) },
    );
  }

  let form: FormData;
  try {
    form = await request.formData();
  } catch {
    return htmlResponse(renderErrorPage("Formulario de autorización no válido."), 400);
  }

  const allowWrite = form.get("allow_write") === "1";
  const params: AuthorizeParams = {
    clientId: String(form.get("client_id") ?? ""),
    redirectUri: String(form.get("redirect_uri") ?? ""),
    codeChallenge: String(form.get("code_challenge") ?? ""),
    state: String(form.get("state") ?? ""),
    allowWrite,
  };

  const validation = await validateAuthorizeRequest(params, "code", "S256", db);
  if ("error" in validation) {
    return htmlResponse(renderErrorPage(validation.error), 400);
  }

  const rawCode = normalizePairingCode(String(form.get("pairing_code") ?? ""));
  if (!PAIRING_CODE_PATTERN.test(rawCode)) {
    const nonce = randomToken("", 16);
    return htmlResponse(
      renderAuthorizePage(
        validation.clientName,
        params,
        "Introduce el código de 8 caracteres que aparece en Grade.",
        nonce,
      ),
      400,
      nonce,
    );
  }

  const codeHash = await sha256Hex(rawCode);
  const pairing = await db
    .prepare("SELECT channel_id, expires_at FROM pairing_codes WHERE code_hash = ?")
    .bind(codeHash)
    .first<{ channel_id: string; expires_at: number }>();

  if (!pairing || pairing.expires_at <= nowMs) {
    const nonce = randomToken("", 16);
    return htmlResponse(
      renderAuthorizePage(
        validation.clientName,
        params,
        "Código incorrecto o caducado. Genera uno nuevo en Grade → Cuenta → Conectar con IA.",
        nonce,
      ),
      400,
      nonce,
    );
  }

  // Consume pairing code atomically so it can only ever be redeemed once.
  const consumed = await db
    .prepare("DELETE FROM pairing_codes WHERE code_hash = ?")
    .bind(codeHash)
    .run();
  if ((consumed.meta.changes ?? 0) !== 1) {
    const nonce = randomToken("", 16);
    return htmlResponse(
      renderAuthorizePage(
        validation.clientName,
        params,
        "Este código ya ha sido usado. Genera uno nuevo en Grade.",
        nonce,
      ),
      400,
      nonce,
    );
  }

  const scope = allowWrite ? "read write" : "read";
  const authCode = randomToken("grc_", 32);
  const authCodeHash = await sha256Hex(authCode);
  await db
    .prepare(
      "INSERT INTO oauth_codes (code_hash, channel_id, client_id, client_name, redirect_uri, code_challenge, scope, expires_at, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
    )
    .bind(
      authCodeHash,
      pairing.channel_id,
      params.clientId,
      validation.clientName,
      params.redirectUri,
      params.codeChallenge,
      scope,
      nowMs + AUTH_CODE_TTL_MS,
      nowMs,
    )
    .run();

  const redirect = new URL(params.redirectUri);
  redirect.searchParams.set("code", authCode);
  if (params.state) redirect.searchParams.set("state", params.state);

  return new Response(null, {
    status: 302,
    headers: {
      Location: redirect.toString(),
      "Cache-Control": "no-store",
      "Referrer-Policy": "no-referrer",
    },
  });
}

export async function handleToken(
  request: Request,
  db: D1Database,
  nowMs = Date.now(),
): Promise<Response> {
  const rl = await checkRateLimit(db, `tok:${clientIp(request)}`, TOKEN_LIMIT, TOKEN_WINDOW_MS, nowMs);
  if (!rl.allowed) {
    return jsonResponse(
      { error: "rate_limited", error_description: "Too many token requests. Try again later." },
      429,
      { "Retry-After": String(rl.retryAfterSeconds) },
    );
  }

  const params = await parseTokenBody(request);
  if (params === "too_large") {
    return jsonResponse({ error: "invalid_request", error_description: "Payload too large" }, 413);
  }
  if (!params) {
    return jsonResponse({ error: "invalid_request" }, 400);
  }

  if (params.grant_type !== "authorization_code") {
    return jsonResponse({ error: "unsupported_grant_type" }, 400);
  }

  const code = params.code ?? "";
  const redirectUri = params.redirect_uri ?? "";
  let clientId = params.client_id ?? "";
  if (!clientId) {
    const auth = request.headers.get("Authorization") ?? "";
    const match = /^Basic\s+(.+)$/i.exec(auth.trim());
    if (match) {
      try {
        const decoded = atob(match[1].trim());
        const sep = decoded.indexOf(":");
        clientId = decodeURIComponent(sep >= 0 ? decoded.slice(0, sep) : decoded);
      } catch {
        // Ignore malformed Basic header; missing client_id fails below.
      }
    }
  }
  const codeVerifier = params.code_verifier ?? "";

  if (!code || !redirectUri || !clientId || !codeVerifier) {
    return jsonResponse({ error: "invalid_request", error_description: "Missing required parameters" }, 400);
  }

  // Opportunistically clean expired authorization codes.
  await db.prepare("DELETE FROM oauth_codes WHERE expires_at <= ?").bind(nowMs).run();

  const codeHash = await sha256Hex(code);
  const row = await db
    .prepare(
      "SELECT channel_id, client_id, client_name, redirect_uri, code_challenge, scope, expires_at FROM oauth_codes WHERE code_hash = ?",
    )
    .bind(codeHash)
    .first<{
      channel_id: string;
      client_id: string;
      client_name: string;
      redirect_uri: string;
      code_challenge: string;
      scope: string | null;
      expires_at: number;
    }>();

  if (!row || row.expires_at <= nowMs) {
    return jsonResponse({ error: "invalid_grant" }, 400);
  }

  // Consume authorization code immediately (single-use per OAuth 2.1).
  const consumed = await db
    .prepare("DELETE FROM oauth_codes WHERE code_hash = ?")
    .bind(codeHash)
    .run();
  if ((consumed.meta.changes ?? 0) !== 1) {
    return jsonResponse({ error: "invalid_grant" }, 400);
  }

  if (row.client_id !== clientId || row.redirect_uri !== redirectUri) {
    return jsonResponse({ error: "invalid_grant" }, 400);
  }

  const computedChallenge = await sha256Base64Url(codeVerifier);
  if (!timingSafeEqual(computedChallenge, row.code_challenge)) {
    return jsonResponse({ error: "invalid_grant", error_description: "PKCE verification failed" }, 400);
  }

  const scope = row.scope || "read";
  const tokenId = randomUUID();
  const accessToken = randomToken("grt_", 32);
  const tokenHash = await sha256Hex(accessToken);

  await db
    .prepare(
      "INSERT INTO oauth_tokens (id, token_hash, channel_id, client_id, name, kind, scope, created_at, last_used_at) VALUES (?, ?, ?, ?, ?, 'oauth', ?, ?, NULL)",
    )
    .bind(tokenId, tokenHash, row.channel_id, row.client_id, row.client_name, scope, nowMs)
    .run();

  return jsonResponse({
    access_token: accessToken,
    token_type: "Bearer",
    scope,
  });
}

async function validateAuthorizeRequest(
  params: AuthorizeParams,
  responseType: string,
  challengeMethod: string,
  db: D1Database,
): Promise<{ clientName: string; params: AuthorizeParams } | { error: string }> {
  if (responseType !== "code") {
    return { error: "Tipo de respuesta no soportado (se esperaba response_type=code)." };
  }
  if (challengeMethod !== "S256" || !params.codeChallenge) {
    return { error: "Se requiere PKCE con code_challenge_method=S256." };
  }
  if (!params.clientId || !params.redirectUri) {
    return { error: "Faltan client_id o redirect_uri." };
  }

  const client = await db
    .prepare("SELECT client_name, redirect_uris FROM oauth_clients WHERE client_id = ?")
    .bind(params.clientId)
    .first<{ client_name: string; redirect_uris: string }>();
  if (!client) {
    return { error: "Cliente OAuth no registrado." };
  }

  const uris = JSON.parse(client.redirect_uris) as string[];
  if (!uris.includes(params.redirectUri)) {
    return { error: "La redirect_uri no coincide con las registradas por el cliente." };
  }

  return { clientName: client.client_name, params };
}

async function parseTokenBody(request: Request): Promise<Record<string, string> | "too_large" | null> {
  const read = await readTextLimited(request, MAX_OAUTH_BODY_BYTES);
  if ("tooLarge" in read) return "too_large";

  const contentType = (request.headers.get("Content-Type") ?? "").toLowerCase();
  if (contentType.includes("application/json")) {
    try {
      const obj = JSON.parse(read.text) as Record<string, unknown>;
      if (!obj || typeof obj !== "object" || Array.isArray(obj)) return null;
      const out: Record<string, string> = {};
      for (const [k, v] of Object.entries(obj)) {
        if (typeof v === "string") out[k] = v;
      }
      return out;
    } catch {
      return null;
    }
  }
  const sp = new URLSearchParams(read.text);
  const out: Record<string, string> = {};
  for (const [k, v] of sp.entries()) out[k] = v;
  return out;
}

export function isAllowedRedirectUri(uri: string): boolean {
  let parsed: URL;
  try {
    parsed = new URL(uri);
  } catch {
    return false;
  }
  // OAuth 2.1 forbids fragments and embedded credentials in redirect URIs.
  if (parsed.hash || parsed.username || parsed.password) return false;

  if (parsed.protocol === "https:") {
    return parsed.hostname.length > 0;
  }
  if (parsed.protocol === "http:") {
    return (
      parsed.hostname === "localhost" ||
      parsed.hostname === "127.0.0.1" ||
      parsed.hostname === "[::1]"
    );
  }
  // Native/desktop clients sometimes register custom schemes (e.g. cursor://, claude://).
  if (
    /^[a-z][a-z0-9+.-]*:$/.test(parsed.protocol) &&
    !BLOCKED_CUSTOM_SCHEMES.has(parsed.protocol)
  ) {
    return true;
  }
  return false;
}

function htmlResponse(
  html: string,
  status = 200,
  scriptNonce?: string,
  extraHeaders?: Record<string, string>,
): Response {
  // Deliberately omit `form-action`: in CSP3 (Chrome/Safari), `form-action` also applies
  // to 302 redirects after a form POST, which silently blocks OAuth callback redirects to
  // external origins or custom URL schemes after the one-time pairing code is consumed.
  const cspParts = ["default-src 'none'", "style-src 'unsafe-inline'", "img-src 'self'"];
  if (scriptNonce) cspParts.push(`script-src 'nonce-${scriptNonce}'`);
  cspParts.push("frame-ancestors 'none'");
  return new Response(html, {
    status,
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
      "Referrer-Policy": "no-referrer",
      "X-Frame-Options": "DENY",
      "X-Content-Type-Options": "nosniff",
      "Content-Security-Policy": cspParts.join("; "),
      ...extraHeaders,
    },
  });
}

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

const SHARED_STYLES = `
    :root {
      color-scheme: light dark;
      --bg: #f5f5f7;
      --surface: #ffffff;
      --border: #e5e5ea;
      --text: #1d1d1f;
      --muted: #6e6e73;
      --input-bg: #ffffff;
      --input-border: #d2d2d7;
      --placeholder: #8e8e93;
      --accent: #007aff;
      --accent-hover: #0066d6;
      --focus-ring: rgba(0, 122, 255, 0.22);
      --error-bg: rgba(255, 59, 48, 0.12);
      --error-text: #d70015;
      --shadow: 0 12px 32px rgba(0, 0, 0, 0.06);
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --bg: #0b0b0c;
        --surface: #1c1c1e;
        --border: #2c2c2e;
        --text: #f5f5f7;
        --muted: #a1a1a6;
        --input-bg: #2c2c2e;
        --input-border: #3a3a3c;
        --placeholder: #636366;
        --accent: #0a84ff;
        --accent-hover: #0070e0;
        --focus-ring: rgba(10, 132, 255, 0.35);
        --error-bg: rgba(255, 69, 58, 0.18);
        --error-text: #ff6961;
        --shadow: 0 12px 32px rgba(0, 0, 0, 0.35);
      }
    }
    * { box-sizing: border-box; }
    body {
      margin: 0; min-height: 100vh; display: grid; place-items: center; padding: 24px;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
      background: var(--bg); color: var(--text);
    }
    .card {
      width: 100%; max-width: 420px; padding: 28px; border-radius: 20px;
      background: var(--surface); border: 1px solid var(--border);
      box-shadow: var(--shadow); color: var(--text);
    }
    .brand { display: flex; align-items: center; gap: 12px; margin-bottom: 12px; }
    .brand img { width: 36px; height: 36px; border-radius: 9px; border: 1px solid var(--border); flex: 0 0 auto; }
    .brand h1 { margin: 0; }
    h1 { margin: 0 0 8px; font-size: 22px; font-weight: 600; letter-spacing: -0.02em; color: var(--text); }
    p { margin: 0 0 16px; line-height: 1.45; font-size: 15px; color: var(--text); }
    .muted { color: var(--muted); font-size: 14px; }
    label { display: block; font-size: 13px; font-weight: 600; margin-bottom: 8px; color: var(--text); }
    input[type="text"] {
      width: 100%; padding: 14px 16px; font-size: 22px; letter-spacing: 0.16em;
      text-align: center; text-transform: uppercase; font-variant-numeric: tabular-nums;
      border-radius: 12px; border: 1px solid var(--input-border);
      background: var(--input-bg); color: var(--text); outline: none;
    }
    input[type="text"]::placeholder { color: var(--placeholder); }
    input[type="text"]:focus { border-color: var(--accent); box-shadow: 0 0 0 3px var(--focus-ring); }
    .perm {
      display: flex; align-items: flex-start; gap: 10px; margin-top: 14px; padding: 12px;
      border-radius: 12px; border: 1px solid var(--border); cursor: pointer; font-weight: 400;
    }
    .perm input[type="checkbox"] { margin: 3px 0 0; width: 16px; height: 16px; accent-color: var(--accent); flex: 0 0 auto; }
    .perm span { font-size: 13px; line-height: 1.4; color: var(--text); }
    .perm small { display: block; color: var(--muted); font-size: 12px; margin-top: 2px; }
    button {
      width: 100%; margin-top: 16px; padding: 13px 16px; border: 0; border-radius: 12px;
      background: var(--accent); color: #fff; font-size: 16px; font-weight: 600; cursor: pointer;
    }
    button:hover:not(:disabled) { background: var(--accent-hover); }
    button:disabled { opacity: 0.65; cursor: wait; }
    .error {
      padding: 10px 12px; border-radius: 10px; font-size: 14px;
      background: var(--error-bg); color: var(--error-text);
    }
`;

function renderAuthorizePage(
  clientName: string,
  params: AuthorizeParams,
  error?: string,
  scriptNonce = "",
): string {
  const safeClient = escapeHtml(clientName);
  const errorBanner = error
    ? `<p class="error" role="alert">${escapeHtml(error)}</p>`
    : "";
  const nonceAttr = scriptNonce ? ` nonce="${escapeHtml(scriptNonce)}"` : "";
  const checkedAttr = params.allowWrite ? " checked" : "";
  return `<!doctype html>
<html lang="es">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Conectar con Grade</title>
  <link rel="icon" href="/favicon.ico" sizes="any" />
  <link rel="icon" href="/favicon.png" type="image/png" sizes="32x32" />
  <link rel="apple-touch-icon" href="/apple-touch-icon.png" sizes="180x180" />
  <style>${SHARED_STYLES}  </style>
</head>
<body>
  <main class="card">
    <div class="brand">
      <img src="/icon.png" alt="Grade" width="36" height="36" />
      <h1>Conectar con Grade</h1>
    </div>
    <p><strong>${safeClient}</strong> pide acceso para leer tus asignaturas, notas, fechas y horario.</p>
    <p class="muted">Abre Grade → Cuenta → Conectar con IA → Obtener código de vinculación e introdúcelo aquí.</p>
    ${errorBanner}
    <form method="POST" action="/oauth/authorize">
      <input type="hidden" name="client_id" value="${escapeHtml(params.clientId)}" />
      <input type="hidden" name="redirect_uri" value="${escapeHtml(params.redirectUri)}" />
      <input type="hidden" name="code_challenge" value="${escapeHtml(params.codeChallenge)}" />
      <input type="hidden" name="state" value="${escapeHtml(params.state)}" />
      <label for="pairing_code">Código de vinculación</label>
      <input id="pairing_code" name="pairing_code" type="text" autocomplete="one-time-code" autocapitalize="characters" spellcheck="false" placeholder="ABCD-EFGH" maxlength="11" autofocus required />
      <label class="perm">
        <input type="checkbox" name="allow_write" value="1"${checkedAttr} />
        <span>
          Permitir también proponer cambios
          <small>Notas, fechas, evaluación y horario. Siempre revisables y reversibles en Grade (requiere «Permitir cambios» activo).</small>
        </span>
      </label>
      <button type="submit">Autorizar</button>
    </form>
  </main>
  <script${nonceAttr}>
    (() => {
      const form = document.querySelector("form");
      const button = form && form.querySelector('button[type="submit"]');
      if (!form || !button) return;
      let submitted = false;
      const idleLabel = button.textContent;
      form.addEventListener("submit", (event) => {
        if (submitted) {
          event.preventDefault();
          return;
        }
        submitted = true;
        button.disabled = true;
        button.textContent = "Autorizando…";
      });
      window.addEventListener("pageshow", () => {
        submitted = false;
        button.disabled = false;
        button.textContent = idleLabel;
      });
    })();
  </script>
</body>
</html>`;
}

function renderErrorPage(message: string): string {
  return `<!doctype html>
<html lang="es">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Error · Grade</title>
  <link rel="icon" href="/favicon.ico" sizes="any" />
  <link rel="icon" href="/favicon.png" type="image/png" sizes="32x32" />
  <link rel="apple-touch-icon" href="/apple-touch-icon.png" sizes="180x180" />
  <style>${SHARED_STYLES}  </style>
</head>
<body>
  <main class="card">
    <h1>No se puede autorizar</h1>
    <p class="muted">${escapeHtml(message)}</p>
  </main>
</body>
</html>`;
}
