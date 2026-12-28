import type { AuthenticatedReader } from "./channels.ts";
import { authenticateWriter, jsonResponse } from "./channels.ts";
import { fold, randomUUID, readTextLimited } from "./crypto.ts";
import {
  checkAddItem,
  checkRemoveItem,
  checkSetEvaluation,
  checkUpdateItem,
  EVALUATION_NODE_SCHEMA,
  MINIMUM_SCHEMA,
  normalizeEvaluationTreeForNewSubject,
  RECOVERY_SCHEMA,
  WEIGHT_TOLERANCE,
  type EvaluationPreview,
} from "./evaluation.ts";
import type { McpToolAnnotations, McpToolDefinition, McpToolResult } from "./tools.ts";
import type { AISnapshot, D1Database, EvaluationNode, ScheduleInfo, SubjectItem } from "./types.ts";

// Changes an AI asks for. Grade's data lives in the user's private iCloud, which no server can
// write to, so a change is checked here against the snapshot, queued, and applied by the app the
// next time it runs (within seconds when it's open). The app keeps every applied change in a log
// the user can undo from, and reports back whether it went in.

const MAX_PENDING = 100;
const MAX_COMPLETED_HISTORY = 50;
const MAX_COMPLETE_BODY_BYTES = 8 * 1024;
const MAX_SUBJECT_NAME_LENGTH = 160;
const ISO_DAY = /^\d{4}-\d{2}-\d{2}$/;
const CLOCK = /^([01]?\d|2[0-3]):[0-5]\d$/;

/** Replaces what was there; the same call twice leaves the same. */
const WRITE_REPLACE: McpToolAnnotations = {
  readOnlyHint: false,
  destructiveHint: true,
  idempotentHint: true,
  openWorldHint: false,
};

const WRITE_CREATE: McpToolAnnotations = {
  readOnlyHint: false,
  destructiveHint: false,
  idempotentHint: false,
  openWorldHint: false,
};

const WRITE_DESTRUCTIVE: McpToolAnnotations = {
  readOnlyHint: false,
  destructiveHint: true,
  idempotentHint: false,
  openWorldHint: false,
};

const READ_STATUS: McpToolAnnotations = {
  readOnlyHint: true,
  destructiveHint: false,
  idempotentHint: true,
  openWorldHint: false,
};

const subjectArg = {
  type: "string",
  description: "Subject name or id from list_subjects.",
};
const sittingArg = {
  type: "string",
  enum: ["ordinary", "extraordinary"],
  description: "Sitting: ordinary (default) or extraordinary.",
};

