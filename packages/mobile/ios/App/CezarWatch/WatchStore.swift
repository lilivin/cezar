import Foundation
import WatchConnectivity
import WidgetKit

/// The watch's state and its WatchConnectivity session (spec 2026-12-25-phone-reply-from-notification § 1b).
/// Every relay call happens on the iPhone: `inbox` and `reply` go there with `sendMessage`, which wakes the
/// iPhone app in the background. A reply the iPhone cannot take now is kept here and sent on the next contact.
final class WatchStore: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchStore()

    enum PhoneState: Equatable {
        case unknown
        case reachable
        case unreachable
        /// The iPhone app answered with a refusal: usually an older or newer app.
        case refused(String)
    }

    @Published private(set) var items: [WatchMessage.Item] = []
    @Published private(set) var phone: PhoneState = .unknown
    @Published private(set) var refreshing = false
    @Published private(set) var pendingDrafts = 0
    /// A notification asked to open this item (and, for Reply, its reply screen).
    @Published var opened: Opened?

    struct Opened: Equatable, Hashable {
        let itemId: String
        let reply: Bool
    }

    private let directory: URL = {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cezar", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()
    private lazy var drafts = WatchDrafts(directory: directory)
    private lazy var shown = InboxShown(directory: directory, name: "watch-shown.json")
    private let count = WatchCountStore()
    /// Refreshes asked for before the session was active.
    private var waiting: [(Bool, (() -> Void)?)] = []

    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
        pendingDrafts = drafts.all().count
    }

    /// Asks the iPhone for the inbox. `notify`: new items become local notifications (a background refresh).
    /// Main thread; `done` runs on it.
    func refresh(notify: Bool, done: (() -> Void)? = nil) {
        guard let session else {
            phone = .unreachable
            done?()
            return
        }
        guard session.activationState == .activated else {
            waiting.append((notify, done))
            if session.delegate == nil { activate() }
            return
        }
        guard session.isReachable else {
            phone = .unreachable
            // The last context the iPhone left is still the best guess.
            apply(WatchMessage.answer(session.receivedApplicationContext), notify: notify)
            done?()
            return
        }
        refreshing = true
        flushDrafts()
        session.sendMessage(WatchMessage.encode(.inbox), replyHandler: { answer in
            DispatchQueue.main.async {
                self.refreshing = false
                self.phone = .reachable
                self.apply(WatchMessage.answer(answer), notify: notify)
                done?()
            }
        }, errorHandler: { _ in
            DispatchQueue.main.async {
                self.refreshing = false
                self.phone = .unreachable
                done?()
            }
        })
    }

    /// Sends a dictated reply through the iPhone. Unreachable: kept as a draft. Main thread; `done` on it.
    func send(_ item: WatchMessage.Item, text: String, done: @escaping (WatchMessage.Outcome) -> Void) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            done(.ignored)
            return
        }
        let reply = WatchMessage.Reply(cezarId: item.cezarId, projectId: item.projectId, runId: item.runId, text: trimmed,
                                       idempotencyKey: UUID().uuidString.lowercased())
        deliver(reply) { outcome in
            if outcome == .sent || outcome == .gone { self.items.removeAll { $0.id == item.id } }
            done(outcome)
        }
    }

    func draft(for item: WatchMessage.Item) -> String? {
        drafts.draft(cezarId: item.cezarId, projectId: item.projectId, runId: item.runId)?.text
    }

    func open(itemId: String, reply: Bool) {
        opened = Opened(itemId: itemId, reply: reply)
    }

    private func deliver(_ reply: WatchMessage.Reply, done: @escaping (WatchMessage.Outcome) -> Void) {
        guard let session, session.activationState == .activated, session.isReachable else {
            keep(reply)
            done(.unreachable)
            return
        }
        session.sendMessage(WatchMessage.encode(.reply(reply)), replyHandler: { answer in
            DispatchQueue.main.async {
                if case .reply(let outcome)? = WatchMessage.answer(answer) {
                    // Whatever the iPhone did, it has the text now (as a draft when not sent).
                    self.drafts.drop(reply)
                    self.pendingDrafts = self.drafts.all().count
                    done(outcome)
                } else {
                    self.keep(reply)
                    done(.unreachable)
                }
            }
        }, errorHandler: { _ in
            DispatchQueue.main.async {
                self.keep(reply)
                done(.unreachable)
            }
        })
    }

    private func keep(_ reply: WatchMessage.Reply) {
        drafts.keep(reply)
        pendingDrafts = drafts.all().count
    }

    /// Drafts from while the iPhone was away, each with its own key, so a resend is delivered once.
    private func flushDrafts() {
        for reply in drafts.all() { deliver(reply) { _ in } }
    }

    private func apply(_ answer: WatchMessage.Answer?, notify: Bool) {
        switch answer {
        case .inbox(let items)?:
            let fresh = Set(shown.take(key: "watch", ids: items.map(\.id)))
            self.items = items
            count.write(items.count)
            WidgetCenter.shared.reloadAllTimelines()
            if notify { WatchAppDelegate.post(items.filter { fresh.contains($0.id) }) }
        case .refused(let reason)?:
            phone = .refused(reason)
        case .reply?, nil:
            break
        }
    }

    // MARK: WCSessionDelegate (any queue)

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async {
            let waiting = self.waiting
            self.waiting = []
            guard activationState == .activated else {
                self.phone = .unreachable
                waiting.forEach { $0.1?() }
                return
            }
            if waiting.isEmpty {
                self.refresh(notify: false)
            } else {
                waiting.forEach { self.refresh(notify: $0.0, done: $0.1) }
            }
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async {
            if session.isReachable { self.refresh(notify: false) } else { self.phone = .unreachable }
        }
    }

    /// The inbox the iPhone left after one of its own rounds.
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        DispatchQueue.main.async { self.apply(WatchMessage.answer(applicationContext), notify: true) }
    }
}
