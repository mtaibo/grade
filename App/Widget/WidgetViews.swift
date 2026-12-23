import Engine
import SwiftUI
import WidgetKit

// MARK: - Shared pieces

extension Color {
    init(widgetHex hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = UInt64(digits, radix: 16) ?? 0x007AFF
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

extension GradeCategory {
    /// The calendar's colours.
    var widgetColor: Color {
        switch self {
        case .work: .blue
        case .quiz: .orange
        case .exam: .red
        case .other: .gray
        }
    }

    var widgetPriority: Int {
        switch self {
        case .exam: 2
        case .quiz: 1
        case .work: 0
        case .other: -1
        }
    }

    var widgetName: String {
        switch self {
        case .work: "Entrega"
        case .quiz: "Control"
        case .exam: "Examen"
        case .other: "Fecha"
        }
    }
}

extension WidgetSnapshot.DateItem {
    var tint: Color { (SubjectColor(rawValue: colorName) ?? .blue).color }
}

extension WidgetSnapshot.Subject {
    var tint: Color { (SubjectColor(rawValue: colorName) ?? .blue).color }

    var statusColor: Color {
        if isComplete { return GradeBand.color(for: worst) }
        guard enteredCount > 0, !isNotPresented, !isUndecided else { return .secondary }
        switch status {
        case "guaranteed": return .green
        case "impossible": return .red
        default: return .orange
        }
    }
}

/// "Hoy · 9:00", "Mañana · 23:59", "En 3 días", "Vie 28".
enum WhenText {
    static func days(until date: Date, from now: Date) -> Int {
        let calendar = Calendar.current
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    }

    static func short(_ date: Date, from now: Date) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        switch days(until: date, from: now) {
        case 0: return "Hoy · \(time)"
        case 1: return "Mañana · \(time)"
        case 2...6: return date.formatted(.dateTime.weekday(.wide)).capitalized + " · \(time)"
        default: return date.formatted(.dateTime.day().month(.abbreviated))
        }
    }

    static func countdown(_ date: Date, from now: Date) -> (number: String, unit: String) {
        let days = days(until: date, from: now)
        if days <= 0 {
            let hours = Int(date.timeIntervalSince(now) / 3_600)
            return hours >= 1 ? ("\(hours)", hours == 1 ? "hora" : "horas") : ("Hoy", "")
        }
        return ("\(days)", days == 1 ? "día" : "días")
    }
}

private struct SubjectIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: .rect(cornerRadius: size * 0.28))
    }
}

private struct OpenAppMessage: View {
    let text: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.title2.weight(.bold))
            Text(text)
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One upcoming date as a line: a stripe in the subject's colour, the title, and when.
private struct DateLine: View {
    let item: WidgetSnapshot.DateItem
    let now: Date
    var showsSubject = true

    var body: some View {
        HStack(spacing: 8) {
            Capsule()
                .fill(item.kind.widgetColor)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(showsSubject ? "\(WhenText.short(item.date, from: now)) · \(item.subjectName)" : WhenText.short(item.date, from: now))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Month

/// The month on a grid, today in the app's colour and a dot (the most important kind's colour)
/// under every day with a date.
private struct MiniMonth: View {
    let now: Date
    let dates: [WidgetSnapshot.DateItem]
    let accent: Color
    var dayFont: CGFloat = 11
    var rowSpacing: CGFloat = 2

    private var calendar: Calendar { .current }

    private var marks: [Int: Color] {
        var kinds: [Int: GradeCategory] = [:]
        for item in dates where calendar.isDate(item.date, equalTo: now, toGranularity: .month) {
            let day = calendar.component(.day, from: item.date)
            if (kinds[day]?.widgetPriority ?? -2) < item.kind.widgetPriority { kinds[day] = item.kind }
        }
        return kinds.mapValues(\.widgetColor)
    }

    /// The month's days with blanks before the 1st, so it starts on its weekday.
    private var cells: [Int?] {
        guard let interval = calendar.dateInterval(of: .month, for: now),
              let count = calendar.range(of: .day, in: .month, for: now)?.count else { return [] }
        let weekday = calendar.component(.weekday, from: interval.start)
        let lead = (weekday - calendar.firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead) + (1...count).map { $0 }
    }

    private var weekdays: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first]).map { $0.uppercased() }
    }