export const WRITE_TOOL_DEFINITIONS: McpToolDefinition[] = [
  {
    name: "set_grade",
    title: "Set a grade",
    description:
      "Enter or clear a grade on one leaf (grade or bonus) of a subject's evaluation tree. Queued for Grade to apply (undoable there).",
    inputSchema: {
      type: "object",
      properties: {
        subject: subjectArg,
        item: { type: "string", description: "Leaf id or name from get_subject." },
        value: { type: ["number", "null"], description: "Grade obtained; null clears it." },
        out_of: { type: "number", description: "Scale maximum (default: item's scale_max, usually 10)." },
        sitting: sittingArg,
      },
      required: ["subject", "item", "value"],
      additionalProperties: false,
    },
    annotations: WRITE_REPLACE,
  },
  {
    name: "set_date",
    title: "Set a date",
    description:
      "Set or clear a date: the sitting's final exam (omit 'item') or an evaluation item's due/exam date. Local time without timezone: 'YYYY-MM-DDTHH:MM' or 'YYYY-MM-DD'.",
    inputSchema: {
      type: "object",
      properties: {
        subject: subjectArg,
        item: { type: "string", description: "Item id or name; omit for the sitting's final exam." },
        sitting: sittingArg,
        date: { type: ["string", "null"], description: "'YYYY-MM-DDTHH:MM', 'YYYY-MM-DD', or null to clear." },
        end: { type: "string", description: "Optional end 'YYYY-MM-DDTHH:MM' (must be >= date)." },
      },
      required: ["subject", "date"],
      additionalProperties: false,
    },
    annotations: WRITE_REPLACE,
  },
  {
    name: "set_notes",
    title: "Write subject notes",
    description: "Replace the free-text notes of a subject.",
    inputSchema: {
      type: "object",
      properties: { subject: subjectArg, text: { type: "string" } },
      required: ["subject", "text"],
      additionalProperties: false,
    },
    annotations: WRITE_REPLACE,
  },
  {
    name: "add_subject",
    title: "Add a subject",
    description:
      "Add a subject with either flat 'items' (weights adding up to 100 or 1), a full 'evaluation' tree (same node format as edit_evaluation/get_subject), or neither (single grade).",
    inputSchema: {
      type: "object",
      properties: {
        name: { type: "string" },
        year: { type: "integer", description: "Course year (1, 2…)." },
        term: { type: "integer", description: "Degree-wide term (1=Y1T1, 3=Y2T1); omit if year-long." },
        credits: { type: "number", description: "ECTS credits (default 6)." },
        items: {
          type: "array",
          items: {
            type: "object",
            properties: {
              name: { type: "string" },
              weight: { type: "number" },
              kind: { type: "string", enum: ["exam", "quiz", "work", "other"] },
              final_exam: { type: "boolean" },
            },
            required: ["name", "weight"],
            additionalProperties: false,
          },
        },
        evaluation: {
          type: "object",
          description: "Full evaluation tree in get_subject / edit_evaluation node format.",
        },
      },
      required: ["name", "year"],
      additionalProperties: false,
    },
    annotations: WRITE_CREATE,
  },
  {
    name: "edit_evaluation",
    title: "Edit how a subject is graded",
    description:
      "Edit a subject's evaluation tree: 'update' one item/group (rename keeping grades, weight, minimum, scale, recovery, combination, absorption, formula), 'add' a child node to a group, 'remove' a child, or 'replace' the full tree. Pass 'sibling_weights' or 'rebalance: true' so weighted averages total 100%. Use 'dry_run: true' to preview preserved/lost grades.",
    inputSchema: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["update", "add", "remove", "replace"] },
        subject: subjectArg,
        sitting: sittingArg,
        item: { type: "string", description: "Target item/group id (preferred) or name (for update/remove)." },
        parent: { type: "string", description: "Parent group id or name (for add; omit for root)." },
        node: EVALUATION_NODE_SCHEMA,
        name: { type: "string" },
        weight: { type: "number", description: "Fraction or % (for update)." },
        sibling_weights: {
          type: "object",
          additionalProperties: { type: "number" },
          description: "Map of sibling id/name -> new weight (% or fraction).",
        },
        rebalance: { type: "boolean", description: "Scale siblings proportionally so group totals 100%." },
        scale_max: { type: "number" },
        minimum: MINIMUM_SCHEMA,
        recovery: RECOVERY_SCHEMA,
        combination: { type: "string", description: "'weightedAverage'|'sum'|'max'|'min'|'bestOf(N)'|'undecided'." },
        category: { type: "string", enum: ["exam", "quiz", "work", "other"] },
        final_exam: { type: "boolean" },
        absorbed_by: { type: ["string", "null"] },
        expression: { type: "string", description: "Formula using ';' for args: min(a; b), max(a; b), si(a >= b; x; y)." },
        dry_run: { type: "boolean", description: "Preview before/after and affected grades without queuing." },
      },
      required: ["action", "subject"],
      additionalProperties: false,
    },
    annotations: WRITE_DESTRUCTIVE,
  },
  {
    name: "edit_schedule",
    title: "Edit the class timetable",
    description:
      "Manage class timetables: 'configure' (create or update schedule name, start_date/end_date, free_days), 'add_class' (add recurring weekly class), 'change_class' (single-day cancel/restore/move/reset), or 'remove_class' (remove weekly class entirely or from a date).",
    inputSchema: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["configure", "add_class", "change_class", "remove_class"] },
        schedule: { type: "string", description: "Schedule name or ID (default: active)." },
        create: { type: "boolean", description: "For configure: true creates a new schedule (needs start_date & end_date)." },
        name: { type: "string", description: "Schedule name (for configure)." },
        start_date: { type: "string", description: "'YYYY-MM-DD' (for configure)." },
        end_date: { type: "string", description: "'YYYY-MM-DD' (for configure)." },
        free_days: {
          type: "array",
          description: "Replace holidays/free days (for configure).",
          items: {
            type: "object",
            properties: {
              name: { type: "string" },
              start: { type: "string" },
              end: { type: "string" },
            },
            required: ["start"],
            additionalProperties: false,
          },
        },
        subject: { type: "string", description: "Subject or class title (for add_class/change_class/remove_class)." },
        weekday: { type: "string", description: "'lunes'..'domingo' or 'monday'..'sunday'." },
        date: { type: "string", description: "Single day 'YYYY-MM-DD' (for change_class)." },
        start: { type: "string", description: "'HH:MM' (start time, or new start for change_class)." },
        end: { type: "string", description: "'HH:MM' (end time, or new end for change_class)." },
        original_start: { type: "string", description: "Planned 'HH:MM' to disambiguate (for change_class)." },
        room: { type: "string" },
        type: { type: "string", description: "Class label e.g. Teoría, Prácticas." },
        from: { type: "string", description: "'YYYY-MM-DD' (class start bound or removal start)." },
        until: { type: "string", description: "'YYYY-MM-DD' (class end bound)." },
        cancelled: { type: "boolean", description: "For change_class: cancel (true) or restore (false)." },
        reset: { type: "boolean", description: "For change_class: clear single-day override." },
        note: { type: "string", description: "For change_class: single-day note." },
      },
      required: ["action"],
      additionalProperties: false,
    },
    annotations: WRITE_DESTRUCTIVE,
  },
  {
    name: "list_changes",
    title: "Check requested changes",
    description: "List recently queued AI changes and whether Grade has applied them.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
    annotations: READ_STATUS,
  },
];

// Legacy tool names accepted in `tools/call` for seamless backwards compatibility (e.g. TPCloud Brain).
const LEGACY_WRITE_TOOLS = new Set([
  "update_item",
  "add_item",
  "remove_item",
  "set_evaluation",
  "set_schedule",
  "add_class",
  "change_class",
  "remove_class",
]);

const SCHEDULE_OPERATIONS = new Set(["set_schedule", "add_class", "change_class", "remove_class"]);

const WRITE_TOOLS = new Set([
  ...WRITE_TOOL_DEFINITIONS.map((t) => t.name),
  ...LEGACY_WRITE_TOOLS,
]);

export function isWriteTool(name: string): boolean {
  return WRITE_TOOLS.has(name);
}

/** `list_changes` does not require loading the snapshot blob from D1. */
export function isSnapshotFreeTool(name: string): boolean {
  return name === "list_changes";
}

export async function listChanges(db: D1Database, channelId: string): Promise<McpToolResult> {
  const { results } = await db
    .prepare(
      "SELECT id, summary, status, message, client_name, created_at, applied_at FROM operations WHERE channel_id = ? ORDER BY created_at DESC, rowid DESC LIMIT 30",
    )
    .bind(channelId)
    .all<{
      id: string;
      summary: string;
      status: string;
      message: string | null;
      client_name: string;
      created_at: number;
      applied_at: number | null;
    }>();
  return {
    content: [{
      type: "text",
      text: JSON.stringify({
        changes: results.map((r) => ({
          id: r.id,
          change: r.summary,
          status: r.status,
          message: r.message ?? undefined,
          askedBy: r.client_name,
          askedAt: new Date(r.created_at).toISOString(),
          appliedAt: r.applied_at ? new Date(r.applied_at).toISOString() : undefined,
        })),
      }),
    }],
  };
}

