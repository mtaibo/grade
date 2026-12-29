import Engine
import Foundation

struct AIEvaluationError: Error, Equatable, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct AIMinimumSpec: Codable, Equatable, Sendable {
    var threshold: Double
    /// "fails", "cap_at", "does_not_average", "voids", "sends_to_extraordinary",
    /// "weight_goes_to" or "everything_goes_to".
    var consequence: String
    var cap: Double?
    /// Sibling id or name for "weight_goes_to" / "everything_goes_to".
    var target: String?
}

struct AIRecoverySpec: Codable, Equatable, Sendable {
    /// "recoverable_in_extraordinary", "not_recoverable", "partially_recoverable_in_final",
    /// "saved_for_extraordinary", "saved_for_next_year" or "saved_if_at_least".
    var rule: String
    var threshold: Double?
}

struct AIEvaluationNodeSpec: Codable, Equatable, Sendable {
    var id: String?
    /// "grade", "group", "formula", "alternatives", "bonus" or "requirement".
    var kind: String
    var name: String
    var weight: Double?
    var absorbedBy: String?
    var variable: String?
    var combination: String?
    var scaleMax: Double?
    var isFinalExam: Bool?
    var category: String?
    var minimum: AIMinimumSpec?
    var recovery: AIRecoverySpec?
    var expression: String?
    var description: String?
    var pickBest: Bool?
    var selectedBranch: Int?
    var parentCap: Double?
    var children: [AIEvaluationNodeSpec]?

    var allIDs: [String] { (id.map { [$0] } ?? []) + (children ?? []).flatMap(\.allIDs) }
}

struct AIUpdateItemSpec: Codable, Equatable, Sendable {
    var itemID: String?
    var itemName: String?
    var name: String?
    var weight: Double?
    var siblingWeights: [String: Double]?
    var scaleMax: Double?
    var clearMinimum: Bool?
    var minimum: AIMinimumSpec?
    var clearRecovery: Bool?
    var recovery: AIRecoverySpec?
    var combination: String?
    var category: String?
    var isFinalExam: Bool?
    var clearAbsorbedBy: Bool?
    var absorbedBy: String?
    var expression: String?
}

struct AIAddItemSpec: Codable, Equatable, Sendable {
    var parentID: String?
    var parentName: String?
    var item: AIEvaluationNodeSpec
    var siblingWeights: [String: Double]?
}

struct AIRemoveItemSpec: Codable, Equatable, Sendable {
    var itemID: String?
    var itemName: String?
    var siblingWeights: [String: Double]?
}

enum AIEvaluationEditing {
    /// Tolerance for weighted average sums: accepts rounding like 3 × 0.3333 = 0.9999.
    static let weightTolerance = 0.005

    private struct PreservedGradeInfo {
        let gradeID: UUID
        let date: Date?
        let endDate: Date?
        /// Letters or a percentage: the AI doesn't see it, so it can't send it back.
        let inputStyle: GradeInputStyle?
    }

    // MARK: - Public entry points

    /// Builds a fresh `Engine.Node` from a spec (used by `add_subject` with a full evaluation tree).
    static func buildNode(from spec: AIEvaluationNodeSpec) throws -> Node {
        var node = try constructNode(spec, preservedGrades: [:])
        try validateWeights(in: node)
        node.identifyGrades()
        node.sanitize()
        return node
    }

    /// Replaces the evaluation tree of one sitting, preserving entered grades for nodes that keep
    /// their stable id.
    static func setEvaluation(
        _ spec: AIEvaluationNodeSpec,
        on record: inout SubjectRecord,
        session: Convocatoria
    ) throws {
        record.subject.root.identifyGrades()
        record.extraordinaryRoot?.identifyGrades()
        let openingOrdinary = record.subject.root.gradeIDsByName
        let openingExtra = record.extraordinaryRoot?.gradeIDsByName ?? [:]

        let oldRoot = session == .extraordinary ? (record.extraordinaryRoot ?? record.subject.root) : record.subject.root
        var preserved = collectPreservedGrades(in: oldRoot)
        // One that comes back without its id is still the same note if it keeps its name.
        let claimed = Set(spec.allIDs.compactMap { preserved[$0.lowercased()]?.gradeID })
        for grade in oldRoot.grades {
            guard let id = grade.id, !claimed.contains(id), preserved[nameKey(grade.name)] == nil else { continue }
            preserved[nameKey(grade.name)] = preserved[id.uuidString.lowercased()]
        }
        let oldBonusNames = collectBonusNamesByID(in: oldRoot)
        var bonusRenames: [(old: String, new: String)] = []

        let newRoot = try constructNode(
            spec,
            preservedGrades: preserved,
            oldBonusNames: oldBonusNames,
            bonusRenames: &bonusRenames
        )
        try validateWeights(in: newRoot)

        switch session {
        case .ordinary:
            record.subject.root = newRoot
        case .extraordinary:
            record.extraordinaryRoot = newRoot
        }

        renameEntries(bonusRenames, in: &record, session: session)

        record.reassignGrades(
            openingIDs: openingOrdinary,
            openingExtraordinaryIDs: session == .extraordinary && openingExtra.isEmpty ? openingOrdinary : openingExtra
        )
        record.subject.root.sanitize()
        record.extraordinaryRoot?.sanitize()
        record.moveExamGradeDates()
    }

