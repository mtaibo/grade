import type { AuthenticatedReader, ChannelFlags } from "./channels.ts";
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
import { loadPending } from "./projection.ts";
import { callTool, TOOL_DEFINITIONS, type McpToolDefinition } from "./tools.ts";
import type { AISnapshot, D1Database } from "./types.ts";

const SUPPORTED_VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"];
const DEFAULT_VERSION = SUPPORTED_VERSIONS[0]; // for a client that speaks a newer one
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
      const res = await dispatchSafely(item as JsonRpcRequest, ctx);
      if (res) responses.push(res);
    }
    if (responses.length === 0) return new Response(null, { status: 202 });
    return jsonResponse(responses, 200);
  }

  const res = await dispatchSafely(body as JsonRpcRequest, ctx);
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

/** Something unexpected still gets an answer the AI can read and pass on. */
async function dispatchSafely(msg: JsonRpcRequest, ctx: RequestContext): Promise<JsonRpcResponse | null> {
  try {
    return await dispatchOne(msg, ctx);
  } catch (e) {
    console.error("MCP request failed", e);
    if (msg?.id === undefined) return null;
    return rpcError(msg.id, -32603, "Grade's server had a problem. Try again in a moment; list_changes tells whether a change was queued.");
  }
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
      const flags = await loadChannelFlags(ctx.db, ctx.reader.channelId);
      return {
        jsonrpc: "2.0",
        id,
        result: {
          protocolVersion,
          capabilities: { tools: {} },
          serverInfo: {
            name: "grade-mcp",
            title: "Grade",
            version: "2.0.0",
            websiteUrl: "https://grade.migueltaibo.com",
            icons: [{ src: `${ctx.origin}/icon.png`, mimeType: "image/png", sizes: ["256x256"] }],
          },
          instructions: instructions(ctx.reader, flags),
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
      const tools = availableTools(ctx.reader, await loadChannelFlags(ctx.db, ctx.reader.channelId));
      return {
        jsonrpc: "2.0",
        id,
        // The title goes in the annotations too, where clients of older protocol versions look.
        result: { tools: tools.map((t) => ({ ...t, annotations: { title: t.title, ...t.annotations } })) },
      };
    }

    case "tools/call": {
      // Nobody is waiting for the answer, so nobody would know what it did.
      if (isNotification) return null;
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
                text: "Grade hasn't sent the user's data yet. Ask them to open Grade on their iPhone or Mac.",
              },
            ],
            isError: true,
          },
        };
      }

      const toolResult = isWriteTool(toolName)
        ? await callWriteTool(toolName, args, snapshot, allowsChanges, ctx.reader, ctx.db, ctx.now.getTime())
        : callTool(toolName, args, snapshot, ctx.now, await loadPending(ctx.db, ctx.reader.channelId));
      return { jsonrpc: "2.0", id, result: toolResult };
    }

    default:
      return isNotification ? null : rpcError(id, -32601, `Method not found: ${msg.method}`);
  }
}

/** What this connection can use: changes only if it may, the timetable only if there is one. */
function availableTools(reader: AuthenticatedReader, flags: ChannelFlags): McpToolDefinition[] {
  const tools = reader.canWrite && flags.allowsChanges
    ? [...TOOL_DEFINITIONS, ...WRITE_TOOL_DEFINITIONS]
    : TOOL_DEFINITIONS;
  return tools.filter((tool) => {
    if (tool.name === "get_schedule") return flags.hasSchedules || flags.editsSchedule;
    if (tool.name === "edit_schedule") return flags.editsSchedule;
    return true;
  });
}

function instructions(reader: AuthenticatedReader, flags: ChannelFlags): string {
  const names = new Set(availableTools(reader, flags).map((t) => t.name));
  let text = "The user's Grade academic tracker: subjects and academic record (list_subjects), full evaluation trees and grades (get_subject), exams and deadlines (upcoming_dates), all in the user's local time";
  text += names.has("get_schedule") ? ", class timetable (get_schedule)." : ".";
  if (!names.has("set_grade")) return `${text} This connection is read-only.`;
  text += ` Changes: set_grade, set_date, set_notes, add_subject, edit_evaluation${names.has("edit_schedule") ? ", edit_schedule" : ""}.`;
  return `${text} Node 'id' values from get_subject stay the same when editing evaluations, and dry_run: true previews the effect on grades. Changes are queued: Grade applies them when it's open on the user's iPhone or Mac, and the user can undo them there. Until then reads show them as pendingChanges, and later changes can already build on them; never repeat one that's waiting. list_changes tells whether they went in.`;
}

function rpcError(id: string | number | null, code: number, message: string): JsonRpcResponse {
  return { jsonrpc: "2.0", id, error: { code, message } };
}