/** A write tool call: checked against permissions and snapshot, then queued for the app. */
export async function callWriteTool(
  name: string,
  args: Record<string, unknown>,
  snapshot: AISnapshot,
  allowsChanges: boolean,
  reader: AuthenticatedReader,
  db: D1Database,
  nowMs = Date.now(),
): Promise<McpToolResult> {
  if (name === "list_changes") return listChanges(db, reader.channelId);

  if (!reader.canWrite) {
    return error(
      "This connection can only read Grade. The user can let it make changes in Grade: Cuenta → Conectar con IA → this AI → «Leer y cambiar».",
    );
  }
  if (!allowsChanges || snapshot.allowsChanges === false) {
    return error("The user hasn't allowed AIs to change Grade (Cuenta → Conectar con IA).");
  }

  const pendingRow = await db
    .prepare("SELECT COUNT(*) AS n FROM operations WHERE channel_id = ? AND status = 'pending'")
    .bind(reader.channelId)
    .first<{ n: number }>();
  if ((pendingRow?.n ?? 0) >= MAX_PENDING) {
    return error("Too many changes are waiting for Grade to apply them. Ask the user to open Grade.");
  }

  // Translate consolidated tools (`edit_evaluation`, `edit_schedule`) to the canonical app op tool.
  let opTool: string;
  let opArgs: Record<string, unknown>;
  try {
    ({ opTool, opArgs } = resolveOperationTool(name, args));
  } catch (e) {
    return error((e as Error).message);
  }

  if (snapshot.editsSchedule === false && SCHEDULE_OPERATIONS.has(opTool)) {
    return error("The user's version of Grade has no class timetable, so it can't be changed.");
  }

  // For schedule mutations, check whether prior pending schedule edits exist before strict snapshot lookup.
  let hasPendingScheduleOps = false;
  if (opTool === "change_class" || opTool === "remove_class") {
    const row = await db
      .prepare(
        "SELECT 1 AS x FROM operations WHERE channel_id = ? AND status = 'pending' AND tool IN ('set_schedule', 'add_class') LIMIT 1",
      )
      .bind(reader.channelId)
      .first<{ x: number }>();
    hasPendingScheduleOps = Boolean(row);
  }

  let checked: { args: Record<string, unknown>; summary: string; preview?: EvaluationPreview };
  try {
    checked = check(opTool, opArgs, snapshot, { hasPendingScheduleOps });
  } catch (e) {
    return error(await explainMissingSchedule((e as Error).message, db, reader.channelId));
  }

  if (opArgs.dry_run === true && checked.preview) {
    return {
      content: [{
        type: "text",
        text: JSON.stringify({
          dryRun: true,
          change: checked.summary,
          ...checked.preview,
        }),
      }],
    };
  }

  const id = randomUUID();
  await db
    .prepare(
      "INSERT INTO operations (id, channel_id, tool, args_json, summary, client_name, status, created_at, token_id) VALUES (?, ?, ?, ?, ?, ?, 'pending', ?, ?)",
    )
    .bind(id, reader.channelId, opTool, JSON.stringify(checked.args), checked.summary, reader.name, nowMs, reader.tokenId)
    .run();
  const responsePayload: Record<string, unknown> = {
    queued: true,
    id,
    change: checked.summary,
    note: "Grade applies it the next time it runs on the user's iPhone or Mac (within seconds if it's open), and the user can undo it there. Check with list_changes.",
  };
  if (checked.preview?.lostGrades.length) {
    responsePayload.lostGrades = checked.preview.lostGrades;
  }
  return {
    content: [{
      type: "text",
      text: JSON.stringify(responsePayload),
    }],
  };
}

function resolveOperationTool(
  name: string,
  args: Record<string, unknown>,
): { opTool: string; opArgs: Record<string, unknown> } {
  if (name === "edit_evaluation") {
    const action = typeof args.action === "string" ? args.action.trim().toLowerCase() : "";
    switch (action) {
      case "update":
        return { opTool: "update_item", opArgs: args };
      case "add":
        return {
          opTool: "add_item",
          opArgs: { ...args, item: args.node ?? args.item },
        };
      case "remove":
        return { opTool: "remove_item", opArgs: args };
      case "replace":
        return {
          opTool: "set_evaluation",
          opArgs: { ...args, evaluation: args.node ?? args.evaluation },
        };
      default:
        throw new Error("'action' must be one of: update, add, remove, replace.");
    }
  }
  if (name === "edit_schedule") {
    const action = typeof args.action === "string" ? args.action.trim().toLowerCase() : "";
    switch (action) {
      case "configure":
      case "set_schedule":
        return { opTool: "set_schedule", opArgs: args };
      case "add_class":
        return { opTool: "add_class", opArgs: args };
      case "change_class":
        return { opTool: "change_class", opArgs: args };
      case "remove_class":
        return { opTool: "remove_class", opArgs: args };
      default:
        throw new Error("'action' must be one of: configure, add_class, change_class, remove_class.");
    }
  }
  return { opTool: name, opArgs: args };
}

// MARK: - Checking each change against the snapshot

