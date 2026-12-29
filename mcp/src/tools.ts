import { fold } from "./crypto.ts";
import { allSubjects, ambiguousSubjects, matchSubjects } from "./lookup.ts";
import { projectSnapshot, type PendingOperation, type Projection } from "./projection.ts";
import { isoDayOfSnapshotDate, localDayString, localISO, resolveTimeZone } from "./time.ts";
import type {
  AISnapshot,
  DateItem,
  EvaluationNode,
  ScheduleInfo,
  SittingInfo,
  SubjectItem,
} from "./types.ts";

export interface McpToolAnnotations {
  title?: string;
  readOnlyHint?: boolean;
  destructiveHint?: boolean;
  idempotentHint?: boolean;
  openWorldHint?: boolean;
}

export interface McpToolDefinition {
  name: string;
  title: string;
  description: string;
  inputSchema: Record<string, unknown>;
  annotations?: McpToolAnnotations;
}

export interface McpToolResult {
  content: Array<{ type: "text"; text: string }>;
  isError?: boolean;
}

const READ_ANNOTATIONS: McpToolAnnotations = {
  readOnlyHint: true,
  destructiveHint: false,
  idempotentHint: true,
  openWorldHint: false,
};

export const TOOL_DEFINITIONS: McpToolDefinition[] = [
  {
    name: "list_subjects",
    title: "List subjects and record",
    description:
      "List subjects (grade range, status, needed average, verdict) plus the overall/per-year academic record (GPA, credits). Filter by year/term or include archived studies. 'pendingChanges' lists changes Grade hasn't applied yet.",
    inputSchema: {
      type: "object",
      properties: {
        year: { type: "integer", description: "Academic year (1, 2…)." },
        term: { type: "integer", description: "Relative or degree-wide term (year-long subjects included)." },
        include_archived: { type: "boolean", description: "Include archived studies (default false)." },
      },
      additionalProperties: false,
    },
    annotations: READ_ANNOTATIONS,
  },
  {
    name: "get_subject",
    title: "Read a subject",
    description:
      "Full details of one subject: evaluation tree with stable node ids (keep ids when editing), entered grades, exam dates, notes, and needed grade. Dates are the user's local time.",
    inputSchema: {
      type: "object",
      properties: {
        subject: { type: "string", description: "Subject name (exact or partial) or UUID." },
        session: {
          type: "string",
          enum: ["ordinary", "extraordinary", "both"],
          description: "Sitting to return (default 'both').",
        },
      },
      required: ["subject"],
      additionalProperties: false,
    },
    annotations: READ_ANNOTATIONS,
  },
  {
    name: "upcoming_dates",
    title: "See upcoming dates",
    description: "List upcoming (or recent past) exams, quizzes, and assignment deadlines, in the user's local time.",
    inputSchema: {
      type: "object",
      properties: {
        days: { type: "integer", description: "Days ahead (default 30, max 365)." },
        include_past_days: { type: "integer", description: "Days back to include (default 0, max 365)." },
        subject: { type: "string", description: "Filter by subject name." },
        pending_only: { type: "boolean", description: "Exclude already-graded items." },
      },
      additionalProperties: false,
    },
    annotations: READ_ANNOTATIONS,
  },
  {
    name: "get_schedule",
    title: "Read the class timetable",
    description:
      "Get the class timetable (classes, rooms, times, free days, overrides). Pass 'date' ('YYYY-MM-DD') or 'day' ('hoy'/'today', 'mañana'/'tomorrow', weekday name) to resolve a specific day including free days and overrides.",
    inputSchema: {
      type: "object",
      properties: {
        schedule: { type: "string", description: "Schedule name or ID (default: active schedule)." },
        date: { type: "string", description: "Exact calendar day 'YYYY-MM-DD' (resolves active classes, free days, and overrides)." },
        day: { type: "string", description: "Weekday ('lunes'..'domingo', 'monday'..'sunday', 'hoy'/'today', 'mañana'/'tomorrow', or 1..7 where 1=Sun)." },
      },
      additionalProperties: false,
    },
    annotations: READ_ANNOTATIONS,
  },
];

