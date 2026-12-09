import Foundation

/// Which engine produced a listing.
enum ArchiveEngineKind: String, Codable, Sendable {
    case libarchive
    case sevenZip

    var displayName: String {
        switch self {
        case .libarchive: return "libarchive"
        case .sevenZip:   return "7zz"
        }
    }
}

/// One entry inside an archive. `path` is always normalized: no leading "/" and no "./".
struct ArchiveEntry: Codable, Sendable, Hashable {
    var path: String
    var isDirectory: Bool
    var isSymlink: Bool = false
    var symlinkTarget: String?
    var size: Int64 = 0
    var packedSize: Int64?
    var modified: Date?
    var isEncrypted: Bool = false
    var mode: UInt32?

    var displayName: String { (path as NSString).lastPathComponent }
    var fileExtension: String { (path as NSString).pathExtension.lowercased() }

    /// Finder hides these; we hide them too so the tree matches what the user would see.
    var isAppleMetadata: Bool {
        if path.hasPrefix("__MACOSX/") || path == "__MACOSX" { return true }
        let name = displayName
        return name.hasPrefix("._") || name == ".DS_Store"
    }
}

struct ArchiveListing: Codable, Sendable {
    var format: String
    var engine: ArchiveEngineKind
    var entries: [ArchiveEntry]
    var truncated: Bool
    var archiveSize: Int64
    var headersEncrypted: Bool
    var notes: [String]
    /// True when the listing was produced with a password, so entries are readable.
    var unlocked: Bool

    init(
        format: String,
        engine: ArchiveEngineKind,
        entries: [ArchiveEntry],
        truncated: Bool = false,
        archiveSize: Int64 = 0,
        headersEncrypted: Bool = false,
        notes: [String] = [],
        unlocked: Bool = false
    ) {
        self.format = format
        self.engine = engine
        self.entries = entries
        self.truncated = truncated
        self.archiveSize = archiveSize
        self.headersEncrypted = headersEncrypted
        self.notes = notes
        self.unlocked = unlocked
    }

    var visibleEntries: [ArchiveEntry] { entries.filter { !$0.isAppleMetadata } }
    var fileCount: Int { visibleEntries.filter { !$0.isDirectory }.count }
    var directoryCount: Int { visibleEntries.filter { $0.isDirectory }.count }
    var totalSize: Int64 { visibleEntries.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) } }
    var totalPacked: Int64 {
        let packed = visibleEntries.compactMap { $0.isDirectory ? nil : $0.packedSize }
        return packed.isEmpty ? 0 : packed.reduce(0, +)
    }
    var hasEncryptedEntries: Bool { headersEncrypted || visibleEntries.contains { $0.isEncrypted } }
}

enum ExtractionDestination {
    /// Never overwrite: if `name` already exists in `directory`, use "name 2", "name 3", …
    static func uniqueURL(for name: String, in directory: URL) -> URL {
        var candidate = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            candidate = directory.appendingPathComponent(next)
            index += 1
        }
        return candidate
    }
}

enum ArchiveError: LocalizedError {
    case cannotOpen(String)
    case unsupportedFormat
    case passwordRequired
    case wrongPassword
    case engineUnavailable(String)
    case notAnArchive

    var errorDescription: String? {
        switch self {
        case .cannotOpen(let reason):     return "Could not open the archive: \(reason)"
        case .unsupportedFormat:          return "Unsupported format."
        case .passwordRequired:           return "This archive is encrypted and requires a password."
        case .wrongPassword:              return "Wrong password."
        case .engineUnavailable(let name): return "The \(name) engine is not available."
        case .notAnArchive:               return "This does not look like an archive."
        }
    }
}

// MARK: - Format helpers

enum ArchiveFormat {
    /// Extensions we advertise in the Quick Look extensions.
    static let supportedExtensions: Set<String> = [
        "zip", "zipx", "jar", "war", "ear", "apk", "ipa", "xpi", "nupkg", "whl", "epub",
        "tar", "tgz", "tbz", "tbz2", "txz", "tlz", "tzst", "gz", "bz2", "xz", "lz", "lzma", "z", "zst",
        "7z", "rar", "r00", "cab", "cpio", "iso", "xar", "pkg", "xip", "deb", "rpm", "lha", "lzh",
        "ipsw", "cdr", "dmg", "ar", "a", "msi", "wim", "squashfs"
    ]

    /// Short badge shown in the header and in Finder thumbnails.
    static func badge(for url: URL, listing: ArchiveListing?) -> String {
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()

        // Compound extensions first: foo.tar.gz reads better as "TAR.GZ" than as "GZ".
        for compound in ["tar.gz", "tar.bz2", "tar.xz", "tar.lz", "tar.zst", "tar.z"] where name.hasSuffix("." + compound) {
            return compound.uppercased()
        }
        if ext == "r00" || (ext.count == 3 && ext.hasPrefix("r") && ext.dropFirst().allSatisfy(\.isNumber)) {
            return "RAR"
        }
        if !ext.isEmpty, supportedExtensions.contains(ext) {
            return ext.uppercased()
        }
        if let listing, !listing.format.isEmpty {
            return listing.format.uppercased()
        }
        return ext.isEmpty ? "ARCHIVE" : ext.uppercased()
    }

}

// MARK: - Formatting

enum ArchiveFormatting {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    static func bytes(_ value: Int64) -> String {
        value <= 0 ? "—" : byteFormatter.string(fromByteCount: value)
    }

    static func date(_ value: Date?) -> String {
        guard let value else { return "" }
        return dateFormatter.string(from: value)
    }

    static func ratio(packed: Int64, size: Int64) -> String? {
        guard size > 0, packed > 0, packed < size else { return nil }
        let percent = Int((Double(packed) / Double(size)) * 100)
        return "\(percent)%"
    }
}
