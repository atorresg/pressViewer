import Foundation

/// Reads archive headers (and optionally small entry payloads) with the libarchive that ships
/// with macOS. No subprocess, no third-party framework.
struct LibArchiveEngine {
    struct Options {
        var maxEntries: Int = 20_000
        var loadPeek: Bool = true
        var maxPeekTextBytes: Int = 64 * 1024
        var maxPeekImageBytes: Int = 1_500_000
        var maxPeekTotalBytes: Int = 6_000_000

        static let headersOnly = Options(loadPeek: false)
    }

    private let logger = PVLog.logger("LibArchive")

    // MARK: - Listing

    func list(url: URL, options: Options, password: String? = nil) throws -> ArchiveListing {
        let archive = try open(url, password: password)
        defer { archive_read_free(archive) }

        var entries: [ArchiveEntry] = []
        var peek: [String: PeekPayload] = [:]
        var peekBudget = options.maxPeekTotalBytes
        var truncated = false
        var entryPtr: OpaquePointer?
        var readFailed = false
        var passwordFailed = false
        var verifiedPassword = false
        var encryptedEntriesSeen = 0
        var encryptedEntriesRead = 0

        while true {
            let status = archive_read_next_header(archive, &entryPtr)
            if status == ARCHIVE_EOF { break }
            if status != ARCHIVE_OK && status != ARCHIVE_WARN {
                let reason = errorString(archive) ?? "code \(status)"
                // A failure mid-way still leaves a usable partial listing.
                if entries.isEmpty { throw ArchiveError.cannotOpen(reason) }
                truncated = true
                break
            }
            guard let raw = entryPtr else { break }

            if entries.count >= options.maxEntries {
                truncated = true
                break
            }

            guard let path = normalizedPath(raw) else {
                archive_read_data_skip(archive)
                continue
            }

            let filetype = UInt32(archive_entry_filetype(raw))
            let isDirectory = (filetype & UInt32(AE_IFMT)) == UInt32(AE_IFDIR) || path.hasSuffix("/")
            let isSymlink = (filetype & UInt32(AE_IFMT)) == UInt32(AE_IFLNK)
            let size = max(0, archive_entry_size(raw))
            let encrypted = archive_entry_is_encrypted(raw) != 0

            let entry = ArchiveEntry(
                path: path,
                isDirectory: isDirectory,
                isSymlink: isSymlink,
                symlinkTarget: archive_entry_symlink(raw).map { String(cString: $0) },
                size: isDirectory ? 0 : size,
                packedSize: nil,
                modified: archive_entry_mtime_is_set(raw) != 0
                    ? Date(timeIntervalSince1970: TimeInterval(archive_entry_mtime(raw)))
                    : nil,
                isEncrypted: encrypted,
                mode: UInt32(archive_entry_perm(raw))
            )

            // With a password we can read encrypted entries too; without one they stay locked.
            let canRead = password != nil || !encrypted

            if canRead, !isDirectory, !isSymlink, encrypted, password != nil {
                encryptedEntriesSeen += 1
            }

            if options.loadPeek, !isDirectory, !isSymlink, canRead, peekBudget > 0,
               let payload = readPeek(archive: archive, entry: entry, options: options, budget: &peekBudget, failed: &readFailed) {
                peek[entry.path] = payload
                if encrypted { encryptedEntriesRead += 1 }
            } else if canRead, !isDirectory, !isSymlink, encrypted, password != nil, !verifiedPassword {
                // Not peekable, but we still need to know whether the password works.
                let (_, _, failed) = readData(archive: archive, maxBytes: 1)
                if failed { readFailed = true } else { encryptedEntriesRead += 1 }
                verifiedPassword = true
            } else {
                archive_read_data_skip(archive)
            }

            if readFailed {
                passwordFailed = true
                readFailed = false
            }

            entries.append(entry)
        }

        // A password that cannot decrypt anything is a wrong password, not a valid listing.
        if password != nil, passwordFailed, encryptedEntriesSeen > 0, encryptedEntriesRead == 0 {
            throw ArchiveError.wrongPassword
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let archiveSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

        return ArchiveListing(
            format: formatLabel(archive: archive, url: url),
            engine: .libarchive,
            entries: entries,
            truncated: truncated,
            archiveSize: archiveSize,
            headersEncrypted: archive_read_has_encrypted_entries(archive) == 1 && entries.isEmpty,
            notes: [],
            peek: peek,
            unlocked: password != nil && !passwordFailed
        )
    }

    // MARK: - Single entry payload

    func read(url: URL, entryPath: String, maxBytes: Int, password: String? = nil) throws -> Data {
        let archive = try open(url, password: password)
        defer { archive_read_free(archive) }

        var entryPtr: OpaquePointer?
        while true {
            let status = archive_read_next_header(archive, &entryPtr)
            if status == ARCHIVE_EOF { break }
            if status != ARCHIVE_OK && status != ARCHIVE_WARN {
                throw ArchiveError.cannotOpen(errorString(archive) ?? "code \(status)")
            }
            guard let raw = entryPtr else { break }
            guard let path = normalizedPath(raw) else {
                archive_read_data_skip(archive)
                continue
            }
            if path == entryPath {
                let (data, _, failed) = readData(archive: archive, maxBytes: maxBytes)
                if failed { throw ArchiveError.wrongPassword }
                return data
            }
            archive_read_data_skip(archive)
        }
        throw ArchiveError.cannotOpen("the entry does not exist in the archive")
    }

    /// Hands every requested entry to `handler` as it is read, so the caller can reduce it to
    /// something small and let the raw bytes go. Holding them all at once is what used to blow up
    /// memory on archives full of photos.
    func forEachEntry(
        url: URL,
        paths: Set<String>,
        password: String? = nil,
        maxBytesPerEntry: Int = 12 * 1024 * 1024,
        handler: (String, Data) -> Void
    ) throws {
        guard !paths.isEmpty else { return }

        let archive = try open(url, password: password)
        defer { archive_read_free(archive) }

        var seen = 0
        var entryPtr: OpaquePointer?

        while true {
            let status = archive_read_next_header(archive, &entryPtr)
            if status == ARCHIVE_EOF { break }
            if status != ARCHIVE_OK && status != ARCHIVE_WARN { break }
            guard let raw = entryPtr else { break }
            guard let path = normalizedPath(raw), paths.contains(path) else {
                archive_read_data_skip(archive)
                continue
            }
            let (data, _, failed) = readData(archive: archive, maxBytes: maxBytesPerEntry)
            if !failed, !data.isEmpty {
                handler(path, data)
                seen += 1
            }
            if seen == paths.count { break }
        }
    }

    /// Extracts one entry (a file, or a whole folder) into `destination`.
    ///
    /// The clicked entry lands directly in `destination` under its own name — extracting
    /// `tmp/otros/18` writes `destination/18/…` and extracting `tmp/otros/18/foo.jpg` writes
    /// `destination/foo.jpg`. Nothing else in the archive is touched, and an existing item is never
    /// overwritten: the name gets a numeric suffix instead.
    @discardableResult
    func extract(url: URL, entry: String, to destination: URL, password: String? = nil) throws -> [URL] {
        // Nothing is written until we know the requested entries can actually be read, so a locked
        // archive never leaves an empty folder or a zero-byte file behind.
        if try requiresPassword(url: url, entry: entry, password: password) {
            throw ArchiveError.passwordRequired
        }

        let archive = try open(url, password: password)
        defer { archive_read_free(archive) }

        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let root = ExtractionDestination.uniqueURL(for: (entry as NSString).lastPathComponent, in: destination)
        var createdRoot = false
        let prefix = entry + "/"
        var wroteSomething = false
        var entryPtr: OpaquePointer?

        while true {
            let status = archive_read_next_header(archive, &entryPtr)
            if status == ARCHIVE_EOF { break }
            if status != ARCHIVE_OK && status != ARCHIVE_WARN {
                throw ArchiveError.cannotOpen(errorString(archive) ?? "code \(status)")
            }
            guard let raw = entryPtr else { break }
            guard let path = normalizedPath(raw) else {
                archive_read_data_skip(archive)
                continue
            }
            guard path == entry || path.hasPrefix(prefix) else {
                archive_read_data_skip(archive)
                continue
            }

            let subpath = path == entry ? "" : String(path.dropFirst(entry.count + 1))
            let components = subpath.split(separator: "/").map(String.init)
            guard !components.contains(".."), !subpath.hasPrefix("/") else {
                archive_read_data_skip(archive)
                continue
            }

            let target = components.reduce(root) { $0.appendingPathComponent($1) }
            let filetype = UInt32(archive_entry_filetype(raw))
            let isDirectory = (filetype & UInt32(AE_IFMT)) == UInt32(AE_IFDIR)
            let isSymlink = (filetype & UInt32(AE_IFMT)) == UInt32(AE_IFLNK)

            do {
                if isSymlink {
                    if let link = archive_entry_symlink(raw) {
                        try FileManager.default.createDirectory(
                            at: target.deletingLastPathComponent(),
                            withIntermediateDirectories: true
                        )
                        try? FileManager.default.createSymbolicLink(atPath: target.path, withDestinationPath: String(cString: link))
                        wroteSomething = true
                        createdRoot = true
                    }
                    archive_read_data_skip(archive)
                    continue
                }

                if isDirectory {
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    wroteSomething = true
                    createdRoot = true
                    archive_read_data_skip(archive)
                    continue
                }

                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                guard FileManager.default.createFile(atPath: target.path, contents: nil),
                      let handle = try? FileHandle(forWritingTo: target)
                else {
                    throw ArchiveError.cannotOpen("could not create \(subpath.isEmpty ? entry : subpath)")
                }
                let result = archive_read_data_into_fd(archive, handle.fileDescriptor)
                try? handle.close()
                guard result == ARCHIVE_OK else {
                    throw ArchiveError.cannotOpen("could not write \(subpath.isEmpty ? entry : subpath)")
                }
                wroteSomething = true
                createdRoot = true
            } catch {
                // Leave nothing half-written behind.
                if createdRoot { try? FileManager.default.removeItem(at: root) }
                throw error
            }
        }

        guard wroteSomething else {
            throw ArchiveError.cannotOpen("the entry was not found in the archive")
        }
        return [root]
    }

    /// True when any entry under `entry` is encrypted and no password was supplied.
    private func requiresPassword(url: URL, entry: String, password: String?) throws -> Bool {
        guard password?.isEmpty != false else { return false }

        let archive = try open(url, password: password)
        defer { archive_read_free(archive) }

        let prefix = entry + "/"
        var entryPtr: OpaquePointer?
        while true {
            let status = archive_read_next_header(archive, &entryPtr)
            if status == ARCHIVE_EOF { break }
            if status != ARCHIVE_OK && status != ARCHIVE_WARN { break }
            guard let raw = entryPtr else { break }
            defer { archive_read_data_skip(archive) }

            guard let path = normalizedPath(raw), path == entry || path.hasPrefix(prefix) else { continue }
            if archive_entry_is_encrypted(raw) != 0 { return true }
        }
        return false
    }

    static func version() -> String {
        guard let v = archive_version_string() else { return "libarchive" }
        return String(cString: v)
    }

    // MARK: - Internals

    private func open(_ url: URL, password: String? = nil) throws -> OpaquePointer {
        guard let archive = archive_read_new() else {
            throw ArchiveError.cannotOpen("could not create the reader")
        }
        archive_read_support_filter_all(archive)
        archive_read_support_format_all(archive)
        if let password, !password.isEmpty {
            archive_read_add_passphrase(archive, password)
        }

        let status: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(ARCHIVE_FATAL) }
            return archive_read_open_filename(archive, path, 102_400)
        }
        if status != ARCHIVE_OK {
            let reason = errorString(archive) ?? "code \(status)"
            archive_read_free(archive)
            if reason.localizedCaseInsensitiveContains("password") || reason.localizedCaseInsensitiveContains("encrypt") {
                throw ArchiveError.passwordRequired
            }
            throw ArchiveError.cannotOpen(reason)
        }
        return archive
    }

    private func errorString(_ archive: OpaquePointer) -> String? {
        guard let raw = archive_error_string(archive) else { return nil }
        return String(cString: raw)
    }

    private func normalizedPath(_ entry: OpaquePointer) -> String? {
        let raw = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry)
        guard let raw else { return nil }
        var path = String(cString: raw)
        while path.hasPrefix("./") { path.removeFirst(2) }
        if path.hasPrefix("/") { path.removeFirst() }
        while path.hasSuffix("/") { path.removeLast() }
        return path.isEmpty ? nil : path
    }

    /// Returns the bytes read, whether the data was cut at `maxBytes`, and whether the read
    /// failed (a wrong password surfaces as a read error).
    private func readData(archive: OpaquePointer, maxBytes: Int) -> (Data, Bool, Bool) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var truncated = false
        var failed = false

        while true {
            let read: Int = chunk.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return archive_read_data(archive, base, raw.count)
            }
            if read < 0 { failed = true; break }
            if read == 0 { break }
            buffer.append(contentsOf: chunk[0..<read])
            if buffer.count > maxBytes {
                buffer = buffer.prefix(maxBytes)
                truncated = true
                break
            }
        }
        return (buffer, truncated, failed)
    }

    /// Reads the inline payload for an entry. `failed` tells the caller the data could not be
    /// decrypted, which is how a wrong password is detected.
    private func readPeek(
        archive: OpaquePointer,
        entry: ArchiveEntry,
        options: Options,
        budget: inout Int,
        failed: inout Bool
    ) -> PeekPayload? {
        let ext = entry.fileExtension
        let isText = ArchiveFormat.isTextLike(path: entry.path)
        let imageMime = ArchiveFormat.imageMimeType(for: ext)

        if isText, entry.size > 0, entry.size <= options.maxPeekTextBytes * 4 {
            let (data, truncated, readFailed) = readData(archive: archive, maxBytes: options.maxPeekTextBytes)
            if readFailed { failed = true }
            guard !data.isEmpty else { return nil }
            budget -= data.count
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            return PeekPayload(kind: .text, text: text, base64: nil, mimeType: "text/plain", truncated: truncated)
        }

        if let imageMime, entry.size > 0, entry.size <= options.maxPeekImageBytes {
            let (data, truncated, readFailed) = readData(archive: archive, maxBytes: options.maxPeekImageBytes)
            if readFailed { failed = true }
            guard !data.isEmpty else { return nil }
            budget -= data.count
            return PeekPayload(kind: .image, text: nil, base64: data.base64EncodedString(), mimeType: imageMime, truncated: truncated)
        }

        return nil
    }

    private func formatLabel(archive: OpaquePointer, url: URL) -> String {
        guard let raw = archive_format_name(archive) else {
            return url.pathExtension.uppercased()
        }
        let name = String(cString: raw)
        let lower = name.lowercased()
        // "7-Zip" contains "zip", so it has to be checked first.
        if lower.contains("7-zip") || lower.contains("7zip") { return "7z" }
        if lower.contains("zip") { return "ZIP" }
        if lower.contains("rar") { return lower.contains("5") ? "RAR 5" : "RAR" }
        if lower.contains("tar") || lower.contains("pax") || lower.contains("ustar") { return "TAR" }
        if lower.contains("cab") { return "CAB" }
        if lower.contains("iso") { return "ISO" }
        if lower.contains("xar") { return "XAR" }
        if lower.contains("cpio") { return "CPIO" }
        if lower.contains("lha") || lower.contains("lzh") { return "LHA" }
        return name
    }
}
