import Foundation
import AppKit

/// Runs `7zz` on behalf of the Quick Look extensions. The service is intentionally not
/// sandboxed: it has to execute the bundled 7zz binary and read the archive the user previewed.
final class SevenZipService: NSObject, NSXPCListenerDelegate, SevenZipServiceProtocol {
    private let logger = PVLog.logger("SevenZipXPC")

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: SevenZipServiceProtocol.self)
        newConnection.exportedObject = self
        newConnection.resume()
        return true
    }

    func list(path: String, password: String?, maxEntries: Int, reply: @escaping (NSData?, NSError?) -> Void) {
        var payload = SevenZipListPayload(listing: nil, errorCode: nil, message: nil)
        do {
            payload.listing = try SevenZipEngine.list(path: path, password: password, maxEntries: maxEntries)
        } catch let error as ArchiveError {
            switch error {
            case .passwordRequired:
                payload.errorCode = SevenZipErrorCode.passwordRequired.rawValue
            case .wrongPassword:
                payload.errorCode = SevenZipErrorCode.wrongPassword.rawValue
            case .engineUnavailable:
                payload.errorCode = SevenZipErrorCode.engineUnavailable.rawValue
            case .notAnArchive, .unsupportedFormat:
                payload.errorCode = SevenZipErrorCode.notAnArchive.rawValue
            case .cannotOpen(let reason):
                payload.errorCode = SevenZipErrorCode.cannotOpen.rawValue
                payload.message = reason
            }
        } catch {
            payload.errorCode = SevenZipErrorCode.cannotOpen.rawValue
            payload.message = error.localizedDescription
        }
        respond(payload, to: reply)
    }

    func read(path: String, entry: String, password: String?, maxBytes: Int, reply: @escaping (NSData?, NSError?) -> Void) {
        do {
            let data = try SevenZipEngine.read(path: path, entry: entry, password: password, maxBytes: maxBytes)
            reply(data as NSData, nil)
        } catch {
            reply(nil, NSError(domain: "com.alex.pressViewer.SevenZipXPC", code: 2, userInfo: [
                NSLocalizedDescriptionKey: error.localizedDescription
            ]))
        }
    }

    func extract(
        path: String,
        entry: String,
        password: String?,
        destination: String,
        reply: @escaping (NSData?, NSError?) -> Void
    ) {
        let url = URL(fileURLWithPath: path)
        let destinationURL = URL(fileURLWithPath: destination)
        var payload = ExtractPayload(ok: false, created: [], message: nil, requiresPassword: false)

        do {
            let created = try LibArchiveEngine().extract(url: url, entry: entry, to: destinationURL, password: password)
            payload = ExtractPayload(ok: true, created: created.map(\.path), message: nil, requiresPassword: false)
        } catch let error as ArchiveError {
            // libarchive cannot open everything (encrypted 7z headers, multi-volume RAR…): try 7zz.
            if case .passwordRequired = error {
                payload = ExtractPayload(ok: false, created: [], message: error.localizedDescription, requiresPassword: true)
            } else {
                payload = fallbackExtract(path: path, entry: entry, password: password, destination: destinationURL, after: error)
            }
        } catch {
            payload = fallbackExtract(path: path, entry: entry, password: password, destination: destinationURL, after: error)
        }
        respond(payload, to: reply)
    }

    /// The extensions cannot open a URL themselves (sandbox), so the settings window of the host
    /// app is opened from here.
    func openSettings(reply: @escaping (Bool) -> Void) {
        guard let url = URL(string: "pressviewer://settings") else {
            reply(false)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(url, configuration: configuration) { [weak self] app, error in
            if let error {
                self?.logger.error("openSettings failed: \(error.localizedDescription, privacy: .public)")
                reply(false)
            } else {
                self?.logger.info("openSettings opened with \(app?.bundleIdentifier ?? "unknown app", privacy: .public)")
                reply(true)
            }
        }
    }

    private func fallbackExtract(
        path: String,
        entry: String,
        password: String?,
        destination: URL,
        after firstError: Error
    ) -> ExtractPayload {
        do {
            let created = try SevenZipEngine.extract(path: path, entry: entry, password: password, destination: destination)
            return ExtractPayload(ok: true, created: created.map(\.path), message: nil, requiresPassword: false)
        } catch let error as ArchiveError {
            switch error {
            case .passwordRequired:
                return ExtractPayload(ok: false, created: [], message: error.localizedDescription, requiresPassword: true)
            case .wrongPassword:
                return ExtractPayload(ok: false, created: [], message: error.localizedDescription, requiresPassword: true)
            default:
                return ExtractPayload(
                    ok: false,
                    created: [],
                    message: firstError.localizedDescription,
                    requiresPassword: false
                )
            }
        } catch {
            return ExtractPayload(ok: false, created: [], message: firstError.localizedDescription, requiresPassword: false)
        }
    }

    func status(reply: @escaping (NSData?, NSError?) -> Void) {
        let executable = SevenZipEngine.locateExecutable()
        var version: String?
        if let executable, let result = try? SevenZipEngine.run(executable, args: ["i"], timeout: 5) {
            version = result.stdout
                .components(separatedBy: "\n")
                .first { $0.contains("7-Zip") }?
                .trimmingCharacters(in: .whitespaces)
        }
        let payload = SevenZipStatusPayload(available: executable != nil, path: executable?.path, version: version)
        respond(payload, to: reply)
    }

    private func respond<T: Encodable>(_ payload: T, to reply: (NSData?, NSError?) -> Void) {
        guard let data = try? JSONEncoder().encode(payload) else {
            reply(nil, NSError(domain: "com.alex.pressViewer.SevenZipXPC", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Could not serialize the response"
            ]))
            return
        }
        reply(data as NSData, nil)
    }
}
