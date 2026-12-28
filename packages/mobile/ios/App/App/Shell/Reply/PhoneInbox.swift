import Foundation

/// `GET /api/v1/workspace/phone/inbox`: everything waiting on the user now, for a build with no push (the
/// free personal build, spec 2026-12-25-phone-reply-from-notification § 1b). Same items as `latest`.
enum PhoneInbox {
    static let path = "/api/v1/workspace/phone/inbox"
    /// `phoneInboxResponseSchema` caps the list at 20; more is a broken answer, read as the first 20.
    static let maxItems = 20
    /// The most notifications one poll posts for one cezar; the rest are marked shown.
    static let maxNotices = 5

    /// Newest first, as cezar sends them; the same filter as `PhoneLatest.parse`. Nil when unreadable.
    static func parse(_ json: String) -> [PhoneLatest.Item]? {
        struct Wire: Decodable { let items: [PhoneLatest.Item] }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(json.utf8)) else { return nil }
        return Array(wire.items.filter { ["review", "failed", "question"].contains($0.kind) && PhoneLatest.validId($0.projectId) && PhoneLatest.validId($0.runId) }
            .prefix(maxItems))
    }

    /// One local notification per item: a repost replaces it, and a Reply's idempotency key, derived from
    /// this id, is the same on every retry. The watch posts under the same id, so the two are one.
    static func notificationId(cezarId: String, itemId: String) -> String { WatchMessage.notificationId(cezarId: cezarId, itemId: itemId) }
}

/// `GET /api/v1/workspace/phone/inbox` inside one session, within a budget.
final class InboxFetch {
    static let budgetMs: Int64 = 20000

    private let userAgent: String
    private let budgetMs: Int64
    private let clock: () -> Int64

    init(userAgent: String, budgetMs: Int64 = InboxFetch.budgetMs, clock: @escaping () -> Int64 = relayNowMs) {
        self.userAgent = userAgent
        self.budgetMs = budgetMs
        self.clock = clock
    }

    /// Nil on any failure: no session, an error status, a broken body or the budget spent. Always closes the link.
    func fetch(_ link: ReplyLink, budgetMs: Int64? = nil) -> [PhoneLatest.Item]? {
        defer { link.close() }
        let budget = min(budgetMs ?? self.budgetMs, self.budgetMs)
        guard budget > 0 else { return nil }
        let deadline = clock() + budget
        guard link.ready(timeoutMs: budget) else { return nil }
        let left = deadline - clock()
        guard left > 0,
              let answer = try? link.send(method: "GET", path: PhoneInbox.path, headers: ["Accept": "application/json", "User-Agent": userAgent],
                                          body: nil, timeoutMs: left),
              answer.status == 200 else { return nil }
        return PhoneInbox.parse(answer.body)
    }
}