export function callTool(
  name: string,
  args: Record<string, unknown>,
  snapshot: AISnapshot,
  now = new Date(),
  pending: PendingOperation[] = [],
): McpToolResult {
  switch (name) {
    case "list_subjects":
      return handleListSubjects(args, snapshot, pending);
    case "get_subject":
      return handleGetSubject(args, snapshot, pending);
    case "upcoming_dates":
      return handleUpcomingDates(args, snapshot, now, pending);
    case "get_schedule":
      return handleGetSchedule(args, snapshot, now);
    // Legacy alias kept for backwards compatibility with older clients.
    case "get_record":
      return handleGetRecord(args, snapshot);
    default:
      return errorResult(`Unknown tool: ${name}`);
  }
}

const PENDING_NOTE =
  "Grade applies these when the user opens it. Nothing else in this answer counts them yet, and they don't need to be asked for again.";

/** What's been asked for and isn't in the figures yet, so an AI doesn't think it was lost. */
function pendingFields(pending: PendingOperation[]): Record<string, unknown> {
  if (!pending.length) return {};
  return {
    pendingChanges: pending.map((p) => ({ id: p.id, change: p.summary, askedAt: new Date(p.createdAt).toISOString() })),
    pendingNote: PENDING_NOTE,
  };
}

function handleListSubjects(
  args: Record<string, unknown>,
  snapshot: AISnapshot,
  pending: PendingOperation[],
): McpToolResult {
  const timeZone = resolveTimeZone(snapshot.timeZone);
  const yearFilter = typeof args.year === "number" && Number.isFinite(args.year) ? Math.trunc(args.year) : undefined;
  const termFilter = typeof args.term === "number" && Number.isFinite(args.term) ? Math.trunc(args.term) : undefined;
  const includeArchived = args.include_archived === true;

  const allSubjects = snapshot.courses.flatMap((course) => course.subjects);
  const filtered = allSubjects.filter((s) => {
    if (yearFilter !== undefined && s.year !== yearFilter) return false;
    if (termFilter !== undefined) {
      if (s.term == null) return true; // year-long belongs to every term of its year
      return s.relativeTerm === termFilter || s.term === termFilter;
    }
    return true;
  });

  const payload: Record<string, unknown> = {
    study: {
      name: snapshot.study.name,
      institution: snapshot.study.institution,
      studyType: snapshot.study.studyType,
      usesCredits: snapshot.study.usesCredits,
    },
    generatedAt: snapshot.generatedAt,
    timeZone,
    ...pendingFields(pending),
    record: {
      average: round2(snapshot.record.average),
      passedCredits: snapshot.record.passedCredits,
      totalCredits: snapshot.record.totalCredits,
      completedCount: snapshot.record.completedCount,
      passedCount: snapshot.record.passedCount,
      totalCount: snapshot.record.totalCount,
      byYear: snapshot.record.byYear.map((y) => ({
        year: y.year,
        label: y.label,
        average: round2(y.average),
        passedCredits: y.passedCredits,
        totalCredits: y.totalCredits,
        completedCount: y.completedCount,
        passedCount: y.passedCount,
        totalCount: y.totalCount,
      })),
    },
    count: filtered.length,
    subjects: filtered.map((s) => summarizeSubject(s, timeZone)),
  };

  if (includeArchived && (snapshot.archives ?? []).length > 0) {
    payload.archives = snapshot.archives.map((a) => ({
      id: a.id,
      name: a.name,
      institution: a.institution,
      studyType: a.studyType,
      archivedAt: a.archivedAt,
      average: round2(a.average),
      passedCredits: a.passedCredits,
      totalCredits: a.totalCredits,
      subjectCount: a.subjectCount,
      subjects: a.subjects.map((s) => ({ ...s, grade: round2(s.grade) })),
    }));
  }
  return jsonResult(payload);
}

