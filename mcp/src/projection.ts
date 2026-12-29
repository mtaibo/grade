import { fold } from "./crypto.ts";
import type { EvaluationNodeSpec, MinimumSpec, RecoverySpec } from "./evaluation.ts";
import { allSubjects } from "./lookup.ts";
import { instantOfLocal, resolveTimeZone } from "./time.ts";
import type { AISnapshot, D1Database, EvaluationNode, SittingInfo, SubjectItem } from "./types.ts";

// How the subjects will be once Grade applies the changes still waiting, in order. Without it a
// change that builds on another (a grade in a subject added a moment ago) would be turned down, or
// checked against a tree that's about to change, until the user opens Grade. Only what later
// changes are checked against is worked out here: results stay the app's job.
//
// The app publishes its copy before it reports a change as applied, so for a moment one can be
// both in the copy and waiting: doing it twice has to leave the same.

export interface PendingOperation {
  id: string;
  tool: string;
  args: Record<string, unknown>;
  summary: string;
  clientName: string;
  createdAt: number;
}

export interface Projection {
  snapshot: AISnapshot;
  /** Subjects that only exist as a change waiting, by id in lower case. */
  queuedSubjects: Set<string>;
  /** Subjects whose evaluation, grades or dates a waiting change touches, by id in lower case. */
  changedSubjects: Set<string>;
}

type Sitting = "ordinary" | "extraordinary";

export async function loadPending(db: D1Database, channelId: string): Promise<PendingOperation[]> {
  const { results } = await db
    .prepare(
      "SELECT id, tool, args_json, summary, client_name, created_at FROM operations WHERE channel_id = ? AND status = 'pending' ORDER BY created_at ASC, rowid ASC",
    )
    .bind(channelId)
    .all<{ id: string; tool: string; args_json: string; summary: string; client_name: string; created_at: number }>();
  return results.map((r) => ({
    id: r.id,
    tool: r.tool,
    args: JSON.parse(r.args_json) as Record<string, unknown>,
    summary: r.summary,
    clientName: r.client_name,
    createdAt: r.created_at,
  }));
}

export function projectSnapshot(snapshot: AISnapshot, pending: PendingOperation[]): Projection {
  const projection: Projection = { snapshot, queuedSubjects: new Set(), changedSubjects: new Set() };
  if (!pending.length) return projection;
  projection.snapshot = { ...snapshot, courses: structuredClone(snapshot.courses) };
  for (const operation of pending) {
    try {
      project(operation, projection);
    } catch {
      // One that no longer fits (the user changed that subject meanwhile): the app will say so.
    }
  }
  for (const subject of allSubjects(projection.snapshot)) {
    if (projection.changedSubjects.has(subject.id.toLowerCase())) carryOver(subject);
  }
  return projection;
}

function project(operation: PendingOperation, projection: Projection): void {
  const { args } = operation;
  if (operation.tool === "add_subject") {
    addSubject(operation, projection);
    return;
  }
  const id = String(args.subjectID ?? "").toLowerCase();
  const subject = allSubjects(projection.snapshot).find((s) => s.id.toLowerCase() === id);
  if (!subject) return;
  const sitting: Sitting = args.sitting === "extraordinary" ? "extraordinary" : "ordinary";
  switch (operation.tool) {
    case "set_notes":
      subject.annotations = String(args.text ?? "");
      return;
    case "set_grade":
      setGrade(subject, sitting, args);
      break;
    case "set_date":
      setDate(subject, sitting, args, resolveTimeZone(projection.snapshot.timeZone));
      break;
    case "update_item":
      editTrees(subject, sitting, (tree) => updateItem(tree, args.updateItem as UpdateSpec));
      break;
    case "add_item":
      editTrees(subject, sitting, (tree) => addItem(tree, args.addItem as AddSpec));
      break;
    case "remove_item":
      editTrees(subject, sitting, (tree) => removeItem(tree, args.removeItem as RemoveSpec));
      break;
    case "set_evaluation":
      editTrees(subject, sitting, (tree) => rebuilt(args.evaluation as EvaluationNodeSpec, tree));
      break;
    default:
      return;
  }
  projection.changedSubjects.add(id);
}

// MARK: - Subjects