    /// Updates one item or group (by id or name) in place, preserving all entered grades.
    static func updateItem(
        _ spec: AIUpdateItemSpec,
        on record: inout SubjectRecord,
        session: Convocatoria
    ) throws {
        record.subject.root.identifyGrades()
        record.extraordinaryRoot?.identifyGrades()
        let openingOrdinary = record.subject.root.gradeIDsByName
        let openingExtra = record.extraordinaryRoot?.gradeIDsByName ?? [:]

        var root = session == .extraordinary ? (record.extraordinaryRoot ?? record.subject.root) : record.subject.root
        var bonusRename: (old: String, new: String)?
        let offWeights = offWeights(in: root)
        let found = try mutateNode(
            &root,
            nodeID: Library.rootNodeID(for: root),
            targetID: currentID(spec.itemID, in: root),
            targetName: spec.itemName,
            inGroup: nil,
            spec: spec,
            bonusRename: &bonusRename
        )
        guard found else {
            throw AIEvaluationError(message: "Item '\(spec.itemName ?? spec.itemID ?? "")' not found in \(record.subject.name).")
        }

        try validateWeights(in: root, except: offWeights)

        switch session {
        case .ordinary:
            record.subject.root = root
        case .extraordinary:
            record.extraordinaryRoot = root
        }

        if let bonusRename { renameEntries([bonusRename], in: &record, session: session) }

        record.reassignGrades(
            openingIDs: openingOrdinary,
            openingExtraordinaryIDs: session == .extraordinary && openingExtra.isEmpty ? openingOrdinary : openingExtra
        )
        record.subject.root.sanitize()
        record.extraordinaryRoot?.sanitize()
        record.moveExamGradeDates()
    }

    /// Adds a new child item or group to an existing group (default: root group).
    static func addItem(
        _ spec: AIAddItemSpec,
        on record: inout SubjectRecord,
        session: Convocatoria
    ) throws {
        record.subject.root.identifyGrades()
        record.extraordinaryRoot?.identifyGrades()
        let openingOrdinary = record.subject.root.gradeIDsByName
        let openingExtra = record.extraordinaryRoot?.gradeIDsByName ?? [:]

        var root = session == .extraordinary ? (record.extraordinaryRoot ?? record.subject.root) : record.subject.root
        let offWeights = offWeights(in: root)
        let found = try insertIntoGroup(
            &root,
            nodeID: Library.rootNodeID(for: root),
            parentID: spec.parentID ?? "root",
            parentName: spec.parentName,
            spec: spec
        )
        guard found else {
            throw AIEvaluationError(message: "Parent group '\(spec.parentName ?? spec.parentID ?? "root")' not found in \(record.subject.name).")
        }

        try validateWeights(in: root, except: offWeights)

        switch session {
        case .ordinary:
            record.subject.root = root
        case .extraordinary:
            record.extraordinaryRoot = root
        }

        record.reassignGrades(
            openingIDs: openingOrdinary,
            openingExtraordinaryIDs: session == .extraordinary && openingExtra.isEmpty ? openingOrdinary : openingExtra
        )
        record.subject.root.sanitize()
        record.extraordinaryRoot?.sanitize()
        record.moveExamGradeDates()
    }

    /// Removes an item or group from its parent group and drops any entered grades under it.
    static func removeItem(
        _ spec: AIRemoveItemSpec,
        on record: inout SubjectRecord,
        session: Convocatoria
    ) throws {
        record.subject.root.identifyGrades()
        record.extraordinaryRoot?.identifyGrades()
        let openingOrdinary = record.subject.root.gradeIDsByName
        let openingExtra = record.extraordinaryRoot?.gradeIDsByName ?? [:]

        var root = session == .extraordinary ? (record.extraordinaryRoot ?? record.subject.root) : record.subject.root
        let offWeights = offWeights(in: root)
        let found = try deleteFromGroup(
            &root,
            nodeID: Library.rootNodeID(for: root),
            targetID: currentID(spec.itemID, in: root),
            targetName: spec.itemName,
            siblingWeights: spec.siblingWeights
        )
        guard found else {
            throw AIEvaluationError(message: "Item '\(spec.itemName ?? spec.itemID ?? "")' not found in \(record.subject.name).")
        }

        try validateWeights(in: root, except: offWeights)

        switch session {
        case .ordinary:
            record.subject.root = root
        case .extraordinary:
            record.extraordinaryRoot = root
        }

        record.reassignGrades(
            openingIDs: openingOrdinary,
            openingExtraordinaryIDs: session == .extraordinary && openingExtra.isEmpty ? openingOrdinary : openingExtra
        )
        record.subject.root.sanitize()
        record.extraordinaryRoot?.sanitize()
        record.moveExamGradeDates()
    }

