import { fold, randomUUID } from "./crypto.ts";
import { keptByName, uuidOf } from "./projection.ts";
import type { EvaluationNode, SubjectItem } from "./types.ts";

// Validation, normalization, and dry-run preview for editing a subject's evaluation tree
// (edit_evaluation / update_item, add_item, remove_item, set_evaluation, and add_subject).
// Mirrors App/Sources/Model/AIEvaluationEditing.swift and Sources/Engine/FormulaText.swift.

export const WEIGHT_TOLERANCE = 0.005; // 0.5%: accepts rounding like 3 × 0.3333 = 0.9999
const MAX_TREE_DEPTH = 12;
const MAX_TREE_NODES = 200;
const MAX_NAME_LENGTH = 160;
const RECOVERABLE_KINDS = new Set<string>(["grade", "group", "formula"]);

export interface MinimumSpec {
  threshold: number;
  consequence:
    | "fails"
    | "cap_at"
    | "does_not_average"
    | "voids"
    | "sends_to_extraordinary"
    | "weight_goes_to"
    | "everything_goes_to";
  cap?: number;
  target?: string;
}

export interface RecoverySpec {
  rule:
    | "recoverable_in_extraordinary"
    | "not_recoverable"
    | "partially_recoverable_in_final"
    | "saved_for_extraordinary"
    | "saved_for_next_year"
    | "saved_if_at_least";
  threshold?: number;
}

export interface EvaluationNodeSpec {
  id?: string;
  kind: "grade" | "group" | "formula" | "alternatives" | "bonus" | "requirement";
  name: string;
  weight?: number;
  absorbedBy?: string;
  variable?: string;
  combination?: string;
  scaleMax?: number;
  isFinalExam?: boolean;
  category?: "exam" | "quiz" | "work" | "other";
  minimum?: MinimumSpec;
  recovery?: RecoverySpec;
  expression?: string;
  description?: string;
  pickBest?: boolean;
  selectedBranch?: number;
  parentCap?: number;
  children?: EvaluationNodeSpec[];
}

export interface GradeImpact {
  id?: string;
  name: string;
  value: number;
  outOf: number;
}

export interface PreservedGradeImpact {
  id: string;
  from: string;
  to: string;
  value: number;
  outOf: number;
}

export interface EvaluationPreview {
  before: unknown;
  after: unknown;
  preservedGrades: PreservedGradeImpact[];
  lostGrades: GradeImpact[];
  warnings: string[];
}

export interface CheckedEvaluationOp {
  args: Record<string, unknown>;
  summary: string;
  preview: EvaluationPreview;
}

// MARK: - Concise JSON Schemas for MCP tool definitions

export const MINIMUM_SCHEMA = {
  type: ["object", "string", "null"],
  description:
    "Minimum rule {threshold, consequence?: 'fails'|'cap_at'|'does_not_average'|'voids'|'sends_to_extraordinary'|'weight_goes_to'|'everything_goes_to', cap?, target?} or null to clear.",
};

export const RECOVERY_SCHEMA = {
  type: ["string", "object", "null"],
  description:
    "Recovery rule ('recoverable_in_extraordinary'|'not_recoverable'|'partially_recoverable_in_final'|'saved_for_extraordinary'|'saved_for_next_year'|'saved_if_at_least:<N>' or {rule, threshold?}) or null to clear.",
};

export const EVALUATION_NODE_SCHEMA = {
  type: "object",
  description:
    "Evaluation tree node (same format as get_subject; keep existing 'id' values to preserve entered grades). Formulas use ';' for args: min(a; b), max(a; b), si(a >= b; x; y).",
  properties: {
    id: { type: "string" },
    kind: { type: "string", enum: ["grade", "group", "formula", "alternatives", "bonus", "requirement"] },
    name: { type: "string" },
    weight: { type: "number", description: "Fraction (0.4) or % (40)." },
    absorbed_by: { type: ["string", "null"] },
    variable: { type: "string", description: "Symbol inside a formula (e.g. 'P', 'F')." },
    combination: { type: "string", description: "'weightedAverage'|'sum'|'max'|'min'|'bestOf(N)'|'undecided'." },
    scale_max: { type: "number" },
    final_exam: { type: "boolean" },
    category: { type: "string", enum: ["exam", "quiz", "work", "other"] },
    minimum: MINIMUM_SCHEMA,
    recovery: RECOVERY_SCHEMA,
    expression: { type: "string" },
    description: { type: "string" },
    pick_best: { type: "boolean" },
    selected_branch: { type: "integer" },
    parent_cap: { type: "number" },
    children: { type: "array", items: { type: "object" } },
  },
  required: ["name"],
};

// MARK: - Public tool checkers