function check(
  name: string,
  args: Record<string, unknown>,
  snapshot: AISnapshot,
  ctx: { hasPendingScheduleOps: boolean },
): { args: Record<string, unknown>; summary: string; preview?: EvaluationPreview } {
  switch (name) {
    case "set_grade": {
      const subject = findSubject(snapshot, args.subject);
      const sitting = sittingOf(args.sitting);
      const item = findGradableItem(subject, sitting, args.item);
      const value = args.value;
      if (value !== null && (typeof value !== "number" || !Number.isFinite(value) || value < 0)) {
        throw new Error("'value' must be a number ≥ 0, or null to clear the grade.");
      }
      const outOf = args.out_of === undefined ? item.scaleMax ?? 10 : args.out_of;
      if (typeof outOf !== "number" || !Number.isFinite(outOf) || !(outOf > 0)) {
        throw new Error("'out_of' must be a finite positive number.");
      }
      if (typeof value === "number" && value > outOf) {
        throw new Error(`${value} is more than ${outOf}, the most '${item.name}' can have.`);
      }
      return {
        args: { subjectID: subject.id, item: item.name, value, outOf, sitting },
        summary: value === null
          ? `${subject.name}: borrar la nota de ${item.name}`
          : `${subject.name}: ${item.name} = ${numberES(value as number)}/${numberES(outOf)}`,
      };
    }
    case "set_date": {
      const subject = findSubject(snapshot, args.subject);
      const sitting = sittingOf(args.sitting);
      const rawItem = args.item === undefined || args.item === null ? null : findGradeItem(subject, sitting, args.item);
      // A final exam's date lives on the sitting (`ordinaryExamDate`/`extraordinaryExamDate`),
      // not on the grade leaf, so route final-exam leaf targets to the sitting exam date.
      const item = rawItem?.isFinalExam ? null : rawItem;
      const date = args.date === null ? null : localDateTimeOf(args.date, "date");
      const end = date === null || args.end === undefined || args.end === null
        ? null
        : localDateTimeOf(args.end, "end");
      if (date !== null && end !== null) {
        const normStart = date.includes("T") ? date : `${date}T09:00`;
        const normEnd = end.includes("T") ? end : `${end}T09:00`;
        if (normEnd < normStart) {
          throw new Error(`'end' (${end}) must be on or after 'date' (${date}).`);
        }
      }
      const what = item ? item.name : `examen (${sitting === "ordinary" ? "ordinaria" : "extraordinaria"})`;
      return {
        args: { subjectID: subject.id, item: item?.name ?? null, sitting, date, end },
        summary: date === null
          ? `${subject.name}: quitar la fecha de ${what}`
          : `${subject.name}: ${what} el ${dateES(date)}`,
      };
    }
    case "set_notes": {
      const subject = findSubject(snapshot, args.subject);
      if (typeof args.text !== "string") throw new Error("'text' must be a string.");
      return { args: { subjectID: subject.id, text: args.text.slice(0, 5000) }, summary: `${subject.name}: cambiar las anotaciones` };
    }
    case "add_subject": {
      const name = typeof args.name === "string" ? args.name.trim().slice(0, MAX_SUBJECT_NAME_LENGTH) : "";
      if (!name) throw new Error("'name' is required.");
      if (!Number.isInteger(args.year) || (args.year as number) < 1 || (args.year as number) > 20) {
        throw new Error("'year' must be an integer between 1 and 20.");
      }
      if (args.term !== undefined && (!Number.isInteger(args.term) || (args.term as number) < 1 || (args.term as number) > 40)) {
        throw new Error("'term' must be an integer between 1 and 40.");
      }
      const credits = args.credits === undefined ? 6 : args.credits;
      if (typeof credits !== "number" || !Number.isFinite(credits) || !(credits > 0) || credits > 1000) {
        throw new Error("'credits' must be a positive number (<= 1000).");
      }
      const exists = snapshot.courses.some((c) => c.subjects.some((s) => fold(s.name) === fold(name)));
      if (exists) throw new Error(`There is already a subject called '${name}'.`);
      if (args.evaluation !== undefined && args.items !== undefined) {
        throw new Error("Pass either 'evaluation' (full tree) or 'items' (flat list), not both.");
      }
      if (args.evaluation !== undefined) {
        const evaluation = normalizeEvaluationTreeForNewSubject(args.evaluation);
        return {
          args: { name, year: args.year, term: args.term ?? null, credits, evaluation },
          summary: `Nueva asignatura: ${name} (${args.year}º, evaluación completa)`,
        };
      }
      const items = Array.isArray(args.items) ? (args.items as Array<Record<string, unknown>>) : [];
      if (items.length > 50) throw new Error("Too many items (max 50).");
      let total = 0;
      const seenItemNames = new Set<string>();
      for (const item of items) {
        const itemName = typeof item.name === "string" ? item.name.trim() : "";
        if (!itemName) throw new Error("Every item needs a name.");
        const key = fold(itemName);
        if (seenItemNames.has(key)) {
          throw new Error(`Duplicate item name '${itemName}'. Each item needs a unique name.`);
        }
        seenItemNames.add(key);
        if (typeof item.weight !== "number" || !Number.isFinite(item.weight) || !(item.weight > 0)) {
          throw new Error(`Item '${itemName}' needs a positive weight.`);
        }
        total += item.weight;
      }
      const scale = total > 1.5 ? 100 : 1;
      if (items.length && Math.abs(total - scale) > WEIGHT_TOLERANCE * scale) {
        throw new Error(`The weights add up to ${total}, not ${scale === 100 ? "100" : "1"}.`);
      }
      return {
        args: {
          name,
          year: args.year,
          term: args.term ?? null,
          credits,
          items: items.map((i) => ({
            name: String(i.name).trim().slice(0, MAX_SUBJECT_NAME_LENGTH),
            weight: (i.weight as number) / scale,
            kind: typeof i.kind === "string" ? i.kind : null,
            finalExam: i.final_exam === true,
          })),
        },
        summary: `Nueva asignatura: ${name} (${args.year}º${items.length ? `, ${items.length} partes` : ""})`,
      };
    }
    case "update_item": {
      const subject = findSubject(snapshot, args.subject);
      const sitting = sittingOf(args.sitting);
      return checkUpdateItem(subject, args, sitting);
    }
    case "add_item": {
      const subject = findSubject(snapshot, args.subject);
      const sitting = sittingOf(args.sitting);
      return checkAddItem(subject, args, sitting);
    }
    case "remove_item": {
      const subject = findSubject(snapshot, args.subject);
      const sitting = sittingOf(args.sitting);
      return checkRemoveItem(subject, args, sitting);
    }
    case "set_evaluation": {
      const subject = findSubject(snapshot, args.subject);
      const sitting = sittingOf(args.sitting);
      return checkSetEvaluation(subject, args, sitting);
    }
    case "set_schedule": {
      const create = args.create === true;
      const target = create ? undefined : resolveSchedule(snapshot, args.schedule, /* allowEmpty */ true);
      const isCreating = create || !target;
      const name = typeof args.name === "string" ? args.name.trim().slice(0, 120) : null;
      const startDate = args.start_date === undefined ? null : isoDayOf(args.start_date, "start_date");
      const endDate = args.end_date === undefined ? null : isoDayOf(args.end_date, "end_date");
      let freeDays: Array<{ name: string; start: string; end: string }> | null = null;
      if (args.free_days !== undefined) {
        if (!Array.isArray(args.free_days)) throw new Error("'free_days' must be an array.");
        if (args.free_days.length > 100) throw new Error("Too many free_days entries (max 100).");
        freeDays = args.free_days.map((raw, i) => {
          if (!raw || typeof raw !== "object") throw new Error(`free_days[${i}] must be an object.`);
          const entry = raw as Record<string, unknown>;
          const start = isoDayOf(entry.start, `free_days[${i}].start`);
          const end = entry.end === undefined ? start : isoDayOf(entry.end, `free_days[${i}].end`);
          if (end < start) throw new Error(`free_days[${i}].end (${end}) must be on or after start (${start}).`);
          return { name: typeof entry.name === "string" ? entry.name.trim().slice(0, 120) : "", start, end };
        });
      }
      if (isCreating) {
        if (!startDate || !endDate) {
          throw new Error("Creating a timetable requires both 'start_date' and 'end_date' ('YYYY-MM-DD').");
        }
      } else if (name === null && startDate === null && endDate === null && freeDays === null) {
        throw new Error("Give at least one of 'name', 'start_date', 'end_date', or 'free_days'.");
      }
      const effectiveStart = startDate ?? (target ? snapshotDayOf(target.startDate, snapshot.timeZone) : null);
      const effectiveEnd = endDate ?? (target ? snapshotDayOf(target.endDate, snapshot.timeZone) : null);
      if (effectiveStart && effectiveEnd && effectiveEnd < effectiveStart) {
        throw new Error(`'end_date' (${effectiveEnd}) must be on or after 'start_date' (${effectiveStart}).`);
      }
      const label = name || target?.name || "Horario";
      const parts: string[] = [];
      if (startDate && endDate) parts.push(`${startDate} – ${endDate}`);
      else if (startDate) parts.push(`desde ${startDate}`);
      else if (endDate) parts.push(`hasta ${endDate}`);
      if (freeDays !== null) parts.push(`${freeDays.length} días sin clase`);
      const detail = parts.length ? `: ${parts.join(", ")}` : "";
      return {
        args: {
          scheduleID: target?.id ?? null,
          create,
          name,
          startDate,
          endDate,
          freeDays,
        },
        summary: isCreating ? `Nuevo horario «${label}»${detail}` : `Horario «${label}»${detail}`,
      };
    }
    case "add_class": {
      const title = typeof args.subject === "string" ? args.subject.trim().slice(0, 120) : "";
      if (!title) throw new Error("'subject' is required.");
      const subject = trySubject(snapshot, title);
      const weekday = weekdayOf(args.weekday);
      const start = clockOf(args.start, "start");
      const end = clockOf(args.end, "end");
      if (end <= start) throw new Error("'end' must be after 'start'.");
      const target = args.schedule === undefined ? undefined : resolveSchedule(snapshot, args.schedule, false);
      const from = args.from === undefined ? null : isoDayOf(args.from, "from");
      const until = args.until === undefined ? null : isoDayOf(args.until, "until");
      if (from && until && until < from) throw new Error("'until' must be on or after 'from'.");
      const rangeNote = from && until ? ` (${from} – ${until})` : from ? ` (desde ${from})` : until ? ` (hasta ${until})` : "";
      return {
        args: {
          scheduleID: target?.id ?? null,
          subjectID: subject?.id ?? null,
          title: subject?.name ?? title,
          weekday,
          start,
          end,
          room: typeof args.room === "string" ? args.room.slice(0, 80) : "",
          label: typeof args.type === "string" ? args.type.slice(0, 80) : "",
          from,
          until,
        },
        summary: `Clase de ${subject?.name ?? title}: ${WEEKDAYS_ES[weekday - 1]} ${args.start}–${args.end}${rangeNote}`,
      };
    }
    case "change_class": {
      const title = typeof args.subject === "string" ? args.subject.trim().slice(0, 120) : "";
      if (!title) throw new Error("'subject' is required.");
      const day = isoDayOf(args.date, "date");
      const start = args.start === undefined ? null : clockOf(args.start, "start");
      const end = args.end === undefined ? null : clockOf(args.end, "end");
      const originalStart = args.original_start === undefined ? null : clockOf(args.original_start, "original_start");
      if (start !== null && end !== null && end <= start) throw new Error("'end' must be after 'start'.");
      const cancelled = typeof args.cancelled === "boolean" ? args.cancelled : null;
      const reset = args.reset === true;
      const room = typeof args.room === "string" ? args.room.slice(0, 80) : null;
      const note = typeof args.note === "string" ? args.note.slice(0, 300) : null;
      if (!reset && cancelled === null && start === null && end === null && room === null && note === null) {
        throw new Error("Give at least one change: 'cancelled', 'reset', 'start', 'end', 'room', or 'note'.");
      }
      const subject = trySubject(snapshot, title);
      const labelFilter = typeof args.type === "string" && args.type.trim() ? args.type.trim() : null;

      // Validate target class against snapshot unless pending schedule ops might have just added it.
      if (!ctx.hasPendingScheduleOps) {
        const schedules = snapshot.schedules ?? [];
        const tz = snapshot.timeZone;
        const covering = schedules.find((s) => {
          const s0 = snapshotDayOf(s.startDate, tz);
          const s1 = snapshotDayOf(s.endDate, tz);
          return s0 && s1 && day >= s0 && day <= s1;
        });
        if (!covering) {
          throw new Error(`No timetable covers ${day}.`);
        }
        const wd = isoDayWeekday(day);
        const matches = covering.classes.filter((c) => {
          const subjectMatches = subject ? c.subjectID === subject.id || fold(c.title) === fold(subject.name) : fold(c.title) === fold(title);
          if (!subjectMatches || c.weekday !== wd) return false;
          const cFrom = c.from ? snapshotDayOf(c.from, tz) : null;
          const cUntil = c.until ? snapshotDayOf(c.until, tz) : null;
          if (cFrom && day < cFrom) return false;
          if (cUntil && day > cUntil) return false;
          if (labelFilter && fold(c.label) !== fold(labelFilter)) return false;
          if (originalStart !== null && c.startMinutes !== originalStart) return false;
          return true;
        });
        if (matches.length === 0) {
          throw new Error(`No class of '${subject?.name ?? title}' found on ${day}.`);
        }
        if (matches.length > 1) {
          const opts = matches.map((m) => `${m.label || "class"} at ${m.timeText}`).join(", ");
          throw new Error(
            `Multiple classes of '${subject?.name ?? title}' on ${day} (${opts}). Specify 'type' or 'original_start'.`,
          );
        }
      }

      const summary = reset
        ? `Restaurar la clase de ${subject?.name ?? title} el ${day}`
        : cancelled === true
          ? `Sin clase de ${subject?.name ?? title} el ${day}`
          : cancelled === false
            ? `Recuperar la clase de ${subject?.name ?? title} el ${day}`
            : `Clase de ${subject?.name ?? title} cambiada el ${day}`;
      return {
        args: {
          subjectID: subject?.id ?? null,
          title: subject?.name ?? title,
          date: day,
          label: labelFilter,
          originalStart,
          cancelled,
          reset,
          start,
          end,
          room,
          note,
        },
        summary,
      };
    }
    case "remove_class": {
      const title = typeof args.subject === "string" ? args.subject.trim().slice(0, 120) : "";
      if (!title) throw new Error("'subject' is required.");
      const from = args.from === undefined ? null : isoDayOf(args.from, "from");
      const target = args.schedule === undefined
        ? resolveSchedule(snapshot, undefined, /* allowEmpty */ ctx.hasPendingScheduleOps)
        : resolveSchedule(snapshot, args.schedule, false);
      const start = args.start === undefined ? null : clockOf(args.start, "start");
      const subject = trySubject(snapshot, title);
      const weekday = args.weekday === undefined ? null : weekdayOf(args.weekday);
      const labelFilter = typeof args.type === "string" && args.type.trim() ? args.type.trim() : null;

      if (!ctx.hasPendingScheduleOps && target) {
        const matches = target.classes.filter((c) => {
          const subjectMatches = subject ? c.subjectID === subject.id || fold(c.title) === fold(subject.name) : fold(c.title) === fold(title);
          if (!subjectMatches) return false;
          if (weekday !== null && c.weekday !== weekday) return false;
          if (labelFilter && fold(c.label) !== fold(labelFilter)) return false;
          if (start !== null && c.startMinutes !== start) return false;
          return true;
        });
        if (matches.length === 0) {
          throw new Error(`No class of '${subject?.name ?? title}' found in timetable '${target.name}'.`);
        }
        if (matches.length > 1) {
          const opts = matches.map((m) => `${m.weekdayName} ${m.timeText}${m.label ? ` (${m.label})` : ""}`).join(", ");
          throw new Error(
            `${matches.length} classes of '${subject?.name ?? title}' match (${opts}). Specify 'weekday', 'type', or 'start'.`,
          );
        }
      }

      return {
        args: {
          scheduleID: target?.id ?? null,
          subjectID: subject?.id ?? null,
          title: subject?.name ?? title,
          weekday,
          label: labelFilter,
          start,
          from,
        },
        summary: `Quitar la clase de ${subject?.name ?? title}${weekday ? ` del ${WEEKDAYS_ES[weekday - 1]}` : ""}${from ? ` desde el ${from}` : ""}`,
      };
    }
  }
  throw new Error(`Unknown tool: ${name}`);
}

