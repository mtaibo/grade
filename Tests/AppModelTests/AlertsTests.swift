import Engine
import Foundation
import Testing
@testable import AppModel

/// The notifications worked out from a study's dates: defaults, a date's own alerts, muted
/// subjects, graded dates, the grade reminder and the daily summary.
struct AlertsTests {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        return calendar
    }

    /// 18 Nov 2026, 12:00 in Madrid.
    static let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 12))!

    static func date(day: Int, hour: Int, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    /// A lab due on the 20th at 23:59 and the ordinary exam on the 25th at 9:00.
    static func record() -> SubjectRecord {
        var record = SubjectRecord(subject: Subject(name: "Física", ectsCredits: 6, root: .group(Group(name: "Física", combination: .weightedAverage, children: [
            WeightedChild(weight: 0.4, node: .grade(Grade(id: UUID(), name: "Práctica", category: .work, date: date(day: 20, hour: 23, minute: 59)))),
            WeightedChild(weight: 0.6, node: .grade(Grade(name: "Examen", isFinalExam: true))),
        ]))))
        record.ordinaryExamDate = date(day: 25, hour: 9)
        return record
    }

    static func plan(_ record: SubjectRecord, _ preferences: AlertPreferences = AlertPreferences()) -> [PlannedAlert] {
        AlertPlanner.plan([Course(year: 1, subjects: [record])], preferences: preferences, now: now, calendar: calendar)
    }

    @Test func offsetsFireWhereTheySay() {
        let exam = Self.date(day: 25, hour: 9)
        #expect(AlertOffset.minutesBefore(10).fireDate(for: exam, calendar: Self.calendar) == Self.date(day: 25, hour: 8, minute: 50))
        #expect(AlertOffset.minutesBefore(1440).fireDate(for: exam, calendar: Self.calendar) == Self.date(day: 24, hour: 9))
        #expect(AlertOffset.daysBefore(0, at: 7 * 60).fireDate(for: exam, calendar: Self.calendar) == Self.date(day: 25, hour: 7))
        #expect(AlertOffset.daysBefore(1, at: 20 * 60).fireDate(for: exam, calendar: Self.calendar) == Self.date(day: 24, hour: 20))
        #expect(AlertOffset.atTime.fireDate(for: exam, calendar: Self.calendar) == exam)
    }

    @Test func labelsReadNaturally() {
        #expect(AlertOffset.minutesBefore(10).label == "10 minutos antes")
        #expect(AlertOffset.minutesBefore(60).label == "1 hora antes")
        #expect(AlertOffset.minutesBefore(2880).label == "2 días antes")
        #expect(AlertOffset.minutesBefore(10080).label == "1 semana antes")
        #expect(AlertOffset.daysBefore(0, at: 8 * 60).label == "El mismo día a las 8:00")
    }

    @Test func everyDateGetsItsKindsDefaults() {
        let alerts = Self.plan(Self.record())
        let exam = alerts.filter { $0.id.contains("exam.ordinary") && !$0.id.hasSuffix(".grade") }
        #expect(exam.map(\.fireDate) == [Self.date(day: 24, hour: 9), Self.date(day: 25, hour: 8)])
        let lab = alerts.filter { $0.id.contains("grade.") && !$0.id.hasSuffix(".grade") }
        #expect(lab.map(\.fireDate) == [Self.date(day: 19, hour: 18), Self.date(day: 20, hour: 21, minute: 59)])
        #expect(alerts == alerts.sorted { $0.fireDate < $1.fireDate })
    }

    @Test func aDatesOwnAlertsReplaceTheDefaults() {
        var record = Self.record()
        record.setAlert(DateAlert(mode: .custom, offsets: [.minutesBefore(10)]), for: SubjectRecord.alertKey(for: .ordinary))
        let exam = Self.plan(record).filter { $0.id.contains("exam.ordinary") && !$0.id.hasSuffix(".grade") }
        #expect(exam.map(\.fireDate) == [Self.date(day: 25, hour: 8, minute: 50)])
        #expect(exam.first?.body == "Empieza en 10 minutos. ¡Mucha suerte!")
        #expect(exam.first?.title == "Física")
        #expect(exam.first?.subtitle == "Examen · Ordinaria")
    }

    @Test func offAndMutedMeanNothing() {
        var record = Self.record()
        record.setAlert(DateAlert(mode: .off), for: SubjectRecord.alertKey(for: .ordinary))
        #expect(!Self.plan(record).contains { $0.id.contains("exam.ordinary") })
        record.mutesAlerts = true
        #expect(Self.plan(record).isEmpty)
        var off = AlertPreferences()
        off.isEnabled = false
        #expect(Self.plan(Self.record(), off).isEmpty)
    }

    @Test func aGradedDateIsLeftAlone() {
        var record = Self.record()
        record.entries["Práctica"] = GradeEntry(value: 8, outOf: 10)
        #expect(!Self.plan(record).contains { $0.subtitle.contains("Práctica") })
    }

    @Test func aPastDateWithoutItsGradeGetsAReminder() {
        var record = Self.record()
        record.subject.root.setDate(Self.date(day: 17, hour: 10), forLeaf: "Práctica")
        let reminder = Self.plan(record).first { $0.id.hasSuffix(".grade") }
        #expect(reminder?.fireDate == Self.date(day: 18, hour: 19))
        #expect(reminder?.title == "Física")
        #expect(reminder?.subtitle == "¿Ya tienes la nota de Práctica?")
    }

    @Test func theDailySummaryListsTheDay() {
        var preferences = AlertPreferences()
        preferences.dailySummary = true
        let summary = Self.plan(Self.record(), preferences).filter { $0.id.hasPrefix("alert.summary") }
        #expect(summary.map(\.fireDate) == [Self.date(day: 20, hour: 8), Self.date(day: 25, hour: 8)])
        #expect(summary.first?.body == "Práctica (Física) a las 23:59")
    }

    @Test func theRelativeDayIsInSpanish() {
        let fire = Self.date(day: 18, hour: 12)
        #expect(AlertPlanner.relative(Self.date(day: 19, hour: 9), from: fire, calendar: Self.calendar) == "mañana a las 9:00")
        #expect(AlertPlanner.relative(Self.date(day: 18, hour: 13), from: fire, calendar: Self.calendar) == "en 1 hora")
        #expect(AlertPlanner.relative(Self.date(day: 20, hour: 9), from: fire, calendar: Self.calendar) == "el viernes a las 9:00")
    }

    @Test func noMoreThanIOSKeeps() {
        var record = Self.record()
        record.setAlert(DateAlert(mode: .custom, offsets: AlertOffset.presets), for: SubjectRecord.alertKey(for: .ordinary))
        let records = (0..<10).map { _ in var copy = record; copy.id = UUID(); return copy }
        #expect(AlertPlanner.plan([Course(year: 1, subjects: records)], preferences: AlertPreferences(), now: Self.now, calendar: Self.calendar).count == AlertPlanner.limit)
    }

    @Test func alertsSurviveARoundTrip() throws {
        var record = Self.record()
        record.setAlert(DateAlert(mode: .custom, offsets: [.daysBefore(2, at: 600), .atTime]), for: SubjectRecord.alertKey(for: .ordinary))
        record.mutesAlerts = true
        let decoded = try JSONDecoder().decode(SubjectRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded == record)
    }
}