export function checkUpdateItem(
  subject: SubjectItem,
  args: Record<string, unknown>,
  sitting: "ordinary" | "extraordinary",
): CheckedEvaluationOp {
  const tree = sittingTree(subject, sitting);
  const match = findNodeInTree(tree, args.item, "item");
  const target = match.node;

  const hasWeight = args.weight !== undefined;
  const hasSiblingWeights = args.sibling_weights !== undefined;
  const rebalance = args.rebalance === true;
  const hasName = args.name !== undefined;
  const hasScaleMax = args.scale_max !== undefined;
  const hasMinimum = args.minimum !== undefined;
  const hasRecovery = args.recovery !== undefined;
  const hasCombination = args.combination !== undefined;
  const hasCategory = args.category !== undefined;
  const hasFinalExam = args.final_exam !== undefined;
  const hasAbsorbedBy = args.absorbed_by !== undefined;
  const hasExpression = args.expression !== undefined;

  if (
    !hasName &&
    !hasWeight &&
    !hasSiblingWeights &&
    !hasScaleMax &&
    !hasMinimum &&
    !hasRecovery &&
    !hasCombination &&
    !hasCategory &&
    !hasFinalExam &&
    !hasAbsorbedBy &&
    !hasExpression
  ) {
    throw new Error(
      "Give at least one field to update: name, weight, sibling_weights, scale_max, minimum, recovery, combination, category, final_exam, absorbed_by, or expression.",
    );
  }

  const updateSpec: Record<string, unknown> = {
    itemID: target.id ?? null,
    itemName: target.name,
  };
  const changesDesc: string[] = [];

  // Name
  let newName = target.name;
  if (hasName) {
    if (typeof args.name !== "string" || !args.name.trim()) {
      throw new Error("'name' must be a non-empty string.");
    }
    newName = args.name.trim().slice(0, MAX_NAME_LENGTH);
    if ((target.kind === "grade" || target.kind === "bonus") && fold(newName) !== fold(target.name)) {
      const existingLeaves = collectGradedOrLeafNames(tree, target);
      if (existingLeaves.has(fold(newName))) {
        throw new Error(`There is already an item named '${newName}' in ${subject.name}.`);
      }
    }
    updateSpec.name = newName;
    changesDesc.push(`renombrar a «${newName}»`);
  }

  // Scale max
  if (hasScaleMax) {
    if (target.kind !== "grade" && target.kind !== "bonus") {
      throw new Error(`'scale_max' only applies to grade or bonus items ('${target.name}' is a ${target.kind}).`);
    }
    if (typeof args.scale_max !== "number" || !Number.isFinite(args.scale_max) || args.scale_max <= 0) {
      throw new Error("'scale_max' must be a positive number.");
    }
    updateSpec.scaleMax = args.scale_max;
    changesDesc.push(`escala /${numberES(args.scale_max)}`);
  }

  // Category & final_exam
  if (hasCategory) {
    if (target.kind !== "grade") {
      throw new Error(`'category' only applies to grade items ('${target.name}' is a ${target.kind}).`);
    }
    const cat = parseCategory(args.category);
    updateSpec.category = cat;
    changesDesc.push(`tipo ${CATEGORY_ES[cat]}`);
  }
  if (hasFinalExam) {
    if (target.kind !== "grade") {
      throw new Error(`'final_exam' only applies to grade items ('${target.name}' is a ${target.kind}).`);
    }
    if (typeof args.final_exam !== "boolean") throw new Error("'final_exam' must be a boolean.");
    updateSpec.isFinalExam = args.final_exam;
    changesDesc.push(args.final_exam ? "marcar como examen final" : "desmarcar examen final");
  }

  // Combination (groups only)
  if (hasCombination) {
    if (target.kind !== "group") {
      throw new Error(`'combination' only applies to groups ('${target.name}' is a ${target.kind}).`);
    }
    const combo = parseCombination(args.combination);
    if (combo === "weightedAverage") {
      const children = target.children ?? [];
      const total = children.reduce((s, c) => s + (c.weight ?? 0), 0);
      if (!children.length || Math.abs(total - 1) > WEIGHT_TOLERANCE) {
        throw new Error(
          `Cannot switch '${target.name}' to weightedAverage because its children's weights add up to ${pct(total)}%. Use set_evaluation to set weights and combination together.`,
        );
      }
    }
    updateSpec.combination = combo;
    changesDesc.push(`combinación: ${combinationES(combo)}`);
  }

  // Expression (formulas only)
  if (hasExpression) {
    if (target.kind !== "formula") {
      throw new Error(`'expression' only applies to formula nodes ('${target.name}' is a ${target.kind}).`);
    }
    if (typeof args.expression !== "string" || !args.expression.trim()) {
      throw new Error("'expression' must be a non-empty formula string.");
    }
    const varNames = new Set((target.children ?? []).map((c) => c.variable).filter((v): v is string => !!v));
    validateFormulaExpression(args.expression.trim(), varNames, target.name);
    updateSpec.expression = args.expression.trim();
    changesDesc.push("actualizar fórmula");
  }

  // Minimum & recovery
  const siblingNodes = match.parent?.kind === "group" ? (match.parent.children ?? []) : [];
  if (hasMinimum && (target.kind === "bonus" || target.kind === "requirement")) {
    throw new Error(`'minimum' doesn't apply to a ${target.kind} ('${target.name}').`);
  }
  if (hasRecovery && !RECOVERABLE_KINDS.has(target.kind)) {
    throw new Error(`'recovery' only applies to grades, groups and formulas ('${target.name}' is a ${target.kind}).`);
  }
  if (hasMinimum) {
    if (args.minimum === null) {
      updateSpec.clearMinimum = true;
      changesDesc.push("quitar mínimo");
    } else {
      const parsed = parseMinimum(args.minimum, siblingNodes, target);
      if (parsed.target !== undefined && match.parent?.kind !== "group") {
        throw new Error(`'${target.name}' has no siblings to send its weight to: it isn't inside a group.`);
      }
      updateSpec.minimum = parsed;
      changesDesc.push(`mínimo ≥ ${numberES(parsed.threshold)}`);
    }
  }
  if (hasRecovery) {
    if (args.recovery === null) {
      updateSpec.clearRecovery = true;
      changesDesc.push("quitar regla de recuperación");
    } else {
      const parsed = parseRecovery(args.recovery);
      updateSpec.recovery = parsed;
      changesDesc.push(`recuperación: ${recoveryES(parsed)}`);
    }
  }

  // Absorbed by
  if (hasAbsorbedBy) {
    if (match.parent?.kind !== "group") {
      throw new Error(`'absorbed_by' only applies to items inside a group.`);
    }
    if (args.absorbed_by === null || args.absorbed_by === "") {
      updateSpec.clearAbsorbedBy = true;
      changesDesc.push("quitar absorción");
    } else if (typeof args.absorbed_by === "string") {
      const sibling = resolveSiblingRef(args.absorbed_by, siblingNodes, target);
      updateSpec.absorbedBy = sibling.id ?? sibling.name;
      changesDesc.push(`absorbido por ${sibling.name}`);
    } else {
      throw new Error("'absorbed_by' must be a sibling id/name or null.");
    }
  }

  // Weights & sibling weights
  let previewWeights: Array<{ id?: string; name: string; weight: number }> | undefined;
  if (hasWeight || hasSiblingWeights || rebalance) {
    if (match.parent?.kind !== "group") {
      throw new Error(`'${target.name}' is not inside a group, so it has no weight.`);
    }
    const parent = match.parent;
    const isWeighted = (parent.combination ?? "weightedAverage") === "weightedAverage";
    const resolved = resolveGroupWeightsForUpdate(
      parent,
      target,
      args.weight,
      args.sibling_weights,
      rebalance,
      isWeighted,
    );
    updateSpec.weight = resolved.targetWeight;
    if (Object.keys(resolved.siblingWeights).length > 0) {
      updateSpec.siblingWeights = resolved.siblingWeights;
    }
    previewWeights = resolved.allAfter;
    changesDesc.push(`peso ${pctES(resolved.targetWeight)}`);
  }

  const afterNode = buildUpdatedPreviewNode(target, updateSpec);
  const warnings: string[] = [];
  if (rebalance && match.parent?.kind === "group") {
    warnings.push(`Other items in '${match.parent.name}' were scaled proportionally so the group totals 100%.`);
  }

  const preservedGrades: PreservedGradeImpact[] = [];
  if (target.grade && fold(newName) !== fold(target.name)) {
    preservedGrades.push({
      id: target.id ?? target.name,
      from: target.name,
      to: newName,
      value: target.grade.value,
      outOf: target.grade.outOf,
    });
  }

  const beforePreview: Record<string, unknown> = { item: summarizeNodeForPreview(target) };
  const afterPreview: Record<string, unknown> = { item: afterNode };
  if (previewWeights && match.parent) {
    beforePreview.parentGroupWeights = (match.parent.children ?? []).map((c) => ({
      ...(c.id ? { id: c.id } : {}),
      name: c.name,
      weight: round4(c.weight ?? 0),
    }));
    afterPreview.parentGroupWeights = previewWeights.map((c) => ({
      ...(c.id ? { id: c.id } : {}),
      name: (target.id ? c.id === target.id : c.name === target.name) ? newName : c.name,
      weight: round4(c.weight),
    }));
  }

  return {
    args: {
      subjectID: subject.id,
      sitting,
      updateItem: updateSpec,
    },
    summary: `${subject.name}: editar ${target.name} (${changesDesc.join(", ")})`,
    preview: {
      before: beforePreview,
      after: afterPreview,
      preservedGrades,
      lostGrades: [],
      warnings,
    },
  };
}

export function checkAddItem(
  subject: SubjectItem,
  args: Record<string, unknown>,
  sitting: "ordinary" | "extraordinary",
): CheckedEvaluationOp {
  const tree = sittingTree(subject, sitting);
  const parentMatch = args.parent === undefined || args.parent === null || args.parent === ""
    ? { node: tree, parent: null as EvaluationNode | null }
    : findNodeInTree(tree, args.parent, "parent");
  const parent = parentMatch.node;
  if (parent.kind !== "group") {
    throw new Error(`'${parent.name}' is a ${parent.kind}, not a group. Items can only be added to a group.`);
  }

  const rawItem = args.item;
  if (!rawItem || typeof rawItem !== "object") {
    throw new Error("'item' must be an object describing the grade or group to add.");
  }

  const existingChildren = parent.children ?? [];
  const isWeighted = (parent.combination ?? "weightedAverage") === "weightedAverage";
  const rebalance = args.rebalance === true;

  // Normalize the new child node (without forcing top-level weight yet).
  const normalizedItem = normalizeEvaluationNode(rawItem as Record<string, unknown>, {
    siblingNodes: existingChildren,
    isRoot: false,
    depth: 1,
    counter: { count: 0 },
  });

  settleTree(normalizedItem, []);
  normalizedItem.id = randomItemID();

  // Check duplicate leaf names across the subject tree.
  const existingNames = collectGradedOrLeafNames(tree);
  for (const newLeaf of collectSpecLeafNames(normalizedItem)) {
    if (existingNames.has(fold(newLeaf))) {
      throw new Error(`There is already an item named '${newLeaf}' in ${subject.name}.`);
    }
  }

  // Compute and validate weights in parent group.
  const rawNewWeight = (rawItem as Record<string, unknown>).weight;
  const resolved = resolveGroupWeightsForAdd(
    parent,
    normalizedItem.name,
    rawNewWeight,
    args.sibling_weights,
    rebalance,
    isWeighted,
  );
  normalizedItem.weight = resolved.newItemWeight;

  const warnings: string[] = [];
  if (rebalance && isWeighted) {
    warnings.push(`Existing items in '${parent.name}' were rebalanced so the group totals 100%.`);
  }

  const addSpec: Record<string, unknown> = {
    // Without an id (the app hasn't made it up yet) it's found by name.
    parentID: parent.id ?? (parentMatch.parent ? "" : "root"),
    parentName: parent.name,
    item: normalizedItem,
    ...(Object.keys(resolved.siblingWeights).length > 0 ? { siblingWeights: resolved.siblingWeights } : {}),
  };

  return {
    args: {
      subjectID: subject.id,
      sitting,
      addItem: addSpec,
    },
    summary: `${subject.name}: añadir «${normalizedItem.name}» en ${parent.name}${isWeighted ? ` (${pctES(resolved.newItemWeight)})` : ""}`,
    preview: {
      before: {
        parentGroup: parent.name,
        children: existingChildren.map((c) => ({
          ...(c.id ? { id: c.id } : {}),
          name: c.name,
          kind: c.kind,
          ...(c.weight != null ? { weight: round4(c.weight) } : {}),
        })),
      },
      after: {
        parentGroup: parent.name,
        children: resolved.allAfter.map((c) => ({
          ...(c.id ? { id: c.id } : {}),
          name: c.name,
          kind: c.kind,
          ...(isWeighted || c.weight != null ? { weight: round4(c.weight) } : {}),
        })),
      },
      preservedGrades: [],
      lostGrades: [],
      warnings,
    },
  };
}

