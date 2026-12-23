import SwiftUI

/// «Horario»: the week's classes on a timetable, with the actual dates of the week shown (arrows or
/// a swipe change week), a class left out or moved for one day greyed or marked, and holidays
/// without classes. Tapping a class opens that day's class: leave it out, change it just that day,
/// or edit it for every week (or from a date on). Classes go to the Calendar too, if it's on.
struct ScheduleView: View {
    let isCurrentTab: Bool

    @Environment(Library.self) private var library
    /// The Monday (or the locale's first weekday) of the week on screen.
    @State private var weekStart = ScheduleView.startOfWeek(.now)
    @State private var step = 1
    /// Picked by hand from «Horarios»; otherwise the one for the week on screen.
    @State private var chosenScheduleID: ClassSchedule.ID?
    @State private var editingSchedule: ClassSchedule?
    @State private var editingClass: ClassEditorTarget?
    @State private var openOccurrence: ClassOccurrence?
    @State private var isShowingExceptions = false
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = 40

    static func startOfWeek(_ date: Date) -> Date {
        Calendar.current.dateInterval(of: .weekOfYear, for: date)?.start ?? Calendar.current.startOfDay(for: date)
    }

    private var schedule: ClassSchedule? {
        chosenScheduleID.flatMap { id in library.schedules.first { $0.id == id } }
            ?? library.schedule(for: weekStart.addingTimeInterval(3 * 86_400))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let schedule {
                        header(schedule)
                        NextClassCard(schedule: schedule)
                        weekBar(schedule)
                        WeekGrid(schedule: schedule, weekStart: weekStart) { openOccurrence = $0 }
                            .id(weekStart)
                            .transition(.asymmetric(
                                insertion: .move(edge: step > 0 ? .trailing : .leading).combined(with: .opacity),
                                removal: .move(edge: step > 0 ? .leading : .trailing).combined(with: .opacity)
                            ))
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 24).onEnded { drag in
                                    let width = drag.translation.width
                                    guard abs(width) > 60, abs(width) > abs(drag.translation.height) else { return }
                                    move(width < 0 ? 1 : -1)
                                }
                            )
                        if schedule.classes.isEmpty {
                            Button {
                                editingClass = .new(scheduleID: schedule.id)
                            } label: {
                                Label("Añadir tu primera clase", systemImage: "plus")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassProminent)
                            .controlSize(.large)
                        }
                        let exceptionsCount = schedule.overrideEntries().count
                        if exceptionsCount > 0 {
                            Button {
                                isShowingExceptions = true
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "arrow.triangle.swap")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.tint)
                                        .frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Cambios de un día")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(exceptionsCount == 1 ? "1 clase cancelada o movida" : "\(exceptionsCount) clases canceladas o movidas")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .card(padding: 14)
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Text("Horario")
                            .font(.system(size: titleSize, weight: .bold, design: .rounded))
                            .padding(.leading, 4)
                        ContentUnavailableView {
                            Label("Sin horario", systemImage: "clock")
                        } description: {
                            Text("Añade tus clases: Grade te las enseña cada semana, te deja quitar las que no hay y las lleva a tu calendario.")
                        } actions: {
                            Button("Crear horario") { editingSchedule = ScheduleView.newSchedule(degree: library.degree) }
                                .buttonStyle(.glassProminent)
                        }
                        .padding(.top, 60)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
                .macTopMargin()
                .macReadableWidth()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let schedule {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Añadir clase", systemImage: "plus") { editingClass = .new(scheduleID: schedule.id) }
                            Button("Editar horario", systemImage: "slider.horizontal.3") { editingSchedule = schedule }
                            Button("Cambios de un día", systemImage: "arrow.triangle.swap") { isShowingExceptions = true }
                            Divider()
                            if library.schedules.count > 1 {
                                Picker(selection: Binding(get: { schedule.id }, set: { id in
                                    chosenScheduleID = id
                                    if let picked = library.schedules.first(where: { $0.id == id }), !picked.contains(weekStart.addingTimeInterval(3 * 86_400)) {
                                        jump(to: picked.contains(.now) ? .now : picked.startDate)
                                    }
                                })) {
                                    ForEach(library.schedules) { Text($0.name.isEmpty ? "Horario" : $0.name).tag($0.id) }
                                } label: {
                                    Label("Horarios", systemImage: "rectangle.stack")
                                }
                                .pickerStyle(.menu)
                            }
                            Button("Nuevo horario", systemImage: "rectangle.stack.badge.plus") {
                                editingSchedule = ScheduleView.newSchedule(degree: library.degree, after: library.schedules.last)
                            }
                            Divider()
                            NavigationLink {
                                CalendarSubscriptionView()
                            } label: {
                                Label("Calendario", systemImage: "calendar.badge.plus")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuIndicator(.hidden)
                        .accessibilityLabel("Más opciones")
                    }
                }
            }
            .sheet(item: $editingSchedule) { schedule in
                ScheduleEditor(schedule: schedule) { saved in
                    chosenScheduleID = saved?.id
                    if let saved, !saved.contains(weekStart.addingTimeInterval(3 * 86_400)) {
                        jump(to: saved.contains(.now) ? .now : saved.startDate)
                    }
                }
                .macSheetSize()
            }
            .sheet(item: $editingClass) { target in
                ClassEditor(target: target)
                    .macSheetSize()
            }
            .sheet(item: $openOccurrence) { occurrence in
                OccurrenceSheet(occurrence: occurrence) { item in
                    openOccurrence = nil
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        editingClass = .edit(scheduleID: occurrence.scheduleID, classID: item.id, day: occurrence.day)
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $isShowingExceptions) {
                if let schedule {
                    ScheduleExceptionsView(scheduleID: schedule.id) { occurrence in
                        isShowingExceptions = false
                        jump(to: occurrence.day)
                        Task {
                            try? await Task.sleep(for: .milliseconds(350))
                            openOccurrence = occurrence
                        }
                    }
                    .macSheetSize()
                }
            }
            .onChange(of: isCurrentTab) {
                guard !isCurrentTab else { return }
                weekStart = Self.startOfWeek(.now)
                chosenScheduleID = nil
            }
        }
    }

    private func header(_ schedule: ClassSchedule) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Horario")
                .font(.system(size: titleSize, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Button {
                editingSchedule = schedule
            } label: {
                HStack(spacing: 4) {
                    Text("\(schedule.name.isEmpty ? "Horario" : schedule.name) · \(schedule.startDate.formatted(.dateTime.day().month(.abbreviated))) – \(schedule.endDate.formatted(.dateTime.day().month(.abbreviated)))")
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Cambiar el nombre, las fechas o los días sin clase del horario")
        }
        .padding(.leading, 4)
    }

    private func weekBar(_ schedule: ClassSchedule) -> some View {
        let end = Calendar.current.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        let isThisWeek = Calendar.current.isDate(weekStart, equalTo: .now, toGranularity: .weekOfYear)
        return HStack(spacing: 18) {
            Text("\(weekStart.formatted(.dateTime.day().month(.abbreviated))) – \(end.formatted(.dateTime.day().month(.abbreviated)))")
                .font(.system(.headline, design: .rounded))
                .contentTransition(.numericText())
            if !isThisWeek {
                Button("Hoy") { jump(to: .now) }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
            }
            Spacer()
            Button { move(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Semana anterior")
            Button { move(1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Semana siguiente")
        }
        .font(.title3.weight(.semibold))
        .padding(.horizontal, 4)
    }

    private func move(_ weeks: Int) {
        guard let new = Calendar.current.date(byAdding: .weekOfYear, value: weeks, to: weekStart) else { return }
        step = weeks
        withAnimation(.smooth(duration: 0.3)) { weekStart = new }
    }

    private func jump(to date: Date) {
        let new = Self.startOfWeek(date)
        step = new > weekStart ? 1 : -1
        withAnimation(.smooth(duration: 0.3)) { weekStart = new }
    }

    /// From this week to four months on, named after the term it starts in.
    static func newSchedule(degree: DegreeSettings, after previous: ClassSchedule? = nil) -> ClassSchedule {
        let calendar = Calendar.current
        let start = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0.endDate) }.map(startOfWeek) ?? startOfWeek(.now)
        let end = calendar.date(byAdding: .month, value: 4, to: start) ?? start
        return ClassSchedule(name: degree.termName.isEmpty ? "Horario" : degree.termName, startDate: start, endDate: end)
    }
}

// MARK: - The week

/// Monday to Friday (and the weekend days with classes) side by side, hours down the left, each
/// class a block in its subject's colour, as tall as it lasts.
private struct WeekGrid: View {
    let schedule: ClassSchedule
    let weekStart: Date
    let onTap: (ClassOccurrence) -> Void

    @Environment(Library.self) private var library
    @Environment(\.accent) private var accent
    private let hourHeight: CGFloat = 54
    private let axisWidth: CGFloat = 30

    private var calendar: Calendar { .current }

    private var days: [Date] {
        let all = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) }
        let weekdaysWithClasses = Set(schedule.classes.map(\.weekday))
        return all.filter { day in
            let weekday = calendar.component(.weekday, from: day)
            return !calendar.isDateInWeekend(day) || weekdaysWithClasses.contains(weekday)
        }
    }

    /// From the hour of the earliest class to that of the latest end (8 to 14 with nothing yet).
    private var hours: ClosedRange<Int> {
        let starts = schedule.classes.map(\.start), ends = schedule.classes.map(\.end)
        let first = (starts.min() ?? 8 * 60) / 60
        let last = Int((Double(ends.max() ?? 14 * 60) / 60).rounded(.up))
        return min(first, 23)...max(last, first + 1)
    }

    var body: some View {
        let occurrences = schedule.occurrences(from: weekStart, through: days.last ?? weekStart)
        let hours = hours
        let height = CGFloat(hours.count - 1) * hourHeight
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Color.clear.frame(width: axisWidth, height: 1)
                ForEach(days, id: \.self) { day in
                    let isToday = calendar.isDateInToday(day)
                    VStack(spacing: 2) {
                        Text(day.formatted(.dateTime.weekday(.abbreviated)).replacingOccurrences(of: ".", with: "").uppercased())
                            .font(.system(.caption2, design: .rounded).weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(day.formatted(.dateTime.day()))
                            .font(.system(.subheadline, design: .rounded).weight(isToday ? .bold : .medium))
                            .foregroundStyle(isToday ? .white : .primary)
                            .frame(width: 28, height: 28)
                            .background { if isToday { Circle().fill(accent) } }
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            HStack(alignment: .top, spacing: 4) {
                VStack(spacing: 0) {
                    ForEach(Array(hours), id: \.self) { hour in
                        Text("\(hour)")
                            .font(.system(.caption2, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .frame(width: axisWidth, height: hour == hours.upperBound ? 0 : hourHeight, alignment: .topTrailing)
                            .offset(y: -6)
                    }
                }
                ForEach(days, id: \.self) { day in
                    dayColumn(day, occurrences: occurrences.filter { calendar.isDate($0.day, inSameDayAs: day) }, hours: hours, height: height)
                }
            }
            .frame(height: height)
            .background(alignment: .top) {
                // A faint line on every hour.
                VStack(spacing: 0) {
                    ForEach(0..<(hours.count - 1), id: \.self) { _ in
                        Rectangle().fill(.quaternary).frame(height: 0.5)
                            .frame(maxHeight: hourHeight, alignment: .top)
                    }
                }
                .padding(.leading, axisWidth + 4)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
    }

    private func dayColumn(_ day: Date, occurrences: [ClassOccurrence], hours: ClosedRange<Int>, height: CGFloat) -> some View {
        let free = schedule.freeDays.first { $0.contains(day) }
        let outside = !schedule.contains(day)
        return ZStack(alignment: .top) {
            if let free {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.quaternary.opacity(0.5))
                Text(free.name.isEmpty ? "Sin clase" : free.name)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(-90))
                    .fixedSize()
                    .frame(maxHeight: .infinity)
            } else if outside {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.quaternary.opacity(0.25))
            }
            GeometryReader { proxy in
                let lanes = Self.lanes(for: occurrences)
                ForEach(occurrences) { occurrence in
                    if let item = schedule.scheduledClass(id: occurrence.classID), let lane = lanes[occurrence.id] {
                        let top = minutes(occurrence.start) - CGFloat(hours.lowerBound * 60)
                        let length = max(minutes(occurrence.end) - minutes(occurrence.start), 20)
                        let width = proxy.size.width / CGFloat(lane.count)
                        ClassBlock(occurrence: occurrence, item: item, title: library.title(of: item), tint: tint(of: item))
                            .frame(width: width - (lane.count > 1 ? 1 : 0), height: length / 60 * hourHeight - 2)
                            .offset(x: width * CGFloat(lane.index), y: top / 60 * hourHeight + 1)
                            .onTapGesture { onTap(occurrence) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: height, alignment: .top)
        .clipped()
    }

    /// Classes at the same time share the column side by side: each gets a lane, and every class
    /// in a run of overlapping ones knows how many lanes that run needs.
    static func lanes(for occurrences: [ClassOccurrence]) -> [String: (index: Int, count: Int)] {
        var result: [String: (index: Int, count: Int)] = [:]
        var group: [(id: String, lane: Int)] = []
        var laneEnds: [Date] = []
        var groupEnd = Date.distantPast
        func close() {
            for member in group { result[member.id] = (member.lane, max(laneEnds.count, 1)) }
            group = []
            laneEnds = []
        }
        for occurrence in occurrences.sorted(by: { $0.start < $1.start }) {
            if occurrence.start >= groupEnd { close() }
            let lane = laneEnds.firstIndex { $0 <= occurrence.start } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(occurrence.end) } else { laneEnds[lane] = occurrence.end }
            group.append((occurrence.id, lane))
            groupEnd = max(groupEnd, occurrence.end)
        }
        close()
        return result
    }

    private func minutes(_ date: Date) -> CGFloat {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return CGFloat((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }

    private func tint(of item: ScheduledClass) -> Color {
        item.subjectID.flatMap(library.record(id:)).map { SubjectStyle($0).tint } ?? .gray
    }
}

private struct ClassBlock: View {
    let occurrence: ClassOccurrence
    let item: ScheduledClass
    let title: String
    let tint: Color

    var body: some View {
        let isOff = !occurrence.takesPlace
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(3)
                // Shrinks a long word rather than splitting it ("Operativ-os").
                .minimumScaleFactor(0.6)
                .allowsTightening(true)
                .strikethrough(isOff)
            if !item.label.isEmpty {
                Text(item.label)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            if !occurrence.room.isEmpty {
                Text(occurrence.room)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isOff ? Color.gray.opacity(0.12) : tint.opacity(0.2), in: .rect(cornerRadius: 7))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 7, bottomLeadingRadius: 7)
                .fill(isOff ? Color.gray.opacity(0.5) : tint)
                .frame(width: 3)
        }
        .overlay(alignment: .topTrailing) {
            if occurrence.isChanged && occurrence.takesPlace {
                Image(systemName: "arrow.triangle.swap")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(tint)
                    .padding(3)
            }
        }
        .opacity(isOff ? 0.7 : 1)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(occurrence.start.formatted(date: .omitted, time: .shortened))\(isOff ? ", no hay clase" : "")")
        .accessibilityAddTraits(.isButton)
    }
}

/// «Ahora» or «Siguiente»: the class on now, or the next one.
private struct NextClassCard: View {
    let schedule: ClassSchedule
    @Environment(Library.self) private var library

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let next = schedule.next(after: context.date), let item = schedule.scheduledClass(id: next.classID) {
                let isNow = next.start <= context.date
                let tint = item.subjectID.flatMap(library.record(id:)).map { SubjectStyle($0).tint } ?? .gray
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(isNow ? "AHORA" : "SIGUIENTE")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(tint)
                        Text(library.title(of: item) + (item.label.isEmpty ? "" : " · \(item.label)"))
                            .font(.headline)
                            .lineLimit(1)
                        Text([Self.when(next, now: context.date), next.room].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isNow {
                        // How much of the class has gone by, as a ring.
                        let fraction = min(max(context.date.timeIntervalSince(next.start) / max(next.end.timeIntervalSince(next.start), 1), 0), 1)
                        ZStack {
                            Circle().stroke(tint.opacity(0.2), lineWidth: 5)
                            Circle().trim(from: 0, to: fraction)
                                .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Text("\(Int(next.end.timeIntervalSince(context.date) / 60))′")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                        }
                        .frame(width: 40, height: 40)
                        .accessibilityLabel("Quedan \(Int(next.end.timeIntervalSince(context.date) / 60)) minutos")
                    }
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
            }
        }
    }

    static func when(_ occurrence: ClassOccurrence, now: Date) -> String {
        let time = "\(occurrence.start.formatted(date: .omitted, time: .shortened)) – \(occurrence.end.formatted(date: .omitted, time: .shortened))"
        if occurrence.start <= now { return "Hasta las \(occurrence.end.formatted(date: .omitted, time: .shortened))" }
        if Calendar.current.isDateInToday(occurrence.start) { return "Hoy, \(time)" }
        if Calendar.current.isDateInTomorrow(occurrence.start) { return "Mañana, \(time)" }
        return occurrence.start.formatted(.dateTime.weekday(.wide)).capitalized + ", \(time)"
    }
}

// MARK: - One day's class

/// A class on one day: what it is, and leaving it out, changing it just that day, or editing it.
private struct OccurrenceSheet: View {
    let occurrence: ClassOccurrence
    let onEdit: (ScheduledClass) -> Void

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var isChangingDay = false
    @State private var start = Date.now
    @State private var end = Date.now
    @State private var room = ""
    @State private var note = ""

    private var schedule: ClassSchedule? { library.schedules.first { $0.id == occurrence.scheduleID } }

    /// The occurrence as it is now in the library (it changes under this sheet).
    private var current: ClassOccurrence {
        schedule?.occurrences(from: occurrence.day, through: occurrence.day).first { $0.id == occurrence.id } ?? occurrence
    }

    var body: some View {
        NavigationStack {
            if let schedule, let item = schedule.scheduledClass(id: occurrence.classID) {
                let current = current
                Form {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(library.title(of: item))
                                .font(.title3.bold())
                            if !item.label.isEmpty {
                                Text(item.label).foregroundStyle(.secondary)
                            }
                            Label(current.day.formatted(.dateTime.weekday(.wide).day().month(.wide)), systemImage: "calendar")
                                .padding(.top, 6)
                            Label("\(current.start.formatted(date: .omitted, time: .shortened)) – \(current.end.formatted(date: .omitted, time: .shortened))", systemImage: "clock")
                            if !current.room.isEmpty {
                                Label(current.room, systemImage: "mappin.and.ellipse")
                            }
                        }
                        .font(.subheadline)
                        if let free = current.freeDay {
                            Label("\(free.isEmpty ? "Día sin clase" : free): no hay clase", systemImage: "sun.max")
                                .foregroundStyle(.orange)
                        } else if current.isCancelled {
                            Label("Esta clase no se da" + (current.note.isEmpty ? "" : ": \(current.note)"), systemImage: "xmark.circle")
                                .foregroundStyle(.red)
                        } else if current.isChanged {
                            Label("Cambiada solo este día" + (current.note.isEmpty ? "" : ": \(current.note)"), systemImage: "arrow.triangle.swap")
                                .foregroundStyle(.tint)
                        }
                    }

                    if current.freeDay == nil {
                        let hasOverride = schedule.overrides[occurrence.id] != nil
                        Section {
                            if current.isCancelled {
                                Button("Recuperar la clase", systemImage: "arrow.uturn.backward") {
                                    setOverride(nil)
                                }
                                TextField("Motivo (opcional)", text: Binding(
                                    get: { current.note },
                                    set: { text in
                                        var change = schedule.overrides[occurrence.id] ?? ClassOverride(isCancelled: true)
                                        change.isCancelled = true
                                        change.note = text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : text
                                        setOverride(change)
                                    }
                                ))
                            } else {
                                Button("No hay clase este día", systemImage: "xmark.circle", role: .destructive) {
                                    var change = schedule.overrides[occurrence.id] ?? ClassOverride()
                                    change.isCancelled = true
                                    setOverride(change)
                                }
                            }
                            Button("Cambiar solo este día", systemImage: "arrow.triangle.swap") {
                                start = current.start
                                end = current.end
                                room = current.room
                                note = current.note
                                withAnimation { isChangingDay.toggle() }
                            }
                            if hasOverride && !current.isCancelled {
                                Button("Dejarla como siempre", systemImage: "arrow.uturn.backward", role: .destructive) {
                                    setOverride(nil)
                                    withAnimation { isChangingDay = false }
                                }
                            }
                        } footer: {
                            Text("Por ejemplo, si falta el profesor o la clase cambia de hora o de aula. Las demás semanas no cambian.")
                        }

                        if isChangingDay {
                            Section("Solo el \(current.day.formatted(.dateTime.day().month(.wide)))") {
                                // The time only: the class stays on its day, so the week and Calendario agree.
                                DatePicker("Empieza", selection: $start, displayedComponents: .hourAndMinute)
                                DatePicker("Termina", selection: $end, in: start..., displayedComponents: .hourAndMinute)
                                TextField("Aula", text: $room)
                                TextField("Nota (opcional)", text: $note)
                                Button("Guardar este día") {
                                    let planned = item
                                    let day = occurrence.day
                                    let plannedStart = Calendar.current.date(minutes: planned.start, on: day)
                                    let plannedEnd = Calendar.current.date(minutes: planned.end, on: day)
                                    var change = schedule.overrides[occurrence.id] ?? ClassOverride()
                                    change.isCancelled = false
                                    change.start = start == plannedStart ? nil : start
                                    change.end = end == plannedEnd ? nil : max(end, start)
                                    change.room = room == planned.room ? nil : room
                                    change.note = note.trimmingCharacters(in: .whitespaces).isEmpty ? nil : note
                                    setOverride(change)
                                    withAnimation { isChangingDay = false }
                                }
                            }
                        }
                    }

                    Section {
                        Button("Editar la clase de cada semana", systemImage: "slider.horizontal.3") { onEdit(item) }
                    }
                }
                .navigationTitle("Clase")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                }
            } else {
                ContentUnavailableView("Esta clase ya no está", systemImage: "clock.badge.xmark")
            }
        }
    }

    private func setOverride(_ change: ClassOverride?) {
        library.updateSchedule(occurrence.scheduleID) { $0.setOverride(change, for: occurrence.id) }
    }
}

// MARK: - Editing a class

enum ClassEditorTarget: Identifiable {
    case new(scheduleID: ClassSchedule.ID)
    /// `day`: the day it was opened from, where a change "from a date" starts.
    case edit(scheduleID: ClassSchedule.ID, classID: ScheduledClass.ID, day: Date?)

    var id: String {
        switch self {
        case .new(let id): "new-\(id)"
        case .edit(_, let classID, _): classID.uuidString
        }
    }

    var scheduleID: ClassSchedule.ID {
        switch self {
        case .new(let id), .edit(let id, _, _): id
        }
    }
}

/// A weekly class: subject (or a title of its own), type, day, time and room. Changing one that
/// has already started asks from when: every week, or from a date on, leaving the weeks before as
/// they were.
private struct ClassEditor: View {
    let target: ClassEditorTarget

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ScheduledClass(title: "", weekday: 2, start: 9 * 60, end: 11 * 60)
    @State private var original: ScheduledClass?
    @State private var appliesFromDate = false
    @State private var changeDate = Calendar.current.startOfDay(for: .now)
    @State private var hasCustomDates = false
    @State private var fromDate = Calendar.current.startOfDay(for: .now)
    @State private var untilDate = Calendar.current.startOfDay(for: .now)
    @State private var isConfirmingDelete = false
    @State private var hasLoaded = false

    private static let labels = ["Teoría", "Prácticas", "Laboratorio", "Seminario", "Tutoría"]

    private var schedule: ClassSchedule? { library.schedules.first { $0.id == target.scheduleID } }

    /// It's already been given at least once: a change can keep the weeks before.
    private var hasStarted: Bool {
        guard let original, let schedule else { return false }
        let first = max(original.from ?? schedule.startDate, schedule.startDate)
        return Calendar.current.startOfDay(for: .now) > Calendar.current.startOfDay(for: first)
    }

    private var weekdays: [(number: Int, name: String)] {
        let calendar = Calendar.current
        let names = calendar.weekdaySymbols
        return (0..<7).map { offset in
            let number = (calendar.firstWeekday - 1 + offset) % 7 + 1
            return (number, names[number - 1].capitalized)
        }
    }

    private var subjects: [SubjectRecord] { library.courses.flatMap(\.subjects) }

    private var isValid: Bool {
        draft.end > draft.start && (draft.subjectID != nil || !draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Asignatura", selection: $draft.subjectID) {
                        Text("Otra").tag(UUID?.none)
                        ForEach(subjects) { record in
                            Text(record.subject.name).tag(Optional(record.id))
                        }
                    }
                    if draft.subjectID == nil {
                        TextField("Nombre (tutoría, idiomas…)", text: $draft.title)
                    }
                }

                Section {
                    TextField("Tipo (opcional)", text: $draft.label)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Self.labels, id: \.self) { label in
                                Button(label) { draft.label = draft.label == label ? "" : label }
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .tint(draft.label == label ? .accentColor : .secondary)
                                    .controlSize(.small)
                            }
                        }
                    }
                } header: {
                    Text("Tipo de clase")
                }

                Section("Cuándo") {
                    Picker("Día", selection: $draft.weekday) {
                        ForEach(weekdays, id: \.number) { Text($0.name).tag($0.number) }
                    }
                    DatePicker("Empieza", selection: Binding.minutesOfDay($draft.start), displayedComponents: .hourAndMinute)
                    DatePicker("Termina", selection: Binding.minutesOfDay($draft.end), displayedComponents: .hourAndMinute)
                    if draft.end <= draft.start {
                        Text("Tiene que terminar después de empezar.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section("Dónde") {
                    TextField("Aula", text: $draft.room)
                }

                if let schedule {
                    let bounds = schedule.startDate...max(schedule.endDate, schedule.startDate)
                    Section {
                        Toggle("Solo entre fechas", isOn: $hasCustomDates)
                        if hasCustomDates {
                            DatePicker("Desde", selection: $fromDate, in: bounds, displayedComponents: .date)
                                .onChange(of: fromDate) { if untilDate < fromDate { untilDate = fromDate } }
                            DatePicker("Hasta", selection: $untilDate, in: fromDate...bounds.upperBound, displayedComponents: .date)
                        }
                    } header: {
                        Text("Fechas")
                    } footer: {
                        Text(hasCustomDates
                             ? "Esta clase solo sale en el horario y el calendario entre estos dos días."
                             : "Por defecto se repite durante todo el horario (\(schedule.startDate.formatted(.dateTime.day().month(.abbreviated))) – \(schedule.endDate.formatted(.dateTime.day().month(.abbreviated)))).")
                    }
                }

                if original != nil, hasStarted {
                    Section {
                        Picker("Aplicar", selection: $appliesFromDate) {
                            Text("Todas las semanas").tag(false)
                            Text("Desde una fecha").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        if appliesFromDate {
                            DatePicker("Desde el", selection: $changeDate, in: (schedule?.startDate ?? .distantPast)...(schedule?.endDate ?? .distantFuture), displayedComponents: .date)
                        }
                    } header: {
                        Text("El cambio")
                    } footer: {
                        Text(appliesFromDate
                             ? "Las semanas de antes se quedan como estaban; desde ese día, la clase pasa a ser así."
                             : "Cambia la clase en todo el horario, también en las semanas que ya han pasado.")
                    }
                }

                if original != nil {
                    Section {
                        Button("Eliminar clase", role: .destructive) { isConfirmingDelete = true }
                    }
                }
            }
            .navigationTitle(original == nil ? "Nueva clase" : "Editar clase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { save() }
                        .disabled(!isValid)
                }
            }
            .confirmationDialog("¿Eliminar la clase?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                if hasStarted {
                    Button("Desde \(changeDate.formatted(.dateTime.day().month(.wide)))", role: .destructive) { delete(from: changeDate) }
                }
                Button(hasStarted ? "De todo el horario" : "Eliminar", role: .destructive) { delete(from: nil) }
            } message: {
                Text(hasStarted ? "Puedes quitarla solo a partir de una fecha y dejar las semanas en que sí la tuviste." : "Desaparece del horario y del calendario.")
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard !hasLoaded else { return }
        hasLoaded = true
        if case .edit(_, let classID, let day) = target, let item = schedule?.scheduledClass(id: classID) {
            draft = item
            original = item
            if let day { changeDate = max(Calendar.current.startOfDay(for: day), Calendar.current.startOfDay(for: .now)) }
            if item.from != nil || item.until != nil {
                hasCustomDates = true
                fromDate = item.from ?? schedule?.startDate ?? Calendar.current.startOfDay(for: .now)
                untilDate = max(item.until ?? schedule?.endDate ?? fromDate, fromDate)
            } else if let schedule {
                fromDate = schedule.startDate
                untilDate = max(schedule.endDate, schedule.startDate)
            }
        } else {
            if let schedule {
                fromDate = schedule.startDate
                untilDate = max(schedule.endDate, schedule.startDate)
            }
            if let first = subjects.first(where: { record in !(schedule?.classes.contains { $0.subjectID == record.id } ?? false) }) {
                draft.subjectID = first.id
            }
        }
    }

    private func save() {
        var item = draft
        if let id = item.subjectID, let record = library.record(id: id) { item.title = record.subject.name }
        if hasCustomDates {
            let start = Calendar.current.startOfDay(for: fromDate)
            let end = Calendar.current.startOfDay(for: max(untilDate, fromDate))
            item.from = start
            item.until = end
        } else {
            item.from = nil
            item.until = nil
        }
        library.updateSchedule(target.scheduleID) { schedule in
            if original != nil, hasStarted, appliesFromDate {
                schedule.change(item, from: changeDate)
            } else if let index = schedule.classes.firstIndex(where: { $0.id == item.id }) {
                schedule.classes[index] = item
            } else {
                schedule.classes.append(item)
            }
        }
        dismiss()
    }

    private func delete(from day: Date?) {
        library.updateSchedule(target.scheduleID) { $0.remove(draft.id, from: day) }
        dismiss()
    }
}

// MARK: - Editing a schedule

/// Name, first and last day, and the days without class. `onDone` gets the saved schedule (nil
/// when deleted or cancelled).
private struct ScheduleEditor: View {
    let schedule: ClassSchedule
    let onDone: (ClassSchedule?) -> Void

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ClassSchedule
    @State private var addingFree: FreePeriod?
    @State private var isConfirmingDelete = false

    init(schedule: ClassSchedule, onDone: @escaping (ClassSchedule?) -> Void) {
        self.schedule = schedule
        self.onDone = onDone
        _draft = State(initialValue: schedule)
    }

    private var isNew: Bool { !library.schedules.contains { $0.id == schedule.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nombre (1º Cuatrimestre…)", text: $draft.name)
                }
                Section {
                    DatePicker("Empieza", selection: $draft.startDate, displayedComponents: .date)
                    DatePicker("Termina", selection: $draft.endDate, in: draft.startDate..., displayedComponents: .date)
                } header: {
                    Text("Fechas")
                } footer: {
                    Text("Las clases se repiten cada semana entre estos dos días. Para el siguiente cuatrimestre, crea otro horario.")
                }
                Section {
                    ForEach(draft.freeDays.sorted { $0.start < $1.start }) { free in
                        Button {
                            addingFree = free
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(free.name.isEmpty ? "Sin clase" : free.name)
                                    .foregroundStyle(.primary)
                                Text(Calendar.current.isDate(free.start, inSameDayAs: free.end)
                                     ? free.start.formatted(.dateTime.weekday(.wide).day().month(.wide))
                                     : "\(free.start.formatted(.dateTime.day().month(.abbreviated))) – \(free.end.formatted(.dateTime.day().month(.abbreviated)))")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { indexes in
                        let sorted = draft.freeDays.sorted { $0.start < $1.start }
                        let removed = Set(indexes.map { sorted[$0].id })
                        draft.freeDays.removeAll { removed.contains($0.id) }
                    }
                    Button("Añadir días sin clase", systemImage: "plus") {
                        let day = Calendar.current.startOfDay(for: .now)
                        addingFree = FreePeriod(name: "", start: day, end: day)
                    }
                } header: {
                    Text("Días sin clase")
                } footer: {
                    Text("Festivos, puentes o vacaciones: esos días no sale ninguna clase, tampoco en el calendario.")
                }
                let entries = draft.overrideEntries()
                if !entries.isEmpty {
                    Section {
                        ForEach(entries) { entry in
                            if let item = draft.scheduledClass(id: entry.classID) {
                                OverrideRow(entry: entry, item: item, title: library.title(of: item))
                            }
                        }
                        .onDelete { indexes in
                            for index in indexes {
                                draft.setOverride(nil, for: entries[index].id)
                            }
                        }
                    } header: {
                        Text("Cambios de un día")
                    } footer: {
                        Text("Clases canceladas o cambiadas solo un día. Desliza para deshacer un cambio.")
                    }
                }
                if !isNew {
                    Section {
                        Button("Eliminar horario", role: .destructive) { isConfirmingDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "Nuevo horario" : "Editar horario")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        onDone(nil)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        var saved = draft
                        saved.startDate = Calendar.current.startOfDay(for: saved.startDate)
                        saved.endDate = Calendar.current.startOfDay(for: max(saved.endDate, saved.startDate))
                        library.saveSchedule(saved)
                        onDone(saved)
                        dismiss()
                    }
                }
            }
            .sheet(item: $addingFree) { free in
                FreePeriodEditor(period: free) { saved in
                    draft.freeDays.removeAll { $0.id == saved.id }
                    draft.freeDays.append(saved)
                }
            }
            .confirmationDialog("¿Eliminar el horario?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("Eliminar horario", role: .destructive) {
                    library.deleteSchedule(id: schedule.id)
                    onDone(nil)
                    dismiss()
                }
            } message: {
                Text("Se borran sus clases, aquí y en el calendario.")
            }
        }
    }
}

