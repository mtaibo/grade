import EventKit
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
    /// How one subscribable calendar relates to Apple Calendar (or external apps) on this device.
    enum SubscriptionState: Equatable {
        case notSubscribed
        case subscribedApple(verified: Bool)
        case unsubscribedApple
        case copiedLink
    }

    private(set) var calendars: [SubscribedCalendar] = []
    private(set) var isWorking = false
    private(set) var error: String?
    private(set) var lastPublished: Date?
    /// Titles of `.subscription` calendars currently present in Apple Calendar when EventKit full
    /// access is already granted (never requested here); `nil` when EventKit access isn't granted.
    private(set) var appleSubscriptionTitles: Set<String>?
    /// Calendar ids the user explicitly subscribed to on this device via `webcal://`.
    private(set) var subscribedOnDevice: [String: Double]
    /// Calendar ids whose HTTPS link the user copied on this device (for Google / Outlook).
    private(set) var copiedOnDevice: [String: Double]

    private enum Keys {
        static let lastPublished = "calendarFeedLastPublished"
        static let subscribed = "calendarFeedSubscribedOnDevice"
        static let copied = "calendarFeedCopiedOnDevice"
    }

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var publishTask: Task<Void, Never>?
    @ObservationIgnored private var lastPublishedICS: [String: String] = [:]
    @ObservationIgnored var appColorHex: () -> String? = { nil }

    init(library: Library) {
        self.library = library
        lastPublished = UserDefaults.standard.object(forKey: Keys.lastPublished) as? Date
        subscribedOnDevice = UserDefaults.standard.dictionary(forKey: Keys.subscribed) as? [String: Double] ?? [:]
        copiedOnDevice = UserDefaults.standard.dictionary(forKey: Keys.copied) as? [String: Double] ?? [:]
        refreshState()
        refreshAppleSubscriptions()
    }

    var isEnabled: Bool { !calendars.isEmpty }

    func calendar(id: String) -> SubscribedCalendar? { calendars.first { $0.id == id } }

    /// Passively checks which subscribed calendars exist in Apple Calendar if permission is already
    /// granted. Never prompts for Calendar access.
    func refreshAppleSubscriptions() {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            appleSubscriptionTitles = nil
            return
        }
        let store = EKEventStore()
        let titles = store.calendars(for: .event)
            .filter { $0.type == .subscription }
            .map(\.title)
        appleSubscriptionTitles = Set(titles)
    }

    func subscriptionState(of calendar: SubscribedCalendar) -> SubscriptionState {
        if let titles = appleSubscriptionTitles {
            if titles.contains(where: { $0.caseInsensitiveCompare(calendar.name) == .orderedSame }) {
                return .subscribedApple(verified: true)
            }
            if subscribedOnDevice[calendar.id] != nil { return .unsubscribedApple }
            if copiedOnDevice[calendar.id] != nil { return .copiedLink }
            return .notSubscribed
        }
        if subscribedOnDevice[calendar.id] != nil { return .subscribedApple(verified: false) }
        if copiedOnDevice[calendar.id] != nil { return .copiedLink }
        return .notSubscribed
    }

    func markSubscribed(_ id: String) {
        subscribedOnDevice[id] = Date.now.timeIntervalSince1970
        UserDefaults.standard.set(subscribedOnDevice, forKey: Keys.subscribed)
    }

    func markUnsubscribed(_ id: String) {
        subscribedOnDevice[id] = nil
        UserDefaults.standard.set(subscribedOnDevice, forKey: Keys.subscribed)
    }

    func markCopied(_ id: String) {
        copiedOnDevice[id] = Date.now.timeIntervalSince1970
        UserDefaults.standard.set(copiedOnDevice, forKey: Keys.copied)
    }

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
            self.markUnsubscribed(calendar.id)
            self.copiedOnDevice[calendar.id] = nil
            UserDefaults.standard.set(self.copiedOnDevice, forKey: Keys.copied)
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
            self.markUnsubscribed(calendar.id)
            self.copiedOnDevice[calendar.id] = nil
            UserDefaults.standard.set(self.copiedOnDevice, forKey: Keys.copied)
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
        UserDefaults.standard.set(lastPublished, forKey: Keys.lastPublished)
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
    #if os(iOS)
    @State private var isConfirmingDisableSync = false
    private var sync: CalendarSync { .shared }
    #endif

    var body: some View {
        Form {
            #if os(iOS)
            if sync.isEnabled {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Sincronización directa activada")
                                .font(.headline)
                            let target = sync.calendar.map { "«\($0.title)» (\($0.source.title))" } ?? "tu calendario de iCloud"
                            Text("Grade está escribiendo eventos directamente en \(target) como calendario normal, no como suscripción en «Suscritos».")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Button("Desactivar y quitar de Calendario", systemImage: "trash", role: .destructive) {
                        isConfirmingDisableSync = true
                    }
                } header: {
                    Text("Modo anterior activo")
                } footer: {
                    Text("Si prefieres usar calendarios suscritos (aparecen en «Suscritos», de solo lectura), desactiva primero la sincronización directa.")
                }
            }
            #endif

            Section {
                ForEach(feed.calendars) { calendar in
                    NavigationLink(value: calendar.id) {
                        CalendarFeedRow(calendar: calendar, count: feed.events(of: calendar).count, state: feed.subscriptionState(of: calendar))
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
                Text("Crear un calendario aquí no añade nada a la app Calendario hasta que entres y pulses «Suscribirse en Calendario». Al suscribirte aparece en la sección «Suscritos» (solo lectura) con su propio color. Si lo borras en Calendario, Grade no vuelve a añadirlo solo.")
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
                        title: "Sincronización directa (sin servidor)",
                        detail: sync.isEnabled ? "Activada · escribe en iCloud" : "Calendario editable en iCloud, o exportar .ics",
                        symbol: "calendar.badge.clock"
                    )
                }
            } header: {
                Text("Avanzado")
            } footer: {
                Text("Modo alternativo que escribe eventos en un calendario normal de tu iPhone (no aparece en «Suscritos»), o exporta un archivo .ics de una vez.")
            }
            #endif
        }
        .formStyle(.grouped)
        .navigationTitle("Calendario")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("¿Desactivar la sincronización directa?", isPresented: $isConfirmingDisableSync, titleVisibility: .visible) {
            Button("Desactivar y borrar calendarios de Grade", role: .destructive) { sync.disable(removing: true) }
            Button("Desactivar y dejar los eventos") { sync.disable(removing: false) }
        } message: {
            Text("Se quitan los calendarios creados por Grade en iCloud y Grade deja de tocar tu calendario del iPhone.")
        }
        #endif
        .navigationDestination(for: SubscribedCalendar.ID.self) { id in
            SubscribedCalendarView(id: id)
        }
        .navigationDestination(item: $opened) { id in
            SubscribedCalendarView(id: id)
        }
        .onAppear {
            feed.refreshState()
            feed.refreshAppleSubscriptions()
            #if os(iOS)
            sync.refreshStatus()
            #endif
        }
    }
}

