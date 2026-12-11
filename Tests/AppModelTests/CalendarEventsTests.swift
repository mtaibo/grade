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
