import Foundation

/// Replies that did not reach cezar, one per run, until the run is opened (spec
/// 2026-12-25-phone-reply-from-notification § 3). One JSON file in the app's no-backup directory.
final class ReplyDrafts {
    /// The cockpit's own key for a task composer's draft (`chatDraftKey.task` in packages/web's chat-drafts.ts).
    static func cockpitKey(projectId: String, runId: String) -> String { "cez-chat-draft:task:\(projectId):\(runId):composer" }

    private let file: URL
    private let lock = NSLock()

    init(directory: URL) {
        file = directory.appendingPathComponent("reply-drafts.json")
    }

    /// A newer reply to the same run replaces the older one.
    func keep(_ draft: ReplyDraft) {
        locked {
            var drafts = read().filter { !Self.sameRun($0, draft) }
            drafts.append(draft)
            write(drafts)
        }
    }

    func drop(_ draft: ReplyDraft) {
        locked { write(read().filter { !Self.sameRun($0, draft) }) }
    }

    func all() -> [ReplyDraft] { locked { read() } }

    /// This cezar's drafts, handed to the page that opens and forgotten here.
    func take(cezarId: String) -> [ReplyDraft] {
        locked {
            let drafts = read()
            let mine = drafts.filter { $0.cezarId == cezarId }
            if !mine.isEmpty { write(drafts.filter { $0.cezarId != cezarId }) }
            return mine
        }
    }

    /// Fills each run's composer draft at document start, only where the cockpit has none of its own, and
    /// once per reply: a marker keeps a reload after sending from bringing it back. Nil when there is nothing to restore.
    static func restoreScript(_ drafts: [ReplyDraft]) -> String? {
        let rows = drafts.filter { PhoneLatest.validId($0.projectId) && PhoneLatest.validId($0.runId) && !$0.text.isEmpty }
            .map { [cockpitKey(projectId: $0.projectId, runId: $0.runId), $0.text, restoredMarker($0)] }
        guard !rows.isEmpty, let data = try? JSONSerialization.data(withJSONObject: rows), let json = String(data: data, encoding: .utf8) else { return nil }
        return "(function(){try{\(json).forEach(function(d){if(localStorage.getItem(d[2]))return;localStorage.setItem(d[2],'1');"
            + "if(!localStorage.getItem(d[0]))localStorage.setItem(d[0],d[1]);});}catch(e){}})();"
    }

    static func restoredMarker(_ draft: ReplyDraft) -> String { "cez-reply-restored:\(draft.key)" }

    private static func sameRun(_ a: ReplyDraft, _ b: ReplyDraft) -> Bool {
        a.cezarId == b.cezarId && a.projectId == b.projectId && a.runId == b.runId
    }

    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    private func read() -> [ReplyDraft] {
        guard let data = try? Data(contentsOf: file), let drafts = try? JSONDecoder().decode([ReplyDraft].self, from: data) else { return [] }
        return drafts
    }

    private func write(_ drafts: [ReplyDraft]) {
        if drafts.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        guard let data = try? JSONEncoder().encode(drafts) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
