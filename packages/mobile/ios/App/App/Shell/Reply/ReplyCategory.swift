import Foundation
import UserNotifications

/// The `cezar.reply` category, registered at launch (spec 2026-12-25-phone-reply-from-notification § 3).
/// Reply asks for the passcode on a locked phone (an unlocked watch on the wrist counts) and runs in
/// the background; Open brings the app to the front. The watch shows both with no watch app.
enum ReplyCategory {
    /// The quiet "Sent" and the "not sent" notices: no actions, a tap opens the run.
    static let notice = "cezar.reply.notice"

    static func make() -> UNNotificationCategory {
        let reply = UNTextInputNotificationAction(identifier: PhoneLatest.replyAction, title: "Reply", options: [.authenticationRequired],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Reply to the task")
        let open = UNNotificationAction(identifier: PhoneLatest.openAction, title: "Open", options: [.foreground])
        return UNNotificationCategory(identifier: PhoneLatest.category, actions: [reply, open], intentIdentifiers: [], options: [])
    }

    static func all() -> Set<UNNotificationCategory> {
        [make(), UNNotificationCategory(identifier: notice, actions: [], intentIdentifiers: [], options: [])]
    }
}
