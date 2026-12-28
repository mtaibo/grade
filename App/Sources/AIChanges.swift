import Engine
import Foundation
import Observation

/// Changes an AI asked for through «Conectar con IA» (set a grade, a date, add a
/// subject…): the server checks and queues them, and this applies them to the library the next time
/// the app runs, then reports back. Every applied change is kept in a log with what was there
/// before, so it can be undone from Conectar con IA.
@MainActor @Observable
final class AIChanges {
    struct Operation: Decodable {
        let id: String
        let tool: String
        let args: Args
        let summary: String
        let clientName: String
    }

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

        struct Item: Decodable {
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
            let c = try decoder.container(keyedBy: CodingKeys.self)
            subjectID = try? c.decodeIfPresent(UUID.self, forKey: .subjectID)
            item = try? c.decodeIfPresent(String.self, forKey: .item)
            value = try? c.decodeIfPresent(Double.self, forKey: .value)
            outOf = try? c.decodeIfPresent(Double.self, forKey: .outOf)
            sitting = try? c.decodeIfPresent(String.self, forKey: .sitting)
            date = try? c.decodeIfPresent(String.self, forKey: .date)
            text = try? c.decodeIfPresent(String.self, forKey: .text)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            year = try? c.decodeIfPresent(Int.self, forKey: .year)
            term = try? c.decodeIfPresent(Int.self, forKey: .term)
            credits = try? c.decodeIfPresent(Double.self, forKey: .credits)
            items = try? c.decodeIfPresent([Item].self, forKey: .items)
            evaluation = try? c.decodeIfPresent(AIEvaluationNodeSpec.self, forKey: .evaluation)
            updateItem = try? c.decodeIfPresent(AIUpdateItemSpec.self, forKey: .updateItem)
            addItem = try? c.decodeIfPresent(AIAddItemSpec.self, forKey: .addItem)
            removeItem = try? c.decodeIfPresent(AIRemoveItemSpec.self, forKey: .removeItem)
            end = try? c.decodeIfPresent(String.self, forKey: .end)
        }
    }

    /// What undoing a change puts back.
    enum Undo: Codable, Equatable {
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

    struct Applied: Codable, Identifiable, Equatable {
        let id: String
        let summary: String
        let clientName: String
        let date: Date
        let undo: [Undo]
        /// The subject right after the change, to tell what's been edited since. Absent in older logs.
        var after: SubjectRecord?
        var isUndone = false
    }

    private(set) var log: [Applied] = []
    private(set) var isChecking = false
    /// Called after applying operations, before marking them `applied` on the server, so the
    /// uploaded snapshot already reflects every applied change (no stale reads).
    @ObservationIgnored var onApplied: (() async -> Void)?

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let logURL: URL

    init(library: Library) {
        self.library = library
        let folder = URL.applicationSupportDirectory.appending(path: "AIChanges")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        logURL = folder.appending(path: "log.json")
        if let data = try? Data(contentsOf: logURL), let saved = try? JSONDecoder().decode([Applied].self, from: data) {
            log = saved
        }
    }

    /// Asks the server for changes waiting and applies them, oldest first. Returns how many went in.
    @discardableResult
    func check() async -> Int {
        guard let channel = ChannelKeychain.load(), channel.hasAI, !isChecking, !library.isWaitingForFile else { return 0 }
        isChecking = true
        defer { isChecking = false }
        struct List: Decodable { let operations: [Operation] }
        guard let list: List = try? await GradeServer.request("GET", "/api/operations") else { return 0 }
        guard !list.operations.isEmpty else { return 0 }
        var applied = 0
        var outcomes: [(id: String, status: String, message: String?)] = []
        for operation in list.operations {
            // Idempotency guard: if a previous poll already applied this operation locally
            // before the server ACK succeeded, acknowledge it without applying a second time.
            if log.contains(where: { $0.id == operation.id }) {
                outcomes.append((operation.id, "applied", nil))
                continue
            }
            do {
                let undo = try apply(operation)
                record(Applied(
                    id: operation.id, summary: operation.summary, clientName: operation.clientName, date: .now,
                    undo: undo, after: undo.lazy.compactMap(\.recordID).first.flatMap(library.record(id:))
                ))
                outcomes.append((operation.id, "applied", nil))
                applied += 1
            } catch {
                outcomes.append((operation.id, "failed", (error as? ChangeError)?.message ?? "Grade couldn't apply it."))
            }
        }
        // Publish the fresh snapshot before acknowledging `applied`, so an immediate follow-up
        // read from the AI never sees stale data.
        if applied > 0 {
            await onApplied?()
        }
        struct Body: Encodable { let status: String; let message: String? }
        for outcome in outcomes {
            try? await GradeServer.send(
                "POST", "/api/operations/\(outcome.id)",
                body: try? JSONEncoder().encode(Body(status: outcome.status, message: outcome.message))
            )
        }
        return applied
    }

    /// Whether undoing it would also lose something edited in that subject afterwards.
    func losesLaterEdits(_ change: Applied) -> Bool {
        change.undo.contains { step in
            guard let id = step.recordID, let current = library.record(id: id) else { return false }
            guard let after = change.after else { return true }
            if case .restoreRecord(let before) = step {
                return RecordUndo.undo(before: before, after: after, current: current) == nil
            }
            return current != after
        }
    }

    /// Takes the change back and keeps what's been edited since, unless both touched the same
    /// (`losesLaterEdits`): then the subject goes back whole to how it was.
    func undo(_ change: Applied) {
        guard let index = log.firstIndex(where: { $0.id == change.id }), !log[index].isUndone else { return }
        for step in change.undo.reversed() {
            switch step {
            case .restoreRecord(let record):
                if let current = library.record(id: record.id) {
                    let kept = change.after.flatMap { RecordUndo.undo(before: record, after: $0, current: current) }
                    library.update(kept ?? record)
                }
            case .removeRecord(let id):
                library.deleteSubject(id: id)
            case .restoreSchedule(let schedule):
                library.saveSchedule(schedule)
            case .removeSchedule(let id):
                library.deleteSchedule(id: id)
            }
        }
        log[index].isUndone = true
        save()
    }

    /// «Borrar todos los datos»: the log holds copies of the subjects it changed.
    func forgetAll() {
        log = []
        try? FileManager.default.removeItem(at: logURL)
    }

    private func record(_ change: Applied) {
        log.insert(change, at: 0)
        if log.count > 100 { log.removeLast(log.count - 100) }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(log) { try? data.write(to: logURL, options: .atomic) }
    }

    // MARK: Applying

    struct ChangeError: Error {
        let message: String
    }

    private func apply(_ operation: Operation) throws -> [Undo] {
        let args = operation.args
        switch operation.tool {
        case "set_grade":
            let record = try subject(args)
            let session: Convocatoria = args.sitting == "extraordinary" ? .extraordinary : .ordinary
            guard let item = args.item else { throw ChangeError(message: "No item.") }
            let entry = args.value.map { GradeEntry(value: $0, outOf: args.outOf ?? 10) }
            library.setEntry(entry, forLeaf: item, in: record.id, session: session)
            return [.restoreRecord(record)]

        case "set_date":
            let record = try subject(args)
            let session: Convocatoria = args.sitting == "extraordinary" ? .extraordinary : .ordinary
            let date = try args.date.map(Self.localDate)
            let end = try args.end.map(Self.localDate)
            if let item = args.item {
                let isFinalExam = record.root(for: session).leaf(named: item)?.asGrade?.isFinalExam == true
                if isFinalExam {
                    library.setExamDate(date, for: session, in: record.id)
                    library.setExamEndDate(date == nil ? nil : end, for: session, in: record.id)
                } else {
                    library.setGradeDate(date, forLeaf: item, in: record.id, session: session)
                    library.setGradeEndDate(date == nil ? nil : end, forLeaf: item, in: record.id, session: session)
                }
            } else {
                library.setExamDate(date, for: session, in: record.id)
                library.setExamEndDate(date == nil ? nil : end, for: session, in: record.id)
            }
            return [.restoreRecord(record)]

        case "set_notes":
            let record = try subject(args)
            library.setAnnotations(args.text ?? "", in: record.id)
            return [.restoreRecord(record)]

        case "add_subject":
            guard let name = args.name, let year = args.year else { throw ChangeError(message: "No name or year.") }
            let credits = args.credits ?? 6
            let id: SubjectRecord.ID
            if let evaluation = args.evaluation {
                let root: Node
                do {
                    root = try AIEvaluationEditing.buildNode(from: evaluation)
                } catch let error as AIEvaluationError {
                    throw ChangeError(message: error.message)
                }
                let subject = Subject(name: name, ectsCredits: credits, root: root)
                id = library.addSubject(subject, year: year, term: args.term)
            } else if let items = args.items, !items.isEmpty {
                let children = items.map { item in
                    WeightedChild(weight: item.weight, node: .grade(Grade(
                        name: item.name,
                        isFinalExam: item.finalExam ? true : nil,
                        category: item.kind.flatMap(GradeCategory.init(rawValue:)) ?? (item.finalExam ? .exam : nil)
                    )))
                }
                let subject = Subject(name: name, ectsCredits: credits, root: .group(Group(name: name, combination: .weightedAverage, children: children)))
                id = library.addSubject(subject, year: year, term: args.term)
            } else {
                id = library.addSubject(name: name, ects: credits, year: year, term: args.term)
            }
            return [.removeRecord(id)]

        case "update_item":
            var record = try subject(args)
            let before = record
            let session: Convocatoria = args.sitting == "extraordinary" ? .extraordinary : .ordinary
            guard let spec = args.updateItem else { throw ChangeError(message: "Missing item update.") }
            do {
                try AIEvaluationEditing.updateItem(spec, on: &record, session: session)
            } catch let error as AIEvaluationError {
                throw ChangeError(message: error.message)
            }
            library.update(record)
            return [.restoreRecord(before)]

        case "add_item":
            var record = try subject(args)
            let before = record
            let session: Convocatoria = args.sitting == "extraordinary" ? .extraordinary : .ordinary
            guard let spec = args.addItem else { throw ChangeError(message: "Missing item to add.") }
            do {
                try AIEvaluationEditing.addItem(spec, on: &record, session: session)
            } catch let error as AIEvaluationError {
                throw ChangeError(message: error.message)
            }
            library.update(record)
            return [.restoreRecord(before)]

        case "remove_item":
            var record = try subject(args)
            let before = record
            let session: Convocatoria = args.sitting == "extraordinary" ? .extraordinary : .ordinary
            guard let spec = args.removeItem else { throw ChangeError(message: "Missing item to remove.") }
            do {
                try AIEvaluationEditing.removeItem(spec, on: &record, session: session)
            } catch let error as AIEvaluationError {
                throw ChangeError(message: error.message)
            }
            library.update(record)
            return [.restoreRecord(before)]

        case "set_evaluation":
            var record = try subject(args)
            let before = record
            let session: Convocatoria = args.sitting == "extraordinary" ? .extraordinary : .ordinary
            guard let spec = args.evaluation else { throw ChangeError(message: "Missing evaluation tree.") }
            do {
                try AIEvaluationEditing.setEvaluation(spec, on: &record, session: session)
            } catch let error as AIEvaluationError {
                throw ChangeError(message: error.message)
            }
            library.update(record)
            return [.restoreRecord(before)]

        default:
            throw ChangeError(message: "This version of Grade doesn't know '\(operation.tool)'.")
        }
    }

    private func subject(_ args: Args) throws -> SubjectRecord {
        guard let id = args.subjectID, let record = library.record(id: id) else {
            throw ChangeError(message: "That subject isn't in Grade any more.")
        }
        return record
    }

    /// "2026-12-18T09:00" in the device's time zone; a day alone is 9:00 that day.
    static func localDate(_ text: String) throws -> Date {
        let parts = text.split(separator: "T")
        let day = parts[0].split(separator: "-").compactMap { Int($0) }
        guard day.count == 3 else { throw ChangeError(message: "Bad date '\(text)'.") }
        var minutes = 9 * 60
        if parts.count == 2 {
            let clock = parts[1].split(separator: ":").compactMap { Int($0) }
            guard clock.count >= 2 else { throw ChangeError(message: "Bad time '\(text)'.") }
            minutes = clock[0] * 60 + clock[1]
        }
        let calendar = Calendar.current
        guard let date = calendar.date(from: DateComponents(year: day[0], month: day[1], day: day[2])),
              let result = calendar.date(minutes: minutes, on: date) else { throw ChangeError(message: "Bad date '\(text)'.") }
        return result
    }
}