function addSubject(operation: PendingOperation, projection: Projection): void {
  const { snapshot, queuedSubjects } = projection;
  const { args } = operation;
  const name = String(args.name);
  const year = Number(args.year);
  const term = typeof args.term === "number" ? args.term : null;
  // Already in the copy: only its acknowledgement is missing.
  if (allSubjects(snapshot).some((s) => s.id.toLowerCase() === operation.id.toLowerCase() || fold(s.name) === fold(name))) return;

  const { study } = snapshot;
  const termsPerYear = Math.max(study.termsPerYear || 1, 1);
  const items = Array.isArray(args.items) ? (args.items as Array<Record<string, unknown>>) : [];
  let root: EvaluationNode;
  if (args.evaluation) {
    root = nodeFromSpec(args.evaluation as EvaluationNodeSpec, "root");
  } else if (items.length) {
    root = weighted(name, items.map((item) => ({
      ...leaf(String(item.name), Number(item.weight), item.finalExam === true, item.kind),
      ...(typeof item.id === "string" ? { id: item.id } : {}),
    })));
  } else if (startsWithTerms(snapshot, term)) {
    root = weighted(name, Array.from({ length: termsPerYear }, (_, index) => {
      const label = `${index + 1}º ${study.termName.trim() || "Cuatrimestre"}`;
      return { ...weighted(label, [leaf(`Examen (${label})`, 1, false)]), id: null, weight: 1 / termsPerYear };
    }));
  } else {
    root = weighted(name, [leaf("Examen", 1, true)]);
  }

  const yearLabel = `${year}º ${study.yearName.trim() || "Año"}`;
  const relativeTerm = term === null ? null : ((term - 1) % termsPerYear) + 1;
  const isSingleGrade = root.kind === "grade";
  const subject: SubjectItem = {
    id: operation.id,
    name,
    year,
    yearLabel,
    term,
    relativeTerm,
    termLabel: relativeTerm === null ? "Anual" : `${relativeTerm}º ${study.termName.trim() || "Cuatrimestre"}`,
    ectsCredits: Number(args.credits),
    isPerTerm: items.length === 0 && !args.evaluation && root.children?.[0]?.kind === "group",
    isSingleGrade,
    isUndecided: root.combination === "undecided",
    rounding: "Sin redondear",
    hasHonors: false,
    annotations: "",
    activeSession: "ordinary",
    ordinary: emptySitting("ordinary", root),
    extraordinary: isSingleGrade ? null : emptySitting("extraordinary", structuredClone(root)),
    hasOwnExtraordinary: false,
  };
  const course = snapshot.courses.find((c) => c.year === year);
  if (course) course.subjects.push(subject);
  else snapshot.courses.push({ year, label: yearLabel, subjects: [subject] });
  queuedSubjects.add(operation.id.toLowerCase());
}

/** School subjects that last the year start with a grade per term, as in the app. */
export function startsWithTerms({ study }: AISnapshot, term: number | null): boolean {
  return term === null && study.studyType !== "Universidad" && study.termsPerYear > 1;
}

function emptySitting(session: Sitting, evaluation: EvaluationNode): SittingInfo {
  return {
    session,
    label: session === "ordinary" ? "Ordinaria" : "Extraordinaria",
    isNotPresented: false,
    worst: 0,
    best: 10,
    threshold: 5,
    status: "possible",
    enteredCount: 0,
    leafCount: 0,
    isComplete: false,
    verdict: "Sin notas todavía",
    evaluation,
  };
}

function weighted(name: string, children: EvaluationNode[]): EvaluationNode {
  return { id: "root", kind: "group", name, combination: "weightedAverage", children };
}

/** No id: the app makes it up, so until then the item goes by its name. */
function leaf(name: string, weight: number, isFinalExam: boolean, kind?: unknown): EvaluationNode {
  return {
    kind: "grade",
    name,
    weight,
    scaleMax: 10,
    ...(isFinalExam ? { isFinalExam: true } : {}),
    ...(typeof kind === "string" ? { category: kind } : isFinalExam ? { category: "exam" } : {}),
  };
}

// MARK: - Grades and dates

