import AppKit
import QuickLookUI
import WebKit

/// View-based Quick Look preview: hosts the HTML in a WKWebView so the preview can ask for a
/// password and re-render without closing the window.
final class PreviewViewController: NSViewController, QLPreviewingController, WKScriptMessageHandler, WKNavigationDelegate {
    private let logger = PVLog.logger("Preview")
    private let settings = SharedSettings.Snapshot.capture()
    private lazy var palette = ThemePalette.palette(for: settings.theme, systemIsDark: SystemAppearance.isDark())

    private var webView: WKWebView!
    private var fileURL: URL?
    /// Set once the user dismisses the password dialog, so we do not nag again.
    private var passwordDialogDismissed = false
    /// Entry the user clicked while the archive was still locked; reopened after unlocking.
    private var pendingPeekPath: String?
    /// Folders that were expanded before unlocking, so the tree does not collapse.
    private var pendingOpenPaths: [String] = []
    /// Engine and password of the current listing, needed to read further entries on demand.
    private var currentEngine: ArchiveEngineKind = .libarchive
    private var currentPassword: String?
    /// The listing still has encrypted entries and no password has been entered yet.
    private var lockedArchive = false
    /// Entry the user asked to extract while the archive was still locked.
    private var pendingExtractPath: String?
    /// Last listing, so switching the view does not read the archive again.
    private var currentListing: ArchiveListing?
    private var viewMode: PreviewHTMLBuilder.ViewMode = .list
    /// Folder currently open in the grid view ("" is the root of the archive).
    private var gridPath = ""
    /// Thumbnail requests already in flight.
    private var pendingThumbs: Set<String> = []
    /// True once the current page finished loading; injections wait for it.
    private var pageReady = false
    /// Scripts that arrived before the page was ready.
    private var queuedScripts: [String] = []

