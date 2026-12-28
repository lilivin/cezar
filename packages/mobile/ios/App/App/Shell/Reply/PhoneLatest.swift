import Foundation

/// `GET /api/v1/workspace/phone/latest` and the notification it turns a relay push into (spec
/// 2026-12-25-phone-reply-from-notification §§ 2, 3). Foundation only: the Notification Service Extension compiles it.
enum PhoneLatest {
    static let path = "/api/v1/workspace/phone/latest"
    /// The category that carries Reply and Open.
    static let category = "cezar.reply"
    static let replyAction = "cezar.reply.send"
    static let openAction = "cezar.reply.open"
    /// `userInfo` keys beside the relay's `s`: project, run and the item id.
    static let keyCezar = "s"
    static let keyProject = "p"
    static let keyRun = "r"
    static let keyItem = "id"
    /// `phoneLatestResponseSchema` caps the list at 5; more is a broken answer, read as the first 5.
    static let maxItems = 5

    /// `phoneLatestItemSchema`.
    struct Item: Codable, Equatable {
        let id: String
        let kind: String
        let projectId: String
        let runId: String
        let workspace: String
        let title: String
        let summary: String
        let at: String
    }

    /// What the extension sets on the notification.
    struct Content: Equatable {
        let title: String
        let body: String
        let userInfo: [String: String]
    }

    /// Newest first, as cezar sends them. An item with an unknown kind or an id unfit for a path is
    /// dropped; anything unreadable is nil, which keeps today's naming.
    static func parse(_ json: String) -> [Item]? {
        struct Wire: Decodable { let items: [Item] }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(json.utf8)) else { return nil }
        return Array(wire.items.filter { ["review", "failed", "question"].contains($0.kind) && validId($0.projectId) && validId($0.runId) }
            .prefix(maxItems))
    }

    /// `<workspace> · <title>`, the summary and "(+N more)", for the newest item. Nil for an empty list.
    static func content(_ items: [Item], cezarId: String) -> Content? {
        guard let item = items.first else { return nil }
        let workspace = clean(item.workspace, 60)
        let title = clean(item.title, 80)
        let heading = [workspace, title].filter { !$0.isEmpty }.joined(separator: " · ")
        var body = clean(item.summary, 240)
        if body.isEmpty { body = fallbackBody(item.kind) }
        if items.count > 1 { body += " (+\(items.count - 1) more)" }
        return Content(title: heading.isEmpty ? "Cezar" : heading, body: body,
                       userInfo: [keyCezar: cezarId, keyProject: item.projectId, keyRun: item.runId, keyItem: item.id])
    }

    /// The task page of a reply notification, or nil when its ids are not plain.
    static func taskPath(projectId: String?, runId: String?) -> String? {
        guard let projectId, let runId, validId(projectId), validId(runId) else { return nil }
        return "/p/\(projectId)/tasks/\(runId)"
    }

    /// A project slug or a run id: `[A-Za-z0-9._-]`, never `.` or `..`, so it is a path segment as is.
    static func validId(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value != "." && value != ".."
            && value.utf8.allSatisfy { PushIds.isIdByte($0) || $0 == 0x2E }
    }

    private static func fallbackBody(_ kind: String) -> String {
        switch kind {
        case "failed": return "Failed"
        case "question": return "Has a question for you"
        default: return "Ready for review"
        }
    }

    /// One line, no control characters, cut to `limit` characters.
    private static func clean(_ text: String, _ limit: Int) -> String {
        let flat = text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }
            .joined().split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }
}

/// `[A-Za-z0-9_-]`, the base64url alphabet: PushTap's test, here so the extension needs no push code.
enum PushIds {
    static func isIdByte(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39) || byte == 0x2D || byte == 0x5F
    }

    static func validCezarId(_ value: String?) -> Bool {
        guard let value else { return false }
        return value.utf8.count == 22 && value.utf8.allSatisfy(isIdByte)
    }
}