export function checkRemoveItem(
  subject: SubjectItem,
  args: Record<string, unknown>,
  sitting: "ordinary" | "extraordinary",
): CheckedEvaluationOp {
  const tree = sittingTree(subject, sitting);
  const match = findNodeInTree(tree, args.item, "item");
  const target = match.node;
  if (!match.parent || match.parent.kind !== "group") {
    throw new Error(`Cannot remove '${target.name}': it is the root or not a child of a group. Use set_evaluation to replace the whole tree.`);
  }
  const parent = match.parent;
  const remaining = (parent.children ?? []).filter((c) => c !== target);
  if (remaining.length === 0) {
    throw new Error(`Cannot remove the only item in '${parent.name}'. Use set_evaluation to replace the evaluation structure.`);
  }

  const isWeighted = (parent.combination ?? "weightedAverage") === "weightedAverage";
  const rebalance = args.rebalance === true;
  const resolved = resolveGroupWeightsForRemove(parent, target, remaining, args.sibling_weights, rebalance, isWeighted);

  const lostGrades = collectEnteredGrades(target).map(withoutKind);
  const warnings: string[] = [];
  if (lostGrades.length > 0) {
    warnings.push(`${lostGrades.length} entered grade(s) will be removed with '${target.name}'.`);
  }
  if (rebalance && isWeighted) {
    warnings.push(`Remaining items in '${parent.name}' were scaled proportionally to total 100%.`);
  }

  const removeSpec: Record<string, unknown> = {
    itemID: target.id ?? null,
    itemName: target.name,
    ...(Object.keys(resolved.siblingWeights).length > 0 ? { siblingWeights: resolved.siblingWeights } : {}),
  };

  return {
    args: {
      subjectID: subject.id,
      sitting,
      removeItem: removeSpec,
    },
    summary: `${subject.name}: quitar «${target.name}» de ${parent.name}`,
    preview: {
      before: {
        parentGroup: parent.name,
        children: (parent.children ?? []).map((c) => ({
          ...(c.id ? { id: c.id } : {}),
          name: c.name,
          ...(c.weight != null ? { weight: round4(c.weight) } : {}),
        })),
      },
      after: {
        parentGroup: parent.name,
        children: resolved.allAfter.map((c) => ({
          ...(c.id ? { id: c.id } : {}),
          name: c.name,
          ...(isWeighted ? { weight: round4(c.weight) } : {}),
        })),
      },
      preservedGrades: [],
      lostGrades,
      warnings,
    },
  };
}

export function checkSetEvaluation(
  subject: SubjectItem,
  args: Record<string, unknown>,
  sitting: "ordinary" | "extraordinary",
): CheckedEvaluationOp {
  const oldTree = sittingTree(subject, sitting);
  if (!args.evaluation || typeof args.evaluation !== "object") {
    throw new Error("'evaluation' must be an evaluation node object (group, grade, formula, alternatives...).");
  }

  const normalized = normalizeEvaluationNode(args.evaluation as Record<string, unknown>, {
    isRoot: true,
    depth: 0,
    counter: { count: 0 },
  });

  settleTree(normalized, nodeIDs(oldTree));

  // Match old entered grades against stable IDs retained in the new tree.
  const oldGrades = collectEnteredGrades(oldTree);
  const newNodesById = collectSpecNodesById(normalized);
  const oldIDs = new Set(nodeIDs(oldTree));
  const named = keptByName(oldTree, normalized);
  const newByName = new Map(
    specNodes(normalized).filter((n) => !n.id || !oldIDs.has(n.id.toLowerCase())).map((n) => [`${n.kind}/${n.name}`, n]),
  );
  const preservedGrades: PreservedGradeImpact[] = [];
  const lostGrades: GradeImpact[] = [];

  for (const g of oldGrades) {
    // Without its id, a grade stays with the item that has its name.
    const matched = (g.id ? newNodesById.get(g.id.toLowerCase()) : undefined) ?? (named.has(`${g.kind}/${g.name}`) ? newByName.get(`${g.kind}/${g.name}`) : undefined);
    if (matched && matched.kind === g.kind) {
      preservedGrades.push({
        id: g.id ?? g.name,
        from: g.name,
        to: matched.name,
        value: g.value,
        outOf: g.outOf,
      });
    } else {
      lostGrades.push(withoutKind(g));
    }
  }

  const warnings: string[] = [];
  if (lostGrades.length > 0) {
    warnings.push(
      `${lostGrades.length} entered grade(s) will be lost because their item id is not kept in the new tree. Keep each item's 'id' from get_subject to preserve its grade.`,
    );
  }

  const leafCount = collectSpecLeafNames(normalized).length;
  return {
    args: {
      subjectID: subject.id,
      sitting,
      evaluation: normalized,
    },
    summary: `${subject.name}: cambiar evaluación (${sitting === "extraordinary" ? "extraordinaria" : "ordinaria"}, ${leafCount} ${leafCount === 1 ? "nota" : "notas"})`,
    preview: {
      before: { evaluation: summarizeTreeForPreview(oldTree) },
      after: { evaluation: normalized },
      preservedGrades,
      lostGrades,
      warnings,
    },
  };
}

/** Validates and normalizes an evaluation tree for `add_subject`. */
export function normalizeEvaluationTreeForNewSubject(raw: unknown): EvaluationNodeSpec {
  if (!raw || typeof raw !== "object") {
    throw new Error("'evaluation' must be an object describing the subject's evaluation tree.");
  }
  const spec = normalizeEvaluationNode(raw as Record<string, unknown>, {
    isRoot: true,
    depth: 0,
    counter: { count: 0 },
  });
  settleTree(spec, []);
  return spec;
}

/**
 * Gives every item of a group the id it'll have in the app, so later changes can point at it before
 * the app has applied this one. Ids the AI made up go; the ones in `existing` stay.
 */
function settleTree(root: EvaluationNodeSpec, existing: string[]): void {
  // How many items can still take each id: schemes copied from one another can share some.
  const known = new Map<string, number>();
  for (const id of existing) known.set(id, (known.get(id) ?? 0) + 1);
  const walk = (node: EvaluationNodeSpec): void => {
    const id = node.id?.toLowerCase();
    if (id !== undefined && known.has(id)) {
      const left = known.get(id)!;
      if (left === 0) throw new Error(`Two items have the id '${node.id}'. Keep each id on one item, and leave it out of new ones.`);
      known.set(id, left - 1);
    }
    if (node.kind === "group") {
      const children = node.children ?? [];
      const renamed = new Map<string, string>();
      for (const child of children) {
        const keeps = child.id !== undefined && known.has(child.id.toLowerCase());
        // A path ("root/var:P") tells the app which grade to keep, but it can't be an item's id.
        if (keeps && (uuidOf(child.id) || child.kind === "grade" || child.kind === "bonus")) continue;
        const id = randomItemID();
        renamed.set(child.id ?? child.name, id);
        child.id = id;
      }
      for (const child of children) {
        if (child.absorbedBy) child.absorbedBy = renamed.get(child.absorbedBy) ?? child.absorbedBy;
        if (child.minimum?.target) child.minimum.target = renamed.get(child.minimum.target) ?? child.minimum.target;
      }
    } else {
      for (const child of node.children ?? []) {
        if (child.minimum?.target !== undefined) {
          throw new Error(`The minimum of '${child.name}' can't send its weight elsewhere: it isn't inside a group.`);
        }
        if (child.id !== undefined && !known.has(child.id.toLowerCase())) delete child.id;
      }
    }
    for (const child of node.children ?? []) walk(child);
  };
  if (root.id !== undefined && !known.has(root.id.toLowerCase())) delete root.id;
  walk(root);
}

/** Upper case, as the app writes them. */
function randomItemID(): string {
  return randomUUID().toUpperCase();
}

function nodeIDs(node: EvaluationNode): string[] {
  return [...(node.id ? [node.id.toLowerCase()] : []), ...(node.children ?? []).flatMap(nodeIDs)];
}

function specNodes(spec: EvaluationNodeSpec): EvaluationNodeSpec[] {
  return [spec, ...(spec.children ?? []).flatMap(specNodes)];
}

function withoutKind({ kind: _kind, ...grade }: GradeImpact & { kind: string }): GradeImpact {
  return grade;
}

// MARK: - Tree normalization & validation