    override func loadView() {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(self, name: "pv")
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 820, height: 660), configuration: configuration)
        webView.navigationDelegate = self
        view = webView
        logger.info("loadView: web view ready")
    }

    override var preferredContentSize: NSSize {
        get { NSSize(width: 820, height: 660) }
        set { }
    }

    func preparePreviewOfFile(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        // Quick Look may reuse this controller for another file, so start from a clean state.
        fileURL = url
        currentListing = nil
        viewMode = .list
        gridPath = ""
        currentPassword = nil
        currentEngine = .libarchive
        lockedArchive = false
        pendingPeekPath = nil
        pendingOpenPaths = []
        pendingExtractPath = nil
        pendingThumbs.removeAll()
        passwordDialogDismissed = false
        render(password: nil, completionHandler: completionHandler)
    }

    // MARK: - Rendering

    private func render(
        password: String?,
        namesOnly: Bool = false,
        notice: String? = nil,
        completionHandler: ((Error?) -> Void)? = nil
    ) {
        guard let url = fileURL else {
            completionHandler?(nil)
            return
        }

        // Capture everything the async block needs so it does not depend on `self` implicitly.
        let settings = self.settings
        let palette = self.palette
        let logger = self.logger

        Task { @MainActor [weak self] in
            let result = await ArchiveReader.list(
                url: url,
                settings: settings,
                password: password,
                ensurePeekPath: password != nil ? self?.pendingPeekPath : nil
            )

            switch result {
            case .success(let listing):
                // Locked archives are listed as they are; unlocking is always an explicit click.
                self?.currentEngine = listing.engine
                self?.currentPassword = listing.unlocked ? password : nil
                self?.lockedArchive = listing.hasEncryptedEntries && !listing.unlocked
                if listing.unlocked, let pending = self?.pendingExtractPath {
                    self?.pendingExtractPath = nil
                    Task { @MainActor [weak self] in
                        await self?.extractEntry(path: pending)
                    }
                }

                self?.currentListing = listing
                logger.info("Preview \(url.lastPathComponent, privacy: .public): \(listing.entries.count) entries via \(listing.engine.rawValue, privacy: .public) unlocked=\(listing.unlocked)")
                self?.renderCurrent(notice: notice)

            case .failure(let error):
                if let archiveError = error as? ArchiveError {
                    switch archiveError {
                    case .passwordRequired:
                        self?.load(PreviewHTMLBuilder.buildPasswordPrompt(
                            url: url,
                            settings: settings,
                            palette: palette,
                            message: nil
                        ))
                    case .wrongPassword:
                        // Show the locked listing again with an error, or the prompt when even the
                        // names are hidden (encrypted headers).
                        let locked = await ArchiveReader.list(url: url, settings: settings, password: nil)
                        if case .success(let listing) = locked {
                            self?.currentListing = listing
                            self?.renderCurrent(notice: "Wrong password. Try again.")
                        } else {
                            self?.load(PreviewHTMLBuilder.buildPasswordPrompt(
                                url: url,
                                settings: settings,
                                palette: palette,
                                message: "Wrong password. Try again."
                            ))
                        }
                    default:
                        self?.load(PreviewErrorPage.build(url: url, error: error, settings: settings, palette: palette))
                    }
                } else {
                    self?.load(PreviewErrorPage.build(url: url, error: error, settings: settings, palette: palette))
                }
                logger.error("Preview failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }

            completionHandler?(nil)
        }
    }

    /// Shows the dialog on the next run loop turn, so the preview is already reported as ready and
    /// Quick Look does not keep its spinner while the dialog is open.
    private func schedulePasswordDialog(message: String?) {
        DispatchQueue.main.async { [weak self] in
            self?.presentPasswordDialog(message: message)
        }
    }

    /// Quick Look previews never receive keystrokes (Finder claims them for type-select), so the
    /// password is typed in a regular AppKit dialog owned by this process.
    private func presentPasswordDialog(message: String?) {
        guard !passwordDialogDismissed else { return }

        let alert = NSAlert()
        alert.messageText = "This archive is encrypted"
        alert.informativeText = message ?? "Enter the password to list its contents."
        alert.addButton(withTitle: "Unlock")
        alert.addButton(withTitle: "Cancel")

        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Password"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else {
            // Cancelling drops whatever the user wanted to do with the password.
            passwordDialogDismissed = true
            pendingPeekPath = nil
            pendingExtractPath = nil
            pendingOpenPaths = []
            return
        }
        render(password: field.stringValue)
    }

    /// Reads a single entry when the user clicks it and injects the payload into the open page,
    /// so large archives do not need every entry inlined up front.
    /// Rebuilds the page from the listing we already have, keeping the chosen view.
    private func renderCurrent(notice: String? = nil) {
        guard let listing = currentListing, let url = fileURL else { return }

        let rendered = PreviewHTMLBuilder.build(
            listing: listing,
            url: url,
            settings: settings,
            palette: palette,
            notice: notice,
            autoPeekPath: listing.unlocked ? pendingPeekPath : nil,
            restoreOpenPaths: viewMode == .list ? pendingOpenPaths : [],
            viewMode: viewMode,
            gridPath: gridPath
        )
        if listing.unlocked {
            pendingPeekPath = nil
            pendingOpenPaths = []
        }
        load(rendered.html)

        if viewMode == .grid {
            Task { @MainActor [weak self] in
                await self?.collectThumbnails()
            }
        }
    }

    /// Generates the thumbnails for the grid in a single pass over the archive.
    private func collectThumbnails() async {
        guard viewMode == .grid, let listing = currentListing, let url = fileURL else { return }
        guard listing.engine == .libarchive else { return }  // 7zz: la página las pide una a una

        // Only the images of the folder that is currently open.
        let paths = listing.visibleEntries
            .filter { entry in
                guard !entry.isDirectory, ArchiveFormat.imageMimeType(for: entry.fileExtension) != nil else { return false }
                return (entry.path as NSString).deletingLastPathComponent == gridPath
            }
            .map(\.path)
        guard !paths.isEmpty else { return }

        let thumbnails = ThumbnailCollector.collect(url: url, paths: paths, password: currentPassword)
        guard !thumbnails.isEmpty else { return }

        var map: [String: String] = [:]
        for (path, data) in thumbnails {
            map[path] = "data:image/jpeg;base64,\(data.base64EncodedString())"
        }
        guard let json = try? JSONSerialization.data(withJSONObject: map, options: []),
              let jsonString = String(data: json, encoding: .utf8)
        else { return }

        logger.info("Grid: \(thumbnails.count) thumbnails for \(url.lastPathComponent, privacy: .public)")
        evaluate("window.__pvSetThumbnails && window.__pvSetThumbnails(\(jsonString))")
    }

    /// Lazy thumbnail for listings that cannot be read in one pass.
    private func loadThumbnail(path: String) async {
        guard let url = fileURL else { return }

        let data: Data?
        if currentEngine == .sevenZip {
            if case .success(let bytes) = await SevenZipClient.shared.read(
                path: url.path,
                entry: path,
                password: currentPassword,
                maxBytes: ThumbnailCollector.maxEntryBytes
            ) {
                data = bytes
            } else {
                data = nil
            }
        } else {
            data = try? LibArchiveEngine().read(
                url: url,
                entryPath: path,
                maxBytes: ThumbnailCollector.maxEntryBytes,
                password: currentPassword
            )
        }

        guard let data, let thumbnail = ThumbnailCollector.thumbnail(from: data) else { return }
        let uri = "data:image/jpeg;base64,\(thumbnail.base64EncodedString())"
        evaluate("window.__pvSetThumbnail && window.__pvSetThumbnail(\(Self.jsonString(path)), \(Self.jsonString(uri)))")
    }

    private func loadPeek(path: String) async {
        guard let url = fileURL else { return }
        let maxBytes = PeekBuilder.maxBytes(for: path)

        let data: Data?
        switch currentEngine {
        case .libarchive:
            data = try? LibArchiveEngine().read(url: url, entryPath: path, maxBytes: maxBytes, password: currentPassword)
        case .sevenZip:
            if case .success(let bytes) = await SevenZipClient.shared.read(
                path: url.path,
                entry: path,
                password: currentPassword,
                maxBytes: maxBytes
            ) {
                data = bytes
            } else {
                data = nil
            }
        }

        guard let data,
              let payload = PeekBuilder.payload(from: data, path: path, truncated: data.count >= maxBytes)
        else {
            evaluate("window.__pvPeekFailed && window.__pvPeekFailed(\(Self.jsonString(path)))")
            return
        }

        var object: [String: Any] = [
            "path": path,
            "name": (path as NSString).lastPathComponent,
            "kind": payload.kind.rawValue,
            "truncated": payload.truncated
        ]
        if let text = payload.text { object["text"] = text }
        if let base64 = payload.base64 { object["base64"] = base64 }
        if let mimeType = payload.mimeType { object["mime"] = mimeType }

        guard let json = try? JSONSerialization.data(withJSONObject: object, options: []),
              let jsonString = String(data: json, encoding: .utf8)
        else {
            evaluate("window.__pvPeekFailed && window.__pvPeekFailed(\(Self.jsonString(path)))")
            return
        }
        evaluate("window.__pvInjectPeek && window.__pvInjectPeek(\(jsonString))")
    }

    /// Extracts a single entry next to the archive. The XPC service is not sandboxed, so it can
    /// write there; the extension itself cannot.
    private func extractEntry(path: String) async {
        guard let url = fileURL else { return }
        let destination = url.deletingLastPathComponent().path

        let result = await SevenZipClient.shared.extract(
            path: url.path,
            entry: path,
            password: currentPassword,
            destination: destination
        )

        switch result {
        case .success(let payload):
            if payload.ok {
                let created = payload.created.first ?? destination
                evaluate("window.__pvExtracted && window.__pvExtracted(\(Self.jsonString(path)), \(Self.jsonString(created)))")
            } else if payload.requiresPassword {
                pendingExtractPath = path
                passwordDialogDismissed = false
                schedulePasswordDialog(message: "Enter the password to extract this item.")
            } else {
                evaluate("window.__pvExtractFailed && window.__pvExtractFailed(\(Self.jsonString(path)), \(Self.jsonString(payload.message ?? "Could not extract")))")
            }
        case .failure(let error):
            evaluate("window.__pvExtractFailed && window.__pvExtractFailed(\(Self.jsonString(path)), \(Self.jsonString(error.localizedDescription)))")
        }
    }

    private func evaluate(_ script: String) {
        guard pageReady else {
            queuedScripts.append(script)
            return
        }
        webView.evaluateJavaScript(script) { [weak self] _, error in
            if let error {
                self?.logger.error("evaluateJavaScript failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func jsonString(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value], options: [])) ?? Data("[]".utf8)
        let array = String(data: data, encoding: .utf8) ?? "[]"
        return String(array.dropFirst().dropLast())
    }

    private func load(_ html: String) {
        let size = view.frame.size
        logger.info("load: \(html.count) bytes, view \(Int(size.width))x\(Int(size.height))")
        pageReady = false
        queuedScripts.removeAll()
        webView.loadHTMLString(html, baseURL: nil)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if body["action"] as? String == "view",
           let mode = body["mode"] as? String,
           let parsed = PreviewHTMLBuilder.ViewMode(rawValue: mode) {
            viewMode = parsed
            renderCurrent()
            return
        }

        if body["action"] as? String == "grid-enter", let path = body["path"] as? String {
            gridPath = path
            renderCurrent()
            return
        }

        if body["action"] as? String == "grid-path", let path = body["path"] as? String {
            gridPath = path
            renderCurrent()
            return
        }

        if body["action"] as? String == "thumb", let path = body["path"] as? String, !path.isEmpty {
            guard !pendingThumbs.contains(path) else { return }
            pendingThumbs.insert(path)
            Task { @MainActor [weak self] in
                await self?.loadThumbnail(path: path)
                self?.pendingThumbs.remove(path)
            }
            return
        }

        if body["action"] as? String == "extract", let path = body["path"] as? String, !path.isEmpty {
            if lockedArchive, currentPassword == nil {
                // Ask for the password first; the extraction runs as soon as the archive is unlocked.
                pendingExtractPath = path
                passwordDialogDismissed = false
                schedulePasswordDialog(message: "Enter the password to extract this item.")
            } else {
                Task { @MainActor [weak self] in
                    await self?.extractEntry(path: path)
                }
            }
            return
        }
        if body["action"] as? String == "peek", let path = body["path"] as? String, !path.isEmpty {
            Task { @MainActor [weak self] in
                await self?.loadPeek(path: path)
            }
            return
        }
        if body["action"] as? String == "unlock" {
            passwordDialogDismissed = false
            if let path = body["path"] as? String, !path.isEmpty {
                pendingPeekPath = path
            }
            if let open = body["open"] as? [String] {
                pendingOpenPaths = open
            }
            schedulePasswordDialog(message: nil)
            return
        }
        if body["mode"] as? String == "names" { return }
        guard let password = body["password"] as? String else { return }
        render(password: password)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        logger.info("didFinish: \(Int(webView.frame.width))x\(Int(webView.frame.height))")
        pageReady = true
        let queued = queuedScripts
        queuedScripts.removeAll()
        queued.forEach { evaluate($0) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        logger.error("didFail: \(error.localizedDescription, privacy: .public)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        logger.error("didFailProvisional: \(error.localizedDescription, privacy: .public)")
    }
}
