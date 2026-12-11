import Engine
import Foundation

/// When an alert goes off, relative to the date it's for.
enum AlertOffset: Codable, Hashable, Identifiable {
    /// Right when it starts (or is due).
    case atTime
    /// So many minutes before: 10 minutes, an hour (60), a day (1440), a week (10080)…
    case minutesBefore(Int)
    /// So many days before (0 = the same day), at a time of day, in minutes from midnight:
    /// "el mismo día a las 8:00", "1 día antes a las 20:00".
    case daysBefore(Int, at: Int)

    var id: String {
        switch self {
        case .atTime: "at"
        case .minutesBefore(let minutes): "m\(minutes)"
        case .daysBefore(let days, let time): "d\(days)@\(time)"
        }
    }

    /// The ones offered with a tick, in the order they're listed: the rest come from «Personalizado».
    static let presets: [AlertOffset] = [
        .atTime, .minutesBefore(10), .minutesBefore(30), .minutesBefore(60), .minutesBefore(120),
        .daysBefore(0, at: 8 * 60), .minutesBefore(1440), .daysBefore(1, at: 20 * 60), .minutesBefore(2880), .minutesBefore(10080),
    ]

    func fireDate(for date: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .atTime:
            return date
        case .minutesBefore(let minutes):
            return date.addingTimeInterval(-Double(max(minutes, 0)) * 60)
        case .daysBefore(let days, let time):
            guard let day = calendar.date(byAdding: .day, value: -max(days, 0), to: calendar.startOfDay(for: date)) else { return nil }
            return calendar.date(byAdding: .minute, value: min(max(time, 0), 24 * 60 - 1), to: day)
        }
    }

    /// Roughly how long before the date it goes off, to list the earliest first.
    var leadTime: Double {
        switch self {
        case .atTime: 0
        case .minutesBefore(let minutes): Double(minutes) * 60
        // Halfway through a day, so «el mismo día a las 8:00» sorts between «2 horas» and «1 día».
        case .daysBefore(let days, let time): Double(days) * 86_400 + Double(12 * 60 - time) * 60
        }
    }

    var label: String {
        switch self {
        case .atTime:
            return "A la hora"
        case .minutesBefore(let minutes):
            return "\(Self.duration(minutes)) antes"
        case .daysBefore(0, let time):
            return "El mismo día a las \(Self.clock(time))"
        case .daysBefore(1, let time):
            return "El día antes a las \(Self.clock(time))"
        case .daysBefore(let days, let time):
            return "\(days) días antes a las \(Self.clock(time))"
        }
    }

    /// "10 minutos", "1 hora", "2 días", "1 semana".
    static func duration(_ minutes: Int) -> String {
        func plural(_ count: Int, _ one: String, _ many: String) -> String { "\(count) \(count == 1 ? one : many)" }
        if minutes > 0, minutes % 10_080 == 0 { return plural(minutes / 10_080, "semana", "semanas") }
        if minutes > 0, minutes % 1_440 == 0 { return plural(minutes / 1_440, "día", "días") }
        if minutes > 0, minutes % 60 == 0 { return plural(minutes / 60, "hora", "horas") }
        return plural(minutes, "minuto", "minutos")
    }

    /// Minutes from midnight as "8:00".
    static func clock(_ minutes: Int) -> String {
        String(format: "%d:%02d", minutes / 60, minutes % 60)
    }
}

/// What one date of a subject does about alerts.
struct DateAlert: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        /// Whatever Cuenta → Alertas says for its kind.
        case standard
        /// Its own list.
        case custom
        /// No alerts at all, the reminder to write the grade down included.
        case off
    }

    var mode = Mode.standard
    var offsets: [AlertOffset] = []

    static let standard = DateAlert()
}

/// A date of a subject that can have alerts: an exam sitting or a dated note.
struct AlertableDate: Identifiable, Equatable {
    /// "exam.ordinary", "exam.extraordinary" or "grade.<note id, or name for notes without one>".
    let key: String
    let title: String
    let date: Date
    /// When it ends, if it lasts.
    var end: Date? = nil
    let kind: GradeCategory
    /// Its grade is in: nothing left to remind about.
    let isGraded: Bool

    var id: String { key }
}

extension SubjectRecord {
    static func alertKey(for session: Convocatoria) -> String { "exam.\(session.rawValue)" }

    static func alertKey(for grade: Grade) -> String { "grade.\(grade.id?.uuidString ?? grade.name)" }