    var body: some View {
        let marks = marks
        let today = calendar.component(.day, from: now)
        VStack(alignment: .leading, spacing: rowSpacing + 2) {
            Text(now.formatted(.dateTime.month(.wide)).uppercased())
                .font(.system(size: dayFont, weight: .bold, design: .rounded))
                .foregroundStyle(accent)
            Grid(horizontalSpacing: 0, verticalSpacing: rowSpacing) {
                GridRow {
                    ForEach(Array(weekdays.enumerated()), id: \.offset) { _, symbol in
                        Text(symbol)
                            .font(.system(size: dayFont - 2, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                let cells = cells
                ForEach(0..<((cells.count + 6) / 7), id: \.self) { row in
                    GridRow {
                        ForEach(0..<7, id: \.self) { column in
                            let index = row * 7 + column
                            let day = index < cells.count ? cells[index] : nil
                            dayCell(day, isToday: day == today, mark: day.flatMap { marks[$0] })
                        }
                    }
                }
            }
        }
    }

    /// A number with its dot right under it, one and a half lines tall in all, so six weeks fit
    /// in a small widget.
    @ViewBuilder
    private func dayCell(_ day: Int?, isToday: Bool, mark: Color?) -> some View {
        VStack(spacing: 0) {
            if let day {
                Text("\(day)")
                    .font(.system(size: dayFont, weight: isToday ? .bold : .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isToday ? Color.white : Color.primary)
                    .frame(width: dayFont * 1.6, height: dayFont * 1.2)
                    .background {
                        if isToday { Capsule().fill(accent) }
                    }
                Circle()
                    .fill(mark ?? .clear)
                    .frame(width: dayFont * 0.32, height: dayFont * 0.32)
                    .frame(height: dayFont * 0.3)
            } else {
                Color.clear.frame(height: dayFont * 1.5)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Calendario

struct CalendarWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let snapshot = entry.snapshot {
            let accent = Color(widgetHex: snapshot.accentHex)
            let upcoming = snapshot.upcoming(after: entry.date)
            switch family {
            case .systemMedium:
                HStack(spacing: 14) {
                    MiniMonth(now: entry.date, dates: snapshot.dates, accent: accent, dayFont: 10, rowSpacing: 0)
                        .frame(width: 136)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Próximas fechas")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                        if upcoming.isEmpty {
                            Spacer()
                            Label("Nada pendiente", systemImage: "checkmark.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        } else {
                            ForEach(upcoming.prefix(3)) { item in
                                Link(destination: URL(string: "grade://subject/\(item.recordID.uuidString)")!) {
                                    DateLine(item: item, now: entry.date)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .systemLarge:
                VStack(alignment: .leading, spacing: 14) {
                    MiniMonth(now: entry.date, dates: snapshot.dates, accent: accent, dayFont: 14, rowSpacing: 2)
                    Divider()
                    if upcoming.isEmpty {
                        Label("Nada pendiente", systemImage: "checkmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(upcoming.prefix(4)) { item in
                                Link(destination: URL(string: "grade://subject/\(item.recordID.uuidString)")!) {
                                    DateLine(item: item, now: entry.date)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            default:
                MiniMonth(now: entry.date, dates: snapshot.dates, accent: accent, dayFont: 10, rowSpacing: 0)
            }
        } else {
            OpenAppMessage(text: "Abre Grade para ver tus fechas")
        }
    }
}

// MARK: - Asignatura

struct SubjectWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let snapshot = entry.snapshot,
           let subject = snapshot.subjects.first(where: { $0.id == entry.subjectID }) ?? snapshot.subjects.first {
            let upcoming = snapshot.upcoming(after: entry.date, of: subject.id)
            Group {
                if family == .systemMedium {
                    HStack(alignment: .top, spacing: 16) {
                        summary(subject, upcoming: upcoming, showsVerdict: true)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Próximas fechas")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                            if upcoming.isEmpty {
                                Spacer(minLength: 0)
                                Label("Sin fechas pendientes", systemImage: "checkmark.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                            } else {
                                ForEach(upcoming.prefix(3)) { DateLine(item: $0, now: entry.date, showsSubject: false) }
                                Spacer(minLength: 0)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    summary(subject, upcoming: upcoming, showsVerdict: false)
                }
            }
            .widgetURL(URL(string: "grade://subject/\(subject.id.uuidString)"))
        } else {
            OpenAppMessage(text: "Abre Grade y añade una asignatura")
        }
    }

    private func summary(_ subject: WidgetSnapshot.Subject, upcoming: [WidgetSnapshot.DateItem], showsVerdict: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                SubjectIcon(symbol: subject.symbol, tint: subject.tint)
                Spacer(minLength: 4)
                if subject.pending > 0, !subject.isNotPresented {
                    Text("\(subject.pending)")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(subject.tint, in: .capsule)
                        .accessibilityLabel("\(subject.pending) notas pendientes")
                }
            }
            Text(subject.name)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
                .padding(.top, 2)
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                if subject.isNotPresented {
                    Text("NP")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                } else {
                    Text(subject.worst, format: .number.precision(.fractionLength(0...2)))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(subject.enteredCount > 0 ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .minimumScaleFactor(0.6)
                    Text("/ 10")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if subject.hasHonors {
                        Text("MH")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(GradeBand.color(for: 10))
                    }
                }
            }
            GradeRangeBar(
                worst: subject.worst,
                best: subject.enteredCount > 0 ? subject.best : 0,
                threshold: subject.threshold,
                tint: subject.isComplete ? GradeBand.color(for: subject.worst) : subject.tint
            )
            if showsVerdict {
                Text(subject.verdict)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(subject.statusColor)
                    .lineLimit(2)
            } else if let next = upcoming.first {
                Text("\(next.title) · \(WhenText.short(next.date, from: entry.date))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(subject.isComplete ? subject.verdict : subject.pending == 0 ? "Al día" : subject.pending == 1 ? "1 nota pendiente" : "\(subject.pending) notas pendientes")
                    .font(.caption2)
                    .foregroundStyle(subject.isComplete ? subject.statusColor : .secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Próxima fecha

struct NextDateWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let next = entry.snapshot?.upcoming(after: entry.date).first
        Group {
            switch family {
            case .accessoryInline:
                if let next {
                    Label("\(WhenText.short(next.date, from: entry.date)): \(next.title)", systemImage: "calendar")
                } else {
                    Label("Sin fechas", systemImage: "checkmark")
                }
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    if let next {
                        let countdown = WhenText.countdown(next.date, from: entry.date)
                        VStack(spacing: -2) {
                            Text(countdown.number)
                                .font(.system(size: countdown.unit.isEmpty ? 16 : 22, weight: .bold, design: .rounded))
                                .minimumScaleFactor(0.6)
                            if !countdown.unit.isEmpty {
                                Text(countdown.unit)
                                    .font(.system(size: 10, weight: .semibold))
                            }
                        }
                    } else {
                        Image(systemName: "checkmark")
                            .font(.title3.weight(.bold))
                    }
                }
                .widgetAccentable()
            case .accessoryRectangular:
                if let next {
                    VStack(alignment: .leading, spacing: 1) {
                        Label(WhenText.short(next.date, from: entry.date), systemImage: next.kind == .exam ? "pencil.and.list.clipboard" : "calendar")
                            .font(.caption.weight(.semibold))
                            .widgetAccentable()
                        Text(next.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(next.subjectName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Label("Nada pendiente", systemImage: "checkmark.circle")
                        .font(.headline)
                }
            default:
                if let next {
                    let countdown = WhenText.countdown(next.date, from: entry.date)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(next.kind.widgetName.uppercased())
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(next.kind.widgetColor)
                            Spacer()
                            SubjectIcon(symbol: next.symbol, tint: next.tint, size: 24)
                        }
                        Spacer(minLength: 0)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(countdown.number)
                                .font(.system(size: 40, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .minimumScaleFactor(0.6)
                            Text(countdown.unit)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(next.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(2)
                        Text("\(next.subjectName) · \(next.date.formatted(.dateTime.weekday(.abbreviated).day().hour().minute()))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if entry.snapshot == nil {
                    OpenAppMessage(text: "Abre Grade para ver tus fechas")
                } else {
                    OpenAppMessage(text: "Nada pendiente. ¡A disfrutar!")
                }
            }
        }
        .widgetURL(next.map { URL(string: "grade://subject/\($0.recordID.uuidString)")! } ?? URL(string: "grade://calendar"))
    }
}

// MARK: - Previews

#Preview("Calendario", as: .systemMedium) {
    CalendarWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: .preview)
}

#Preview("Asignatura", as: .systemMedium) {
    SubjectWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: .preview)
}
