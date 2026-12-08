import Foundation

/// Fallback engine: runs the official 7-Zip command line (`7zz`) and parses `l -slt`.
/// Used only when libarchive cannot list the archive (encrypted 7z headers, multi-volume RAR, …).
struct SevenZipEngine {
    struct RunResult {
        let code: Int32
        let stdout: String
        let stderr: String

        var combined: String { stdout + "\n" + stderr }
    }

    /// Where we look for `7zz`, in order.
    static func locateExecutable() -> URL? {
        var candidates: [URL] = []

        // 1. Bundled next to the XPC service / inside the app bundle.
        let bundle = Bundle.main
        if let resources = bundle.resourceURL {
            candidates.append(resources.appendingPathComponent("7zz"))
        }
        // …/Contents/XPCServices/SevenZipXPC.xpc → …/Contents/Resources/7zz
        candidates.append(
            bundle.bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/7zz")
        )

        // 1b. Bundled in the XPC service that lives inside the preview extension.
        var appURL = bundle.bundleURL
        while appURL.pathExtension != "app", appURL.path != "/" {
            appURL = appURL.deletingLastPathComponent()
        }
        if appURL.pathExtension == "app" {
            candidates.append(
                appURL
                    .appendingPathComponent("Contents/PlugIns/PreviewExtension.appex/Contents/XPCServices/SevenZipXPC.xpc/Contents/Resources/7zz")
            )
            candidates.append(appURL.appendingPathComponent("Contents/Resources/7zz"))
        }

        // 2. Installed by fetch-tools.sh / the app.
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            candidates.append(support.appendingPathComponent("pressViewer/7zz"))
        }

        // 3. Development checkout: <repo>/tools/7zz next to the running executable.
        var directory = URL(fileURLWithPath: CommandLine.arguments.first ?? "")
            .standardizedFileURL
            .deletingLastPathComponent()
        for _ in 0..<8 where directory.path != "/" {
            candidates.append(directory.appendingPathComponent("tools/7zz"))
            directory = directory.deletingLastPathComponent()
        }

        // 4. Homebrew / manual installs.
        for path in ["/opt/homebrew/bin/7zz", "/usr/local/bin/7zz", "/opt/homebrew/bin/7z", "/usr/local/bin/7z"] {
            candidates.append(URL(fileURLWithPath: path))
        }

        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// tar.gz / tar.xz / tar.zst … need the outer layer decompressed before listing the tar.
    static func isTarCompressed(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        let suffixes = [
            "tar.gz", "tgz", "tar.bz2", "tbz", "tbz2", "tar.xz", "txz",
            "tar.lz", "tlz", "tar.zst", "tzst", "tar.z"
        ]
        return suffixes.contains { name.hasSuffix("." + $0) }
    }

    static func passwordArgument(_ password: String?) -> String {
        guard let password, !password.isEmpty else { return "-p" }  // empty password, never prompt
        return "-p" + password
    }

