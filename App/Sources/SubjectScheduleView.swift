import SwiftUI

/// A subject's classes grouped by type: «Teoría» with its hours (Monday 9–11, Wednesday 10–11),
/// «Prácticas» with its own. Each hour is a weekly class of the timetable (`ScheduledClass`, with
/// the type as its `label`), so the Horario tab, the calendar and single-day changes see them as
/// usual. Used from the subject's "…" (`SubjectScheduleView`) and while creating a subject, before
/// it exists (`DraftScheduleSections`).
struct ClassType: Identifiable {
    let label: String
    let slots: [ScheduledClass]

    var id: String { label }
    var title: String { label.isEmpty ? "Clase" : label }

    /// "Lun 9:00 · Mié 10:00".
    var summary: String {
        slots.map { "\(ClassType.weekdayName($0.weekday, short: true)) \(AlertOffset.clock($0.start))" }.joined(separator: " · ")
    }

    static let suggestions = ["Teoría", "Prácticas", "Laboratorio", "Seminario", "Tutoría"]

    /// The weekdays from the locale's first one: (Calendar weekday, name).
    static var weekdays: [(number: Int, name: String)] {
        let calendar = Calendar.current
        return (0..<7).map { offset in
            let number = (calendar.firstWeekday - 1 + offset) % 7 + 1
            return (number, weekdayName(number, short: false))
        }
    }

    static func weekdayName(_ number: Int, short: Bool) -> String {
        let symbols = short ? Calendar.current.shortWeekdaySymbols : Calendar.current.weekdaySymbols
        return symbols[(number - 1 + 7) % 7].replacingOccurrences(of: ".", with: "").capitalized
    }

    /// Slots grouped by type, in the order the types first appear, each type's hours by weekday
    /// (from the locale's first) and time.
    static func group(_ slots: [ScheduledClass]) -> [ClassType] {
        let order = weekdays.map(\.number)
        var labels: [String] = []
        for slot in slots where !labels.contains(slot.label) { labels.append(slot.label) }
        return labels.map { label in
            ClassType(label: label, slots: slots.filter { $0.label == label }.sorted {
                ((order.firstIndex(of: $0.weekday) ?? 0), $0.start) < ((order.firstIndex(of: $1.weekday) ?? 0), $1.start)
            })
        }
    }
}

/// What the list can do, against the live timetable or a draft.
struct ClassTypeActions {
    var add: ([ScheduledClass]) -> Void
    /// The changed hour, and the day it changes from (`nil`: every week).
    var update: (ScheduledClass, Date?) -> Void
    var remove: (ScheduledClass.ID, Date?) -> Void
    var rename: (String, String) -> Void
    /// Whether a class has already been given: then changes can keep the weeks before.
    var hasStarted: (ScheduledClass) -> Bool
    var range: ClosedRange<Date>
}

/// The types with their hours, a way to add another hour to a type, and to add a type, in a form
/// of their own with `leading` above and `trailing` below. The sheet and the alerts hang off the
/// form itself: attached to a section inside it, SwiftUI closed the sheet as soon as it opened.
struct ClassTypeForm<Leading: View, Trailing: View>: View {
    let types: [ClassType]
    let actions: ClassTypeActions
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    @State private var editing: SlotEditorTarget?
    @State private var renaming: ClassType?
    @State private var newName = ""
    @State private var isNamingNewType = false
    @State private var isChoosingType = false