function handleGetSubject(
  args: Record<string, unknown>,
  snapshot: AISnapshot,
  pending: PendingOperation[],
): McpToolResult {
  const query = typeof args.subject === "string" ? args.subject.trim() : "";
  if (!query) return errorResult("Missing required argument 'subject'.");

  const sessionArg =
    args.session === "ordinary" || args.session === "extraordinary" || args.session === "both"
      ? args.session
      : "both";

  // With the ones waiting to be added, which only exist in the projection.
  const projection = projectSnapshot(snapshot, pending);
  const matches = matchSubjects(allSubjects(projection.snapshot), query);
  if (matches.length > 1) return errorResult(ambiguousSubjects(query, matches));
  const projected = matches[0];
  if (!projected) {
    const available = allSubjects(projection.snapshot).map((s) => s.name).join(", ");
    return errorResult(
      available
        ? `Subject '${query}' not found. Available subjects: ${available}.`
        : `Subject '${query}' not found. There are no subjects in the current study.`,
    );
  }
  const id = projected.id.toLowerCase();
  const own = pending.filter((p) => p.id.toLowerCase() === id || String(p.args.subjectID ?? "").toLowerCase() === id);
  if (projection.queuedSubjects.has(id)) return queuedSubject(projected, snapshot, projection, own);
  const match = allSubjects(snapshot).find((s) => s.id === projected.id)!;
  const timeZone = resolveTimeZone(snapshot.timeZone);

  const result: Record<string, unknown> = {
    id: match.id,
    name: match.name,
    generatedAt: snapshot.generatedAt,
    timeZone,
    ...pendingFields(own),
    year: match.year,
    yearLabel: match.yearLabel,
    term: match.term ?? null,
    termLabel: match.termLabel,
    ectsCredits: match.ectsCredits,
    isSingleGrade: match.isSingleGrade,
    isUndecided: match.isUndecided,
    rounding: match.rounding,
    hasHonors: match.hasHonors,
    annotations: match.annotations || undefined,
    activeSession: match.activeSession,
  };

  if (sessionArg === "ordinary" || sessionArg === "both") {
    result.ordinary = formatSitting(match.ordinary, timeZone);
  }
  if ((sessionArg === "extraordinary" || sessionArg === "both") && match.extraordinary) {
    result.extraordinary = formatSitting(match.extraordinary, timeZone);
  }
  // What the next change is checked against, with the ids of what's about to be added.
  if (projection.changedSubjects.has(id)) {
    result.afterPendingChanges = {
      ...(sessionArg !== "extraordinary" ? { ordinary: formatProjected(projected.ordinary, timeZone) } : {}),
      ...(sessionArg !== "ordinary" && projected.extraordinary
        ? { extraordinary: formatProjected(projected.extraordinary, timeZone) }
        : {}),
    };
  }

  return jsonResult(result);
}

/** One an AI has asked to add and Grade hasn't yet: how it's graded, without any results. */
function queuedSubject(
  subject: SubjectItem,
  snapshot: AISnapshot,
  projection: Projection,
  own: PendingOperation[],
): McpToolResult {
  return jsonResult({
    ...(snapshot.chainsChanges === true ? { id: subject.id } : {}),
    name: subject.name,
    queued: true,
    note: snapshot.chainsChanges === true
      ? "This subject is queued: Grade adds it when the user opens it. It can already be changed; don't add it again."
      : "This subject is queued: Grade adds it when the user opens it, and it can't be changed until then. Don't add it again.",
    timeZone: resolveTimeZone(projection.snapshot.timeZone),
    ...pendingFields(own),
    year: subject.year,
    yearLabel: subject.yearLabel,
    term: subject.term ?? null,
    termLabel: subject.termLabel,
    ectsCredits: subject.ectsCredits,
    annotations: subject.annotations || undefined,
    ordinary: formatProjected(subject.ordinary, resolveTimeZone(projection.snapshot.timeZone)),
  });
}

/** A sitting as it'll be: the tree, grades and dates. Its results are for Grade to work out. */
function formatProjected(sitting: SittingInfo, timeZone: string): Record<string, unknown> {
  return {
    examDate: localISO(sitting.examDate, timeZone),
    examEndDate: localISO(sitting.examEndDate, timeZone),
    evaluation: compactNode(sitting.evaluation, timeZone),
  };
}

