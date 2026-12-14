import Foundation

/// A class timetable for a stretch of the year ("1º Cuatrimestre", from 8 September to 23
/// December): the weekly classes, the days without class (holidays) and what changed on single
/// days (a cancelled class, one moved to another time or room).
struct ClassSchedule: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// First and last day with classes, both included (start of day).
    var startDate: Date
    var endDate: Date
    var classes: [ScheduledClass] = []
    var freeDays: [FreePeriod] = []
    /// Single-day changes, by `ClassOccurrence.id`.
    var overrides: [String: ClassOverride] = [:]

    init(id: UUID = UUID(), name: String, startDate: Date, endDate: Date) {
        self.id = id
        self.name = name
        self.startDate = startDate
        self.endDate = endDate
    }

    /// Later fields decode as empty.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        startDate = try container.decode(Date.self, forKey: .startDate)
        endDate = try container.decode(Date.self, forKey: .endDate)
        classes = try container.decodeIfPresent([ScheduledClass].self, forKey: .classes) ?? []
        freeDays = try container.decodeIfPresent([FreePeriod].self, forKey: .freeDays) ?? []
        overrides = try container.decodeIfPresent([String: ClassOverride].self, forKey: .overrides) ?? [:]
    }

    func contains(_ day: Date, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: day)
        return day >= calendar.startOfDay(for: startDate) && day <= calendar.startOfDay(for: endDate)
    }

    /// "2026-11-23": a day as part of an occurrence's id, the same wherever the device is.
    static func dayKey(_ day: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Parses "2026-11-23" into start of day in `calendar`.
    static func day(from key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// One single-day exception resolved back to its class and calendar day, for listing and undoing.
    struct OverrideEntry: Identifiable, Equatable {
        let id: String
        let classID: ScheduledClass.ID
        let day: Date
        let dayKey: String
        let override: ClassOverride
    }

    /// Every single-day exception whose class still exists, sorted by day and planned start time.
    func overrideEntries(calendar: Calendar = .current) -> [OverrideEntry] {
        overrides.compactMap { key, change -> OverrideEntry? in
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2,
                  let classID = UUID(uuidString: parts[0]),
                  scheduledClass(id: classID) != nil,
                  let day = Self.day(from: parts[1], calendar: calendar) else { return nil }
            return OverrideEntry(id: key, classID: classID, day: day, dayKey: parts[1], override: change)
        }
        .sorted { lhs, rhs in
            if lhs.day != rhs.day { return lhs.day < rhs.day }
            let lhsStart = scheduledClass(id: lhs.classID)?.start ?? 0
            let rhsStart = scheduledClass(id: rhs.classID)?.start ?? 0
            return (lhsStart, lhs.id) < (rhsStart, rhs.id)
        }
    }

    /// Every class between two days (both included), cancelled ones too, in time order.
    func occurrences(from first: Date, through last: Date, calendar: Calendar = .current) -> [ClassOccurrence] {
        let start = max(calendar.startOfDay(for: first), calendar.startOfDay(for: startDate))
        let end = min(calendar.startOfDay(for: last), calendar.startOfDay(for: endDate))
        guard start <= end else { return [] }
        var result: [ClassOccurrence] = []
        var day = start
        while day <= end {
            let weekday = calendar.component(.weekday, from: day)
            let free = freeDays.first { $0.contains(day, calendar: calendar) }
            for item in classes where item.weekday == weekday && item.isActive(on: day, calendar: calendar) {
                result.append(occurrence(of: item, on: day, free: free, calendar: calendar))
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result.sorted { ($0.start, $0.classID.uuidString) < ($1.start, $1.classID.uuidString) }
    }

    private func occurrence(of item: ScheduledClass, on day: Date, free: FreePeriod?, calendar: Calendar) -> ClassOccurrence {
        let id = "\(item.id.uuidString)/\(Self.dayKey(day, calendar: calendar))"
        let change = overrides[id]
        let plannedStart = calendar.date(minutes: item.start, on: day) ?? day
        let plannedEnd = calendar.date(minutes: max(item.end, item.start), on: day) ?? day
        let start = change?.start ?? plannedStart
        // Only the start moved: it keeps its length, so it never ends before it begins.
        let end = change?.end ?? (change?.start != nil ? start.addingTimeInterval(plannedEnd.timeIntervalSince(plannedStart)) : plannedEnd)
        return ClassOccurrence(
            id: id,
            classID: item.id,
            scheduleID: self.id,
            day: day,
            start: start,
            end: max(end, start),
            room: change?.room ?? item.room,
            isCancelled: change?.isCancelled ?? false,
            freeDay: free?.name,
            isChanged: change?.start != nil || change?.end != nil || change?.room != nil,
            note: change?.note ?? ""
        )
    }

    func scheduledClass(id: ScheduledClass.ID) -> ScheduledClass? {
        classes.first { $0.id == id }
    }

    /// Changes a class from `day` on, leaving the weeks before as they were: the old one now ends the
    /// day before, and the changed copy starts that day. Single-day changes after it are moved
    /// over to the copy. With `day` on or before the class's first day, it's just replaced.
    mutating func change(_ changed: ScheduledClass, from day: Date, calendar: Calendar = .current) {
        guard let index = classes.firstIndex(where: { $0.id == changed.id }) else {
            classes.append(changed)
            return
        }
        let day = calendar.startOfDay(for: day)
        let old = classes[index]
        let first = max(calendar.startOfDay(for: old.from ?? startDate), calendar.startOfDay(for: startDate))
        guard day > first, let dayBefore = calendar.date(byAdding: .day, value: -1, to: day) else {
            classes[index] = changed
            return
        }
        classes[index].until = dayBefore
        var copy = changed
        copy.id = UUID()
        copy.from = day
        classes.insert(copy, at: index + 1)
        // Overrides for days the copy now covers are dropped: its weekday or time may differ.
        overrides = overrides.filter { key, _ in
            guard key.hasPrefix(old.id.uuidString) else { return true }
            return String(key.dropFirst(old.id.uuidString.count + 1)) < Self.dayKey(day, calendar: calendar)
        }
    }

    /// Removes a class from `day` on (or entirely, if that's before it ever happened).
    mutating func remove(_ id: ScheduledClass.ID, from day: Date? = nil, calendar: Calendar = .current) {
        guard let index = classes.firstIndex(where: { $0.id == id }) else { return }
        let old = classes[index]
        let first = calendar.startOfDay(for: max(old.from ?? startDate, startDate))
        if let day, calendar.startOfDay(for: day) > first, let dayBefore = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: day)) {
            classes[index].until = dayBefore
        } else {
            classes.remove(at: index)
            overrides = overrides.filter { !$0.key.hasPrefix(id.uuidString) }
        }
    }

    mutating func setOverride(_ change: ClassOverride?, for occurrenceID: String) {
        overrides[occurrenceID] = change?.isEmpty == false ? change : nil
    }

    /// The class on now, then the next ones today and on the following days.
    func next(after now: Date, calendar: Calendar = .current) -> ClassOccurrence? {
        guard let horizon = calendar.date(byAdding: .day, value: 14, to: now) else { return nil }
        return occurrences(from: now, through: horizon, calendar: calendar).first { !$0.isCancelled && $0.freeDay == nil && $0.end > now }
    }
}

/// A class every week: a subject (or anything else, with its own title), its type, weekday, time
/// and room. `from`/`until` limit it to part of the schedule, when it changed halfway.
struct ScheduledClass: Codable, Identifiable, Equatable {
    var id = UUID()
    /// The subject it belongs to; `nil` for something that isn't one (tutoring, a club…).
    var subjectID: UUID?
    /// Shown when there's no subject, or when the subject is gone.
    var title: String
    /// "Teoría", "Prácticas", "Seminario"… or empty.
    var label: String = ""
    /// `Calendar`'s weekday: 1 is Sunday, 2 Monday… 7 Saturday.
    var weekday: Int
    /// Minutes from midnight.
    var start: Int
    var end: Int
    var room: String = ""
    var from: Date?
    var until: Date?

    func isActive(on day: Date, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: day)
        if let from, day < calendar.startOfDay(for: from) { return false }
        if let until, day > calendar.startOfDay(for: until) { return false }
        return true
    }

    /// "9:00 – 11:00".
    var timeText: String { "\(AlertOffset.clock(start)) – \(AlertOffset.clock(end))" }

    init(id: UUID = UUID(), subjectID: UUID? = nil, title: String, label: String = "", weekday: Int, start: Int, end: Int, room: String = "", from: Date? = nil, until: Date? = nil) {
        self.id = id
        self.subjectID = subjectID
        self.title = title
        self.label = label
        self.weekday = weekday
        self.start = start
        self.end = end
        self.room = room
        self.from = from
        self.until = until
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        subjectID = try container.decodeIfPresent(UUID.self, forKey: .subjectID)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        weekday = min(max(try container.decodeIfPresent(Int.self, forKey: .weekday) ?? 2, 1), 7)
        start = try container.decodeIfPresent(Int.self, forKey: .start) ?? 9 * 60
        end = try container.decodeIfPresent(Int.self, forKey: .end) ?? 10 * 60
        room = try container.decodeIfPresent(String.self, forKey: .room) ?? ""
        from = try container.decodeIfPresent(Date.self, forKey: .from)
        until = try container.decodeIfPresent(Date.self, forKey: .until)
    }
}

