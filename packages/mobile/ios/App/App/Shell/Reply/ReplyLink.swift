import Foundation

/// A status and a body: all the jobs read. Not `HttpAnswer`, so the extension compiles no health code.
struct ReplyAnswer: Equatable {
    let status: Int
    let body: String
}

/// One relay session for one job: the extension's fetch of `latest`, or a reply. A protocol so the
/// jobs run in tests without a socket (spec 2026-12-25-phone-reply-from-notification § 3).
protocol ReplyLink: AnyObject {
    /// Starts the link and waits up to `timeoutMs` for its session. False when none came, or the
    /// socket was replaced (4409) or refused.
    func ready(timeoutMs: Int64) -> Bool
    /// One request inside the session. Throws when it cannot be sent or no answer came in time.
    func send(method: String, path: String, headers: [String: String], body: [UInt8]?, timeoutMs: Int64) throws -> ReplyAnswer
    /// Done with it: the extension's own link closes, the app's goes back as it was.
    func close()
}

/// A link of its own, closed for good after one job: the Notification Service Extension's, which may
/// hold one link and no more (spec "NSE time and memory").
final class OwnedReplyLink: ReplyLink {
    private let link: RelayLink
    private let http: TunnelHttp

    init(link: RelayLink) {
        self.link = link
        http = TunnelHttp(sessions: { [link] in link.session() })
    }

    func ready(timeoutMs: Int64) -> Bool {
        link.start(reason: "notification")
        return link.awaitSettled(timeoutMs: timeoutMs).kind == .ready && link.session() != nil
    }

    func send(method: String, path: String, headers: [String: String], body: [UInt8]?, timeoutMs: Int64) throws -> ReplyAnswer {
        let answer = try http.send(method: method, path: path, headers: headers, body: body, timeoutMs: timeoutMs)
        return ReplyAnswer(status: answer.status, body: answer.body)
    }

    func close() {
        link.dispose()
    }
}

/// `GET /api/v1/workspace/phone/latest` inside one session, within the extension's 20 s budget.
final class LatestFetch {
    static let budgetMs: Int64 = 20000

    private let userAgent: String
    private let budgetMs: Int64
    private let clock: () -> Int64

    init(userAgent: String, budgetMs: Int64 = LatestFetch.budgetMs, clock: @escaping () -> Int64 = relayNowMs) {
        self.userAgent = userAgent
        self.budgetMs = budgetMs
        self.clock = clock
    }

    /// Nil on any failure: no session, an error status, a broken body or the budget spent. Always closes the link.
    func fetch(_ link: ReplyLink) -> [PhoneLatest.Item]? {
        defer { link.close() }
        let deadline = clock() + budgetMs
        guard link.ready(timeoutMs: budgetMs) else { return nil }
        let left = deadline - clock()
        guard left > 0,
              let answer = try? link.send(method: "GET", path: PhoneLatest.path, headers: ["Accept": "application/json", "User-Agent": userAgent],
                                          body: nil, timeoutMs: left),
              answer.status == 200 else { return nil }
        return PhoneLatest.parse(answer.body)
    }
}