function handleUpcomingDates(
  args: Record<string, unknown>,
  snapshot: AISnapshot,
  now: Date,
  pending: PendingOperation[],
): McpToolResult {
  const days = clampInt(args.days, 30, 0, 365);
  const pastDays = clampInt(args.include_past_days, 0, 0, 365);
  const pendingOnly = args.pending_only === true;
  const subjectFilter = typeof args.subject === "string" && args.subject.trim()
    ? fold(args.subject.trim())
    : undefined;

  const tz = resolveTimeZone(snapshot.timeZone);
  const todayIso = localDayString(now, tz);
  const todayEpochDay = isoDayToEpochDay(todayIso);

  const items = snapshot.dates
    .map((item) => {
      const ts = Date.parse(item.date);
      if (Number.isNaN(ts)) return null;
      const itemDay = localDayString(new Date(ts), tz);
      const diffDays = isoDayToEpochDay(itemDay) - todayEpochDay;
      return { item, diffDays };
    })
    .filter((entry): entry is { item: DateItem; diffDays: number } => {
      if (!entry) return false;
      if (entry.diffDays < -pastDays || entry.diffDays > days) return false;
      if (pendingOnly && entry.item.isGraded) return false;
      if (subjectFilter && !fold(entry.item.subjectName).includes(subjectFilter)) return false;
      return true;
    })
    .map(({ item, diffDays }) => formatDateItem(item, diffDays, tz));

  return jsonResult({
    today: todayIso,
    timeZone: tz,
    ...pendingFields(pending.filter((p) => p.tool === "set_date")),
    windowDays: { past: pastDays, ahead: days },
    count: items.length,
    dates: items,
  });
}

