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
        var title: String?
        var weekday: Int?
        var start: Int?
        var endMinutes: Int?
        var room: String?
        var label: String?
        var cancelled: Bool?
        var note: String?
        var from: String?

        struct Item: Decodable {
            let name: String
            let weight: Double
            let kind: String?
            let finalExam: Bool
        }

        enum CodingKeys: String, CodingKey {
            case subjectID, item, value, outOf, sitting, date, end, text, name, year, term, credits, items
            case title, weekday, start, room, label, cancelled, note, from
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
            title = try? c.decodeIfPresent(String.self, forKey: .title)
            weekday = try? c.decodeIfPresent(Int.self, forKey: .weekday)
            start = try? c.decodeIfPresent(Int.self, forKey: .start)
            room = try? c.decodeIfPresent(String.self, forKey: .room)
            label = try? c.decodeIfPresent(String.self, forKey: .label)
            cancelled = try? c.decodeIfPresent(Bool.self, forKey: .cancelled)
            note = try? c.decodeIfPresent(String.self, forKey: .note)
            from = try? c.decodeIfPresent(String.self, forKey: .from)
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
        var applied = 0
        for operation in list.operations {
            let outcome: (status: String, message: String?)
            do {
                let undo = try apply(operation)
                record(Applied(id: operation.id, summary: operation.summary, clientName: operation.clientName, date: .now, undo: undo))
                outcome = ("applied", nil)
                applied += 1
            } catch {
                outcome = ("failed", (error as? ChangeError)?.message ?? "Grade couldn't apply it.")
            }
            struct Body: Encodable { let status: String; let message: String? }
            try? await GradeServer.send(
                "POST", "/api/operations/\(operation.id)",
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
                library.setGradeDate(date, forLeaf: item, in: record.id)
                library.setGradeEndDate(date == nil ? nil : end, forLeaf: item, in: record.id)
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
            if let items = args.items, !items.isEmpty {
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

        case "add_class":
            var undo: [Undo] = []
            let schedule: ClassSchedule
            if let current = library.schedule(for: .now) {
                schedule = current
                undo = [.restoreSchedule(current)]
            } else {
                // No timetable yet: one for this term, made the way the Horario tab makes it.
                schedule = ScheduleView.newSchedule(degree: library.degree)
                library.saveSchedule(schedule)
                undo = [.removeSchedule(schedule.id)]
            }
            guard let weekday = args.weekday, let start = args.start, let end = args.endMinutes else {
                throw ChangeError(message: "No day or time.")
            }
            let item = ScheduledClass(
                subjectID: args.subjectID, title: args.title ?? "", label: args.label ?? "",
                weekday: weekday, start: start, end: end, room: args.room ?? ""
            )
            library.updateSchedule(schedule.id) { $0.classes.append(item) }
            return undo

        case "change_class":
            guard let dayText = args.date, let day = try? Self.localDate(dayText) else { throw ChangeError(message: "No date.") }
            let calendar = Calendar.current
            guard let schedule = library.schedules.first(where: { $0.contains(day) }) else {
                throw ChangeError(message: "No timetable covers \(dayText).")
            }
            let weekday = calendar.component(.weekday, from: day)
            let candidates = schedule.classes.filter { matches($0, args) && $0.weekday == weekday && $0.isActive(on: day) }
            guard let item = candidates.first else { throw ChangeError(message: "No class of \(args.title ?? "that subject") on \(dayText).") }
            guard candidates.count == 1 || args.start == nil else { throw ChangeError(message: "Several classes that day: say which by its time.") }
            let occurrenceID = "\(item.id.uuidString)/\(ClassSchedule.dayKey(day))"
            var change = schedule.overrides[occurrenceID] ?? ClassOverride()
            if args.cancelled == true { change.isCancelled = true }
            if let start = args.start { change.start = calendar.date(minutes: start, on: day) }
            if let end = args.endMinutes { change.end = calendar.date(minutes: end, on: day) }
            if let room = args.room { change.room = room }
            if let note = args.note { change.note = note }
            library.updateSchedule(schedule.id) { $0.setOverride(change, for: occurrenceID) }
            return [.restoreSchedule(schedule)]

        case "remove_class":
            guard let schedule = library.schedule(for: .now) else { throw ChangeError(message: "There's no timetable.") }
            let candidates = schedule.classes.filter { matches($0, args) && (args.weekday == nil || $0.weekday == args.weekday) }
            guard !candidates.isEmpty else { throw ChangeError(message: "No class of \(args.title ?? "that subject") in the timetable.") }
            guard candidates.count == 1 else { throw ChangeError(message: "\(candidates.count) classes match: say which by its weekday.") }
            let from = try args.from.map(Self.localDate)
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
