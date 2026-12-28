import UIKit
import UserNotifications

/// A notification's Reply action, answered without opening the app (spec
/// 2026-12-25-phone-reply-from-notification § 3). The decisions live in `ReplyDelivery`; this adds the
/// background task iOS gives it (~30 s) and the notifications that tell the outcome.
final class ReplyHandler {
    private let delivery: ReplyDelivery
    private let center: UNUserNotificationCenter
    private let held: () -> Bool

    /// `held` runs on the main thread: whether the app lock engaged past its window.
    init(delivery: ReplyDelivery, center: UNUserNotificationCenter = .current(), held: @escaping () -> Bool) {
        self.delivery = delivery
        self.center = center
        self.held = held
    }

    /// `done` is the notification center's completion handler, called once the outcome is posted.
    func handle(_ response: UNTextInputNotificationResponse, done: @escaping () -> Void) {
        let notification = response.notification.request
        let request = ReplyDelivery.Request(userInfo: notification.content.userInfo, text: response.userText, requestId: notification.identifier)
        let title = notification.content.title
        DispatchQueue.main.async { [self] in
            let isHeld = self.held()
            let finish = Once()
            var task = UIBackgroundTaskIdentifier.invalid
            let end = { [self] (outcome: ReplyDelivery.Outcome) in
                guard finish.first() else { return }
                post(outcome, request, original: notification.identifier, title: title) {
                    DispatchQueue.main.async {
                        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
                        task = .invalid
                        done()
                    }
                }
            }
            task = UIApplication.shared.beginBackgroundTask(withName: "cezar-reply") { [delivery] in
                delivery.expired(request)
                end(.notSent)
                // iOS wants the task ended inside its expiration handler, not after the notice is posted.
                if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
                task = .invalid
            }
            DispatchQueue.global(qos: .userInitiated).async { [delivery] in
                let outcome = delivery.deliver(request, held: isHeld)
                DispatchQueue.main.async { end(outcome) }
            }
        }
    }

    private func post(_ outcome: ReplyDelivery.Outcome, _ request: ReplyDelivery.Request, original: String, title: String,
                      then: @escaping () -> Void) {
        let content = UNMutableNotificationContent()
        var info: [String: String] = [:]
        if let cezarId = request.cezarId { info[PhoneLatest.keyCezar] = cezarId }
        if PhoneLatest.taskPath(projectId: request.projectId, runId: request.runId) != nil,
           let projectId = request.projectId, let runId = request.runId {
            info[PhoneLatest.keyProject] = projectId
            info[PhoneLatest.keyRun] = runId
        }
        content.userInfo = info
        content.categoryIdentifier = ReplyCategory.notice
        if let cezarId = request.cezarId { content.threadIdentifier = cezarId }
        content.title = title
        let identifier: String
        switch outcome {
        case .ignored:
            then()
            return
        case .sent:
            // Replaces the notification answered, quietly.
            content.body = "Sent"
            identifier = original
        case .gone:
            content.body = "Task no longer exists"
            content.userInfo = request.cezarId.map { [PhoneLatest.keyCezar: $0] } ?? [:]
            identifier = original
        case .held:
            content.body = "Not sent: unlock CezarBot to send your reply"
            content.sound = .default
            identifier = Self.noticeId(request)
            center.removeDeliveredNotifications(withIdentifiers: [original])
        case .notSent:
            content.body = "Your reply was not sent. Tap to open it."
            content.sound = .default
            identifier = Self.noticeId(request)
            center.removeDeliveredNotifications(withIdentifiers: [original])
        }
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { _ in then() }
    }

    /// One "not sent" notice per run: a second failure replaces the first.
    private static func noticeId(_ request: ReplyDelivery.Request) -> String {
        "cezar.reply.unsent." + (request.runId.flatMap { PhoneLatest.validId($0) ? $0 : nil } ?? "run")
    }

    private final class Once {
        private let lock = NSLock()
        private var done = false

        func first() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }
}
