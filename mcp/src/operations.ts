import type { AuthenticatedReader } from "./channels.ts";
import { authenticateWriter, jsonResponse } from "./channels.ts";
import { randomUUID } from "./crypto.ts";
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
import type { McpToolDefinition, McpToolResult } from "./tools.ts";
import type { AISnapshot, D1Database, EvaluationNode, ScheduleInfo, SubjectItem } from "./types.ts";

// Changes an AI asks for. Grade's data lives in the user's private iCloud, which no server can
// write to, so a change is checked here against the snapshot, queued, and applied by the app the
// next time it runs (within seconds when it's open). The app keeps every applied change in a log
// the user can undo from, and reports back whether it went in.

const MAX_PENDING = 100;
const LOCAL_DATE_TIME = /^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2})?$/;
const ISO_DAY = /^\d{4}-\d{2}-\d{2}$/;
const CLOCK = /^([01]?\d|2[0-3]):[0-5]\d$/;

const subjectArg = {
  type: "string",
  description: "Subject name (or its id from list_subjects). Accents and case don't matter.",
};
const sittingArg = {
  type: "string",
  enum: ["ordinary", "extraordinary"],
  description: "Which sitting: ordinary (default) or extraordinary.",
};

export const WRITE_TOOL_DEFINITIONS: McpToolDefinition[] = [
  {
    name: "set_grade",
    description:
      "Enter (or clear) the grade of one evaluation item of a subject, e.g. a lab or an exam. The item is a leaf of the subject's evaluation tree (see get_subject). Changes are applied by the Grade app the next time it runs; the user can undo them there.",
    inputSchema: {
      type: "object",
      properties: {
        subject: subjectArg,
        item: { type: "string", description: "Evaluation item name, as in get_subject." },
        value: { type: ["number", "null"], description: "The grade obtained; null clears it." },
        out_of: { type: "number", description: "What the grade is out of (default: the item's own scale, usually 10)." },
        sitting: sittingArg,
      },
      required: ["subject", "item", "value"],
      additionalProperties: false,
    },
  },
  {
    name: "set_date",
    description:
      "Set (or clear) a date: the final exam of a sitting, or the due/exam date of one evaluation item. Times are local to the user, without a timezone: '2026-12-18T09:00' or just '2026-12-18'.",
    inputSchema: {
      type: "object",
      properties: {
        subject: subjectArg,
        item: { type: "string", description: "Evaluation item name. Omit to set the final exam's date." },
        sitting: sittingArg,
        date: { type: ["string", "null"], description: "Local date and time, 'YYYY-MM-DDTHH:MM' or 'YYYY-MM-DD'; null clears it." },
        end: { type: "string", description: "When it ends, if it lasts (an exam until 12:00): 'YYYY-MM-DDTHH:MM'." },
      },
      required: ["subject", "date"],
      additionalProperties: false,
    },
  },
  {
    name: "set_notes",
    description: "Replace the free-text notes of a subject (things to remember, books, rules).",
    inputSchema: {
      type: "object",
      properties: { subject: subjectArg, text: { type: "string" } },
      required: ["subject", "text"],
      additionalProperties: false,
    },
  },
  {
    name: "add_subject",
    description:
      "Add a subject to the current study, optionally with how it's graded: either a flat list of items with weights adding up to 100 (or 1), OR a full 'evaluation' tree (groups, minimums, recovery rules, formulas, alternatives — same format as get_subject). Without either it gets a single final grade.",
    inputSchema: {
      type: "object",
      properties: {
        name: { type: "string" },
        year: { type: "integer", description: "Course year it belongs to (1, 2…)." },
        term: { type: "integer", description: "Term within the whole study (1 = first term of year 1, 3 = first term of year 2 with two terms a year). Omit for a year-long subject." },
        credits: { type: "number", description: "ECTS credits (default 6)." },
        items: {
          type: "array",
          items: {
            type: "object",
            properties: {
              name: { type: "string" },
              weight: { type: "number", description: "Share of the final grade, in % or as a fraction." },
              kind: { type: "string", enum: ["exam", "quiz", "work", "other"] },
              final_exam: { type: "boolean", description: "This item is the final exam (its date is the sitting's exam date)." },
            },
            required: ["name", "weight"],
            additionalProperties: false,
          },
        },
        evaluation: EVALUATION_NODE_SCHEMA,
      },
      required: ["name", "year"],
      additionalProperties: false,
    },
  },
  {
    name: "update_item",
    description:
      "Edit one evaluation item or group of an existing subject (rename without losing entered grades, change weight, minimum, scale, recovery rule, group combination, absorption, or formula). Pass 'sibling_weights' or 'rebalance: true' when changing weights inside a weighted average so the group still adds up to 100%. Use 'dry_run: true' to preview before queuing.",
    inputSchema: {
      type: "object",
      properties: {
        subject: subjectArg,
        item: { type: "string", description: "Item or group id (preferred, from get_subject) or name." },
        sitting: sittingArg,
        name: { type: "string", description: "New name (keeps entered grades)." },
        weight: { type: "number", description: "New weight in parent group (% or fraction)." },
        sibling_weights: {
          type: "object",
          additionalProperties: { type: "number" },
          description: "Optional map of sibling id/name -> new weight (% or fraction) so the weighted group sums to 100%.",
        },
        rebalance: { type: "boolean", description: "Scale other siblings proportionally so the group totals 100%." },
        scale_max: { type: "number", description: "New maximum grade for this item (default 10)." },
        minimum: MINIMUM_SCHEMA,
        recovery: RECOVERY_SCHEMA,
        combination: { type: "string", description: "For groups: 'weightedAverage', 'sum', 'max', 'min', 'bestOf(N)', or 'undecided'." },
        category: { type: "string", enum: ["exam", "quiz", "work", "other"] },
        final_exam: { type: "boolean" },
        absorbed_by: { type: ["string", "null"], description: "Sibling id or name that absorbs unearned weight, or null to clear." },
        expression: { type: "string", description: "Updated formula expression for a formula node." },
        dry_run: { type: "boolean", description: "If true, preview before/after and any affected grades without applying." },
      },
      required: ["subject", "item"],
      additionalProperties: false,
    },
  },
  {
    name: "add_item",
    description:
      "Add a new grade item or nested group to an existing group of a subject (defaults to the root group). Pass 'sibling_weights' or 'rebalance: true' in weighted averages so the group sums to 100%. Use 'dry_run: true' to preview.",
    inputSchema: {
      type: "object",
      properties: {
        subject: subjectArg,
        parent: { type: "string", description: "Parent group id or name (omit for the root group)." },
        sitting: sittingArg,
        item: EVALUATION_NODE_SCHEMA,
        sibling_weights: {
          type: "object",
          additionalProperties: { type: "number" },
          description: "Optional map of existing sibling id/name -> updated weight (% or fraction).",
        },
        rebalance: { type: "boolean", description: "Rebalance existing siblings in a weighted group so all items add up to 100%." },
        dry_run: { type: "boolean", description: "If true, preview before/after without applying." },
      },
      required: ["subject", "item"],
      additionalProperties: false,
    },
  },
  {
    name: "remove_item",
    description:
      "Remove an item or group from its parent group. Pass 'sibling_weights' or 'rebalance: true' in weighted averages so the remaining items sum to 100%. Use 'dry_run: true' to preview and see which entered grades would be lost.",
    inputSchema: {
      type: "object",
      properties: {
        subject: subjectArg,
        item: { type: "string", description: "Item or group id (from get_subject) or name to remove." },
        sitting: sittingArg,
        sibling_weights: {
          type: "object",
          additionalProperties: { type: "number" },
          description: "Optional map of remaining sibling id/name -> updated weight (% or fraction).",
        },
        rebalance: { type: "boolean", description: "Scale remaining siblings proportionally so they add up to 100%." },
        dry_run: { type: "boolean", description: "If true, preview before/after and any entered grades that would be lost." },
      },
      required: ["subject", "item"],
      additionalProperties: false,
    },
  },
  {
    name: "set_evaluation",
    description:
      "Replace the whole evaluation tree of an existing subject in one step (same format returned by get_subject: groups, weights, minimums, recovery rules, formulas, alternatives). Keep existing node 'id' values to preserve entered grades even when renaming or restructuring; counts as one undoable change in Grade. Use 'dry_run: true' to preview before/after and check which entered grades would be preserved or lost.",
    inputSchema: {
      type: "object",
      properties: {
        subject: subjectArg,
        sitting: sittingArg,
        evaluation: EVALUATION_NODE_SCHEMA,
        dry_run: { type: "boolean", description: "If true, preview before/after, preserved grades, and any lost grades without applying." },
      },
      required: ["subject", "evaluation"],
      additionalProperties: false,
    },
  },
  {
    name: "set_schedule",
    description:
      "Create a class timetable or update an existing one's name, validity dates (start_date and end_date), or free days / holidays. Classes only repeat inside [start_date, end_date].",
    inputSchema: {
      type: "object",
      properties: {
        schedule: {
          type: "string",
          description: "Name or ID of an existing timetable to update. Omit to update the active timetable (or create one if none exists).",
        },
        create: {
          type: "boolean",
          description: "Set true to create a new timetable even if one already exists (e.g. for the next term). Requires start_date and end_date.",
        },
        name: { type: "string", description: "Timetable name (e.g. '1º Cuatrimestre', 'Q3')." },
        start_date: { type: "string", description: "First day of the timetable, 'YYYY-MM-DD' (inclusive)." },
        end_date: { type: "string", description: "Last day of the timetable, 'YYYY-MM-DD' (inclusive)." },
        free_days: {
          type: "array",
          description: "Replace the timetable's free days / holidays. Omit to leave existing free days unchanged.",
          items: {
            type: "object",
            properties: {
              name: { type: "string", description: "Holiday name (e.g. 'Navidad', 'Puente')." },
              start: { type: "string", description: "First day without class, 'YYYY-MM-DD'." },
              end: { type: "string", description: "Last day without class, 'YYYY-MM-DD' (defaults to start)." },
            },
            required: ["start"],
            additionalProperties: false,
          },
        },
      },
      additionalProperties: false,
    },
  },
  {
    name: "add_class",
    description:
      "Add a weekly class to a timetable: a subject (or any title, like a tutorial), weekday, times, room, and optional validity bounds (from/until). Use set_schedule to set the whole timetable's start_date and end_date.",
    inputSchema: {
      type: "object",
      properties: {
        subject: { type: "string", description: "Subject name; or any title for something that isn't a subject." },
        weekday: { type: "string", description: "'lunes'..'domingo' or 'monday'..'sunday'." },
        start: { type: "string", description: "'HH:MM'" },
        end: { type: "string", description: "'HH:MM'" },
        room: { type: "string" },
        type: { type: "string", description: "Teoría, Prácticas, Seminario…" },
        schedule: { type: "string", description: "Timetable name or ID (defaults to the active timetable)." },
        from: { type: "string", description: "First day this class runs, 'YYYY-MM-DD' (optional; defaults to the timetable's start_date)." },
        until: { type: "string", description: "Last day this class runs, 'YYYY-MM-DD' (optional; defaults to the timetable's end_date)." },
      },
      required: ["subject", "weekday", "start", "end"],
      additionalProperties: false,
    },
  },
  {
    name: "change_class",
    description:
      "Change one class on one day only: cancel or restore it, move its time or room, or clear the exception (reset: true). The other weeks stay as they are.",
    inputSchema: {
      type: "object",
      properties: {
        subject: { type: "string", description: "Subject (or title) of the class." },
        date: { type: "string", description: "The day, 'YYYY-MM-DD'." },
        type: { type: "string", description: "Class type/label (e.g. 'Teoría', 'Prácticas') to disambiguate if the subject has several classes that day." },
        original_start: { type: "string", description: "Planned start time 'HH:MM', to disambiguate if the subject has several classes that day." },
        cancelled: { type: "boolean", description: "True to cancel that day's class; false to restore a cancelled class." },
        reset: { type: "boolean", description: "True to remove all single-day changes and restore the class as normal." },
        start: { type: "string", description: "New start that day, 'HH:MM'." },
        end: { type: "string", description: "New end that day, 'HH:MM'." },
        room: { type: "string" },
        note: { type: "string" },
      },
      required: ["subject", "date"],
      additionalProperties: false,
    },
  },
  {
    name: "remove_class",
    description: "Remove a weekly class from the timetable from a date on (or entirely).",
    inputSchema: {
      type: "object",
      properties: {
        subject: { type: "string", description: "Subject (or title) of the class." },
        weekday: { type: "string", description: "Which one, if the subject has several classes a week." },
        type: { type: "string", description: "Class type/label to disambiguate if the subject has several classes that day." },
        start: { type: "string", description: "Planned start time 'HH:MM' to disambiguate if needed." },
        schedule: { type: "string", description: "Timetable name or ID (defaults to the active timetable)." },
        from: { type: "string", description: "First day without it, 'YYYY-MM-DD'. Omit to remove it from the whole timetable." },
      },
      required: ["subject"],
      additionalProperties: false,
    },
  },
  {
    name: "list_changes",
    description: "The changes asked for recently and whether Grade has applied them yet.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
  },
];

