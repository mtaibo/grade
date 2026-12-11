#if os(iOS)
import UIKit
import UserNotifications

/// Left to itself, `CKSyncEngine` answers a push whenever the system's scheduler gets round to it:
/// heard here, what another device has just sent is read straight away.
@MainActor
final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    var cloud: CloudSync?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.registerForRemoteNotifications()
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await cloud?.refresh()
        return .newData
    }
}

extension PhoneAppDelegate: UNUserNotificationCenterDelegate {
    /// Shown even with the app open: an alert about an exam matters wherever you are.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Tapping one opens its subject.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = (response.notification.request.content.userInfo["recordID"] as? String).flatMap(UUID.init(uuidString:))
        await MainActor.run {
            if let id { AppRouter.shared.open(subject: id) } else { AppRouter.shared.show(.calendar) }
        }
    }
}
#endif