function handleGetSchedule(
  args: Record<string, unknown>,
  snapshot: AISnapshot,
  now: Date,
): McpToolResult {
  const schedules = snapshot.schedules ?? [];
  if (!schedules.length) {
    return jsonResult({ message: "No class schedules are configured in Grade.", schedules: [] });
  }

  const tz = resolveTimeZone(snapshot.timeZone);
  let targetIsoDay: string | undefined;
  let dayFilter: number | undefined;

  if (args.date !== undefined && args.date !== null && args.date !== "") {
    if (typeof args.date !== "string" || !isValidIsoDay(args.date.trim())) {
      return errorResult(`Invalid 'date' '${String(args.date)}'. Use 'YYYY-MM-DD'.`);
    }
    targetIsoDay = args.date.trim();
    dayFilter = isoDayWeekday(targetIsoDay);
  } else if (args.day !== undefined && args.day !== null && args.day !== "") {
    const parsed = parseDayOrRelative(args.day, now, tz);
    if (!parsed) {
      return errorResult(
        `Invalid 'day' value '${String(args.day)}'. Use a weekday name (lunes..domingo / monday..sunday), 'hoy'/'today', 'mañana'/'tomorrow', or 1..7.`,
      );
    }
    dayFilter = parsed.weekday;
    targetIsoDay = parsed.isoDay;
  }

  const query = typeof args.schedule === "string" ? args.schedule.trim() : "";
  let chosen: ScheduleInfo | undefined;
  if (query) {
    const folded = fold(query);
    chosen =
      schedules.find((s) => s.id.toLowerCase() === query.toLowerCase() || fold(s.name) === folded) ??
      schedules.find((s) => fold(s.name).includes(folded));
    if (!chosen) {
      return errorResult(
        `Schedule '${query}' not found. Available: ${schedules.map((s) => s.name).join(", ")}.`,
      );
    }
  } else if (targetIsoDay) {
    chosen =
      schedules.find((s) => {
        const start = isoDayOfSnapshotDate(s.startDate, tz);
        const end = isoDayOfSnapshotDate(s.endDate, tz);
        return start && end && targetIsoDay! >= start && targetIsoDay! <= end;
      }) ??
      schedules.find((s) => s.id === snapshot.activeScheduleID) ??
      schedules[0];
  } else {
    chosen = schedules.find((s) => s.id === snapshot.activeScheduleID) ?? schedules[0];
  }

  const schedStart = isoDayOfSnapshotDate(chosen.startDate, tz);
  const schedEnd = isoDayOfSnapshotDate(chosen.endDate, tz);

  // If a concrete calendar day was requested (`date`, or `day: "hoy"/"mañana"`), resolve
  // schedule bounds, free days, class `from`/`until` bounds, and single-day overrides directly.
  if (targetIsoDay && dayFilter) {
    const inWindow = (!schedStart || targetIsoDay >= schedStart) && (!schedEnd || targetIsoDay <= schedEnd);
    const freeDay = chosen.freeDays.find((f) => {
      const fStart = isoDayOfSnapshotDate(f.start, tz);
      const fEnd = isoDayOfSnapshotDate(f.end, tz) ?? fStart;
      return fStart && fEnd && targetIsoDay! >= fStart && targetIsoDay! <= fEnd;
    });

    const dayOverrides = new Map(
      chosen.overrides
        .filter((o) => o.day === targetIsoDay)
        .map((o) => [o.occurrenceID.split("/")[0].toLowerCase(), o]),
    );

    const resolvedClasses = !inWindow || freeDay
      ? []
      : chosen.classes
          .filter((c) => {
            if (c.weekday !== dayFilter) return false;
            const cFrom = c.from ? isoDayOfSnapshotDate(c.from, tz) : null;
            const cUntil = c.until ? isoDayOfSnapshotDate(c.until, tz) : null;
            if (cFrom && targetIsoDay! < cFrom) return false;
            if (cUntil && targetIsoDay! > cUntil) return false;
            return true;
          })
          .map((c) => {
            const ov = dayOverrides.get(c.id.toLowerCase());
            return {
              title: c.title,
              label: c.label || undefined,
              weekday: c.weekday,
              weekdayName: c.weekdayName,
              time: c.timeText,
              room: (ov?.room ?? c.room) || undefined,
              ...(ov
                ? {
                    override: {
                      cancelled: ov.isCancelled,
                      ...(ov.start ? { start: ov.start } : {}),
                      ...(ov.end ? { end: ov.end } : {}),
                      ...(ov.room ? { room: ov.room } : {}),
                      ...(ov.note ? { note: ov.note } : {}),
                    },
                  }
                : {}),
            };
          });

    return jsonResult({
      date: targetIsoDay,
      timeZone: tz,
      schedule: {
        id: chosen.id,
        name: chosen.name,
        startDate: schedStart ?? chosen.startDate,
        endDate: schedEnd ?? chosen.endDate,
        inWindow,
        ...(freeDay ? { isFreeDay: true, freeDayName: freeDay.name || "Día sin clase" } : {}),
        classes: resolvedClasses,
      },
      availableSchedules: schedules.map((s) => ({
        id: s.id,
        name: s.name,
        isActive: s.id === snapshot.activeScheduleID,
      })),
    });
  }

  const classes = dayFilter
    ? chosen.classes.filter((c) => c.weekday === dayFilter)
    : chosen.classes;

  return jsonResult({
    schedule: {
      id: chosen.id,
      name: chosen.name,
      startDate: schedStart ?? chosen.startDate,
      endDate: schedEnd ?? chosen.endDate,
      classes: classes.map((c) => ({
        title: c.title,
        label: c.label || undefined,
        weekday: c.weekday,
        weekdayName: c.weekdayName,
        time: c.timeText,
        room: c.room || undefined,
        from: c.from ? (isoDayOfSnapshotDate(c.from, tz) ?? c.from) : undefined,
        until: c.until ? (isoDayOfSnapshotDate(c.until, tz) ?? c.until) : undefined,
      })),
      freeDays: chosen.freeDays.map((f) => ({
        name: f.name,
        start: isoDayOfSnapshotDate(f.start, tz) ?? f.start,
        end: isoDayOfSnapshotDate(f.end, tz) ?? f.end,
      })),
      overrides: chosen.overrides,
    },
    availableSchedules: schedules.map((s) => ({
      id: s.id,
      name: s.name,
      startDate: isoDayOfSnapshotDate(s.startDate, tz) ?? s.startDate,
      endDate: isoDayOfSnapshotDate(s.endDate, tz) ?? s.endDate,
      isActive: s.id === snapshot.activeScheduleID,
    })),
  });
}