function allSubjects(snapshot: AISnapshot): SubjectItem[] {
  return snapshot.courses.flatMap((c) => c.subjects);
}

function trySubject(snapshot: AISnapshot, query: unknown): SubjectItem | undefined {
  if (typeof query !== "string" || !query.trim()) return undefined;
  const subjects = allSubjects(snapshot);
  const q = fold(query.trim());
  return subjects.find((s) => s.id.toLowerCase() === q)
    ?? subjects.find((s) => fold(s.name) === q)
    ?? (() => {
      const partial = subjects.filter((s) => fold(s.name).includes(q));
      return partial.length === 1 ? partial[0] : undefined;
    })();
}

function findSubject(snapshot: AISnapshot, query: unknown): SubjectItem {
  const subject = trySubject(snapshot, query);
  if (!subject) {
    throw new Error(`No subject matches '${String(query)}'. Subjects: ${allSubjects(snapshot).map((s) => s.name).join(", ")}.`);
  }
  return subject;
}

function sittingOf(value: unknown): "ordinary" | "extraordinary" {
  if (value === undefined || value === "ordinary") return "ordinary";
  if (value === "extraordinary") return "extraordinary";
  throw new Error("'sitting' must be 'ordinary' or 'extraordinary'.");
}

function gradableLeaves(node: EvaluationNode | undefined): EvaluationNode[] {
  if (!node) return [];
  if (node.kind === "grade" || node.kind === "bonus") return [node];
  return (node.children ?? []).flatMap(gradableLeaves);
}

