import UIKit
import UserNotifications

extension Notification.Name {
    static let atlasPushToken = Notification.Name("atlasPushToken")
    static let atlasPushError = Notification.Name("atlasPushError")
    static let atlasNotificationOpened = Notification.Name("atlasNotificationOpened")
    static let atlasAudioInterrupted = Notification.Name("atlasAudioInterrupted")
}

@MainActor
final class ForegroundNotificationPolicy {
    static let shared = ForegroundNotificationPolicy()
    var shouldSuppress: (([AnyHashable: Any]) -> Bool)?
    private var seen: [String] = []
    func suppress(_ info: [AnyHashable: Any]) -> Bool {
        if let id = info["notification_id"] as? String, seen.contains(id) { return true }
        let suppress = shouldSuppress?(info) ?? false
        if let id = info["notification_id"] as? String {
            seen.append(id)
            if seen.count > 200 { seen.removeFirst(seen.count - 200) }
        }
        return suppress
    }
    func reset() { seen.removeAll() }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // The Live Activity's tick button runs in this process, possibly with no scene: it reaches the board through here.
        TodayActivityHook.handler = { itemID in await AppModel.shared.alerts.board.remove(itemID) }
        BackgroundRefresh.register { AppModel.shared }
        BackgroundRefresh.schedule()  // not only when the app is left: a launch from a push or a task also queues the next one
        return true
    }
    /// Atlas's silent "sync now" push: re-plan the notifications and sync Reminders without the app being opened.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard userInfo["wake"] as? String == "sync" else { completionHandler(.noData); return }
        Task { @MainActor in
            await AppModel.shared.backgroundRefresh(trigger: "push")
            completionHandler(.newData)
        }
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(token, forKey: "pushToken")
        NotificationCenter.default.post(name: .atlasPushToken, object: token)
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NotificationCenter.default.post(name: .atlasPushError, object: error.localizedDescription)
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let info = notification.request.content.userInfo
        Task { @MainActor in
            let suppressed = ForegroundNotificationPolicy.shared.suppress(info)
            completionHandler(suppressed ? [.list] : [.banner, .sound, .list])
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let itemID = info["item_id"] as? String {
            // One of the app's own notifications (a to-do's alert or nag): its buttons act on the item.
            let action = response.actionIdentifier == UNNotificationDefaultActionIdentifier ? LocalNotifications.Action.open : response.actionIdentifier
            let title = response.notification.request.content.title
            Task { @MainActor in
                await AppModel.shared.handleNotificationAction(action, itemID: itemID, title: title)
                completionHandler()
            }
            return
        }
        DispatchQueue.main.async {
            var routing: [String: String] = [:]
            for key in ["notification_id", "request_id"] {
                if let value = info[key] as? String { routing[key] = value }
            }
            UserDefaults.standard.set(routing, forKey: "pendingNotification")
            NotificationCenter.default.post(name: .atlasNotificationOpened, object: nil, userInfo: info)
        }
        completionHandler()
    }
}
