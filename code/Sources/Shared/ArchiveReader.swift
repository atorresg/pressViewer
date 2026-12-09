import Foundation

/// Chooses the engine for a file: libarchive first, 7zz (through XPC) as fallback.
enum ArchiveReader {
    private static let logger = PVLog.logger("ArchiveReader")

    static func list(
        url: URL,
        settings: SharedSettings.Snapshot,
        password: String? = nil,
        allowFallback: Bool = true
    ) async -> Result<ArchiveListing, Error> {
        guard isSupported(url) else { return .failure(ArchiveError.notAnArchive) }
        return await listArchive(url: url, settings: settings, password: password, allowFallback: allowFallback)
    }

    private static func listArchive(
        url: URL,
        settings: SharedSettings.Snapshot,
        password: String?,
        allowFallback: Bool
    ) async -> Result<ArchiveListing, Error> {

        var libarchiveError: Error?
        do {
            let options = LibArchiveEngine.Options(maxEntries: settings.maxEntries)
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
