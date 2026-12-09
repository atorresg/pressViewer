import Foundation

/// Values shared between the host app and the Quick Look extensions.
struct SettingsValues: Codable, Equatable {
    var theme: String
    var showHeader: Bool
    var showSizes: Bool
    var showDates: Bool
    var maxEntries: Int
    var peekEnabled: Bool
    var sevenZipFallbackEnabled: Bool
    var thumbnailRows: Int
    /// View every preview opens with: one of `SettingsValues.viewModes`.
    var defaultView: String
    /// Whether the folders of the list view start expanded. When false every folder starts
    /// collapsed and only the root level is visible until the user opens one.
    var expandFoldersByDefault: Bool

    /// Views the preview can open with. Kept here (and not in `PreviewHTMLBuilder`) because the
    /// settings app does not compile the HTML builder.
    static let viewModes = ["list", "grid"]

    static let defaults = SettingsValues(
        theme: "auto",
        showHeader: true,
        showSizes: true,
        showDates: true,
        maxEntries: 20_000,
        peekEnabled: true,
        sevenZipFallbackEnabled: true,
        thumbnailRows: 12,
        defaultView: "list",
        expandFoldersByDefault: true
    )
}

extension SettingsValues {
    private enum DecodingKeys: String, CodingKey {
        case theme, showHeader, showSizes, showDates, maxEntries
        case peekEnabled, sevenZipFallbackEnabled, thumbnailRows, defaultView
        case expandFoldersByDefault
    }

    /// Mirrors written before `defaultView` or `expandFoldersByDefault` existed must keep the rest
    /// of the user's settings, so those keys are optional instead of failing the whole decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DecodingKeys.self)
        theme = try container.decode(String.self, forKey: .theme)
        showHeader = try container.decode(Bool.self, forKey: .showHeader)
        showSizes = try container.decode(Bool.self, forKey: .showSizes)
        showDates = try container.decode(Bool.self, forKey: .showDates)
        maxEntries = try container.decode(Int.self, forKey: .maxEntries)
        peekEnabled = try container.decode(Bool.self, forKey: .peekEnabled)
        sevenZipFallbackEnabled = try container.decode(Bool.self, forKey: .sevenZipFallbackEnabled)
        thumbnailRows = try container.decode(Int.self, forKey: .thumbnailRows)
        defaultView = try container.decodeIfPresent(String.self, forKey: .defaultView)
            ?? SettingsValues.defaults.defaultView
        expandFoldersByDefault = try container.decodeIfPresent(Bool.self, forKey: .expandFoldersByDefault)
            ?? SettingsValues.defaults.expandFoldersByDefault
    }
}

/// Settings shared between the host app and the Quick Look extensions.
///
/// The host app keeps its own copy in `UserDefaults` and mirrors it into the **sandbox container**
/// of each extension (`~/Library/Containers/<bundle id>/Data/Library/Application Support/pressViewer/`)
/// because that is the only place a sandboxed extension is allowed to read besides its own bundle.
/// An app group would be the usual answer, but it needs a real team and a provisioning profile,
/// and ad-hoc signing cannot use one.
final class SharedSettings {
    static let shared = SharedSettings()
    static let fileName = "pressviewer-settings.json"
    /// Folder inside each extension container that holds the mirror.
    private static let folderName = "Library/Application Support/pressViewer"

    /// Extensions that read the mirror; the host app writes one copy into each of their containers.
    static let previewExtensionBundleID = "com.alex.pressViewer.PreviewExtension"
    static let thumbnailExtensionBundleID = "com.alex.pressViewer.ThumbnailExtension"

    private let isHostApp: Bool
    private let defaults = UserDefaults.standard
    private var values: SettingsValues

    /// Files the host app writes: one per extension container.
    private(set) var settingsFileURLs: [URL] = []
    /// Files this process reads, in order: its own container (extensions), the preview extension's
    /// container (command line tools, which run outside every sandbox), and the mirror older
    /// versions wrote inside the app bundle.
    private let readURLs: [URL]

