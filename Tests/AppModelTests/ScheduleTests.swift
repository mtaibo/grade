import Engine
import Foundation
import Testing
@testable import AppModel

/// The timetable: weekly classes, holidays, single-day changes and changes from a date on; and
/// dates with an end.
struct ScheduleTests {
    static var calendar: Calendar { AlertsTests.calendar }
    static func day(_ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
    }

    /// 7 Sep – 18 Dec 2026, Álgebra on Mondays 9:00–11:00, Christmas-free stretch on 7–8 Dec.
    static func schedule() -> (ClassSchedule, ScheduledClass) {
        var schedule = ClassSchedule(name: "1º Cuatrimestre", startDate: day(9, 7), endDate: day(12, 18))
        let algebra = ScheduledClass(title: "Álgebra", label: "Teoría", weekday: 2, start: 9 * 60, end: 11 * 60, room: "2.1")
        schedule.classes = [algebra]
        schedule.freeDays = [FreePeriod(name: "Puente", start: day(12, 7), end: day(12, 8))]
        return (schedule, algebra)
    }

    @Test func aWeeklyClassHappensEveryWeek() {
        let (schedule, _) = Self.schedule()
        let all = schedule.occurrences(from: Self.day(9, 1), through: Self.day(12, 31), calendar: Self.calendar)
        #expect(all.count == 15)
        #expect(all.first?.start == Self.calendar.date(from: DateComponents(year: 2026, month: 9, day: 7, hour: 9)))
        #expect(all.filter { $0.freeDay == "Puente" }.count == 1)
        #expect(all.filter(\.takesPlace).count == 14)
    }

