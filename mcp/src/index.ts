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
import type { Env } from "./types.ts";

export async function handleRequest(
  request: Request,
  env: Env,
  now = new Date(),
): Promise<Response> {
  if (request.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders() });
  }

  const url = new URL(request.url);
  const path = url.pathname;
  const origin = url.origin;
  const nowMs = now.getTime();

  let response: Response;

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
    response = await handleAuthorizeGet(request, env.DB);
  } else if (path === "/oauth/authorize" && request.method === "POST") {
    response = await handleAuthorizePost(request, env.DB, nowMs);
  } else if (path === "/oauth/token" && request.method === "POST") {
    response = await handleToken(request, env.DB, nowMs);
  }
  // MCP Streamable HTTP endpoint
  else if (path === "/mcp") {
    response = await handleMcp(request, env.DB, origin, now);
  }
  // App-facing channel, snapshot, pairing, and personal token API
  else if (path === "/api/channels" && request.method === "POST") {
    response = await handleCreateChannel(env.DB, nowMs);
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
    const tokenId = decodeURIComponent(path.slice("/api/tokens/".length));
    response = await handleRevokeToken(request, env.DB, tokenId);
  } else if (path === "/api/snapshot" && request.method === "DELETE") {
    response = await handleDeleteSnapshot(request, env.DB);
  } else if (path === "/api/channel" && request.method === "DELETE") {
    response = await handleDeleteChannel(request, env.DB);
  }
  // Subscribable calendars
  else if (path === "/api/calendars" && request.method === "POST") {
    response = await handleCreateCalendar(request, env.DB, nowMs);
  } else if (calendarRoute(path) && request.method === "PUT" && !calendarRoute(path)!.token) {
    response = await handlePutCalendar(request, env.DB, calendarRoute(path)!.id, nowMs);
  } else if (calendarRoute(path) && request.method === "POST" && calendarRoute(path)!.token) {
    response = await handleRenewCalendar(request, env.DB, calendarRoute(path)!.id);
  } else if (calendarRoute(path) && request.method === "DELETE" && !calendarRoute(path)!.token) {
    response = await handleDeleteCalendar(request, env.DB, calendarRoute(path)!.id);
  } else if (isFeedPath(path) && (request.method === "GET" || request.method === "HEAD")) {
    response = await handleGetFeed(request, env.DB, path);
  }
  // Changes asked for by AIs, applied by the app
  else if (path === "/api/operations" && request.method === "GET") {
    response = await handleListOperations(request, env.DB);
  } else if (path.startsWith("/api/operations/") && request.method === "POST") {
    response = await handleCompleteOperation(request, env.DB, decodeURIComponent(path.slice("/api/operations/".length)), nowMs);
  } else {
    response = jsonResponse({ error: "not_found" }, 404);
  }

  return withCors(response);
}

function corsHeaders(): Record<string, string> {
  return {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Methods": "GET, HEAD, POST, PUT, DELETE, OPTIONS",
    "Access-Control-Allow-Headers": "Authorization, Content-Type, MCP-Protocol-Version, If-None-Match",
    "Access-Control-Expose-Headers": "ETag, X-Grade-Updated-At, WWW-Authenticate",
  };
}

function withCors(response: Response): Response {
  // Redirects and immutable responses can be cloned safely into a mutable Response.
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
  fetch(request: Request, env: Env): Promise<Response> {
    return handleRequest(request, env);
  },
};