    /// A bonus has no id: its grade goes by its name, in the sitting whose tree changed and in the
    /// extraordinary one too while it uses the ordinary tree.
    private static func renameEntries(_ renames: [(old: String, new: String)], in record: inout SubjectRecord, session: Convocatoria) {
        func renamed(_ entries: [String: GradeEntry]) -> [String: GradeEntry] {
            // All taken out first, so two that swap names swap their grades.
            var result = entries
            for rename in renames { result[rename.old] = nil }
            for rename in renames { if let entry = entries[rename.old] { result[rename.new] = entry } }
            return result
        }
        if session == .ordinary { record.entries = renamed(record.entries) }
        if session == .extraordinary || record.extraordinaryRoot == nil {
            record.extraordinaryEntries = renamed(record.extraordinaryEntries)
        }
    }

    // MARK: - Preserved grade map

    /// Never an id: those have no spaces.
    private static func nameKey(_ name: String) -> String { "name: \(name)" }

    private static func collectPreservedGrades(in root: Node) -> [String: PreservedGradeInfo] {
        var map: [String: PreservedGradeInfo] = [:]
        func walk(_ node: Node, nodeID: String) {
            switch node {
            case .grade(let grade):
                if let gid = grade.id {
                    let info = PreservedGradeInfo(gradeID: gid, date: grade.date, endDate: grade.endDate, inputStyle: grade.inputStyle)
                    map[nodeID.lowercased()] = info
                    map[gid.uuidString.lowercased()] = info
                }
            case .group(let group):
                for child in group.children {
                    walk(child.node, nodeID: child.id.uuidString)
                }
            case .formula(let formula):
                for (name, child) in formula.variables {
                    walk(child, nodeID: Library.formulaChildNodeID(child, parentID: nodeID, variable: name))
                }
            case .alternatives(let alternatives):
                for (index, branch) in alternatives.branches.enumerated() {
                    walk(branch.node, nodeID: Library.branchNodeID(parentID: nodeID, index: index))
                }
            case .bonus, .requirement:
                break
            }
        }
        walk(root, nodeID: Library.rootNodeID(for: root))
        for (path, id) in gradePaths(in: root) { map[path] = map[id.uuidString.lowercased()] }
        return map
    }

    private static func collectBonusNamesByID(in root: Node) -> [String: String] {
        var map: [String: String] = [:]
        func walk(_ node: Node, nodeID: String) {
            switch node {
            case .bonus(let bonus):
                map[nodeID.lowercased()] = bonus.name
            case .group(let group):
                for child in group.children {
                    walk(child.node, nodeID: child.id.uuidString)
                }
            case .formula(let formula):
                for (name, child) in formula.variables {
                    walk(child, nodeID: Library.formulaChildNodeID(child, parentID: nodeID, variable: name))
                }
            case .alternatives(let alternatives):
                for (index, branch) in alternatives.branches.enumerated() {
                    walk(branch.node, nodeID: Library.branchNodeID(parentID: nodeID, index: index))
                }
            case .grade, .requirement:
                break
            }
        }
        walk(root, nodeID: Library.rootNodeID(for: root))
        return map
    }

    /// The place of the notes that go by an id of their own: alone, or in a formula. Notes from older
    /// versions have none until the first edit, so the snapshot the AI read had their place instead.
    private static func gradePaths(in root: Node) -> [String: UUID] {
        var paths: [String: UUID] = [:]
        func walk(_ node: Node, path: String) {
            switch node {
            case .grade(let grade):
                paths[path.lowercased()] = grade.id
            case .group(let group):
                for child in group.children where child.node.asGrade == nil { walk(child.node, path: child.id.uuidString) }
            case .formula(let formula):
                for (name, child) in formula.variables { walk(child, path: "\(path)/var:\(name)") }
            case .alternatives(let alternatives):
                for (index, branch) in alternatives.branches.enumerated() {
                    walk(branch.node, path: Library.branchNodeID(parentID: path, index: index))
                }
            case .bonus, .requirement:
                break
            }
        }
        walk(root, path: "root")
        return paths
    }

    /// The id a note has now, for one sent by its place.
    private static func currentID(_ id: String?, in root: Node) -> String? {
        id.map { gradePaths(in: root)[$0.lowercased()]?.uuidString ?? $0 }
    }

    // MARK: - Constructing Engine.Node from spec

    private static func constructNode(
        _ spec: AIEvaluationNodeSpec,
        preservedGrades: [String: PreservedGradeInfo],
        siblingLookup: ((String) -> UUID?)? = nil
    ) throws -> Node {
        var ignored: [(old: String, new: String)] = []
        return try constructNode(
            spec,
            preservedGrades: preservedGrades,
            siblingLookup: siblingLookup,
            oldBonusNames: [:],
            bonusRenames: &ignored
        )
    }

    private static func constructNode(
        _ spec: AIEvaluationNodeSpec,
        preservedGrades: [String: PreservedGradeInfo],
        siblingLookup: ((String) -> UUID?)? = nil,
        oldBonusNames: [String: String],
        bonusRenames: inout [(old: String, new: String)]
    ) throws -> Node {
        let trimmedName = spec.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw AIEvaluationError(message: "Every evaluation item needs a name.")
        }

