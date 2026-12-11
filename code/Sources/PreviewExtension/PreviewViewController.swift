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

/// What a preview leaves behind when it is replaced, so the next one does not start from an empty
/// window.
///
/// Quick Look builds a **new view controller for every file**, so its web view is empty until the
/// archive has been read, and the pixels of the previous preview vanish for that time (the flash
/// when moving from one file to another). The controller that is being replaced leaves a snapshot
/// of its web view — and its HTML as a fallback — and the next one shows it until its own document
/// paints.
private enum PreviewHandoff {
    struct Entry {
        let size: CGSize
        var image: NSImage?
        var html: String?
    }

    /// Entries by view size: the Quick Look window and the preview pane of Finder have different
    /// sizes, and each one has to get the pixels of its own predecessor.
    private static var entries: [String: Entry] = [:]
    private static var order: [String] = []
    /// True once any preview of this process showed a document.
    static var hasPrevious = false
    /// The preview that last showed a document, while it is still alive. A controller that finds
    /// another one alive is replacing it (a file switch), not opening the first preview.
    static weak var lastController: PreviewViewController?

    private static func key(_ size: CGSize) -> String {
        "\(Int(size.width))x\(Int(size.height))"
    }

    /// Registers what a preview leaves for the one that replaces it.
    static func offer(size: CGSize, html: String? = nil, image: NSImage? = nil) {
        let key = key(size)
        var entry = entries[key] ?? Entry(size: size, image: nil, html: nil)
        if let image { entry.image = image }
        if let html { entry.html = html }
        entries[key] = entry
        order.removeAll { $0 == key }
        order.append(key)
        if order.count > 3 { entries.removeValue(forKey: order.removeFirst()) }
    }

    /// The entry of the view that is closest to `size`.
    static func pick(for size: CGSize) -> Entry? {
        if let exact = entries[key(size)] { return exact }
        return entries.values.min { lhs, rhs in
            abs(lhs.size.width - size.width) + abs(lhs.size.height - size.height)
                < abs(rhs.size.width - size.width) + abs(rhs.size.height - size.height)
        }
    }
}

/// View-based Quick Look preview: hosts the HTML in a WKWebView so the preview can ask for a
/// password and re-render without closing the window.
final class PreviewViewController: NSViewController, QLPreviewingController, WKScriptMessageHandler, WKNavigationDelegate {
    /// What the page being loaded is for. Only `.content` is the preview of the current file.
    private enum PageRole: CustomStringConvertible {
        case shell
        case handoff
        case content