function setGrade(subject: SubjectItem, sitting: Sitting, args: Record<string, unknown>): void {
  const enter = (node: EvaluationNode) => {
    if (typeof args.value !== "number") {
      node.grade = null;
      return;
    }
    const outOf = typeof args.outOf === "number" && args.outOf > 0 ? args.outOf : 10;
    const scale = node.scaleMax ?? 10;
    node.grade = {
      value: args.value,
      outOf,
      normalized: Math.min(Math.max((args.value / outOf) * scale, 0), scale),
      carriedOver: false,
      locked: false,
    };
  };
  const leaves = (tree: EvaluationNode | undefined) =>
    nodes(tree).filter((n) => (n.kind === "grade" || n.kind === "bonus") && n.name === args.item);
  if (sitting === "extraordinary") {
    for (const node of leaves(subject.extraordinary?.evaluation)) enter(node);
    return;
  }
  for (const node of leaves(subject.ordinary.evaluation)) enter(node);
}

/**
 * The extraordinary sitting shows the ordinary grades that count there too. Same rules as
 * `keepsForExtraordinary` in Library.swift, but for those that need a section's result, which only
 * the app works out: those stay as they were.
 */
function carryOver(subject: SubjectItem): void {
  const ordinary = new Map<string, { grade: EvaluationNode["grade"]; keeps: boolean | null; locked: boolean }>();
  const walk = (node: EvaluationNode, rule: { text: string; isOwn: boolean } | null, canBeSent: boolean): void => {
    if (node.recovery) rule = { text: node.recovery, isOwn: true };
    canBeSent ||= node.minimum?.includes("va a extraordinaria") ?? false;
    if (node.kind === "grade" && !ordinary.has(node.name)) {
      let keeps: boolean | null;
      if (!rule) keeps = node.isFinalExam !== true;
      else if (rule.text.startsWith("Recuperable")) keeps = false;
      else if (rule.text.startsWith("Se guarda si")) {
        const threshold = Number(/[\d.,]+/.exec(rule.text)?.[0].replace(",", "."));
        keeps = rule.isOwn ? (node.grade?.normalized ?? 0) >= threshold : null;
      } else keeps = true;
      if (keeps && canBeSent) keeps = null;
      ordinary.set(node.name, { grade: node.grade, keeps, locked: rule?.text.startsWith("No recuperable") ?? false });
    }
    const inherited = rule && { ...rule, isOwn: false };
    for (const child of node.children ?? []) walk(child, inherited, canBeSent);
  };
  walk(subject.ordinary.evaluation, null, false);
  for (const node of nodes(subject.extraordinary?.evaluation)) {
    if (node.kind !== "grade" || (node.grade && !node.grade.carriedOver)) continue;
    const source = ordinary.get(node.name);
    const keeps = source?.keeps ?? (source ? Boolean(node.grade) : false);
    const scale = node.scaleMax ?? 10;
    node.grade = source?.grade && keeps
      ? { ...source.grade, normalized: Math.min(source.grade.value / source.grade.outOf, 1) * scale, carriedOver: true, locked: source.locked }
      : null;
  }
}

function setDate(subject: SubjectItem, sitting: Sitting, args: Record<string, unknown>, timeZone: string): void {
  const instant = (value: unknown) => (typeof value === "string" ? instantOfLocal(value, timeZone).toISOString() : null);
  const date = instant(args.date);
  const end = date ? instant(args.end) : null;
  const info = sitting === "extraordinary" ? subject.extraordinary : subject.ordinary;
  if (typeof args.item !== "string" || nodes(info?.evaluation).some((n) => n.name === args.item && n.isFinalExam)) {
    if (info) {
      info.examDate = date;
      info.examEndDate = end;
    }
    return;
  }
  const trees = sitting === "extraordinary" && hasOwnExtraordinary(subject)
    ? [subject.extraordinary?.evaluation]
    : hasOwnExtraordinary(subject)
      ? [subject.ordinary.evaluation]
      : [subject.ordinary.evaluation, subject.extraordinary?.evaluation];
  for (const node of trees.flatMap(nodes)) {
    if (node.kind !== "grade" || node.name !== args.item) continue;
    node.date = date;
    node.endDate = end;
  }
}

// MARK: - Evaluation trees