function normalizeEvaluationNode(
  raw: Record<string, unknown>,
  ctx: { isRoot: boolean; siblingNodes?: EvaluationNode[]; depth: number; counter: { count: number } },
): EvaluationNodeSpec {
  if (ctx.depth > MAX_TREE_DEPTH) {
    throw new Error(`Evaluation tree exceeds maximum nesting depth (${MAX_TREE_DEPTH}).`);
  }
  ctx.counter.count += 1;
  if (ctx.counter.count > MAX_TREE_NODES) {
    throw new Error(`Evaluation tree exceeds maximum node count (${MAX_TREE_NODES}).`);
  }

  const name = typeof raw.name === "string" ? raw.name.trim().slice(0, MAX_NAME_LENGTH) : "";
  if (!name) throw new Error("Every evaluation item needs a non-empty 'name'.");

  const inferredKind = raw.kind ?? (raw.expression !== undefined ? "formula" : Array.isArray(raw.children) ? "group" : "grade");
  if (
    inferredKind !== "grade" &&
    inferredKind !== "group" &&
    inferredKind !== "formula" &&
    inferredKind !== "alternatives" &&
    inferredKind !== "bonus" &&
    inferredKind !== "requirement"
  ) {
    throw new Error(`Unknown evaluation node kind '${String(inferredKind)}' on '${name}'.`);
  }

  const spec: EvaluationNodeSpec = { kind: inferredKind, name };
  if (typeof raw.id === "string" && raw.id.trim()) spec.id = raw.id.trim();
  if (typeof raw.variable === "string" && raw.variable.trim()) spec.variable = raw.variable.trim();
  if (typeof raw.description === "string") spec.description = raw.description;

  const rawAbsorbed = raw.absorbed_by !== undefined ? raw.absorbed_by : raw.absorbedBy;
  if (typeof rawAbsorbed === "string" && rawAbsorbed.trim()) {
    spec.absorbedBy = rawAbsorbed.trim();
  }

  if (raw.recovery !== undefined && raw.recovery !== null) {
    if (!RECOVERABLE_KINDS.has(inferredKind)) throw new Error(`'recovery' doesn't apply to a ${inferredKind} ('${name}').`);
    spec.recovery = parseRecovery(raw.recovery);
  }
  if (raw.minimum !== undefined && raw.minimum !== null) {
    if (inferredKind === "bonus" || inferredKind === "requirement") {
      throw new Error(`'minimum' doesn't apply to a ${inferredKind} ('${name}').`);
    }
    spec.minimum = parseMinimum(raw.minimum, ctx.siblingNodes);
  }

  switch (inferredKind) {
    case "grade": {
      const rawScale = raw.scale_max !== undefined ? raw.scale_max : raw.scaleMax;
      if (rawScale !== undefined && rawScale !== null) {
        if (typeof rawScale !== "number" || !Number.isFinite(rawScale) || rawScale <= 0) {
          throw new Error(`'${name}' needs a positive scale_max.`);
        }
        spec.scaleMax = rawScale;
      }
      const rawFinal = raw.final_exam !== undefined ? raw.final_exam : raw.isFinalExam;
      if (rawFinal === true) spec.isFinalExam = true;
      if (raw.category !== undefined && raw.category !== null) {
        spec.category = parseCategory(raw.category);
      }
      break;
    }

    case "group": {
      const combination = raw.combination === undefined || raw.combination === null
        ? "weightedAverage"
        : parseCombination(raw.combination);
      spec.combination = combination;

      if (!Array.isArray(raw.children) || raw.children.length === 0) {
        throw new Error(`Group '${name}' must have at least one child.`);
      }

      const rawChildren = raw.children as Array<Record<string, unknown>>;
      const children: EvaluationNodeSpec[] = [];
      for (const childRaw of rawChildren) {
        if (!childRaw || typeof childRaw !== "object") {
          throw new Error(`Every child of group '${name}' must be an object.`);
        }
        children.push(
          normalizeEvaluationNode(childRaw, {
            isRoot: false,
            depth: ctx.depth + 1,
            counter: ctx.counter,
          }),
        );
      }

      // Normalize weights in weightedAverage groups (supports both % and fractions) and validate sum = 100% ± 0.5%.
      if (combination === "weightedAverage") {
        const rawWeights = rawChildren.map((c, idx) => {
          const w = c.weight;
          if (typeof w !== "number" || !Number.isFinite(w) || w < 0) {
            throw new Error(`Child '${children[idx].name}' in weighted group '${name}' needs a numeric weight >= 0.`);
          }
          return w;
        });
        const total = rawWeights.reduce((a, b) => a + b, 0);
        const scale = total > 1.5 ? 100 : 1;
        if (Math.abs(total - scale) > WEIGHT_TOLERANCE * scale) {
          throw new Error(
            `Weights in '${name}' add up to ${round4(total)}, not ${scale === 100 ? "100%" : "1 (100%)"}.`,
          );
        }
        for (let i = 0; i < children.length; i++) {
          children[i].weight = round6(rawWeights[i] / scale);
        }
      } else if (combination !== "undecided") {
        // In a sum, 1 is the whole ten points: anything well over that was meant as a percentage.
        const scale = rawChildren.some((c) => typeof c.weight === "number" && c.weight > 1.5) ? 100 : 1;
        for (let i = 0; i < children.length; i++) {
          const w = rawChildren[i].weight;
          if (w !== undefined && w !== null) {
            if (typeof w !== "number" || !Number.isFinite(w) || w < 0) {
              throw new Error(`Weight of '${children[i].name}' in '${name}' must be >= 0.`);
            }
            children[i].weight = round6(w / scale);
          }
        }
      }

      // Validate sibling references (`absorbedBy` and minimum `weight_goes_to`/`everything_goes_to`).
      for (const child of children) {
        const siblings = children.filter((c) => c !== child);
        if (child.absorbedBy) {
          const found = findSpecSibling(child.absorbedBy, siblings);
          if (!found) {
            throw new Error(`absorbed_by '${child.absorbedBy}' on '${child.name}' does not match any sibling in '${name}'.`);
          }
          child.absorbedBy = found.id ?? found.name;
        }
        if (
          child.minimum &&
          (child.minimum.consequence === "weight_goes_to" || child.minimum.consequence === "everything_goes_to")
        ) {
          const found = child.minimum.target ? findSpecSibling(child.minimum.target, siblings) : undefined;
          if (!found) {
            throw new Error(
              `Minimum target '${child.minimum.target ?? ""}' on '${child.name}' does not match any sibling in '${name}'.`,
            );
          }
          child.minimum.target = found.id ?? found.name;
        }
      }

      spec.children = children;
      break;
    }

    case "formula": {
      if (typeof raw.expression !== "string" || !raw.expression.trim()) {
        throw new Error(`Formula '${name}' requires a non-empty 'expression'.`);
      }
      if (!Array.isArray(raw.children) || raw.children.length === 0) {
        throw new Error(`Formula '${name}' requires variables in 'children'.`);
      }
      const children: EvaluationNodeSpec[] = [];
      const vars = new Set<string>();
      for (const childRaw of raw.children as Array<Record<string, unknown>>) {
        if (!childRaw || typeof childRaw !== "object") {
          throw new Error(`Every variable in formula '${name}' must be an object.`);
        }
        const child = normalizeEvaluationNode(childRaw, {
          isRoot: false,
          depth: ctx.depth + 1,
          counter: ctx.counter,
        });
        if (!child.variable) {
          throw new Error(`Child '${child.name}' in formula '${name}' needs a 'variable' symbol (e.g. 'P', 'F').`);
        }
        if (vars.has(child.variable)) {
          throw new Error(`Duplicate variable '${child.variable}' in formula '${name}'.`);
        }
        vars.add(child.variable);
        children.push(child);
      }
      validateFormulaExpression(raw.expression.trim(), vars, name);
      spec.expression = raw.expression.trim();
      spec.children = children;
      break;
    }

    case "alternatives": {
      if (!Array.isArray(raw.children) || raw.children.length < 2) {
        throw new Error(`Alternatives '${name}' requires at least 2 branches in 'children'.`);
      }
      spec.children = (raw.children as Array<Record<string, unknown>>).map((b) => {
        if (!b || typeof b !== "object") throw new Error(`Every branch of alternatives '${name}' must be an object.`);
        return normalizeEvaluationNode(b, {
          isRoot: false,
          depth: ctx.depth + 1,
          counter: ctx.counter,
        });
      });
      const pickBest = raw.pick_best !== undefined ? raw.pick_best : raw.pickBest;
      if (typeof pickBest === "boolean") spec.pickBest = pickBest;
      const sel = raw.selected_branch !== undefined ? raw.selected_branch : raw.selectedBranch;
      if (sel !== undefined && sel !== null) {
        if (typeof sel !== "number" || !Number.isInteger(sel) || sel < 0 || sel >= spec.children.length) {
          throw new Error(
            `Alternatives '${name}': selected_branch must be an integer between 0 and ${spec.children.length - 1}.`,
          );
        }
        spec.selectedBranch = sel;
      }
      break;
    }

    case "bonus": {
      const rawScale = raw.scale_max !== undefined ? raw.scale_max : raw.scaleMax;
      if (rawScale !== undefined && rawScale !== null) {
        if (typeof rawScale !== "number" || !Number.isFinite(rawScale) || rawScale <= 0) {
          throw new Error(`Bonus '${name}' needs a positive scale_max.`);
        }
        spec.scaleMax = rawScale;
      }
      const rawCap = raw.parent_cap !== undefined ? raw.parent_cap : raw.parentCap;
      if (rawCap !== undefined && rawCap !== null) {
        if (typeof rawCap !== "number" || !Number.isFinite(rawCap) || rawCap < 0) {
          throw new Error(`Bonus '${name}' needs parent_cap >= 0.`);
        }
        spec.parentCap = rawCap;
      }
      break;
    }

    case "requirement": {
      spec.description = typeof raw.description === "string" ? raw.description : "";
      break;
    }
  }

  if (ctx.isRoot) {
    if (spec.minimum?.target !== undefined) {
      throw new Error(`The minimum of '${name}' can't send its weight elsewhere: it's the whole evaluation.`);
    }
    validateUniqueLeafNames(spec);
  }
  return spec;
}

