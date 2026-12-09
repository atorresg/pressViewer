import SwiftUI
import AppKit

/// The settings window is the whole app: closing it quits, so it does not linger in memory.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// `pressviewer://settings` is what the gear button of the Quick Look preview opens (the
    /// sandboxed extension cannot launch anything, so its XPC service opens the URL for it).
    /// The app shows its window when it receives it.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: { $0.scheme == "pressviewer" }) else { return }
        NSApp.activate()
        // When the URL is what launched the app the window may not exist yet.
        DispatchQueue.main.async {
            NSApp.windows.first { $0.isVisible }?.makeKeyAndOrderFront(nil)
        }
    }
}

@main
struct PressViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = SettingsModel()

    var body: some Scene {
        WindowGroup("pressViewer") {
            SettingsView(model: model)
        }
        .windowResizability(.contentSize)
    }
}