    /// Every date the subject has, the calendar's: each sitting's exam and every other dated note of
    /// both sittings' evaluations, once each.
    var alertableDates: [AlertableDate] {
        let trees = [subject.root] + (extraordinaryRoot.map { [$0] } ?? [])
        var seen: Set<String> = []
        let notes: [AlertableDate] = trees.flatMap(\.grades)
            .filter { $0.isFinalExam != true && $0.date != nil && seen.insert($0.name).inserted }
            .map { grade in
                AlertableDate(
                    key: Self.alertKey(for: grade),
                    title: grade.name,
                    date: grade.date ?? .distantPast,
                    end: grade.endDate,
                    kind: grade.kind,
                    isGraded: entries[grade.name] != nil || extraordinaryEntries[grade.name] != nil
                )
            }
        let examTitle = subject.root.examTitle ?? "Examen"
        let exams: [AlertableDate] = Convocatoria.allCases.compactMap { session in
            guard let date = examDate(for: session) else { return nil }
            let leaves = root(for: session).grades.filter { $0.isFinalExam == true }.map(\.name)
            let entries = entries(for: session)
            return AlertableDate(
                key: Self.alertKey(for: session),
                title: "\(examTitle) · \(session.label)",
                date: date,
                end: examEndDate(for: session),
                kind: .exam,
                isGraded: !leaves.isEmpty && leaves.allSatisfy { entries[$0] != nil }
            )
        }
        return (exams + notes).sorted { $0.date < $1.date }
    }

    /// What a date does about alerts. A note's is found by its id, or by its name if it was set
    /// before the note had one.
    func alert(for key: String) -> DateAlert {
        if let alert = alerts[key] { return alert }
        if key.hasPrefix("grade."), let grade = subject.root.grades.first(where: { Self.alertKey(for: $0) == key }) {
            return alerts["grade.\(grade.name)"] ?? .standard
        }
        return .standard
    }

    mutating func setAlert(_ alert: DateAlert, for key: String) {
        if key.hasPrefix("grade."), let grade = subject.root.grades.first(where: { Self.alertKey(for: $0) == key }) {
            alerts["grade.\(grade.name)"] = nil
        }
        alerts[key] = alert == .standard ? nil : alert
    }
}

/// Cuenta → Alertas: what every date gets unless it says otherwise, and the extra reminders. Kept
/// on this device, like the other preferences: notifications are per device.
struct AlertPreferences: Codable, Equatable {
    var isEnabled = true
    /// By `GradeCategory` raw value.
    var defaults: [String: [AlertOffset]] = [
        GradeCategory.exam.rawValue: [.minutesBefore(1440), .minutesBefore(60)],
        GradeCategory.quiz.rawValue: [.minutesBefore(1440)],
        GradeCategory.work.rawValue: [.daysBefore(1, at: 18 * 60), .minutesBefore(120)],
        GradeCategory.other.rawValue: [],
    ]
    /// A morning note on each day with something on it.
    var dailySummary = false
    var dailySummaryTime = 8 * 60
    /// Once a date has gone by without its grade, a reminder to write it down.
    var gradeReminder = true
    var gradeReminderDays = 1
    var gradeReminderTime = 19 * 60

    static let storageKey = "alertPreferences"

    func offsets(for kind: GradeCategory) -> [AlertOffset] {
        defaults[kind.rawValue] ?? []
    }

    /// What a date ends up with, its own setting and the defaults together.
    func offsets(for alert: DateAlert, kind: GradeCategory) -> [AlertOffset] {
        switch alert.mode {
        case .standard: offsets(for: kind)
        case .custom: alert.offsets
        case .off: []
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> AlertPreferences {
        guard let data = defaults.data(forKey: storageKey),
              let preferences = try? JSONDecoder().decode(AlertPreferences.self, from: data) else { return AlertPreferences() }
        return preferences
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.storageKey) }
    }

    /// Fields added later decode as their defaults.
    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fresh = AlertPreferences()
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? fresh.isEnabled
        defaults = try container.decodeIfPresent([String: [AlertOffset]].self, forKey: .defaults) ?? fresh.defaults
        dailySummary = try container.decodeIfPresent(Bool.self, forKey: .dailySummary) ?? fresh.dailySummary
        dailySummaryTime = try container.decodeIfPresent(Int.self, forKey: .dailySummaryTime) ?? fresh.dailySummaryTime
        gradeReminder = try container.decodeIfPresent(Bool.self, forKey: .gradeReminder) ?? fresh.gradeReminder
        gradeReminderDays = try container.decodeIfPresent(Int.self, forKey: .gradeReminderDays) ?? fresh.gradeReminderDays
        gradeReminderTime = try container.decodeIfPresent(Int.self, forKey: .gradeReminderTime) ?? fresh.gradeReminderTime
    }
}

/// One notification to schedule.
struct PlannedAlert: Equatable, Identifiable {
    let id: String
    let fireDate: Date
    let title: String
    let subtitle: String
    let body: String
    let recordID: SubjectRecord.ID?
}

/// Works out every notification the study needs from now on, earliest first, up to what iOS keeps
/// pending (64; a few are left spare).
enum AlertPlanner {
    static let limit = 60

