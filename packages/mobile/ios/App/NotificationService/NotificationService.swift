import Foundation
import UserNotifications

/// Names a relay push on the phone: the relay sends only "Cezar", "Cezar needs you", a count and `s`, the
/// cezar id (§ 7). From the book the app keeps, `s` becomes the computer's name and the count becomes the
/// sum over every computer (switcher spec "Push"). Then it opens one relay link of its own and reads what
/// happened from cezar, `<workspace> · <title>` and a summary, with Reply and Open (spec
/// 2026-12-25-phone-reply-from-notification § 3). Any failure keeps the naming. Runs only for a payload
/// with `mutable-content: 1`, in about 24 MB: one link, no web view, closed before the handler runs.
final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var handler: ((UNNotificationContent) -> Void)?
    /// What is delivered when the fetch gives nothing or time runs out: today's naming.
    private var named: UNNotificationContent?
    private var link: ReplyLink?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        let cezarId = content.userInfo["s"] as? String
        let badge = content.badge?.intValue
        let store = DeviceBookStore(storage: KeychainDeviceBookStorage())
        // An unknown cezar keeps the relay's words; `s` stays in userInfo, so a tap still opens its computer.
        if let named = store.update({ PushNaming.named(cezarId: cezarId, badge: badge, book: &$0) }) {
            content.title = named.title
            content.body = named.body
            content.badge = NSNumber(value: named.badge)
        }
        guard PushIds.validCezarId(cezarId), let cezarId, let link = Self.link(store.load(), cezarId: cezarId) else {
            contentHandler(content)
            return
        }
        lock.lock()
        handler = contentHandler
        named = content.copy() as? UNNotificationContent
        self.link = link
        lock.unlock()
        let userAgent = Self.userAgent
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let items = LatestFetch(userAgent: userAgent).fetch(link)
            guard let items, let latest = PhoneLatest.content(items, cezarId: cezarId) else {
                deliver(nil)
                return
            }
            content.title = latest.title
            content.body = latest.body
            content.categoryIdentifier = PhoneLatest.category
            content.threadIdentifier = cezarId
            var info = content.userInfo
            for (key, value) in latest.userInfo { info[key] = value }
            content.userInfo = info
            deliver(content)
        }
    }

    /// Out of time: today's naming, the link closed first.
    override func serviceExtensionTimeWillExpire() {
        deliver(nil)
    }

    /// Once: `content`, else the naming. The link closes before the handler runs.
    private func deliver(_ content: UNNotificationContent?) {
        lock.lock()
        let handler = self.handler
        let fallback = named
        let link = self.link
        self.handler = nil
        self.named = nil
        self.link = nil
        lock.unlock()
        guard let handler else { return }
        link?.close()
        handler(content ?? fallback ?? UNNotificationContent())
    }

    /// The saved relay computer for `s` and its device key, from the keychain group the app shares. Nil
    /// for an unknown cezar, a book from before relay fields, or a key the app has not moved yet.
    private static func link(_ book: DeviceBook, cezarId: String) -> ReplyLink? {
        guard let peer = book.peer(cezarId: cezarId), let keys = KeychainDeviceKeyStore().get(peer.id),
              keys.deviceId() == peer.relay.deviceId, let target = RelayLink.Target.of(peer.relay, keys: keys) else { return nil }
        return OwnedReplyLink(link: RelayLink(transport: URLSessionTransport(), target: target))
    }

    /// The app's own token (`ShellServices.userAgentToken`), which the extension does not compile.
    private static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return "CezarMobile/\(version) (ios)"
    }
}
