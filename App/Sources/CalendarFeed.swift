import Foundation
import Observation
import SwiftUI

/// One subscribable calendar: its name, colour, what goes in and its secret address.
struct SubscribedCalendar: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var token: String
    var filter: CalendarFilter
    /// "#RRGGBB"; `nil` = the app's colour.
    var colorHex: String?

    /// Quick starts for a new calendar: what it holds, its name and colour.
    enum Preset: CaseIterable, Identifiable {
        case everything, scheduleAndExams, work, classes, exams

        var id: Self { self }

        var name: String {
            switch self {
            case .everything: "Grade"
            case .scheduleAndExams: "Horario y exámenes"
            case .work: "Trabajos y entregas"
            case .classes: "Clases"
            case .exams: "Exámenes y controles"
            }
        }

        var shown: Set<CalendarGroup> {
            switch self {
            case .everything: Set(CalendarGroup.allCases)
            case .scheduleAndExams: [.classes, .exams, .quizzes]
            case .work: [.work, .other]
            case .classes: [.classes]
            case .exams: [.exams, .quizzes]
            }
        }

        var colorHex: String? {
            switch self {
            case .everything: nil
            case .scheduleAndExams: "#0A84FF"
            case .work: "#FF9F0A"
            case .classes: "#30B0C7"
            case .exams: "#FF3B30"
            }
        }

        var filter: CalendarFilter {
            CalendarFilter(hiddenGroups: Set(CalendarGroup.allCases.filter { !shown.contains($0) }.map(\.rawValue)))
        }
    }
}

/// The subscribable calendars: each a read-only calendar with the dates and classes it's set to
/// hold, served from Grade's server at its own secret address, so Calendario (or Google,
/// Outlook…) gives each its own colour and shows or hides it on its own. The app writes each
/// whole .ics a few seconds after every change; the list and every setting are shared by the
/// user's devices through the iCloud Keychain.
@MainActor @Observable
final class CalendarFeed {
    private(set) var calendars: [SubscribedCalendar] = []
    private(set) var isWorking = false
    private(set) var error: String?
    private(set) var lastPublished: Date?

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var publishTask: Task<Void, Never>?
    @ObservationIgnored private var lastPublishedICS: [String: String] = [:]
    @ObservationIgnored var appColorHex: () -> String? = { nil }

    init(library: Library) {
        self.library = library
        lastPublished = UserDefaults.standard.object(forKey: "calendarFeedLastPublished") as? Date
        refreshState()
    }

    var isEnabled: Bool { !calendars.isEmpty }

    func calendar(id: String) -> SubscribedCalendar? { calendars.first { $0.id == id } }

    /// The address calendar apps poll (what Google Calendar's «From URL» wants).
    static func feedURL(_ calendar: SubscribedCalendar) -> URL {
        GradeServer.base.appending(path: "calendar/\(calendar.token).ics")
    }

    /// The same as `webcal://`, which Calendario on iPhone and Mac offers to subscribe to.
    static func subscribeURL(_ calendar: SubscribedCalendar) -> URL? {
        URL(string: "webcal://" + feedURL(calendar).absoluteString.dropFirst("https://".count))
    }

    func events(of calendar: SubscribedCalendar) -> [CalendarEventSpec] {
        library.calendarEvents.filter(calendar.filter.includes)
    }

    /// Picks up what another device changed (the iCloud Keychain syncs it).
    func refreshState() {
        let stored = ChannelKeychain.load()?.calendars ?? []
        if stored != calendars { calendars = stored }
    }

    // MARK: Adding and removing

    @discardableResult
    func add(_ preset: SubscribedCalendar.Preset) async -> SubscribedCalendar? {
        var made: SubscribedCalendar?
        await run {
            try await GradeServer.ensureChannel()
            struct Created: Decodable { let id: String; let token: String }
            let created: Created = try await GradeServer.request("POST", "/api/calendars")
            let calendar = SubscribedCalendar(id: created.id, name: preset.name, token: created.token, filter: preset.filter, colorHex: preset.colorHex)
            try self.store { $0.append(calendar) }
            try await self.publish(calendar, force: true)
            made = calendar
        }
        return made
    }

