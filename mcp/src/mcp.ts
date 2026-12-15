import type { AuthenticatedReader } from "./channels.ts";
import { authenticateReader, jsonResponse, loadSnapshot } from "./channels.ts";
import { callWriteTool, isWriteTool, WRITE_TOOL_DEFINITIONS } from "./operations.ts";
import { callTool, TOOL_DEFINITIONS } from "./tools.ts";
import type { D1Database } from "./types.ts";

const SUPPORTED_VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"];
const DEFAULT_VERSION = "2025-03-26";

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

export async function handleMcp(
  request: Request,
  db: D1Database,
  origin: string,
  now = new Date(),
): Promise<Response> {
  if (request.method === "GET") {
    return new Response("Method Not Allowed", { status: 405, headers: { Allow: "POST, DELETE" } });
  }
  if (request.method === "DELETE") {
    return new Response(null, { status: 204 });
  }
  if (request.method !== "POST") {
    return new Response("Method Not Allowed", { status: 405, headers: { Allow: "POST, DELETE" } });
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

  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return jsonResponse(rpcError(null, -32700, "Parse error"), 400);
  }

  if (Array.isArray(body)) {
    if (body.length === 0) {
      return jsonResponse(rpcError(null, -32600, "Invalid Request"), 400);
    }
    const responses: JsonRpcResponse[] = [];
    for (const item of body) {
      const res = await dispatchOne(item as JsonRpcRequest, reader, db, origin, now);
      if (res) responses.push(res);
    }
    if (responses.length === 0) return new Response(null, { status: 202 });
    return jsonResponse(responses, 200);
  }

  const res = await dispatchOne(body as JsonRpcRequest, reader, db, origin, now);
  if (!res) return new Response(null, { status: 202 });
  return jsonResponse(res, 200);
}

async function dispatchOne(
  msg: JsonRpcRequest,
  reader: AuthenticatedReader,
  db: D1Database,
  origin: string,
  now: Date,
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
      return {
        jsonrpc: "2.0",
        id,
        result: {
          protocolVersion,
          capabilities: { tools: {} },
          serverInfo: {
            name: "grade-mcp",
            title: "Grade",
            version: "1.0.0",
            websiteUrl: "https://grade.migueltaibo.com",
            icons: [{ src: `${origin}/icon.png`, mimeType: "image/png", sizes: ["256x256"] }],
          },
          instructions:
            "The user's Grade academic tracker: subjects, how each is graded, grades, what's needed to pass, dates, class timetable and record (read tools), and changes to them (set_grade, set_date, set_notes, add_subject, update_item, add_item, remove_item, set_evaluation, set_schedule, add_class, change_class, remove_class). Evaluation edits support dry_run: true to preview before/after and any entered grades that would be preserved or lost; keep item 'id' values from get_subject when restructuring. Changes are queued and applied by the Grade app the next time it runs, within seconds if it's open; the user can undo them there. Check them with list_changes.",
        },
      };
    }

    case "notifications/initialized":
    case "notifications/cancelled":
      return null;

    case "ping":
      return isNotification ? null : { jsonrpc: "2.0", id, result: {} };

    case "tools/list":
      return isNotification
        ? null
        : { jsonrpc: "2.0", id, result: { tools: [...TOOL_DEFINITIONS, ...WRITE_TOOL_DEFINITIONS] } };

    case "tools/call": {
      const toolName = typeof msg.params?.name === "string" ? msg.params.name : "";
      const args =
        msg.params?.arguments && typeof msg.params.arguments === "object"
          ? (msg.params.arguments as Record<string, unknown>)
          : {};
      if (!toolName) {
        return rpcError(id, -32602, "Missing tool name");
      }

      const { snapshot } = await loadSnapshot(db, reader.channelId);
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
        ? await callWriteTool(toolName, args, snapshot, reader, db, now.getTime())
        : callTool(toolName, args, snapshot, now);
      return { jsonrpc: "2.0", id, result: toolResult };
    }

    default:
      return isNotification ? null : rpcError(id, -32601, `Method not found: ${msg.method}`);
  }
}

function rpcError(id: string | number | null, code: number, message: string): JsonRpcResponse {
  return { jsonrpc: "2.0", id, error: { code, message } };
}
