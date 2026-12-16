import type { AuthenticatedReader } from "./channels.ts";
import {
  authenticateReader,
  jsonResponse,
  loadChannelFlags,
  loadSnapshot,
} from "./channels.ts";
import { readTextLimited } from "./crypto.ts";
import {
  callWriteTool,
  isSnapshotFreeTool,
  isWriteTool,
  listChanges,
  WRITE_TOOL_DEFINITIONS,
} from "./operations.ts";
import { callTool, TOOL_DEFINITIONS } from "./tools.ts";
import type { AISnapshot, D1Database } from "./types.ts";

const SUPPORTED_VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"];
const DEFAULT_VERSION = "2025-03-26";
const MAX_MCP_BODY_BYTES = 256 * 1024; // 256 KiB
const MAX_BATCH_SIZE = 20;

interface JsonRpcRequest {
  jsonrpc?: unknown;
  id?: string | number | null;
  method?: unknown;
  params?: Record<string, unknown>;
}

interface JsonRpcResponse {
  jsonrpc: "2.0";
  id: string | number | null;
  result?: unknown;
  error?: { code: number; message: string; data?: unknown };
}

interface RequestContext {
  reader: AuthenticatedReader;
  db: D1Database;
  origin: string;
  now: Date;
  snapshotLoaded: boolean;
  snapshot: AISnapshot | null;
  allowsChanges: boolean;
}

export async function handleMcp(
  request: Request,
  db: D1Database,
  origin: string,
  now = new Date(),
): Promise<Response> {
  if (request.method !== "POST" && request.method !== "DELETE") {
    return new Response("Method Not Allowed", {
      status: 405,
      headers: { Allow: "POST, DELETE", "X-Content-Type-Options": "nosniff" },
    });
  }

  const reader = await authenticateReader(request, db, now.getTime());
  if (!reader) {
    return jsonResponse(
      { error: "unauthorized", error_description: "Valid Bearer token required." },
      401,
      {
        "WWW-Authenticate": `Bearer resource_metadata="${origin}/.well-known/oauth-protected-resource"`,
      },
    );
  }

  if (request.method === "DELETE") {
    return new Response(null, { status: 204 });
  }

  const read = await readTextLimited(request, MAX_MCP_BODY_BYTES);
  if ("tooLarge" in read) {
    return jsonResponse(rpcError(null, -32600, "Payload too large"), 413);
  }

  let body: unknown;
  try {
    body = JSON.parse(read.text);
  } catch {
    return jsonResponse(rpcError(null, -32700, "Parse error"), 400);
  }

  const ctx: RequestContext = {
    reader,
    db,
    origin,
    now,
    snapshotLoaded: false,
    snapshot: null,
    allowsChanges: false,
  };

  if (Array.isArray(body)) {
    if (body.length === 0) {
      return jsonResponse(rpcError(null, -32600, "Invalid Request"), 400);
    }
    if (body.length > MAX_BATCH_SIZE) {
      return jsonResponse(
        rpcError(null, -32600, `Batch too large (max ${MAX_BATCH_SIZE} requests).`),
        400,
      );
    }
    const responses: JsonRpcResponse[] = [];
    for (const item of body) {
      const res = await dispatchOne(item as JsonRpcRequest, ctx);
      if (res) responses.push(res);
    }
    if (responses.length === 0) return new Response(null, { status: 202 });
    return jsonResponse(responses, 200);
  }

  const res = await dispatchOne(body as JsonRpcRequest, ctx);
  if (!res) return new Response(null, { status: 202 });
  return jsonResponse(res, 200);
}

async function getSnapshot(ctx: RequestContext): Promise<{ snapshot: AISnapshot | null; allowsChanges: boolean }> {
  if (!ctx.snapshotLoaded) {
    const loaded = await loadSnapshot(ctx.db, ctx.reader.channelId);
    ctx.snapshot = loaded.snapshot;
    ctx.allowsChanges = loaded.allowsChanges;
    ctx.snapshotLoaded = true;
  }
  return { snapshot: ctx.snapshot, allowsChanges: ctx.allowsChanges };
}

