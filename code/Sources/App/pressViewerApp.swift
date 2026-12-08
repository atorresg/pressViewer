import SwiftUI

@main
struct PressViewerApp: App {
    @StateObject private var model = SettingsModel()

    var body: some Scene {
        WindowGroup("pressViewer") {
            SettingsView(model: model)
        }
        .windowResizability(.contentSize)
    }
}
