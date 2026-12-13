import Foundation
import Observation
import SwiftUI

/// The subscribable «Grade» calendar: one read-only calendar with the study's dates and classes,
/// served from Grade's server at a secret address that Calendario (or Google, Outlook…) subscribes
/// to. The app writes the whole .ics a few seconds after every change; what goes in is chosen
/// here (whole kinds, single subjects) and shared by every device through the iCloud Keychain.
@MainActor @Observable
final class CalendarFeed {
    private(set) var isEnabled = false
    private(set) var isWorking = false
    private(set) var error: String?
    private(set) var lastPublished: Date?
    private(set) var filter = CalendarFilter()
    private var token: String?

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var publishTask: Task<Void, Never>?
    @ObservationIgnored private var lastPublishedICS: String?
    @ObservationIgnored var colorHex: () -> String? = { nil }

    init(library: Library) {
        self.library = library
        lastPublished = UserDefaults.standard.object(forKey: "calendarFeedLastPublished") as? Date
        refreshState()
    }

    /// The address calendar apps poll (what Google Calendar's «From URL» wants).
    var feedURL: URL? {
        token.map { GradeServer.base.appending(path: "calendar/\($0).ics") }
    }

    /// The same as `webcal://`, which Calendario on iPhone and Mac offers to subscribe to.
    var subscribeURL: URL? {
        feedURL.flatMap { URL(string: "webcal://" + $0.absoluteString.dropFirst("https://".count)) }
    }

    /// The events that go in, with this filter.
    var events: [CalendarEventSpec] { library.calendarEvents.filter(filter.includes) }

    /// Picks up what another device changed (the iCloud Keychain syncs it).
    func refreshState() {
        let channel = ChannelKeychain.load()
        token = channel?.calendarToken
        isEnabled = token != nil
        filter = channel?.calendarFilter ?? CalendarFilter()
    }

    // MARK: Turning it on and off

    func enable() async {
        await run {
            try await GradeServer.ensureChannel()
            try await self.publish(force: true)
            struct Feed: Decodable { let token: String }
            let feed: Feed = try await GradeServer.request("POST", "/api/calendar/feed")
            try ChannelKeychain.update { $0.calendarToken = feed.token }
            self.refreshState()
        }
    }

    /// The calendar goes from the server: subscriptions to it stop showing anything.
    func disable() async {
        await run {
            guard let channel = ChannelKeychain.load() else { return self.refreshState() }
            do {
                if channel.hasAI {
                    try await GradeServer.send("DELETE", "/api/calendar")
                    try ChannelKeychain.update { $0.calendarToken = nil }
                } else {
                    try await GradeServer.send("DELETE", "/api/channel")
                    ChannelKeychain.delete()
                }
            } catch AIConnectError.unauthorized {
                ChannelKeychain.delete()
            }
            self.lastPublishedICS = nil
            self.refreshState()
        }
    }

    /// A new secret address: whoever had the old one stops seeing the calendar.
    func renewAddress() async {
        await run {
            struct Feed: Decodable { let token: String }
            let feed: Feed = try await GradeServer.request("POST", "/api/calendar/feed")
            try ChannelKeychain.update { $0.calendarToken = feed.token }
            self.refreshState()
        }
    }

    // MARK: What goes in

    func isShown(_ group: CalendarGroup) -> Bool { !filter.hiddenGroups.contains(group.rawValue) }

    func setShown(_ shown: Bool, _ group: CalendarGroup) {
        changeFilter { if shown { $0.hiddenGroups.remove(group.rawValue) } else { $0.hiddenGroups.insert(group.rawValue) } }
    }

    func isShown(subject id: UUID) -> Bool { !filter.hiddenSubjects.contains(id) }

    func setShown(_ shown: Bool, subject id: UUID) {
        changeFilter { if shown { $0.hiddenSubjects.remove(id) } else { $0.hiddenSubjects.insert(id) } }
    }

    private func changeFilter(_ change: (inout CalendarFilter) -> Void) {
        change(&filter)
        try? ChannelKeychain.update { $0.calendarFilter = self.filter }
        noteChange()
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
        guard isEnabled else { return }
        do {
            try await publish(force: false)
            error = nil
        } catch AIConnectError.unauthorized {
            ChannelKeychain.delete()
            refreshState()
        } catch {
            self.error = AIConnection.describe(error)
        }
    }

