import Foundation
import Observation
import SwiftUI
@preconcurrency import UserNotifications
#if os(iOS)
import WidgetKit
#endif

/// Keeps the notifications iOS has pending in step with the study: every change, and every time
/// the app comes forward, the whole set is worked out again (`AlertPlanner`) and replaces the old.
@MainActor
@Observable
final class AlertScheduler {
    static let shared = AlertScheduler()

    /// What the system says about notifications for the app, refreshed by `refreshStatus()`.
    private(set) var status = UNAuthorizationStatus.notDetermined
    /// How many are pending after the last reschedule, for Cuenta → Alertas.
    private(set) var pendingCount = 0
    private(set) var nextFireDate: Date?
    var preferences = AlertPreferences.load() {
        didSet {
            guard preferences != oldValue else { return }
            preferences.save()
            noteChange()
        }
    }

    @ObservationIgnored weak var library: Library?
    @ObservationIgnored private var task: Task<Void, Never>?

    private var center: UNUserNotificationCenter { .current() }

    var isAuthorized: Bool {
        #if os(iOS)
        [.authorized, .provisional, .ephemeral].contains(status)
        #else
        [.authorized, .provisional].contains(status)
        #endif
    }

    /// Something changed: worked out again in a moment, once a burst of saves is over.
    func noteChange() {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await reschedule()
        }
    }

    func refreshStatus() async {
        status = await center.notificationSettings().authorizationStatus
    }

    /// Asks once, the first time the user does something about alerts; later it only reads the answer.
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        await refreshStatus()
        if status == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            await refreshStatus()
            noteChange()
        }
        return isAuthorized
    }

    func reschedule() async {
        await refreshStatus()
        guard let library, !library.isWaitingForFile else { return }
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("alert.") }
        let planned = isAuthorized ? AlertPlanner.plan(library.courses, preferences: preferences) : []
        center.removePendingNotificationRequests(withIdentifiers: pending)
        for alert in planned {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            if !alert.subtitle.isEmpty { content.subtitle = alert.subtitle }
            content.body = alert.body
            content.sound = .default
            if let id = alert.recordID {
                content.threadIdentifier = id.uuidString
                content.userInfo = ["recordID": id.uuidString]
            }
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: alert.fireDate)
            let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
            try? await center.add(request)
        }
        pendingCount = planned.count
        nextFireDate = planned.first?.fireDate
    }

    /// «Probar una alerta»: one in five seconds, so the user sees how they look.
    func sendTest() async {
        guard await requestAuthorizationIfNeeded() else { return }
        // Shaped like a real one, with one of the user's subjects when there's one.
        let subject = library?.courses.flatMap(\.subjects).first?.subject.name ?? "Matemáticas"
        let content = UNMutableNotificationContent()
        content.title = subject
        content.subtitle = "Examen final · Ordinaria"
        content.body = "Mañana a las 9:00. ¡Mucha suerte!"
        content.sound = .default
        let request = UNNotificationRequest(identifier: "test.\(UUID().uuidString)", content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))
        try? await center.add(request)
    }
}

/// Where a tap on a notification or a widget asks the app to go.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()

    /// Bumped with each request, so asking for the same tab twice still switches to it.
    private(set) var tabRequest: TabRequest?

    struct TabRequest: Equatable {
        let tab: AppTab
        let id = UUID()
    }
    /// A subject to push on Asignaturas.
    var subjectToOpen: SubjectRecord.ID?

    func show(_ tab: AppTab) { tabRequest = TabRequest(tab: tab) }

    func open(subject id: SubjectRecord.ID) {
        show(.subjects)
        subjectToOpen = id
    }

    /// `grade://calendar` and `grade://subject/<id>`, from the widgets.
    func handle(_ url: URL) {
        guard url.scheme == "grade" else { return }
        switch url.host() {
        case "calendar": show(.calendar)
        case "schedule": show(.schedule)
        case "subject":
            if let id = UUID(uuidString: url.lastPathComponent) { open(subject: id) } else { show(.subjects) }
        default: break
        }
    }
}

#if os(iOS)
/// Keeps the widgets' copy of the study (`WidgetSnapshot`) up to date and tells them to redraw
/// when it changes.
@MainActor
final class WidgetPublisher {
    static let shared = WidgetPublisher()

    weak var library: Library?
    private var task: Task<Void, Never>?
    private var lastWritten: Data?

    func noteChange() {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            publish()
        }
    }

    func publish() {
        guard let library, !library.isWaitingForFile, let url = WidgetSnapshot.fileURL else { return }
        let defaults = UserDefaults.standard
        let year = defaults.integer(forKey: "selectedYear")
        let term = defaults.integer(forKey: "selectedTerm")
        let accent = (AccentChoice(rawValue: defaults.string(forKey: AccentChoice.storageKey) ?? "") ?? .blue)
            .color(custom: defaults.string(forKey: AccentChoice.customAccentKey) ?? "")
        let snapshot = library.widgetSnapshot(
            year: year == 0 ? nil : year,
            term: term == 0 ? nil : term,
            accentHex: Self.hex(of: accent)
        ) { record in
            let style = SubjectStyle(record)
            return (style.symbol, style.colorName)
        }
        guard let data = try? Library.fileEncoder.encode(snapshot), data != lastWritten else { return }
        do {
            try data.write(to: url, options: .atomic)
            lastWritten = data
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            // Without the app group (an unsigned build) there are simply no widgets to feed.
        }
    }

    private static func hex(of color: Color) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let byte = { (value: CGFloat) in Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}
#endif

#if os(iOS)
import BackgroundTasks

/// Keeps alerts, widgets and Calendario going while the app isn't opened: iOS holds only the next
/// 60 notifications, so with many dates the later ones are only set as the earlier ones go by.
/// Asked for a few times a day; iOS decides when it actually runs.
enum DailyRefresh {
    static let task = "com.migueltaibo.grade.refresh"

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: task)
        request.earliestBeginDate = .now.addingTimeInterval(6 * 3_600)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Set at launch: what an AI asked to change while the app was closed goes in here too.
    @MainActor static var checkAIChanges: () async -> Void = {}

    @MainActor
    static func run() async {
        schedule()
        await checkAIChanges()
        await AlertScheduler.shared.reschedule()
        WidgetPublisher.shared.publish()
        CalendarSync.shared.sync()
    }
}
#endif
