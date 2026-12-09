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
        defaultView: "list"
    )
}

extension SettingsValues {
    private enum DecodingKeys: String, CodingKey {
        case theme, showHeader, showSizes, showDates, maxEntries
        case peekEnabled, sevenZipFallbackEnabled, thumbnailRows, defaultView
    }

    /// Mirrors written before `defaultView` existed must keep the rest of the user's settings, so
    /// the new key is optional instead of failing the whole decode.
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
    }
}

/// Settings shared between the host app and the Quick Look extensions.
///
/// The host app keeps its own copy in `UserDefaults` and mirrors it to
/// `pressViewer.app/Contents/Resources/pressviewer-settings.json`. The extensions read that file:
/// app extensions may read the bundle of the app that contains them, which works with ad-hoc
/// signing (an app group would need a real team and a provisioning profile).
final class SharedSettings {
    static let shared = SharedSettings()
    static let fileName = "pressviewer-settings.json"

    private let isHostApp: Bool
    private let defaults = UserDefaults.standard
    private var values: SettingsValues

    /// Where the extensions look for the mirrored settings.
    private(set) var settingsFileURL: URL?
    /// False when the last write failed (for example a read-only /Applications).
    private(set) var lastWriteSucceeded = true

    private init() {
        isHostApp = Bundle.main.bundleURL.pathExtension == "app"
        settingsFileURL = Self.resolveSettingsFile()

        if isHostApp {
            values = Self.load(from: defaults) ?? .defaults
            persist()  // make sure the mirror exists after a fresh install
        } else {
            values = Self.load(from: settingsFileURL) ?? .defaults
        }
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

        static func capture(_ settings: SharedSettings = .shared) -> Snapshot {
            Snapshot(
                theme: settings.theme,
                showHeader: settings.showHeader,
                showSizes: settings.showSizes,
                showDates: settings.showDates,
                maxEntries: settings.maxEntries,
                peekEnabled: settings.peekEnabled,
                sevenZipFallbackEnabled: settings.sevenZipFallbackEnabled,
                thumbnailRows: settings.thumbnailRows,
                defaultView: settings.defaultView
            )
        }
    }

    // MARK: - Persistence

    /// Writes the mirror the extensions read. Only the host app writes.
    func persist() {
        guard isHostApp else { return }
        Self.store(values, in: defaults)

        guard let url = settingsFileURL else {
            lastWriteSucceeded = false
            return
        }
        do {
            // The app bundle may not have a Resources folder yet (Xcode only creates it when the
            // target ships resources), so make sure it exists before writing the mirror.
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(values)
            try data.write(to: url, options: .atomic)
            lastWriteSucceeded = true
        } catch {
            lastWriteSucceeded = false
        }
    }

    /// Walks up from the current bundle (app or .appex) to the containing .app.
    private static func resolveSettingsFile() -> URL? {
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
    }
}
