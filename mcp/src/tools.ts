import type {
  AISnapshot,
  DateItem,
  EvaluationNode,
  ScheduleInfo,
  SittingInfo,
  SubjectItem,
} from "./types.ts";

export interface McpToolDefinition {
  name: string;
  description: string;
  inputSchema: Record<string, unknown>;
}

export interface McpToolResult {
  content: Array<{ type: "text"; text: string }>;
  isError?: boolean;
}

export const TOOL_DEFINITIONS: McpToolDefinition[] = [
  {
    name: "list_subjects",
    description:
      "List subjects from Grade with their current secured grade, reachable range, pass status, needed average on pending parts, and verdict. Optionally filter by year or term.",
    inputSchema: {
      type: "object",
      properties: {
        year: {
          type: "integer",
          description: "Filter by academic year (1, 2, 3...).",
        },
        term: {
          type: "integer",
          description:
            "Filter by relative term within the year (1, 2...) or degree-wide term number. Year-long subjects are included when filtering by term.",
        },
        include_archived: {
          type: "boolean",
          description: "Include summaries of archived studies (default false).",
        },
      },
      additionalProperties: false,
    },
  },
  {
    name: "get_subject",
    description:
      "Get full details of one subject: evaluation tree (groups, weights, formulas, minimums, recovery rules), entered grades, exam dates, annotations, and precomputed status/needed grade for ordinary and/or extraordinary sittings.",
    inputSchema: {
      type: "object",
      properties: {
        subject: {
          type: "string",
          description: "Subject name (exact or partial, case/accent-insensitive) or subject UUID.",
        },
        session: {
          type: "string",
          enum: ["ordinary", "extraordinary", "both"],
          description: "Which sitting to return (default: 'both').",
        },
      },
      required: ["subject"],
      additionalProperties: false,
    },
  },
  {
    name: "upcoming_dates",
    description:
      "List upcoming (and optionally recent past) exams, quizzes, and assignment deadlines from Grade.",
    inputSchema: {
      type: "object",
      properties: {
        days: {
          type: "integer",
          description: "Days ahead to include (default 30, max 365).",
        },
        include_past_days: {
          type: "integer",
          description: "Also include dates from the last N days (default 0, max 365).",
        },
        subject: {
          type: "string",
          description: "Filter by subject name (partial, case/accent-insensitive).",
        },
        pending_only: {
          type: "boolean",
          description: "If true, exclude dates that already have a grade entered.",
        },
      },
      additionalProperties: false,
    },
  },
  {
    name: "get_schedule",
    description:
      "Get the class timetable (weekly classes, rooms, times, holidays/free days, and single-day overrides).",
    inputSchema: {
      type: "object",
      properties: {
        schedule: {
          type: "string",
          description:
            "Schedule name or ID. If omitted, returns the currently active schedule.",
        },
        day: {
          type: "string",
          description:
            "Filter classes to a specific weekday ('lunes'..'domingo', 'monday'..'sunday', 'hoy'/'today', 'mañana'/'tomorrow', or 1..7 where 1=Sunday, 2=Monday).",
        },
      },
      additionalProperties: false,
    },
  },
  {
    name: "get_record",
    description:
      "Get the overall academic record: weighted average, passed and total credits, completed subjects per year, and optionally archived studies.",
    inputSchema: {
      type: "object",
      properties: {
        include_archived: {
          type: "boolean",
          description: "Include archived studies in the response (default true).",
        },
      },
      additionalProperties: false,
    },
  },
];

export function callTool(
  name: string,
  args: Record<string, unknown>,
  snapshot: AISnapshot,
  now = new Date(),
): McpToolResult {
  switch (name) {
    case "list_subjects":
      return handleListSubjects(args, snapshot);
    case "get_subject":
      return handleGetSubject(args, snapshot);
    case "upcoming_dates":
      return handleUpcomingDates(args, snapshot, now);
    case "get_schedule":
      return handleGetSchedule(args, snapshot, now);
    case "get_record":
      return handleGetRecord(args, snapshot);
    default:
      return errorResult(`Unknown tool: ${name}`);
  }
}

