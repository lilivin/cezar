import Foundation

/// Replies dictated on the watch while the iPhone was out of reach, one per task, sent on the next
/// contact (spec 2026-12-25-phone-reply-from-notification § 1b). One JSON file on the watch.
final class WatchDrafts {
    private let file: URL
    private let lock = NSLock()

    init(directory: URL) {
        file = directory.appendingPathComponent("watch-drafts.json")
    }

    /// A newer reply to the same task replaces the older one, with its own key.
    func keep(_ reply: WatchMessage.Reply) {
        locked {
            var drafts = read().filter { !Self.sameTask($0, reply) }
            drafts.append(reply)
            write(drafts)
        }
    }

    /// Only the draft with this key: a newer one kept meanwhile stays.
    func drop(_ reply: WatchMessage.Reply) {
        locked { write(read().filter { $0.idempotencyKey != reply.idempotencyKey }) }
    }

    func all() -> [WatchMessage.Reply] { locked { read() } }

    func draft(cezarId: String, projectId: String, runId: String) -> WatchMessage.Reply? {
        locked { read().last { $0.cezarId == cezarId && $0.projectId == projectId && $0.runId == runId } }
    }

    private static func sameTask(_ a: WatchMessage.Reply, _ b: WatchMessage.Reply) -> Bool {
        a.cezarId == b.cezarId && a.projectId == b.projectId && a.runId == b.runId
    }

    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    private func read() -> [WatchMessage.Reply] {
        guard let data = try? Data(contentsOf: file), let drafts = try? JSONDecoder().decode([WatchMessage.Reply].self, from: data) else { return [] }
        return drafts
    }

    private func write(_ drafts: [WatchMessage.Reply]) {
        if drafts.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        guard let data = try? JSONEncoder().encode(drafts) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
