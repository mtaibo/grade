export interface D1PreparedStatement {
  bind(...values: unknown[]): D1PreparedStatement;
  first<T = Record<string, unknown>>(column?: string): Promise<T | null>;
  all<T = Record<string, unknown>>(): Promise<{ results: T[] }>;
  run(): Promise<{ success: boolean; meta: { changes?: number } }>;
}

export interface D1Database {
  prepare(query: string): D1PreparedStatement;
}

export interface Env {
  DB: D1Database;
}

// Mirrors `App/Sources/Model/AISnapshot.swift`.
export interface AISnapshot {
  version: number;
  generatedAt: string;
  hasStudy: boolean;
  study: StudyInfo;
  record: RecordInfo;
  courses: CourseSummary[];
  dates: DateItem[];
  activeScheduleID?: string | null;
  schedules: ScheduleInfo[];
  archives: ArchiveSummary[];
  /** The user lets AIs change Grade (absent: yes). */
  allowsChanges?: boolean;
  /** The app has a timetable screen; absent in versions that all do. */
  editsSchedule?: boolean | null;
  /** The app gives a subject an AI adds the id of its change, so later changes can point at it. */
  chainsChanges?: boolean | null;
  /** IANA time zone identifier of the device that generated this snapshot (e.g. "Europe/Madrid"). */
  timeZone?: string | null;
}

export interface StudyInfo {
  name: string;
  institution: string;
  studyType: string;
  years: number;
  termsPerYear: number;
  termName: string;
  yearName: string;
  usesCredits: boolean;
}

export interface RecordInfo {
  average?: number | null;
  passedCredits: number;
  totalCredits: number;
  completedCount: number;
  passedCount: number;
  totalCount: number;
  usesCredits: boolean;
  byYear: YearRecord[];
}

export interface YearRecord {
  year: number;
  label: string;
  average?: number | null;
  passedCredits: number;
  totalCredits: number;
  completedCount: number;
  passedCount: number;
  totalCount: number;
}

export interface CourseSummary {
  year: number;
  label: string;
  subjects: SubjectItem[];
}

export interface SubjectItem {
  id: string;
  name: string;
  year: number;
  yearLabel: string;
  term?: number | null;
  relativeTerm?: number | null;
  termLabel: string;
  ectsCredits: number;
  isPerTerm: boolean;
  isSingleGrade: boolean;
  isUndecided: boolean;
  rounding: string;
  hasHonors: boolean;
  annotations: string;
  activeSession: "ordinary" | "extraordinary";
  ordinary: SittingInfo;
  extraordinary?: SittingInfo | null;
  /** The extraordinary sitting has its own tree (absent in older versions). */
  hasOwnExtraordinary?: boolean | null;
}

export interface SittingInfo {
  session: "ordinary" | "extraordinary";
  label: string;
  examDate?: string | null;
  examEndDate?: string | null;
  isNotPresented: boolean;
  worst: number;
  best: number;
  threshold: number;
  status: "guaranteed" | "possible" | "impossible";
  neededAverage?: number | null;
  enteredCount: number;
  leafCount: number;
  isComplete: boolean;
  verdict: string;
  evaluation: EvaluationNode;
}

export interface EnteredGrade {
  value: number;
  outOf: number;
  normalized: number;
  letter?: string | null;
  carriedOver: boolean;
  locked: boolean;
}

export interface EvaluationNode {
  id?: string | null;
  kind: "grade" | "group" | "alternatives" | "bonus" | "requirement" | "formula";
  name: string;
  weight?: number | null;
  absorbedBy?: string | null;
  variable?: string | null;
  combination?: string | null;
  scaleMax?: number | null;
  isFinalExam?: boolean | null;
  category?: string | null;
  date?: string | null;
  endDate?: string | null;
  grade?: EnteredGrade | null;
  minimum?: string | null;
  recovery?: string | null;
  expression?: string | null;
  description?: string | null;
  pickBest?: boolean | null;
  selectedBranch?: number | null;
  parentCap?: number | null;
  children?: EvaluationNode[] | null;
}

export interface DateItem {
  id: string;
  subjectID: string;
  subjectName: string;
  year: number;
  termLabel: string;
  title: string;
  date: string;
  endDate?: string | null;
  kind: "exam" | "quiz" | "work" | "other";
  isGraded: boolean;
}

export interface ScheduleInfo {
  id: string;
  name: string;
  startDate: string;
  endDate: string;
  classes: ScheduleClass[];
  freeDays: FreeDay[];
  overrides: ScheduleOverride[];
}

export interface ScheduleClass {
  id: string;
  subjectID?: string | null;
  title: string;
  label: string;
  weekday: number;
  weekdayName: string;
  startMinutes: number;
  endMinutes: number;
  timeText: string;
  room: string;
  from?: string | null;
  until?: string | null;
}

export interface FreeDay {
  name: string;
  start: string;
  end: string;
}

export interface ScheduleOverride {
  occurrenceID: string;
  classTitle: string;
  day: string;
  isCancelled: boolean;
  start?: string | null;
  end?: string | null;
  room?: string | null;
  note?: string | null;
}

export interface ArchiveSummary {
  id: string;
  name: string;
  institution: string;
  studyType: string;
  archivedAt: string;
  average?: number | null;
  passedCredits: number;
  totalCredits: number;
  subjectCount: number;
  subjects: ArchivedSubject[];
}

export interface ArchivedSubject {
  name: string;
  year: number;
  ectsCredits: number;
  grade?: number | null;
  status: string;
  hasHonors: boolean;
  isNotPresented: boolean;
}