const WRITE_TOOLS = new Set(WRITE_TOOL_DEFINITIONS.map((t) => t.name));

export function isWriteTool(name: string): boolean {
  return WRITE_TOOLS.has(name);
}

/** A write tool call: checked against the snapshot, then queued for the app. */
export async function callWriteTool(
  name: string,
  args: Record<string, unknown>,
  snapshot: AISnapshot,
  reader: AuthenticatedReader,
  db: D1Database,
  nowMs = Date.now(),
): Promise<McpToolResult> {
  if (name === "list_changes") return listChanges(db, reader.channelId);
  if (snapshot.allowsChanges === false) {
    return error("The user hasn't allowed AIs to change Grade (Cuenta → Datos → Conectar con IA → Permitir cambios).");
  }
  const pending = await db
    .prepare("SELECT COUNT(*) AS n FROM operations WHERE channel_id = ? AND status = 'pending'")
    .bind(reader.channelId)
    .first<{ n: number }>();
  if ((pending?.n ?? 0) >= MAX_PENDING) {
    return error("Too many changes are waiting for Grade to apply them. Ask the user to open Grade.");
  }

  let checked: { args: Record<string, unknown>; summary: string; preview?: EvaluationPreview };
  try {
    checked = check(name, args, snapshot);
  } catch (e) {
    return error((e as Error).message);
  }

  if (args.dry_run === true && checked.preview) {
    return {
      content: [{
        type: "text",
        text: JSON.stringify({
          dryRun: true,
          change: checked.summary,
          ...checked.preview,
        }, null, 2),
      }],
    };
  }

  const id = randomUUID();
  await db
    .prepare(
      "INSERT INTO operations (id, channel_id, tool, args_json, summary, client_name, status, created_at) VALUES (?, ?, ?, ?, ?, ?, 'pending', ?)",
    )
    .bind(id, reader.channelId, name, JSON.stringify(checked.args), checked.summary, reader.name, nowMs)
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
      text: JSON.stringify(responsePayload, null, 2),
    }],
  };
}

