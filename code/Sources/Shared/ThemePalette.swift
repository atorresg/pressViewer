import Foundation

/// Colour palettes for the preview and the Finder thumbnails.
/// Values follow the well-known editor themes so pressViewer matches the look of dotViewer.
struct ThemePalette: Equatable, Sendable {
    let name: String
    let isDark: Bool
    let background: String
    let text: String
    let comment: String
    let keyword: String
    let string: String
    let number: String
    let type: String
    let function: String
    let property: String
    let punctuation: String
    let accent: String
    let tag: String

    // UI semantics derived from the palette (same rules as dotViewer).
    var header: String { isDark ? "#1F232B" : "#F2F3F5" }
    var surface: String { isDark ? "#1E222A" : "#F5F7FA" }
    var surfaceStrong: String { isDark ? "#2B303B" : "#E9EDF2" }
    var border: String { isDark ? "rgba(255,255,255,0.08)" : "rgba(0,0,0,0.08)" }
    var success: String { isDark ? "#3FB950" : "#1A7F37" }

    static let selectableThemes: [(id: String, title: String)] = [
        ("auto", "Atom One (system)"),
        ("atomOneLight", "Atom One Light"),
        ("atomOneDark", "Atom One Dark"),
        ("githubAuto", "GitHub (system)"),
        ("githubLight", "GitHub Light"),
        ("githubDark", "GitHub Dark"),
        ("xcodeAuto", "Xcode (system)"),
        ("xcodeLight", "Xcode Light"),
        ("xcodeDark", "Xcode Dark"),
        ("solarizedAuto", "Solarized (system)"),
        ("solarizedLight", "Solarized Light"),
        ("solarizedDark", "Solarized Dark"),
        ("tokyoNight", "Tokyo Night"),
        ("blackout", "Blackout")
    ]

    static func followsSystemAppearance(theme: String) -> Bool {
        systemThemePair(for: theme) != nil
    }

    static func systemThemePair(for theme: String) -> (light: ThemePalette, dark: ThemePalette)? {
        switch theme {
        case "auto":          return (.atomOneLight, .atomOneDark)
        case "githubAuto":    return (.githubLight, .githubDark)
        case "xcodeAuto":     return (.xcodeLight, .xcodeDark)
        case "solarizedAuto": return (.solarizedLight, .solarizedDark)
        default:              return nil
        }
    }

    static func palette(for theme: String, systemIsDark: Bool) -> ThemePalette {
        if let pair = systemThemePair(for: theme) {
            return systemIsDark ? pair.dark : pair.light
        }
        switch theme {
        case "atomOneLight":  return .atomOneLight
        case "atomOneDark":   return .atomOneDark
        case "githubLight":   return .githubLight
        case "githubDark":    return .githubDark
        case "xcodeLight":    return .xcodeLight
        case "xcodeDark":     return .xcodeDark
        case "solarizedLight": return .solarizedLight
        case "solarizedDark": return .solarizedDark
        case "tokyoNight":    return .tokyoNight
        case "blackout":      return .blackout
        default:              return systemIsDark ? .atomOneDark : .atomOneLight
        }
    }

    static let atomOneLight = ThemePalette(
        name: "Atom One Light", isDark: false,
        background: "#FAFAFA", text: "#383A42", comment: "#A0A1A7", keyword: "#A626A4",
        string: "#50A14F", number: "#986801", type: "#C18401", function: "#4078F2",
        property: "#0184BC", punctuation: "#383A42", accent: "#007AFF", tag: "#E45649"
    )

    static let atomOneDark = ThemePalette(
        name: "Atom One Dark", isDark: true,
        background: "#282C34", text: "#ABB2BF", comment: "#5C6370", keyword: "#C678DD",
        string: "#98C379", number: "#D19A66", type: "#E5C07B", function: "#61AFEF",
        property: "#56B6C2", punctuation: "#ABB2BF", accent: "#007AFF", tag: "#E06C75"
    )