// MARK: - Weight resolution helpers

function resolveGroupWeightsForUpdate(
  parent: EvaluationNode,
  target: EvaluationNode,
  rawNewWeight: unknown,
  rawSiblingWeights: unknown,
  rebalance: boolean,
  isWeighted: boolean,
): {
  targetWeight: number;
  siblingWeights: Record<string, number>;
  allAfter: Array<{ id?: string; name: string; weight: number }>;
} {
  const children = parent.children ?? [];
  const others = children.filter((c) => c !== target);

  // Parse explicit sibling_weights map if given.
  const explicitSiblings = parseSiblingWeightsMap(rawSiblingWeights, others);

  let targetWeight: number;
  if (rawNewWeight !== undefined) {
    if (typeof rawNewWeight !== "number" || !Number.isFinite(rawNewWeight) || rawNewWeight < 0) {
      throw new Error("'weight' must be a number >= 0.");
    }
    targetWeight = rawNewWeight;
  } else {
    targetWeight = target.weight ?? 0;
  }

  // Decide percentage vs fraction scaling.
  const allSpecified = [
    ...(rawNewWeight !== undefined ? [targetWeight] : []),
    ...Array.from(explicitSiblings.values()),
  ];
  const looksLikePercent = allSpecified.some((w) => w > 1.005);
  if (isWeighted) refuseAmbiguousOne(rawNewWeight, allSpecified, others.length);
  const scale = looksLikePercent ? 100 : 1;
  if (rawNewWeight !== undefined) targetWeight = targetWeight / scale;
  for (const [key, val] of explicitSiblings.entries()) {
    explicitSiblings.set(key, val / scale);
  }

  const weightsByNode = new Map<EvaluationNode, number>();
  weightsByNode.set(target, targetWeight);
  for (const sib of others) {
    const k = sib.id ?? sib.name;
    weightsByNode.set(sib, explicitSiblings.has(k) ? explicitSiblings.get(k)! : (sib.weight ?? 0));
  }

  if (isWeighted && rebalance) fillWeights(others, targetWeight, explicitSiblings, weightsByNode);

  if (isWeighted) {
    const total = Array.from(weightsByNode.values()).reduce((a, b) => a + b, 0);
    if (Math.abs(total - 1) > WEIGHT_TOLERANCE) {
      throw new Error(
        `Weights in '${parent.name}' would add up to ${pct(total)}% instead of 100%. Pass 'sibling_weights' (or 'rebalance: true') so the group adds up to 100%.`,
      );
    }
  }

  const siblingWeightsOut: Record<string, number> = {};
  for (const sib of others) {
    const k = sib.id ?? sib.name;
    if (explicitSiblings.has(k)) {
      siblingWeightsOut[k] = round6(weightsByNode.get(sib)!);
    }
  }

  return {
    targetWeight: round6(targetWeight),
    siblingWeights: siblingWeightsOut,
    allAfter: children.map((c) => ({
      ...(c.id ? { id: c.id } : {}),
      name: c.name,
      weight: round6(weightsByNode.get(c)!),
    })),
  };
}

function resolveGroupWeightsForAdd(
  parent: EvaluationNode,
  newItemName: string,
  rawNewWeight: unknown,
  rawSiblingWeights: unknown,
  rebalance: boolean,
  isWeighted: boolean,
): {
  newItemWeight: number;
  siblingWeights: Record<string, number>;
  allAfter: Array<{ id?: string; name: string; kind: string; weight: number }>;
} {
  const existing = parent.children ?? [];
  const explicitSiblings = parseSiblingWeightsMap(rawSiblingWeights, existing);

  let newWeight: number | undefined;
  if (rawNewWeight !== undefined && rawNewWeight !== null) {
    if (typeof rawNewWeight !== "number" || !Number.isFinite(rawNewWeight) || rawNewWeight < 0) {
      throw new Error(`Weight of '${newItemName}' must be >= 0.`);
    }
    newWeight = rawNewWeight;
  }

  const specifiedValues = [
    ...(newWeight !== undefined ? [newWeight] : []),
    ...Array.from(explicitSiblings.values()),
  ];
  const scale = specifiedValues.some((w) => w > 1.005) ? 100 : 1;
  if (isWeighted) refuseAmbiguousOne(rawNewWeight, specifiedValues, existing.length);
  if (newWeight !== undefined) newWeight = newWeight / scale;
  for (const [k, v] of explicitSiblings.entries()) explicitSiblings.set(k, v / scale);

  const weightsByNode = new Map<EvaluationNode, number>();
  for (const sib of existing) {
    const k = sib.id ?? sib.name;
    weightsByNode.set(sib, explicitSiblings.has(k) ? explicitSiblings.get(k)! : (sib.weight ?? 0));
  }

  if (isWeighted) {
    if (rebalance) {
      // With no weight given it takes an equal share, and the rest keep theirs among themselves.
      newWeight ??= round6(1 / (existing.length + 1));
      fillWeights(existing, newWeight, explicitSiblings, weightsByNode);
    } else if (newWeight === undefined) {
      throw new Error(`Adding '${newItemName}' to weighted group '${parent.name}' requires 'item.weight' (or 'rebalance: true').`);
    }

    const total = newWeight + Array.from(weightsByNode.values()).reduce((a, b) => a + b, 0);
    if (Math.abs(total - 1) > WEIGHT_TOLERANCE) {
      throw new Error(
        `Weights in '${parent.name}' would add up to ${pct(total)}% instead of 100%. Pass 'sibling_weights' or 'rebalance: true'.`,
      );
    }
  } else {
    newWeight = newWeight ?? (parent.combination === "undecided" ? 0 : 1);
  }

  const siblingWeightsOut: Record<string, number> = {};
  for (const sib of existing) {
    const k = sib.id ?? sib.name;
    if (explicitSiblings.has(k)) siblingWeightsOut[k] = round6(weightsByNode.get(sib)!);
  }

  return {
    newItemWeight: round6(newWeight),
    siblingWeights: siblingWeightsOut,
    allAfter: [
      ...existing.map((c) => ({
        ...(c.id ? { id: c.id } : {}),
        name: c.name,
        kind: c.kind,
        weight: round6(weightsByNode.get(c)!),
      })),
      { name: newItemName, kind: "new", weight: round6(newWeight) },
    ],
  };
}

function resolveGroupWeightsForRemove(
  parent: EvaluationNode,
  _target: EvaluationNode,
  remaining: EvaluationNode[],
  rawSiblingWeights: unknown,
  rebalance: boolean,
  isWeighted: boolean,
): {
  siblingWeights: Record<string, number>;
  allAfter: Array<{ id?: string; name: string; weight: number }>;
} {
  const explicitSiblings = parseSiblingWeightsMap(rawSiblingWeights, remaining);
  const scale = Array.from(explicitSiblings.values()).some((w) => w > 1.005) ? 100 : 1;
  for (const [k, v] of explicitSiblings.entries()) explicitSiblings.set(k, v / scale);

  const weightsByNode = new Map<EvaluationNode, number>();
  for (const sib of remaining) {
    const k = sib.id ?? sib.name;
    weightsByNode.set(sib, explicitSiblings.has(k) ? explicitSiblings.get(k)! : (sib.weight ?? 0));
  }

  if (isWeighted && rebalance) fillWeights(remaining, 0, explicitSiblings, weightsByNode);

  if (isWeighted) {
    const total = Array.from(weightsByNode.values()).reduce((a, b) => a + b, 0);
    if (Math.abs(total - 1) > WEIGHT_TOLERANCE) {
      throw new Error(
        `Remaining weights in '${parent.name}' would add up to ${pct(total)}% instead of 100%. Pass 'sibling_weights' or 'rebalance: true'.`,
      );
    }
  }

  const siblingWeightsOut: Record<string, number> = {};
  for (const sib of remaining) {
    const k = sib.id ?? sib.name;
    if (explicitSiblings.has(k)) siblingWeightsOut[k] = round6(weightsByNode.get(sib)!);
  }

  return {
    siblingWeights: siblingWeightsOut,
    allAfter: remaining.map((c) => ({
      ...(c.id ? { id: c.id } : {}),
      name: c.name,
      weight: round6(weightsByNode.get(c)!),
    })),
  };
}