    @Test func oneDayCanBeCancelledOrMoved() {
        var (schedule, algebra) = Self.schedule()
        let id = "\(algebra.id.uuidString)/2026-11-23"
        schedule.setOverride(ClassOverride(isCancelled: true), for: id)
        let moved = Self.calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12))!
        schedule.setOverride(ClassOverride(start: moved, end: moved.addingTimeInterval(3_600), room: "Aula 5"), for: "\(algebra.id.uuidString)/2026-11-30")
        let weeks = schedule.occurrences(from: Self.day(11, 23), through: Self.day(11, 30), calendar: Self.calendar)
        #expect(weeks.map(\.isCancelled) == [true, false])
        #expect(weeks[1].start == moved && weeks[1].room == "Aula 5" && weeks[1].isChanged)
        schedule.setOverride(ClassOverride(), for: id)
        #expect(schedule.overrides[id] == nil)
    }

    @Test func aChangeFromADateKeepsTheWeeksBefore() {
        var (schedule, algebra) = Self.schedule()
        var changed = algebra
        changed.weekday = 3
        schedule.change(changed, from: Self.day(11, 2), calendar: Self.calendar)
        #expect(schedule.classes.count == 2)
        let all = schedule.occurrences(from: Self.day(9, 1), through: Self.day(12, 31), calendar: Self.calendar)
        let weekdays = all.map { Self.calendar.component(.weekday, from: $0.day) }
        #expect(weekdays.prefix(8).allSatisfy { $0 == 2 })
        #expect(weekdays.dropFirst(8).allSatisfy { $0 == 3 })
        // From the very start: just replaced.
        var whole = Self.schedule().0
        var replaced = whole.classes[0]
        replaced.weekday = 3
        whole.change(replaced, from: Self.day(9, 1), calendar: Self.calendar)
        #expect(whole.classes.count == 1 && whole.classes[0].weekday == 3)
    }

    @Test func removingFromADateEndsIt() {
        var (schedule, algebra) = Self.schedule()
        schedule.remove(algebra.id, from: Self.day(10, 1), calendar: Self.calendar)
        #expect(schedule.occurrences(from: Self.day(9, 1), through: Self.day(12, 31), calendar: Self.calendar).count == 4)
        schedule.remove(algebra.id, calendar: Self.calendar)
        #expect(schedule.classes.isEmpty)
    }

    @MainActor @Test func classesAndDatesBecomeEvents() {
        let (schedule, _) = Self.schedule()
        let library = Library(simulating: AlertsTests.record(), degree: DegreeSettings())
        library.saveSchedule(schedule)
        let events = library.calendarEvents
        #expect(events.filter { $0.group == .classes }.count == 14)
        #expect(events.first { $0.group == .classes }?.title == "Álgebra · Teoría")
        #expect(events.first { $0.group == .classes }?.location == "2.1")
        #expect(Set(events.map(\.group)) == [.classes, .work, .exams])
    }

    @Test func schedulesSurviveARoundTrip() throws {
        var (schedule, algebra) = Self.schedule()
        schedule.setOverride(ClassOverride(isCancelled: true, note: "Falta el profesor"), for: "\(algebra.id.uuidString)/2026-11-23")
        let decoded = try JSONDecoder().decode(ClassSchedule.self, from: JSONEncoder().encode(schedule))
        #expect(decoded == schedule)
    }

    @Test func overrideEntriesResolveAndSortExceptions() {
        var (schedule, algebra) = Self.schedule()
        let second = ScheduledClass(title: "Física", label: "Prácticas", weekday: 2, start: 12 * 60, end: 14 * 60)
        schedule.classes.append(second)
        schedule.setOverride(ClassOverride(isCancelled: true, note: "Defensa"), for: "\(second.id.uuidString)/2026-11-23")
        schedule.setOverride(ClassOverride(room: "Aula 9"), for: "\(algebra.id.uuidString)/2026-11-23")
        schedule.setOverride(ClassOverride(isCancelled: true), for: "\(algebra.id.uuidString)/2026-11-16")
        // Orphan override for a deleted class is ignored.
        schedule.overrides["\(UUID().uuidString)/2026-11-20"] = ClassOverride(isCancelled: true)

        let entries = schedule.overrideEntries(calendar: Self.calendar)
        #expect(entries.count == 3)
        #expect(entries.map(\.dayKey) == ["2026-11-16", "2026-11-23", "2026-11-23"])
        // Same day sorts by planned start time (Álgebra 9:00 before Física 12:00).
        #expect(entries[1].classID == algebra.id)
        #expect(entries[2].classID == second.id)
        #expect(entries[2].override.note == "Defensa")
    }

    @Test func validityWindowAndClassBoundsRestrictPastAndFutureOccurrences() {
        var schedule = ClassSchedule(name: "Q3", startDate: Self.day(9, 7), endDate: Self.day(12, 20))
        let bounded = ScheduledClass(
            title: "Algoritmos", label: "Prácticas", weekday: 3, start: 12 * 60 + 30, end: 14 * 60 + 30,
            room: "L.0.3", from: Self.day(9, 15), until: Self.day(12, 15)
        )
        schedule.classes = [bounded]

        // Nothing before 2026-09-15 or after 2026-12-15, even when querying the whole year.
        let all = schedule.occurrences(from: Self.day(1, 1), through: Self.day(12, 31), calendar: Self.calendar)
        #expect(all.first.map { ClassSchedule.dayKey($0.day, calendar: Self.calendar) } == "2026-09-15")
        #expect(all.last.map { ClassSchedule.dayKey($0.day, calendar: Self.calendar) } == "2026-12-15")
        #expect(all.count == 14)
    }

    @MainActor @Test func anEndMovesWithItsStart() {
        let record = AlertsTests.record()
        let library = Library(simulating: record, degree: DegreeSettings())
        let start = Self.calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 9))!
        library.setExamEndDate(start.addingTimeInterval(3 * 3_600), for: .ordinary, in: record.id)
        library.setExamDate(start.addingTimeInterval(86_400), for: .ordinary, in: record.id)
        #expect(library.record(id: record.id)?.ordinaryExamEndDate == start.addingTimeInterval(86_400 + 3 * 3_600))
        let event = library.calendarEvents.first { $0.group == .exams }
        let length: TimeInterval? = event.map { $0.end.timeIntervalSince($0.start) }
        #expect(length == 10_800)
        library.setExamDate(nil, for: .ordinary, in: record.id)
        #expect(library.record(id: record.id)?.ordinaryExamEndDate == nil)
        // A note's end, never before its start.
        library.setGradeEndDate(.distantPast, forLeaf: "Práctica", in: record.id)
        let grade = library.record(id: record.id)?.subject.root.grades.first { $0.name == "Práctica" }
        #expect(grade?.endDate == grade?.date)
    }
}