function handleListSubjects(
  args: Record<string, unknown>,
  snapshot: AISnapshot,
): McpToolResult {
  const yearFilter = typeof args.year === "number" ? Math.trunc(args.year) : undefined;
  const termFilter = typeof args.term === "number" ? Math.trunc(args.term) : undefined;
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
    study: snapshot.study,
    generatedAt: snapshot.generatedAt,
    count: filtered.length,
    subjects: filtered.map((s) => summarizeSubject(s)),
  };
  if (includeArchived) {
    payload.archives = snapshot.archives.map((a) => ({
      id: a.id,
      name: a.name,
      institution: a.institution,
      studyType: a.studyType,
      average: round2(a.average),
      passedCredits: a.passedCredits,
      totalCredits: a.totalCredits,
      subjectCount: a.subjectCount,
    }));
  }
  return jsonResult(payload);
}

function handleGetSubject(
  args: Record<string, unknown>,
  snapshot: AISnapshot,
): McpToolResult {
  const query = typeof args.subject === "string" ? args.subject.trim() : "";
  if (!query) return errorResult("Missing required argument 'subject'.");

  const sessionArg =
    args.session === "ordinary" || args.session === "extraordinary" || args.session === "both"
      ? args.session
      : "both";

  const subjects = snapshot.courses.flatMap((c) => c.subjects);
  const foldedQuery = fold(query);

  // 1. Exact ID or exact folded name
  let match = subjects.find(
    (s) => s.id.toLowerCase() === query.toLowerCase() || fold(s.name) === foldedQuery,
  );
  if (!match) {
    // 2. Substring match
    const partial = subjects.filter((s) => fold(s.name).includes(foldedQuery));
    if (partial.length === 1) {
      match = partial[0];
    } else if (partial.length > 1) {
      return errorResult(
        `Multiple subjects match '${query}': ${partial.map((s) => s.name).join(", ")}. Please be more specific.`,
      );
    }
  }

  if (!match) {
    const available = subjects.map((s) => s.name).join(", ");
    return errorResult(
      available
        ? `Subject '${query}' not found. Available subjects: ${available}.`
        : `Subject '${query}' not found. There are no subjects in the current study.`,
    );
  }

  const result: Record<string, unknown> = {
    id: match.id,
    name: match.name,
    generatedAt: snapshot.generatedAt,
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
    result.ordinary = formatSitting(match.ordinary);
  }
  if ((sessionArg === "extraordinary" || sessionArg === "both") && match.extraordinary) {
    result.extraordinary = formatSitting(match.extraordinary);
  }

  return jsonResult(result);
}