    var body: some View {
        Form {
            leading
            sections
            trailing
        }
        .sheet(item: $editing) { target in
            SlotEditor(target: target, actions: actions)
        }
        .confirmationDialog("¿Qué clase es?", isPresented: $isChoosingType, titleVisibility: .visible) {
            ForEach(ClassType.suggestions.filter { name in !types.contains { $0.label == name } }, id: \.self) { name in
                Button(name) { open(.new(label: name, template: nil)) }
            }
            Button("Otro…") {
                newName = ""
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    isNamingNewType = true
                }
            }
            Button("Cancelar", role: .cancel) {}
        }
        .alert("Nombre del tipo", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Teoría, Prácticas…", text: $newName)
            Button("Cancelar", role: .cancel) {}
            Button("Guardar") {
                if let renaming { actions.rename(renaming.label, newName.trimmingCharacters(in: .whitespaces)) }
            }
        }
        .alert("Nuevo tipo de clase", isPresented: $isNamingNewType) {
            TextField("Interactivas, Grupo B…", text: $newName)
            Button("Cancelar", role: .cancel) {}
            Button("Siguiente") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                Task {
                    // After the alert has gone, or the sheet won't show.
                    try? await Task.sleep(for: .milliseconds(300))
                    editing = .new(label: name, template: nil)
                }
            }
        }
    }

    /// Once the dialog has gone: presenting while it's still on screen loses the sheet.
    private func open(_ target: SlotEditorTarget) {
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            editing = target
        }
    }

    @ViewBuilder
    private var sections: some View {
        ForEach(types) { type in
            Section {
                ForEach(type.slots) { slot in
                    Button {
                        editing = .edit(slot)
                    } label: {
                        SlotRow(slot: slot)
                    }
                    .foregroundStyle(.primary)
                }
                Button("Añadir otra hora", systemImage: "plus") {
                    editing = .new(label: type.label, template: type.slots.last)
                }
            } header: {
                HStack {
                    Text(type.title)
                    Spacer()
                    Menu {
                        Button("Cambiar nombre", systemImage: "pencil") {
                            newName = type.label
                            renaming = type
                        }
                        Button("Quitar \(type.title.lowercased())", systemImage: "trash", role: .destructive) {
                            for slot in type.slots { actions.remove(slot.id, actions.hasStarted(slot) ? Calendar.current.startOfDay(for: .now) : nil) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .textCase(nil)
                    .accessibilityLabel("Opciones de \(type.title)")
                }
            }
        }

        Section {
            // A dialog rather than a menu: inside the new subject's sheet the menu didn't open.
            Button {
                isChoosingType = true
            } label: {
                Label(types.isEmpty ? "Añadir clases" : "Añadir otro tipo de clase", systemImage: "plus.circle.fill")
            }
        } footer: {
            Text(types.isEmpty
                 ? "Por ejemplo, Teoría los lunes y miércoles y Prácticas los jueves. Cada tipo puede tener todas las horas que quieras."
                 : "Toca una hora para cambiarla. Para quitar una clase solo un día (si falta el profesor), hazlo desde la pestaña Horario.")
        }
    }
}

private struct SlotRow: View {
    let slot: ScheduledClass

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(ClassType.weekdayName(slot.weekday, short: false)) · \(slot.timeText)")
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                let dateNote: String? = switch (slot.from, slot.until) {
                case let (from?, until?):
                    "\(from.formatted(.dateTime.day().month(.abbreviated))) – \(until.formatted(.dateTime.day().month(.abbreviated)))"
                case let (from?, nil) where from > .now:
                    "desde el \(from.formatted(.dateTime.day().month(.abbreviated)))"
                case let (nil, until?):
                    "hasta el \(until.formatted(.dateTime.day().month(.abbreviated)))"
                default:
                    nil
                }
                let details = [slot.room, dateNote]
                    .compactMap { $0 }.filter { !$0.isEmpty }
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
    }
}

enum SlotEditorTarget: Identifiable {
    /// A new hour for a type; `template` is the type's last one, to start from its time and room.
    case new(label: String, template: ScheduledClass?)
    case edit(ScheduledClass)

    var id: String {
        switch self {
        case .new(let label, _): "new-\(label)"
        case .edit(let slot): slot.id.uuidString
        }
    }
}

/// One hour of a type. A new one can go on several days at once (Monday and Wednesday, 9 to 11);
/// changing or removing one that has already been given asks from when.
private struct SlotEditor: View {
    let target: SlotEditorTarget
    let actions: ClassTypeActions

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ScheduledClass(title: "", weekday: 2, start: 9 * 60, end: 11 * 60)
    @State private var days: Set<Int> = []
    @State private var appliesFromDate = false
    @State private var changeDate = Calendar.current.startOfDay(for: .now)
    @State private var hasCustomDates = false
    @State private var fromDate = Calendar.current.startOfDay(for: .now)
    @State private var untilDate = Calendar.current.startOfDay(for: .now)
    @State private var isConfirmingDelete = false
    @State private var hasLoaded = false

    private var isNew: Bool { if case .new = target { true } else { false } }

    private var hasStarted: Bool {
        if case .edit(let slot) = target { actions.hasStarted(slot) } else { false }
    }

    private var isValid: Bool { draft.end > draft.start && (!isNew || !days.isEmpty) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isNew {
                        WeekdayChips(selection: $days)
                            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                    } else {
                        Picker("Día", selection: $draft.weekday) {
                            ForEach(ClassType.weekdays, id: \.number) { Text($0.name).tag($0.number) }
                        }
                    }
                } header: {
                    Text(isNew ? "Días" : "Día")
                } footer: {
                    if isNew { Text("Marca todos los días que tengas esta clase a la misma hora. Si otro día es a otra hora, añádela después.") }
                }

                Section("Hora") {
                    DatePicker("Empieza", selection: Binding.minutesOfDay($draft.start), displayedComponents: .hourAndMinute)
                    DatePicker("Termina", selection: Binding.minutesOfDay($draft.end), displayedComponents: .hourAndMinute)
                    if draft.end <= draft.start {
                        Text("Tiene que terminar después de empezar.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section("Aula") {
                    TextField("Aula (opcional)", text: $draft.room)
                }

                Section {
                    Toggle("Solo entre fechas", isOn: $hasCustomDates)
                    if hasCustomDates {
                        DatePicker("Desde", selection: $fromDate, in: actions.range, displayedComponents: .date)
                            .onChange(of: fromDate) { if untilDate < fromDate { untilDate = fromDate } }
                        DatePicker("Hasta", selection: $untilDate, in: fromDate...actions.range.upperBound, displayedComponents: .date)
                    }
                } header: {
                    Text("Fechas")
                } footer: {
                    Text(hasCustomDates
                         ? "Esta hora solo sale en el horario y el calendario entre estos dos días."
                         : "Por defecto se repite durante todo el horario.")
                }

                if hasStarted {
                    Section {
                        Picker("Aplicar", selection: $appliesFromDate) {
                            Text("Todas las semanas").tag(false)
                            Text("Desde una fecha").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        if appliesFromDate {
                            DatePicker("Desde el", selection: $changeDate, in: actions.range, displayedComponents: .date)
                        }
                    } header: {
                        Text("El cambio")
                    } footer: {
                        Text(appliesFromDate
                             ? "Las semanas de antes se quedan como estaban; desde ese día, la clase pasa a ser así."
                             : "Cambia la clase en todo el horario, también en las semanas que ya han pasado.")
                    }
                }

                if !isNew {
                    Section {
                        Button("Quitar esta hora", role: .destructive) { isConfirmingDelete = true }
                    }
                }
            }
            .navigationTitle(draft.label.isEmpty ? "Clase" : draft.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm, action: save)
                        .disabled(!isValid)
                }
            }
            .confirmationDialog("¿Quitar esta hora?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                if hasStarted {
                    Button("Desde hoy", role: .destructive) { remove(from: Calendar.current.startOfDay(for: .now)) }
                }
                Button(hasStarted ? "De todo el horario" : "Quitar", role: .destructive) { remove(from: nil) }
            } message: {
                if hasStarted { Text("«Desde hoy» deja las semanas en que sí la tuviste.") }
            }
            .onAppear(perform: load)
        }
        .presentationDetents([.large])
    }

    private func load() {
        guard !hasLoaded else { return }
        hasLoaded = true
        switch target {
        case .new(let label, let template):
            draft.label = label
            fromDate = actions.range.lowerBound
            untilDate = actions.range.upperBound
            if let template {
                draft.start = template.start
                draft.end = template.end
                draft.room = template.room
            }
        case .edit(let slot):
            draft = slot
            if slot.from != nil || slot.until != nil {
                hasCustomDates = true
                fromDate = slot.from ?? actions.range.lowerBound
                untilDate = max(slot.until ?? actions.range.upperBound, fromDate)
            } else {
                fromDate = actions.range.lowerBound
                untilDate = actions.range.upperBound
            }
        }
    }

    private func save() {
        var item = draft
        if hasCustomDates {
            item.from = Calendar.current.startOfDay(for: fromDate)
            item.until = Calendar.current.startOfDay(for: max(untilDate, fromDate))
        } else {
            item.from = nil
            item.until = nil
        }
        if isNew {
            actions.add(days.sorted().map { day in
                var slot = item
                slot.id = UUID()
                slot.weekday = day
                return slot
            })
        } else {
            actions.update(item, hasStarted && appliesFromDate ? changeDate : nil)
        }
        dismiss()
    }

    private func remove(from day: Date?) {
        actions.remove(draft.id, day)
        dismiss()
    }
}

