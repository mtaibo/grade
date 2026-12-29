import { handleIconAsset, handleRootPage } from "./assets.ts";
import {
  handleCreateChannel,
  handleCreatePairingCode,
  handleCreatePersonalToken,
  handleDeleteChannel,
  handleGetSnapshot,
  handleListTokens,
  handlePutSnapshot,
  handleRevokeToken,
  handleUpdateToken,
  jsonResponse,
} from "./channels.ts";
import {
  calendarRoute,
  handleCreateCalendar,
  handleDeleteCalendar,
  handleDeleteSnapshot,
  handleGetFeed,
  handlePutCalendar,
  handleRenewCalendar,
  isFeedPath,
} from "./calendar.ts";
import { safeDecodeURIComponent } from "./crypto.ts";
import { handleCompleteOperation, handleListOperations } from "./operations.ts";
import { handleMcp } from "./mcp.ts";
import {
  handleAuthorizationServerMetadata,
  handleAuthorizeGet,
  handleAuthorizePost,
  handleProtectedResourceMetadata,
  handleRegisterClient,
  handleToken,
} from "./oauth.ts";
import { handleAnswerLink, handleGetLink, handleLinkStatus } from "./links.ts";
import type { Env } from "./types.ts";

function isCorsPublicPath(path: string): boolean {
  return (
    path === "/mcp" ||
    path === "/health" ||
    path.startsWith("/.well-known/") ||
    path === "/oauth/register" ||
    path === "/oauth/token"
  );
}