function gradeLeaves(node: EvaluationNode | undefined): EvaluationNode[] {
  if (!node) return [];
  if (node.kind === "grade") return [node];
  return (node.children ?? []).flatMap(gradeLeaves);
}

function findGradableItem(subject: SubjectItem, sitting: "ordinary" | "extraordinary", query: unknown): EvaluationNode {
  return pickLeaf(subject, sitting, query, gradableLeaves);
}

function findGradeItem(subject: SubjectItem, sitting: "ordinary" | "extraordinary", query: unknown): EvaluationNode {
  return pickLeaf(subject, sitting, query, gradeLeaves);
}

function pickLeaf(
  subject: SubjectItem,
  sitting: "ordinary" | "extraordinary",
  query: unknown,
  collector: (node: EvaluationNode | undefined) => EvaluationNode[],
): EvaluationNode {
  const tree = sitting === "extraordinary" ? subject.extraordinary?.evaluation : subject.ordinary.evaluation;
  if (!tree) throw new Error(`${subject.name} has no extraordinary sitting.`);
  const items = collector(tree);
  const raw = typeof query === "string" ? query.trim() : "";
  const q = fold(raw);
  const item = (raw ? items.find((i) => i.id && i.id.toLowerCase() === raw.toLowerCase()) : undefined)
    ?? items.find((i) => fold(i.name) === q)
    ?? (() => {
      const partial = items.filter((i) => fold(i.name).includes(q));
      return q && partial.length === 1 ? partial[0] : undefined;
    })();
  if (!item) {
    throw new Error(`${subject.name} has no item '${String(query)}'. Items: ${items.map((i) => i.name).join(", ")}.`);
  }
  return item;
}

