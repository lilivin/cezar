import Foundation

/// Which inbox items a device has already notified about, per key (a cezar id on the phone, `watch` on the
/// watch), so a poll notifies each item once (spec 2026-12-25-phone-reply-from-notification § 1b). One JSON
/// file. An id no longer listed is forgotten, so the file stays as small as the inbox.
final class InboxShown {
    private let file: URL
    private let lock = NSLock()

    init(directory: URL, name: String = "inbox-shown.json") {
        file = directory.appendingPathComponent(name)
    }

    /// The ids to notify now, in the order given (newest first), at most `limit`; every listed id is then
    /// marked shown. The first poll of a key notifies nothing: what already waited is not news.
    func take(key: String, ids: [String], limit: Int = 5) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var all = read()
        let known = all[key]
        all[key] = ids
        write(all)
        guard let known else { return [] }
        let seen = Set(known)
        return Array(ids.filter { !seen.contains($0) }.prefix(max(0, limit)))
    }

    /// Whether `key` has been polled at least once.
    func knows(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return read()[key] != nil
    }

    /// A cezar removed from the phone.
    func forget(key: String) {
        lock.lock()
        defer { lock.unlock() }
        var all = read()
        guard all.removeValue(forKey: key) != nil else { return }
        write(all)
    }

    private func read() -> [String: [String]] {
        guard let data = try? Data(contentsOf: file), let all = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return all
    }

    private func write(_ all: [String: [String]]) {
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