    /// Path shown in the settings window.
    var settingsFileURL: URL? { settingsFileURLs.first }
    /// False when the last write failed.
    private(set) var lastWriteSucceeded = true

    private init() {
        isHostApp = Bundle.main.bundleURL.pathExtension == "app"
        let previewContainer = Self.containerFileURL(bundleID: Self.previewExtensionBundleID)

        if isHostApp {
            settingsFileURLs = [
                previewContainer,
                Self.containerFileURL(bundleID: Self.thumbnailExtensionBundleID)
            ]
            readURLs = settingsFileURLs
            values = Self.load(from: defaults) ?? .defaults
            persist()  // make sure the mirror exists after a fresh install
        } else {
            let own = Self.ownContainerFileURL()
            settingsFileURLs = [own]
            readURLs = [own, previewContainer, Self.resolveBundleMirror()].compactMap { $0 }
            values = Self.readMirror(from: readURLs) ?? .defaults
        }
    }

    /// First mirror that can be read and decoded.
    private static func readMirror(from urls: [URL]) -> SettingsValues? {
        for url in urls {
            if let values = load(from: url) { return values }
        }
        return nil
    }

    /// Re-reads the mirror. Quick Look keeps extension processes alive between previews, so without
    /// this a long-lived process would keep serving the settings of the first file it previewed.
    /// Values are kept when no mirror can be read, so a transient failure never resets anything.
    func reload() {
        guard !isHostApp else { return }
        if let fresh = Self.readMirror(from: readURLs) { values = fresh }
    }

    // MARK: - Values

    var theme: String {
        get { values.theme }
        set { values.theme = newValue; persist() }
    }

    var showHeader: Bool {
        get { values.showHeader }
        set { values.showHeader = newValue; persist() }
    }

    var showSizes: Bool {
        get { values.showSizes }
        set { values.showSizes = newValue; persist() }
    }

    var showDates: Bool {
        get { values.showDates }
        set { values.showDates = newValue; persist() }
    }

    var maxEntries: Int {
        get { min(max(values.maxEntries, 100), 200_000) }
        set { values.maxEntries = min(max(newValue, 100), 200_000); persist() }
    }

    var peekEnabled: Bool {
        get { values.peekEnabled }
        set { values.peekEnabled = newValue; persist() }
    }

    var sevenZipFallbackEnabled: Bool {
        get { values.sevenZipFallbackEnabled }
        set { values.sevenZipFallbackEnabled = newValue; persist() }
    }

    var thumbnailRows: Int {
        get { min(max(values.thumbnailRows, 4), 40) }
        set { values.thumbnailRows = min(max(newValue, 4), 40); persist() }
    }

    /// View every preview opens with ("list" or "grid"); anything else falls back to the list.
    var defaultView: String {
        get { SettingsValues.viewModes.contains(values.defaultView) ? values.defaultView : SettingsValues.defaults.defaultView }
        set {
            values.defaultView = SettingsValues.viewModes.contains(newValue) ? newValue : SettingsValues.defaults.defaultView
            persist()
        }
    }

    var expandFoldersByDefault: Bool {
        get { values.expandFoldersByDefault }
        set { values.expandFoldersByDefault = newValue; persist() }
    }

    /// Snapshot used by the Quick Look extensions (they read once per request).
    struct Snapshot: Sendable {
        let theme: String
        let showHeader: Bool
        let showSizes: Bool
        let showDates: Bool
        let maxEntries: Int
        let peekEnabled: Bool
        let sevenZipFallbackEnabled: Bool
        let thumbnailRows: Int
        let defaultView: String
        let expandFoldersByDefault: Bool

        /// - Parameter refresh: re-read the mirror first; extensions pass `true` on every request.
        static func capture(_ settings: SharedSettings = .shared, refresh: Bool = false) -> Snapshot {
            if refresh { settings.reload() }
            return Snapshot(
                theme: settings.theme,
                showHeader: settings.showHeader,
                showSizes: settings.showSizes,
                showDates: settings.showDates,
                maxEntries: settings.maxEntries,
                peekEnabled: settings.peekEnabled,
                sevenZipFallbackEnabled: settings.sevenZipFallbackEnabled,
                thumbnailRows: settings.thumbnailRows,
                defaultView: settings.defaultView,
                expandFoldersByDefault: settings.expandFoldersByDefault
            )
        }
    }

