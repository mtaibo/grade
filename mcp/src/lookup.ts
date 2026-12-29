import { fold } from "./crypto.ts";
import type { AISnapshot, SubjectItem } from "./types.ts";

export function allSubjects(snapshot: AISnapshot): SubjectItem[] {
  return snapshot.courses.flatMap((c) => c.subjects);
}

/** Subjects a name or id can mean: the one with that id or name, or every one containing it. */
export function matchSubjects(subjects: SubjectItem[], query: unknown): SubjectItem[] {
  const raw = typeof query === "string" ? query.trim() : "";
  if (!raw) return [];
  const byId = subjects.find((s) => s.id.toLowerCase() === raw.toLowerCase());
  if (byId) return [byId];
  const q = fold(raw);
  const exact = subjects.filter((s) => fold(s.name.trim()) === q);
  return exact.length ? exact : subjects.filter((s) => fold(s.name).includes(q));
}

/** Why a query that means several can't be used, with what tells them apart. */
export function ambiguousSubjects(query: unknown, matches: SubjectItem[]): string {
  const options = matches.map((s) => `${s.name} (${s.yearLabel}, id ${s.id})`).join(", ");
  return `Multiple subjects match '${String(query)}': ${options}. Please be more specific, or pass the id.`;
}
