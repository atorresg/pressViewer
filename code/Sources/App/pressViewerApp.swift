import SwiftUI
import AppKit

/// The settings window is the whole app: closing it quits, so it does not linger in memory.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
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
