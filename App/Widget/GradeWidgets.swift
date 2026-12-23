import AppIntents
import Engine
import SwiftUI
import WidgetKit

@main
struct GradeWidgets: WidgetBundle {
    var body: some Widget {
        CalendarWidget()
        SubjectWidget()
        NextDateWidget()
    }
}

// MARK: - Timeline

struct SnapshotEntry: TimelineEntry {
    let date: Date
    /// `nil`: the app hasn't written anything yet (never opened since installing the widgets).
    let snapshot: WidgetSnapshot?
    var subjectID: UUID?
}

enum Timelines {
    /// The snapshot, or the made-up study in the gallery.
    static func snapshot(isPreview: Bool) -> WidgetSnapshot? {
        let stored = WidgetSnapshot.load()
        if isPreview, stored?.subjects.isEmpty ?? true { return .preview }
        return stored
    }

    /// When the widget has to change on its own: as each of the next dates goes by (it leaves the
    /// list) and at midnight (today moves on the month and every «Mañana» becomes «Hoy»).
    static func moments(after now: Date, in snapshot: WidgetSnapshot?) -> [Date] {
        let calendar = Calendar.current
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        let passing = (snapshot?.upcoming(after: now) ?? []).map { $0.date.addingTimeInterval(60) }.filter { $0 < midnight }
        return Array(Set([now] + passing + [midnight])).sorted().prefix(24).map { $0 }
    }

    static func timeline(now: Date, snapshot: WidgetSnapshot?, subjectID: UUID? = nil) -> Timeline<SnapshotEntry> {
        let moments = moments(after: now, in: snapshot)
        let entries = moments.map { SnapshotEntry(date: $0, snapshot: snapshot, subjectID: subjectID) }
        return Timeline(entries: entries, policy: .after(moments.last ?? now.addingTimeInterval(3_600)))
    }
}

struct StudyProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(SnapshotEntry(date: .now, snapshot: Timelines.snapshot(isPreview: context.isPreview)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        completion(Timelines.timeline(now: .now, snapshot: Timelines.snapshot(isPreview: false)))
    }
}

// MARK: - Choosing a subject

struct SubjectEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Asignatura"
    static var defaultQuery = SubjectQuery()

    var id: UUID
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SubjectQuery: EntityQuery {
    private var all: [SubjectEntity] {
        (WidgetSnapshot.load()?.subjects ?? []).map { SubjectEntity(id: $0.id, name: $0.name) }
    }

    func entities(for identifiers: [UUID]) async throws -> [SubjectEntity] {
        all.filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [SubjectEntity] { all }

    func defaultResult() async -> SubjectEntity? { all.first }
}

struct SelectSubjectIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Asignatura"
    static var description = IntentDescription("Elige qué asignatura muestra el widget.")

    @Parameter(title: "Asignatura")
    var subject: SubjectEntity?
}

struct SubjectProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: .preview)
    }

    func snapshot(for configuration: SelectSubjectIntent, in context: Context) async -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: Timelines.snapshot(isPreview: context.isPreview), subjectID: configuration.subject?.id)
    }

    func timeline(for configuration: SelectSubjectIntent, in context: Context) async -> Timeline<SnapshotEntry> {
        Timelines.timeline(now: .now, snapshot: Timelines.snapshot(isPreview: false), subjectID: configuration.subject?.id)
    }
}

// MARK: - Widgets

/// The month with a mark on every day with something; the medium one lists the next dates beside
/// it, the large one under it. Tapping opens the app's calendar.
struct CalendarWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "calendar", provider: StudyProvider()) { entry in
            CalendarWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(URL(string: "grade://calendar"))
        }
        .configurationDisplayName("Calendario")
        .description("El mes con tus fechas marcadas y lo próximo que tienes.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

/// One subject: the grade so far and what's pending; the medium one adds how it's going and its dates.
struct SubjectWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "subject", intent: SelectSubjectIntent.self, provider: SubjectProvider()) { entry in
            SubjectWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Asignatura")
        .description("Tu nota en una asignatura, lo que te falta y sus próximas fechas.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// The very next date, as a countdown: on the home screen and on the lock screen.
struct NextDateWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "next", provider: StudyProvider()) { entry in
            NextDateWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Próxima fecha")
        .description("Cuánto falta para tu próximo examen o entrega.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
