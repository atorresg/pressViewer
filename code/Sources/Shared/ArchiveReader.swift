import Foundation

/// Chooses the engine for a file: libarchive first, 7zz (through XPC) as fallback.
enum ArchiveReader {
    private static let logger = PVLog.logger("ArchiveReader")

    static func list(
        url: URL,
        settings: SharedSettings.Snapshot,
        password: String? = nil,
        loadPeek: Bool = true,
        allowFallback: Bool = true,
        ensurePeekPath: String? = nil
    ) async -> Result<ArchiveListing, Error> {
        guard isSupported(url) else { return .failure(ArchiveError.notAnArchive) }

        let result = await listArchive(url: url, settings: settings, password: password, loadPeek: loadPeek, allowFallback: allowFallback)
        guard case .success(var listing) = result else { return result }
        if loadPeek, let path = ensurePeekPath, !path.isEmpty {
            listing = await withPeek(listing, url: url, password: password, path: path)
        }
        return .success(listing)
    }

    /// Reads one entry on demand. Big archives hit the inline payload budget long before the last
    /// entry, so the entry the user actually clicked is fetched explicitly.
    private static func withPeek(
        _ listing: ArchiveListing,
        url: URL,
        password: String?,
        path: String
    ) async -> ArchiveListing {
        guard listing.peek[path] == nil,
              let entry = listing.entries.first(where: { $0.path == path }),
              !entry.isDirectory
        else { return listing }

        let maxBytes = PeekBuilder.maxBytes(for: path)
        let data: Data?
        switch listing.engine {
        case .libarchive:
            data = try? LibArchiveEngine().read(url: url, entryPath: path, maxBytes: maxBytes, password: password)
        case .sevenZip:
            if case .success(let bytes) = await SevenZipClient.shared.read(
                path: url.path,
                entry: path,
                password: password,
                maxBytes: maxBytes
            ) {
                data = bytes
            } else {
                data = nil
            }
        }

        guard let data, let payload = PeekBuilder.payload(from: data, path: path, truncated: data.count >= maxBytes) else {
            return listing
        }

        var updated = listing
        updated.peek[path] = payload
        return updated
    }

    private static func listArchive(
        url: URL,
        settings: SharedSettings.Snapshot,
        password: String?,
        loadPeek: Bool,
        allowFallback: Bool
    ) async -> Result<ArchiveListing, Error> {

        var libarchiveError: Error?
        do {
            let options = LibArchiveEngine.Options(
                maxEntries: settings.maxEntries,
                loadPeek: loadPeek && settings.peekEnabled
            )
            let listing = try LibArchiveEngine().list(url: url, options: options, password: password)
            if !listing.entries.isEmpty {
                return .success(listing)
            }
            // Empty listing on a non-empty file usually means encrypted headers.
            libarchiveError = ArchiveError.passwordRequired
        } catch {
            libarchiveError = error
        }

        guard settings.sevenZipFallbackEnabled, allowFallback else {
            return .failure(libarchiveError ?? ArchiveError.notAnArchive)
        }

        switch await SevenZipClient.shared.list(path: url.path, password: password, maxEntries: settings.maxEntries) {
        case .success(var listing):
            listing.unlocked = password != nil
            listing.notes.insert("Listed with 7zz (libarchive could not open it)", at: 0)
            if settings.peekEnabled, loadPeek {
                listing.notes.append("Peek is not available when the listing comes from 7zz.")
            }
            return .success(listing)
        case .failure(let error):
            // A password verdict from 7zz is more specific than libarchive's generic failure.
            if case ArchiveError.passwordRequired = error { return .failure(error) }
            if case ArchiveError.wrongPassword = error { return .failure(error) }
            return .failure(libarchiveError ?? error)
        }
    }

    static func isSupported(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        for compound in ["tar.gz", "tar.bz2", "tar.xz", "tar.lz", "tar.zst", "tar.z"] where name.hasSuffix("." + compound) {
            return true
        }
        let ext = url.pathExtension.lowercased()
        if ArchiveFormat.supportedExtensions.contains(ext) { return true }
        // Multi-volume RAR: foo.r01, foo.part2.rar handled above; keep the numeric RAR volumes too.
        if ext.count == 3, ext.hasPrefix("r"), ext.dropFirst().allSatisfy(\.isNumber) { return true }
        return false
    }
}
