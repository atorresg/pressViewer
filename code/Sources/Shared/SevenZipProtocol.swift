import Foundation

/// XPC contract between the Quick Look extensions and the 7zz runner.
/// The service lives inside the host app (`Contents/XPCServices/SevenZipXPC.xpc`).
@objc protocol SevenZipServiceProtocol {
    func list(path: String, password: String?, maxEntries: Int, reply: @escaping (NSData?, NSError?) -> Void)
    func read(path: String, entry: String, password: String?, maxBytes: Int, reply: @escaping (NSData?, NSError?) -> Void)
    func status(reply: @escaping (NSData?, NSError?) -> Void)
    func extract(
        path: String,
        entry: String,
        password: String?,
        destination: String,
        reply: @escaping (NSData?, NSError?) -> Void
    )
    /// Opens `pressviewer://settings` in the host app. The extensions are sandboxed and cannot
    /// launch anything, this service is not sandboxed, so it opens the URL on their behalf.
    func openSettings(reply: @escaping (Bool) -> Void)
}

struct ExtractPayload: Codable {
    var ok: Bool
    var created: [String]
    var message: String?
    /// The entry could not be read because the archive is locked.
    var requiresPassword: Bool
}

struct SevenZipListPayload: Codable {
    var listing: ArchiveListing?
    var errorCode: String?
    var message: String?
}

struct SevenZipStatusPayload: Codable {
    var available: Bool
    var path: String?
    var version: String?
}

enum SevenZipErrorCode: String {
    case passwordRequired
    case wrongPassword
    case cannotOpen
    case engineUnavailable
    case notAnArchive
}

/// Client used from the preview and thumbnail extensions.
final class SevenZipClient: @unchecked Sendable {
    static let shared = SevenZipClient()
    static let serviceName = "com.alex.pressViewer.SevenZipXPC"

    private let logger = PVLog.logger("SevenZipClient")
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    private init() {}

