import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("Quick Look Extensions") {
                statusRow(title: "Preview (space bar)", enabled: model.previewExtensionEnabled)
                statusRow(title: "Finder thumbnails", enabled: model.thumbnailExtensionEnabled)
                HStack {
                    Button("Refresh status") { model.refreshStatus() }
                    Button("Open extensions settings") { openExtensionsSettings() }
                }
                if !model.settingsMirrorWritable {
                    Text("""
                    Could not write \(model.settingsFilePath ?? "the settings file"), so the \
                    extensions keep their default values. Install the app in a folder your user can \
                    write to (for example ~/Applications).
                    """)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                } else if let path = model.settingsFilePath {
                    Text("Settings shared with the extensions at \(path)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            Section("Appearance") {
                Picker("Theme", selection: $model.theme) {
                    ForEach(ThemePalette.selectableThemes, id: \.id) { theme in
                        Text(theme.title).tag(theme.id)
                    }
                }
                Picker("Default view", selection: $model.defaultView) {
                    Text("List").tag("list")
                    Text("Grid").tag("grid")
                }
                .pickerStyle(.segmented)
                Toggle("Show header", isOn: $model.showHeader)
                Toggle("Show sizes", isOn: $model.showSizes)
                Toggle("Show dates", isOn: $model.showDates)
            }

            Section("Content") {
                Stepper(
                    "Maximum entries read: \(model.maxEntries.formatted())",
                    value: $model.maxEntries,
                    in: 100...200_000,
                    step: 1_000
                )
                Stepper(
                    "Rows in the thumbnail: \(model.thumbnailRows)",
                    value: $model.thumbnailRows,
                    in: 4...40
                )
                Toggle("Peek inside files without extracting (text and images)", isOn: $model.peekEnabled)
            }

            Section("Engine") {
                Toggle("Use 7zz as a fallback when libarchive cannot", isOn: $model.sevenZipFallbackEnabled)
                LabeledContent("libarchive", value: model.libarchiveVersion)
                if let path = model.sevenZipPath {
                    LabeledContent("7zz", value: model.sevenZipVersion ?? "available")
                    Text(path)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } else {
                    Text("7zz is not installed. Run ./fetch-tools.sh in the project or install sevenzip with Homebrew.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("Reset to defaults") { model.resetToDefaults() }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .padding(.bottom, 8)
    }

    private func statusRow(title: String, enabled: Bool) -> some View {
        HStack {
            Image(systemName: enabled ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(enabled ? Color.green : Color.orange)
            Text(title)
            Spacer()
            Text(enabled ? "Enabled" : "Disabled")
                .foregroundStyle(.secondary)
        }
    }

    private func openExtensionsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences") {
            NSWorkspace.shared.open(url)
        }
    }
}