    static func run(_ executable: URL, args: [String], timeout: TimeInterval = 25) throws -> RunResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        var environment = ProcessInfo.processInfo.environment
        environment["LANG"] = "en_US.UTF-8"
        environment["LC_ALL"] = "en_US.UTF-8"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            throw ArchiveError.engineUnavailable("7zz: \(error.localizedDescription)")
        }

        let deadline = Date().addingTimeInterval(timeout)
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global().async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        while group.wait(timeout: .now() + 0.2) == .timedOut {
            if Date() > deadline {
                process.terminate()
                throw ArchiveError.engineUnavailable("7zz timed out")
            }
        }
        process.waitUntilExit()

        return RunResult(
            code: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }

    /// Runs several 7zz stages connected by pipes (used for tar.gz and friends).
    static func runPipeline(_ stages: [[String]], timeout: TimeInterval = 30) throws -> RunResult {
        guard let executable = locateExecutable() else {
            throw ArchiveError.engineUnavailable("7zz")
        }
        guard let lastIndex = stages.indices.last else {
            throw ArchiveError.engineUnavailable("7zz")
        }

        var processes: [Process] = []
        var previousOutput: Pipe?
        var finalOutput: Pipe?

        for (index, args) in stages.enumerated() {
            let process = Process()
            process.executableURL = executable
            process.arguments = args
            var environment = ProcessInfo.processInfo.environment
            environment["LANG"] = "en_US.UTF-8"
            environment["LC_ALL"] = "en_US.UTF-8"
            process.environment = environment
            process.standardInput = previousOutput?.fileHandleForReading ?? FileHandle.nullDevice

            let output = Pipe()
            process.standardOutput = output
            if index == lastIndex {
                process.standardError = output
                finalOutput = output
            } else {
                process.standardError = FileHandle.nullDevice
            }
            previousOutput = output
            processes.append(process)
        }

        do {
            for process in processes { try process.run() }
        } catch {
            throw ArchiveError.engineUnavailable("7zz: \(error.localizedDescription)")
        }

        guard let finalOutput else { throw ArchiveError.engineUnavailable("7zz") }

        var data = Data()
        let deadline = Date().addingTimeInterval(timeout)
        let handle = finalOutput.fileHandleForReading
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if Date() > deadline {
                processes.forEach { $0.terminate() }
                break
            }
        }
        processes.forEach { $0.waitUntilExit() }

        return RunResult(
            code: processes[lastIndex].terminationStatus,
            stdout: String(decoding: data, as: UTF8.self),
            stderr: ""
        )
    }

    // MARK: - Listing

    static func list(path: String, password: String?, maxEntries: Int) throws -> ArchiveListing {
        guard let executable = locateExecutable() else {
            throw ArchiveError.engineUnavailable("7zz")
        }

        let result: RunResult
        if isTarCompressed(path) {
            result = try runPipeline([
                ["x", "-so", passwordArgument(password), "--", path],
                ["l", "-si", "-ttar", "-slt"]
            ])
        } else {
            result = try run(executable, args: ["l", "-slt", passwordArgument(password), "--", path])
        }
        let output = result.combined

        if output.localizedCaseInsensitiveContains("Wrong password")
            || output.localizedCaseInsensitiveContains("Incorrect password") {
            throw password == nil ? ArchiveError.passwordRequired : ArchiveError.wrongPassword
        }
        if output.localizedCaseInsensitiveContains("Cannot open encrypted archive")
            || output.localizedCaseInsensitiveContains("Can not open encrypted archive") {
            throw password == nil ? ArchiveError.passwordRequired : ArchiveError.wrongPassword
        }
        if !output.contains("----------") && !output.contains("Type = ") {
            throw ArchiveError.cannotOpen(shortReason(from: output))
        }

        var parsed = parse(output)
        if isTarCompressed(path) {
            let outer = (path as NSString).pathExtension.uppercased()
            parsed.format = "TAR + \(outer)"
        }
        var entries = parsed.entries
        var truncated = false
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
            truncated = true
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let archiveSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

        return ArchiveListing(
            format: parsed.format,
            engine: .sevenZip,
            entries: entries,
            truncated: truncated,
            archiveSize: archiveSize,
            headersEncrypted: false,
            notes: parsed.notes,
            peek: [:],
            unlocked: password != nil
        )
    }

    // MARK: - Single entry payload

    static func read(path: String, entry: String, password: String?, maxBytes: Int) throws -> Data {
        guard let executable = locateExecutable() else {
            throw ArchiveError.engineUnavailable("7zz")
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["x", "-so", passwordArgument(password), "--", path, entry]
        var environment = ProcessInfo.processInfo.environment
        environment["LANG"] = "en_US.UTF-8"
        environment["LC_ALL"] = "en_US.UTF-8"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe

        do {
            try process.run()
        } catch {
            throw ArchiveError.engineUnavailable("7zz: \(error.localizedDescription)")
        }

        var data = Data()
        let handle = pipe.fileHandleForReading
        while data.count <= maxBytes {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        if data.count > maxBytes { data = data.prefix(maxBytes) }
        process.terminate()
        process.waitUntilExit()

        guard !data.isEmpty else {
            throw ArchiveError.cannotOpen("could not read the entry")
        }
        return data
    }

    // MARK: - Extraction

    /// Extracts one entry with 7zz. 7zz keeps the path stored in the archive, so the entry is staged
    /// in a temporary folder and then moved to `destination/<entry name>`, never overwriting.
    @discardableResult
    static func extract(path: String, entry: String, password: String?, destination: URL) throws -> [URL] {
        guard let executable = locateExecutable() else {
            throw ArchiveError.engineUnavailable("7zz")
        }

        let destinationExisted = FileManager.default.fileExists(atPath: destination.path)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let staging = destination.appendingPathComponent(".pressviewer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        do {
            let result = try run(executable, args: [
                "x", "-y", "-o" + staging.path, passwordArgument(password), "--", path, entry
            ], timeout: 120)

            let extracted = staging.appendingPathComponent(entry)
            guard result.code == 0 || result.code == 1,
                  FileManager.default.fileExists(atPath: extracted.path)
            else {
                let output = result.combined
                let mentionsPassword = output.localizedCaseInsensitiveContains("password")
                    || output.localizedCaseInsensitiveContains("encrypted archive")
                if mentionsPassword {
                    throw (password?.isEmpty == false) ? ArchiveError.wrongPassword : ArchiveError.passwordRequired
                }
                throw ArchiveError.cannotOpen(shortReason(from: output))
            }

            let root = ExtractionDestination.uniqueURL(for: (entry as NSString).lastPathComponent, in: destination)
            try FileManager.default.moveItem(at: extracted, to: root)
            return [root]
        } catch {
            // Do not leave an empty destination folder behind when we created it ourselves.
            if !destinationExisted { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
    }

    // MARK: - Parsing `7zz l -slt`

    struct ParsedListing {
        var entries: [ArchiveEntry]
        var format: String
        var notes: [String]
    }

    static func parse(_ output: String) -> ParsedListing {
        let lines = output.components(separatedBy: "\n")
        let separatorIndex = lines.lastIndex { $0.trimmingCharacters(in: .whitespaces) == "----------" }
        let headerLines = separatorIndex.map { Array(lines[..<$0]) } ?? lines
        let entryLines = separatorIndex.map { Array(lines[($0 + 1)...]) } ?? []

        var type = ""
        var solid = false
        var volumes = 0
        for raw in headerLines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let range = line.range(of: " = ") else { continue }
            let key = String(line[..<range.lowerBound])
            let value = String(line[range.upperBound...])
            switch key {
            case "Type":    type = value
            case "Solid":   solid = (value == "+")
            case "Volumes": volumes = Int(value) ?? 0
            default:        break
            }
        }

        var entries: [ArchiveEntry] = []
        var block: [String: String] = [:]

        func flush() {
            defer { block = [:] }
            guard let name = block["Path"], !name.isEmpty else { return }
            let attributes = block["Attributes"] ?? ""
            let isDirectory = block["Folder"] == "+" || attributes.hasPrefix("D")
            var path = name
            while path.hasPrefix("./") { path.removeFirst(2) }
            if path.hasPrefix("/") { path.removeFirst() }
            while path.hasSuffix("/") { path.removeLast() }
            guard !path.isEmpty else { return }

            var entry = ArchiveEntry(
                path: path,
                isDirectory: isDirectory,
                isSymlink: attributes.contains("l"),
                symlinkTarget: nil,
                size: Int64(block["Size"] ?? "") ?? 0,
                packedSize: Int64(block["Packed Size"] ?? ""),
                modified: parseDate(block["Modified"]),
                isEncrypted: block["Encrypted"] == "+",
                mode: nil
            )
            if isDirectory { entry.size = 0 }
            entries.append(entry)
        }

        for raw in entryLines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            guard let range = line.range(of: " = ") else {
                if line.hasSuffix(" =") { block[String(line.dropLast(2))] = "" }
                continue
            }
            let key = String(line[..<range.lowerBound])
            let value = String(line[range.upperBound...])
            if key == "Path", block["Path"] != nil { flush() }
            block[key] = value
        }
        flush()

        var notes: [String] = []
        if solid { notes.append("Solid archive") }
        if volumes > 1 { notes.append("\(volumes) volumes") }

        let format: String
        switch type.lowercased() {
        case "rar5": format = "RAR 5"
        case "rar":  format = "RAR"
        case "7z":   format = "7z"
        case "":     format = "ARCHIVE"
        default:     format = type.uppercased()
        }

        return ParsedListing(entries: entries, format: format, notes: notes)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static func parseDate(_ value: String?) -> Date? {
        guard let value, value.count >= 19 else { return nil }
        return dateFormatter.date(from: String(value.prefix(19)))
    }

    private static func shortReason(from output: String) -> String {
        let lines = output
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("7-Zip") && !$0.hasPrefix("64-bit") }
        return lines.suffix(4).joined(separator: " · ")
    }
}