/** Shares what's left of the 100% among the siblings with no weight given, as they had it. */
function fillWeights(
  siblings: EvaluationNode[],
  taken: number,
  explicit: Map<string, number>,
  weights: Map<EvaluationNode, number>,
): void {
  const free = siblings.filter((s) => !explicit.has(s.id ?? s.name));
  const used = taken + Array.from(explicit.values()).reduce((a, b) => a + b, 0);
  if (used > 1 + WEIGHT_TOLERANCE) throw new Error(`The weights given add up to ${pct(used)}%, more than 100%.`);
  const left = Math.max(0, 1 - used);
  const current = free.reduce((sum, s) => sum + (s.weight ?? 0), 0);
  for (const sibling of free) {
    const next = round6(current > 0 ? left * ((sibling.weight ?? 0) / current) : left / free.length);
    weights.set(sibling, next);
    explicit.set(sibling.id ?? sibling.name, next);
  }
}

/** A lone 1 can be 1% or the whole 100%, and taking it wrong would empty the other items. */
function refuseAmbiguousOne(raw: unknown, specified: number[], siblingCount: number): void {
  if (raw === 1 && siblingCount > 0 && !specified.some((w) => w > 1.005)) {
    throw new Error("A 'weight' of 1 can mean 1% or 100%. Pass 0.01 for 1%, or 100 for 100%.");
  }
}

function parseSiblingWeightsMap(raw: unknown, siblings: EvaluationNode[]): Map<string, number> {
  const out = new Map<string, number>();
  if (raw === undefined || raw === null) return out;
  if (typeof raw !== "object" || Array.isArray(raw)) {
    throw new Error("'sibling_weights' must be an object mapping sibling id or name to weight.");
  }
  for (const [ref, val] of Object.entries(raw as Record<string, unknown>)) {
    if (typeof val !== "number" || !Number.isFinite(val) || val < 0) {
      throw new Error(`Weight for sibling '${ref}' must be a number >= 0.`);
    }
    const sib = resolveSiblingRef(ref, siblings);
    out.set(sib.id ?? sib.name, val);
  }
  return out;
}

// MARK: - Parsing rules (combination, category, minimum, recovery, formula)

function parseCombination(raw: unknown): string {
  if (typeof raw !== "string" || !raw.trim()) {
    throw new Error("'combination' must be a string: weightedAverage, sum, max, min, bestOf(N), or undecided.");
  }
  const s = raw.trim();
  const lower = s.toLowerCase();
  if (lower === "weightedaverage" || lower === "weighted_average") return "weightedAverage";
  if (lower === "sum" || lower === "max" || lower === "min" || lower === "undecided") return lower;
  const bestMatch = /^best_?of\((\d+)\)$/i.exec(s);
  if (bestMatch) {
    const n = Number(bestMatch[1]);
    if (n >= 1) return `bestOf(${n})`;
  }
  throw new Error(`Unknown combination '${s}'. Use weightedAverage, sum, max, min, bestOf(N), or undecided.`);
}

function parseCategory(raw: unknown): "exam" | "quiz" | "work" | "other" {
  if (raw === "exam" || raw === "quiz" || raw === "work" || raw === "other") return raw;
  throw new Error(`'category' must be one of: exam, quiz, work, other.`);
}

function parseMinimum(
  raw: unknown,
  siblings?: EvaluationNode[],
  self?: EvaluationNode,
): MinimumSpec {
  if (typeof raw === "string") {
    return parseSpanishMinimumString(raw, siblings, self);
  }
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    throw new Error("'minimum' must be an object { threshold, consequence?, cap?, target? } or null.");
  }
  const obj = raw as Record<string, unknown>;
  if (typeof obj.threshold !== "number" || !Number.isFinite(obj.threshold) || obj.threshold < 0) {
    throw new Error("'minimum.threshold' must be a number >= 0.");
  }
  const rawCons = typeof obj.consequence === "string" ? obj.consequence.trim().toLowerCase() : "fails";
  const consequenceMap: Record<string, MinimumSpec["consequence"]> = {
    fails: "fails",
    cap_at: "cap_at",
    capat: "cap_at",
    does_not_average: "does_not_average",
    doesnotaverage: "does_not_average",
    voids: "voids",
    sends_to_extraordinary: "sends_to_extraordinary",
    sendstoextraordinary: "sends_to_extraordinary",
    weight_goes_to: "weight_goes_to",
    weightgoesto: "weight_goes_to",
    everything_goes_to: "everything_goes_to",
    everythinggoesto: "everything_goes_to",
  };
  const consequence = consequenceMap[rawCons];
  if (!consequence) {
    throw new Error(`Unknown minimum consequence '${String(obj.consequence)}'.`);
  }
  const spec: MinimumSpec = { threshold: obj.threshold, consequence };
  if (consequence === "cap_at") {
    if (typeof obj.cap !== "number" || !Number.isFinite(obj.cap) || obj.cap < 0) {
      throw new Error("minimum with consequence 'cap_at' requires numeric 'cap' >= 0.");
    }
    spec.cap = obj.cap;
  }
  if (consequence === "weight_goes_to" || consequence === "everything_goes_to") {
    if (typeof obj.target !== "string" || !obj.target.trim()) {
      throw new Error(`minimum with consequence '${consequence}' requires 'target' (sibling id or name).`);
    }
    if (siblings && siblings.length > 0) {
      const resolved = resolveSiblingRef(obj.target, siblings, self);
      spec.target = resolved.id ?? resolved.name;
    } else {
      spec.target = obj.target.trim();
    }
  }
  return spec;
}

function parseSpanishMinimumString(
  raw: string,
  siblings?: EvaluationNode[],
  self?: EvaluationNode,
): MinimumSpec {
  const numMatch = /(\d+(?:[.,]\d+)?)/.exec(raw);
  if (!numMatch) throw new Error(`Could not parse minimum '${raw}'. Pass an object { threshold, consequence }.`);
  const threshold = Number(numMatch[1].replace(",", "."));
  const f = fold(raw);
  if (f.includes("no hace media")) return { threshold, consequence: "does_not_average" };
  if (f.includes("cuenta 0")) return { threshold, consequence: "voids" };
  if (f.includes("extraordinaria")) return { threshold, consequence: "sends_to_extraordinary" };
  if (f.includes("limita la nota final a")) {
    const capMatch = /limita la nota final a\s+(\d+(?:[.,]\d+)?)/i.exec(raw);
    const cap = capMatch ? Number(capMatch[1].replace(",", ".")) : 4.5;
    return { threshold, consequence: "cap_at", cap };
  }
  const weightTo = /su peso pasa a\s+(.+?)\)?$/i.exec(raw);
  if (weightTo) {
    const ref = weightTo[1].trim();
    const target = siblings?.length ? (resolveSiblingRef(ref, siblings, self).id ?? ref) : ref;
    return { threshold, consequence: "weight_goes_to", target };
  }
  const allTo = /toda la nota depende de\s+(.+?)\)?$/i.exec(raw);
  if (allTo) {
    const ref = allTo[1].trim();
    const target = siblings?.length ? (resolveSiblingRef(ref, siblings, self).id ?? ref) : ref;
    return { threshold, consequence: "everything_goes_to", target };
  }
  return { threshold, consequence: "fails" };
}

