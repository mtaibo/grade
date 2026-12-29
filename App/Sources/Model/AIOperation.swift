import Engine
import Foundation

/// A change an AI asked for through «Conectar con IA», as the server hands it over.
struct AIOperation: Decodable {
    let id: String
    let tool: String
    let args: Args
    let summary: String
    let clientName: String

    /// The arguments, already checked and resolved by the server (subject ids, minutes…).
    struct Args: Decodable {
        var subjectID: UUID?
        var item: String?
        var value: Double?
        var outOf: Double?
        var sitting: String?
        var date: String?
        var end: String?
        var text: String?
        var name: String?
        var year: Int?
        var term: Int?
        var credits: Double?
        var items: [Item]?
        var evaluation: AIEvaluationNodeSpec?
        var updateItem: AIUpdateItemSpec?
        var addItem: AIAddItemSpec?
        var removeItem: AIRemoveItemSpec?
        /// Something came in a shape this version doesn't know. Only this change fails, not every one
        /// that came with it, and nothing is taken for empty: a grade would be cleared.
        var isMalformed = false

        struct Item: Decodable {
            let id: UUID?
            let name: String
            let weight: Double
            let kind: String?
            let finalExam: Bool
        }

        enum CodingKeys: String, CodingKey {
            case subjectID, item, value, outOf, sitting, date, end
            case text, name, year, term, credits, items
            case evaluation, updateItem, addItem, removeItem
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            var isMalformed = false
            func read<Value: Decodable>(_ key: CodingKeys) -> Value? {
                do {
                    return try container.decodeIfPresent(Value.self, forKey: key)
                } catch {
                    isMalformed = true
                    return nil
                }
            }
            subjectID = read(.subjectID)
            item = read(.item)
            value = read(.value)
            outOf = read(.outOf)
            sitting = read(.sitting)
            date = read(.date)
            end = read(.end)
            text = read(.text)
            name = read(.name)
            year = read(.year)
            term = read(.term)
            credits = read(.credits)
            items = read(.items)
            evaluation = read(.evaluation)
            updateItem = read(.updateItem)
            addItem = read(.addItem)
            removeItem = read(.removeItem)
            self.isMalformed = isMalformed
        }
    }
}

/// What undoing a change puts back.
enum AIUndo: Codable, Equatable {
    case restoreRecord(SubjectRecord)
    case removeRecord(UUID)
    // Only in logs from versions with a timetable.
    case restoreSchedule(ClassSchedule)
    case removeSchedule(UUID)

    var recordID: UUID? {
        switch self {
        case .restoreRecord(let record): record.id
        case .removeRecord(let id): id
        case .restoreSchedule, .removeSchedule: nil
        }
    }
}

/// Why a change couldn't be applied, in English: it's for the AI that asked for it.
struct AIChangeError: Error, Equatable {
    let message: String
}

