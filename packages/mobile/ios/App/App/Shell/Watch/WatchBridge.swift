import Foundation

/// The iPhone's side of the watch protocol (spec 2026-12-25-phone-reply-from-notification § 1b): an
/// `inbox` request runs a polling round, a `reply` goes through `ReplyDelivery` exactly as a notification's
/// Reply does, drafts and the app lock included. Plain; `WatchLink/PhoneWatchLink` adds WatchConnectivity.
/// Blocks: never on the main thread.
final class WatchBridge {
    private let inbox: () -> [InboxPoller.Inbox]
    private let delivery: ReplyDelivery
    private let held: () -> Bool

    /// `held`: whether the app lock engaged past its window (`AppLock.holdsReply`).
    init(inbox: @escaping () -> [InboxPoller.Inbox], delivery: ReplyDelivery, held: @escaping () -> Bool) {
        self.inbox = inbox
        self.delivery = delivery
        self.held = held
    }

    func answer(_ message: [String: Any]) -> [String: Any] {
        switch WatchMessage.request(message) {
        case .failure(let refusal):
            return WatchMessage.encode(.refused(refusal.reason))
        case .success(.inbox):
            return WatchMessage.encode(.inbox(Self.items(inbox())))
        case .success(.reply(let reply)):
            return WatchMessage.encode(.reply(send(reply)))
        }
    }

    /// Every readable cezar's items, newest first across computers.
    static func items(_ inboxes: [InboxPoller.Inbox]) -> [WatchMessage.Item] {
        inboxes.flatMap { inbox in
            (inbox.items ?? []).map {
                WatchMessage.Item(cezarId: inbox.cezarId, computer: inbox.label, id: $0.id, kind: $0.kind, projectId: $0.projectId, runId: $0.runId,
                                  workspace: $0.workspace, title: $0.title, summary: $0.summary, at: $0.at)
            }
        }
        .sorted { $0.at > $1.at }
    }

    private func send(_ reply: WatchMessage.Reply) -> WatchMessage.Outcome {
        let userInfo: [AnyHashable: Any] = [PhoneLatest.keyCezar: reply.cezarId, PhoneLatest.keyProject: reply.projectId, PhoneLatest.keyRun: reply.runId]
        let request = ReplyDelivery.Request(userInfo: userInfo, text: reply.text, requestId: reply.idempotencyKey)
        switch delivery.deliver(request, held: held()) {
        case .sent: return .sent
        case .gone: return .gone
        case .notSent: return .notSent
        case .held: return .held
        case .ignored: return .ignored
        }
    }
}