async function dispatchOne(
  msg: JsonRpcRequest,
  ctx: RequestContext,
): Promise<JsonRpcResponse | null> {
  if (!msg || typeof msg !== "object" || msg.jsonrpc !== "2.0" || typeof msg.method !== "string") {
    return rpcError(null, -32600, "Invalid Request");
  }

  const isNotification = msg.id === undefined;
  const id = msg.id ?? null;

  switch (msg.method) {
    case "initialize": {
      const requested = typeof msg.params?.protocolVersion === "string" ? msg.params.protocolVersion : "";
      const protocolVersion = SUPPORTED_VERSIONS.includes(requested) ? requested : DEFAULT_VERSION;
      const flags = ctx.reader.canWrite
        ? await loadChannelFlags(ctx.db, ctx.reader.channelId)
        : { hasSnapshot: true, allowsChanges: false };
      const writable = ctx.reader.canWrite && flags.allowsChanges;
      return {
        jsonrpc: "2.0",
        id,
        result: {
          protocolVersion,
          capabilities: { tools: {} },
          serverInfo: {
            name: "grade-mcp",
            title: "Grade",
            version: "1.1.0",
            websiteUrl: "https://grade.migueltaibo.com",
            icons: [{ src: `${ctx.origin}/icon.png`, mimeType: "image/png", sizes: ["256x256"] }],
          },
          instructions: writable
            ? "The user's Grade academic tracker: read subjects/record (list_subjects), full evaluation trees (get_subject), dates (upcoming_dates), and timetable (get_schedule); or propose changes via set_grade, set_date, set_notes, add_subject, edit_evaluation, and edit_schedule. Keep node 'id' values from get_subject when editing evaluations, and use dry_run: true to preview grade impact. Queued changes are applied by Grade (undoable there); check status with list_changes."
            : "The user's Grade academic tracker (read-only access): read subjects and academic record (list_subjects), full evaluation trees and grades (get_subject), exams/deadlines (upcoming_dates), and class timetable (get_schedule).",
        },
      };
    }

    case "notifications/initialized":
    case "notifications/cancelled":
      return null;

    case "ping":
      return isNotification ? null : { jsonrpc: "2.0", id, result: {} };

    case "tools/list": {
      if (isNotification) return null;
      let includeWriteTools = false;
      if (ctx.reader.canWrite) {
        const flags = await loadChannelFlags(ctx.db, ctx.reader.channelId);
        includeWriteTools = flags.allowsChanges;
      }
      const tools = includeWriteTools
        ? [...TOOL_DEFINITIONS, ...WRITE_TOOL_DEFINITIONS]
        : TOOL_DEFINITIONS;
      return { jsonrpc: "2.0", id, result: { tools } };
    }

    case "tools/call": {
      const toolName = typeof msg.params?.name === "string" ? msg.params.name : "";
      const args =
        msg.params?.arguments && typeof msg.params.arguments === "object" && !Array.isArray(msg.params.arguments)
          ? (msg.params.arguments as Record<string, unknown>)
          : {};
      if (!toolName) {
        return rpcError(id, -32602, "Missing tool name");
      }

      // Fast path: `list_changes` does not need the snapshot blob from D1.
      if (isSnapshotFreeTool(toolName)) {
        const toolResult = await listChanges(ctx.db, ctx.reader.channelId);
        return { jsonrpc: "2.0", id, result: toolResult };
      }

      const { snapshot, allowsChanges } = await getSnapshot(ctx);
      if (!snapshot) {
        return {
          jsonrpc: "2.0",
          id,
          result: {
            content: [
              {
                type: "text",
                text: "No hay ningún snapshot sincronizado todavía. Abre Grade para enviar tus datos.",
              },
            ],
            isError: true,
          },
        };
      }

      const toolResult = isWriteTool(toolName)
        ? await callWriteTool(toolName, args, snapshot, allowsChanges, ctx.reader, ctx.db, ctx.now.getTime())
        : callTool(toolName, args, snapshot, ctx.now);
      return { jsonrpc: "2.0", id, result: toolResult };
    }

    default:
      return isNotification ? null : rpcError(id, -32601, `Method not found: ${msg.method}`);
  }
}

function rpcError(id: string | number | null, code: number, message: string): JsonRpcResponse {
  return { jsonrpc: "2.0", id, error: { code, message } };
}
