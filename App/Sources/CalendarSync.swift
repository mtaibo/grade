#if os(iOS)
import EventKit
import Observation
import SwiftUI

/// Keeps the study's dates and classes in the iPhone's Calendar app: a «Grade» calendar of its own
/// (in iCloud when there is one, so it reaches every device), or one the user already has — a
/// Google account's included, which then shows in Google Calendar and Notion Calendar. Each kind
/// (exams, quizzes, hand-ins, other dates, classes) can go to a calendar of its own, share one with
/// others, or stay out. Every change in Grade adds, moves or removes its events; events it didn't
/// make are never touched.
@MainActor
@Observable
final class CalendarSync {
    static let shared = CalendarSync()

    /// Where one kind of event goes.
    enum Destination: Equatable {
        /// The main calendar (`calendarID`).
        case main
        /// Left out of the calendar.
        case none
        case calendar(String)
    }

    private(set) var status = EKEventStore.authorizationStatus(for: .event)
    /// Events Grade has in calendars after the last sync.
    private(set) var eventCount = 0
    private(set) var lastError: String?

    /// Per device, like notifications.
    private(set) var isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled)
    /// Where every kind goes unless it's been given another.
    private(set) var calendarID = UserDefaults.standard.string(forKey: Keys.calendar)
    /// By `CalendarGroup` raw value: a calendar id, or "none".
    private(set) var destinations = UserDefaults.standard.dictionary(forKey: Keys.destinations) as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(destinations, forKey: Keys.destinations) }
    }
    /// Calendars made here: turning the sync off deletes them whole, and one nothing uses any more goes.
    private(set) var ownedIDs: [String] = {
        let defaults = UserDefaults.standard
        if let ids = defaults.stringArray(forKey: Keys.owned) { return ids }
        // The first version kept just one, as a flag.
        if defaults.bool(forKey: "calendarSyncOwnsCalendar"), let id = defaults.string(forKey: Keys.calendar) { return [id] }
        return []
    }() {
        didSet { UserDefaults.standard.set(ownedIDs, forKey: Keys.owned) }
    }
    /// Each event, by `CalendarEventSpec.id`.
    private var eventIDs: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: Keys.events) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Keys.events) }
    }

    private enum Keys {
        static let enabled = "calendarSyncEnabled"
        static let calendar = "calendarSyncCalendar"
        static let owned = "calendarSyncOwnedCalendars"
        static let destinations = "calendarSyncDestinations"
        static let events = "calendarSyncEvents"
    }

    @ObservationIgnored weak var library: Library?
    @ObservationIgnored let store = EKEventStore()
    @ObservationIgnored private var task: Task<Void, Never>?

    var isAuthorized: Bool { status == .fullAccess }

    var calendar: EKCalendar? { calendarID.flatMap(store.calendar(withIdentifier:)) }

    var ownsMainCalendar: Bool { calendarID.map(ownedIDs.contains) ?? false }

    func destination(of group: CalendarGroup) -> Destination {
        switch destinations[group.rawValue] {
        case nil: .main
        case "none": .none
        case let id?: .calendar(id)
        }
    }

    /// The calendar a kind's events go to; `nil` when it's left out (or its calendar is gone, then
    /// the main one takes it).
    func calendar(for group: CalendarGroup) -> EKCalendar? {
        switch destination(of: group) {
        case .main: calendar
        case .none: nil
        case .calendar(let id): store.calendar(withIdentifier: id) ?? calendar
        }
    }

    /// Calendars that can take events, by account.
    var writableCalendars: [(source: String, calendars: [EKCalendar])] {
        let calendars = store.calendars(for: .event).filter(\.allowsContentModifications)
        return Dictionary(grouping: calendars, by: { $0.source.title })
            .map { ($0.key, $0.value.sorted { $0.title < $1.title }) }
            .sorted { $0.source < $1.source }
    }

    /// The calendars Grade made that still exist.
    var ownedCalendars: [EKCalendar] { ownedIDs.compactMap(store.calendar(withIdentifier:)) }

    func noteChange() {
        guard isEnabled else { return }
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            sync()
        }
    }

    func refreshStatus() {
        status = EKEventStore.authorizationStatus(for: .event)
    }

    /// Asks for access (full: updating and removing its own events needs it) and starts syncing,
    /// into `calendar` or, if nil, a new «Grade» calendar.
    func enable(into calendar: EKCalendar? = nil, tint: Color) async {
        lastError = nil
        if !isAuthorized {
            _ = try? await store.requestFullAccessToEvents()
            refreshStatus()
        }
        guard isAuthorized else { return }
        store.reset()
        guard let main = calendar ?? previousGradeCalendar() ?? makeCalendar(named: "Grade", tint: tint) else { return }
        setMain(main.calendarIdentifier)
        isEnabled = true
        UserDefaults.standard.set(true, forKey: Keys.enabled)
        sync()
    }

    /// Another main calendar, or a new «Grade» one: the events move there on the next sync.
    func moveMain(to calendar: EKCalendar?, name: String = "Grade", tint: Color) {
        guard let target = calendar ?? makeCalendar(named: name, tint: tint) else { return }
        setMain(target.calendarIdentifier)
        sync()
    }

    func setDestination(_ destination: Destination, for group: CalendarGroup) {
        switch destination {
        case .main: destinations[group.rawValue] = nil
        case .none: destinations[group.rawValue] = "none"
        case .calendar(let id): destinations[group.rawValue] = id == calendarID ? nil : id
        }
        sync()
    }

    /// A new calendar for one kind (or for several, picked afterwards for the others).
    func newCalendar(named name: String, for group: CalendarGroup, tint: Color) {
        guard let made = makeCalendar(named: name, tint: tint) else { return }
        setDestination(.calendar(made.calendarIdentifier), for: group)
    }

    /// Stops syncing. `removing`: takes Grade's events out too, and the calendars it made.
    func disable(removing: Bool) {
        if removing { removeEverything() }
        isEnabled = false
        UserDefaults.standard.set(false, forKey: Keys.enabled)
        eventIDs = [:]
        eventCount = 0
    }

    func sync() {
        refreshStatus()
        guard isEnabled, isAuthorized, let library, !library.isWaitingForFile else { return }
        guard calendar != nil else {
            // The user deleted the calendar in Apple Calendar: respect that and turn sync off
            // instead of silently recreating it.
            disable(removing: false)
            return
        }
        // If the user deleted a per-kind calendar that Grade owned, stop writing that kind
        // rather than recreating it or dumping its events into the main calendar.
        var removedOwned = false
        for group in CalendarGroup.allCases {
            if case .calendar(let id) = destination(of: group),
               store.calendar(withIdentifier: id) == nil,
               ownedIDs.contains(id) {
                destinations[group.rawValue] = "none"
                ownedIDs.removeAll { $0 == id }
                removedOwned = true
            }
        }
        if removedOwned { store.reset() }
        var ids = eventIDs
        // Kinds left out simply aren't wanted: their events go.
        let specs = library.calendarEvents.compactMap { spec in calendar(for: spec.group).map { (spec, $0) } }
        let wanted = Set(specs.map(\.0.id))
        // Grade's events where they are now, found by the key in their URL rather than only by the
        // identifier this device kept: that one can change when iCloud syncs, and it's lost with a
        // reinstall or a new iPhone. Two events with one key are a duplicate: one goes.
        var found: [String: EKEvent] = [:]
        var duplicates: [EKEvent] = []
        let window = specs.map(\.0.start).min().map { ($0, specs.map(\.0.end).max() ?? $0) }
        for event in gradeEvents(in: calendarsInUse, from: window?.0, to: window?.1) {
            guard let key = CalendarEventSpec.key(in: event.url) else { continue }
            if let first = found[key] {
                // Keep the one this device knows, if it's one of them.
                if ids[key] == event.eventIdentifier {
                    duplicates.append(first)
                    found[key] = event
                } else {
                    duplicates.append(event)
                }
            } else {
                found[key] = event
            }
        }
        var kept: [(id: String, event: EKEvent)] = []
        var removed: Set<String> = []
        do {
            for (spec, target) in specs {
                let event = found[spec.id] ?? ids[spec.id].flatMap { store.event(withIdentifier: $0) } ?? EKEvent(eventStore: store)
                kept.append((spec.id, event))
                guard event.calendar == nil || event.title != spec.title || event.startDate != spec.start || event.endDate != spec.end
                        || event.notes != spec.notes || (event.location ?? "") != spec.location
                        || event.calendar?.calendarIdentifier != target.calendarIdentifier || event.url != spec.url else {
                    continue
                }
                event.title = spec.title
                event.startDate = spec.start
                event.endDate = spec.end
                event.notes = spec.notes
                event.location = spec.location.isEmpty ? nil : spec.location
                event.url = spec.url
                event.calendar = target
                try store.save(event, span: .thisEvent, commit: false)
            }
            func remove(_ event: EKEvent) throws {
                guard let identifier = event.eventIdentifier, removed.insert(identifier).inserted else { return }
                try store.remove(event, span: .thisEvent, commit: false)
            }
            for event in duplicates { try remove(event) }
            for (key, event) in found where !wanted.contains(key) { try remove(event) }
            for (id, eventID) in ids where !wanted.contains(id) {
                if let event = store.event(withIdentifier: eventID) { try remove(event) }
            }
            try store.commit()
            // A new event's identifier is only sure once saved for good.
            ids = [:]
            for (id, event) in kept {
                if let eventID = event.eventIdentifier { ids[id] = eventID }
            }
            eventIDs = ids
            eventCount = ids.count
            lastError = nil
            removeUnusedCalendars()
        } catch {
            store.reset()
            lastError = "No se han podido guardar las fechas en el calendario."
        }
    }

    /// The calendars Grade puts events in: the main one, each kind's and the ones it made.
    private var calendarsInUse: [EKCalendar] {
        var seen: Set<String> = []
        let all = [calendar] + CalendarGroup.allCases.map { calendar(for: $0) } + ownedCalendars.map { Optional($0) }
        return all.compactMap { $0 }.filter { seen.insert($0.calendarIdentifier).inserted }
    }

    /// Every event Grade made in those calendars, around the dates it has now (and at least the
    /// year either side of today, where old ones may linger). Asked a year at a time: Calendario
    /// only answers for a few years at once.
    private func gradeEvents(in calendars: [EKCalendar], from first: Date?, to last: Date?) -> [EKEvent] {
        guard !calendars.isEmpty else { return [] }
        let now = Date.now
        let start = min(first ?? now, now).addingTimeInterval(-366 * 86_400)
        let end = max(last ?? now, now).addingTimeInterval(366 * 86_400)
        var events: [EKEvent] = []
        var seen: Set<String> = []
        var chunkStart = start
        while chunkStart < end {
            let chunkEnd = min(chunkStart.addingTimeInterval(365 * 86_400), end)
            let predicate = store.predicateForEvents(withStart: chunkStart, end: chunkEnd, calendars: calendars)
            for event in store.events(matching: predicate) where CalendarEventSpec.key(in: event.url) != nil {
                // An event across two chunks comes back twice: it's still one event.
                if let identifier = event.eventIdentifier, !seen.insert(identifier).inserted { continue }
                events.append(event)
            }
            chunkStart = chunkEnd
        }
        return events
    }

    /// A «Grade» calendar left from before (a reinstall, a new iPhone restored from iCloud) that
    /// still has Grade's events: used again, and owned again, instead of making a second one.
    private func previousGradeCalendar() -> EKCalendar? {
        let candidates = store.calendars(for: .event).filter { $0.allowsContentModifications && $0.title == "Grade" }
        guard let calendar = candidates.first(where: { !gradeEvents(in: [$0], from: nil, to: nil).isEmpty }) else { return nil }
        if !ownedIDs.contains(calendar.calendarIdentifier) { ownedIDs.append(calendar.calendarIdentifier) }
        return calendar
    }

    private func setMain(_ id: String) {
        calendarID = id
        UserDefaults.standard.set(id, forKey: Keys.calendar)
        // A kind pointed at the new main calendar just follows it now.
        destinations = destinations.filter { $0.value != id }
    }

    /// Calendars Grade made that no kind goes to any more are deleted (their events have moved).
    private func removeUnusedCalendars() {
        let used = Set([calendarID].compactMap { $0 } + destinations.values)
        for id in ownedIDs where !used.contains(id) {
            if let calendar = store.calendar(withIdentifier: id) { try? store.removeCalendar(calendar, commit: true) }
            ownedIDs.removeAll { $0 == id }
        }
    }

    /// In iCloud if the iPhone has it, else wherever new calendars go, else on the device alone.
    private func makeCalendar(named name: String, tint: Color) -> EKCalendar? {
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = name
        calendar.cgColor = UIColor(tint).cgColor
        let sources = store.sources
        let candidates = [
            sources.first { $0.sourceType == .calDAV && $0.title.localizedCaseInsensitiveContains("iCloud") },
            store.defaultCalendarForNewEvents?.source,
            sources.first { $0.sourceType == .local },
        ].compactMap { $0 }
        for source in candidates {
            calendar.source = source
            if (try? store.saveCalendar(calendar, commit: true)) != nil {
                ownedIDs.append(calendar.calendarIdentifier)
                return calendar
            }
        }
        lastError = "No se ha podido crear el calendario «\(name)»."
        return nil
    }

    private func removeEverything() {
        let owned = Set(ownedIDs)
        // In the user's own calendars only Grade's events go; its own calendars go whole below.
        let known = eventIDs.values.compactMap { store.event(withIdentifier: $0) }
        let keyed = gradeEvents(in: calendarsInUse.filter { !owned.contains($0.calendarIdentifier) }, from: nil, to: nil)
        var removed: Set<String> = []
        for event in known + keyed where !owned.contains(event.calendar.calendarIdentifier) {
            guard let identifier = event.eventIdentifier, removed.insert(identifier).inserted else { continue }
            try? store.remove(event, span: .thisEvent, commit: false)
        }
        try? store.commit()
        for calendar in ownedCalendars { try? store.removeCalendar(calendar, commit: true) }
        ownedIDs = []
        eventIDs = [:]
        eventCount = 0
        calendarID = nil
        destinations = [:]
        UserDefaults.standard.removeObject(forKey: Keys.calendar)
    }
}