/// L M X J V S D, several at once.
private struct WeekdayChips: View {
    @Binding var selection: Set<Int>
    @Environment(\.accent) private var accent

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ClassType.weekdays, id: \.number) { day in
                let isOn = selection.contains(day.number)
                Button {
                    if isOn { selection.remove(day.number) } else { selection.insert(day.number) }
                } label: {
                    // L M X J V S D.
                    Text(["D", "L", "M", "X", "J", "V", "S"][day.number - 1])
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .foregroundStyle(isOn ? .white : .primary)
                        .background(isOn ? AnyShapeStyle(accent) : AnyShapeStyle(.quaternary), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(day.name)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}

// MARK: - From a subject

/// «Horario», from a subject's "…": its classes in the timetable for now (or the one picked when
/// there are several). The first class makes a timetable if there's none yet.
struct SubjectScheduleView: View {
    let recordID: SubjectRecord.ID

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var chosenID: ClassSchedule.ID?

    private var schedule: ClassSchedule? {
        chosenID.flatMap { id in library.schedules.first { $0.id == id } } ?? library.schedule(for: .now)
    }

    var body: some View {
        let today = Calendar.current.startOfDay(for: .now)
        // Hours that have ended (changed from a date on) are history: not listed.
        let slots = (schedule?.classes ?? []).filter { $0.subjectID == recordID && ($0.until.map { $0 >= today } ?? true) }
        return NavigationStack {
            ClassTypeForm(types: ClassType.group(slots), actions: actions) {
                if library.schedules.count > 1, let schedule {
                    Section {
                        Picker("Horario", selection: Binding(get: { schedule.id }, set: { chosenID = $0 })) {
                            ForEach(library.schedules) { Text($0.name.isEmpty ? "Horario" : $0.name).tag($0.id) }
                        }
                    }
                }
            } trailing: {
                if let schedule {
                    let subjectOverrides = schedule.overrideEntries().filter { entry in
                        schedule.scheduledClass(id: entry.classID)?.subjectID == recordID
                    }
                    if !subjectOverrides.isEmpty {
                        Section {
                            ForEach(subjectOverrides) { entry in
                                if let item = schedule.scheduledClass(id: entry.classID) {
                                    OverrideRow(entry: entry, item: item, title: library.title(of: item))
                                        .swipeActions(edge: .trailing) {
                                            Button("Deshacer", role: .destructive) {
                                                library.updateSchedule(schedule.id) { $0.setOverride(nil, for: entry.id) }
                                            }
                                        }
                                }
                            }
                        } header: {
                            Text("Cambios de un día")
                        } footer: {
                            Text("Desliza para deshacer un cambio, o toca una clase en la pestaña Horario para añadir otro.")
                        }
                    }
                    Section {
                        Text("\(schedule.name.isEmpty ? "Horario" : schedule.name): del \(schedule.startDate.formatted(.dateTime.day().month(.wide))) al \(schedule.endDate.formatted(.dateTime.day().month(.wide))). Cámbialo en la pestaña Horario.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Horario")
            #if os(iOS)
            .navigationSubtitle(title)
            #endif
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private var title: String { library.record(id: recordID)?.subject.name ?? "" }

    /// The timetable to write to, made now if there's none.
    private func scheduleID() -> ClassSchedule.ID {
        if let schedule { return schedule.id }
        let made = ScheduleView.newSchedule(degree: library.degree)
        library.saveSchedule(made)
        chosenID = made.id
        return made.id
    }

    private var actions: ClassTypeActions {
        let schedule = schedule
        return ClassTypeActions(
            add: { slots in
                let id = scheduleID()
                library.updateSchedule(id) { schedule in
                    schedule.classes += slots.map { slot in
                        var slot = slot
                        slot.subjectID = recordID
                        slot.title = title
                        return slot
                    }
                }
            },
            update: { slot, day in
                guard let schedule else { return }
                library.updateSchedule(schedule.id) { schedule in
                    if let day { schedule.change(slot, from: day) } else if let index = schedule.classes.firstIndex(where: { $0.id == slot.id }) {
                        schedule.classes[index] = slot
                    }
                }
            },
            remove: { id, day in
                guard let schedule else { return }
                library.updateSchedule(schedule.id) { $0.remove(id, from: day) }
            },
            rename: { old, new in
                guard let schedule else { return }
                library.updateSchedule(schedule.id) { schedule in
                    for index in schedule.classes.indices where schedule.classes[index].subjectID == recordID && schedule.classes[index].label == old {
                        schedule.classes[index].label = new
                    }
                }
            },
            hasStarted: { slot in
                guard let schedule else { return false }
                let first = max(slot.from ?? schedule.startDate, schedule.startDate)
                return Calendar.current.startOfDay(for: .now) > Calendar.current.startOfDay(for: first)
            },
            range: (schedule?.startDate ?? .now)...(schedule?.endDate ?? .now.addingTimeInterval(86_400 * 120))
        )
    }
}

// MARK: - While creating a subject

/// The same list on hours kept aside until the subject is saved (nothing has been given yet, so
/// changes always apply to every week).
struct DraftScheduleView: View {
    @Binding var slots: [ScheduledClass]

    var body: some View {
        ClassTypeForm(types: ClassType.group(slots), actions: ClassTypeActions(
                add: { slots += $0 },
                update: { slot, _ in
                    if let index = slots.firstIndex(where: { $0.id == slot.id }) { slots[index] = slot }
                },
                remove: { id, _ in slots.removeAll { $0.id == id } },
                rename: { old, new in
                    for index in slots.indices where slots[index].label == old { slots[index].label = new }
                },
                hasStarted: { _ in false },
                range: Date.now...Date.now.addingTimeInterval(86_400 * 365)
        )) {
            EmptyView()
        } trailing: {
            EmptyView()
        }
        .navigationTitle("Horario")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension Library {
    /// Puts a new subject's hours in the timetable for now, making one if there's none.
    func addClasses(_ slots: [ScheduledClass], to recordID: SubjectRecord.ID, name: String) {
        guard !slots.isEmpty else { return }
        let schedule = schedule(for: .now) ?? {
            let made = ScheduleView.newSchedule(degree: degree)
            saveSchedule(made)
            return made
        }()
        updateSchedule(schedule.id) { schedule in
            schedule.classes += slots.map { slot in
                var slot = slot
                slot.subjectID = recordID
                slot.title = name
                return slot
            }
        }
    }
}
