#if os(iOS)
import BackgroundTasks

/// Applies what AIs asked to change while the app isn't opened. Asked for a few times a day; iOS
/// decides when it actually runs.
enum DailyRefresh {
    static let task = "com.migueltaibo.grade.refresh"

    /// Set at launch.
    @MainActor static var checkAIChanges: () async -> Void = {}

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: task)
        request.earliestBeginDate = .now.addingTimeInterval(6 * 3_600)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor
    static func run() async {
        schedule()
        await checkAIChanges()
    }
}
#endif