    private func publish(force: Bool) async throws {
        let events = self.events
        let name = "Grade"
        // DTSTAMP changes every time: compare without it so an unchanged calendar isn't resent.
        let comparable = ICSWriter.ics(events, name: name, now: .distantPast, feed: true, colorHex: colorHex())
        if !force, comparable == lastPublishedICS { return }
        let ics = ICSWriter.ics(events, name: name, feed: true, colorHex: colorHex())
        try await GradeServer.send("PUT", "/api/calendar", body: Data(ics.utf8), contentType: "text/calendar; charset=utf-8")
        lastPublishedICS = comparable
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

// MARK: - Screen

/// Cuenta → Calendario: the subscribable «Grade» calendar and what goes in it; on iPhone, the
/// older way (writing the events into the iPhone's own calendars) under «Avanzado».
struct CalendarSubscriptionView: View {
    @Environment(Library.self) private var library
    @Environment(CalendarFeed.self) private var feed
    @Environment(\.openURL) private var openURL
    @State private var isConfirmingOff = false
    @State private var isConfirmingRenew = false
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { feed.isEnabled }, set: { on in
                    if on { Task { await feed.enable() } } else { isConfirmingOff = true }
                })) {
                    AccountRow(title: "Calendario de Grade", detail: summary, symbol: "calendar")
                }
                .disabled(feed.isWorking)
            } footer: {
                Text("Un solo calendario, «Grade», con tus exámenes, entregas y clases, al que te suscribes desde Calendario, Google Calendar u Outlook. Se actualiza solo cuando cambias algo en Grade y no se edita fuera de la app. Para tenerlo, Grade guarda una copia de esas fechas en su servidor, en una dirección secreta.")
            }

            if feed.isEnabled {
                Section {
                    if let url = feed.subscribeURL {
                        Button("Suscribirse en Calendario", systemImage: "calendar.badge.plus") { openURL(url) }
                    }
                    if let url = feed.feedURL {
                        Button {
                            Pasteboard.copy(url.absoluteString)
                            copied = true
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(copied ? "Enlace copiado" : "Copiar enlace", systemImage: copied ? "checkmark" : "link")
                                Text(url.absoluteString)
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                } header: {
                    Text("Suscribirse")
                } footer: {
                    Text("En el iPhone o el Mac, «Suscribirse en Calendario». En Google Calendar: Otros calendarios → Desde URL, y pega el enlace. Los cambios tardan en llegar lo que tarde tu calendario en consultarlo (en el iPhone, Ajustes → Apps → Calendario → Cuentas → Obtener datos).")
                }

                Section {
                    ForEach(CalendarGroup.allCases) { group in
                        Toggle(isOn: Binding(get: { feed.isShown(group) }, set: { feed.setShown($0, group) })) {
                            Label(group.title, systemImage: group.symbol)
                        }
                    }
                    NavigationLink {
                        CalendarSubjectsView()
                    } label: {
                        LabeledContent("Asignaturas") {
                            Text(hiddenSubjectsText)
                        }
                    }
                } header: {
                    Text("Qué incluye")
                } footer: {
                    Text("Lo que quites deja de salir en el calendario, en todos tus dispositivos.")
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
                    Button("Cambiar el enlace", systemImage: "arrow.clockwise", role: .destructive) {
                        isConfirmingRenew = true
                    }
                } footer: {
                    Text("Si has compartido el enlace sin querer, cámbialo: el antiguo deja de funcionar y tendrás que suscribirte otra vez.")
                }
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
                Text("Escribe los eventos en los calendarios de tu iPhone, cada tipo donde quieras, sin pasar por el servidor de Grade. O exporta un archivo .ics de una vez.")
            }
            #endif
        }
        .formStyle(.grouped)
        .navigationTitle("Calendario")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { feed.refreshState() }
        .confirmationDialog("¿Desactivar el calendario de Grade?", isPresented: $isConfirmingOff, titleVisibility: .visible) {
            Button("Desactivar", role: .destructive) { Task { await feed.disable() } }
        } message: {
            Text("Se borra del servidor y el calendario al que te suscribiste se queda vacío. Puedes eliminar la suscripción en Calendario.")
        }
        .confirmationDialog("¿Cambiar el enlace?", isPresented: $isConfirmingRenew, titleVisibility: .visible) {
            Button("Cambiar el enlace", role: .destructive) { Task { await feed.renewAddress() } }
        } message: {
            Text("El enlace actual deja de funcionar: tendrás que suscribirte otra vez con el nuevo.")
        }
    }

    private var summary: String {
        guard feed.isEnabled else { return "Desactivado" }
        let count = feed.events.count
        return count == 1 ? "1 evento" : "\(count) eventos"
    }

    private var hiddenSubjectsText: String {
        let hidden = library.courses.flatMap(\.subjects).filter { !feed.isShown(subject: $0.id) }.count
        return hidden == 0 ? "Todas" : hidden == 1 ? "1 oculta" : "\(hidden) ocultas"
    }
}

/// Which subjects go in the calendar.
private struct CalendarSubjectsView: View {
    @Environment(Library.self) private var library
    @Environment(CalendarFeed.self) private var feed

    var body: some View {
        Form {
            ForEach(library.courses.filter { !$0.subjects.isEmpty }, id: \.year) { course in
                Section(library.degree.yearLabel(course.year)) {
                    ForEach(course.subjects) { record in
                        Toggle(record.subject.name, isOn: Binding(
                            get: { feed.isShown(subject: record.id) },
                            set: { feed.setShown($0, subject: record.id) }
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
