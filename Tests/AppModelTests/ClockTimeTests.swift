import Foundation
import Testing
@testable import AppModel

/// Times of day on the days the clocks change (Spain: 29 March and 25 October 2026, both Sundays).
struct ClockTimeTests {
    static var calendar: Calendar { AlertsTests.calendar }

    static func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func clockTimesHoldWhenTheClocksChange() {
        let spring = Self.calendar.startOfDay(for: Self.at(3, 29, 12))
        let autumn = Self.calendar.startOfDay(for: Self.at(10, 25, 12))
        #expect(Self.calendar.date(minutes: 9 * 60, on: spring) == Self.at(3, 29, 9))
        #expect(Self.calendar.date(minutes: 9 * 60, on: autumn) == Self.at(10, 25, 9))
        #expect(Self.calendar.minutesOfDay(Self.calendar.date(minutes: 20 * 60 + 30, on: autumn)!) == 20 * 60 + 30)
        // 2:30 doesn't exist on 29 March: the next time that does.
        #expect(Self.calendar.date(minutes: 2 * 60 + 30, on: spring) == Self.at(3, 29, 3))
        // 24:00 is the next midnight.
        #expect(Self.calendar.date(minutes: 24 * 60, on: spring) == Self.calendar.startOfDay(for: Self.at(3, 30, 12)))
    }

    @Test func aSundayClassKeepsItsTimeWhenTheClocksChange() {
        var schedule = ClassSchedule(name: "2º Cuatrimestre", startDate: Self.at(3, 1, 0), endDate: Self.at(4, 30, 0))
        schedule.classes = [ScheduledClass(title: "Seminario", weekday: 1, start: 9 * 60, end: 11 * 60)]
        let day = schedule.occurrences(from: Self.at(3, 29, 0), through: Self.at(3, 29, 0), calendar: Self.calendar)
        #expect(day.first?.start == Self.at(3, 29, 9))
        #expect(day.first?.end == Self.at(3, 29, 11))
    }

    @Test func alertsTheDayBeforeKeepTheirTimeWhenTheClocksChange() {
        let exam = Self.at(10, 26, 9)
        #expect(AlertOffset.daysBefore(1, at: 20 * 60).fireDate(for: exam, calendar: Self.calendar) == Self.at(10, 25, 20))
        #expect(AlertOffset.daysBefore(0, at: 8 * 60).fireDate(for: Self.at(3, 29, 10), calendar: Self.calendar) == Self.at(3, 29, 8))
    }

    @Test func aClassMovedLaterThanItsEndKeepsItsLength() {
        var schedule = ClassSchedule(name: "1º", startDate: Self.at(11, 1, 0), endDate: Self.at(12, 31, 0))
        let item = ScheduledClass(title: "Álgebra", weekday: 2, start: 9 * 60, end: 11 * 60)
        schedule.classes = [item]
        let id = "\(item.id.uuidString)/2026-11-23"
        schedule.setOverride(ClassOverride(start: Self.at(11, 23, 12)), for: id)
        let moved = schedule.occurrences(from: Self.at(11, 23, 0), through: Self.at(11, 23, 0), calendar: Self.calendar).first
        #expect(moved?.start == Self.at(11, 23, 12))
        #expect(moved?.end == Self.at(11, 23, 14))
    }
}
