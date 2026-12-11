import Foundation

/// Archives Finder recently asked a thumbnail for.
///
/// Finder only asks for a thumbnail again when the file itself changes, so the host app has to know
/// which archives are on screen to be able to regenerate them when a setting changes. The thumbnail
/// extension records every request here, inside its own sandbox container, and the host app reads
/// the file from outside.
enum ThumbnailJournal {
    static let fileName = "thumbnail-journal.json"
    /// Requests kept, newest first.
    static let limit = 64
    /// A file that is already in the journal is only rewritten after this interval, so a burst of
    /// Finder requests does not turn into a burst of writes.
    private static let rewriteInterval: TimeInterval = 2

    struct Entry: Codable, Equatable {
        let path: String
        let date: Date
    }

    private static let lock = NSLock()
    private static var cache: [Entry]?
    private static var lastWrite: Date?

    /// Records a thumbnail that was rendered. Called from the thumbnail extension on every request.
    static func record(path: String, in url: URL) {
        lock.lock()
        defer { lock.unlock() }

        let now = Date()
        var entries = cache ?? read(from: url)
        let isNew = !entries.contains { $0.path == path }
        entries.removeAll { $0.path == path }
        entries.insert(Entry(path: path, date: now), at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        cache = entries

        let isStale = lastWrite.map { now.timeIntervalSince($0) >= rewriteInterval } ?? true
        guard isNew || isStale else { return }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        do {
            // The container only exists once the extension has run at least once.
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
            lastWrite = now
        } catch {
            // A journal that cannot be written only costs the live refresh of the thumbnails.
        }
    }

    /// Requests recorded in `url`, newest first. Empty when there is no journal yet.
    static func read(from url: URL) -> [Entry] {
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }
}