const WEEKDAYS_ES = ["domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"];
const WEEKDAYS: Record<string, number> = {
  domingo: 1, sunday: 1, lunes: 2, monday: 2, martes: 3, tuesday: 3, miercoles: 4, wednesday: 4,
  jueves: 5, thursday: 5, viernes: 6, friday: 6, sabado: 7, saturday: 7,
};

function weekdayOf(value: unknown): number {
  const day = typeof value === "string" ? WEEKDAYS[fold(value.trim())] : undefined;
  if (!day) throw new Error("'weekday' must be a day name: lunes..domingo or monday..sunday.");
  return day;
}

/** "9:30" as minutes from midnight. */
function clockOf(value: unknown, field: string): number {
  if (typeof value !== "string" || !CLOCK.test(value.trim())) throw new Error(`'${field}' must be 'HH:MM'.`);
  const [h, m] = value.trim().split(":").map(Number);
  return h * 60 + m;
}

/** Validates 'YYYY-MM-DD' as a real calendar day. */
function isoDayOf(value: unknown, field: string): string {
  if (typeof value !== "string" || !ISO_DAY.test(value.trim())) {
    throw new Error(`'${field}' must be 'YYYY-MM-DD'.`);
  }
  const text = value.trim();
  const [y, m, d] = text.split("-").map(Number);
  const check = new Date(Date.UTC(y, m - 1, d));
  if (check.getUTCFullYear() !== y || check.getUTCMonth() !== m - 1 || check.getUTCDate() !== d) {
    throw new Error(`'${field}' is not a valid calendar date ('${text}').`);
  }
  return text;
}

/** Validates 'YYYY-MM-DD' or 'YYYY-MM-DDTHH:MM' as a real calendar date + valid 24h clock. */
function localDateTimeOf(value: unknown, field: string): string {
  if (typeof value !== "string") {
    throw new Error(`'${field}' must be 'YYYY-MM-DDTHH:MM' or 'YYYY-MM-DD' (local time, no timezone), or null.`);
  }
  const text = value.trim();
  const parts = text.split("T");
  if (parts.length !== 1 && parts.length !== 2) {
    throw new Error(`'${field}' must be 'YYYY-MM-DDTHH:MM' or 'YYYY-MM-DD' (local time, no timezone).`);
  }
  const day = isoDayOf(parts[0], field);
  if (parts.length === 1) return day;
  const clockMatch = /^([01]\d|2[0-3]):([0-5]\d)$/.exec(parts[1]);
  if (!clockMatch) {
    throw new Error(`'${field}' has an invalid time '${parts[1]}' (expected 24h 'HH:MM').`);
  }
  return `${day}T${clockMatch[1]}:${clockMatch[2]}`;
}

function isoDayWeekday(isoDay: string): number {
  const [y, m, d] = isoDay.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d)).getUTCDay() + 1;
}

function snapshotDayOf(raw: string | null | undefined, timeZone?: string | null): string | null {
  if (!raw) return null;
  const trimmed = raw.trim();
  if (ISO_DAY.test(trimmed)) return trimmed;
  const ts = Date.parse(trimmed);
  if (Number.isNaN(ts)) return null;
  let tz = "UTC";
  if (timeZone) {
    try {
      Intl.DateTimeFormat("en-CA", { timeZone });
      tz = timeZone;
    } catch {
      tz = "UTC";
    }
  }
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: tz,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date(ts));
  const y = parts.find((p) => p.type === "year")?.value;
  const m = parts.find((p) => p.type === "month")?.value;
  const d = parts.find((p) => p.type === "day")?.value;
  return y && m && d ? `${y}-${m}-${d}` : null;
}