    static let githubLight = ThemePalette(
        name: "GitHub Light", isDark: false,
        background: "#FFFFFF", text: "#24292E", comment: "#6A737D", keyword: "#D73A49",
        string: "#032F62", number: "#005CC5", type: "#E36209", function: "#6F42C1",
        property: "#005CC5", punctuation: "#24292E", accent: "#0969DA", tag: "#22863A"
    )

    static let githubDark = ThemePalette(
        name: "GitHub Dark", isDark: true,
        background: "#0D1117", text: "#C9D1D9", comment: "#8B949E", keyword: "#FF7B72",
        string: "#A5D6FF", number: "#79C0FF", type: "#FFA657", function: "#D2A8FF",
        property: "#79C0FF", punctuation: "#C9D1D9", accent: "#2F81F7", tag: "#7EE787"
    )

    static let xcodeLight = ThemePalette(
        name: "Xcode Light", isDark: false,
        background: "#FFFFFF", text: "#000000", comment: "#3F6E2A", keyword: "#AD3DA4",
        string: "#C41A16", number: "#1C00CF", type: "#0B4F79", function: "#326D74",
        property: "#0B4F79", punctuation: "#000000", accent: "#007AFF", tag: "#326D74"
    )

    static let xcodeDark = ThemePalette(
        name: "Xcode Dark", isDark: true,
        background: "#1F1F24", text: "#E6E6E6", comment: "#6A9955", keyword: "#C586C0",
        string: "#CE9178", number: "#B5CEA8", type: "#DABAFF", function: "#67B7A4",
        property: "#9CDCFE", punctuation: "#E6E6E6", accent: "#0A84FF", tag: "#67B7A4"
    )

    static let solarizedLight = ThemePalette(
        name: "Solarized Light", isDark: false,
        background: "#FDF6E3", text: "#657B83", comment: "#93A1A1", keyword: "#859900",
        string: "#2AA198", number: "#D33682", type: "#B58900", function: "#268BD2",
        property: "#268BD2", punctuation: "#657B83", accent: "#268BD2", tag: "#268BD2"
    )

    static let solarizedDark = ThemePalette(
        name: "Solarized Dark", isDark: true,
        background: "#002B36", text: "#839496", comment: "#586E75", keyword: "#859900",
        string: "#2AA198", number: "#D33682", type: "#B58900", function: "#268BD2",
        property: "#268BD2", punctuation: "#839496", accent: "#268BD2", tag: "#268BD2"
    )

    static let tokyoNight = ThemePalette(
        name: "Tokyo Night", isDark: true,
        background: "#1A1B26", text: "#A9B1D6", comment: "#565F89", keyword: "#BB9AF7",
        string: "#9ECE6A", number: "#FF9E64", type: "#2AC3DE", function: "#7AA2F7",
        property: "#7DCFFF", punctuation: "#A9B1D6", accent: "#7AA2F7", tag: "#F7768E"
    )

    static let blackout = ThemePalette(
        name: "Blackout", isDark: true,
        background: "#0E0E10", text: "#E0E0E0", comment: "#808080", keyword: "#C678DD",
        string: "#98C379", number: "#D19A66", type: "#E5C07B", function: "#61AFEF",
        property: "#56B6C2", punctuation: "#E0E0E0", accent: "#007AFF", tag: "#E06C75"
    )
}

enum SystemAppearance {
    /// Same approach as dotViewer: read the global interface style.
    static func isDark(defaults: UserDefaults = .standard) -> Bool {
        guard let style = defaults.string(forKey: "AppleInterfaceStyle") else { return false }
        return style.caseInsensitiveCompare("dark") == .orderedSame
    }
}

enum PreviewFont {
    static let codeCSSStack = "\"SF Mono\", ui-monospace, Menlo, Monaco, Consolas, \"Liberation Mono\", monospace"
    static let sansCSSStack = "-apple-system, BlinkMacSystemFont, \"Segoe UI\", Helvetica, Arial, sans-serif"
}
