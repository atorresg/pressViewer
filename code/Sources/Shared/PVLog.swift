import Foundation
import OSLog

enum PVLog {
    static let subsystem = "com.alex.pressViewer"

    static func logger(_ category: String) -> Logger {
        Logger(subsystem: subsystem, category: category)
    }
}