    /// Gone from the server: subscriptions to it stop showing anything.
    func remove(_ calendar: SubscribedCalendar) async {
        await run {
            do {
                try await GradeServer.send("DELETE", "/api/calendars/\(calendar.id)")
            } catch AIConnectError.server(404) {}
            try self.store { $0.removeAll { $0.id == calendar.id } }
            self.lastPublishedICS[calendar.id] = nil
            // Nothing left on the channel: it goes too.
            if let channel = ChannelKeychain.load(), !channel.hasAI, !channel.hasCalendars {
                try? await GradeServer.send("DELETE", "/api/channel")
                ChannelKeychain.delete()
            }
        }
    }

    /// A new secret address: whoever had the old one stops seeing it.
    func renewAddress(_ calendar: SubscribedCalendar) async {
        await run {
            struct Renewed: Decodable { let token: String }
            let renewed: Renewed = try await GradeServer.request("POST", "/api/calendars/\(calendar.id)/token")
            try self.store { list in
                if let index = list.firstIndex(where: { $0.id == calendar.id }) { list[index].token = renewed.token }
            }
        }
    }

    // MARK: Changing one

    func update(_ id: String, _ change: (inout SubscribedCalendar) -> Void) {
        guard var calendar = calendar(id: id) else { return }
        change(&calendar)
        try? store { list in
            if let index = list.firstIndex(where: { $0.id == id }) { list[index] = calendar }
        }
        noteChange()
    }

    func isShown(_ group: CalendarGroup, in id: String) -> Bool {
        !(calendar(id: id)?.filter.hiddenGroups.contains(group.rawValue) ?? false)
    }

    func setShown(_ shown: Bool, _ group: CalendarGroup, in id: String) {
        update(id) { if shown { $0.filter.hiddenGroups.remove(group.rawValue) } else { $0.filter.hiddenGroups.insert(group.rawValue) } }
    }

    func isShown(subject: UUID, in id: String) -> Bool {
        !(calendar(id: id)?.filter.hiddenSubjects.contains(subject) ?? false)
    }

    func setShown(_ shown: Bool, subject: UUID, in id: String) {
        update(id) { if shown { $0.filter.hiddenSubjects.remove(subject) } else { $0.filter.hiddenSubjects.insert(subject) } }
    }

    private func store(_ change: (inout [SubscribedCalendar]) -> Void) throws {
        var list = ChannelKeychain.load()?.calendars ?? []
        change(&list)
        try ChannelKeychain.update { $0.calendars = list }
        calendars = list
    }

    // MARK: Publishing

    func noteChange() {
        guard isEnabled else { return }
        publishTask?.cancel()
        publishTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await publishNow()
        }
    }

    /// On opening: picks up another device's settings, and catches up if the last write failed.
    func publishIfStale() {
        refreshState()
        guard isEnabled else { return }
        if let lastPublished, Date.now.timeIntervalSince(lastPublished) < 3600 { return }
        Task { await publishNow() }
    }

    func publishNow() async {
        refreshState()
        do {
            for calendar in calendars { try await publish(calendar, force: false) }
            error = nil
        } catch AIConnectError.unauthorized {
            ChannelKeychain.delete()
            refreshState()
        } catch {
            self.error = AIConnection.describe(error)
        }
    }

    private func publish(_ calendar: SubscribedCalendar, force: Bool) async throws {
        let events = events(of: calendar)
        let color = calendar.colorHex ?? appColorHex()
        // DTSTAMP changes every time: compare without it so an unchanged calendar isn't resent.
        let comparable = ICSWriter.ics(events, name: calendar.name, now: .distantPast, feed: true, colorHex: color)
        if !force, comparable == lastPublishedICS[calendar.id] { return }
        let ics = ICSWriter.ics(events, name: calendar.name, feed: true, colorHex: color)
        try await GradeServer.send("PUT", "/api/calendars/\(calendar.id)", body: Data(ics.utf8), contentType: "text/calendar; charset=utf-8")
        lastPublishedICS[calendar.id] = comparable
        lastPublished = .now
        UserDefaults.standard.set(lastPublished, forKey: "calendarFeedLastPublished")
    }

    private func run(_ work: () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await work()
            error = nil
        } catch {
            self.error = AIConnection.describe(error)
        }
    }
}