private struct CalendarFeedRow: View {
    let calendar: SubscribedCalendar
    let count: Int
    let state: CalendarFeed.SubscriptionState

    private var statusText: String {
        switch state {
        case .notSubscribed: "Sin suscribir en este \(Device.name)"
        case .subscribedApple: "Suscrito · Calendario (Suscritos)"
        case .unsubscribedApple: "Quitado de Calendario · pulsa para suscribirte"
        case .copiedLink: "Enlace copiado (Google / Outlook)"
        }
    }

    private var statusColor: Color {
        switch state {
        case .subscribedApple: .green
        case .unsubscribedApple: .orange
        case .notSubscribed, .copiedLink: .secondary
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color(hex: calendar.colorHex) ?? .accentColor)
                .frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(calendar.name)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
                Text(count == 1 ? "1 evento" : "\(count) eventos")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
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
            let state = feed.subscriptionState(of: calendar)
            Form {
                Section {
                    statusRow(state)
                    if let url = CalendarFeed.subscribeURL(calendar) {
                        Button {
                            feed.markSubscribed(calendar.id)
                            openURL(url)
                        } label: {
                            Label(
                                isSubscribedInApple(state) ? "Volver a suscribirse en Calendario" : "Suscribirse en Calendario",
                                systemImage: "calendar.badge.plus"
                            )
                            .fontWeight(.semibold)
                        }
                    }
                    Button {
                        Pasteboard.copy(CalendarFeed.feedURL(calendar).absoluteString)
                        feed.markCopied(calendar.id)
                        copied = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(copied ? "Enlace copiado" : "Copiar enlace (Google, Outlook…)", systemImage: copied ? "checkmark" : "link")
                            Text(CalendarFeed.feedURL(calendar).absoluteString)
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    if case .subscribedApple(verified: false) = state {
                        Button("Ya me di de baja en Calendario", role: .destructive) {
                            feed.markUnsubscribed(calendar.id)
                        }
                    }
                } header: {
                    Text("Suscripción")
                } footer: {
                    Text(subscriptionFooter(state))
                }

                Section {
                    TextField("Nombre", text: Binding(
                        get: { calendar.name },
                        set: { name in feed.update(id) { $0.name = name.isEmpty ? "Grade" : name } }
                    ))
                    ColorPicker("Color", selection: Binding(
                        get: { Color(hex: calendar.colorHex) ?? .accentColor },
                        set: { color in feed.update(id) { $0.colorHex = color.hexString } }
                    ), supportsOpacity: false)
                } header: {
                    Text("Aspecto")
                } footer: {
                    Text("El nombre y el color con que llega a Calendario al suscribirte. Después, el color se cambia también en Calendario.")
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
            .onAppear { feed.refreshAppleSubscriptions() }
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

    private func isSubscribedInApple(_ state: CalendarFeed.SubscriptionState) -> Bool {
        if case .subscribedApple = state { return true }
        return false
    }

    @ViewBuilder
    private func statusRow(_ state: CalendarFeed.SubscriptionState) -> some View {
        let (title, detail, symbol, color): (String, String, String, Color) = switch state {
        case .notSubscribed:
            ("Sin suscribir en este \(Device.name)", "Todavía no aparece en la app Calendario.", "circle.dashed", .secondary)
        case .subscribedApple(verified: true):
            ("Suscrito en Calendario", "Aparece en la sección «Suscritos» de Calendario (solo lectura).", "checkmark.circle.fill", .green)
        case .subscribedApple(verified: false):
            ("Suscrito en este \(Device.name)", "Aparece en la sección «Suscritos» de Calendario (solo lectura).", "checkmark.circle.fill", .green)
        case .unsubscribedApple:
            ("No aparece en Calendario", "Se eliminó de la app Calendario y Grade no volverá a añadirlo.", "calendar.badge.minus", .orange)
        case .copiedLink:
            ("Enlace copiado", "Si lo pegaste en Google Calendar u Outlook, aparecerá allí (solo lectura).", "link.circle.fill", .accentColor)
        }
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(color)
        }
    }

    private func subscriptionFooter(_ state: CalendarFeed.SubscriptionState) -> String {
        switch state {
        case .notSubscribed, .unsubscribedApple:
            "Nada aparece en tu calendario hasta que pulses «Suscribirse en Calendario» (en iPhone o Mac se añadirá en «Suscritos») o pegues el enlace en Google Calendar (Otros calendarios → Desde URL)."
        case .subscribedApple:
            "Para dejar de verlo en el iPhone o el Mac, elimina la suscripción desde la app Calendario; Grade no volverá a añadirlo. Los cambios se refrescan según la frecuencia de tu calendario (en iPhone: Ajustes → Apps → Calendario → Cuentas → Obtener datos)."
        case .copiedLink:
            "También puedes suscribirte en la app Calendario de Apple pulsando «Suscribirse en Calendario»."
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