export async function handleRequest(
  request: Request,
  env: Env,
  now = new Date(),
): Promise<Response> {
  const url = new URL(request.url);
  const path = url.pathname;
  const origin = url.origin;
  const nowMs = now.getTime();

  if (request.method === "OPTIONS") {
    if (!isCorsPublicPath(path)) {
      return new Response(null, { status: 405 });
    }
    return new Response(null, { status: 204, headers: corsHeaders() });
  }

  let response: Response;
  const calRoute = calendarRoute(path);

  // Root page & Grade icon/favicon assets
  const iconResponse = handleIconAsset(request, path);
  if (iconResponse) {
    response = iconResponse;
  } else if (path === "/" && (request.method === "GET" || request.method === "HEAD")) {
    response = handleRootPage(request, origin);
  }
  // Health
  else if (path === "/health" && request.method === "GET") {
    response = jsonResponse({ ok: true, service: "grade-mcp" });
  }
  // OAuth 2.1 Discovery
  else if (
    (path === "/.well-known/oauth-protected-resource" ||
      path === "/.well-known/oauth-protected-resource/mcp") &&
    request.method === "GET"
  ) {
    response = handleProtectedResourceMetadata(origin);
  } else if (path === "/.well-known/oauth-authorization-server" && request.method === "GET") {
    response = handleAuthorizationServerMetadata(origin);
  }
  // OAuth 2.1 Flow
  else if (path === "/oauth/register" && request.method === "POST") {
    response = await handleRegisterClient(request, env.DB, nowMs);
  } else if (path === "/oauth/authorize" && request.method === "GET") {
    response = await handleAuthorizeGet(request, env.DB, nowMs);
  } else if (path === "/oauth/authorize" && request.method === "POST") {
    response = await handleAuthorizePost(request, env.DB, nowMs);
  } else if (path === "/oauth/link/status" && request.method === "POST") {
    response = await handleLinkStatus(request, env.DB, nowMs);
  } else if (path === "/oauth/token" && request.method === "POST") {
    response = await handleToken(request, env.DB, nowMs);
  }
  // MCP Streamable HTTP endpoint
  else if (path === "/mcp") {
    response = await handleMcp(request, env.DB, origin, now);
  }
  // App-facing channel, snapshot, pairing, and personal token API
  else if (path === "/api/channels" && request.method === "POST") {
    response = await handleCreateChannel(request, env.DB, nowMs);
  } else if (path === "/api/snapshot" && request.method === "PUT") {
    response = await handlePutSnapshot(request, env.DB, nowMs);
  } else if (path === "/api/snapshot" && request.method === "GET") {
    response = await handleGetSnapshot(request, env.DB, nowMs);
  } else if (path === "/api/pair" && request.method === "POST") {
    response = await handleCreatePairingCode(request, env.DB, nowMs);
  } else if (path === "/api/tokens" && request.method === "GET") {
    response = await handleListTokens(request, env.DB);
  } else if (path === "/api/tokens" && request.method === "POST") {
    response = await handleCreatePersonalToken(request, env.DB, nowMs);
  } else if (path.startsWith("/api/tokens/") && request.method === "DELETE") {
    const tokenId = safeDecodeURIComponent(path.slice("/api/tokens/".length));
    response = tokenId
      ? await handleRevokeToken(request, env.DB, tokenId)
      : jsonResponse({ error: "invalid_token_id" }, 400);
  } else if (path.startsWith("/api/tokens/") && request.method === "PATCH") {
    const tokenId = safeDecodeURIComponent(path.slice("/api/tokens/".length));
    response = tokenId
      ? await handleUpdateToken(request, env.DB, tokenId)
      : jsonResponse({ error: "invalid_token_id" }, 400);
  } else if (path.startsWith("/api/links/") && (request.method === "GET" || request.method === "POST")) {
    const linkId = path.slice("/api/links/".length);
    response = request.method === "GET"
      ? await handleGetLink(env.DB, linkId, nowMs)
      : await handleAnswerLink(request, env.DB, linkId, nowMs);
  } else if (path === "/api/snapshot" && request.method === "DELETE") {
    response = await handleDeleteSnapshot(request, env.DB);
  } else if (path === "/api/channel" && request.method === "DELETE") {
    response = await handleDeleteChannel(request, env.DB);
  }
  // Subscribable calendars
  else if (path === "/api/calendars" && request.method === "POST") {
    response = await handleCreateCalendar(request, env.DB, nowMs);
  } else if (calRoute && request.method === "PUT" && !calRoute.token) {
    response = await handlePutCalendar(request, env.DB, calRoute.id, nowMs);
  } else if (calRoute && request.method === "POST" && calRoute.token) {
    response = await handleRenewCalendar(request, env.DB, calRoute.id);
  } else if (calRoute && request.method === "DELETE" && !calRoute.token) {
    response = await handleDeleteCalendar(request, env.DB, calRoute.id);
  } else if (isFeedPath(path) && (request.method === "GET" || request.method === "HEAD")) {
    response = await handleGetFeed(request, env.DB, path);
  }
  // Changes asked for by AIs, applied by the app
  else if (path === "/api/operations" && request.method === "GET") {
    response = await handleListOperations(request, env.DB, nowMs);
  } else if (path.startsWith("/api/operations/") && request.method === "POST") {
    const opId = safeDecodeURIComponent(path.slice("/api/operations/".length));
    response = opId
      ? await handleCompleteOperation(request, env.DB, opId, nowMs)
      : jsonResponse({ error: "invalid_operation_id" }, 400);
  } else {
    response = jsonResponse({ error: "not_found" }, 404);
  }

  return isCorsPublicPath(path) ? withCors(response) : response;
}

function corsHeaders(): Record<string, string> {
  return {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Methods": "GET, HEAD, POST, DELETE, OPTIONS",
    "Access-Control-Allow-Headers": "Authorization, Content-Type, MCP-Protocol-Version, If-None-Match",
    "Access-Control-Expose-Headers": "ETag, X-Grade-Updated-At, WWW-Authenticate",
  };
}

function withCors(response: Response): Response {
  const headers = new Headers(response.headers);
  for (const [key, value] of Object.entries(corsHeaders())) {
    if (!headers.has(key)) headers.set(key, value);
  }
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    try {
      return await handleRequest(request, env);
    } catch (e) {
      console.error("Request failed", e);
      const response = jsonResponse({ error: "server_error" }, 500);
      return isCorsPublicPath(new URL(request.url).pathname) ? withCors(response) : response;
    }
  },
};