private struct FreePeriodEditor: View {
    let onSave: (FreePeriod) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FreePeriod

    init(period: FreePeriod, onSave: @escaping (FreePeriod) -> Void) {
        self.onSave = onSave
        _draft = State(initialValue: period)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Nombre (Navidad, puente…)", text: $draft.name)
                DatePicker("Desde", selection: $draft.start, displayedComponents: .date)
                DatePicker("Hasta", selection: $draft.end, in: draft.start..., displayedComponents: .date)
            }
            .navigationTitle("Días sin clase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        var saved = draft
                        saved.end = max(saved.end, saved.start)
                        onSave(saved)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Single-day exceptions

/// One row describing a single-day class exception (cancelled or moved time/room), reused in
/// `ScheduleExceptionsView`, `ScheduleEditor` and `SubjectScheduleView`.
struct OverrideRow: View {
    let entry: ClassSchedule.OverrideEntry
    let item: ScheduledClass
    let title: String

    private var summary: String {
        if entry.override.isCancelled {
            return "Cancelada"
        }
        var parts: [String] = []
        if entry.override.start != nil || entry.override.end != nil {
            let start = entry.override.start ?? Calendar.current.date(minutes: item.start, on: entry.day) ?? entry.day
            let plannedEnd = Calendar.current.date(minutes: max(item.end, item.start), on: entry.day) ?? entry.day
            let plannedStart = Calendar.current.date(minutes: item.start, on: entry.day) ?? entry.day
            let end = entry.override.end ?? (entry.override.start != nil ? start.addingTimeInterval(plannedEnd.timeIntervalSince(plannedStart)) : plannedEnd)
            parts.append("\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))")
        }
        if let room = entry.override.room, !room.isEmpty {
            parts.append(room)
        }
        return parts.isEmpty ? "Cambiada" : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(item.label.isEmpty ? title : "\(title) · \(item.label)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(entry.day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: entry.override.isCancelled ? "xmark.circle.fill" : "arrow.triangle.swap")
                    .font(.caption)
                Text(summary)
                    .font(.footnote.weight(.medium))
            }
            .foregroundStyle(entry.override.isCancelled ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
            if let note = entry.override.note, !note.isEmpty {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Every single-day exception in a timetable, with one-tap jump to edit and swipe/button to undo.
private struct ScheduleExceptionsView: View {
    let scheduleID: ClassSchedule.ID
    let onOpen: (ClassOccurrence) -> Void

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingClearAll = false

    private var schedule: ClassSchedule? { library.schedules.first { $0.id == scheduleID } }

    var body: some View {
        NavigationStack {
            if let schedule {
                let entries = schedule.overrideEntries()
                let today = Calendar.current.startOfDay(for: .now)
                let upcoming = entries.filter { $0.day >= today }
                let past = entries.filter { $0.day < today }
                Group {
                    if entries.isEmpty {
                        ContentUnavailableView(
                            "Sin cambios de un día",
                            systemImage: "arrow.triangle.swap",
                            description: Text("Toca cualquier clase en el horario para cancelarla o cambiarla de hora o aula solo ese día.")
                        )
                    } else {
                        Form {
                            if !upcoming.isEmpty {
                                Section(past.isEmpty ? "Excepciones" : "Próximos") {
                                    rows(upcoming, in: schedule)
                                }
                            }
                            if !past.isEmpty {
                                Section("Pasados") {
                                    rows(past.reversed(), in: schedule)
                                }
                            }
                            if entries.count > 1 {
                                Section {
                                    Button("Deshacer todos los cambios", role: .destructive) {
                                        isConfirmingClearAll = true
                                    }
                                }
                            }
                        }
                        .formStyle(.grouped)
                    }
                }
                .navigationTitle("Cambios de un día")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                }
                .confirmationDialog("¿Deshacer todos los cambios de un día?", isPresented: $isConfirmingClearAll, titleVisibility: .visible) {
                    Button("Deshacer todos", role: .destructive) {
                        library.updateSchedule(scheduleID) { $0.overrides.removeAll() }
                    }
                } message: {
                    Text("Todas las clases canceladas o movidas volverán a su horario normal.")
                }
            } else {
                ContentUnavailableView("Este horario ya no está", systemImage: "clock.badge.xmark")
            }
        }
    }

    @ViewBuilder
    private func rows(_ entries: [ClassSchedule.OverrideEntry], in schedule: ClassSchedule) -> some View {
        ForEach(entries) { entry in
            if let item = schedule.scheduledClass(id: entry.classID) {
                Button {
                    if let occurrence = schedule.occurrences(from: entry.day, through: entry.day).first(where: { $0.id == entry.id }) {
                        onOpen(occurrence)
                    }
                } label: {
                    OverrideRow(entry: entry, item: item, title: library.title(of: item))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing) {
                    Button("Deshacer", role: .destructive) { undo(entry.id) }
                }
                .contextMenu {
                    Button("Deshacer cambio", systemImage: "arrow.uturn.backward", role: .destructive) {
                        undo(entry.id)
                    }
                }
            }
        }
    }

    private func undo(_ id: String) {
        library.updateSchedule(scheduleID) { $0.setOverride(nil, for: id) }
    }
}