    private func makeConnection() -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        if let connection { return connection }
        let newConnection = NSXPCConnection(serviceName: Self.serviceName)
        newConnection.remoteObjectInterface = NSXPCInterface(with: SevenZipServiceProtocol.self)
        newConnection.resume()
        connection = newConnection
        return newConnection
    }

    /// Asks the unsandboxed XPC service to open the settings window of the host app.
    func openSettings(timeout: TimeInterval = 10) async -> Bool {
        await withCheckedContinuation { continuation in
            let state = CallbackState()
            let proxy = makeConnection().remoteObjectProxyWithErrorHandler { error in
                self.logger.error("XPC openSettings unavailable: \(error.localizedDescription, privacy: .public)")
                state.finish { continuation.resume(returning: false) }
            } as? SevenZipServiceProtocol

            guard let proxy else {
                self.logger.error("XPC openSettings: could not create the proxy")
                state.finish { continuation.resume(returning: false) }
                return
            }

            proxy.openSettings { opened in
                state.finish { continuation.resume(returning: opened) }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.finish {
                    self.logger.error("XPC openSettings timed out (\(Int(timeout))s)")
                    continuation.resume(returning: false)
                }
            }
        }
    }

    func list(
        path: String,
        password: String?,
        maxEntries: Int,
        timeout: TimeInterval = 10
    ) async -> Result<ArchiveListing, Error> {
        await withCheckedContinuation { continuation in
            let state = CallbackState()
            let proxy = makeConnection().remoteObjectProxyWithErrorHandler { error in
                self.logger.error("XPC 7zz unavailable: \(error.localizedDescription, privacy: .public)")
                state.finish { continuation.resume(returning: .failure(ArchiveError.engineUnavailable("7zz"))) }
            } as? SevenZipServiceProtocol

            guard let proxy else {
                self.logger.error("XPC 7zz: could not create the proxy")
                state.finish { continuation.resume(returning: .failure(ArchiveError.engineUnavailable("7zz"))) }
                return
            }

            proxy.list(path: path, password: password, maxEntries: maxEntries) { data, error in
                state.finish {
                    guard error == nil, let data = data as Data? else {
                        continuation.resume(returning: .failure(ArchiveError.engineUnavailable("7zz")))
                        return
                    }
                    guard let payload = try? JSONDecoder().decode(SevenZipListPayload.self, from: data) else {
                        continuation.resume(returning: .failure(ArchiveError.cannotOpen("invalid response from 7zz")))
                        return
                    }
                    if let listing = payload.listing {
                        self.logger.info("XPC 7zz listed \(listing.entries.count) entries")
                        continuation.resume(returning: .success(listing))
                    } else {
                        self.logger.error("XPC 7zz failed: \(payload.errorCode ?? "?", privacy: .public) \(payload.message ?? "", privacy: .public)")
                        continuation.resume(returning: .failure(Self.error(from: payload)))
                    }
                }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.finish {
                    self.logger.error("XPC 7zz timed out (\(Int(timeout))s)")
                    continuation.resume(returning: .failure(ArchiveError.engineUnavailable("7zz")))
                }
            }
        }
    }

    func read(
        path: String,
        entry: String,
        password: String?,
        maxBytes: Int,
        timeout: TimeInterval = 10
    ) async -> Result<Data, Error> {
        await withCheckedContinuation { continuation in
            let state = CallbackState()
            let proxy = makeConnection().remoteObjectProxyWithErrorHandler { _ in
                state.finish { continuation.resume(returning: .failure(ArchiveError.engineUnavailable("7zz"))) }
            } as? SevenZipServiceProtocol

            guard let proxy else {
                state.finish { continuation.resume(returning: .failure(ArchiveError.engineUnavailable("7zz"))) }
                return
            }

            proxy.read(path: path, entry: entry, password: password, maxBytes: maxBytes) { data, error in
                state.finish {
                    guard error == nil, let data = data as Data?, !data.isEmpty else {
                        continuation.resume(returning: .failure(ArchiveError.cannotOpen("could not read the entry")))
                        return
                    }
                    continuation.resume(returning: .success(data))
                }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.finish { continuation.resume(returning: .failure(ArchiveError.engineUnavailable("7zz"))) }
            }
        }
    }

    /// Extracts one entry next to the archive. Runs in the XPC service, which is not sandboxed.
    func extract(
        path: String,
        entry: String,
        password: String?,
        destination: String,
        timeout: TimeInterval = 120
    ) async -> Result<ExtractPayload, Error> {
        await withCheckedContinuation { continuation in
            let state = CallbackState()
            let proxy = makeConnection().remoteObjectProxyWithErrorHandler { error in
                self.logger.error("XPC extract unavailable: \(error.localizedDescription, privacy: .public)")
                state.finish { continuation.resume(returning: .failure(ArchiveError.engineUnavailable("7zz"))) }
            } as? SevenZipServiceProtocol

            guard let proxy else {
                state.finish { continuation.resume(returning: .failure(ArchiveError.engineUnavailable("7zz"))) }
                return
            }

            proxy.extract(path: path, entry: entry, password: password, destination: destination) { data, error in
                state.finish {
                    guard error == nil, let data = data as Data?,
                          let payload = try? JSONDecoder().decode(ExtractPayload.self, from: data)
                    else {
                        continuation.resume(returning: .failure(ArchiveError.cannotOpen("could not extract")))
                        return
                    }
                    continuation.resume(returning: .success(payload))
                }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.finish { continuation.resume(returning: .failure(ArchiveError.engineUnavailable("7zz"))) }
            }
        }
    }

    func status(timeout: TimeInterval = 3) async -> SevenZipStatusPayload? {
        await withCheckedContinuation { continuation in
            let state = CallbackState()
            let proxy = makeConnection().remoteObjectProxyWithErrorHandler { _ in
                state.finish { continuation.resume(returning: nil) }
            } as? SevenZipServiceProtocol

            guard let proxy else {
                state.finish { continuation.resume(returning: nil) }
                return
            }

            proxy.status { data, _ in
                state.finish {
                    guard let data = data as Data?,
                          let payload = try? JSONDecoder().decode(SevenZipStatusPayload.self, from: data)
                    else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: payload)
                }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.finish { continuation.resume(returning: nil) }
            }
        }
    }

    private static func error(from payload: SevenZipListPayload) -> Error {
        switch payload.errorCode.flatMap(SevenZipErrorCode.init(rawValue:)) {
        case .passwordRequired:  return ArchiveError.passwordRequired
        case .wrongPassword:     return ArchiveError.wrongPassword
        case .notAnArchive:      return ArchiveError.notAnArchive
        case .engineUnavailable: return ArchiveError.engineUnavailable("7zz")
        case .cannotOpen, .none: return ArchiveError.cannotOpen(payload.message ?? "unknown error")
        }
    }
}

private final class CallbackState: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func finish(_ block: () -> Void) {
        lock.lock()
        let alreadyCompleted = completed
        completed = true
        lock.unlock()
        guard !alreadyCompleted else { return }
        block()
    }
}
