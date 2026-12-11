import Foundation

/// Regenerates the Finder thumbnails that are on screen after a setting changed.
///
/// Finder keeps the icon of a file until the file itself changes. Measured on macOS 27: purging the
/// Quick Look cache, `NSWorkspace.noteFileSystemChanged`, touching the folder or adding a file to
/// it do not make Finder ask for a thumbnail again — only a change of the file's modification date
/// does (a change of the access date or of an extended attribute does not). The refresh therefore
/// bumps that date, lets Finder ask again, and puts the original date back, so the archives the
/// user sees end up exactly as they were. The Quick Look cache is purged first, otherwise the
/// second request — the one with the original date — would be answered with the image cached
/// before the setting changed.
enum ThumbnailRefresh {
    private static let logger = PVLog.logger("ThumbnailRefresh")
    private static let queue = DispatchQueue(label: "com.alex.pressViewer.thumbnail-refresh", qos: .utility)
    private static let lock = NSLock()
    private static var pending: DispatchWorkItem?
    private static var lastSignature: String?

    /// Time Finder needs to notice the change and ask for the thumbnail before the original
    /// modification date is put back.
    private static let settleDelay: TimeInterval = 0.6

    /// Coalesces the burst of changes a stepper produces into a single refresh.
    static func schedule(after delay: TimeInterval = 0.35) {
        lock.lock()
        pending?.cancel()
        let item = DispatchWorkItem { refresh() }
        pending = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Records the current values, so the first change after the app launches only regenerates
    /// when it really reaches the thumbnail.
    static func prime() {
        let current = signature(of: SharedSettings.Snapshot.capture())
        lock.lock()
        lastSignature = current
        lock.unlock()
    }

    /// Regenerates the thumbnails of the archives the journal knows about. Nothing happens when no
    /// archive was asked for, so the Quick Look cache is only purged when there is something to
    /// regenerate.
    static func refresh() {
        let current = signature(of: SharedSettings.Snapshot.capture())
        lock.lock()
        let unchanged = current == lastSignature
        lastSignature = current
        lock.unlock()
        guard !unchanged else {
            logger.info("No thumbnail setting changed, nothing to regenerate")
            return
        }

        let journal = SharedSettings.shared.companionFileURL(ThumbnailJournal.fileName)
        let entries = ThumbnailJournal.read(from: journal)
        let urls = entries
            .map { URL(fileURLWithPath: $0.path) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            logger.info("No archive on screen, nothing to regenerate")
            return
        }

        purgeQuickLookCache()

        var originals: [(url: URL, date: Date)] = []
        for url in urls {
            guard let original = modificationDate(of: url) else { continue }
            // One second later than the original: guaranteed to be a change, and as close as
            // possible to the date the file really has.
            guard setModificationDate(original.addingTimeInterval(1), of: url) else { continue }
            originals.append((url, original))
        }
        guard !originals.isEmpty else { return }

        Thread.sleep(forTimeInterval: settleDelay)

        var restored = 0
        for (url, original) in originals {
            // If something else wrote the file while Finder was rendering it, its date is not ours
            // to put back.
            guard let current = modificationDate(of: url),
                  abs(current.timeIntervalSince(original.addingTimeInterval(1))) < 0.5 else { continue }
            if setModificationDate(original, of: url) { restored += 1 }
        }
        logger.info("Regenerated \(originals.count) thumbnail(s), \(restored) date(s) put back")
    }

    /// The values that reach the thumbnail. Dates and "expand folders by default" only affect the
    /// preview, so changing them must not purge the Quick Look cache of the whole system.
    private static func signature(of settings: SharedSettings.Snapshot) -> String {
        [
            settings.theme,
            String(settings.showHeader),
            String(settings.showSizes),
            String(settings.thumbnailRows),
            String(settings.maxEntries),
            String(settings.sevenZipFallbackEnabled)
        ].joined(separator: "|")
    }

    private static func purgeQuickLookCache() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        process.arguments = ["-r", "cache"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            logger.error("Could not purge the Quick Look cache: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private static func setModificationDate(_ date: Date, of url: URL) -> Bool {
        do {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            return true
        } catch {
            logger.error("Could not touch \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