// MARK: - Screens

/// Cuenta → Calendario: the subscribable calendars (one with everything, or several, each with
/// its own colour); on iPhone, the older way (writing into the iPhone's calendars) under Avanzado.
struct CalendarSubscriptionView: View {
    @Environment(CalendarFeed.self) private var feed
    @State private var opened: SubscribedCalendar.ID?

    var body: some View {
        Form {
            Section {
                ForEach(feed.calendars) { calendar in
                    NavigationLink(value: calendar.id) {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(Color(hex: calendar.colorHex) ?? .accentColor)
                                .frame(width: 12, height: 12)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(calendar.name)
                                let count = feed.events(of: calendar).count
                                Text(count == 1 ? "1 evento" : "\(count) eventos")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Menu {
                    ForEach(SubscribedCalendar.Preset.allCases) { preset in
                        Button(preset.name) {
                            Task { if let made = await feed.add(preset) { opened = made.id } }
                        }
                    }
                } label: {
                    Label(feed.calendars.isEmpty ? "Crear un calendario" : "Añadir otro calendario", systemImage: "plus.circle")
                }
                .disabled(feed.isWorking)
            } header: {
                Text("Calendarios para suscribirte")
            } footer: {
                Text("Cada calendario es de solo lectura y se actualiza solo cuando cambias algo en Grade. Puedes tener uno con todo («Grade») o varios (por ejemplo, horario y exámenes, y trabajos aparte), y en Calendario cada uno tiene su color y se muestra u oculta por separado. Para tenerlos, Grade guarda esas fechas en su servidor, cada calendario en una dirección secreta.")
            }

            if let error = feed.error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }

            #if os(iOS)
            Section {
                NavigationLink {
                    CalendarSyncView()
                } label: {
                    AccountRow(
                        title: "Añadir al Calendario del iPhone",
                        detail: CalendarSync.shared.isEnabled ? "Activado" : "Eventos que puedes editar, o un .ics",
                        symbol: "calendar.badge.clock"
                    )
                }
            } header: {
                Text("Avanzado")
            } footer: {
                Text("Escribe los eventos en los calendarios de tu iPhone, sin pasar por el servidor de Grade. O exporta un archivo .ics de una vez.")
            }
            #endif
        }
        .formStyle(.grouped)
        .navigationTitle("Calendario")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(for: SubscribedCalendar.ID.self) { id in
            SubscribedCalendarView(id: id)
        }
        .navigationDestination(item: $opened) { id in
            SubscribedCalendarView(id: id)
        }
        .onAppear { feed.refreshState() }
    }
}

/// One subscribable calendar: name, colour, how to subscribe, what goes in, its address.
private struct SubscribedCalendarView: View {
    let id: SubscribedCalendar.ID

    @Environment(Library.self) private var library
    @Environment(CalendarFeed.self) private var feed
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var isConfirmingRenew = false
    @State private var isConfirmingDelete = false