// MARK: - Checking each change against the snapshot

function check(
  name: string,
  args: Record<string, unknown>,
  snapshot: AISnapshot,
): { args: Record<string, unknown>; summary: string; preview?: EvaluationPreview } {
  switch (name) {
    case "set_grade": {
      const subject = findSubject(snapshot, args.subject);
      const sitting = sittingOf(args.sitting);
      const item = findItem(subject, sitting, args.item);
      const value = args.value;
      if (value !== null && (typeof value !== "number" || !Number.isFinite(value) || value < 0)) {
        throw new Error("'value' must be a number ≥ 0, or null to clear the grade.");
      }
      const outOf = args.out_of === undefined ? item.scaleMax ?? 10 : args.out_of;
      if (typeof outOf !== "number" || !(outOf > 0)) throw new Error("'out_of' must be a positive number.");
      if (typeof value === "number" && value > outOf) throw new Error(`${value} is more than ${outOf}, the most '${item.name}' can have.`);
      return {
        args: { subjectID: subject.id, item: item.name, value, outOf, sitting },
        summary: value === null
          ? `${subject.name}: borrar la nota de ${item.name}`
          : `${subject.name}: ${item.name} = ${value}/${outOf}`,
      };
    }
    case "set_date": {
      const subject = findSubject(snapshot, args.subject);
      const sitting = sittingOf(args.sitting);
      const item = args.item === undefined ? null : findItem(subject, sitting, args.item);
      const date = args.date;
      if (date !== null && (typeof date !== "string" || !LOCAL_DATE_TIME.test(date))) {
        throw new Error("'date' must be 'YYYY-MM-DDTHH:MM' or 'YYYY-MM-DD' (local time, no timezone), or null.");
      }
      if (args.end !== undefined && (typeof args.end !== "string" || !LOCAL_DATE_TIME.test(args.end))) {
        throw new Error("'end' must be 'YYYY-MM-DDTHH:MM'.");
      }
      const what = item ? item.name : `examen (${sitting === "ordinary" ? "ordinaria" : "extraordinaria"})`;
      return {
        args: { subjectID: subject.id, item: item?.name ?? null, sitting, date, end: args.end ?? null },
        summary: date === null ? `${subject.name}: quitar la fecha de ${what}` : `${subject.name}: ${what} el ${String(date).replace("T", " a las ")}`,
      };
    }
    case "set_notes": {
      const subject = findSubject(snapshot, args.subject);
      if (typeof args.text !== "string") throw new Error("'text' must be a string.");
      return { args: { subjectID: subject.id, text: args.text.slice(0, 5000) }, summary: `${subject.name}: cambiar las notas` };
    }
    case "add_subject": {
      const name = typeof args.name === "string" ? args.name.trim() : "";
      if (!name) throw new Error("'name' is required.");
      if (!Number.isInteger(args.year) || (args.year as number) < 1) throw new Error("'year' must be 1 or more.");
      if (args.term !== undefined && (!Number.isInteger(args.term) || (args.term as number) < 1)) throw new Error("'term' must be 1 or more.");
      const credits = args.credits === undefined ? 6 : args.credits;
      if (typeof credits !== "number" || !(credits > 0)) throw new Error("'credits' must be positive.");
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
      const items = Array.isArray(args.items) ? args.items as Array<Record<string, unknown>> : [];
      let total = 0;
      for (const item of items) {
        if (typeof item.name !== "string" || !item.name.trim()) throw new Error("Every item needs a name.");
        if (typeof item.weight !== "number" || !(item.weight > 0)) throw new Error(`Item '${item.name}' needs a positive weight.`);
        total += item.weight;
      }
      // Percentages or fractions, as long as they add up.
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
            name: String(i.name).trim(),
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
      const name = typeof args.name === "string" ? args.name.trim() : null;
      const startDate = args.start_date === undefined ? null : isoDayOf(args.start_date, "start_date");
      const endDate = args.end_date === undefined ? null : isoDayOf(args.end_date, "end_date");
      let freeDays: Array<{ name: string; start: string; end: string }> | null = null;
      if (args.free_days !== undefined) {
        if (!Array.isArray(args.free_days)) throw new Error("'free_days' must be an array.");
        freeDays = args.free_days.map((raw, i) => {
          if (!raw || typeof raw !== "object") throw new Error(`free_days[${i}] must be an object.`);
          const entry = raw as Record<string, unknown>;
          const start = isoDayOf(entry.start, `free_days[${i}].start`);
          const end = entry.end === undefined ? start : isoDayOf(entry.end, `free_days[${i}].end`);
          if (end < start) throw new Error(`free_days[${i}].end (${end}) must be on or after start (${start}).`);
          return { name: typeof entry.name === "string" ? entry.name.trim() : "", start, end };
        });
      }
      if (isCreating) {
        if (!startDate || !endDate) {
          throw new Error("Creating a timetable requires both 'start_date' and 'end_date' ('YYYY-MM-DD').");
        }
      } else if (name === null && startDate === null && endDate === null && freeDays === null) {
        throw new Error("Give at least one of 'name', 'start_date', 'end_date', or 'free_days'.");
      }
      if (startDate && endDate && endDate < startDate) {
        throw new Error("'end_date' must be on or after 'start_date'.");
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
      const title = typeof args.subject === "string" ? args.subject.trim() : "";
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
          room: typeof args.room === "string" ? args.room : "",
          label: typeof args.type === "string" ? args.type : "",
          from,
          until,
        },
        summary: `Clase de ${subject?.name ?? title}: ${WEEKDAYS_ES[weekday - 1]} ${args.start}–${args.end}${rangeNote}`,
      };
    }
    case "change_class": {
      const title = typeof args.subject === "string" ? args.subject.trim() : "";
      if (!title) throw new Error("'subject' is required.");
      const day = isoDayOf(args.date, "date");
      const start = args.start === undefined ? null : clockOf(args.start, "start");
      const end = args.end === undefined ? null : clockOf(args.end, "end");
      const originalStart = args.original_start === undefined ? null : clockOf(args.original_start, "original_start");
      if (start !== null && end !== null && end <= start) throw new Error("'end' must be after 'start'.");
      const subject = trySubject(snapshot, title);
      const cancelled = typeof args.cancelled === "boolean" ? args.cancelled : null;
      const reset = args.reset === true;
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
          label: typeof args.type === "string" ? args.type : null,
          originalStart,
          cancelled,
          reset,
          start,
          end,
          room: typeof args.room === "string" ? args.room : null,
          note: typeof args.note === "string" ? args.note : null,
        },
        summary,
      };
    }
    case "remove_class": {
      const title = typeof args.subject === "string" ? args.subject.trim() : "";
      if (!title) throw new Error("'subject' is required.");
      const from = args.from === undefined ? null : isoDayOf(args.from, "from");
      const target = args.schedule === undefined ? undefined : resolveSchedule(snapshot, args.schedule, false);
      const start = args.start === undefined ? null : clockOf(args.start, "start");
      const subject = trySubject(snapshot, title);
      const weekday = args.weekday === undefined ? null : weekdayOf(args.weekday);
      return {
        args: {
          scheduleID: target?.id ?? null,
          subjectID: subject?.id ?? null,
          title: subject?.name ?? title,
          weekday,
          label: typeof args.type === "string" ? args.type : null,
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

function leaves(node: EvaluationNode | undefined): EvaluationNode[] {
  if (!node) return [];
  if (node.kind === "grade") return [node];
  return (node.children ?? []).flatMap(leaves);
}

function findItem(subject: SubjectItem, sitting: "ordinary" | "extraordinary", query: unknown): EvaluationNode {
  const tree = sitting === "extraordinary" ? subject.extraordinary?.evaluation : subject.ordinary.evaluation;
  if (!tree) throw new Error(`${subject.name} has no extraordinary sitting.`);
  const items = leaves(tree);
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

function fold(text: string): string {
  return text.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
}

function error(message: string): McpToolResult {
  return { content: [{ type: "text", text: message }], isError: true };
}

async function listChanges(db: D1Database, channelId: string): Promise<McpToolResult> {
  const { results } = await db
    .prepare(
      "SELECT id, summary, status, message, client_name, created_at, applied_at FROM operations WHERE channel_id = ? ORDER BY created_at DESC LIMIT 30",
    )
    .bind(channelId)
    .all<{ id: string; summary: string; status: string; message: string | null; client_name: string; created_at: number; applied_at: number | null }>();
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
      }, null, 2),
    }],
  };
}

