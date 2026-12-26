import UIKit
import WatchConnectivity

/// The iPhone end of the watch app's WatchConnectivity session (spec 2026-12-25-phone-reply-from-notification
/// § 1b). A watch `sendMessage` wakes this app in the background; `WatchBridge` answers it inside a
/// background task. After each polling round the inbox also goes out as the application context, which
/// the watch reads on its next launch or refresh.
final class PhoneWatchLink: NSObject, WCSessionDelegate {
    static let shared = PhoneWatchLink()

    private var bridge: WatchBridge?

    /// At launch, before any message can arrive.
    func start(bridge: WatchBridge) {
        guard WCSession.isSupported() else { return }
        self.bridge = bridge
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// The newest inbox for the watch, when one is installed. Replaces any not yet delivered.
    func share(_ inboxes: [InboxPoller.Inbox]) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        try? session.updateApplicationContext(WatchMessage.encode(.inbox(WatchBridge.items(inboxes))))
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}

    func sessionDidBecomeInactive(_ session: WCSession) {}

    /// A watch switch: activate again for the new one.
    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        guard let bridge else {
            replyHandler(WatchMessage.encode(.refused("not ready")))
            return
        }
        DispatchQueue.main.async {
            var task = UIBackgroundTaskIdentifier.invalid
            task = UIApplication.shared.beginBackgroundTask(withName: "cezar-watch") {
                if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
                task = .invalid
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let answer = bridge.answer(message)
                replyHandler(answer)
                DispatchQueue.main.async {
                    if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
                    task = .invalid
                }
            }
        }
    }
}