    static func plan(_ courses: [Course], preferences: AlertPreferences, now: Date = .now, calendar: Calendar = .current) -> [PlannedAlert] {
        guard preferences.isEnabled else { return [] }
        var planned: [PlannedAlert] = []
        var byDay: [Date: [(record: SubjectRecord, date: AlertableDate)]] = [:]

        for record in courses.flatMap(\.subjects) where !record.mutesAlerts {
            for item in record.alertableDates {
                let alert = record.alert(for: item.key)
                guard alert.mode != .off else { continue }
                if !item.isGraded {
                    if item.date > now { byDay[calendar.startOfDay(for: item.date), default: []].append((record, item)) }
                    for offset in Set(preferences.offsets(for: alert, kind: item.kind)) {
                        guard let fire = offset.fireDate(for: item.date, calendar: calendar), fire > now, fire <= item.date else { continue }
                        planned.append(PlannedAlert(
                            id: "alert.\(record.id.uuidString).\(item.key).\(offset.id)",
                            fireDate: fire,
                            // The subject on top: a title like «Examen final · Ordinaria» alone doesn't say which.
                            title: record.subject.name,
                            subtitle: item.title,
                            body: body(for: item, offset: offset, firing: fire, calendar: calendar),
                            recordID: record.id
                        ))
                    }
                }
                // The grade's not in once the date is over: a nudge to write it down.
                if preferences.gradeReminder, !item.isGraded,
                   let day = calendar.date(byAdding: .day, value: max(preferences.gradeReminderDays, 0), to: calendar.startOfDay(for: item.date)),
                   let fire = calendar.date(byAdding: .minute, value: preferences.gradeReminderTime, to: day),
                   fire > now, fire > item.date {
                    planned.append(PlannedAlert(
                        id: "alert.\(record.id.uuidString).\(item.key).grade",
                        fireDate: fire,
                        title: record.subject.name,
                        subtitle: "¿Ya tienes la nota de \(item.title)?",
                        body: "Apúntala en Grade y mira cómo vas.",
                        recordID: record.id
                    ))
                }
            }
        }

        if preferences.dailySummary {
            for (day, items) in byDay {
                guard let fire = calendar.date(byAdding: .minute, value: preferences.dailySummaryTime, to: day), fire > now else { continue }
                let sorted = items.sorted { $0.date.date < $1.date.date }
                let lines = sorted.map { "\($0.date.title) (\($0.record.subject.name)) a las \(time($0.date.date, calendar: calendar))" }
                let single = sorted.count == 1 ? sorted.first : nil
                planned.append(PlannedAlert(
                    id: "alert.summary.\(Int(day.timeIntervalSince1970))",
                    fireDate: fire,
                    title: sorted.count == 1 ? "Hoy tienes una fecha" : "Hoy tienes \(sorted.count) fechas",
                    subtitle: "",
                    body: lines.joined(separator: "\n"),
                    recordID: single?.record.id
                ))
            }
        }

        return Array(planned.sorted { ($0.fireDate, $0.id) < ($1.fireDate, $1.id) }.prefix(limit))
    }

    /// "Mañana a las 9:00. ¡Mucha suerte!", "Se entrega en 2 horas", "Empieza ahora".
    static func body(for item: AlertableDate, offset: AlertOffset, firing fire: Date, calendar: Calendar) -> String {
        let when = relative(item.date, from: fire, calendar: calendar)
        let sentence: String
        switch item.kind {
        case .work: sentence = when == "ahora" ? "Se entrega ahora" : "Se entrega \(when)"
        case .exam, .quiz, .other:
            sentence = when == "ahora" ? "Empieza ahora" : when.hasPrefix("en ") ? "Empieza \(when)" : "Es \(when)"
        }
        // A word of encouragement for the exam itself, the day before or on the day.
        let luck = item.kind == .exam && item.date.timeIntervalSince(fire) <= 86_400 ? " ¡Mucha suerte!" : ""
        return sentence.prefix(1).uppercased() + sentence.dropFirst() + "." + luck
    }

    /// How far a date is from when the alert fires: "ahora", "en 10 minutos", "hoy a las 9:00",
    /// "mañana a las 9:00", "el jueves a las 9:00", "el 24 de noviembre a las 9:00".
    static func relative(_ date: Date, from fire: Date, calendar: Calendar) -> String {
        let minutes = Int((date.timeIntervalSince(fire) / 60).rounded())
        if minutes <= 0 { return "ahora" }
        if minutes < 60 { return "en \(AlertOffset.duration(minutes))" }
        if minutes <= 180, minutes % 60 == 0 { return "en \(AlertOffset.duration(minutes))" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: fire), to: calendar.startOfDay(for: date)).day ?? 0
        let clock = time(date, calendar: calendar)
        switch days {
        case 0: return "hoy a las \(clock)"
        case 1: return "mañana a las \(clock)"
        case 2...6:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "es_ES")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "EEEE"
            return "el \(formatter.string(from: date)) a las \(clock)"
        default:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "es_ES")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "d 'de' MMMM"
            return "el \(formatter.string(from: date)) a las \(clock)"
        }
    }

    static func time(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return AlertOffset.clock((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }
}