/** The extraordinary sitting follows the ordinary tree until it's given one of its own. */
function hasOwnExtraordinary(subject: SubjectItem): boolean {
  if (typeof subject.hasOwnExtraordinary === "boolean") return subject.hasOwnExtraordinary;
  if (!subject.extraordinary) return false;
  // Versions that don't say: a tree with the same shape is taken to be the same one.
  const shape = (n: EvaluationNode): unknown => [n.id, n.kind, n.name, n.weight, n.combination, n.expression, (n.children ?? []).map(shape)];
  return JSON.stringify(shape(subject.ordinary.evaluation)) !== JSON.stringify(shape(subject.extraordinary.evaluation));
}

function editTrees(subject: SubjectItem, sitting: Sitting, edit: (tree: EvaluationNode) => EvaluationNode): void {
  const follows = !hasOwnExtraordinary(subject);
  if (sitting === "extraordinary") {
    if (!subject.extraordinary) return;
    subject.extraordinary.evaluation = edit(subject.extraordinary.evaluation);
    subject.hasOwnExtraordinary = true;
    return;
  }
  subject.hasOwnExtraordinary = !follows;
  subject.ordinary.evaluation = edit(subject.ordinary.evaluation);
  if (follows && subject.extraordinary) subject.extraordinary.evaluation = edit(subject.extraordinary.evaluation);
  subject.isSingleGrade = subject.ordinary.evaluation.kind === "grade";
  subject.isUndecided = subject.ordinary.evaluation.combination === "undecided";
  if (subject.isSingleGrade) subject.extraordinary = null;
  else subject.extraordinary ??= emptySitting("extraordinary", withoutGrades(subject.ordinary.evaluation));
}

function withoutGrades(tree: EvaluationNode): EvaluationNode {
  const copy = structuredClone(tree);
  for (const node of nodes(copy)) node.grade = null;
  return copy;
}

interface UpdateSpec {
  itemID?: string | null;
  itemName?: string;
  name?: string;
  weight?: number;
  siblingWeights?: Record<string, number>;
  scaleMax?: number;
  clearMinimum?: boolean;
  minimum?: MinimumSpec;
  clearRecovery?: boolean;
  recovery?: RecoverySpec;
  combination?: string;
  category?: string;
  isFinalExam?: boolean;
  clearAbsorbedBy?: boolean;
  absorbedBy?: string;
  expression?: string;
}

interface AddSpec {
  parentID?: string | null;
  parentName?: string;
  item: EvaluationNodeSpec;
  siblingWeights?: Record<string, number>;
}

interface RemoveSpec {
  itemID?: string | null;
  itemName?: string;
  siblingWeights?: Record<string, number>;
}

function updateItem(tree: EvaluationNode, spec: UpdateSpec): EvaluationNode {
  const found = find(tree, spec.itemID, spec.itemName);
  if (!found) return tree;
  const { node, parent } = found;
  const siblings = parent?.kind === "group" ? parent.children ?? [] : [];
  if (spec.name !== undefined && spec.name !== node.name) {
    // Sibling rules go by name here.
    for (const sibling of siblings) if (sibling.absorbedBy === node.name) sibling.absorbedBy = spec.name;
    node.name = spec.name;
  }
  if (spec.weight !== undefined) node.weight = spec.weight;
  if (spec.scaleMax !== undefined) {
    node.scaleMax = spec.scaleMax;
    if (node.grade) node.grade.normalized = Math.min(node.grade.value / node.grade.outOf, 1) * spec.scaleMax;
  }
  if (spec.combination !== undefined) node.combination = spec.combination;
  if (spec.category !== undefined) node.category = spec.category;
  if (spec.isFinalExam !== undefined) node.isFinalExam = spec.isFinalExam || null;
  if (spec.expression !== undefined) node.expression = spec.expression;
  if (spec.clearMinimum) node.minimum = null;
  else if (spec.minimum) node.minimum = describeMinimum(spec.minimum, siblings);
  if (spec.clearRecovery) node.recovery = null;
  else if (spec.recovery) node.recovery = describeRecovery(spec.recovery);
  if (spec.clearAbsorbedBy) node.absorbedBy = null;
  else if (spec.absorbedBy) node.absorbedBy = nameOf(spec.absorbedBy, siblings);
  setWeights(siblings, spec.siblingWeights);
  return tree;
}

function addItem(tree: EvaluationNode, spec: AddSpec): EvaluationNode {
  const parent = find(tree, spec.parentID, spec.parentName)?.node;
  if (parent?.kind !== "group") return tree;
  const children = (parent.children ??= []);
  const isThere = children.some((c) => (spec.item.id ? sameId(c.id, spec.item.id) : fold(c.name) === fold(spec.item.name)));
  setWeights(children, spec.siblingWeights);
  if (!isThere) children.push(nodeFromSpec(spec.item, uuidOf(spec.item.id), children));
  return tree;
}