// MARK: - The app's side

/** GET /api/operations: what's waiting, oldest first. */
export async function handleListOperations(request: Request, db: D1Database): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  const { results } = await db
    .prepare(
      "SELECT id, tool, args_json, summary, client_name, created_at FROM operations WHERE channel_id = ? AND status = 'pending' ORDER BY created_at ASC LIMIT 50",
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

/** POST /api/operations/<id>: the app says whether it went in. */
export async function handleCompleteOperation(
  request: Request,
  db: D1Database,
  id: string,
  nowMs = Date.now(),
): Promise<Response> {
  const auth = await authenticateWriter(request, db);
  if (!auth) return jsonResponse({ error: "unauthorized" }, 401);
  let body: { status?: unknown; message?: unknown } = {};
  try {
    body = await request.json();
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }
  const status = body.status === "applied" || body.status === "failed" ? body.status : null;
  if (!status) return jsonResponse({ error: "invalid_status" }, 400);
  const message = typeof body.message === "string" ? body.message.slice(0, 500) : null;
  const res = await db
    .prepare("UPDATE operations SET status = ?, message = ?, applied_at = ? WHERE id = ? AND channel_id = ?")
    .bind(status, message, nowMs, id, auth.channelId)
    .run();
  if ((res.meta.changes ?? 0) === 0) return jsonResponse({ error: "not_found" }, 404);
  return jsonResponse({ ok: true });
}