function parseRecovery(raw: unknown): RecoverySpec {
  if (typeof raw === "string") {
    const trimmed = raw.trim();
    const lower = trimmed.toLowerCase();
    const exact: Record<string, RecoverySpec["rule"]> = {
      recoverable_in_extraordinary: "recoverable_in_extraordinary",
      not_recoverable: "not_recoverable",
      partially_recoverable_in_final: "partially_recoverable_in_final",
      saved_for_extraordinary: "saved_for_extraordinary",
      saved_for_next_year: "saved_for_next_year",
    };
    if (exact[lower]) return { rule: exact[lower] };
    const savedAt = /^saved_if_at_least[:\s(]+(\d+(?:[.,]\d+)?)\)?$/i.exec(lower);
    if (savedAt) {
      return { rule: "saved_if_at_least", threshold: Number(savedAt[1].replace(",", ".")) };
    }
    // Accept Spanish strings from get_subject for seamless round-trips.
    const f = fold(trimmed);
    if (f.includes("no recuperable")) return { rule: "not_recoverable" };
    if (f.includes("parcialmente recuperable")) return { rule: "partially_recoverable_in_final" };
    if (f.includes("curso siguiente")) return { rule: "saved_for_next_year" };
    if (f.includes("si alcanza")) {
      const m = /(\d+(?:[.,]\d+)?)/.exec(trimmed);
      if (m) return { rule: "saved_if_at_least", threshold: Number(m[1].replace(",", ".")) };
    }
    if (f.includes("se guarda para extraordinaria")) return { rule: "saved_for_extraordinary" };
    if (f.includes("recuperable en extraordinaria")) return { rule: "recoverable_in_extraordinary" };
    throw new Error(`Unknown recovery rule '${raw}'.`);
  }
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    throw new Error("'recovery' must be a rule string, { rule, threshold? }, or null.");
  }
  const obj = raw as Record<string, unknown>;
  if (typeof obj.rule !== "string") throw new Error("'recovery.rule' is required.");
  const rule = obj.rule.trim().toLowerCase();
  if (rule === "saved_if_at_least") {
    if (typeof obj.threshold !== "number" || !Number.isFinite(obj.threshold) || obj.threshold < 0) {
      throw new Error("recovery 'saved_if_at_least' requires numeric 'threshold' >= 0.");
    }
    return { rule: "saved_if_at_least", threshold: obj.threshold };
  }
  return parseRecovery(rule);
}

const MAX_FORMULA_DEPTH = 40;
const MAX_FORMULA_OPS = 60;
const LETTER_RE = /\p{L}/u;
const IDENT_CHAR_RE = /[\p{L}\p{N}_]/u;

/**
 * Full syntax & semantic validator mirroring `Sources/Engine/FormulaText.swift`.
 * Supports `+ - − * / · × ÷`, decimal `.` or `,`, `min(a; b)` / `max(a; b)`,
 * and `si(a >= b; then; else)` (also `<=`, `≥`, `≤`).
 */
export function validateFormulaExpression(expr: string, variables: Set<string>, nodeName: string): void {
  const chars = Array.from(expr);
  let i = 0;
  let depth = 0;
  let ops = 0;

  const peek = (): string | undefined => (i < chars.length ? chars[i] : undefined);
  const skipSpaces = () => {
    while (i < chars.length && /\s/.test(chars[i])) i++;
  };
  const countOp = () => {
    ops++;
    if (ops > MAX_FORMULA_OPS) {
      throw new Error(`Formula in '${nodeName}' is too long (max ${MAX_FORMULA_OPS} operations).`);
    }
  };
  const unexpected = (c: string): Error => {
    if (c === ",") {
      return new Error(
        `Invalid formula in '${nodeName}': separate function arguments with ';' (comma is for decimals), e.g. min(a; b).`,
      );
    }
    if (c === ")") return new Error(`Invalid formula in '${nodeName}': unmatched ')'.`);
    if (c === ">" || c === "<") {
      return new Error(`Invalid formula in '${nodeName}': use '>=' or '<=' for comparisons inside si(...).`);
    }
    return new Error(`Invalid formula in '${nodeName}': unexpected '${c}'.`);
  };
  const matchToken = (token: string): boolean => {
    const t = Array.from(token);
    if (i + t.length > chars.length) return false;
    for (let k = 0; k < t.length; k++) {
      if (chars[i + k] !== t[k]) return false;
    }
    i += t.length;
    return true;
  };

  function parseExpression(): void {
    parseTerm();
    while (true) {
      skipSpaces();
      const c = peek();
      if (c === "+" || c === "-" || c === "−") {
        i++;
        countOp();
        parseTerm();
      } else {
        return;
      }
    }
  }

  function parseTerm(): void {
    parseUnary();
    while (true) {
      skipSpaces();
      const c = peek();
      if (c === "*" || c === "/" || c === "·" || c === "×" || c === "÷") {
        i++;
        countOp();
        parseUnary();
      } else {
        return;
      }
    }
  }

  function parseUnary(): void {
    skipSpaces();
    const c = peek();
    if (c === "-" || c === "−") {
      i++;
      depth++;
      if (depth > MAX_FORMULA_DEPTH) {
        throw new Error(`Invalid formula in '${nodeName}': too many nested unary signs.`);
      }
      countOp();
      parseUnary();
      depth--;
      return;
    }
    parsePrimary();
  }

  function parsePrimary(): void {
    depth++;
    if (depth > MAX_FORMULA_DEPTH) {
      throw new Error(`Invalid formula in '${nodeName}': too many nested parentheses.`);
    }
    skipSpaces();
    const c = peek();
    if (c === undefined) {
      throw new Error(`Invalid formula in '${nodeName}': unexpected end of expression.`);
    }
    if (c === "(") {
      i++;
      parseExpression();
      skipSpaces();
      if (peek() !== ")") {
        throw new Error(`Invalid formula in '${nodeName}': unclosed '('.`);
      }
      i++;
      depth--;
      return;
    }
    if ((c >= "0" && c <= "9") || c === "." || c === ",") {
      parseNumber();
      depth--;
      return;
    }
    if (LETTER_RE.test(c) || c === "_") {
      parseName();
      depth--;
      return;
    }
    throw unexpected(c);
  }

  function parseNumber(): void {
    let text = "";
    let sawSep = false;
    while (i < chars.length) {
      const c = chars[i];
      if (c >= "0" && c <= "9") {
        text += c;
      } else if ((c === "." || c === ",") && !sawSep) {
        sawSep = true;
        text += ".";
      } else {
        break;
      }
      i++;
    }
    if (!text || text === "." || Number.isNaN(Number(text))) {
      throw new Error(`Invalid number '${text}' in formula '${nodeName}'.`);
    }
  }

  function parseArguments(): number {
    let count = 0;
    skipSpaces();
    if (peek() === ")") {
      i++;
      return 0;
    }
    while (true) {
      parseExpression();
      count++;
      skipSpaces();
      const c = peek();
      if (c === ";") {
        i++;
      } else if (c === ")") {
        i++;
        return count;
      } else if (c !== undefined) {
        throw unexpected(c);
      } else {
        throw new Error(`Invalid formula in '${nodeName}': unclosed '('.`);
      }
    }
  }

  function parseName(): void {
    let name = "";
    while (i < chars.length && IDENT_CHAR_RE.test(chars[i])) {
      name += chars[i];
      i++;
    }
    skipSpaces();
    if (peek() === "(") {
      i++;
      countOp();
      const lower = name.toLowerCase();
      if (lower === "min" || lower === "mín" || lower === "max" || lower === "máx") {
        const argCount = parseArguments();
        if (argCount !== 2) {
          throw new Error(`Function '${name}' in formula '${nodeName}' requires 2 arguments separated by ';'.`);
        }
        return;
      }
      if (lower === "si" || lower === "if") {
        parseExpression();
        skipSpaces();
        if (!matchToken(">=") && !matchToken("≥") && !matchToken("<=") && !matchToken("≤")) {
          throw new Error(
            `Function '${name}' in formula '${nodeName}' must start with a comparison using '>=' or '<=', e.g. si(E >= 4; then; else).`,
          );
        }
        parseExpression();
        skipSpaces();
        if (peek() !== ";") {
          throw new Error(`Function '${name}' in formula '${nodeName}' requires 3 parts separated by ';'.`);
        }
        i++;
        const restCount = parseArguments();
        if (restCount !== 2) {
          throw new Error(`Function '${name}' in formula '${nodeName}' requires 3 parts separated by ';'.`);
        }
        return;
      }
      throw new Error(`Unknown function '${name}' in formula '${nodeName}'. Allowed: min, max, si.`);
    }
    if (!variables.has(name)) {
      throw new Error(
        `Unknown variable '${name}' in formula '${nodeName}'. Declared variables: ${Array.from(variables).join(", ")}.`,
      );
    }
  }

  parseExpression();
  skipSpaces();
  const leftover = peek();
  if (leftover !== undefined) {
    throw unexpected(leftover);
  }
}

// MARK: - Tree lookup & inspection helpers

function sittingTree(subject: SubjectItem, sitting: "ordinary" | "extraordinary"): EvaluationNode {
  const tree = sitting === "extraordinary" ? subject.extraordinary?.evaluation : subject.ordinary.evaluation;
  if (!tree) throw new Error(`${subject.name} has no extraordinary sitting.`);
  return tree;
}