    // MARK: - Persistence

    /// Writes the mirror the extensions read. Only the host app writes.
    func persist() {
        guard isHostApp else { return }
        Self.store(values, in: defaults)

        guard !settingsFileURLs.isEmpty, let data = try? JSONEncoder().encode(values) else {
            lastWriteSucceeded = false
            return
        }

        var allSucceeded = true
        for url in settingsFileURLs {
            do {
                // The container only exists once the extension has run at least once, so create it.
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: url, options: .atomic)
            } catch {
                allSucceeded = false
            }
        }
        lastWriteSucceeded = allSucceeded
    }

    /// Mirror inside the sandbox container of `bundleID`, as seen from outside the sandbox.
    private static func containerFileURL(bundleID: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/\(bundleID)/Data", isDirectory: true)
            .appendingPathComponent(Self.folderName, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// Mirror inside the container of the current process. Inside a sandbox `NSHomeDirectory()` is
    /// the container's `Data` folder, which is exactly where `containerFileURL` points.
    private static func ownContainerFileURL() -> URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(Self.folderName, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// Walks up from the current bundle (app or .appex) to the containing .app and returns the
    /// mirror older versions wrote in its Resources.
    private static func resolveBundleMirror() -> URL? {
        var url = Bundle.main.bundleURL
        while url.pathExtension != "app", url.path != "/" {
            url = url.deletingLastPathComponent()
        }
        guard url.pathExtension == "app" else { return nil }
        return url
            .appendingPathComponent("Contents/Resources")
            .appendingPathComponent(fileName)
    }

    private static func load(from url: URL?) -> SettingsValues? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SettingsValues.self, from: data)
    }

    private static func load(from defaults: UserDefaults) -> SettingsValues? {
        guard defaults.object(forKey: "pv.theme") != nil else { return nil }
        var values = SettingsValues.defaults
        values.theme = defaults.string(forKey: "pv.theme") ?? values.theme
        values.showHeader = defaults.bool(forKey: "pv.showHeader")
        values.showSizes = defaults.bool(forKey: "pv.showSizes")
        values.showDates = defaults.bool(forKey: "pv.showDates")
        let maxEntries = defaults.integer(forKey: "pv.maxEntries")
        if maxEntries > 0 { values.maxEntries = maxEntries }
        values.peekEnabled = defaults.bool(forKey: "pv.peekEnabled")
        values.sevenZipFallbackEnabled = defaults.bool(forKey: "pv.sevenZipFallback")
        let rows = defaults.integer(forKey: "pv.thumbnailRows")
        if rows > 0 { values.thumbnailRows = rows }
        values.defaultView = defaults.string(forKey: "pv.defaultView") ?? values.defaultView
        values.expandFoldersByDefault = defaults.object(forKey: "pv.expandFoldersByDefault") as? Bool
            ?? values.expandFoldersByDefault
        return values
    }

    private static func store(_ values: SettingsValues, in defaults: UserDefaults) {
        defaults.set(values.theme, forKey: "pv.theme")
        defaults.set(values.showHeader, forKey: "pv.showHeader")
        defaults.set(values.showSizes, forKey: "pv.showSizes")
        defaults.set(values.showDates, forKey: "pv.showDates")
        defaults.set(values.maxEntries, forKey: "pv.maxEntries")
        defaults.set(values.peekEnabled, forKey: "pv.peekEnabled")
        defaults.set(values.sevenZipFallbackEnabled, forKey: "pv.sevenZipFallback")
        defaults.set(values.thumbnailRows, forKey: "pv.thumbnailRows")
        defaults.set(values.defaultView, forKey: "pv.defaultView")
        defaults.set(values.expandFoldersByDefault, forKey: "pv.expandFoldersByDefault")
    }
}