        var description: String {
            switch self {
            case .shell: return "shell"
            case .handoff: return "handoff"
            case .content: return "content"
            }
        }
    }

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
    /// Folders that were expanded before unlocking, so the tree does not collapse.
    private var pendingOpenPaths: [String] = []
    /// Password of the current listing, needed to extract entries on demand.
    private var currentPassword: String?
    /// The listing still has encrypted entries and no password has been entered yet.
    private var lockedArchive = false
    /// Entry the user asked to extract while the archive was still locked.
    private var pendingExtractPath: String?
    /// Last listing, so a re-render does not read the archive again.
    private var currentListing: ArchiveListing?
    /// Order chosen with the column headers. Kept for the whole Quick Look session, so the next
    /// file opens with the same order the user picked.
    private var sort = ArchiveSort.default
    /// True once the current page finished loading; injections wait for it.
    private var pageReady = false
    /// Identifies the file being rendered, so a listing that finishes after another file was asked
    /// for does not replace the page of the new one.
    private var renderToken = UUID()
    /// When the current page started loading, to log how long WebKit took to show it.
    private var loadStartedAt = Date()
    /// Scripts that arrived before the page was ready.
    private var queuedScripts: [String] = []
    /// True once a real page (not the loading shell) is on screen. While it is true the previous
    /// document stays visible until the next one is ready, so moving from one file to another does
    /// not flash the shell in between.
    private var hasDocument = false
    /// Role of the page that is loading or loaded.
    private var currentRole: PageRole = .shell
    /// True once the document of the current file painted; a late snapshot must not cover it.
    private var contentPainted = false
    /// HTML of the last document, left to the preview that replaces this one.
    private var lastHTML: String?
    /// Snapshot of the previous preview, kept on top of the web view until this one paints.
    private var handoffView: NSImageView?
    /// True once a page was asked for, so the handoff does not load a second one.
    private var pageRequested = false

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
        webView.wantsLayer = true
        self.webView = webView
        applyPageBackground()
        return webView
    }

    /// Paints the web view with the background of the theme. A navigation replaces the document
    /// before the new one paints, and without this the gap shows white for a frame.
    private func applyPageBackground() {
        guard let webView else { return }
        let color = NSColor(pvHex: palette.background) ?? .windowBackgroundColor
        webView.underPageBackgroundColor = color
        webView.layer?.backgroundColor = color.cgColor
    }

    /// Quick Look keeps this extension process alive after the window closes, so let go of what
    /// the closed preview no longer needs.
    override func viewWillDisappear() {
        super.viewWillDisappear()
        queuedScripts.removeAll()
        // The next preview opens a window of its own: nothing is on screen to keep, so it starts
        // with the loading shell again.
        hasDocument = false
        // Hand the pixels over to the preview that replaces this one.
        let size = view.bounds.size
        PreviewHandoff.offer(size: size, html: lastHTML)
        webView?.takeSnapshot(with: nil) { image, _ in
            PreviewHandoff.offer(size: size, image: image)
        }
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
        renderToken = UUID()
        pageRequested = false
        // Pick up settings changed since the previous file.
        settings = SharedSettings.Snapshot.capture(refresh: true)
        palette = ThemePalette.palette(for: settings.theme, systemIsDark: SystemAppearance.isDark())
        currentPassword = nil
        lockedArchive = false
        pendingOpenPaths = []
        pendingExtractPath = nil
        passwordDialogDismissed = false

        applyPageBackground()

        // Report the preview as ready right away and keep something on screen while the archive is
        // read: the pixels of the preview being replaced when there are any, the loading shell when
        // this is the first file of the session.
        if !hasDocument {
            let replacing = PreviewHandoff.hasPrevious
                && PreviewHandoff.lastController != nil
                && PreviewHandoff.lastController !== self
            if replacing {
                // Show the pixels of the preview being replaced right away, and refresh them with
                // the snapshot that is taken when it actually disappears.
                let entry = PreviewHandoff.pick(for: view.bounds.size)
                if let image = entry?.image, fits(image) {
                    showHandoff(image)
                } else if let html = entry?.html {
                    load(html, role: .handoff)
                }
                waitForHandoff()
            } else {
                load(PreviewHTMLBuilder.buildLoadingShell(url: url, settings: settings, palette: palette), role: .shell)
            }
        }
        completionHandler(nil)
        render(password: nil)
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
        let token = renderToken

        Task { @MainActor [weak self] in
            // Only the headers are read: entry payloads are never loaded into the page, which keeps
            // the page and this process small on archives full of photos.
            let result = await ArchiveReader.list(url: url, settings: settings, password: password)

            // Another file (or another password) was asked for while this archive was being read.
            guard self?.renderToken == token else { return }

            switch result {
            case .success(let listing):
                // Locked archives are listed as they are; unlocking is always an explicit click.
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
                        ), role: .content)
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
                            ), role: .content)
                        }
                    default:
                        self?.load(PreviewErrorPage.build(url: url, error: error, settings: settings, palette: palette), role: .content)
                    }
                } else {
                    self?.load(PreviewErrorPage.build(url: url, error: error, settings: settings, palette: palette), role: .content)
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
            pendingExtractPath = nil
            pendingOpenPaths = []
            return
        }
        render(password: field.stringValue)
    }

    /// Rebuilds the page from the listing we already have.
    private func renderCurrent(notice: String? = nil) {
        guard let listing = currentListing, let url = fileURL else { return }

        let started = Date()
        let rendered = PreviewHTMLBuilder.build(
            listing: listing,
            url: url,
            settings: settings,
            palette: palette,
            notice: notice,
            restoreOpenPaths: pendingOpenPaths,
            sort: sort
        )
        if listing.unlocked {
            pendingOpenPaths = []
        }
        logger.info("build: \(rendered.renderedRows) rows, \(rendered.html.count) bytes in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        load(rendered.html, role: .content)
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

    private func load(_ html: String, role: PageRole) {
        let size = view.frame.size
        logger.info("load: \(html.count) bytes, view \(Int(size.width))x\(Int(size.height)) (\(role.description, privacy: .public))")
        currentRole = role
        contentPainted = false
        pageRequested = true
        if role != .shell { hasDocument = true }
        if role == .content {
            lastHTML = html
            PreviewHandoff.hasPrevious = true
            PreviewHandoff.lastController = self
            PreviewHandoff.offer(size: view.bounds.size, html: html)
        }
        pageReady = false
        queuedScripts.removeAll()
        loadStartedAt = Date()
        webView.loadHTMLString(html, baseURL: nil)
    }

    /// True when the snapshot can be shown as it is: it was taken at the size of this view.
    private func fits(_ image: NSImage) -> Bool {
        abs(image.size.width - view.bounds.width) <= 2 && abs(image.size.height - view.bounds.height) <= 2
    }

    /// Shows the snapshot of the preview this one replaces, on top of the web view.
    private func showHandoff(_ image: NSImage) {
        guard handoffView == nil else { return }
        let imageView = NSImageView(frame: view.bounds)
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.autoresizingMask = [.width, .height]
        view.addSubview(imageView)
        handoffView = imageView
        logger.info("handoff: showing the snapshot of the previous preview \(Int(image.size.width))x\(Int(image.size.height))")
    }

    private func hideHandoff() {
        handoffView?.removeFromSuperview()
        handoffView = nil
    }

    /// Waits for the pixels of the preview this one replaces. The snapshot is taken when the old
    /// controller disappears, which happens a few milliseconds after this controller is asked for a
    /// preview, and `takeSnapshot` answers asynchronously on top of that.
    private func waitForHandoff(remaining: Int = 12) {
        guard !contentPainted else { return }

        if let entry = PreviewHandoff.pick(for: view.bounds.size),
           let image = entry.image, fits(image) {
            if let handoffView {
                handoffView.image = image
            } else {
                showHandoff(image)
            }
            return
        }

        guard remaining > 0 else {
            // Nothing to show yet: the page of the previous file reflows at this size, and the
            // shell is the last resort.
            if handoffView == nil, !pageRequested {
                if let html = PreviewHandoff.pick(for: view.bounds.size)?.html {
                    load(html, role: .handoff)
                } else {
                    load(shellHTML, role: .shell)
                }
            }
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            self?.waitForHandoff(remaining: remaining - 1)
        }
    }

    private var shellHTML: String {
        guard let url = fileURL else { return "" }
        return PreviewHTMLBuilder.buildLoadingShell(url: url, settings: settings, palette: palette)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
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
        if body["action"] as? String == "settings" {
            openSettings()
            return
        }
        if body["action"] as? String == "unlock" {
            passwordDialogDismissed = false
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
        logger.info("didFinish: \(Int(webView.frame.width))x\(Int(webView.frame.height)) in \(Int(Date().timeIntervalSince(self.loadStartedAt) * 1000)) ms (\(self.currentRole.description, privacy: .public))")
        if currentRole == .content {
            contentPainted = true
            hideHandoff()
            // Keep a snapshot of the page for the preview that replaces this one: taking it when
            // the controller disappears is too late, the new one is already on screen by then.
            let size = view.bounds.size
            let html = lastHTML
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.contentPainted, self.currentRole == .content else { return }
                self.webView?.takeSnapshot(with: nil) { image, _ in
                    PreviewHandoff.offer(size: size, html: html, image: image)
                }
            }
        }
        pageReady = true
        let queued = queuedScripts
        queuedScripts.removeAll()
        queued.forEach { evaluate($0) }

    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        logger.error("didFail: \(error.localizedDescription, privacy: .public)")
        hideHandoff()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        logger.error("didFailProvisional: \(error.localizedDescription, privacy: .public)")
        hideHandoff()
    }
}