        switch spec.kind {
        case "grade":
            let preserved = spec.id.flatMap { preservedGrades[$0.lowercased()] } ?? preservedGrades[nameKey(trimmedName)]
            let scaleMax = spec.scaleMax ?? 10
            guard scaleMax.isFinite && scaleMax > 0 else {
                throw AIEvaluationError(message: "'\(trimmedName)' needs a positive scale_max.")
            }
            let category = try spec.category.map(parseCategory)
            let minimum = try spec.minimum.map { try parseMinimum($0, siblingLookup: siblingLookup) }
            let recovery = try spec.recovery.map(parseRecovery)
            return .grade(Grade(
                id: preserved?.gradeID ?? UUID(),
                name: trimmedName,
                isFinalExam: spec.isFinalExam == true ? true : nil,
                category: category,
                scaleMax: scaleMax,
                minimum: minimum,
                recovery: recovery,
                date: preserved?.date,
                endDate: preserved?.endDate,
                inputStyle: preserved?.inputStyle
            ))

        case "group":
            let combination = try parseCombination(spec.combination ?? "weightedAverage")
            let rawChildren = spec.children ?? []
            guard !rawChildren.isEmpty else {
                throw AIEvaluationError(message: "Group '\(trimmedName)' must have at least one child.")
            }

            // First pass: assign stable child UUIDs so sibling references (absorbedBy, minimum targets) resolve cleanly.
            var childIDs: [UUID] = []
            var idLookup: [String: UUID] = [:]
            var nameLookup: [String: UUID] = [:]
            for childSpec in rawChildren {
                let uuid = childSpec.id.flatMap(UUID.init(uuidString:)) ?? UUID()
                childIDs.append(uuid)
                if let rawID = childSpec.id, !rawID.isEmpty {
                    idLookup[rawID.lowercased()] = uuid
                }
                idLookup[uuid.uuidString.lowercased()] = uuid
                nameLookup[fold(childSpec.name)] = uuid
            }
            let lookupSibling: (String) -> UUID? = { ref in
                let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
                return idLookup[trimmed.lowercased()] ?? nameLookup[fold(trimmed)]
            }

            // Build children, resolving sibling references for minimums and absorbedBy.
            var children: [WeightedChild] = []
            for (index, childSpec) in rawChildren.enumerated() {
                let currentChildID = childIDs[index]
                let childSiblingLookup: (String) -> UUID? = { ref in
                    guard let found = lookupSibling(ref), found != currentChildID else { return nil }
                    return found
                }
                let childNode = try constructNode(
                    childSpec,
                    preservedGrades: preservedGrades,
                    siblingLookup: childSiblingLookup,
                    oldBonusNames: oldBonusNames,
                    bonusRenames: &bonusRenames
                )
                let weight: Double
                if combination == .undecided {
                    weight = childSpec.weight ?? 0
                } else {
                    weight = childSpec.weight ?? (combination == .weightedAverage ? 0 : 1)
                }
                guard weight.isFinite && weight >= 0 else {
                    throw AIEvaluationError(message: "Weight of '\(childSpec.name)' must be >= 0.")
                }
                var absorbedBy: UUID?
                if let ref = childSpec.absorbedBy, !ref.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard let targetID = lookupSibling(ref), targetID != childIDs[index] else {
                        throw AIEvaluationError(message: "absorbed_by '\(ref)' does not match a sibling in '\(trimmedName)'.")
                    }
                    absorbedBy = targetID
                }
                children.append(WeightedChild(id: childIDs[index], weight: weight, node: childNode, absorbedBy: absorbedBy))
            }

            let minimum = try spec.minimum.map { try parseMinimum($0, siblingLookup: siblingLookup) }
            let recovery = try spec.recovery.map(parseRecovery)
            return .group(Group(name: trimmedName, combination: combination, children: children, minimum: minimum, recovery: recovery))

        case "formula":
            guard let exprText = spec.expression?.trimmingCharacters(in: .whitespacesAndNewlines), !exprText.isEmpty else {
                throw AIEvaluationError(message: "Formula '\(trimmedName)' needs an 'expression'.")
            }
            let rawChildren = spec.children ?? []
            guard !rawChildren.isEmpty else {
                throw AIEvaluationError(message: "Formula '\(trimmedName)' needs variables in 'children'.")
            }
            var variables: [String: Node] = [:]
            for childSpec in rawChildren {
                guard let varName = childSpec.variable?.trimmingCharacters(in: .whitespacesAndNewlines), !varName.isEmpty else {
                    throw AIEvaluationError(message: "Every child of formula '\(trimmedName)' needs a 'variable' name.")
                }
                guard variables[varName] == nil else {
                    throw AIEvaluationError(message: "Duplicate variable '\(varName)' in formula '\(trimmedName)'.")
                }
                variables[varName] = try constructNode(
                    childSpec,
                    preservedGrades: preservedGrades,
                    oldBonusNames: oldBonusNames,
                    bonusRenames: &bonusRenames
                )
            }
            let parsed: Engine.Expression
            do {
                parsed = try Engine.Expression.parse(exprText, variables: Set(variables.keys))
            } catch let error as FormulaParseError {
                throw AIEvaluationError(message: "Invalid formula '\(exprText)': \(error.message)")
            }
            let minimum = try spec.minimum.map { try parseMinimum($0, siblingLookup: siblingLookup) }
            let recovery = try spec.recovery.map(parseRecovery)
            return .formula(Formula(name: trimmedName, expression: parsed, variables: variables, minimum: minimum, recovery: recovery))

