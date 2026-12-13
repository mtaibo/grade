import Engine
import Foundation

/// One date of the study as a calendar event, for Calendario's sync and for the `.ics` export.
struct CalendarEventSpec: Equatable, Identifiable {
    /// Stable across edits: the subject's id and the date's alert key.
    let id: String
    let title: String
    let notes: String
    let start: Date
    let end: Date
    var location = ""
    /// Which calendar it goes to (see `CalendarGroup`).
    let group: CalendarGroup
    let recordID: SubjectRecord.ID?

    /// "Álgebra · Examen final · Ordinaria", until its end if it has one; otherwise an exam lasts
    /// an hour and a hand-in is a moment, at its deadline.
    init(record: SubjectRecord, item: AlertableDate) {
        id = "\(record.id.uuidString)/\(item.key)"
        title = "\(record.subject.name) · \(item.title)"
        notes = "\(item.kind.eventName) de \(record.subject.name). Añadido por Grade: cámbialo allí y se actualiza aquí."
        start = item.date
        end = item.end.map { max($0, item.date) } ?? (item.kind == .work ? item.date : item.date.addingTimeInterval(3_600))
        group = CalendarGroup(item.kind)
        recordID = record.id
    }

    /// "Álgebra · Teoría", in its room.
    init(occurrence: ClassOccurrence, item: ScheduledClass, title: String) {
        id = "class/\(occurrence.id)"
        self.title = item.label.isEmpty ? title : "\(title) · \(item.label)"
        notes = (occurrence.note.isEmpty ? "" : occurrence.note + "\n") + "Clase de tu horario en Grade: cámbiala allí y se actualiza aquí."
        start = occurrence.start
        end = occurrence.end
        location = occurrence.room
        group = .classes
        recordID = item.subjectID
    }

    /// Opens the subject (or the timetable) in Grade, and carries the event's `id`: that's how Grade
    /// finds its own events again even when Calendario changes their identifier, after a reinstall
    /// or on a new iPhone, and never mistakes someone else's event for one of its own.
    var url: URL? {
        var components = URLComponents()
        components.scheme = "grade"
        if let recordID {
            components.host = "subject"
            components.path = "/\(recordID.uuidString)"
        } else {
            components.host = "schedule"
        }
        components.queryItems = [URLQueryItem(name: "event", value: id)]
        return components.url
    }

    /// The `id` an event made by Grade carries in its URL; `nil` for any other event.
    static func key(in url: URL?) -> String? {
        guard let url, url.scheme == "grade",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        return items.first { $0.name == "event" }?.value
    }
}

/// What the subscribable calendar leaves out: whole kinds and single subjects.
struct CalendarFilter: Codable, Equatable {
    var hiddenGroups: Set<String> = []
    var hiddenSubjects: Set<UUID> = []

    func includes(_ event: CalendarEventSpec) -> Bool {
        !hiddenGroups.contains(event.group.rawValue) && !(event.recordID.map(hiddenSubjects.contains) ?? false)
    }
}

/// The kinds of event Grade puts in calendars, each of which can go to its own calendar.
enum CalendarGroup: String, CaseIterable, Codable, Identifiable {
    case exams, quizzes, work, other, classes

    var id: Self { self }

    init(_ kind: GradeCategory) {
        switch kind {
        case .exam: self = .exams
        case .quiz: self = .quizzes
        case .work: self = .work
        case .other: self = .other
        }
    }

    var title: String {
        switch self {
        case .exams: "Exámenes"
        case .quizzes: "Controles"
        case .work: "Trabajos y entregas"
        case .other: "Otras fechas"
        case .classes: "Clases"
        }
    }

    var symbol: String {
        switch self {
        case .exams: "pencil.and.list.clipboard"
        case .quizzes: "checklist"
        case .work: "doc.text"
        case .other: "calendar"
        case .classes: "clock"
        }
    }
}

extension GradeCategory {
    var eventName: String {
        switch self {
        case .work: "Entrega"
        case .quiz: "Control"
        case .exam: "Examen"
        case .other: "Fecha"
        }
    }
}

extension Library {
    /// Every date of the current study and every class of its timetables that takes place, as events.
    var calendarEvents: [CalendarEventSpec] {
        let dates = courses.flatMap(\.subjects).flatMap { record in
            record.alertableDates.map { CalendarEventSpec(record: record, item: $0) }
        }
        let classes = schedules.flatMap { schedule in
            schedule.occurrences(from: schedule.startDate, through: schedule.endDate)
                .filter(\.takesPlace)
                .compactMap { occurrence in
                    schedule.scheduledClass(id: occurrence.classID).map {
                        CalendarEventSpec(occurrence: occurrence, item: $0, title: title(of: $0))
                    }
                }
        }
        return (dates + classes).sorted { $0.start < $1.start }
    }
}

/// An iCalendar file (RFC 5545) with the study's dates: Google Calendar, Notion Calendar, Outlook
/// or any other calendar can import it.
enum ICSWriter {
    /// `feed`: for the subscribable calendar, which calendar apps poll: asks them to check every
    /// hour, and names it «Grade» with the app's colour.
    static func ics(_ events: [CalendarEventSpec], name: String = "Grade", now: Date = .now, feed: Bool = false, colorHex: String? = nil) -> String {
        var lines = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Miguel Taibo//Grade//ES",
            "CALSCALE:GREGORIAN",
            "METHOD:PUBLISH",
            "X-WR-CALNAME:\(escape(name))",
        ]
        if feed {
            lines += [
                "X-WR-CALDESC:\(escape("Tus fechas y clases de Grade. Se cambian en la app."))",
                "REFRESH-INTERVAL;VALUE=DURATION:PT1H",
                "X-PUBLISHED-TTL:PT1H",
            ]
            if let colorHex { lines.append("X-APPLE-CALENDAR-COLOR:\(colorHex)") }
        }
        for event in events {
            lines += [
                "BEGIN:VEVENT",
                "UID:\(event.id.replacingOccurrences(of: "/", with: "-"))@grade.migueltaibo.com",
                "DTSTAMP:\(stamp(now))",
                "DTSTART:\(stamp(event.start))",
                "DTEND:\(stamp(event.end))",
                "SUMMARY:\(escape(event.title))",
                "DESCRIPTION:\(escape(event.notes))",
                "LOCATION:\(escape(event.location))",
            ]
            if let url = event.url { lines.append("URL:\(url.absoluteString)") }
            lines += [
                "END:VEVENT",
            ]
        }
        lines.append("END:VCALENDAR")
        return lines.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    /// UTC, "20261125T080000Z".
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Lines longer than 75 bytes go on as continuation lines starting with a space.
    static func fold(_ line: String) -> String {
        var result = ""
        var current = ""
        for character in line {
            if (current + String(character)).utf8.count > 75 {
                result += current + "\r\n "
                current = ""
            }
            current.append(character)
        }
        return result + current
    }
}