// MARK: - Screen

/// Cuenta → «Calendario»: the dates and classes in Calendario (and through it Google or Notion),
/// each kind where the user wants it, or everything as a file.
struct CalendarSyncView: View {
    @Environment(Library.self) private var library
    @Environment(\.accent) private var accent
    @Environment(\.openURL) private var openURL
    @Bindable private var sync = CalendarSync.shared
    @State private var isConfirmingOff = false
    /// The main calendar is being changed (`.some(nil)`), or one kind's (`.some(group)`).
    @State private var picking: PickTarget?

    enum PickTarget: Identifiable {
        case main
        case group(CalendarGroup)

        var id: String {
            switch self {
            case .main: "main"
            case .group(let group): group.rawValue
            }
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { sync.isEnabled }, set: { on in
                    if on { Task { await sync.enable(tint: accent) } } else { isConfirmingOff = true }
                })) {
                    AccountRow(title: "Escribir en iCloud", detail: summary, symbol: "calendar.badge.plus")
                }
            } footer: {
                Text("Modo alternativo sin servidor: crea un calendario normal editable en tu cuenta de iCloud (no aparece en «Suscritos»). Para usar calendarios suscritos de solo lectura, deja esto desactivado y usa «Calendarios para suscribirte». Si borras el calendario desde la app Calendario, esta sincronización se desactiva sola.")
            }

            if sync.status == .denied || sync.status == .restricted || sync.status == .writeOnly {
                Section {
                    Label("Grade necesita acceso completo al Calendario para poder actualizar sus fechas.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Button("Abrir Ajustes") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }

            if let error = sync.lastError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }

            if sync.isEnabled, let main = sync.calendar {
                Section {
                    Button { picking = .main } label: {
                        CalendarRow(title: main.title, detail: main.source.title, color: Color(cgColor: main.cgColor))
                    }
                } header: {
                    Text("Calendario principal")
                } footer: {
                    Text("Donde va todo lo que no tenga otro. El calendario «Grade» se guarda en iCloud y te sale en todos tus dispositivos Apple. Para verlo en Google Calendar o Notion Calendar, añade tu cuenta de Google en Ajustes → Apps → Calendario y elige uno de sus calendarios.")
                }

                Section {
                    ForEach(CalendarGroup.allCases) { group in
                        Button { picking = .group(group) } label: {
                            groupRow(group)
                        }
                    }
                } header: {
                    Text("Por tipo")
                } footer: {
                    Text("Cada tipo puede ir a su propio calendario, compartir uno con otros (elige el mismo para Controles y Trabajos, por ejemplo) o no añadirse.")
                }

                Section {
                    Button("Sincronizar ahora", systemImage: "arrow.triangle.2.circlepath") { sync.sync() }
                    Button("Abrir Calendario", systemImage: "calendar") {
                        if let url = URL(string: "calshow://") { openURL(url) }
                    }
                }
            }

            Section {
                Button {
                    exportFile()
                } label: {
                    AccountRow(title: "Exportar archivo .ics", detail: "Para importarlo en Google, Notion, Outlook…", symbol: "square.and.arrow.up")
                }
                .foregroundStyle(.primary)
            } header: {
                Text("Una sola vez")
            } footer: {
                Text("Una copia de tus fechas y clases de ahora. No se actualiza: si cambias algo, tendrás que exportarla otra vez.")
            }
        }
        .navigationTitle("Sincronización directa")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            sync.refreshStatus()
            if sync.isEnabled { sync.sync() }
        }
        .confirmationDialog("¿Quitar tus fechas del Calendario?", isPresented: $isConfirmingOff, titleVisibility: .visible) {
            Button("Quitar las fechas", role: .destructive) { sync.disable(removing: true) }
            Button("Dejarlas como están") { sync.disable(removing: false) }
        } message: {
            Text("Se borran los calendarios que creó Grade y los eventos que añadió a los tuyos; lo demás no se toca.")
        }
        .sheet(item: $picking) { target in
            CalendarPicker(target: target, tint: accent)
        }
    }

    private func groupRow(_ group: CalendarGroup) -> some View {
        let destination = sync.destination(of: group)
        let target = sync.calendar(for: group)
        return HStack(spacing: 12) {
            Image(systemName: group.symbol)
                .foregroundStyle(.tint)
                .frame(width: 24)
            Text(group.title)
                .foregroundStyle(.primary)
            Spacer()
            if destination == .none {
                Text("No se añade")
                    .foregroundStyle(.secondary)
            } else if let target {
                Circle()
                    .fill(Color(cgColor: target.cgColor))
                    .frame(width: 10, height: 10)
                Text(target.title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
    }

    private var summary: String {
        guard sync.isEnabled else { return "Desactivado" }
        return sync.eventCount == 1 ? "1 evento en tu calendario" : "\(sync.eventCount) eventos en tu calendario"
    }

    private func exportFile() {
        let text = ICSWriter.ics(library.calendarEvents, name: library.hasStudy ? library.degree.displayName : "Grade")
        let folder = URL.temporaryDirectory.appending(path: "Calendar/\(UUID().uuidString)")
        try? FileManager.default.removeItem(at: URL.temporaryDirectory.appending(path: "Calendar"))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "Grade.ics")
        guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        ShareSheet.present(url)
    }
}

private struct CalendarRow: View {
    let title: String
    let detail: String
    let color: Color
    var isSelected = false

    var body: some View {
        HStack {
            Circle()
                .fill(color)
                .frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(.primary)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isSelected {
                Image(systemName: "checkmark")
                    .foregroundStyle(.tint)
            }
        }
        .contentShape(.rect)
    }
}

/// Where the main calendar or one kind goes: Grade's calendars first, a new one, the user's own by
/// account, and for a kind, the main calendar or nowhere.
private struct CalendarPicker: View {
    let target: CalendarSyncView.PickTarget
    let tint: Color

    @Environment(\.dismiss) private var dismiss
    @State private var isNaming = false
    @State private var newName = ""
    private var sync: CalendarSync { .shared }

    private var group: CalendarGroup? {
        if case .group(let group) = target { group } else { nil }
    }

    private var currentID: String? {
        guard let group else { return sync.calendarID }
        switch sync.destination(of: group) {
        case .main: return sync.calendarID
        case .none: return nil
        case .calendar(let id): return id
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let group {
                    Section {
                        Button {
                            sync.setDestination(.main, for: group)
                            dismiss()
                        } label: {
                            CalendarRow(title: "El principal", detail: sync.calendar?.title ?? "", color: sync.calendar.map { Color(cgColor: $0.cgColor) } ?? .gray, isSelected: sync.destination(of: group) == .main)
                        }
                        Button {
                            sync.setDestination(.none, for: group)
                            dismiss()
                        } label: {
                            CalendarRow(title: "No añadir", detail: "\(group.title) no salen en el calendario", color: .clear, isSelected: sync.destination(of: group) == .none)
                        }
                    }
                }

                Section {
                    Button {
                        newName = group.map { "Grade · \($0.title)" } ?? "Grade"
                        isNaming = true
                    } label: {
                        Label("Nuevo calendario…", systemImage: "plus.circle")
                    }
                } footer: {
                    Text("Se crea en iCloud. Ponle el nombre que quieras: luego puedes elegirlo también para otros tipos.")
                }

                let owned = Set(sync.ownedIDs)
                let ownedCalendars = sync.ownedCalendars
                if !ownedCalendars.isEmpty {
                    Section("De Grade") {
                        ForEach(ownedCalendars, id: \.calendarIdentifier) { row($0) }
                    }
                }
                ForEach(sync.writableCalendars, id: \.source) { account in
                    let others = account.calendars.filter { !owned.contains($0.calendarIdentifier) }
                    if !others.isEmpty {
                        Section(account.source) {
                            ForEach(others, id: \.calendarIdentifier) { row($0) }
                        }
                    }
                }
            }
            .navigationTitle(group?.title ?? "Calendario principal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .alert("Nuevo calendario", isPresented: $isNaming) {
                TextField("Nombre", text: $newName)
                Button("Cancelar", role: .cancel) {}
                Button("Crear") {
                    let name = newName.trimmingCharacters(in: .whitespaces).isEmpty ? "Grade" : newName
                    if let group {
                        sync.newCalendar(named: name, for: group, tint: tint)
                    } else {
                        sync.moveMain(to: nil, name: name, tint: tint)
                    }
                    dismiss()
                }
            }
        }
    }

    private func row(_ calendar: EKCalendar) -> some View {
        Button {
            if let group {
                sync.setDestination(.calendar(calendar.calendarIdentifier), for: group)
            } else {
                sync.moveMain(to: calendar, tint: tint)
            }
            dismiss()
        } label: {
            CalendarRow(title: calendar.title, detail: "", color: Color(cgColor: calendar.cgColor), isSelected: calendar.calendarIdentifier == currentID)
        }
    }
}
#endif