function removeItem(tree: EvaluationNode, spec: RemoveSpec): EvaluationNode {
  const found = find(tree, spec.itemID, spec.itemName);
  if (found?.parent?.kind !== "group") return tree;
  const children = (found.parent.children ?? []).filter((c) => c !== found.node);
  for (const child of children) if (child.absorbedBy === found.node.name) child.absorbedBy = null;
  setWeights(children, spec.siblingWeights);
  found.parent.children = children;
  return tree;
}

/**
 * The notes and bonuses a new tree keeps by their name, because no item in it has their id: ones the
 * app hasn't given an id yet, or that came back without it.
 */
export function keptByName(old: EvaluationNode, spec: EvaluationNodeSpec): Map<string, EvaluationNode> {
  const ids = (n: { id?: string | null; children?: Array<{ id?: string | null }> | null }): string[] =>
    [...(n.id ? [n.id.toLowerCase()] : []), ...(n.children ?? []).flatMap(ids)];
  const claimed = new Set(ids(spec));
  const kept = new Map<string, EvaluationNode>();
  for (const node of nodes(old)) {
    const key = `${node.kind}/${node.name}`;
    if ((node.kind !== "grade" && node.kind !== "bonus") || (node.id && claimed.has(node.id.toLowerCase())) || kept.has(key)) continue;
    kept.set(key, node);
  }
  return kept;
}

/** A whole new tree, with the grades and dates of the items it keeps. */
function rebuilt(spec: EvaluationNodeSpec, old: EvaluationNode): EvaluationNode {
  const kept = new Map(nodes(old).filter((n) => n.id).map((n) => [n.id!.toLowerCase(), n]));
  const inGroups = new Set(nodes(old).filter((n) => n.kind === "group").flatMap((n) => n.children ?? []));
  const named = keptByName(old, spec);
  return nodeFromSpec(spec, "root", [], (node, id) => {
    const before = (id ? kept.get(id.toLowerCase()) : undefined) ?? named.get(`${node.kind}/${node.name}`);
    if (!before || before.kind !== node.kind) return;
    // A grade on its own or in a formula goes by its own id, which it keeps.
    if (node.kind === "grade" && !inGroups.has(before)) node.id ??= uuidOf(before.id);
    node.date = before.date;
    node.endDate = before.endDate;
    if (before.grade) {
      const scale = node.scaleMax ?? 10;
      node.grade = { ...before.grade, normalized: Math.min(before.grade.value / before.grade.outOf, 1) * scale };
    }
  });
}

/**
 * A spec as the app will publish it. Ids the app makes up (a grade on its own, or in a formula) are
 * left out: until it does, those items go by their name.
 */
function nodeFromSpec(
  spec: EvaluationNodeSpec,
  id: string | undefined,
  siblings: Array<{ id?: string | null; name: string }> = [],
  keep: (node: EvaluationNode, specId: string | undefined) => void = () => {},
): EvaluationNode {
  const node: EvaluationNode = { kind: spec.kind, name: spec.name };
  if (id && !(id === "root" && spec.kind === "grade")) node.id = id;
  if (spec.weight !== undefined) node.weight = spec.weight;
  if (spec.variable !== undefined) node.variable = spec.variable;
  if (spec.absorbedBy !== undefined) node.absorbedBy = nameOf(spec.absorbedBy, siblings);
  if (spec.minimum) node.minimum = describeMinimum(spec.minimum, siblings);
  if (spec.recovery) node.recovery = describeRecovery(spec.recovery);
  if (spec.description !== undefined) node.description = spec.description;
  switch (spec.kind) {
    case "grade":
      node.scaleMax = spec.scaleMax ?? 10;
      if (spec.isFinalExam) node.isFinalExam = true;
      if (spec.category ?? spec.isFinalExam) node.category = spec.category ?? "exam";
      break;
    case "bonus":
      node.scaleMax = spec.scaleMax ?? 1;
      node.parentCap = spec.parentCap ?? 10;
      break;
    case "alternatives":
      node.pickBest = spec.pickBest ?? false;
      if (spec.selectedBranch !== undefined) node.selectedBranch = spec.selectedBranch;
      break;
    case "group":
      node.combination = spec.combination ?? "weightedAverage";
      break;
    case "formula":
      node.expression = spec.expression;
      break;
  }
  keep(node, spec.id);
  const base = node.id ?? "root";
  const children = spec.children ?? [];
  if (children.length) {
    node.children = children.map((child, index) => {
      const childId = spec.kind === "group"
        ? uuidOf(child.id)
        : spec.kind === "alternatives"
          ? `${base}/branch:${index}`
          : child.kind === "grade" ? undefined : `${base}/var:${child.variable}`;
      return nodeFromSpec(child, childId, spec.kind === "group" ? children : [], keep);
    });
  }
  return node;
}