        case "alternatives":
            let rawBranches = spec.children ?? []
            guard rawBranches.count >= 2 else {
                throw AIEvaluationError(message: "Alternatives '\(trimmedName)' needs at least 2 branches.")
            }
            let branches = try rawBranches.map { branchSpec -> Alternatives.Branch in
                let branchNode = try constructNode(
                    branchSpec,
                    preservedGrades: preservedGrades,
                    oldBonusNames: oldBonusNames,
                    bonusRenames: &bonusRenames
                )
                return Alternatives.Branch(condition: branchSpec.description, node: branchNode)
            }
            if let sel = spec.selectedBranch, !(0..<branches.count).contains(sel) {
                throw AIEvaluationError(message: "Alternatives '\(trimmedName)': selected_branch out of range.")
            }
            let minimum = try spec.minimum.map { try parseMinimum($0, siblingLookup: siblingLookup) }
            return .alternatives(Alternatives(
                name: trimmedName,
                branches: branches,
                pickBest: spec.pickBest ?? false,
                selected: spec.selectedBranch,
                minimum: minimum
            ))

        case "bonus":
            let scaleMax = spec.scaleMax ?? 1
            let parentCap = spec.parentCap ?? 10
            guard scaleMax.isFinite && scaleMax > 0 else {
                throw AIEvaluationError(message: "Bonus '\(trimmedName)' needs a positive scale_max.")
            }
            guard parentCap.isFinite && parentCap >= 0 else {
                throw AIEvaluationError(message: "Bonus '\(trimmedName)' needs parent_cap >= 0.")
            }
            if let rawID = spec.id, let oldName = oldBonusNames[rawID.lowercased()], oldName != trimmedName {
                bonusRenames.append((old: oldName, new: trimmedName))
            }
            return .bonus(Bonus(name: trimmedName, scaleMax: scaleMax, parentCap: parentCap))

        case "requirement":
            return .requirement(Requirement(name: trimmedName, description: spec.description ?? ""))

