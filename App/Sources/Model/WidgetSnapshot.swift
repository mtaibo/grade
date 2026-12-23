import Engine
import Foundation

/// What the widgets show, worked out by the app whenever the study changes and left in the app
/// group's container for them: the widgets never read the library or run the engine themselves.
struct WidgetSnapshot: Codable, Equatable {
    static let appGroup = "group.com.migueltaibo.grade"
    static let fileName = "widgets.json"

    var hasStudy = true
    /// "2º Año · 1º Cuatrimestre": the period the subjects screen was last on.
    var heading = ""
    /// The subjects of that period first, then the rest of the study.
    var subjects: [Subject] = []
    /// Every date of the study, sorted, past ones included (the calendar shows them).
    var dates: [DateItem] = []
    /// The app's colour, as "#RRGGBB".
    var accentHex = "#007AFF"

    struct Subject: Codable, Equatable, Identifiable {
        var id: UUID
        var name: String
        var symbol: String
        var colorName: String
        /// Out of 10: what's secured, and the most still reachable.
        var worst: Double
        var best: Double
        var threshold: Double
        /// "guaranteed", "possible" or "impossible".
        var status: String
        var neededAverage: Double?
        var enteredCount: Int
        var leafCount: Int
        var isComplete: Bool
        var isUndecided: Bool
        var isNotPresented: Bool
        var hasHonors: Bool
        /// "Ordinaria" or "Extraordinaria".
        var session: String
        /// In the period the subjects screen is on.
        var isCurrent: Bool
    }

    struct DateItem: Codable, Equatable, Identifiable {
        var id: String
        var recordID: UUID
        var subjectName: String
        var title: String
        var date: Date
        var kind: GradeCategory
        var symbol: String
        var colorName: String
        var isGraded: Bool
    }

    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?.appending(path: fileName)
    }

    static func load() -> WidgetSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? Library.fileDecoder.decode(WidgetSnapshot.self, from: data)
    }

    func dates(of id: UUID) -> [DateItem] { dates.filter { $0.recordID == id } }

    /// What's still to come, from `now`: dates later today count until they've passed.
    func upcoming(after now: Date, of id: UUID? = nil) -> [DateItem] {
        dates.filter { $0.date >= now && (id == nil || $0.recordID == id) }
    }

    /// A small study to show while there's nothing real yet (the widget gallery).
    static var preview: WidgetSnapshot {
        let now = Date.now
        let algebra = UUID(), so = UUID(), stats = UUID()
        func day(_ days: Int, hour: Int) -> Date {
            let start = Calendar.current.startOfDay(for: now)
            return Calendar.current.date(byAdding: .hour, value: days * 24 + hour, to: start) ?? now
        }
        return WidgetSnapshot(
            hasStudy: true,
            heading: "2º Año · 1º Cuatrimestre",
            subjects: [
                Subject(id: algebra, name: "Álgebra", symbol: "function", colorName: "indigo", worst: 4.2, best: 9.2, threshold: 5, status: "possible", neededAverage: 1.6, enteredCount: 3, leafCount: 5, isComplete: false, isUndecided: false, isNotPresented: false, hasHonors: false, session: "Ordinaria", isCurrent: true),
                Subject(id: so, name: "Sistemas Operativos", symbol: "terminal", colorName: "teal", worst: 5.6, best: 8.1, threshold: 5, status: "guaranteed", neededAverage: nil, enteredCount: 4, leafCount: 6, isComplete: false, isUndecided: false, isNotPresented: false, hasHonors: false, session: "Ordinaria", isCurrent: true),
                Subject(id: stats, name: "Estadística", symbol: "chart.bar.xaxis", colorName: "orange", worst: 7.4, best: 7.4, threshold: 5, status: "guaranteed", neededAverage: nil, enteredCount: 4, leafCount: 4, isComplete: true, isUndecided: false, isNotPresented: false, hasHonors: false, session: "Ordinaria", isCurrent: true),
            ],
            dates: [
                DateItem(id: "1", recordID: so, subjectName: "Sistemas Operativos", title: "Práctica 2", date: day(1, hour: 23), kind: .work, symbol: "terminal", colorName: "teal", isGraded: false),
                DateItem(id: "2", recordID: algebra, subjectName: "Álgebra", title: "Control 3", date: day(3, hour: 10), kind: .quiz, symbol: "function", colorName: "indigo", isGraded: false),
                DateItem(id: "3", recordID: algebra, subjectName: "Álgebra", title: "Examen final · Ordinaria", date: day(9, hour: 9), kind: .exam, symbol: "function", colorName: "indigo", isGraded: false),
                DateItem(id: "4", recordID: so, subjectName: "Sistemas Operativos", title: "Examen final · Ordinaria", date: day(13, hour: 16), kind: .exam, symbol: "terminal", colorName: "teal", isGraded: false),
            ]
        )
    }
}