extension Library {
    /// Applies the change and returns how to undo it, or `nil` when it was already in: another
    /// device applied it and iCloud brought it here before the server heard about it.
    func apply(_ operation: AIOperation) throws(AIChangeError) -> [AIUndo]? {
        let args = operation.args
        guard !args.isMalformed else {
            throw AIChangeError(message: "This version of Grade can't read this change. Updating Grade may help.")
        }
        switch operation.tool {
        case "set_grade": return try setGrade(args)
        case "set_date": return try setDate(args)
        case "set_notes":
            let before = try aiSubject(args)
            guard let text = args.text else { throw AIChangeError(message: "No text.") }
            setAnnotations(text, in: before.id)
            return [.restoreRecord(before)]

        case "add_subject": return try addAISubject(args, operationID: operation.id)

        case "update_item":
            guard let spec = args.updateItem else { throw AIChangeError(message: "Missing item update.") }
            return try editEvaluation(args) { try AIEvaluationEditing.updateItem(spec, on: &$0, session: $1) }

        case "add_item":
            guard let spec = args.addItem else { throw AIChangeError(message: "Missing item to add.") }
            let session = Self.aiSession(args)
            if let id = spec.item.id.flatMap(UUID.init(uuidString:)), try aiSubject(args).root(for: session).hasItem(id: id) {
                return nil
            }
            return try editEvaluation(args) { try AIEvaluationEditing.addItem(spec, on: &$0, session: $1) }

        case "remove_item":
            guard let spec = args.removeItem else { throw AIChangeError(message: "Missing item to remove.") }
            // Gone already is what was asked for.
            if let id = spec.itemID.flatMap(UUID.init(uuidString:)), try !aiSubject(args).root(for: Self.aiSession(args)).hasItem(id: id) {
                return nil
            }
            return try editEvaluation(args) { try AIEvaluationEditing.removeItem(spec, on: &$0, session: $1) }

        case "set_evaluation":
            guard let spec = args.evaluation else { throw AIChangeError(message: "Missing evaluation tree.") }
            return try editEvaluation(args) { try AIEvaluationEditing.setEvaluation(spec, on: &$0, session: $1) }

        default:
            throw AIChangeError(message: "This version of Grade doesn't know '\(operation.tool)'.")
        }
    }

    private func setGrade(_ args: AIOperation.Args) throws(AIChangeError) -> [AIUndo] {
        let before = try aiSubject(args)
        let session = Self.aiSession(args)
        let item = try aiLeaf(args.item, of: before, in: session)
        var entry: GradeEntry?
        if let value = args.value {
            let outOf = args.outOf ?? 10
            guard value.isFinite, value >= 0, outOf.isFinite, outOf > 0 else {
                throw AIChangeError(message: "'\(value)' out of \(outOf) isn't a grade.")
            }
            entry = GradeEntry(value: value, outOf: outOf)
        }
        setEntry(entry, forLeaf: item, in: before.id, session: session)
        return [.restoreRecord(before)]
    }

    private func setDate(_ args: AIOperation.Args) throws(AIChangeError) -> [AIUndo] {
        let before = try aiSubject(args)
        let session = Self.aiSession(args)
        guard session == .ordinary || !before.isSingleGrade else {
            throw AIChangeError(message: "\(before.subject.name) has no extraordinary sitting.")
        }
        let date = try args.date.map(Self.aiDate)
        let end = try date == nil ? nil : args.end.map(Self.aiDate)
        // The final exam's date is the sitting's.
        if let name = args.item {
            let item = try aiLeaf(name, of: before, in: session)
            guard let grade = before.root(for: session).leaf(named: item)?.asGrade else {
                throw AIChangeError(message: "'\(item)' can't have a date.")
            }
            if grade.isFinalExam != true {
                setGradeDate(date, forLeaf: item, in: before.id, session: session)
                setGradeEndDate(end, forLeaf: item, in: before.id, session: session)
                return [.restoreRecord(before)]
            }
        }
        setExamDate(date, for: session, in: before.id)
        setExamEndDate(end, for: session, in: before.id)
        return [.restoreRecord(before)]
    }

    /// The subject takes the change's id: two devices applying it add one subject, not two, and
    /// later changes can point at it before it exists.
    private func addAISubject(_ args: AIOperation.Args, operationID: String) throws(AIChangeError) -> [AIUndo]? {
        guard let name = args.name, let year = args.year else { throw AIChangeError(message: "No name or year.") }
        let id = UUID(uuidString: operationID) ?? UUID()
        guard record(id: id) == nil else { return nil }
        let credits = args.credits ?? 6
        if let evaluation = args.evaluation {
            let root: Node
            do {
                root = try AIEvaluationEditing.buildNode(from: evaluation)
            } catch {
                throw Self.aiError(error)
            }
            addSubject(Subject(name: name, ectsCredits: credits, root: root), id: id, year: year, term: args.term)
        } else if let items = args.items, !items.isEmpty {
            let children = items.map { item in
                WeightedChild(id: item.id ?? UUID(), weight: item.weight, node: .grade(Grade(
                    name: item.name,
                    isFinalExam: item.finalExam ? true : nil,
                    category: item.kind.flatMap(GradeCategory.init(rawValue:)) ?? (item.finalExam ? .exam : nil)
                )))
            }
            let root = Node.group(Group(name: name, combination: .weightedAverage, children: children))
            addSubject(Subject(name: name, ectsCredits: credits, root: root), id: id, year: year, term: args.term)
        } else {
            addSubject(id: id, name: name, ects: credits, year: year, term: args.term)
        }
        return [.removeRecord(id)]
    }