        default:
            throw AIEvaluationError(message: "Unknown evaluation node kind '\(spec.kind)'.")
        }
    }

    // MARK: - In-place mutations (update_item / add_item / remove_item)

    private static func mutateNode(
        _ node: inout Node,
        nodeID: String,
        targetID: String?,
        targetName: String?,
        inGroup siblingLookup: ((String) -> UUID?)?,
        spec: AIUpdateItemSpec,
        bonusRename: inout (old: String, new: String)?
    ) throws -> Bool {
        if matchesTarget(node: node, nodeID: nodeID, targetID: targetID, targetName: targetName) {
            try applyUpdates(to: &node, spec: spec, siblingLookup: siblingLookup, bonusRename: &bonusRename)
            return true
        }

        switch node {
        case .group(var group):
            let lookup = groupSiblingLookup(group)
            for index in group.children.indices {
                let childID = group.children[index].id.uuidString
                if matchesTarget(node: group.children[index].node, nodeID: childID, targetID: targetID, targetName: targetName) {
                    let currentID = group.children[index].id
                    let otherSiblings: (String) -> UUID? = { ref in
                        guard let found = lookup(ref), found != currentID else { return nil }
                        return found
                    }
                    try applyUpdates(to: &group.children[index].node, spec: spec, siblingLookup: otherSiblings, bonusRename: &bonusRename)
                    if let newWeight = spec.weight {
                        guard newWeight.isFinite && newWeight >= 0 else {
                            throw AIEvaluationError(message: "Weight must be >= 0.")
                        }
                        group.children[index].weight = newWeight
                    }
                    if spec.clearAbsorbedBy == true {
                        group.children[index].absorbedBy = nil
                    } else if let ref = spec.absorbedBy {
                        guard let resolved = lookup(ref), resolved != group.children[index].id else {
                            throw AIEvaluationError(message: "absorbed_by '\(ref)' does not match a sibling in '\(group.name)'.")
                        }
                        group.children[index].absorbedBy = resolved
                    }
                    if let siblingWeights = spec.siblingWeights {
                        try applySiblingWeights(siblingWeights, to: &group, skipping: group.children[index].id)
                    }
                    node = .group(group)
                    return true
                }
                if try mutateNode(
                    &group.children[index].node,
                    nodeID: childID,
                    targetID: targetID,
                    targetName: targetName,
                    inGroup: lookup,
                    spec: spec,
                    bonusRename: &bonusRename
                ) {
                    node = .group(group)
                    return true
                }
            }
            return false

        case .formula(var formula):
            let ordered = formula.expression.variableOrder
                + formula.variables.keys.filter { !formula.expression.variableOrder.contains($0) }.sorted()
            for varName in ordered {
                guard var child = formula.variables[varName] else { continue }
                let childID = Library.formulaChildNodeID(child, parentID: nodeID, variable: varName)
                if try mutateNode(
                    &child,
                    nodeID: childID,
                    targetID: targetID,
                    targetName: targetName,
                    inGroup: nil,
                    spec: spec,
                    bonusRename: &bonusRename
                ) {
                    formula.variables[varName] = child
                    node = .formula(formula)
                    return true
                }
            }
            return false

        case .alternatives(var alternatives):
            for index in alternatives.branches.indices {
                let branchID = Library.branchNodeID(parentID: nodeID, index: index)
                if try mutateNode(
                    &alternatives.branches[index].node,
                    nodeID: branchID,
                    targetID: targetID,
                    targetName: targetName,
                    inGroup: nil,
                    spec: spec,
                    bonusRename: &bonusRename
                ) {
                    node = .alternatives(alternatives)
                    return true
                }
            }
            return false

        case .grade, .bonus, .requirement:
            return false
        }
    }

    private static func applyUpdates(
        to node: inout Node,
        spec: AIUpdateItemSpec,
        siblingLookup: ((String) -> UUID?)?,
        bonusRename: inout (old: String, new: String)?
    ) throws {
        if let newName = spec.name?.trimmingCharacters(in: .whitespacesAndNewlines), !newName.isEmpty {
            if case .bonus(let bonus) = node {
                bonusRename = (old: bonus.name, new: newName)
            }
            node.title = newName
        }

        if spec.clearMinimum == true {
            node.minimum = nil
        } else if let minSpec = spec.minimum {
            node.minimum = try parseMinimum(minSpec, siblingLookup: siblingLookup)
        }

        if spec.clearRecovery == true {
            node.recovery = nil
        } else if let recSpec = spec.recovery {
            node.recovery = try parseRecovery(recSpec)
        }

        switch node {
        case .grade(var grade):
            if let scaleMax = spec.scaleMax {
                guard scaleMax.isFinite && scaleMax > 0 else {
                    throw AIEvaluationError(message: "'scale_max' must be positive.")
                }
                grade.scaleMax = scaleMax
            }
            if let category = spec.category {
                grade.category = try parseCategory(category)
            }
            if let isFinalExam = spec.isFinalExam {
                grade.isFinalExam = isFinalExam ? true : nil
            }
            node = .grade(grade)

        case .group(var group):
            if let combination = spec.combination {
                group.combination = try parseCombination(combination)
            }
            node = .group(group)

        case .formula(var formula):
            if let exprText = spec.expression?.trimmingCharacters(in: .whitespacesAndNewlines), !exprText.isEmpty {
                do {
                    formula.expression = try Engine.Expression.parse(exprText, variables: Set(formula.variables.keys))
                } catch let error as FormulaParseError {
                    throw AIEvaluationError(message: "Invalid formula '\(exprText)': \(error.message)")
                }
            }
            node = .formula(formula)

        case .bonus(var bonus):
            if let scaleMax = spec.scaleMax {
                guard scaleMax.isFinite && scaleMax > 0 else {
                    throw AIEvaluationError(message: "'scale_max' must be positive.")
                }
                bonus.scaleMax = scaleMax
            }
            node = .bonus(bonus)

        case .alternatives, .requirement:
            break
        }
    }

    private static func insertIntoGroup(
        _ node: inout Node,
        nodeID: String,
        parentID: String?,
        parentName: String?,
        spec: AIAddItemSpec
    ) throws -> Bool {
        switch node {
        case .group(var group):
            if matchesTarget(node: node, nodeID: nodeID, targetID: parentID, targetName: parentName) {
                let lookupBefore = groupSiblingLookup(group)
                let childNode = try constructNode(spec.item, preservedGrades: [:], siblingLookup: lookupBefore)
                let childID = spec.item.id.flatMap(UUID.init(uuidString:)) ?? UUID()
                var absorbedBy: UUID?
                if let ref = spec.item.absorbedBy, !ref.isEmpty {
                    guard let target = lookupBefore(ref) else {
                        throw AIEvaluationError(message: "absorbed_by '\(ref)' does not match a sibling in '\(group.name)'.")
                    }
                    absorbedBy = target
                }
                let weight = spec.item.weight ?? (group.combination == .undecided ? 0 : 1)
                guard weight.isFinite && weight >= 0 else {
                    throw AIEvaluationError(message: "Weight of '\(spec.item.name)' must be >= 0.")
                }
                if let siblingWeights = spec.siblingWeights {
                    try applySiblingWeights(siblingWeights, to: &group, skipping: nil)
                }
                group.children.append(WeightedChild(id: childID, weight: weight, node: childNode, absorbedBy: absorbedBy))
                node = .group(group)
                return true
            }
            for index in group.children.indices {
                let childID = group.children[index].id.uuidString
                if try insertIntoGroup(&group.children[index].node, nodeID: childID, parentID: parentID, parentName: parentName, spec: spec) {
                    node = .group(group)
                    return true
                }
            }
            return false

        case .formula(var formula):
            for key in formula.variables.keys.sorted() {
                guard var child = formula.variables[key] else { continue }
                let childID = Library.formulaChildNodeID(child, parentID: nodeID, variable: key)
                if try insertIntoGroup(&child, nodeID: childID, parentID: parentID, parentName: parentName, spec: spec) {
                    formula.variables[key] = child
                    node = .formula(formula)
                    return true
                }
            }
            return false

        case .alternatives(var alternatives):
            for index in alternatives.branches.indices {
                let branchID = Library.branchNodeID(parentID: nodeID, index: index)
                if try insertIntoGroup(&alternatives.branches[index].node, nodeID: branchID, parentID: parentID, parentName: parentName, spec: spec) {
                    node = .alternatives(alternatives)
                    return true
                }
            }
            return false

        case .grade, .bonus, .requirement:
            return false
        }
    }

    private static func deleteFromGroup(
        _ node: inout Node,
        nodeID: String,
        targetID: String?,
        targetName: String?,
        siblingWeights: [String: Double]?
    ) throws -> Bool {
        switch node {
        case .group(var group):
            if let matchIndex = group.children.firstIndex(where: {
                matchesTarget(node: $0.node, nodeID: $0.id.uuidString, targetID: targetID, targetName: targetName)
            }) {
                guard group.children.count > 1 else {
                    throw AIEvaluationError(message: "Cannot remove the only item in '\(group.name)'. Use set_evaluation to replace the structure.")
                }
                group.children.remove(at: matchIndex)
                group.forgetMissingSections()
                if let siblingWeights {
                    try applySiblingWeights(siblingWeights, to: &group, skipping: nil)
                }
                node = .group(group)
                return true
            }
            for index in group.children.indices {
                let childID = group.children[index].id.uuidString
                if try deleteFromGroup(
                    &group.children[index].node,
                    nodeID: childID,
                    targetID: targetID,
                    targetName: targetName,
                    siblingWeights: siblingWeights
                ) {
                    node = .group(group)
                    return true
                }
            }
            return false

        case .formula(var formula):
            for key in formula.variables.keys.sorted() {
                guard var child = formula.variables[key] else { continue }
                let childID = Library.formulaChildNodeID(child, parentID: nodeID, variable: key)
                if try deleteFromGroup(&child, nodeID: childID, targetID: targetID, targetName: targetName, siblingWeights: siblingWeights) {
                    formula.variables[key] = child
                    node = .formula(formula)
                    return true
                }
            }
            return false

        case .alternatives(var alternatives):
            for index in alternatives.branches.indices {
                let branchID = Library.branchNodeID(parentID: nodeID, index: index)
                if try deleteFromGroup(&alternatives.branches[index].node, nodeID: branchID, targetID: targetID, targetName: targetName, siblingWeights: siblingWeights) {
                    node = .alternatives(alternatives)
                    return true
                }
            }
            return false

        case .grade, .bonus, .requirement:
            return false
        }
    }

    // MARK: - Helpers & validation

    private static func matchesTarget(node: Node, nodeID: String, targetID: String?, targetName: String?) -> Bool {
        if let targetID, !targetID.isEmpty {
            let needle = targetID.lowercased()
            if nodeID.lowercased() == needle { return true }
            if case .grade(let grade) = node, grade.id?.uuidString.lowercased() == needle { return true }
        }
        if let targetName, !targetName.isEmpty, targetID == nil || targetID?.isEmpty == true {
            return fold(node.title) == fold(targetName)
        }
        return false
    }

    private static func groupSiblingLookup(_ group: Engine.Group) -> (String) -> UUID? {
        var byID: [String: UUID] = [:]
        var byName: [String: UUID] = [:]
        for child in group.children {
            byID[child.id.uuidString.lowercased()] = child.id
            if case .grade(let grade) = child.node, let gid = grade.id {
                byID[gid.uuidString.lowercased()] = child.id
            }
            byName[fold(child.node.title)] = child.id
        }
        return { ref in
            let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
            return byID[trimmed.lowercased()] ?? byName[fold(trimmed)]
        }
    }

    private static func applySiblingWeights(
        _ weights: [String: Double],
        to group: inout Engine.Group,
        skipping skippedID: UUID?
    ) throws {
        var normalizedByKey: [String: Double] = [:]
        for (key, value) in weights {
            guard value.isFinite && value >= 0 else {
                throw AIEvaluationError(message: "Weight for '\(key)' must be >= 0.")
            }
            normalizedByKey[key.lowercased()] = value
            normalizedByKey[fold(key)] = value
        }
        for index in group.children.indices {
            let child = group.children[index]
            if child.id == skippedID { continue }
            if let w = normalizedByKey[child.id.uuidString.lowercased()]
                ?? (child.node.asGrade?.id.flatMap { normalizedByKey[$0.uuidString.lowercased()] })
                ?? normalizedByKey[fold(child.node.title)] {
                group.children[index].weight = w
            }
        }
    }

    /// The weighted groups whose weights already didn't add up, with what they added up to.
    private static func offWeights(in root: Node) -> [String: Double] {
        var totals: [String: Double] = [:]
        forEachWeightedGroup(in: root) { id, _, total in
            if abs(total - 1) > weightTolerance { totals[id] = total }
        }
        return totals
    }

    private static func forEachWeightedGroup(
        in root: Node, _ body: (_ id: String, _ group: Engine.Group, _ total: Double) throws -> Void
    ) rethrows {
        func walk(_ node: Node, id: String) throws {
            switch node {
            case .group(let group):
                if group.combination == .weightedAverage {
                    try body(id, group, group.children.reduce(0) { $0 + $1.weight })
                }
                for child in group.children { try walk(child.node, id: child.id.uuidString) }
            case .alternatives(let alternatives):
                for (index, branch) in alternatives.branches.enumerated() {
                    try walk(branch.node, id: Library.branchNodeID(parentID: id, index: index))
                }
            case .formula(let formula):
                for name in formula.variables.keys.sorted() {
                    if let child = formula.variables[name] {
                        try walk(child, id: Library.formulaChildNodeID(child, parentID: id, variable: name))
                    }
                }
            case .grade, .bonus, .requirement:
                break
            }
        }
        try walk(root, id: Library.rootNodeID(for: root))
    }

    /// `except`: groups that were off before the edit and it hasn't touched. They're the user's to
    /// fix, and no reason to refuse a change somewhere else.
    private static func validateWeights(in root: Node, except known: [String: Double] = [:]) throws {
        try forEachWeightedGroup(in: root) { id, group, total in
            guard !group.children.isEmpty else {
                throw AIEvaluationError(message: "Group '\(group.name)' has no items.")
            }
            guard abs(total - 1) > weightTolerance else { return }
            if let before = known[id], abs(before - total) < 1e-9 { return }
            let pct = (total * 1000).rounded() / 10
            throw AIEvaluationError(message: "Weights in '\(group.name)' add up to \(pct)%, not 100%.")
        }
    }

    private static func parseCombination(_ raw: String) throws -> Engine.Group.Combination {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        switch lower {
        case "weightedaverage", "weighted_average": return .weightedAverage
        case "sum": return .sum
        case "max": return .max
        case "min": return .min
        case "undecided": return .undecided
        default:
            if (lower.hasPrefix("bestof(") || lower.hasPrefix("best_of(")) && lower.hasSuffix(")") {
                let inner = lower.drop { $0 != "(" }.dropFirst().dropLast()
                if let count = Int(inner.trimmingCharacters(in: .whitespaces)), count >= 1 {
                    return .bestOf(count)
                }
            }
            throw AIEvaluationError(message: "Unknown combination '\(raw)'.")
        }
    }

    private static func parseCategory(_ raw: String) throws -> GradeCategory {
        guard let category = GradeCategory(rawValue: raw.lowercased()) else {
            throw AIEvaluationError(message: "Unknown category '\(raw)'.")
        }
        return category
    }

    private static func parseMinimum(
        _ spec: AIMinimumSpec,
        siblingLookup: ((String) -> UUID?)?
    ) throws -> Minimum {
        guard spec.threshold.isFinite && spec.threshold >= 0 else {
            throw AIEvaluationError(message: "Minimum threshold must be >= 0.")
        }
        let consequence: Minimum.Consequence
        switch spec.consequence.lowercased() {
        case "fails":
            consequence = .fails
        case "does_not_average", "doesnotaverage":
            consequence = .doesNotAverage
        case "voids":
            consequence = .voids
        case "sends_to_extraordinary", "sendstoextraordinary":
            consequence = .sendsToExtraordinary
        case "cap_at", "capat":
            guard let cap = spec.cap, cap.isFinite && cap >= 0 else {
                throw AIEvaluationError(message: "Minimum 'cap_at' requires a numeric 'cap'.")
            }
            consequence = .capAt(cap)
        case "weight_goes_to", "weightgoesto":
            guard let target = spec.target, let resolved = siblingLookup?(target) else {
                throw AIEvaluationError(message: "Minimum 'weight_goes_to' target '\(spec.target ?? "")' not found among siblings.")
            }
            consequence = .weightGoesTo(resolved)
        case "everything_goes_to", "everythinggoesto":
            guard let target = spec.target, let resolved = siblingLookup?(target) else {
                throw AIEvaluationError(message: "Minimum 'everything_goes_to' target '\(spec.target ?? "")' not found among siblings.")
            }
            consequence = .everythingGoesTo(resolved)
        default:
            throw AIEvaluationError(message: "Unknown minimum consequence '\(spec.consequence)'.")
        }
        return Minimum(threshold: spec.threshold, consequence: consequence)
    }

    private static func parseRecovery(_ spec: AIRecoverySpec) throws -> Recovery {
        switch spec.rule.lowercased() {
        case "recoverable_in_extraordinary", "recoverableinextraordinary":
            return .recoverableInExtraordinary
        case "not_recoverable", "notrecoverable":
            return .notRecoverable
        case "partially_recoverable_in_final", "partiallyrecoverableinfinal":
            return .partiallyRecoverableInFinal
        case "saved_for_extraordinary", "savedforextraordinary":
            return .savedForExtraordinary
        case "saved_for_next_year", "savedfornextyear":
            return .savedForNextYear
        case "saved_if_at_least", "savedifatleast":
            guard let threshold = spec.threshold, threshold.isFinite && threshold >= 0 else {
                throw AIEvaluationError(message: "Recovery 'saved_if_at_least' requires a numeric 'threshold'.")
            }
            return .savedIfAtLeast(threshold)
        default:
            throw AIEvaluationError(message: "Unknown recovery rule '\(spec.rule)'.")
        }
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
    }
}
