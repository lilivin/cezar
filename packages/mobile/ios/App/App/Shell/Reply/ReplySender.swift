import CryptoKit
import Foundation

/// A reply typed or dictated on a notification, for one run of one cezar. Also the draft kept when it
/// could not be sent (spec 2026-12-25-phone-reply-from-notification § 3).
struct ReplyDraft: Codable, Equatable {
    let cezarId: String
    let projectId: String
    let runId: String
    let text: String
    /// The `idempotencyKey`: the same for a retry, so cezar delivers it once (`message-receipts.ts`).
    let key: String
}

/// Sends a reply as § 4 describes: `/runs/:id/messages` first; a settled run's `409 session closed`
/// then gets the same text and key on `/runs/:id/continue`, which reopens the session. Never sends
/// `askRequestId`. Blocks: never on the main thread.
final class ReplySender {
    enum Result: Equatable {
        case sent
        /// 404: the run was deleted. Shown as "Task no longer exists".
        case gone
        /// No session in time, another status, or no answer.
        case notSent
    }

    static let budgetMs: Int64 = 20000

    private let userAgent: String
    private let budgetMs: Int64
    private let clock: () -> Int64

    init(userAgent: String, budgetMs: Int64 = ReplySender.budgetMs, clock: @escaping () -> Int64 = relayNowMs) {
        self.userAgent = userAgent
        self.budgetMs = budgetMs
        self.clock = clock
    }

    /// Always closes the link.
    func send(_ reply: ReplyDraft, over link: ReplyLink) -> Result {
        defer { link.close() }
        guard PhoneLatest.validId(reply.projectId), PhoneLatest.validId(reply.runId) else { return .notSent }
        let deadline = clock() + budgetMs
        guard link.ready(timeoutMs: budgetMs) else { return .notSent }
        let body = Self.body(reply)
        guard let first = post(link, Self.messagesPath(reply), body, deadline) else { return .notSent }
        if first.status == 409, Self.error(first.body) == "session closed" {
            guard let second = post(link, Self.continuePath(reply), body, deadline) else { return .notSent }
            return Self.result(second.status)
        }
        return Self.result(first.status)
    }

    static func messagesPath(_ reply: ReplyDraft) -> String { "/api/v1/p/\(reply.projectId)/runs/\(reply.runId)/messages" }
    static func continuePath(_ reply: ReplyDraft) -> String { "/api/v1/p/\(reply.projectId)/runs/\(reply.runId)/continue" }

    /// `{ text, idempotencyKey }`, nothing else.
    static func body(_ reply: ReplyDraft) -> [UInt8] {
        let data = (try? JSONSerialization.data(withJSONObject: ["text": reply.text, "idempotencyKey": reply.key], options: [.sortedKeys])) ?? Data()
        return [UInt8](data)
    }

    /// cezar takes a UUID. A notification's request id is one already; any other id becomes the same
    /// UUID every time, so a retry of one notification still carries one key.
    static func idempotencyKey(_ requestId: String) -> String {
        if let uuid = UUID(uuidString: requestId), (1...8).contains(uuid.uuid.6 >> 4), (uuid.uuid.8 & 0xC0) == 0x80 {
            return uuid.uuidString.lowercased()
        }
        var bytes = Array(SHA256.hash(data: Data(("cezar-reply:" + requestId).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let parts = [hex.prefix(8), hex.dropFirst(8).prefix(4), hex.dropFirst(12).prefix(4), hex.dropFirst(16).prefix(4), hex.dropFirst(20)]
        return parts.joined(separator: "-")
    }

    private func post(_ link: ReplyLink, _ path: String, _ body: [UInt8], _ deadline: Int64) -> ReplyAnswer? {
        let left = deadline - clock()
        guard left > 0 else { return nil }
        let headers = ["Accept": "application/json", "Content-Type": "application/json", "User-Agent": userAgent]
        return try? link.send(method: "POST", path: path, headers: headers, body: body, timeoutMs: left)
    }

    private static func result(_ status: Int) -> Result {
        if (200..<300).contains(status) { return .sent }
        return status == 404 ? .gone : .notSent
    }

    private static func error(_ body: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return nil }
        return object["error"] as? String
    }
}
