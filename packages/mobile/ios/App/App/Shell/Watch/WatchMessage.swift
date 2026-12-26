import Foundation

/// The iPhone ↔ watch protocol over WatchConnectivity (spec 2026-12-25-phone-reply-from-notification § 1b):
/// one JSON string under `json`, with a version. The watch asks for the `inbox` or sends a `reply`; the
/// iPhone does the relay call and answers. The watch holds no relay keys. Compiled into both apps.
enum WatchMessage {
    static let version = 1
    static let key = "json"

    /// The local notification id of an inbox item, on the iPhone and the watch alike (`PhoneInbox`).
    static func notificationId(cezarId: String, itemId: String) -> String { "cezar.inbox.\(cezarId).\(itemId)" }

    /// One waiting task, as the watch lists it: an inbox item and the computer it came from.
    struct Item: Codable, Equatable {
        let cezarId: String
        /// The computer's name on the phone.
        let computer: String
        let id: String
        let kind: String
        let projectId: String
        let runId: String
        let workspace: String
        let title: String
        let summary: String
        let at: String
    }

    /// A reply dictated on the watch. `idempotencyKey` is a UUID the watch makes once per reply, so a
    /// resend of a draft is delivered once (`message-receipts.ts`).
    struct Reply: Codable, Equatable {
        let cezarId: String
        let projectId: String
        let runId: String
        let text: String
        let idempotencyKey: String
    }

    enum Outcome: String, Codable, Equatable {
        case sent
        /// The task was deleted.
        case gone
        /// The iPhone could not reach cezar: the iPhone keeps it as a draft.
        case notSent
        /// The iPhone's app lock engaged: kept there as a draft until it is unlocked.
        case held
        /// Nothing to send, or a computer the phone no longer has.
        case ignored
        /// The watch could not reach the iPhone: the watch keeps it as a draft (never on the wire).
        case unreachable
    }

    enum Request: Equatable {
        case inbox
        case reply(Reply)
    }

    /// What came back. `refused`: a version or a type the other side does not speak.
    enum Answer: Equatable {
        case inbox([Item])
        case reply(Outcome)
        case refused(String)
    }

    private struct Envelope: Codable {
        let v: Int
        let type: String
        var items: [Item]?
        var reply: Reply?
        var outcome: Outcome?
        var error: String?
    }

    static func encode(_ request: Request) -> [String: Any] {
        switch request {
        case .inbox: return wrap(Envelope(v: version, type: "inbox"))
        case .reply(let reply): return wrap(Envelope(v: version, type: "reply", reply: reply))
        }
    }

    static func encode(_ answer: Answer) -> [String: Any] {
        switch answer {
        case .inbox(let items): return wrap(Envelope(v: version, type: "inbox", items: items))
        case .reply(let outcome): return wrap(Envelope(v: version, type: "reply", outcome: outcome))
        case .refused(let error): return wrap(Envelope(v: version, type: "error", error: error))
        }
    }

    /// A request this side speaks, or the refusal to answer with.
    static func request(_ message: [String: Any]) -> Result<Request, Refusal> {
        guard let envelope = unwrap(message) else { return .failure(Refusal("unreadable")) }
        guard envelope.v == version else { return .failure(Refusal("version \(envelope.v) is not supported")) }
        switch envelope.type {
        case "inbox": return .success(.inbox)
        case "reply":
            guard let reply = envelope.reply else { return .failure(Refusal("reply without a body")) }
            return .success(.reply(reply))
        default: return .failure(Refusal("unknown type \(envelope.type)"))
        }
    }

    /// Nil when unreadable; an inbox answer for an `inbox` request, an outcome for a `reply`.
    static func answer(_ message: [String: Any]) -> Answer? {
        guard let envelope = unwrap(message) else { return nil }
        if envelope.type == "error" { return .refused(envelope.error ?? "refused") }
        guard envelope.v == version else { return .refused("version \(envelope.v) is not supported") }
        switch envelope.type {
        case "inbox": return envelope.items.map { .inbox($0) }
        case "reply": return envelope.outcome.map { .reply($0) }
        default: return nil
        }
    }

    struct Refusal: Error, Equatable {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    private static func wrap(_ envelope: Envelope) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(envelope), let json = String(data: data, encoding: .utf8) else { return [:] }
        return [key: json]
    }

    private static func unwrap(_ message: [String: Any]) -> Envelope? {
        guard let json = message[key] as? String else { return nil }
        return try? JSONDecoder().decode(Envelope.self, from: Data(json.utf8))
    }
}