extension WidgetSnapshot.Subject {
    /// The one line that says how it's going, as the subject screen does.
    var verdict: String {
        if isNotPresented { return "No presentado" }
        if isUndecided { return "Evaluación por definir" }
        if isComplete { return status == "impossible" ? "Suspensa" : "Aprobada" }
        guard enteredCount > 0 else { return "Sin notas todavía" }
        switch status {
        case "guaranteed": return "Aprobado asegurado"
        case "impossible": return "Ya no llega al \(threshold.formatted())"
        default:
            guard let neededAverage else { return "En juego" }
            return "Necesitas un \(neededAverage.formatted(.number.precision(.fractionLength(1)))) de media"
        }
    }

    var pending: Int { max(leafCount - enteredCount, 0) }
}

extension Library {
    /// The widgets' copy of the study. `year`/`term`: the period the subjects screen is on; `style`,
    /// each subject's icon and colour (`SubjectStyle`, which lives with the views).
    func widgetSnapshot(year: Int?, term: Int?, accentHex: String, style: (SubjectRecord) -> (symbol: String, colorName: String)) -> WidgetSnapshot {
        let records = courses.flatMap { course in course.subjects.map { (course.year, $0) } }
        let isCurrent = { (courseYear: Int, record: SubjectRecord) -> Bool in
            guard let year else { return true }
            guard courseYear == year else { return false }
            guard let term else { return true }
            return record.term == term || record.term == nil
        }
        let subjects = records.map { courseYear, record in
            let progress = SubjectProgress(record)
            let style = style(record)
            let status: String = switch progress.status {
            case .guaranteed: "guaranteed"
            case .possible: "possible"
            case .impossible: "impossible"
            }
            return WidgetSnapshot.Subject(
                id: record.id, name: record.subject.name, symbol: style.symbol, colorName: style.colorName,
                worst: progress.worst, best: progress.best, threshold: progress.threshold, status: status,
                neededAverage: progress.neededAverage, enteredCount: progress.enteredCount, leafCount: progress.leafCount,
                isComplete: progress.isComplete, isUndecided: progress.isUndecided, isNotPresented: progress.isNotPresented,
                hasHonors: progress.hasHonors, session: progress.session.label, isCurrent: isCurrent(courseYear, record)
            )
        }
        let dates = records.flatMap { _, record in
            let style = style(record)
            return record.alertableDates.map { item in
                WidgetSnapshot.DateItem(
                    id: "\(record.id.uuidString)/\(item.key)", recordID: record.id, subjectName: record.subject.name,
                    title: item.title, date: item.date, kind: item.kind, symbol: style.symbol, colorName: style.colorName,
                    isGraded: item.isGraded
                )
            }
        }
        .sorted { $0.date < $1.date }

        let heading = year.map { year in
            [degree.yearLabel(year), term.map(degree.termLabel)].compactMap { $0 }.joined(separator: " · ")
        } ?? degree.displayName
        return WidgetSnapshot(
            hasStudy: hasStudy,
            heading: heading,
            subjects: subjects.filter(\.isCurrent) + subjects.filter { !$0.isCurrent },
            dates: dates,
            accentHex: accentHex
        )
    }
}
