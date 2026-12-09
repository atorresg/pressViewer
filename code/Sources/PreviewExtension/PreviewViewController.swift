import AppKit
import QuickLookUI
import WebKit

/// `WKUserContentController` keeps a **strong** reference to its message handlers, so registering
/// the view controller directly creates a cycle (controller -> web view -> configuration ->
/// user content controller -> controller). The controller then never deallocates, its web view
/// never does either, and WebKit leaves one Web Content process alive per previewed file. The
/// proxy holds the controller weakly so closing a preview really tears everything down.
private final class WeakScriptMessageDelegate: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// View-based Quick Look preview: hosts the HTML in a WKWebView so the preview can ask for a
/// password and re-render without closing the window.
final class PreviewViewController: NSViewController, QLPreviewingController, WKScriptMessageHandler, WKNavigationDelegate {
    private let logger = PVLog.logger("Preview")
    /// Re-read on every file: Quick Look keeps this process alive between previews.
    private var settings = SharedSettings.Snapshot.capture()
    private lazy var palette = ThemePalette.palette(for: settings.theme, systemIsDark: SystemAppearance.isDark())

    private var webView: WKWebView!
    /// Weak bridge to the script message handler; see `WeakScriptMessageDelegate`.
    private var messageProxy: WeakScriptMessageDelegate?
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
    /// Current view of the open preview; every file starts with the configured default view.
    private var viewMode: PreviewHTMLBuilder.ViewMode = .list
    /// Folder currently open in the grid view ("" is the root of the archive).
    private var gridPath = ""
    /// Order chosen with the column headers. Kept for the whole Quick Look session, so the next
    /// file opens with the same order the user picked.
    private var sort = ArchiveSort.default
    /// Thumbnails already generated, as data URIs, with a FIFO of keys to bound the cache.
    private var thumbnailCache: [String: String] = [:]
    private var thumbnailOrder: [String] = []
    private let thumbnailCacheLimit = 300
    /// True once the current page finished loading; injections wait for it.
    private var pageReady = false
    /// Scripts that arrived before the page was ready.
    private var queuedScripts: [String] = []

    override func loadView() {
        view = makeWebView()
        logger.info("loadView: web view ready")
    }

    /// Builds a web view registered for the `pv` script channel.
    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let proxy = WeakScriptMessageDelegate(target: self)
        configuration.userContentController.add(proxy, name: "pv")
        messageProxy = proxy

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 820, height: 660), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        return webView
    }

    /// Quick Look keeps this extension process alive after the window closes, so let go of what
    /// the closed preview no longer needs.
    override func viewWillDisappear() {
        super.viewWillDisappear()
        thumbnailCache.removeAll()
        thumbnailOrder.removeAll()
        queuedScripts.removeAll()
    }

    deinit {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "pv")
    }

    override var preferredContentSize: NSSize {
        get { NSSize(width: 820, height: 660) }
        set { }
    }

    func preparePreviewOfFile(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        // Quick Look may reuse this controller for another file, so start from a clean state.
        // The web view is kept: a new document replaces the previous one in the same Web Content
        // process, so reusing a controller never adds a process.
        fileURL = url
        currentListing = nil
        // Pick up settings changed since the previous file, then start from the configured view:
        // every file opens with it, never with the view of the file previewed before.
        settings = SharedSettings.Snapshot.capture(refresh: true)
        palette = ThemePalette.palette(for: settings.theme, systemIsDark: SystemAppearance.isDark())
        viewMode = PreviewHTMLBuilder.ViewMode(rawValue: settings.defaultView) ?? .list
        let openedView = viewMode.rawValue
        let configuredView = settings.defaultView
        logger.info("Opens in \(openedView, privacy: .public) view (default \(configuredView, privacy: .public))")
        gridPath = ""
        currentPassword = nil
        currentEngine = .libarchive
        lockedArchive = false
        pendingPeekPath = nil
        pendingOpenPaths = []
        pendingExtractPath = nil
        thumbnailCache.removeAll()
        thumbnailOrder.removeAll()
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
            // Nothing is preloaded: peek payloads are read when an entry is actually opened, which
            // keeps the page and this process small on archives full of photos.
            let result = await ArchiveReader.list(
                url: url,
                settings: settings,
                password: password,
                loadPeek: false,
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
            gridPath: gridPath,
            sort: sort
        )
        if listing.unlocked {
            pendingPeekPath = nil
            pendingOpenPaths = []
        }
        load(rendered.html)
        // The payloads are already in the page; do not keep a second copy here.
        currentListing?.peek.removeAll(keepingCapacity: false)
    }

    /// Generates the thumbnails the page asked for (the visible cells), in a single pass, and
    /// injects them. Entries already in the cache are answered without touching the archive.
    private func loadThumbnails(paths: [String]) async {
        guard let url = fileURL, !paths.isEmpty else { return }

        var map: [String: String] = [:]
        var missing: [String] = []
        for path in paths {
            if let cached = thumbnailCache[path] {
                map[path] = cached
            } else {
                missing.append(path)
            }
        }

        if !missing.isEmpty {
            let thumbnails = ThumbnailCollector.collect(
                url: url,
                paths: missing,
                password: currentPassword,
                maxCount: missing.count
            )
            for (path, data) in thumbnails {
                let uri = "data:image/jpeg;base64,\(data.base64EncodedString())"
                map[path] = uri
                thumbnailCache[path] = uri
                thumbnailOrder.append(path)
            }
        }

        // Bound the cache: drop the oldest thumbnails first.
        while thumbnailOrder.count > thumbnailCacheLimit {
            let key = thumbnailOrder.removeFirst()
            thumbnailCache[key] = nil
        }

        guard !map.isEmpty,
              let json = try? JSONSerialization.data(withJSONObject: map, options: []),
              let jsonString = String(data: json, encoding: .utf8)
        else { return }

        logger.info("Grid: \(map.count) thumbnails (cache \(self.thumbnailCache.count))")
        evaluate("window.__pvSetThumbnails && window.__pvSetThumbnails(\(jsonString))")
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

    /// Opens the settings window of the host app.
    ///
    /// The extension is sandboxed, so neither `NSWorkspace.open` ("The file couldn't be opened")
    /// nor `NSExtensionContext.open` (Quick Look answers `false`) can launch the app. The bundled
    /// XPC service is not sandboxed, so it opens `pressviewer://settings` on our behalf.
    private func openSettings() {
        Task { @MainActor [weak self] in
            let opened = await SevenZipClient.shared.openSettings()
            self?.logger.info("Settings: opened pressviewer://settings through the XPC service: \(opened)")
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

        if body["action"] as? String == "sort",
           let column = body["column"] as? String,
           let parsed = ArchiveSortColumn(rawValue: column) {
            // Same column: flip the direction. New column: start ascending.
            sort = sort.column == parsed
                ? ArchiveSort(column: parsed, ascending: !sort.ascending)
                : ArchiveSort(column: parsed, ascending: true)
            if let open = body["open"] as? [String] { pendingOpenPaths = open }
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

        if body["action"] as? String == "thumbs", let paths = body["paths"] as? [String], !paths.isEmpty {
            Task { @MainActor [weak self] in
                await self?.loadThumbnails(paths: paths)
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
        if body["action"] as? String == "settings" {
            openSettings()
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