    var body: some View {
        if let calendar = feed.calendar(id: id) {
            Form {
                Section {
                    TextField("Nombre", text: Binding(
                        get: { calendar.name },
                        set: { name in feed.update(id) { $0.name = name.isEmpty ? "Grade" : name } }
                    ))
                    ColorPicker("Color", selection: Binding(
                        get: { Color(hex: calendar.colorHex) ?? .accentColor },
                        set: { color in feed.update(id) { $0.colorHex = color.hexString } }
                    ), supportsOpacity: false)
                } footer: {
                    Text("El nombre y el color con que llega a Calendario al suscribirte. Después, el color se cambia también en Calendario.")
                }

                Section {
                    if let url = CalendarFeed.subscribeURL(calendar) {
                        Button("Suscribirse en Calendario", systemImage: "calendar.badge.plus") { openURL(url) }
                    }
                    Button {
                        Pasteboard.copy(CalendarFeed.feedURL(calendar).absoluteString)
                        copied = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(copied ? "Enlace copiado" : "Copiar enlace", systemImage: copied ? "checkmark" : "link")
                            Text(CalendarFeed.feedURL(calendar).absoluteString)
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                } header: {
                    Text("Suscribirse")
                } footer: {
                    Text("En el iPhone o el Mac, «Suscribirse en Calendario». En Google Calendar: Otros calendarios → Desde URL, y pega el enlace. Los cambios tardan lo que tarde tu calendario en consultarlo (en el iPhone, Ajustes → Apps → Calendario → Cuentas → Obtener datos).")
                }

                Section {
                    ForEach(CalendarGroup.allCases) { group in
                        Toggle(isOn: Binding(get: { feed.isShown(group, in: id) }, set: { feed.setShown($0, group, in: id) })) {
                            Label(group.title, systemImage: group.symbol)
                        }
                    }
                    NavigationLink {
                        CalendarSubjectsView(id: id)
                    } label: {
                        LabeledContent("Asignaturas") {
                            let hidden = library.courses.flatMap(\.subjects).filter { !feed.isShown(subject: $0.id, in: id) }.count
                            Text(hidden == 0 ? "Todas" : hidden == 1 ? "1 oculta" : "\(hidden) ocultas")
                        }
                    }
                } header: {
                    Text("Qué incluye")
                } footer: {
                    let count = feed.events(of: calendar).count
                    Text(count == 1 ? "1 evento ahora." : "\(count) eventos ahora.")
                }

                Section {
                    if let last = feed.lastPublished {
                        LabeledContent("Actualizado") {
                            Text(last, format: .relative(presentation: .named))
                        }
                    }
                    Button("Actualizar ahora", systemImage: "arrow.triangle.2.circlepath") {
                        Task { await feed.publishNow() }
                    }
                    Button("Cambiar el enlace", systemImage: "arrow.clockwise") { isConfirmingRenew = true }
                    Button("Eliminar calendario", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
                } footer: {
                    Text("Si has compartido el enlace sin querer, cámbialo: el antiguo deja de funcionar y tendrás que suscribirte otra vez.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(calendar.name)
            .disabled(feed.isWorking)
            .confirmationDialog("¿Cambiar el enlace?", isPresented: $isConfirmingRenew, titleVisibility: .visible) {
                Button("Cambiar el enlace", role: .destructive) { Task { await feed.renewAddress(calendar) } }
            } message: {
                Text("El enlace actual deja de funcionar: tendrás que suscribirte otra vez con el nuevo.")
            }
            .confirmationDialog("¿Eliminar «\(calendar.name)»?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("Eliminar", role: .destructive) {
                    Task {
                        await feed.remove(calendar)
                        dismiss()
                    }
                }
            } message: {
                Text("Se borra del servidor y el calendario al que te suscribiste se queda vacío. Puedes quitar la suscripción en Calendario.")
            }
        } else {
            ContentUnavailableView("Este calendario ya no está", systemImage: "calendar.badge.exclamationmark")
        }
    }
}

/// Which subjects go in one calendar.
private struct CalendarSubjectsView: View {
    let id: SubscribedCalendar.ID

    @Environment(Library.self) private var library
    @Environment(CalendarFeed.self) private var feed

    var body: some View {
        Form {
            ForEach(library.courses.filter { !$0.subjects.isEmpty }, id: \.year) { course in
                Section(library.degree.yearLabel(course.year)) {
                    ForEach(course.subjects) { record in
                        Toggle(record.subject.name, isOn: Binding(
                            get: { feed.isShown(subject: record.id, in: id) },
                            set: { feed.setShown($0, subject: record.id, in: id) }
                        ))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Asignaturas")
    }
}

enum Pasteboard {
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

extension Color {
    /// "#RRGGBB".
    init?(hex: String?) {
        guard let hex, hex.count == 7, hex.hasPrefix("#"), let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    /// "#RRGGBB" in the light appearance.
    var hexString: String {
        var environment = EnvironmentValues()
        environment.colorScheme = .light
        let resolved = resolve(in: environment)
        let byte = { (value: Float) in Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(resolved.red), byte(resolved.green), byte(resolved.blue))
    }
}
