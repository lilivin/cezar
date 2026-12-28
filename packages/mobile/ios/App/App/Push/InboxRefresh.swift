import BackgroundTasks
import UIKit
import UserNotifications

/// Polling instead of push, for the free personal build (spec 2026-12-25-phone-reply-from-notification
/// § 1b): a `BGAppRefreshTask` asked for every 15 minutes (iOS picks the real cadence), and a round on
/// every foreground. Only a build whose Info.plist permits the task polls, which is the Personal
/// configuration's generated `Info-Personal.plist`; the official app gets pushes and never registers it.
final class InboxRefresh {
    static let taskId = "cezar.inbox.refresh"
    static let interval: TimeInterval = 15 * 60

    static var enabled: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?.contains(taskId) == true
    }

    private let poller: InboxPoller
    /// After every round, with what it read: the watch's last known inbox.
    private let onRound: ([InboxPoller.Inbox]) -> Void

    init(poller: InboxPoller, onRound: @escaping ([InboxPoller.Inbox]) -> Void) {
        self.poller = poller
        self.onRound = onRound
    }

    /// Before launch finishes, as BGTaskScheduler requires.
    func register() {
        guard Self.enabled else { return }
        _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskId, using: nil) { [weak self] task in
            guard let self, let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.run(refresh)
        }
    }

    func schedule() {
        guard Self.enabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Self.interval)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// The app came to the front: a round now, and the next background one asked for again.
    func foreground() {
        guard Self.enabled else { return }
        schedule()
        DispatchQueue.global(qos: .utility).async { [self] in onRound(poller.poll(notify: true)) }
    }

    /// A round for the watch: notifications only from a polling build.
    func roundForWatch() -> [InboxPoller.Inbox] {
        let inboxes = poller.poll(notify: Self.enabled)
        onRound(inboxes)
        return inboxes
    }

    private func run(_ task: BGAppRefreshTask) {
        schedule()
        let finished = NSLock()
        var done = false
        let complete = { (success: Bool) in
            finished.lock()
            defer { finished.unlock() }
            if done { return }
            done = true
            task.setTaskCompleted(success: success)
        }
        // The round itself keeps its budget; iOS ending the task early only ends it on our side.
        task.expirationHandler = { complete(false) }
        DispatchQueue.global(qos: .utility).async { [self] in
            onRound(poller.poll(notify: true))
            complete(true)
        }
    }

    /// The poller's notices, each a local notification with the `cezar.reply` category, so Reply works as for a push.
    static func post(_ notices: [InboxPoller.Notice], center: UNUserNotificationCenter = .current()) {
        for notice in notices {
            let content = UNMutableNotificationContent()
            content.title = notice.content.title
            content.body = notice.content.body
            content.userInfo = notice.content.userInfo
            content.categoryIdentifier = PhoneLatest.category
            if let cezarId = notice.content.userInfo[PhoneLatest.keyCezar] { content.threadIdentifier = cezarId }
            content.sound = .default
            center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
        }
    }
}
