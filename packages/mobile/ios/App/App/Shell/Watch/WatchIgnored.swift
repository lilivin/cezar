import Foundation

/// Items the user dismissed with Ignore on the watch (spec 2026-12-25-phone-reply-from-notification § 1d).
/// Keyed by the item id, which carries the transition time, so the same task waiting again is a new item and
/// shows up again. Foundation only: the watch compiles it, and it is tested beside the inbox classes.
final class WatchIgnored {
    /// Old ids fall away; the inbox never lists more than 20 items at once.
    static let limit = 200
    private let file: URL
    private let lock = NSLock()

    init(directory: URL, name: String = "watch-ignored.json") {
        file = directory.appendingPathComponent(name)
    }

    func ignore(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        var ids = read().filter { $0 != id }
        ids.append(id)
        if ids.count > Self.limit { ids.removeFirst(ids.count - Self.limit) }
        write(ids)
    }

    func contains(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return read().contains(id)
    }

    /// `ids` without the ignored ones, in the order given.
    func visible(_ ids: [String]) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let ignored = Set(read())
        return ids.filter { !ignored.contains($0) }
    }

    private func read() -> [String] {
        guard let data = try? Data(contentsOf: file), let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return ids
    }

    private func write(_ ids: [String]) {
        guard let data = try? JSONEncoder().encode(ids) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
