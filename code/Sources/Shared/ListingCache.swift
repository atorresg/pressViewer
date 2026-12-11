import Foundation

/// Listings of archives that were already read.
///
/// Reading an archive is the only expensive part of a thumbnail or a preview — a 289 MB tar.gz takes
/// ~0.6 s because gzip has to be decompressed to count the entries, and a 1.4 GB zip on an SD card
/// ~1.3 s because libarchive seeks once per entry — while drawing the card takes under a
/// millisecond. The same file is asked for several times: Finder requests a thumbnail at more than
/// one size, the host app regenerates every thumbnail twice when a setting changes, and reopening a
/// preview lists the archive again. A listing is therefore kept in memory for the life of the
/// process and on disk inside the container of the extension, keyed by everything that can change
/// the result.
///
/// Listings made with a password are never cached: they depend on the password and would outlive
/// the session that unlocked them.
enum ListingCache {
    /// Bump when `ArchiveEntry` or `ArchiveListing` change shape: files of older versions are then
    /// ignored instead of being decoded into something that no longer matches.
    private static let formatVersion = 1
    private static let folderName = "listings"
    /// Listings kept in memory. Each one can hold up to `maxEntries` entries, so this is small.
    private static let memoryLimit = 4
    private static let diskLimitFiles = 48
    private static let diskLimitBytes = 64 * 1_024 * 1_024
    /// A single listing larger than this is not written: it would cost more to decode than to read
    /// the archive again.
    private static let maxFileBytes = 8 * 1_024 * 1_024

    private static let logger = PVLog.logger("ListingCache")
    private static let lock = NSLock()
    private static var memory: [Key: ArchiveListing] = [:]
    private static var memoryOrder: [Key] = []
    private static let diskQueue = DispatchQueue(label: "pressViewer.listing-cache", qos: .utility)

    /// Everything that can change what a listing contains.
    struct Key: Hashable {
        let path: String
        let fileSize: Int64
        let modified: Int64
        let inode: UInt64
        let maxEntries: Int
        let fallback: Bool

        /// One `stat`, cheaper than asking `FileManager` for the attributes. The nanoseconds of the
        /// modification date are part of the key: the host app moves the date of an archive by
        /// fractions of a second to make Finder ask for its thumbnail again.
        init?(url: URL, settings: SharedSettings.Snapshot, allowFallback: Bool) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            self.path = url.path
            self.fileSize = Int64(info.st_size)
            self.modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
            self.inode = UInt64(info.st_ino)
            self.maxEntries = settings.maxEntries
            self.fallback = settings.sevenZipFallbackEnabled && allowFallback
        }

        /// Stable across processes and launches, unlike `Hasher`.
        var fileName: String {
            let text = "\(path)|\(fileSize)|\(modified)|\(inode)|\(maxEntries)|\(fallback)"
            return "v\(ListingCache.formatVersion)-\(Self.stableHash(text)).plist"
        }

        /// FNV-1a, 64 bits.
        private static func stableHash(_ text: String) -> String {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
            return String(hash, radix: 16)
        }
    }

    /// `PV_DISABLE_LISTING_CACHE=1` turns the cache off, to measure what a request costs without it.
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["PV_DISABLE_LISTING_CACHE"] == nil
    }

    /// Folder inside the container of the extension. Only the extensions cache on disk: `pvctl` runs
    /// outside every sandbox and would write into the user's home directory.
    private static var diskFolder: URL? {
        guard Bundle.main.bundleURL.pathExtension == "appex" else { return nil }
        return SharedSettings.shared.companionFileURL(folderName)
    }

    /// A listing read before for this exact file, or `nil` when the archive has to be read again.
    static func lookup(url: URL, settings: SharedSettings.Snapshot, allowFallback: Bool) -> ArchiveListing? {
        guard isEnabled, let key = Key(url: url, settings: settings, allowFallback: allowFallback) else {
            return nil
        }

        lock.lock()
        let cached = memory[key]
        lock.unlock()
        if let cached { return cached }

        guard let folder = diskFolder, let listing = read(key: key, folder: folder) else { return nil }
        remember(key, listing)
        return listing
    }

    /// Keeps `listing` for the next request of the same file. Listings of unlocked archives are
    /// dropped: they depend on the password.
    static func store(
        _ listing: ArchiveListing,
        url: URL,
        settings: SharedSettings.Snapshot,
        allowFallback: Bool
    ) {
        guard isEnabled, !listing.unlocked else { return }
        guard let key = Key(url: url, settings: settings, allowFallback: allowFallback) else { return }
        remember(key, listing)

        guard let folder = diskFolder else { return }
        // Encoding and writing a listing must never delay the reply.
        diskQueue.async {
            guard let data = encode(listing), data.count <= maxFileBytes else { return }
            write(data, key: key, folder: folder)
            prune(folder)
        }
    }

    // MARK: - Memory

    private static func remember(_ key: Key, _ listing: ArchiveListing) {
        lock.lock()
        defer { lock.unlock() }
        if memory[key] == nil { memoryOrder.append(key) }
        memory[key] = listing
        while memoryOrder.count > memoryLimit {
            memory.removeValue(forKey: memoryOrder.removeFirst())
        }
    }

    // MARK: - Disk

    private static func encode(_ listing: ArchiveListing) -> Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(listing)
    }

    private static func read(key: Key, folder: URL) -> ArchiveListing? {
        let url = folder.appendingPathComponent(key.fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(ArchiveListing.self, from: data)
    }

    private static func write(_ data: Data, key: Key, folder: URL) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(key.fileName), options: .atomic)
        } catch {
            // A listing that cannot be written only costs the next request a full read.
            logger.error("Could not write the listing cache: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Keeps the folder inside its budget by deleting the oldest listings. Files of an older format
    /// version and files whose archive changed are garbage too, and they age out the same way.
    private static func prune(_ folder: URL) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: keys
        ) else { return }

        let files: [(url: URL, date: Date, size: Int)] = urls.compactMap { url in
            guard url.pathExtension == "plist",
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  let date = values.contentModificationDate,
                  let size = values.fileSize
            else { return nil }
            return (url, date, size)
        }

        var remaining = files.count
        var bytes = files.reduce(0) { $0 + $1.size }
        guard remaining > diskLimitFiles || bytes > diskLimitBytes else { return }

        for file in files.sorted(by: { $0.date < $1.date }) {
            guard remaining > diskLimitFiles || bytes > diskLimitBytes else { break }
            guard (try? FileManager.default.removeItem(at: file.url)) != nil else { continue }
            remaining -= 1
            bytes -= file.size
        }
    }
}
