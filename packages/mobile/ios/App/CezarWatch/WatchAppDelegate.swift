import UserNotifications
import WatchKit

/// Launch, background refresh and notifications on the watch (spec 2026-12-25-phone-reply-from-notification
/// § 1b). A refresh asks the iPhone for the inbox about every 20 minutes (watchOS decides) and posts a local
/// notification for each new item, under the iPhone's own id for it, so a mirrored iPhone notice and the
/// watch's are one. Its Reply opens the item here, where dictation shows the transcript before Send.
final class WatchAppDelegate: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    static let refreshInterval: TimeInterval = 20 * 60
    static let category = "cezar.watch.item"
    static let replyAction = "cezar.watch.reply"
    static let readAction = "cezar.watch.read"
    static let ignoreAction = "cezar.watch.ignore"

    func applicationDidFinishLaunching() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Read and Reply open the app (speech and dictation need it); Ignore works without opening it.
        let read = UNNotificationAction(identifier: Self.readAction, title: "Read", options: [.foreground])
        let reply = UNNotificationAction(identifier: Self.replyAction, title: "Reply", options: [.foreground])
        let ignore = UNNotificationAction(identifier: Self.ignoreAction, title: "Ignore", options: [.destructive])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [read, reply, ignore], intentIdentifiers: [], options: [])])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        WatchStore.shared.activate()
        Self.scheduleRefresh()
    }

    func applicationDidBecomeActive() {
        WatchStore.shared.refresh(notify: false)
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            switch task {
            case let refresh as WKApplicationRefreshBackgroundTask:
                WatchStore.shared.refresh(notify: true) {
                    Self.scheduleRefresh()
                    refresh.setTaskCompletedWithSnapshot(false)
                }
            case let snapshot as WKSnapshotRefreshBackgroundTask:
                snapshot.setTaskCompleted(restoredDefaultState: true, estimatedSnapshotExpiration: .distantFuture, userInfo: nil)
            case let connectivity as WKWatchConnectivityRefreshBackgroundTask:
                // The application context arrives through the session delegate; give it a moment.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { connectivity.setTaskCompletedWithSnapshot(false) }
            default:
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }

    static func scheduleRefresh() {
        WKApplication.shared().scheduleBackgroundRefresh(withPreferredDate: Date(timeIntervalSinceNow: refreshInterval), userInfo: nil) { _ in }
    }

    /// New items as local notifications. Main thread.
    static func post(_ items: [WatchMessage.Item]) {
        let center = UNUserNotificationCenter.current()
        for item in items {
            let content = UNMutableNotificationContent()
            content.title = [item.workspace, item.title].filter { !$0.isEmpty }.joined(separator: " · ")
            let summary = item.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            content.body = summary.isEmpty ? WatchText.kindWords(item.kind) : summary
            content.categoryIdentifier = category
            content.threadIdentifier = item.cezarId
            content.userInfo = ["item": item.id]
            content.sound = .default
            center.add(UNNotificationRequest(identifier: WatchMessage.notificationId(cezarId: item.cezarId, itemId: item.id), content: content, trigger: nil))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    /// A tap opens that item; Read opens it speaking, Reply goes straight to dictation, Ignore hides it.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let itemId = response.notification.request.content.userInfo["item"] as? String
        let action = response.actionIdentifier
        DispatchQueue.main.async {
            if let itemId {
                if action == Self.ignoreAction {
                    WatchStore.shared.ignore(itemId: itemId)
                } else {
                    WatchStore.shared.open(itemId: itemId, reply: action == Self.replyAction, read: action == Self.readAction)
                }
            }
            completionHandler()
        }
    }
}
