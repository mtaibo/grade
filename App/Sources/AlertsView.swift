import Engine
import SwiftUI
import UserNotifications

// MARK: - A subject's alerts

/// «Alertas», from a subject's "…": every date it has with what each one will do, and a switch for
/// the whole subject. Each date opens its own alerts (`DateAlertEditor`).
struct SubjectAlertsView: View {
    let recordID: SubjectRecord.ID

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var editing: String?
    private var scheduler: AlertScheduler { .shared }

    var body: some View {
        NavigationStack {
            if let record = library.record(id: recordID) {
                let dates = record.alertableDates
                Form {
                    AlertPermissionSection()

                    Section {
                        Toggle(isOn: Binding(get: { !record.mutesAlerts }, set: { library.setMutesAlerts(!$0, in: recordID) })) {
                            Label("Avisos de \(record.subject.name)", systemImage: record.mutesAlerts ? "bell.slash" : "bell.badge")
                        }
                    } footer: {
                        Text(record.mutesAlerts
                             ? "Silenciada: ninguna de sus fechas te avisará."
                             : "Cada fecha sigue los avisos por defecto de Cuenta → Alertas, salvo que le pongas los suyos.")
                    }

                    if dates.isEmpty {
                        Section {
                            Text("Esta asignatura aún no tiene fechas. Ponlas en «Fechas» y aquí podrás elegir cuándo avisarte de cada una.")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        let exams = dates.filter { $0.key.hasPrefix("exam.") }
                        let others = dates.filter { !$0.key.hasPrefix("exam.") }
                        if !exams.isEmpty {
                            Section(record.subject.root.examTitle ?? "Examen") {
                                ForEach(exams) { row($0, record: record) }
                            }
                        }
                        if !others.isEmpty {
                            Section("Pruebas y entregas") {
                                ForEach(others) { row($0, record: record) }
                            }
                        }
                    }
                }
                .disabled(false)
                .navigationTitle("Alertas")
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(item: $editing) { key in
                    DateAlertEditor(recordID: recordID, key: key)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                }
                .task { await scheduler.requestAuthorizationIfNeeded() }
            }
        }
    }

    private func row(_ item: AlertableDate, record: SubjectRecord) -> some View {
        Button {
            editing = item.key
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .foregroundStyle(.primary)
                    Text(item.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(AlertSummary(record: record, item: item).text)
                        .font(.footnote)
                        .foregroundStyle(record.mutesAlerts ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// One line about a date's alerts: «Por defecto · 1 día antes, 1 hora antes», «Sin avisos»…
struct AlertSummary {
    let text: String
    /// Whether anything will go off.
    let isActive: Bool

    @MainActor
    init(record: SubjectRecord, item: AlertableDate, preferences: AlertPreferences? = nil) {
        let preferences = preferences ?? AlertScheduler.shared.preferences
        let alert = record.alert(for: item.key)
        let offsets = preferences.offsets(for: alert, kind: item.kind).sorted { $0.leadTime < $1.leadTime }
        let list = offsets.map(\.label).joined(separator: ", ").lowercasedFirst
        isActive = !record.mutesAlerts && preferences.isEnabled && !offsets.isEmpty
        if record.mutesAlerts {
            text = "Asignatura silenciada"
        } else if !preferences.isEnabled {
            text = "Avisos desactivados en Cuenta"
        } else {
            switch alert.mode {
            case .off: text = "Sin avisos"
            case .custom: text = offsets.isEmpty ? "Sin avisos" : list.capitalizedFirst
            case .standard: text = offsets.isEmpty ? "Por defecto · sin avisos" : "Por defecto · \(list)"
            }
        }
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - One date

/// The alerts of one date: the defaults, its own list, or none; and when each will go off.
struct DateAlertEditor: View {
    let recordID: SubjectRecord.ID
    let key: String

    @Environment(Library.self) private var library
    private var scheduler: AlertScheduler { .shared }

    var body: some View {
        if let record = library.record(id: recordID), let item = record.alertableDates.first(where: { $0.key == key }) {
            let alert = record.alert(for: key)
            Form {
                AlertPermissionSection()

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title)
                            .font(.headline)
                        Text(record.subject.name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Label {
                            Text(item.date, format: .dateTime.weekday(.wide).day().month(.wide).hour().minute())
                        } icon: {
                            Image(systemName: "calendar")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.tint)
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Picker("Avisos", selection: Binding(get: { alert.mode }, set: { mode in
                        var changed = alert
                        // A list of its own starts from what it had, so switching is never a blank page.
                        if mode == .custom, alert.mode != .custom {
                            changed.offsets = scheduler.preferences.offsets(for: item.kind)
                        }
                        changed.mode = mode
                        library.setAlert(changed, for: key, in: recordID)
                    })) {
                        Text("Por defecto").tag(DateAlert.Mode.standard)
                        Text("Personalizados").tag(DateAlert.Mode.custom)
                        Text("Ninguno").tag(DateAlert.Mode.off)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } footer: {
                    switch alert.mode {
                    case .standard: Text("Los avisos de Cuenta → Alertas para \(item.kind.title.lowercased()). Si los cambias allí, cambian aquí.")
                    case .custom: Text("Solo para esta fecha: elige todos los que quieras.")
                    case .off: Text("Esta fecha no te avisará, ni para recordarte apuntar la nota.")
                    }
                }

                switch alert.mode {
                case .standard:
                    Section("Avisos por defecto") {
                        let offsets = scheduler.preferences.offsets(for: item.kind).sorted { $0.leadTime < $1.leadTime }
                        if offsets.isEmpty {
                            Text("Ninguno").foregroundStyle(.secondary)
                        }
                        ForEach(offsets) { offset in
                            Label(offset.label, systemImage: "bell")
                        }
                    }
                case .custom:
                    OffsetListSections(offsets: Binding(get: { alert.offsets }, set: { offsets in
                        var changed = alert
                        changed.offsets = offsets
                        library.setAlert(changed, for: key, in: recordID)
                    }))
                case .off:
                    EmptyView()
                }

                if alert.mode != .off {
                    ScheduleSection(record: record, item: item)
                }
            }
            .navigationTitle("Alertas")
            .navigationBarTitleDisplayMode(.inline)
            .task { await scheduler.requestAuthorizationIfNeeded() }
        } else {
            ContentUnavailableView("Esta fecha ya no está", systemImage: "calendar.badge.exclamationmark")
        }
    }
}

/// «Cuándo te avisará»: the real moments, past ones left out.
private struct ScheduleSection: View {
    let record: SubjectRecord
    let item: AlertableDate

    @MainActor private var preferences: AlertPreferences { AlertScheduler.shared.preferences }

    var body: some View {
        let offsets = preferences.offsets(for: record.alert(for: item.key), kind: item.kind)
        let moments = Set(offsets).compactMap { offset in
            offset.fireDate(for: item.date).map { (offset: offset, date: $0) }
        }
        .filter { $0.date <= item.date }
        .sorted { $0.date < $1.date }
        Section {
            if record.mutesAlerts {
                Text("La asignatura está silenciada.").foregroundStyle(.secondary)
            } else if item.isGraded {
                Text("Ya tiene nota: no hace falta avisarte.").foregroundStyle(.secondary)
            } else if moments.isEmpty {
                Text("Ningún aviso.").foregroundStyle(.secondary)
            } else {
                ForEach(moments, id: \.offset) { moment in
                    HStack {
                        Text(moment.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                            .foregroundStyle(moment.date < .now ? .tertiary : .primary)
                            .strikethrough(moment.date < .now)
                        Spacer()
                        Text(moment.offset.label)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Cuándo te avisará")
        } footer: {
            if preferences.gradeReminder, !item.isGraded {
                Text("Y si después no has apuntado la nota, \(AlertPreferences.reminderPhrase(days: preferences.gradeReminderDays)) a las \(AlertOffset.clock(preferences.gradeReminderTime)) te lo recordará.")
            }
        }
    }
}

// MARK: - Picking offsets

/// The usual alerts with a tick each, then the user's own, and a way to add one.
struct OffsetListSections: View {
    @Binding var offsets: [AlertOffset]
    @State private var isAddingCustom = false

    var body: some View {
        Section("Avisos") {
            ForEach(AlertOffset.presets) { offset in
                Button {
                    toggle(offset)
                } label: {
                    HStack {
                        Text(offset.label)
                            .foregroundStyle(.primary)
                        Spacer()
                        if offsets.contains(offset) {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.tint)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }

        let custom = offsets.filter { !AlertOffset.presets.contains($0) }.sorted { $0.leadTime < $1.leadTime }
        Section {
            ForEach(custom) { offset in
                Label(offset.label, systemImage: "bell.badge")
            }
            .onDelete { indexes in
                let removed = indexes.map { custom[$0] }
                offsets.removeAll { removed.contains($0) }
            }
            Button("Añadir aviso personalizado", systemImage: "plus") { isAddingCustom = true }
        } header: {
            Text("Personalizados")
        } footer: {
            Text("Cualquier momento: 45 minutos antes, 3 días antes a las 10:00…")
        }
        .sheet(isPresented: $isAddingCustom) {
            CustomOffsetSheet { offset in
                if !offsets.contains(offset) { offsets.append(offset) }
            }
            .macSheetSize(width: 460, height: 480)
        }
    }

    private func toggle(_ offset: AlertOffset) {
        if let index = offsets.firstIndex(of: offset) {
            offsets.remove(at: index)
        } else {
            offsets.append(offset)
        }
    }
}

/// An alert of the user's own: so long before, or so many days before at a time.
private struct CustomOffsetSheet: View {
    let onAdd: (AlertOffset) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var style = Style.before
    @State private var amount = 45
    @State private var unit = Unit.minutes
    @State private var days = 1
    @State private var time = 9 * 60

    enum Style: String, CaseIterable {
        case before = "Antes"
        case atTime = "A una hora"
    }

    enum Unit: Int, CaseIterable {
        case minutes = 1, hours = 60, days = 1440, weeks = 10080

        func name(_ count: Int) -> String {
            switch self {
            case .minutes: count == 1 ? "minuto" : "minutos"
            case .hours: count == 1 ? "hora" : "horas"
            case .days: count == 1 ? "día" : "días"
            case .weeks: count == 1 ? "semana" : "semanas"
            }
        }

        var range: ClosedRange<Int> {
            switch self {
            case .minutes: 1...59
            case .hours: 1...23
            case .days: 1...30
            case .weeks: 1...8
            }
        }
    }

    private var offset: AlertOffset {
        switch style {
        case .before: .minutesBefore(amount * unit.rawValue)
        case .atTime: .daysBefore(days, at: time)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Tipo", selection: $style) {
                        ForEach(Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                switch style {
                case .before:
                    Section {
                        Stepper(value: $amount, in: unit.range) {
                            Text("\(amount) \(unit.name(amount))")
                                .monospacedDigit()
                        }
                        Picker("Unidad", selection: $unit) {
                            ForEach(Unit.allCases, id: \.self) { Text($0.name(2).capitalized).tag($0) }
                        }
                        .onChange(of: unit) { amount = min(max(amount, unit.range.lowerBound), unit.range.upperBound) }
                    }
                case .atTime:
                    Section {
                        Stepper(value: $days, in: 0...30) {
                            Text(days == 0 ? "El mismo día" : days == 1 ? "El día antes" : "\(days) días antes")
                        }
                        DatePicker("A las", selection: Binding.minutesOfDay($time), displayedComponents: .hourAndMinute)
                    }
                }
                Section {
                    Label(offset.label, systemImage: "bell.badge")
                        .foregroundStyle(.tint)
                } header: {
                    Text("Te avisará")
                }
            }
            .navigationTitle("Aviso personalizado")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        onAdd(offset)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension Binding where Value == Date {
    /// Minutes from midnight as a time of today, for an hour-and-minute picker.
    static func minutesOfDay(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.date(byAdding: .minute, value: minutes.wrappedValue, to: Calendar.current.startOfDay(for: .now)) ?? .now },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }
}

extension AlertPreferences {
    static func reminderPhrase(days: Int) -> String {
        switch days {
        case 0: "el mismo día"
        case 1: "al día siguiente"
        case 7: "a la semana"
        default: "a los \(days) días"
        }
    }
}

// MARK: - Permission

/// Only when the system won't show them: says so and how to fix it.
struct AlertPermissionSection: View {
    private var scheduler: AlertScheduler { .shared }

    var body: some View {
        if scheduler.status == .denied {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notificaciones desactivadas")
                            .font(.headline)
                        Text("Grade no puede avisarte hasta que las permitas en Ajustes.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "bell.slash.fill")
                        .foregroundStyle(.orange)
                }
                #if os(iOS)
                Button("Abrir Ajustes") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                #endif
            }
        }
    }
}

// MARK: - Cuenta → Alertas

/// What every date does unless it says otherwise, plus the daily summary, the reminder to write
/// grades down and which subjects are muted.
struct AlertsSettingsView: View {
    @Environment(Library.self) private var library
    @Bindable private var scheduler = AlertScheduler.shared

    var body: some View {
        Form {
            AlertPermissionSection()

            Section {
                Toggle(isOn: $scheduler.preferences.isEnabled) {
                    AccountRow(title: "Avisos", detail: scheduler.preferences.isEnabled ? "Te avisa antes de cada fecha" : "Desactivados", symbol: "bell.badge")
                }
            } footer: {
                if scheduler.preferences.isEnabled, scheduler.isAuthorized {
                    if let next = scheduler.nextFireDate {
                        Text("\(scheduler.pendingCount == 1 ? "1 aviso programado" : "\(scheduler.pendingCount) avisos programados"). El próximo, \(next.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())).")
                    } else {
                        Text("No hay ningún aviso programado: pon fechas en tus asignaturas.")
                    }
                }
            }

            if scheduler.preferences.isEnabled {
                Section {
                    ForEach([GradeCategory.exam, .quiz, .work, .other], id: \.self) { kind in
                        NavigationLink {
                            DefaultOffsetsView(kind: kind)
                        } label: {
                            let offsets = scheduler.preferences.offsets(for: kind).sorted { $0.leadTime < $1.leadTime }
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Circle().fill(kind.color).frame(width: 9, height: 9)
                                    Text(kind.title)
                                }
                                Text(offsets.isEmpty ? "Sin avisos" : offsets.map(\.label).joined(separator: ", "))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Por defecto")
                } footer: {
                    Text("Lo que hace cada fecha según su tipo. Desde «Alertas» en cada asignatura puedes darle a una fecha sus propios avisos.")
                }

                Section {
                    Toggle("Resumen del día", isOn: $scheduler.preferences.dailySummary)
                    if scheduler.preferences.dailySummary {
                        DatePicker("A las", selection: Binding.minutesOfDay($scheduler.preferences.dailySummaryTime), displayedComponents: .hourAndMinute)
                    }
                } footer: {
                    Text("Cada mañana con algo, una sola notificación con todo lo que tienes ese día.")
                }

                Section {
                    Toggle("Recordar apuntar la nota", isOn: $scheduler.preferences.gradeReminder)
                    if scheduler.preferences.gradeReminder {
                        Picker("Cuándo", selection: $scheduler.preferences.gradeReminderDays) {
                            ForEach([0, 1, 2, 3, 7], id: \.self) { days in
                                Text(AlertPreferences.reminderPhrase(days: days).capitalizedFirst).tag(days)
                            }
                        }
                        DatePicker("A las", selection: Binding.minutesOfDay($scheduler.preferences.gradeReminderTime), displayedComponents: .hourAndMinute)
                    }
                } footer: {
                    Text("Si una fecha pasa y aún no tiene nota, te lo recuerda para que sepas cómo vas.")
                }

                Section {
                    NavigationLink {
                        MutedSubjectsView()
                    } label: {
                        let muted = library.courses.flatMap(\.subjects).filter(\.mutesAlerts).count
                        AccountRow(title: "Por asignatura", detail: muted == 0 ? "Todas avisan" : muted == 1 ? "1 silenciada" : "\(muted) silenciadas", symbol: "books.vertical")
                    }
                    Button {
                        Task { await scheduler.sendTest() }
                    } label: {
                        AccountRow(title: "Probar una alerta", detail: "Llega en 5 segundos", symbol: "bell.and.waves.left.and.right")
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
        .navigationTitle("Alertas")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await scheduler.requestAuthorizationIfNeeded()
            await scheduler.reschedule()
        }
    }
}

private struct DefaultOffsetsView: View {
    let kind: GradeCategory
    @Bindable private var scheduler = AlertScheduler.shared

    var body: some View {
        Form {
            OffsetListSections(offsets: Binding(
                get: { scheduler.preferences.offsets(for: kind) },
                set: { scheduler.preferences.defaults[kind.rawValue] = $0 }
            ))
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Every subject of the current study with a switch.
private struct MutedSubjectsView: View {
    @Environment(Library.self) private var library

    var body: some View {
        Form {
            ForEach(library.courses.filter { !$0.subjects.isEmpty }) { course in
                Section(course.name(in: library.degree)) {
                    ForEach(course.subjects) { record in
                        let style = SubjectStyle(record)
                        Toggle(isOn: Binding(get: { !record.mutesAlerts }, set: { library.setMutesAlerts(!$0, in: record.id) })) {
                            Label {
                                Text(record.subject.name)
                            } icon: {
                                Image(systemName: style.symbol)
                                    .foregroundStyle(style.tint)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Por asignatura")
        .navigationBarTitleDisplayMode(.inline)
    }
}
