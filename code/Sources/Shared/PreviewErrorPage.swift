import Foundation

/// Rendered when an archive cannot be listed, so Quick Look never shows an empty window.
enum PreviewErrorPage {
    static func build(
        url: URL,
        error: Error,
        settings: SharedSettings.Snapshot,
        palette: ThemePalette
    ) -> String {
        let badge = PreviewHTMLBuilder.escape(ArchiveFormat.badge(for: url, listing: nil))
        let message = PreviewHTMLBuilder.escape(error.localizedDescription)
        let hint = hintText(for: error)

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>\(PreviewHTMLBuilder.escape(url.lastPathComponent))</title>
        <style>
        \(PreviewHTMLBuilder.css(palette: palette, settings: settings))
        .empty { padding: 28px 16px; text-align: center; }
        .empty h2 { margin: 0 0 8px; font-size: 15px; }
        .empty p { margin: 0 auto; max-width: 520px; font-size: 12px; color: var(--muted); line-height: 1.5; }
        </style>
        </head>
        <body>
        <div class="header">
          <div class="header-left">
            <span class="badge">\(badge)</span>
            <span class="meta">\(PreviewHTMLBuilder.escape(url.lastPathComponent))</span>
          </div>
          <div class="header-right"></div>
        </div>
        <div class="content">
          <div class="empty">
            <h2>\(message)</h2>
            <p>\(PreviewHTMLBuilder.escape(hint))</p>
          </div>
        </div>
        </body>
        </html>
        """
    }

    private static func hintText(for error: Error) -> String {
        guard let archiveError = error as? ArchiveError else {
            return "pressViewer could not read this file."
        }
        switch archiveError {
        case .passwordRequired:
            return "Quick Look cannot ask for a password. Open the archive with an archiving app to unlock it."
        case .wrongPassword:
            return "The password is not correct."
        case .engineUnavailable:
            return "Install 7zz (./fetch-tools.sh) so pressViewer can use the fallback engine."
        case .notAnArchive, .unsupportedFormat:
            return "This file does not look like a supported archive."
        case .cannotOpen:
            return "It may be damaged or use a format that neither libarchive nor 7zz recognize."
        }
    }
}