function handleUpcomingDates(
  args: Record<string, unknown>,
  snapshot: AISnapshot,
  now: Date,
): McpToolResult {
  const days = clampInt(args.days, 30, 0, 365);
  const pastDays = clampInt(args.include_past_days, 0, 0, 365);
  const pendingOnly = args.pending_only === true;
  const subjectFilter = typeof args.subject === "string" && args.subject.trim()
    ? fold(args.subject.trim())
    : undefined;

  const startMs = now.getTime() - pastDays * 86_400_000;
  const endMs = now.getTime() + days * 86_400_000;

  const items = snapshot.dates
    .filter((item) => {
      const ts = Date.parse(item.date);
      if (Number.isNaN(ts) || ts < startMs || ts > endMs) return false;
      if (pendingOnly && item.isGraded) return false;
      if (subjectFilter && !fold(item.subjectName).includes(subjectFilter)) return false;
      return true;
    })
    .map((item) => formatDateItem(item, now));

  return jsonResult({
    now: now.toISOString(),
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
  if (!snapshot.schedules.length) {
    return jsonResult({
      message: "No class schedules are configured in Grade.",
      schedules: [],
    });
  }

  const query = typeof args.schedule === "string" ? args.schedule.trim() : "";
  let chosen: ScheduleInfo | undefined;
  if (query) {
    const folded = fold(query);
    chosen =
      snapshot.schedules.find(
        (s) => s.id.toLowerCase() === query.toLowerCase() || fold(s.name) === folded,
      ) ?? snapshot.schedules.find((s) => fold(s.name).includes(folded));
    if (!chosen) {
      return errorResult(
        `Schedule '${query}' not found. Available: ${snapshot.schedules.map((s) => s.name).join(", ")}.`,
      );
    }
  } else {
    chosen =
      snapshot.schedules.find((s) => s.id === snapshot.activeScheduleID) ??
      snapshot.schedules[0];
  }

  const dayFilter = parseWeekdayFilter(args.day, now);
  if (args.day !== undefined && dayFilter === null) {
    return errorResult(
      `Invalid 'day' value '${String(args.day)}'. Use a weekday name (lunes..domingo / monday..sunday), 'hoy'/'today', 'mañana'/'tomorrow', or 1..7.`,
    );
  }

  const classes = dayFilter
    ? chosen.classes.filter((c) => c.weekday === dayFilter)
    : chosen.classes;

  return jsonResult({
    schedule: {
      id: chosen.id,
      name: chosen.name,
      startDate: chosen.startDate,
      endDate: chosen.endDate,
      classes: classes.map((c) => ({
        title: c.title,
        label: c.label || undefined,
        weekday: c.weekday,
        weekdayName: c.weekdayName,
        time: c.timeText,
        room: c.room || undefined,
        from: c.from ?? undefined,
        until: c.until ?? undefined,
      })),
      freeDays: chosen.freeDays,
      overrides: chosen.overrides,
    },
    availableSchedules: snapshot.schedules.map((s) => ({
      id: s.id,
      name: s.name,
      startDate: s.startDate,
      endDate: s.endDate,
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
  if (includeArchived && snapshot.archives.length) {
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

function summarizeSubject(s: SubjectItem): Record<string, unknown> {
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
    examDate: sitting.examDate ?? undefined,
  };
}

function activeSitting(s: SubjectItem): SittingInfo {
  return s.activeSession === "extraordinary" && s.extraordinary ? s.extraordinary : s.ordinary;
}

function formatSitting(sitting: SittingInfo): Record<string, unknown> {
  return {
    session: sitting.session,
    label: sitting.label,
    examDate: sitting.examDate ?? undefined,
    examEndDate: sitting.examEndDate ?? undefined,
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
    evaluation: compactNode(sitting.evaluation),
  };
}

function compactNode(node: EvaluationNode): Record<string, unknown> {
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
  if (node.date != null) out.date = node.date;
  if (node.endDate != null) out.endDate = node.endDate;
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
  if (node.children?.length) out.children = node.children.map(compactNode);
  return out;
}

function formatDateItem(item: DateItem, now: Date): Record<string, unknown> {
  const diffDays = Math.round((Date.parse(item.date) - now.getTime()) / 86_400_000);
  return {
    subject: item.subjectName,
    year: item.year,
    termLabel: item.termLabel,
    title: item.title,
    kind: item.kind,
    date: item.date,
    endDate: item.endDate ?? undefined,
    isGraded: item.isGraded,
    daysFromNow: diffDays,
  };
}

function parseWeekdayFilter(raw: unknown, now: Date): number | null | undefined {
  if (raw === undefined || raw === null || raw === "") return undefined;
  if (typeof raw === "number") {
    const n = Math.trunc(raw);
    return n >= 1 && n <= 7 ? n : null;
  }
  if (typeof raw !== "string") return null;
  const key = fold(raw.trim());
  const jsToday = now.getUTCDay() + 1; // JS 0=Sun -> Calendar 1=Sun
  if (key === "hoy" || key === "today") return jsToday;
  if (key === "manana" || key === "tomorrow") return (jsToday % 7) + 1;
  const map: Record<string, number> = {
    domingo: 1, sunday: 1, sun: 1, "1": 1,
    lunes: 2, monday: 2, mon: 2, "2": 2,
    martes: 3, tuesday: 3, tue: 3, "3": 3,
    miercoles: 4, wednesday: 4, wed: 4, "4": 4,
    jueves: 5, thursday: 5, thu: 5, "5": 5,
    viernes: 6, friday: 6, fri: 6, "6": 6,
    sabado: 7, saturday: 7, sat: 7, "7": 7,
  };
  return map[key] ?? null;
}

function fold(text: string): string {
  return text
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase();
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
    content: [{ type: "text", text: JSON.stringify(data, null, 2) }],
  };
}

function errorResult(message: string): McpToolResult {
  return {
    content: [{ type: "text", text: message }],
    isError: true,
  };
}
