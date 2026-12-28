import Foundation

/// The words the watch shows and speaks (spec 2026-12-25-phone-reply-from-notification § 1b). Plain, so
/// the Swift tests run it on macOS.
enum WatchText {
    /// What Read speaks: where, what, and what happened.
    static func spoken(_ item: WatchMessage.Item) -> String {
        let summary = item.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return [item.workspace, item.title, summary.isEmpty ? kindWords(item.kind) : summary]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { $0.last.map { ".!?…".contains($0) } == true ? $0 : $0 + "." }
            .joined(separator: " ")
    }

    static func kindWords(_ kind: String) -> String {
        switch kind {
        case "failed": return "Failed"
        case "question": return "Has a question for you"
        default: return "Ready for review"
        }
    }

    /// "now", "5m", "3h", "2d": how long a task has waited, from its ISO time. Empty when unreadable.
    static func age(_ at: String, now: Date) -> String {
        guard let date = parseIso(at) else { return "" }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h" }
        return "\(Int(seconds / 86400))d"
    }

    static func outcomeWords(_ outcome: WatchMessage.Outcome) -> String {
        switch outcome {
        case .sent: return "Sent"
        case .gone: return "Task no longer exists"
        case .notSent: return "Not sent: kept on your iPhone as a draft"
        case .held: return "Not sent: unlock CezarBot on your iPhone"
        case .ignored: return "Not sent: this computer is no longer on your iPhone"
        case .unreachable: return "iPhone not reachable: kept as a draft, sent on the next contact"
        }
    }

    /// cezar sends `toISOString()`: milliseconds and a Z. Seconds alone also read.
    static func parseIso(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }
}