function handleGetRecord(
  args: Record<string, unknown>,
  snapshot: AISnapshot,
): McpToolResult {
  const includeArchived = args.include_archived !== false;
  const completedSubjects = snapshot.courses.flatMap((course) =>
    course.subjects
      .map((s) => ({ subject: s, active: activeSitting(s) }))
      .filter(({ active }) => active.isComplete)
      .map(({ subject, active }) => ({
        name: subject.name,
        year: subject.year,
        termLabel: subject.termLabel,
        ectsCredits: subject.ectsCredits,
        grade: round2(active.worst),
        status: active.status,
        session: active.label,
        hasHonors: subject.hasHonors,
      })),
  );

  const payload: Record<string, unknown> = {
    study: snapshot.study,
    generatedAt: snapshot.generatedAt,
    record: {
      ...snapshot.record,
      average: round2(snapshot.record.average),
      byYear: snapshot.record.byYear.map((y) => ({
        ...y,
        average: round2(y.average),
      })),
    },
    completedSubjects,
  };
  if (includeArchived && (snapshot.archives ?? []).length) {
    payload.archives = snapshot.archives.map((a) => ({
      ...a,
      average: round2(a.average),
      subjects: a.subjects.map((s) => ({
        ...s,
        grade: round2(s.grade),
      })),
    }));
  }
  return jsonResult(payload);
}

function summarizeSubject(s: SubjectItem, timeZone: string): Record<string, unknown> {
  const sitting = activeSitting(s);
  return {
    id: s.id,
    name: s.name,
    year: s.year,
    yearLabel: s.yearLabel,
    term: s.term ?? null,
    termLabel: s.termLabel,
    ectsCredits: s.ectsCredits,
    activeSession: sitting.label,
    worst: round2(sitting.worst),
    best: round2(sitting.best),
    threshold: sitting.threshold,
    status: sitting.status,
    neededAverage: round2(sitting.neededAverage),
    enteredCount: sitting.enteredCount,
    leafCount: sitting.leafCount,
    isComplete: sitting.isComplete,
    hasHonors: s.hasHonors,
    verdict: sitting.verdict,
    examDate: localISO(sitting.examDate, timeZone),
  };
}

function activeSitting(s: SubjectItem): SittingInfo {
  return s.activeSession === "extraordinary" && s.extraordinary ? s.extraordinary : s.ordinary;
}

function formatSitting(sitting: SittingInfo, timeZone: string): Record<string, unknown> {
  return {
    session: sitting.session,
    label: sitting.label,
    examDate: localISO(sitting.examDate, timeZone),
    examEndDate: localISO(sitting.examEndDate, timeZone),
    isNotPresented: sitting.isNotPresented || undefined,
    worst: round2(sitting.worst),
    best: round2(sitting.best),
    threshold: sitting.threshold,
    status: sitting.status,
    neededAverage: round2(sitting.neededAverage),
    enteredCount: sitting.enteredCount,
    leafCount: sitting.leafCount,
    isComplete: sitting.isComplete,
    verdict: sitting.verdict,
    evaluation: compactNode(sitting.evaluation, timeZone),
  };
}

function compactNode(node: EvaluationNode, timeZone: string): Record<string, unknown> {
  const out: Record<string, unknown> = {
    ...(node.id != null ? { id: node.id } : {}),
    kind: node.kind,
    name: node.name,
  };
  if (node.variable != null) out.variable = node.variable;
  if (node.weight != null) out.weight = round4(node.weight);
  if (node.absorbedBy != null) out.absorbedBy = node.absorbedBy;
  if (node.combination != null) out.combination = node.combination;
  if (node.scaleMax != null) out.scaleMax = node.scaleMax;
  if (node.isFinalExam) out.isFinalExam = true;
  if (node.category != null) out.category = node.category;
  if (node.date != null) out.date = localISO(node.date, timeZone);
  if (node.endDate != null) out.endDate = localISO(node.endDate, timeZone);
  if (node.grade != null) {
    out.grade = {
      value: round2(node.grade.value),
      outOf: round2(node.grade.outOf),
      normalized: round2(node.grade.normalized),
      ...(node.grade.letter ? { letter: node.grade.letter } : {}),
      ...(node.grade.carriedOver ? { carriedOver: true } : {}),
      ...(node.grade.locked ? { locked: true } : {}),
    };
  }
  if (node.minimum != null) out.minimum = node.minimum;
  if (node.recovery != null) out.recovery = node.recovery;
  if (node.expression != null) out.expression = node.expression;
  if (node.description != null) out.description = node.description;
  if (node.pickBest != null) out.pickBest = node.pickBest;
  if (node.selectedBranch != null) out.selectedBranch = node.selectedBranch;
  if (node.parentCap != null) out.parentCap = node.parentCap;
  if (node.children?.length) out.children = node.children.map((child) => compactNode(child, timeZone));
  return out;
}

