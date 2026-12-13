import Engine
import Foundation
import Testing
@testable import AppModel

/// The study's dates as calendar events and as an `.ics` file.
struct CalendarEventsTests {
    @Test func everyDateBecomesAnEvent() {
        let record = AlertsTests.record()
        let events = record.alertableDates.map { CalendarEventSpec(record: record, item: $0) }
        #expect(events.map(\.title) == ["Física · Práctica", "Física · Examen · Ordinaria"])
        // A hand-in is its deadline; an exam lasts an hour.
        #expect(events[0].start == events[0].end)
        #expect(events[1].end.timeIntervalSince(events[1].start) == 3_600)
        // The id survives renaming the note: it's keyed by the note's id.
        var renamed = record
        renamed.subject.root.updateGrades { if $0.name == "Práctica" { $0.name = "Práctica 1" } }
        #expect(renamed.alertableDates.map { CalendarEventSpec(record: renamed, item: $0).id }.sorted() == events.map(\.id).sorted())
    }

    @Test func theFileIsValidICalendar() {
        let record = AlertsTests.record()
        let ics = ICSWriter.ics(record.alertableDates.map { CalendarEventSpec(record: record, item: $0) })
        #expect(ics.hasPrefix("BEGIN:VCALENDAR\r\n"))
        #expect(ics.hasSuffix("END:VCALENDAR\r\n"))
        #expect(ics.components(separatedBy: "BEGIN:VEVENT").count == 3)
        #expect(ics.contains("DTSTART:20261125T080000Z"))
        #expect(ics.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 76 })
        #expect(ICSWriter.escape("a, b; c\nd") == #"a\, b\; c\nd"#)
    }
}

struct CalendarEventKeyTests {
    @Test func eventsCarryTheirKeyInTheirURL() {
        var record = AlertsTests.record()
        record.ordinaryExamDate = AlertsTests.date(day: 25, hour: 9)
        let exam = CalendarEventSpec(record: record, item: record.alertableDates.first { $0.kind == .exam }!)
        #expect(exam.url?.absoluteString.hasPrefix("grade://subject/\(record.id.uuidString)?event=") == true)
        #expect(CalendarEventSpec.key(in: exam.url) == exam.id)

        // The links still open what they opened.
        #expect(exam.url?.host() == "subject")
        #expect(exam.url?.lastPathComponent == record.id.uuidString)

        // Anything else isn't Grade's.
        #expect(CalendarEventSpec.key(in: URL(string: "https://example.com/?event=x")) == nil)
        #expect(CalendarEventSpec.key(in: URL(string: "grade://subject/abc")) == nil)
        #expect(CalendarEventSpec.key(in: nil) == nil)
    }
}

struct CalendarFeedTests {
    @Test func theFeedAsksToBeCheckedHourlyAndLinksEachEvent() {
        var record = AlertsTests.record()
        record.ordinaryExamDate = AlertsTests.date(day: 25, hour: 9)
        let events = record.alertableDates.map { CalendarEventSpec(record: record, item: $0) }
        let feed = ICSWriter.ics(events, name: "Grade", feed: true, colorHex: "#0A84FF")
        #expect(feed.contains("X-WR-CALNAME:Grade\r\n"))
        #expect(feed.contains("REFRESH-INTERVAL;VALUE=DURATION:PT1H\r\n"))
        #expect(feed.contains("X-APPLE-CALENDAR-COLOR:#0A84FF\r\n"))
        #expect(feed.components(separatedBy: "BEGIN:VEVENT").count - 1 == events.count)
        #expect(feed.contains("URL:grade://subject/\(record.id.uuidString)?event="))
        // An export once (not a feed) says nothing about refreshing.
        #expect(!ICSWriter.ics(events).contains("REFRESH-INTERVAL"))
    }

    @Test func theFilterLeavesOutKindsAndSubjects() {
        var record = AlertsTests.record()
        record.ordinaryExamDate = AlertsTests.date(day: 25, hour: 9)
        let events = record.alertableDates.map { CalendarEventSpec(record: record, item: $0) }
        #expect(events.filter(CalendarFilter().includes).count == events.count)
        let noExams = CalendarFilter(hiddenGroups: [CalendarGroup.exams.rawValue])
        #expect(events.filter(noExams.includes).allSatisfy { $0.group != .exams })
        #expect(events.filter(CalendarFilter(hiddenSubjects: [record.id]).includes).isEmpty)
    }
}
