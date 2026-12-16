import Engine
import Foundation
import Observation

/// Changes an AI asked for through «Conectar con IA» (set a grade, a date, add a subject or a
/// class…): the server checks and queues them, and this applies them to the library the next time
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
        var scheduleID: UUID?
        var create: Bool?
        var item: String?
        var value: Double?
        var outOf: Double?
        var sitting: String?
        var date: String?
        var end: String?
        var startDate: String?
        var endDate: String?
        var text: String?
        var name: String?
        var year: Int?
        var term: Int?
        var credits: Double?
        var items: [Item]?
        var freeDays: [FreeDayArg]?
        var title: String?
        var weekday: Int?
        var start: Int?
        var endMinutes: Int?
        var originalStart: Int?
        var room: String?
        var label: String?
        var cancelled: Bool?
        var reset: Bool?
        var note: String?
        var from: String?
        var until: String?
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

        struct FreeDayArg: Decodable {
            let name: String?
            let start: String
            let end: String?
        }

        enum CodingKeys: String, CodingKey {
            case subjectID, scheduleID, create, item, value, outOf, sitting, date, end, startDate, endDate
            case text, name, year, term, credits, items, freeDays
            case title, weekday, start, originalStart, room, label, cancelled, reset, note, from, until
            case evaluation, updateItem, addItem, removeItem
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            subjectID = try? c.decodeIfPresent(UUID.self, forKey: .subjectID)
            scheduleID = try? c.decodeIfPresent(UUID.self, forKey: .scheduleID)
            create = try? c.decodeIfPresent(Bool.self, forKey: .create)
            item = try? c.decodeIfPresent(String.self, forKey: .item)
            value = try? c.decodeIfPresent(Double.self, forKey: .value)
            outOf = try? c.decodeIfPresent(Double.self, forKey: .outOf)
            sitting = try? c.decodeIfPresent(String.self, forKey: .sitting)
            date = try? c.decodeIfPresent(String.self, forKey: .date)
            startDate = try? c.decodeIfPresent(String.self, forKey: .startDate)
            endDate = try? c.decodeIfPresent(String.self, forKey: .endDate)
            text = try? c.decodeIfPresent(String.self, forKey: .text)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            year = try? c.decodeIfPresent(Int.self, forKey: .year)
            term = try? c.decodeIfPresent(Int.self, forKey: .term)
            credits = try? c.decodeIfPresent(Double.self, forKey: .credits)
            items = try? c.decodeIfPresent([Item].self, forKey: .items)
            freeDays = try? c.decodeIfPresent([FreeDayArg].self, forKey: .freeDays)
            title = try? c.decodeIfPresent(String.self, forKey: .title)
            weekday = try? c.decodeIfPresent(Int.self, forKey: .weekday)
            start = try? c.decodeIfPresent(Int.self, forKey: .start)
            originalStart = try? c.decodeIfPresent(Int.self, forKey: .originalStart)
            room = try? c.decodeIfPresent(String.self, forKey: .room)
            label = try? c.decodeIfPresent(String.self, forKey: .label)
            cancelled = try? c.decodeIfPresent(Bool.self, forKey: .cancelled)
            reset = try? c.decodeIfPresent(Bool.self, forKey: .reset)
            note = try? c.decodeIfPresent(String.self, forKey: .note)
            from = try? c.decodeIfPresent(String.self, forKey: .from)
            until = try? c.decodeIfPresent(String.self, forKey: .until)
            evaluation = try? c.decodeIfPresent(AIEvaluationNodeSpec.self, forKey: .evaluation)
            updateItem = try? c.decodeIfPresent(AIUpdateItemSpec.self, forKey: .updateItem)
            addItem = try? c.decodeIfPresent(AIAddItemSpec.self, forKey: .addItem)
            removeItem = try? c.decodeIfPresent(AIRemoveItemSpec.self, forKey: .removeItem)
            // `end` is a date for set_date and minutes for the class tools.
            if let minutes = try? c.decodeIfPresent(Int.self, forKey: .end) {
                endMinutes = minutes
            } else {
                end = try? c.decodeIfPresent(String.self, forKey: .end)
            }
        }
    }

    /// What undoing a change puts back.
    enum Undo: Codable, Equatable {
        case restoreRecord(SubjectRecord)
        case removeRecord(UUID)
        case restoreSchedule(ClassSchedule)
        case removeSchedule(UUID)
    }

    struct Applied: Codable, Identifiable, Equatable {
        let id: String
        let summary: String
        let clientName: String
        let date: Date
        let undo: [Undo]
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
                record(Applied(id: operation.id, summary: operation.summary, clientName: operation.clientName, date: .now, undo: undo))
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

    /// Puts back what was there before the change.
    func undo(_ change: Applied) {
        guard let index = log.firstIndex(where: { $0.id == change.id }), !log[index].isUndone else { return }
        for step in change.undo.reversed() {
            switch step {
            case .restoreRecord(let record):
                if library.record(id: record.id) != nil {
                    library.update(record)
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

        case "set_schedule":
            let calendar = Calendar.current
            let existing: ClassSchedule? = args.create == true
                ? nil
                : (args.scheduleID.flatMap { id in library.schedules.first { $0.id == id } } ?? library.schedule(for: .now))
            let freePeriods: [FreePeriod]? = try args.freeDays?.map { entry in
                let start = try Self.localDay(entry.start)
                let end = try entry.end.map(Self.localDay) ?? start
                guard end >= start else { throw ChangeError(message: "Free period end is before start.") }
                return FreePeriod(name: entry.name ?? "", start: start, end: end)
            }
            if var updated = existing {
                let before = updated
                if let name = args.name { updated.name = name }
                if let startText = args.startDate { updated.startDate = try Self.localDay(startText) }
                if let endText = args.endDate { updated.endDate = try Self.localDay(endText) }
                guard calendar.startOfDay(for: updated.endDate) >= calendar.startOfDay(for: updated.startDate) else {
                    throw ChangeError(message: "Schedule end_date must be on or after start_date.")
                }
                if let freePeriods { updated.freeDays = freePeriods }
                library.saveSchedule(updated)
                return [.restoreSchedule(before)]
            } else {
                guard let startText = args.startDate, let endText = args.endDate else {
                    throw ChangeError(message: "Creating a timetable requires start_date and end_date.")
                }
                let start = try Self.localDay(startText)
                let end = try Self.localDay(endText)
                guard end >= start else { throw ChangeError(message: "Schedule end_date must be on or after start_date.") }
                var made = ClassSchedule(
                    name: (args.name?.isEmpty == false ? args.name! : (library.degree.termName.isEmpty ? "Horario" : library.degree.termName)),
                    startDate: start,
                    endDate: end
                )
                if let freePeriods { made.freeDays = freePeriods }
                library.saveSchedule(made)
                return [.removeSchedule(made.id)]
            }

        case "add_class":
            let from = try args.from.map(Self.localDay)
            let until = try args.until.map(Self.localDay)
            if let from, let until, until < from {
                throw ChangeError(message: "'until' must be on or after 'from'.")
            }
            var undo: [Undo] = []
            let schedule: ClassSchedule
            if let id = args.scheduleID {
                guard let matched = library.schedules.first(where: { $0.id == id }) else {
                    throw ChangeError(message: "That timetable isn't in Grade any more.")
                }
                schedule = matched
                undo = [.restoreSchedule(matched)]
            } else if let current = library.schedule(for: .now) {
                schedule = current
                undo = [.restoreSchedule(current)]
            } else {
                // No timetable yet: use the class's bounds if given, otherwise default like Horario.
                var made = ScheduleView.newSchedule(degree: library.degree)
                if let from { made.startDate = from }
                if let until { made.endDate = max(until, made.startDate) }
                schedule = made
                library.saveSchedule(schedule)
                undo = [.removeSchedule(schedule.id)]
            }
            guard let weekday = args.weekday, let start = args.start, let end = args.endMinutes else {
                throw ChangeError(message: "No day or time.")
            }
            let item = ScheduledClass(
                subjectID: args.subjectID, title: args.title ?? "", label: args.label ?? "",
                weekday: weekday, start: start, end: end, room: args.room ?? "",
                from: from, until: until
            )
            library.updateSchedule(schedule.id) { $0.classes.append(item) }
            return undo

        case "change_class":
            guard let dayText = args.date, let day = try? Self.localDay(dayText) else { throw ChangeError(message: "No date.") }
            let calendar = Calendar.current
            guard let schedule = library.schedules.first(where: { $0.contains(day) }) else {
                throw ChangeError(message: "No timetable covers \(dayText).")
            }
            let weekday = calendar.component(.weekday, from: day)
            let candidates = schedule.classes.filter { item in
                matches(item, args)
                    && item.weekday == weekday
                    && item.isActive(on: day)
                    && (args.label == nil || matchesLabel(item.label, args.label!))
                    && (args.originalStart == nil || item.start == args.originalStart)
            }
            guard let item = candidates.first else { throw ChangeError(message: "No class of \(args.title ?? "that subject") on \(dayText).") }
            guard candidates.count == 1 else {
                throw ChangeError(message: "Several classes of \(args.title ?? "that subject") on \(dayText): say which with 'type' or 'original_start'.")
            }
            let occurrenceID = "\(item.id.uuidString)/\(ClassSchedule.dayKey(day))"
            if args.reset == true {
                library.updateSchedule(schedule.id) { $0.setOverride(nil, for: occurrenceID) }
                return [.restoreSchedule(schedule)]
            }
            var change = schedule.overrides[occurrenceID] ?? ClassOverride()
            if let cancelled = args.cancelled { change.isCancelled = cancelled }
            if let start = args.start { change.start = calendar.date(minutes: start, on: day) }
            if let end = args.endMinutes { change.end = calendar.date(minutes: end, on: day) }
            if let room = args.room { change.room = room.isEmpty ? nil : room }
            if let note = args.note { change.note = note.isEmpty ? nil : note }
            library.updateSchedule(schedule.id) { $0.setOverride(change, for: occurrenceID) }
            return [.restoreSchedule(schedule)]

        case "remove_class":
            let schedule: ClassSchedule
            if let id = args.scheduleID {
                guard let matched = library.schedules.first(where: { $0.id == id }) else {
                    throw ChangeError(message: "That timetable isn't in Grade any more.")
                }
                schedule = matched
            } else if let current = library.schedule(for: .now) {
                schedule = current
            } else {
                throw ChangeError(message: "There's no timetable.")
            }
            let candidates = schedule.classes.filter { item in
                matches(item, args)
                    && (args.weekday == nil || item.weekday == args.weekday)
                    && (args.label == nil || matchesLabel(item.label, args.label!))
                    && (args.start == nil || item.start == args.start)
            }
            guard !candidates.isEmpty else { throw ChangeError(message: "No class of \(args.title ?? "that subject") in the timetable.") }
            guard candidates.count == 1 else {
                throw ChangeError(message: "\(candidates.count) classes match: say which by its weekday, type or start time.")
            }
            let from = try args.from.map(Self.localDay)
            library.updateSchedule(schedule.id) { $0.remove(candidates[0].id, from: from) }
            return [.restoreSchedule(schedule)]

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

    private func matches(_ item: ScheduledClass, _ args: Args) -> Bool {
        if let id = args.subjectID { return item.subjectID == id }
        return library.title(of: item).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            == (args.title ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private func matchesLabel(_ actual: String, _ query: String) -> Bool {
        actual.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            == query.trimmingCharacters(in: .whitespaces).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// "2026-09-07" as start of day in the device's time zone.
    static func localDay(_ text: String) throws -> Date {
        let dayPart = text.split(separator: "T").first.map(String.init) ?? text
        let parts = dayPart.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
            throw ChangeError(message: "Bad date '\(text)'.")
        }
        return Calendar.current.startOfDay(for: date)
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