function formatDateItem(item: DateItem, diffDays: number, timeZone: string): Record<string, unknown> {
  return {
    subject: item.subjectName,
    year: item.year,
    termLabel: item.termLabel,
    title: item.title,
    kind: item.kind,
    date: localISO(item.date, timeZone),
    endDate: localISO(item.endDate, timeZone),
    isGraded: item.isGraded,
    daysFromNow: diffDays,
  };
}

function isoDayToEpochDay(isoDay: string): number {
  const [y, m, d] = isoDay.split("-").map(Number);
  return Math.floor(Date.UTC(y, m - 1, d) / 86_400_000);
}

function epochDayToIsoDay(epochDay: number): string {
  const d = new Date(epochDay * 86_400_000);
  const y = d.getUTCFullYear();
  const m = String(d.getUTCMonth() + 1).padStart(2, "0");
  const day = String(d.getUTCDate()).padStart(2, "0");
  return `${y}-${m}-${day}`;
}

function isoDayWeekday(isoDay: string): number {
  const [y, m, d] = isoDay.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d)).getUTCDay() + 1; // 1=Sun..7=Sat
}

function isValidIsoDay(text: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(text)) return false;
  const [y, m, d] = text.split("-").map(Number);
  const check = new Date(Date.UTC(y, m - 1, d));
  return check.getUTCFullYear() === y && check.getUTCMonth() === m - 1 && check.getUTCDate() === d;
}

function parseDayOrRelative(
  raw: unknown,
  now: Date,
  timeZone: string,
): { weekday: number; isoDay?: string } | null {
  if (typeof raw === "number" && Number.isFinite(raw)) {
    const n = Math.trunc(raw);
    return n >= 1 && n <= 7 ? { weekday: n } : null;
  }
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (isValidIsoDay(trimmed)) {
    return { weekday: isoDayWeekday(trimmed), isoDay: trimmed };
  }
  const key = fold(trimmed);
  const todayIso = localDayString(now, timeZone);
  if (key === "hoy" || key === "today") {
    return { weekday: isoDayWeekday(todayIso), isoDay: todayIso };
  }
  if (key === "manana" || key === "tomorrow") {
    const nextIso = epochDayToIsoDay(isoDayToEpochDay(todayIso) + 1);
    return { weekday: isoDayWeekday(nextIso), isoDay: nextIso };
  }
  const map: Record<string, number> = {
    domingo: 1, sunday: 1, sun: 1, "1": 1,
    lunes: 2, monday: 2, mon: 2, "2": 2,
    martes: 3, tuesday: 3, tue: 3, "3": 3,
    miercoles: 4, wednesday: 4, wed: 4, "4": 4,
    jueves: 5, thursday: 5, thu: 5, "5": 5,
    viernes: 6, friday: 6, fri: 6, "6": 6,
    sabado: 7, saturday: 7, sat: 7, "7": 7,
  };
  const weekday = map[key];
  return weekday ? { weekday } : null;
}

function clampInt(value: unknown, fallback: number, min: number, max: number): number {
  if (typeof value !== "number" || !Number.isFinite(value)) return fallback;
  return Math.min(Math.max(Math.trunc(value), min), max);
}

function round2(value: number | null | undefined): number | null | undefined {
  if (value === null || value === undefined || !Number.isFinite(value)) return value;
  return Math.round(value * 100) / 100;
}

function round4(value: number): number {
  return Math.round(value * 10_000) / 10_000;
}

function jsonResult(data: unknown): McpToolResult {
  return {
    content: [{ type: "text", text: JSON.stringify(data) }],
  };
}

function errorResult(message: string): McpToolResult {
  return {
    content: [{ type: "text", text: message }],
    isError: true,
  };
}
