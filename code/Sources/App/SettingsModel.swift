import Foundation
import Combine

/// Mirrors SharedSettings into the UI and refreshes the extension / engine status.
final class SettingsModel: ObservableObject {
    @Published var theme: String { didSet { settings.theme = theme } }
    @Published var showHeader: Bool { didSet { settings.showHeader = showHeader } }
    @Published var showSizes: Bool { didSet { settings.showSizes = showSizes } }
    @Published var showDates: Bool { didSet { settings.showDates = showDates } }
    @Published var maxEntries: Int { didSet { settings.maxEntries = maxEntries } }
    @Published var thumbnailRows: Int { didSet { settings.thumbnailRows = thumbnailRows } }
    @Published var defaultView: String { didSet { settings.defaultView = defaultView } }
    @Published var expandFoldersByDefault: Bool { didSet { settings.expandFoldersByDefault = expandFoldersByDefault } }
    @Published var peekEnabled: Bool { didSet { settings.peekEnabled = peekEnabled } }
    @Published var sevenZipFallbackEnabled: Bool { didSet { settings.sevenZipFallbackEnabled = sevenZipFallbackEnabled } }

    @Published private(set) var previewExtensionEnabled = false
    @Published private(set) var thumbnailExtensionEnabled = false
    @Published private(set) var sevenZipPath: String?
    @Published private(set) var sevenZipVersion: String?
    @Published private(set) var settingsFilePath: String?
    @Published private(set) var settingsMirrorWritable = true
    @Published private(set) var libarchiveVersion = ""

    private let settings = SharedSettings.shared

    init() {
        theme = settings.theme
        showHeader = settings.showHeader
        showSizes = settings.showSizes
        showDates = settings.showDates
        maxEntries = settings.maxEntries
        thumbnailRows = settings.thumbnailRows
        defaultView = settings.defaultView
        expandFoldersByDefault = settings.expandFoldersByDefault
        peekEnabled = settings.peekEnabled
        sevenZipFallbackEnabled = settings.sevenZipFallbackEnabled
        settingsFilePath = settings.settingsFileURL?.path
        settingsMirrorWritable = settings.lastWriteSucceeded
        libarchiveVersion = LibArchiveEngine.version()
        refreshStatus()
    }

    func refreshStatus() {
        settingsFilePath = settings.settingsFileURL?.path
        settingsMirrorWritable = settings.lastWriteSucceeded

        previewExtensionEnabled = ExtensionStatus.isEnabled(bundleID: ExtensionStatus.previewBundleID)
        thumbnailExtensionEnabled = ExtensionStatus.isEnabled(bundleID: ExtensionStatus.thumbnailBundleID)

        let executable = SevenZipEngine.locateExecutable()
        sevenZipPath = executable?.path
        if let executable, let result = try? SevenZipEngine.run(executable, args: ["i"], timeout: 5) {
            sevenZipVersion = result.stdout
                .components(separatedBy: "\n")
                .first { $0.contains("7-Zip") }?
                .trimmingCharacters(in: .whitespaces)
        } else {
            sevenZipVersion = nil
        }
    }

    func resetToDefaults() {
        theme = "auto"
        showHeader = true
        showSizes = true
        showDates = true
        maxEntries = 20_000
        thumbnailRows = 12
        defaultView = SettingsValues.defaults.defaultView
        expandFoldersByDefault = SettingsValues.defaults.expandFoldersByDefault
        peekEnabled = true
        sevenZipFallbackEnabled = true
    }
}

enum ExtensionStatus {
    static let previewBundleID = SharedSettings.previewExtensionBundleID
    static let thumbnailBundleID = SharedSettings.thumbnailExtensionBundleID

    /// `pluginkit -m -i <id>` prints one line per match; a leading "+" means enabled.
    static func isEnabled(bundleID: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = ["-m", "-i", bundleID]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return false
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(decoding: data, as: UTF8.self)
        guard let line = output.components(separatedBy: "\n").first(where: { $0.contains(bundleID) }) else {
            return false
        }
        return line.trimmingCharacters(in: .whitespaces).hasPrefix("+")
    }
}