// MARK: - Helpers

export function nodes(tree: EvaluationNode | null | undefined): EvaluationNode[] {
  return tree ? [tree, ...(tree.children ?? []).flatMap(nodes)] : [];
}

/** By id, or by name only when there's no id: the way the app looks for it. */
function find(
  tree: EvaluationNode,
  id: string | null | undefined,
  name: string | undefined,
): { node: EvaluationNode; parent: EvaluationNode | null } | undefined {
  const matches = (n: EvaluationNode) => (id ? sameId(n.id, id) : name !== undefined && fold(n.name) === fold(name));
  const walk = (node: EvaluationNode, parent: EvaluationNode | null): { node: EvaluationNode; parent: EvaluationNode | null } | undefined => {
    if (matches(node)) return { node, parent };
    for (const child of node.children ?? []) {
      const found = walk(child, node);
      if (found) return found;
    }
    return undefined;
  };
  return walk(tree, null);
}

function sameId(a: string | null | undefined, b: string): boolean {
  return a?.toLowerCase() === b.toLowerCase();
}

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

/** Only a UUID stays as an item's id in the app. */
export function uuidOf(id: string | null | undefined): string | undefined {
  return id && UUID.test(id) ? id : undefined;
}

function setWeights(children: EvaluationNode[], weights: Record<string, number> | undefined): void {
  for (const [ref, weight] of Object.entries(weights ?? {})) {
    const child = children.find((c) => sameId(c.id, ref)) ?? children.find((c) => fold(c.name) === fold(ref));
    if (child) child.weight = weight;
  }
}

function nameOf(ref: string, siblings: Array<{ id?: string | null; name: string }>): string {
  return (siblings.find((s) => sameId(s.id, ref)) ?? siblings.find((s) => fold(s.name) === fold(ref)))?.name ?? ref;
}

function number(value: number): string {
  return String(Math.round(value * 100) / 100).replace(".", ",");
}

/** Same words as `describeMinimum` in AISnapshot.swift. */
function describeMinimum(minimum: MinimumSpec, siblings: Array<{ id?: string | null; name: string }>): string {
  const start = `≥ ${number(minimum.threshold)} (si no llega, `;
  const target = () => nameOf(minimum.target ?? "", siblings);
  switch (minimum.consequence) {
    case "does_not_average": return `${start}no hace media)`;
    case "cap_at": return `${start}limita la nota final a ${number(minimum.cap ?? 4.5)})`;
    case "fails": return `${start}suspende la asignatura)`;
    case "voids": return `${start}esta parte cuenta 0)`;
    case "sends_to_extraordinary": return `${start}va a extraordinaria)`;
    case "weight_goes_to": return `${start}su peso pasa a ${target()})`;
    case "everything_goes_to": return `${start}toda la nota depende de ${target()})`;
  }
}

/** Same words as `describeRecovery` in AISnapshot.swift. */
function describeRecovery(recovery: RecoverySpec): string {
  switch (recovery.rule) {
    case "recoverable_in_extraordinary": return "Recuperable en extraordinaria";
    case "not_recoverable": return "No recuperable (se mantiene la nota de ordinaria)";
    case "partially_recoverable_in_final": return "Parcialmente recuperable en el final";
    case "saved_for_extraordinary": return "Se guarda para extraordinaria (mejorable)";
    case "saved_for_next_year": return "Se guarda para el curso siguiente";
    case "saved_if_at_least": return `Se guarda si alcanza ${number(recovery.threshold ?? 0)}`;
  }
}