    private func editEvaluation(
        _ args: AIOperation.Args, _ edit: (inout SubjectRecord, Convocatoria) throws -> Void
    ) throws(AIChangeError) -> [AIUndo] {
        let before = try aiSubject(args)
        let session = Self.aiSession(args)
        guard session == .ordinary || !before.isSingleGrade else {
            throw AIChangeError(message: "\(before.subject.name) has no extraordinary sitting.")
        }
        var record = before
        do {
            try edit(&record, session)
        } catch {
            throw Self.aiError(error)
        }
        update(record)
        return [.restoreRecord(before)]
    }

    private func aiSubject(_ args: AIOperation.Args) throws(AIChangeError) -> SubjectRecord {
        guard let id = args.subjectID, let record = record(id: id) else {
            throw AIChangeError(message: "That subject isn't in Grade any more.")
        }
        return record
    }

    /// Grades are kept by name: one for an item renamed or removed meanwhile would be lost unseen.
    private func aiLeaf(_ name: String?, of record: SubjectRecord, in session: Convocatoria) throws(AIChangeError) -> String {
        guard let name else { throw AIChangeError(message: "No item.") }
        guard record.root(for: session).leaf(named: name) != nil else {
            throw AIChangeError(message: "\(record.subject.name) has no '\(name)' any more: its evaluation has changed. Read it again.")
        }
        return name
    }

    private static func aiSession(_ args: AIOperation.Args) -> Convocatoria {
        args.sitting == "extraordinary" ? .extraordinary : .ordinary
    }

    private static func aiError(_ error: any Error) -> AIChangeError {
        AIChangeError(message: (error as? AIEvaluationError)?.message ?? "Grade couldn't apply it.")
    }

    /// "2026-12-18T09:00" in the device's time zone; a day alone is 9:00 that day.
    static func aiDate(_ text: String) throws(AIChangeError) -> Date {
        let parts = text.split(separator: "T", omittingEmptySubsequences: false)
        let day = parts[0].split(separator: "-").compactMap { Int($0) }
        guard day.count == 3 else { throw AIChangeError(message: "Bad date '\(text)'.") }
        var minutes = 9 * 60
        if parts.count == 2 {
            let clock = parts[1].split(separator: ":").compactMap { Int($0) }
            guard clock.count >= 2 else { throw AIChangeError(message: "Bad time '\(text)'.") }
            minutes = clock[0] * 60 + clock[1]
        }
        let calendar = Calendar.current
        guard let date = calendar.date(from: DateComponents(year: day[0], month: day[1], day: day[2])),
              let result = calendar.date(minutes: minutes, on: date) else { throw AIChangeError(message: "Bad date '\(text)'.") }
        return result
    }
}

private extension Node {
    /// Whether some group has a part with this id, or a note of its own has it.
    func hasItem(id: UUID) -> Bool {
        switch self {
        case .grade(let grade): grade.id == id
        case .group(let group): group.children.contains { $0.id == id || $0.node.hasItem(id: id) }
        case .formula(let formula): formula.variables.values.contains { $0.hasItem(id: id) }
        case .alternatives(let alternatives): alternatives.branches.contains { $0.node.hasItem(id: id) }
        case .bonus, .requirement: false
        }
    }
}