/// Days without class: a holiday, Christmas…
struct FreePeriod: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var start: Date
    var end: Date

    func contains(_ day: Date, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: day)
        return day >= calendar.startOfDay(for: start) && day <= calendar.startOfDay(for: end)
    }
}

/// What changed on one day for one class.
struct ClassOverride: Codable, Equatable {
    var isCancelled = false
    var start: Date?
    var end: Date?
    var room: String?
    var note: String?

    var isEmpty: Bool { !isCancelled && start == nil && end == nil && room == nil && (note ?? "").isEmpty }
}

/// One class on one day, with that day's changes applied.
struct ClassOccurrence: Identifiable, Equatable {
    /// "<class id>/2026-11-23".
    let id: String
    let classID: ScheduledClass.ID
    let scheduleID: ClassSchedule.ID
    let day: Date
    let start: Date
    let end: Date
    let room: String
    /// Left out that day by hand.
    let isCancelled: Bool
    /// The name of the free period it falls in ("Navidad"), if any: no class either.
    let freeDay: String?
    /// Its time or room were changed for that day.
    let isChanged: Bool
    let note: String

    var takesPlace: Bool { !isCancelled && freeDay == nil }
}

extension Library {
    /// The timetable for `day`: the one whose dates hold it, else the next one to start, else the
    /// last one.
    func schedule(for day: Date = .now) -> ClassSchedule? {
        schedules.first { $0.contains(day) }
            ?? schedules.filter { $0.startDate > day }.min { $0.startDate < $1.startDate }
            ?? schedules.max { $0.endDate < $1.endDate }
    }

    /// The subject's name, or the class's own title once the subject is gone.
    func title(of item: ScheduledClass) -> String {
        item.subjectID.flatMap(record(id:))?.subject.name ?? (item.title.isEmpty ? "Clase" : item.title)
    }
}