/**
 * A timetable created through the queue only exists once the app applies it, so classes aimed at it
 * fail until then. AIs kept retrying the same call (16 times in a row once): say why, and what to do.
 */
async function explainMissingSchedule(message: string, db: D1Database, channelId: string): Promise<string> {
  const missing = /^Schedule '(.+)' not found\./.exec(message);
  if (!missing) return message;
  const { results } = await db
    .prepare("SELECT args_json FROM operations WHERE channel_id = ? AND status = 'pending' AND tool = 'set_schedule'")
    .bind(channelId)
    .all<{ args_json: string }>();
  const wanted = fold(missing[1]);
  const queued = results.some((r) => {
    try {
      const a = JSON.parse(r.args_json) as { create?: boolean; name?: string | null };
      return a.create === true && typeof a.name === "string" && fold(a.name) === wanted;
    } catch {
      return false;
    }
  });
  if (queued) {
    return `${message} The timetable '${missing[1]}' is queued to be created and exists only once the Grade app applies it ` +
      "(when the user opens Grade; see list_changes). Its classes can't be added before that: don't retry now, " +
      "tell the user to open Grade, then add them.";
  }
  return `${message} To make a new timetable: edit_schedule with action: 'configure' (or set_schedule) with create: true, name, start_date and end_date ` +
    "(it exists once the Grade app applies it; add its classes after that).";
}

function resolveSchedule(snapshot: AISnapshot, query: unknown, allowEmpty: boolean): ScheduleInfo | undefined {
  const schedules = snapshot.schedules ?? [];
  if (typeof query === "string" && query.trim()) {
    const q = query.trim();
    const fq = fold(q);
    const exact = schedules.find((s) => s.id.toLowerCase() === q.toLowerCase() || fold(s.name) === fq);
    if (exact) return exact;
    const partial = schedules.filter((s) => fold(s.name).includes(fq));
    if (partial.length === 1) return partial[0];
    if (partial.length > 1) {
      throw new Error(`Multiple schedules match '${q}': ${partial.map((s) => s.name).join(", ")}.`);
    }
    const available = schedules.map((s) => s.name).join(", ");
    throw new Error(available ? `Schedule '${q}' not found. Available: ${available}.` : `Schedule '${q}' not found.`);
  }
  if (!schedules.length) {
    if (allowEmpty) return undefined;
    throw new Error("There are no schedules in Grade yet.");
  }
  return schedules.find((s) => s.id === snapshot.activeScheduleID) ?? schedules[0];
}

/** 8.5 as the user writes it: "8,5". */
function numberES(value: number): string {
  return String(value).replace(".", ",");
}

/** "2027-01-20T10:00" as the user reads it: "20/01/2027 a las 10:00". */
function dateES(date: string): string {
  const [day, time] = date.split("T");
  const text = day.split("-").reverse().join("/");
  return time ? `${text} a las ${time}` : text;
}

function error(message: string): McpToolResult {
  return { content: [{ type: "text", text: message }], isError: true };
}

// MARK: - The app's side

/** GET /api/operations: what's waiting, oldest first. */
export async function handleListOperations(request: Request, db: D1Database): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  const { results } = await db
    .prepare(
      "SELECT id, tool, args_json, summary, client_name, created_at FROM operations WHERE channel_id = ? AND status = 'pending' ORDER BY created_at ASC, rowid ASC LIMIT 50",
    )
    .bind(auth.channelId)
    .all<{ id: string; tool: string; args_json: string; summary: string; client_name: string; created_at: number }>();
  return jsonResponse({
    operations: results.map((r) => ({
      id: r.id,
      tool: r.tool,
      args: JSON.parse(r.args_json),
      summary: r.summary,
      clientName: r.client_name,
      createdAt: r.created_at,
    })),
  });
}

/** POST /api/operations/<id>: the app says whether it went in (idempotent + prunes old history). */
export async function handleCompleteOperation(
  request: Request,
  db: D1Database,
  id: string,
  nowMs = Date.now(),
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);

  const read = await readTextLimited(request, MAX_COMPLETE_BODY_BYTES);
  if ("tooLarge" in read) return jsonResponse({ error: "payload_too_large" }, 413);

  let body: { status?: unknown; message?: unknown } = {};
  try {
    body = JSON.parse(read.text);
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }
  const status = body.status === "applied" || body.status === "failed" ? body.status : null;
  if (!status) return jsonResponse({ error: "invalid_status" }, 400);
  const message = typeof body.message === "string" ? body.message.slice(0, 500) : null;

  const res = await db
    .prepare(
      "UPDATE operations SET status = ?, message = ?, applied_at = ? WHERE id = ? AND channel_id = ? AND status = 'pending'",
    )
    .bind(status, message, nowMs, id, auth.channelId)
    .run();

  if ((res.meta.changes ?? 0) === 0) {
    // Idempotent retry: if already completed for this channel, return 200 instead of overwriting or 404.
    const existing = await db
      .prepare("SELECT status FROM operations WHERE id = ? AND channel_id = ?")
      .bind(id, auth.channelId)
      .first<{ status: string }>();
    if (!existing) return jsonResponse({ error: "not_found" }, 404);
    return jsonResponse({ ok: true, status: existing.status });
  }

  // Keep at most MAX_COMPLETED_HISTORY completed rows per channel so D1 never grows unbounded.
  await db
    .prepare(
      `DELETE FROM operations
       WHERE channel_id = ? AND status != 'pending' AND id NOT IN (
         SELECT id FROM operations
         WHERE channel_id = ? AND status != 'pending'
         ORDER BY created_at DESC, rowid DESC LIMIT ?
       )`,
    )
    .bind(auth.channelId, auth.channelId, MAX_COMPLETED_HISTORY)
    .run();

  return jsonResponse({ ok: true });
}
