import Foundation

/// Builds the Quick Look preview as a self-contained HTML document.
/// The visual language follows dotViewer: sticky header with a format badge, meta line,
/// icon buttons on the right, banners, and a monospace body that respects the selected theme.
enum PreviewHTMLBuilder {
    /// Rows rendered in the HTML. Beyond this the preview is trimmed and a banner explains it.
    static let maxRenderedRows = 5_000

    struct Result {
        let html: String
        let renderedRows: Int
    }

    static func build(
        listing: ArchiveListing,
        url: URL,
        settings: SharedSettings.Snapshot,
        palette: ThemePalette,
        notice: String? = nil,
        restoreOpenPaths: [String] = [],
        sort: ArchiveSort = .default
    ) -> Result {
        let tree = ArchiveTree.build(entries: listing.visibleEntries, sort: sort)
        let totalRows = ArchiveTree.flatten(tree).count
        let truncatedRows = totalRows > maxRenderedRows

        var renderer = RowRenderer(
            listing: listing,
            settings: settings,
            budget: maxRenderedRows,
            totalRows: totalRows
        )
        let rowHTML = renderer.render(nodes: tree, depth: 0)
        let renderedRows = renderer.rendered
        let sizeColumn = columnWidth(chars: renderer.sizeChars)
        let dateColumn = columnWidth(chars: renderer.dateChars)

        let badge = escape(ArchiveFormat.badge(for: url, listing: listing))
        let meta = headerMeta(listing: listing)
        let banners = bannerHTML(listing: listing, truncatedRows: truncatedRows, totalRows: totalRows, notice: notice)
        let unlockButton = listing.hasEncryptedEntries && !listing.unlocked
            ? "<button class=\"text-button\" id=\"unlock-button\" title=\"Enter the password for this archive\" aria-label=\"Unlock this archive\">Unlock…</button>"
            : ""

        let html = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(url.lastPathComponent))</title>
        <style>
        \(css(palette: palette, settings: settings))
        :root { --size-col: \(sizeColumn)px; --date-col: \(dateColumn)px; }
        </style>
        </head>
        <body>
        <div class="header">
          <div class="header-left">
            <span class="badge">\(badge)</span>
            <span class="meta">\(meta)</span>
          </div>
          <div class="header-right">
            \(unlockButton)
            <button class="icon-button" id="expand-button" title="Expand or collapse all" aria-label="Expand or collapse all">
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 5.5 6 11h4v7.5h4V11h4z"/></svg>
            </button>
            <button class="icon-button" id="search-button" title="Search the archive" aria-label="Search the archive">
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M15.5 14h-.79l-.28-.27A6.47 6.47 0 0 0 16 9.5 6.5 6.5 0 1 0 9.5 16c1.61 0 3.09-.59 4.23-1.57l.27.28v.79l5 4.99L20.49 19l-4.99-5zm-6 0C7.01 14 5 11.99 5 9.5S7.01 5 9.5 5 14 7.01 14 9.5 11.99 14 9.5 14z"/></svg>
            </button>
            <button class="icon-button" id="settings-button" title="Open pressViewer settings" aria-label="Open pressViewer settings">
              <svg viewBox="0 0 24 24" aria-hidden="true"><path fill-rule="evenodd" d="M19.14 12.94c.04-.3.06-.61.06-.94 0-.32-.02-.64-.07-.94l2.03-1.58a.49.49 0 0 0 .12-.61l-1.92-3.32a.49.49 0 0 0-.59-.22l-2.39.96c-.5-.38-1.03-.7-1.62-.94l-.36-2.54a.484.484 0 0 0-.48-.41h-3.84c-.24 0-.43.17-.47.41l-.36 2.54c-.59.24-1.13.57-1.62.94l-2.39-.96c-.22-.08-.47 0-.59.22L2.74 8.87c-.12.21-.08.47.12.61l2.03 1.58c-.05.3-.09.63-.09.94s.02.64.07.94l-2.03 1.58a.49.49 0 0 0-.12.61l1.92 3.32c.12.22.37.29.59.22l2.39-.96c.5.38 1.03.7 1.62.94l.36 2.54c.05.24.24.41.48.41h3.84c.24 0 .44-.17.47-.41l.36-2.54c.59-.24 1.13-.56 1.62-.94l2.39.96c.22.08.47 0 .59-.22l1.92-3.32c.12-.22.07-.47-.12-.61l-2.01-1.58zM12 15.6c-1.98 0-3.6-1.62-3.6-3.6s1.62-3.6 3.6-3.6 3.6 1.62 3.6 3.6-1.62 3.6-3.6 3.6z"/></svg>
            </button>
          </div>
        </div>
        <div class="search-bar" id="search-bar" hidden>
          <input type="search" id="search-input" placeholder="Filter by name…" spellcheck="false" autocomplete="off">
          <span class="search-count" id="search-count"></span>
        </div>
        \(banners)
        <div class="content">
        \(columnHeaderHTML(sort: sort, settings: settings))<div class="tree" id="tree">
        \(rowHTML)</div>
        </div>
        <div class="toast" id="toast" hidden></div>
        <script>
        \(script)
        \(restoreScript(paths: restoreOpenPaths))
        </script>
        </body>
        </html>
        """

        return Result(html: html, renderedRows: renderedRows)
    }

    /// Minimal page loaded while the archive is being read, so the preview window is never empty.
    /// Reading a large archive takes hundreds of milliseconds; without this the window stays blank
    /// for all of it.
    static func buildLoadingShell(
        url: URL,
        settings: SharedSettings.Snapshot,
        palette: ThemePalette
    ) -> String {
        """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(url.lastPathComponent))</title>
        <style>
        \(css(palette: palette, settings: settings))
        </style>
        </head>
        <body>
        <div class="header">
          <div class="header-left">
            <span class="badge">\(escape(ArchiveFormat.badge(for: url, listing: nil)))</span>
            <span class="meta">\(escape(url.lastPathComponent))</span>
          </div>
        </div>
        <div class="content">
          <div class="loading"><span class="loading-dot"></span>Reading archive…</div>
        </div>
        </body>
        </html>
        """
    }

    // MARK: - Pieces

    /// Width of a value column in pixels: the widest value in the listing, measured in monospace
    /// advances at the 11px cell size, and never narrower than the column header (label plus sort
    /// arrow). Fixed widths used to leave a large blank gap between the extract button and the size
    /// text in narrow previews, and they squeezed the file names.
    private static func columnWidth(chars: Int) -> Int {
        max(44, Int((Double(chars) * 7.2).rounded(.up)))
    }

    /// Inline SVG row icons: they scale with the row, follow the palette through `currentColor`
    /// and need no external resource (the preview is sandboxed and offline).
    private enum RowIcon {
        static let folder = """
        <svg viewBox="0 0 16 14" aria-hidden="true"><path d="M1.6 3.1A1.5 1.5 0 0 1 3.1 1.6h2.6c.42 0 .81.22 1.03.58l.66 1.08h4.5a1.5 1.5 0 0 1 1.5 1.5v6.64a1.5 1.5 0 0 1-1.5 1.5H3.1a1.5 1.5 0 0 1-1.5-1.5z" fill="currentColor" opacity=".45"/><path d="M1.6 6.1h12.8v4.8a1.5 1.5 0 0 1-1.5 1.5H3.1a1.5 1.5 0 0 1-1.5-1.5z" fill="currentColor"/></svg>
        """

        static let file = """
        <svg viewBox="0 0 16 18" aria-hidden="true"><path d="M4.4 1.7h4.4l3.9 3.9v9.2a1.5 1.5 0 0 1-1.5 1.5H4.4a1.5 1.5 0 0 1-1.5-1.5V3.2a1.5 1.5 0 0 1 1.5-1.5z" fill="currentColor" opacity=".18"/><path d="M4.4 1.7h4.4l3.9 3.9v9.2a1.5 1.5 0 0 1-1.5 1.5H4.4a1.5 1.5 0 0 1-1.5-1.5V3.2a1.5 1.5 0 0 1 1.5-1.5z" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/><path d="M8.8 1.8v3.8h3.8z" fill="currentColor"/><path d="M5.3 9.6h5.4M5.3 12.4h5.4" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>
        """

        static let chevron = """
        <svg viewBox="0 0 10 10" aria-hidden="true"><path d="M3.5 1.75 7.25 5 3.5 8.25" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/></svg>
        """

        static let link = """
        <svg viewBox="0 0 16 16" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"><path d="M6.9 9.1a2.6 2.6 0 0 0 3.7 0l2.1-2.1a2.6 2.6 0 0 0-3.7-3.7l-1 1"/><path d="M9.1 6.9a2.6 2.6 0 0 0-3.7 0L3.3 9a2.6 2.6 0 0 0 3.7 3.7l1-1"/></svg>
        """
    }

    /// Recursive renderer: guarantees correct <details> nesting and keeps a row budget.
    private struct RowRenderer {
        let listing: ArchiveListing
        let settings: SharedSettings.Snapshot
        var budget: Int
        let totalRows: Int

        var rendered = 0
        var sizeChars = 0
        var dateChars = 0

        mutating func render(nodes: [ArchiveTreeNode], depth: Int, prefix: String = "") -> String {
            var html = ""
            for node in nodes {
                if budget <= 0 { break }
                budget -= 1
                rendered += 1

                let path = prefix.isEmpty ? node.name : prefix + "/" + node.name
                let row = rowHTML(for: node, depth: depth, path: path)

                if node.isDirectory {
                    // Collapsed by default: nothing is open, so only the root level is visible.
                    // Otherwise folders start expanded, except deep inside very large archives.
                    let open = settings.expandFoldersByDefault && (totalRows <= 400 || depth == 0)
                    html += "<details class=\"dir\" data-depth=\"\(depth)\"\(open ? " open" : "")><summary>\(row)</summary>\n"
                    html += render(nodes: node.children, depth: depth + 1, prefix: path)
                    html += "</details>\n"
                } else {
                    html += row + "\n"
                }
            }
            return html
        }

        private mutating func rowHTML(for node: ArchiveTreeNode, depth: Int, path: String) -> String {
            let name = PreviewHTMLBuilder.escape(node.name)
            let size = settings.showSizes
                ? ArchiveFormatting.bytes(node.isDirectory ? node.totalSize : (node.entry?.size ?? 0))
                : ""
            let date = settings.showDates ? ArchiveFormatting.date(node.entry?.modified) : ""
            let encrypted = node.entry?.isEncrypted == true
            let isSymlink = node.entry?.isSymlink == true
            let iconClass = node.isDirectory ? "folder" : (isSymlink ? "link" : "file")
            sizeChars = max(sizeChars, size.count)
            dateChars = max(dateChars, date.count)
            let icon = node.isDirectory ? RowIcon.folder : (isSymlink ? RowIcon.link : RowIcon.file)
            let twisty = node.isDirectory ? "<span class=\"twisty\">\(RowIcon.chevron)</span>" : ""
            let sizeCell = settings.showSizes ? "<span class=\"size\">\(size)</span>" : ""
            let dateCell = settings.showDates ? "<span class=\"date\">\(date)</span>" : ""

            var meta = ""
            if node.isDirectory {
                meta += "<span class=\"count\">\(node.fileCount)</span>"
            }
            if encrypted, !listing.unlocked {
                meta += "<span class=\"lock\" title=\"Encrypted entry\">🔒</span>"
            }

            // A locked entry cannot be extracted yet, so clicking it asks for the password.
            let locked = encrypted && !listing.unlocked
            let pathAttr = " data-path=\"\(PreviewHTMLBuilder.escape(path))\""
            let unlockAttr = locked ? " data-unlock=\"1\" title=\"Click to enter the password\"" : ""

            // Extracting is always offered; on a locked archive the password is asked first.
            let extractIcon = "<button class=\"extract-button\" data-extract=\"1\" title=\"Extract this \(node.isDirectory ? "folder" : "file")\" aria-label=\"Extract\"><svg viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path d=\"M12 4v9.17l3.59-3.58L17 11l-5 5-5-5 1.41-1.41L12 13.17V4z\"/><path d=\"M5 18h14v2H5z\"/></svg></button>"

            return """
            <div class="row \(node.isDirectory ? "dir" : "file")\(locked ? " locked" : "")" style="--depth:\(depth)" data-name="\(name)"\(pathAttr)\(unlockAttr)>
              \(twisty)<span class="ico \(iconClass)">\(icon)</span><span class="name">\(name)</span>\(meta)\(extractIcon)\(sizeCell)\(dateCell)
            </div>
            """
        }
    }

    private static func headerMeta(listing: ArchiveListing) -> String {
        var parts: [String] = []
        parts.append("\(listing.fileCount) \(listing.fileCount == 1 ? "file" : "files")")
        if listing.directoryCount > 0 {
            parts.append("\(listing.directoryCount) \(listing.directoryCount == 1 ? "folder" : "folders")")
        }
        parts.append(ArchiveFormatting.bytes(listing.totalSize))
        if listing.totalPacked > 0, listing.totalPacked < listing.totalSize {
            parts.append("compressed \(ArchiveFormatting.bytes(listing.totalPacked))")
        }
        return escape(parts.joined(separator: " • "))
    }

    private static func bannerHTML(listing: ArchiveListing, truncatedRows: Bool, totalRows: Int, notice: String?) -> String {
        var banners: [String] = []

        if let notice, !notice.isEmpty {
            banners.append("<div class=\"banner warning\">\(escape(notice))</div>")
        }

        if listing.headersEncrypted, !listing.unlocked {
            banners.append("<div class=\"banner warning\">Encrypted headers: a password is required to see the contents.</div>")
        }

        for note in listing.notes {
            banners.append("<div class=\"banner neutral\">\(escape(note))</div>")
        }

        if listing.truncated {
            banners.append("<div class=\"banner info\">Listing truncated: only the first \(listing.entries.count) entries were read.</div>")
        }
        if truncatedRows {
            banners.append("<div class=\"banner info\">Showing \(maxRenderedRows) of \(totalRows) rows.</div>")
        }

        return banners.joined(separator: "\n")
    }

    // MARK: - CSS

    static func css(palette: ThemePalette, settings: SharedSettings.Snapshot) -> String {
        """
        :root {
          --bg: \(palette.background);
          --text: \(palette.text);
          --muted: \(palette.comment);
          --accent: \(palette.accent);
          --folder: \(palette.function);
          --lock: \(palette.tag);
          --header: \(palette.header);
          --surface: \(palette.surface);
          --surface-strong: \(palette.surfaceStrong);
          --border: \(palette.border);
          --success: \(palette.success);
        }

        *, *::before, *::after { box-sizing: border-box; }
        [hidden] { display: none !important; }
        html, body { width: 100%; height: 100%; }
        /* The root element paints the background too: a huge page can be painted before the body
           is parsed, and the canvas would show white for a frame. */
        html { background: var(--bg); }

        body {
          margin: 0;
          font-family: \(PreviewFont.sansCSSStack);
          background: var(--bg);
          color: var(--text);
          -webkit-font-smoothing: antialiased;
          display: flex;
          flex-direction: column;
          overflow: hidden;
        }

        .header {
          display: flex;
          justify-content: space-between;
          align-items: center;
          padding: 8px 12px;
          background: var(--header);
          border-bottom: 1px solid var(--border);
          position: sticky;
          top: 0;
          z-index: 3;
        }

        .header-left { display: flex; align-items: center; min-width: 0; }
        .header-right { display: inline-flex; align-items: center; gap: 6px; flex: none; }

        .badge {
          background: color-mix(in srgb, var(--accent) 20%, transparent);
          color: var(--accent);
          padding: 2px 6px;
          border-radius: 999px;
          font-size: 11px;
          font-weight: 600;
          margin-right: 8px;
          flex: none;
        }

        .meta {
          font-size: 11px;
          color: var(--muted);
          white-space: nowrap;
          overflow: hidden;
          text-overflow: ellipsis;
        }

        .icon-button {
          display: inline-flex;
          align-items: center;
          justify-content: center;
          background: transparent;
          border: 1px solid transparent;
          border-radius: 8px;
          cursor: pointer;
          width: 26px;
          height: 26px;
          padding: 0;
          color: var(--text);
        }

        .icon-button svg { width: 16px; height: 16px; fill: currentColor; }

        .text-button {
          border: 1px solid var(--border);
          background: var(--surface-strong);
          color: var(--text);
          border-radius: 8px;
          padding: 3px 9px;
          font-size: 11px;
          font-weight: 600;
          cursor: pointer;
        }

        .text-button:hover { border-color: var(--accent); color: var(--accent); }
        .icon-button:hover { background: var(--surface-strong); border-color: var(--border); }
        .icon-button:active { transform: scale(0.98); }

        .search-bar {
          display: flex;
          align-items: center;
          gap: 8px;
          padding: 6px 12px;
          background: var(--surface);
          border-bottom: 1px solid var(--border);
        }

        .search-bar input {
          flex: 1;
          border: 1px solid var(--border);
          background: var(--bg);
          color: var(--text);
          border-radius: 6px;
          padding: 4px 8px;
          font-size: 12px;
          outline: none;
        }

        .search-bar input:focus { border-color: var(--accent); }
        .search-count { font-size: 11px; color: var(--muted); flex: none; }

        .banner {
          margin: 8px 12px 0;
          padding: 7px 10px;
          border-radius: 8px;
          font-size: 12px;
        }

        .banner.warning { background: rgba(255,59,48,0.15); color: #FF3B30; }
        .banner.info { background: color-mix(in srgb, var(--accent) 15%, transparent); color: var(--accent); }
        .banner.neutral { background: var(--surface-strong); color: var(--text); border: 1px solid var(--border); }
        .banner.clickable { cursor: pointer; }
        .banner.clickable:hover { background: color-mix(in srgb, var(--accent) 24%, transparent); }
        .row.locked { cursor: pointer; }
        .row.locked:hover { background: color-mix(in srgb, var(--accent) 16%, transparent); }

        .content {
          flex: 1;
          min-height: 0;
          padding: 10px 12px 14px;
          overflow: auto;
        }

        .tree {
          font-family: \(PreviewFont.codeCSSStack);
          font-size: 12px;
          line-height: 1.55;
          font-variant-numeric: lining-nums tabular-nums;
          font-variant-ligatures: none;
        }

        details.dir { margin: 0; }
        details.dir > summary { list-style: none; cursor: pointer; }
        details.dir > summary::-webkit-details-marker { display: none; }

        .row {
          display: flex;
          align-items: center;
          gap: 6px;
          padding: 1px 6px 1px calc(6px + var(--depth, 0) * 16px);
          border-radius: 5px;
          white-space: nowrap;
        }

        .row:hover { background: var(--surface-strong); }

        .twisty {
          flex: none;
          width: 10px;
          height: 10px;
          color: color-mix(in srgb, var(--text) 70%, var(--muted));
          transition: transform 120ms ease, color 120ms ease;
        }

        .twisty svg { display: block; width: 10px; height: 10px; }

        details.dir[open] > summary .twisty { transform: rotate(90deg); }
        details.dir > summary:hover .twisty { color: var(--text); }

        .ico { display: inline-block; flex: none; }
        .ico svg { display: block; }

        .ico.folder { color: var(--folder); }
        .ico.folder svg { width: 16px; height: 14px; }

        .ico.file { color: color-mix(in srgb, var(--text) 42%, var(--muted)); }
        .ico.file svg { width: 14px; height: 16px; }

        .ico.link { color: var(--accent); }
        .ico.link svg { width: 14px; height: 16px; }

        .name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; }
        .row.dir .name { color: var(--folder); font-weight: 600; }

        .count {
          font-size: 10px;
          color: var(--muted);
          background: var(--surface-strong);
          border-radius: 999px;
          padding: 0 6px;
          flex: none;
        }

        .lock { font-size: 10px; flex: none; }

        .extract-button {
          border: none;
          background: transparent;
          padding: 0;
          width: 15px;
          height: 15px;
          flex: none;
          cursor: pointer;
          color: var(--muted);
          opacity: 0.35;
        }

        .extract-button svg { width: 15px; height: 15px; fill: currentColor; display: block; }
        .extract-button:hover { opacity: 1; color: var(--accent); }
        .extract-button.done { opacity: 1; color: var(--success); }
        .extract-button.loading { opacity: 1; color: var(--accent); }
        .row.loading .name { opacity: 0.55; }

        .size, .date {
          flex: none;
          color: var(--muted);
          font-size: 11px;
          text-align: right;
        }

        .size { min-width: var(--size-col, 78px); }
        .date { min-width: var(--date-col, 118px); }

        /* Column header of the list view: same gaps, padding and widths as the rows below it, so
           the labels line up with the values. */
        .colhead {
          display: flex;
          align-items: center;
          gap: 6px;
          padding: 0 6px 4px;
          position: sticky;
          top: 0;
          z-index: 2;
          background: var(--bg);
          font-size: 10px;
          letter-spacing: 0.04em;
          text-transform: uppercase;
        }

        .colhead-cell {
          display: inline-flex;
          align-items: center;
          gap: 4px;
          border: none;
          background: transparent;
          color: var(--muted);
          font: inherit;
          cursor: pointer;
          padding: 2px 4px;
          border-radius: 5px;
          flex: none;
        }

        .colhead-cell:hover { background: var(--surface-strong); color: var(--text); }
        .colhead-cell.active { color: var(--accent); }
        .colhead-cell.col-name { flex: 1; min-width: 0; justify-content: flex-start; padding-left: 32px; }
        .colhead-cell.col-size { min-width: var(--size-col, 78px); justify-content: flex-end; }
        .colhead-cell.col-date { min-width: var(--date-col, 118px); justify-content: flex-end; }
        .sort-arrow { font-size: 8px; line-height: 1; }

        .toast {
          position: fixed;
          bottom: 16px;
          left: 50%;
          transform: translateX(-50%);
          background: var(--surface-strong);
          border: 1px solid var(--border);
          color: var(--text);
          padding: 6px 12px;
          border-radius: 999px;
          font-size: 12px;
          z-index: 20;
        }

        /* Shown while the archive is being read, before the rows exist. */
        .loading {
          display: flex;
          align-items: center;
          gap: 8px;
          padding: 6px 2px;
          color: var(--muted);
          font-size: 12px;
        }

        .loading-dot {
          width: 8px;
          height: 8px;
          border-radius: 50%;
          background: var(--accent);
          animation: pv-pulse 1s ease-in-out infinite;
        }

        @keyframes pv-pulse { 0%, 100% { opacity: 0.25; } 50% { opacity: 1; } }

        @media (prefers-reduced-motion: reduce) { * { transition: none !important; animation: none !important; } }
        """
    }

    // MARK: - Script

    private static let script = """
    (function () {
      const searchButton = document.getElementById('search-button');
      const searchBar = document.getElementById('search-bar');
      const searchInput = document.getElementById('search-input');
      const searchCount = document.getElementById('search-count');
      const expandButton = document.getElementById('expand-button');
      const settingsButton = document.getElementById('settings-button');
      const unlockButton = document.getElementById('unlock-button');
      const bridge = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pv;

      function openPaths() {
        var paths = [];
        document.querySelectorAll('details.dir[open]').forEach(function (details) {
          var row = details.querySelector(':scope > summary .row');
          if (row && row.dataset.path) { paths.push(row.dataset.path); }
        });
        return paths;
      }

      function requestUnlock(path) {
        if (bridge) { bridge.postMessage({ action: 'unlock', path: path || '', open: openPaths() }); }
      }

      if (unlockButton) {
        unlockButton.addEventListener('click', function () { requestUnlock(''); });
      }
      const toast = document.getElementById('toast');
      const dirs = Array.from(document.querySelectorAll('details.dir')).reverse();
      const files = Array.from(document.querySelectorAll('.row.file'));
      const defaultOpen = dirs.map(d => d.open);

      function showToast(message) {
        toast.textContent = message;
        toast.hidden = false;
        setTimeout(() => { toast.hidden = true; }, 1600);
      }

      function matches(row, needle) {
        return (row.dataset.name || '').toLowerCase().includes(needle);
      }

      function applyFilter(query) {
        const needle = (query || '').trim().toLowerCase();
        if (!needle) {
          files.forEach(f => { f.hidden = false; });
          dirs.forEach((d, i) => { d.hidden = false; d.open = defaultOpen[i]; });
          searchCount.textContent = '';
          return;
        }

        let visibleFiles = 0;
        files.forEach(f => {
          const hit = matches(f, needle);
          f.hidden = !hit;
          if (hit) visibleFiles += 1;
        });

        dirs.forEach(d => {
          const summaryRow = d.querySelector(':scope > summary .row');
          const selfHit = summaryRow ? matches(summaryRow, needle) : false;
          const childFile = d.querySelector('.row.file:not([hidden])');
          const childDir = d.querySelector('details.dir:not([hidden])');
          const keep = selfHit || childFile || childDir;
          d.hidden = !keep;
          d.open = keep;
        });

        searchCount.textContent = visibleFiles + (visibleFiles === 1 ? ' match' : ' matches');
      }

      if (searchButton) {
        searchButton.addEventListener('click', () => {
          searchBar.hidden = !searchBar.hidden;
          if (!searchBar.hidden) { searchInput.focus(); } else { searchInput.value = ''; applyFilter(''); }
        });
      }

      if (searchInput) {
        searchInput.addEventListener('input', () => applyFilter(searchInput.value));
        searchInput.addEventListener('keydown', (event) => {
          if (event.key === 'Escape') { searchBar.hidden = true; searchInput.value = ''; applyFilter(''); }
        });
      }

      if (expandButton) {
        expandButton.addEventListener('click', () => {
          const anyClosed = dirs.some(d => !d.open);
          dirs.forEach(d => { d.open = anyClosed; });
        });
      }

      if (settingsButton) {
        settingsButton.addEventListener('click', () => {
          if (bridge) { bridge.postMessage({ action: 'settings' }); }
        });
      }

      function requestExtract(path, button) {
        if (!bridge) { return; }
        if (button) { button.classList.add('loading'); }
        bridge.postMessage({ action: 'extract', path: path || '' });
      }

      function extractButtons(path) {
        var buttons = [];
        document.querySelectorAll('.row[data-path]').forEach(function (row) {
          if (row.dataset.path !== path) { return; }
          var rowButton = row.querySelector('.extract-button');
          if (rowButton) { buttons.push(rowButton); }
        });
        return buttons;
      }

      window.__pvExtracted = function (path, created) {
        extractButtons(path).forEach(function (button) {
          button.classList.remove('loading');
          button.classList.add('done');
        });
        showToast('Extracted to ' + created);
      };

      window.__pvExtractFailed = function (path, message) {
        extractButtons(path).forEach(function (button) { button.classList.remove('loading'); });
        showToast(message || 'Could not extract');
      };

      // Sorting is done by the extension (it owns the listing), so a click asks for a re-render.
      // The open folders travel with the request so the tree does not collapse.
      document.querySelectorAll('[data-sort]').forEach(function (button) {
        button.addEventListener('click', function () {
          if (bridge) { bridge.postMessage({ action: 'sort', column: button.dataset.sort, open: openPaths() }); }
        });
      });

      document.addEventListener('click', (event) => {
        const extract = event.target.closest('[data-extract]');
        if (extract) {
          const row = extract.closest('.row');
          requestExtract(row ? row.dataset.path : '', extract);
          return;
        }

        const lockedRow = event.target.closest('.row[data-unlock]');
        if (lockedRow) { requestUnlock(lockedRow.dataset.path); }
      });
    })();
    """


    /// Reopens the folders that were expanded before the archive was unlocked, so the tree does not
    /// collapse when it is rendered again.
    private static func restoreScript(paths: [String]) -> String {
        guard !paths.isEmpty else { return "" }
        let json = (try? JSONSerialization.data(withJSONObject: paths, options: []))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return """
        (function () {
          var wanted = \(json);
          document.querySelectorAll('details.dir').forEach(function (details) {
            var row = details.querySelector(':scope > summary .row');
            if (row && wanted.indexOf(row.dataset.path) !== -1) { details.open = true; }
          });
        })();
        """
    }

    // MARK: - Sorting

    /// Columns the user can order by; hidden columns are not offered.
    private static func sortableColumns(_ settings: SharedSettings.Snapshot) -> [(column: ArchiveSortColumn, title: String)] {
        var columns: [(ArchiveSortColumn, String)] = [(.name, "Name")]
        if settings.showSizes { columns.append((.size, "Size")) }
        if settings.showDates { columns.append((.date, "Date")) }
        return columns
    }

    private static func sortArrow(_ sort: ArchiveSort, _ column: ArchiveSortColumn) -> String {
        guard sort.column == column else { return "" }
        return sort.ascending ? "\u{25B2}" : "\u{25BC}"
    }

    /// Header of the list view: one button per column, aligned with the size and date cells of the
    /// rows below it.
    private static func columnHeaderHTML(sort: ArchiveSort, settings: SharedSettings.Snapshot) -> String {
        var html = "<div class=\"colhead\">"
        for (column, title) in sortableColumns(settings) {
            let active = sort.column == column
            html += """
            <button class="colhead-cell col-\(column.rawValue)\(active ? " active" : "")" data-sort="\(column.rawValue)" title="Sort by \(title.lowercased())" aria-label="Sort by \(title.lowercased())">\(title)<span class="sort-arrow">\(sortArrow(sort, column))</span></button>
            """
        }
        return html + "</div>\n"
    }

    // MARK: - Password prompt

    /// Rendered when the archive needs a password. Submitting posts the password back to the
    /// extension through the WKWebView message handler, which re-reads the archive and re-renders.
    static func buildPasswordPrompt(
        url: URL,
        settings: SharedSettings.Snapshot,
        palette: ThemePalette,
        message: String?,
        allowsNamesOnly: Bool = false
    ) -> String {
        let namesButton = allowsNamesOnly
            ? "<button type=\"button\" class=\"pw-secondary\" id=\"pw-names\">Show file names only</button>"
            : ""

        let badge = escape(ArchiveFormat.badge(for: url, listing: nil))
        let error = message.map { "<div class=\"pw-error\">\(escape($0))</div>" } ?? ""

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>\(escape(url.lastPathComponent))</title>
        <style>
        \(css(palette: palette, settings: settings))
        .pw-wrap { display: flex; align-items: center; justify-content: center; height: 100%; padding: 24px; }
        .pw-card {
          width: 340px;
          padding: 20px;
          border-radius: 12px;
          background: var(--surface);
          border: 1px solid var(--border);
          text-align: center;
        }
        .pw-card h2 { margin: 0 0 6px; font-size: 15px; }
        .pw-card p { margin: 0 0 14px; font-size: 12px; color: var(--muted); line-height: 1.5; }
        .pw-card input {
          width: 100%;
          padding: 7px 10px;
          border-radius: 8px;
          border: 1px solid var(--border);
          background: var(--bg);
          color: var(--text);
          font-size: 13px;
          outline: none;
        }
        .pw-card input:focus { border-color: var(--accent); }
        .pw-card button {
          margin-top: 10px;
          width: 100%;
          padding: 7px 10px;
          border: none;
          border-radius: 8px;
          background: var(--accent);
          color: white;
          font-size: 13px;
          font-weight: 600;
          cursor: pointer;
        }
        .pw-error { margin: 0 0 10px; font-size: 12px; color: #FF3B30; }
        .pw-secondary {
          margin-top: 8px !important;
          background: transparent !important;
          color: var(--muted) !important;
          border: 1px solid var(--border) !important;
          font-weight: 500 !important;
        }
        .pw-secondary:hover { background: var(--surface-strong) !important; color: var(--text) !important; }
        </style>
        </head>
        <body>
        <div class="header">
          <div class="header-left">
            <span class="badge">\(badge)</span>
            <span class="meta">\(escape(url.lastPathComponent))</span>
          </div>
          <div class="header-right"></div>
        </div>
        <div class="content">
          <div class="pw-wrap">
            <form class="pw-card" id="pw-form">
              <h2>This archive is encrypted</h2>
              <p>Quick Look cannot receive keystrokes (Finder uses them to select files), so the password is asked in a dialog.</p>
              \(error)
              <button type="button" id="pw-unlock">Unlock…</button>
              \(namesButton)
            </form>
          </div>
        </div>
        <script>
        (function () {
          const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pv;
          const unlock = document.getElementById('pw-unlock');
          if (unlock) {
            unlock.addEventListener('click', function () {
              if (handler) { handler.postMessage({ action: 'unlock' }); }
            });
          }
          const names = document.getElementById('pw-names');
          if (names) {
            names.addEventListener('click', function () {
              if (handler) { handler.postMessage({ mode: 'names' }); }
            });
          }
        })();
        </script>
        </body>
        </html>
        """
    }

    // MARK: - Escaping

    static func escape(_ value: String) -> String {
        var escaped = value
        escaped = escaped.replacingOccurrences(of: "&", with: "&amp;")
        escaped = escaped.replacingOccurrences(of: "<", with: "&lt;")
        escaped = escaped.replacingOccurrences(of: ">", with: "&gt;")
        escaped = escaped.replacingOccurrences(of: "\"", with: "&quot;")
        escaped = escaped.replacingOccurrences(of: "'", with: "&#39;")
        return escaped
    }
}