export function findNodeInTree(
  root: EvaluationNode,
  query: unknown,
  fieldName: string,
): { node: EvaluationNode; parent: EvaluationNode | null } {
  const raw = typeof query === "string" ? query.trim() : "";
  if (!raw) throw new Error(`'${fieldName}' is required (pass a node id or name from get_subject).`);

  const entries: Array<{ node: EvaluationNode; parent: EvaluationNode | null }> = [];
  function walk(node: EvaluationNode, parent: EvaluationNode | null): void {
    entries.push({ node, parent });
    for (const child of node.children ?? []) walk(child, node);
  }
  walk(root, null);

  const lower = raw.toLowerCase();
  const byId = entries.find((e) => e.node.id && e.node.id.toLowerCase() === lower);
  if (byId) return byId;

  const q = fold(raw);
  const exactName = entries.filter((e) => fold(e.node.name) === q);
  if (exactName.length === 1) return exactName[0];
  if (exactName.length > 1) {
    throw new Error(
      `Multiple items named '${raw}'. Pass the item's 'id' from get_subject: ${exactName.map((e) => `${e.node.name} (${e.node.id ?? "no id"})`).join(", ")}.`,
    );
  }

  const partial = entries.filter((e) => fold(e.node.name).includes(q));
  if (partial.length === 1) return partial[0];
  if (partial.length > 1) {
    throw new Error(
      `Multiple items match '${raw}': ${partial.map((e) => `${e.node.name} (${e.node.id ?? "no id"})`).join(", ")}. Pass the exact id.`,
    );
  }

  throw new Error(
    `No item or group matches '${raw}'. Available: ${entries.map((e) => `${e.node.name}${e.node.id ? ` [${e.node.id}]` : ""}`).join(", ")}.`,
  );
}

function resolveSiblingRef(ref: string, siblings: EvaluationNode[], self?: EvaluationNode): EvaluationNode {
  const trimmed = ref.trim();
  const pool = siblings.filter((s) => s !== self);
  const byId = pool.find((s) => s.id && s.id.toLowerCase() === trimmed.toLowerCase());
  if (byId) return byId;
  const f = fold(trimmed);
  const exact = pool.find((s) => fold(s.name) === f);
  if (exact) return exact;
  const partial = pool.filter((s) => fold(s.name).includes(f));
  if (partial.length === 1) return partial[0];
  throw new Error(
    `Sibling '${ref}' not found. Siblings: ${pool.map((s) => `${s.name}${s.id ? ` [${s.id}]` : ""}`).join(", ")}.`,
  );
}

function findSpecSibling(ref: string, siblings: EvaluationNodeSpec[]): EvaluationNodeSpec | undefined {
  const trimmed = ref.trim();
  const byId = siblings.find((s) => s.id && s.id.toLowerCase() === trimmed.toLowerCase());
  if (byId) return byId;
  const f = fold(trimmed);
  return siblings.find((s) => fold(s.name) === f);
}

/** The grades entered in this sitting: one it shows from the ordinary isn't its own to lose. */
function collectEnteredGrades(node: EvaluationNode): Array<GradeImpact & { kind: string }> {
  const out: Array<GradeImpact & { kind: string }> = [];
  function walk(n: EvaluationNode): void {
    if (n.grade != null && !n.grade.carriedOver) {
      out.push({
        kind: n.kind,
        ...(n.id ? { id: n.id } : {}),
        name: n.name,
        value: n.grade.value,
        outOf: n.grade.outOf,
      });
    }
    for (const c of n.children ?? []) walk(c);
  }
  walk(node);
  return out;
}

function collectGradedOrLeafNames(root: EvaluationNode, exclude?: EvaluationNode): Set<string> {
  const out = new Set<string>();
  function walk(n: EvaluationNode): void {
    if (n !== exclude && (n.kind === "grade" || n.kind === "bonus")) {
      out.add(fold(n.name));
    }
    for (const c of n.children ?? []) walk(c);
  }
  walk(root);
  return out;
}

function collectSpecLeafNames(spec: EvaluationNodeSpec): string[] {
  if (spec.kind === "grade" || spec.kind === "bonus") return [spec.name];
  return (spec.children ?? []).flatMap(collectSpecLeafNames);
}

function collectSpecNodesById(spec: EvaluationNodeSpec): Map<string, EvaluationNodeSpec> {
  const out = new Map<string, EvaluationNodeSpec>();
  function walk(n: EvaluationNodeSpec): void {
    if (n.id) out.set(n.id.toLowerCase(), n);
    for (const c of n.children ?? []) walk(c);
  }
  walk(spec);
  return out;
}

function validateUniqueLeafNames(root: EvaluationNodeSpec): void {
  // Within each branch (alternatives branches are allowed to share a leaf name like the final exam).
  function walk(node: EvaluationNodeSpec, seen: Set<string>): void {
    if (node.kind === "grade" || node.kind === "bonus") {
      const key = fold(node.name);
      if (seen.has(key)) {
        throw new Error(`Duplicate leaf name '${node.name}' in evaluation tree. Each grade needs a unique name.`);
      }
      seen.add(key);
      return;
    }
    if (node.kind === "alternatives") {
      for (const branch of node.children ?? []) {
        walk(branch, new Set(seen));
      }
      return;
    }
    for (const child of node.children ?? []) walk(child, seen);
  }
  walk(root, new Set());
}

function summarizeNodeForPreview(node: EvaluationNode): Record<string, unknown> {
  return {
    ...(node.id ? { id: node.id } : {}),
    kind: node.kind,
    name: node.name,
    ...(node.weight != null ? { weight: round4(node.weight) } : {}),
    ...(node.combination != null ? { combination: node.combination } : {}),
    ...(node.scaleMax != null ? { scaleMax: node.scaleMax } : {}),
    ...(node.isFinalExam ? { isFinalExam: true } : {}),
    ...(node.category != null ? { category: node.category } : {}),
    ...(node.minimum != null ? { minimum: node.minimum } : {}),
    ...(node.recovery != null ? { recovery: node.recovery } : {}),
    ...(node.absorbedBy != null ? { absorbedBy: node.absorbedBy } : {}),
    ...(node.expression != null ? { expression: node.expression } : {}),
    ...(node.grade != null ? { grade: { value: node.grade.value, outOf: node.grade.outOf } } : {}),
  };
}

function buildUpdatedPreviewNode(target: EvaluationNode, spec: Record<string, unknown>): Record<string, unknown> {
  const base = summarizeNodeForPreview(target);
  if (spec.name !== undefined) base.name = spec.name;
  if (spec.weight !== undefined) base.weight = round4(spec.weight as number);
  if (spec.scaleMax !== undefined) base.scaleMax = spec.scaleMax;
  if (spec.combination !== undefined) base.combination = spec.combination;
  if (spec.category !== undefined) base.category = spec.category;
  if (spec.isFinalExam !== undefined) base.isFinalExam = spec.isFinalExam;
  if (spec.clearMinimum) delete base.minimum;
  else if (spec.minimum !== undefined) base.minimum = spec.minimum;
  if (spec.clearRecovery) delete base.recovery;
  else if (spec.recovery !== undefined) base.recovery = spec.recovery;
  if (spec.clearAbsorbedBy) delete base.absorbedBy;
  else if (spec.absorbedBy !== undefined) base.absorbedBy = spec.absorbedBy;
  if (spec.expression !== undefined) base.expression = spec.expression;
  return base;
}

function summarizeTreeForPreview(node: EvaluationNode): Record<string, unknown> {
  const out = summarizeNodeForPreview(node);
  if (node.children?.length) out.children = node.children.map(summarizeTreeForPreview);
  return out;
}

function round4(value: number): number {
  return Math.round(value * 10_000) / 10_000;
}

function round6(value: number): number {
  return Math.round(value * 1_000_000) / 1_000_000;
}

function pct(fraction: number): number {
  return Math.round(fraction * 10000) / 100;
}

// MARK: - Spanish, for what the user reads in Cambios

/** 8.5 as the user writes it: "8,5". */
export function numberES(value: number): string {
  return String(Math.round(value * 10_000) / 10_000).replace(".", ",");
}

function pctES(fraction: number): string {
  return `${numberES(pct(fraction))} %`;
}

const CATEGORY_ES = { exam: "examen", quiz: "control", work: "trabajo", other: "otro" };

function combinationES(combination: string): string {
  const best = /^bestOf\((\d+)\)$/.exec(combination);
  if (best) return best[1] === "1" ? "la mejor nota" : `las ${best[1]} mejores`;
  const names: Record<string, string> = {
    weightedAverage: "media ponderada", sum: "suma", max: "la nota más alta", min: "la nota más baja", undecided: "por definir",
  };
  return names[combination] ?? combination;
}

function recoveryES(recovery: RecoverySpec): string {
  switch (recovery.rule) {
    case "recoverable_in_extraordinary": return "recuperable en extraordinaria";
    case "not_recoverable": return "no recuperable";
    case "partially_recoverable_in_final": return "parcialmente recuperable en el final";
    case "saved_for_extraordinary": return "se guarda para extraordinaria";
    case "saved_for_next_year": return "se guarda para el curso siguiente";
    case "saved_if_at_least": return `se guarda si alcanza ${numberES(recovery.threshold ?? 0)}`;
  }
}
