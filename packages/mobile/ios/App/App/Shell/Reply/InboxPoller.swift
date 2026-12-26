import Foundation

/// One polling round for a build with no push (spec 2026-12-25-phone-reply-from-notification § 1b): one
/// relay link per saved relay cezar, `GET /workspace/phone/inbox`, and a local notification for each item
/// not shown yet, with the Stage 1 reply content, so Reply, `ReplyDelivery` and drafts work as for a push.
/// Plain: `Push/InboxRefresh` adds the background task and the notification center. Blocks: never on main.
final class InboxPoller {
    /// A local notification to post: `content` is exactly what the extension would set for one item.
    struct Notice: Equatable {
        let id: String
        let content: PhoneLatest.Content
    }

    /// What one cezar is waiting on. `items` nil: it could not be read this round.
    struct Inbox: Equatable {
        let cezarId: String
        let label: String
        let items: [PhoneLatest.Item]?
    }

    /// A background refresh gets about 30 s; one cezar may take up to the fetch budget.
    static let roundBudgetMs: Int64 = 25000

    private let servers: () -> [ServerRecord]
    private let link: (ServerRecord) -> ReplyLink?
    private let fetch: InboxFetch
    private let shown: InboxShown
    private let post: ([Notice]) -> Void
    private let clock: () -> Int64
    private let round = NSLock()

    init(servers: @escaping () -> [ServerRecord], link: @escaping (ServerRecord) -> ReplyLink?, fetch: InboxFetch, shown: InboxShown,
         clock: @escaping () -> Int64 = relayNowMs, post: @escaping ([Notice]) -> Void) {
        self.servers = servers
        self.link = link
        self.fetch = fetch
        self.shown = shown
        self.clock = clock
        self.post = post
    }

    /// Every saved relay cezar, one after another, within `budgetMs`; a cezar left when it is spent is not
    /// read. `notify`: post the new items (the polling build); off, the round only reads (the watch asking
    /// a build that gets pushes). One round at a time: a second caller waits for the first.
    func poll(notify: Bool, budgetMs: Int64 = InboxPoller.roundBudgetMs) -> [Inbox] {
        round.lock()
        defer { round.unlock() }
        let deadline = clock() + budgetMs
        var inboxes: [Inbox] = []
        var notices: [Notice] = []
        for server in servers() {
            guard let relay = server.relay, PushIds.validCezarId(relay.cezarId) else { continue }
            let left = deadline - clock()
            guard left > 0, let link = link(server) else {
                inboxes.append(Inbox(cezarId: relay.cezarId, label: server.label, items: nil))
                continue
            }
            let items = fetch.fetch(link, budgetMs: left)
            inboxes.append(Inbox(cezarId: relay.cezarId, label: server.label, items: items))
            guard notify, let items else { continue }
            let fresh = Set(shown.take(key: relay.cezarId, ids: items.map(\.id)))
            for item in items where fresh.contains(item.id) {
                guard let content = PhoneLatest.content([item], cezarId: relay.cezarId) else { continue }
                notices.append(Notice(id: PhoneInbox.notificationId(cezarId: relay.cezarId, itemId: item.id), content: content))
            }
        }
        if !notices.isEmpty { post(notices) }
        return inboxes
    }
}
