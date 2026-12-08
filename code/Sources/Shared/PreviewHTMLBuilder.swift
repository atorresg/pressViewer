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
        autoPeekPath: String? = nil,
        restoreOpenPaths: [String] = []
    ) -> Result {
        let tree = ArchiveTree.build(entries: listing.visibleEntries)
        let totalRows = ArchiveTree.flatten(tree).count
        let truncatedRows = totalRows > maxRenderedRows

        var renderer = RowRenderer(
            listing: listing,
            settings: settings,
            budget: maxRenderedRows,
            totalRows: totalRows
        )
        let rowHTML = renderer.render(nodes: tree, depth: 0)
        let plainLines = renderer.plainLines
        let peekBlocks = renderer.peekBlocks
        let renderedRows = renderer.rendered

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
            <button class="icon-button" id="copy-button" title="Copy listing" aria-label="Copy listing">
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M16 4a2 2 0 0 1 2 2v8.5a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h7zm0 1.5H9a.5.5 0 0 0-.5.5v8.5a.5.5 0 0 0 .5.5h7a.5.5 0 0 0 .5-.5V6a.5.5 0 0 0-.5-.5z"/><path d="M7 8H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h7a2 2 0 0 0 2-2v-1h-1.5v1a.5.5 0 0 1-.5.5H6a.5.5 0 0 1-.5-.5v-8A.5.5 0 0 1 6 9h1V8z"/></svg>
            </button>
          </div>
        </div>
        <div class="search-bar" id="search-bar" hidden>
          <input type="search" id="search-input" placeholder="Filter by name…" spellcheck="false" autocomplete="off">
          <span class="search-count" id="search-count"></span>
        </div>
        \(banners)
        <div class="content">
          <div class="tree" id="tree">
        \(rowHTML)
          </div>
        </div>
        <div id="peek-layer">\(peekBlocks)</div>
        <div class="toast" id="toast" hidden></div>
        <script type="text/plain" id="listing-text">\(escape(plainLines.joined(separator: "\n")))</script>
        <script>
        \(script)
        \(restoreScript(paths: restoreOpenPaths))
        \(autoPeekScript(path: autoPeekPath))
        </script>
        </body>
        </html>
        """

        return Result(html: html, renderedRows: renderedRows)
    }

    // MARK: - Pieces

    /// Recursive renderer: guarantees correct <details> nesting and keeps a row budget.
    private struct RowRenderer {
        let listing: ArchiveListing
        let settings: SharedSettings.Snapshot
        var budget: Int
        let totalRows: Int

        var rendered = 0
        var plainLines: [String] = []
        var peekBlocks = ""
        private var peekIndex = 0

        mutating func render(nodes: [ArchiveTreeNode], depth: Int, prefix: String = "") -> String {
            var html = ""
            for node in nodes {
                if budget <= 0 { break }
                budget -= 1
                rendered += 1

                let path = prefix.isEmpty ? node.name : prefix + "/" + node.name
                let row = rowHTML(for: node, depth: depth, path: path)
                let indent = String(repeating: "  ", count: depth)
                let size = settings.showSizes
                    ? ArchiveFormatting.bytes(node.isDirectory ? node.totalSize : (node.entry?.size ?? 0))
                    : ""
                plainLines.append("\(indent)\(node.isDirectory ? "▸ " : "  ")\(node.name)\(size.isEmpty ? "" : "  \(size)")")

                if node.isDirectory {
                    let open = totalRows <= 400 || depth == 0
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

            var meta = ""
            if node.isDirectory {
                meta += "<span class=\"count\">\(node.fileCount)</span>"
            }
            if encrypted, !listing.unlocked {
                meta += "<span class=\"lock\" title=\"Encrypted entry\">🔒</span>"
            }

            // A locked entry is not peekable yet, so clicking it asks for the password.
            let locked = encrypted && !listing.unlocked
            let entryPath = node.entry?.path ?? path
            let pathAttr = " data-path=\"\(PreviewHTMLBuilder.escape(path))\""
            var unlockAttr = locked ? " data-unlock=\"1\" title=\"Click to enter the password\"" : ""

            var peekAttr = ""
            var peekIcon = ""
            let isPeekableType = !node.isDirectory
                && (ArchiveFormat.isTextLike(path: entryPath) || ArchiveFormat.imageMimeType(for: node.entry?.fileExtension ?? "") != nil)

            // Extracting is always offered; on a locked archive the password is asked first.
            let extractIcon = "<button class=\"extract-button\" data-extract=\"1\" title=\"Extract this \(node.isDirectory ? "folder" : "file")\" aria-label=\"Extract\"><svg viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path d=\"M12 4v9.17l3.59-3.58L17 11l-5 5-5-5 1.41-1.41L12 13.17V4z\"/><path d=\"M5 18h14v2H5z\"/></svg></button>"

            if !node.isDirectory, let payload = listing.peek[entryPath] {
                let id = "peek-\(peekIndex)"
                peekIndex += 1
                peekAttr = " data-peek=\"\(id)\" tabindex=\"0\" role=\"button\" title=\"View contents without extracting\""
                peekIcon = "<svg class=\"peek-icon\" viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path d=\"M12 5c-5 0-9 4.5-10 7 1 2.5 5 7 10 7s9-4.5 10-7c-1-2.5-5-7-10-7zm0 11.5a4.5 4.5 0 1 1 0-9 4.5 4.5 0 0 1 0 9z\"/></svg>"
                peekBlocks += PreviewHTMLBuilder.peekBlock(id: id, payload: payload, name: node.name)
            } else if isPeekableType, !locked {
                // The payload is fetched when the row is clicked, so the icon is shown dimmed.
                peekAttr = " data-peekable=\"1\" tabindex=\"0\" role=\"button\" title=\"View contents without extracting\""
                peekIcon = "<svg class=\"peek-icon pending\" viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path d=\"M12 5c-5 0-9 4.5-10 7 1 2.5 5 7 10 7s9-4.5 10-7c-1-2.5-5-7-10-7zm0 11.5a4.5 4.5 0 1 1 0-9 4.5 4.5 0 0 1 0 9z\"/></svg>"
            }

            return """
            <div class="row \(node.isDirectory ? "dir" : "file")\(locked ? " locked" : "")" style="--depth:\(depth)" data-name="\(name)"\(pathAttr)\(peekAttr)\(unlockAttr)>
              <span class="ico \(iconClass)"></span><span class="name">\(name)</span>\(meta)\(extractIcon)\(peekIcon)<span class="size">\(size)</span><span class="date">\(date)</span>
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

    private static func peekBlock(id: String, payload: PeekPayload, name: String) -> String {
        let truncatedNote = payload.truncated ? "<div class=\"peek-note\">Content truncated.</div>" : ""
        let head = """
          <div class="peek-head">
            <span class="peek-title">\(escape(name))</span>
            <span class="peek-actions">
              <button class="peek-extract" data-extract-peek="1" title="Extract this file" aria-label="Extract this file"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4v9.17l3.59-3.58L17 11l-5 5-5-5 1.41-1.41L12 13.17V4z"/><path d="M5 18h14v2H5z"/></svg></button>
              <button class="peek-nav" data-nav="prev" title="Previous file in this folder" aria-label="Previous file">‹</button>
              <button class="peek-nav" data-nav="next" title="Next file in this folder" aria-label="Next file">›</button>
              <button class="peek-close" data-close="\(id)" title="Close">✕</button>
            </span>
          </div>
        """

        switch payload.kind {
        case .text:
            let text = escape(payload.text ?? "")
            return """
            <div class="peek" id="\(id)" hidden>
            \(head)
              <pre class="peek-text">\(text)</pre>
              \(truncatedNote)
            </div>
            """
        case .image:
            let mime = payload.mimeType ?? "application/octet-stream"
            let base64 = payload.base64 ?? ""
            return """
            <div class="peek" id="\(id)" hidden>
            \(head)
              <img class="peek-image" alt="\(escape(name))" src="data:\(mime);base64,\(base64)">
              \(truncatedNote)
            </div>
            """
        }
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
        .row[data-peek] { cursor: pointer; }
        .row[data-peek].active { background: color-mix(in srgb, var(--accent) 18%, transparent); }

        details.dir > summary .row::before {
          content: "▸";
          color: var(--muted);
          font-size: 9px;
          width: 10px;
          flex: none;
        }

        details.dir[open] > summary .row::before { content: "▾"; }

        .ico { display: inline-block; position: relative; flex: none; }

        .ico.folder {
          width: 14px;
          height: 11px;
          background: var(--folder);
          border-radius: 2px 3px 3px 3px;
          opacity: 0.85;
        }

        .ico.folder::before {
          content: "";
          position: absolute;
          left: 0;
          top: -3px;
          width: 7px;
          height: 3px;
          background: var(--folder);
          border-radius: 2px 2px 0 0;
        }

        .ico.file {
          width: 11px;
          height: 13px;
          border: 1.4px solid var(--muted);
          border-radius: 2px;
        }

        .ico.link { width: 11px; height: 13px; border: 1.4px dashed var(--accent); border-radius: 2px; }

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

        .peek-icon {
          width: 13px;
          height: 13px;
          fill: var(--accent);
          opacity: 0.45;
          flex: none;
        }

        .row[data-peek]:hover .peek-icon,
        .row[data-peekable]:hover .peek-icon { opacity: 1; }
        .peek-icon.pending { opacity: 0.22; }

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

        .size { min-width: 78px; }
        .date { min-width: 118px; }

        .peek {
          position: fixed;
          inset: 44px 16px 16px 16px;
          background: var(--bg);
          border: 1px solid var(--border);
          border-radius: 10px;
          box-shadow: 0 12px 40px rgba(0,0,0,0.35);
          display: flex;
          flex-direction: column;
          overflow: hidden;
          z-index: 10;
        }

        .peek[hidden] { display: none; }

        .peek-head {
          display: flex;
          align-items: center;
          justify-content: space-between;
          padding: 6px 10px;
          background: var(--header);
          border-bottom: 1px solid var(--border);
          font-size: 12px;
        }

        .peek-title { font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }

        .peek-actions { display: inline-flex; align-items: center; gap: 4px; flex: none; }

        .peek-nav {
          border: 1px solid var(--border);
          background: transparent;
          color: var(--text);
          border-radius: 6px;
          width: 22px;
          height: 22px;
          padding: 0;
          font-size: 15px;
          line-height: 1;
          cursor: pointer;
        }

        .peek-nav:hover:not(:disabled) {
          background: var(--surface-strong);
          border-color: var(--accent);
          color: var(--accent);
        }

        .peek-nav:disabled { opacity: 0.28; cursor: default; }

        .peek-extract {
          border: 1px solid var(--border);
          background: transparent;
          color: var(--text);
          border-radius: 6px;
          width: 22px;
          height: 22px;
          padding: 0;
          cursor: pointer;
          display: inline-flex;
          align-items: center;
          justify-content: center;
        }

        .peek-extract svg { width: 14px; height: 14px; fill: currentColor; }
        .peek-extract:hover { background: var(--surface-strong); border-color: var(--accent); color: var(--accent); }
        .peek-extract.loading { color: var(--accent); }
        .peek-extract.done { color: var(--success); border-color: var(--success); }

        .peek-close {
          border: none;
          background: transparent;
          color: var(--muted);
          cursor: pointer;
          font-size: 13px;
          padding: 2px 6px;
          border-radius: 6px;
        }

        .peek-close:hover { background: var(--surface-strong); color: var(--text); }

        .peek-text {
          margin: 0;
          padding: 10px 12px;
          overflow: auto;
          font-family: \(PreviewFont.codeCSSStack);
          font-size: 12px;
          line-height: 1.5;
          white-space: pre-wrap;
          word-break: break-word;
        }

        .peek-image { max-width: 100%; max-height: 100%; margin: auto; padding: 12px; object-fit: contain; }
        .peek-note { padding: 6px 12px; font-size: 11px; color: var(--muted); border-top: 1px solid var(--border); }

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

        @media (prefers-reduced-motion: reduce) { * { transition: none !important; } }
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
      const copyButton = document.getElementById('copy-button');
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

      if (copyButton) {
        copyButton.addEventListener('click', () => {
          const source = document.getElementById('listing-text');
          const text = source ? source.textContent : '';
          const area = document.createElement('textarea');
          area.value = text;
          area.style.position = 'fixed';
          area.style.opacity = '0';
          document.body.appendChild(area);
          area.select();
          let copied = false;
          try { copied = document.execCommand('copy'); } catch (e) { copied = false; }
          document.body.removeChild(area);
          showToast(copied ? 'Listing copied' : 'Could not copy');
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
          if (row.dataset.peek) {
            var panel = document.getElementById(row.dataset.peek);
            var panelButton = panel && panel.querySelector('.peek-extract');
            if (panelButton) { buttons.push(panelButton); }
          }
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

      function requestPeek(row) {
        if (!bridge) { return; }
        row.classList.add('loading');
        bridge.postMessage({ action: 'peek', path: row.dataset.path || '' });
      }

      // The extension reads the entry and calls this with the payload.
      window.__pvInjectPeek = function (payload) {
        var row = null;
        document.querySelectorAll('.row[data-path]').forEach(function (candidate) {
          if (candidate.dataset.path === payload.path) { row = candidate; }
        });
        if (!row) { return; }

        var id = 'peek-injected-' + ((window.__pvPeekCounter = (window.__pvPeekCounter || 0) + 1));
        var panel = document.createElement('div');
        panel.className = 'peek';
        panel.id = id;
        panel.hidden = true;
        panel.innerHTML =
          '<div class="peek-head"><span class="peek-title"></span>' +
          '<span class="peek-actions">' +
          '<button class="peek-extract" data-extract-peek="1" title="Extract this file" aria-label="Extract this file">' +
          '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4v9.17l3.59-3.58L17 11l-5 5-5-5 1.41-1.41L12 13.17V4z"/><path d="M5 18h14v2H5z"/></svg></button>' +
          '<button class="peek-nav" data-nav="prev" title="Previous file in this folder" aria-label="Previous file">‹</button>' +
          '<button class="peek-nav" data-nav="next" title="Next file in this folder" aria-label="Next file">›</button>' +
          '<button class="peek-close" data-close="' + id + '" title="Close">✕</button>' +
          '</span></div>' +
          (payload.kind === 'image' ? '<img class="peek-image" alt="">' : '<pre class="peek-text"></pre>') +
          (payload.truncated ? '<div class="peek-note">Content truncated.</div>' : '');
        panel.querySelector('.peek-title').textContent = payload.name || '';

        if (payload.kind === 'image') {
          panel.querySelector('.peek-image').src = 'data:' + payload.mime + ';base64,' + payload.base64;
        } else {
          panel.querySelector('.peek-text').textContent = payload.text || '';
        }

        document.getElementById('peek-layer').appendChild(panel);
        row.dataset.peek = id;
        row.removeAttribute('data-peekable');
        row.classList.remove('loading');
        var icon = row.querySelector('.peek-icon');
        if (icon) { icon.classList.remove('pending'); }

        closePeek();
        panel.hidden = false;
        row.classList.add('active');
        refreshNav();
      };

      window.__pvPeekFailed = function (path) {
        document.querySelectorAll('.row[data-path]').forEach(function (row) {
          if (row.dataset.path === path) { row.classList.remove('loading'); }
        });
        showToast('Could not read this entry');
      };

      function closePeek() {
        document.querySelectorAll('.peek:not([hidden])').forEach(p => { p.hidden = true; });
        document.querySelectorAll('.row.active').forEach(r => r.classList.remove('active'));
      }

      // Files that can be previewed in the same folder as `row`.
      function peekableSiblings(row) {
        const container = row.parentElement;
        if (!container) { return []; }
        return Array.prototype.slice
          .call(container.querySelectorAll(':scope > .row.file'))
          .filter(r => (r.dataset.peek || r.dataset.peekable) && !r.dataset.unlock);
      }

      function refreshNav() {
        document.querySelectorAll('.peek:not([hidden])').forEach(function (panel) {
          const row = document.querySelector('.row[data-peek="' + panel.id + '"]');
          if (!row) { return; }
          const list = peekableSiblings(row);
          const index = list.indexOf(row);
          const prev = panel.querySelector('[data-nav="prev"]');
          const next = panel.querySelector('[data-nav="next"]');
          if (prev) { prev.disabled = index <= 0; }
          if (next) { next.disabled = index === -1 || index >= list.length - 1; }
        });
      }

      function navigate(row, direction) {
        const list = peekableSiblings(row);
        const index = list.indexOf(row);
        if (index === -1) { return; }
        const target = list[index + direction];
        if (!target) { return; }

        closePeek();
        if (target.scrollIntoView) { target.scrollIntoView({ block: 'nearest' }); }

        if (target.dataset.peek) {
          const panel = document.getElementById(target.dataset.peek);
          if (panel) {
            panel.hidden = false;
            target.classList.add('active');
            refreshNav();
          }
        } else {
          requestPeek(target);
        }
      }

      document.addEventListener('click', (event) => {
        const close = event.target.closest('[data-close]');
        if (close) { closePeek(); return; }

        const extract = event.target.closest('[data-extract]');
        if (extract) {
          const row = extract.closest('.row');
          requestExtract(row ? row.dataset.path : '', extract);
          return;
        }

        const panelExtract = event.target.closest('[data-extract-peek]');
        if (panelExtract) {
          const panel = panelExtract.closest('.peek');
          const owner = panel ? document.querySelector('.row[data-peek="' + panel.id + '"]') : null;
          if (owner) { requestExtract(owner.dataset.path, panelExtract); }
          return;
        }

        const nav = event.target.closest('[data-nav]');
        if (nav) {
          const panel = nav.closest('.peek');
          const row = panel ? document.querySelector('.row[data-peek="' + panel.id + '"]') : null;
          if (row) { navigate(row, nav.dataset.nav === 'next' ? 1 : -1); }
          return;
        }

        const lockedRow = event.target.closest('.row[data-unlock]');
        if (lockedRow) { requestUnlock(lockedRow.dataset.path); return; }

        const pendingRow = event.target.closest('.row[data-peekable]:not([data-peek])');
        if (pendingRow) { requestPeek(pendingRow); return; }

        const row = event.target.closest('.row[data-peek]');
        if (!row) { return; }
        const panel = document.getElementById(row.dataset.peek);
        if (!panel) { return; }
        const wasOpen = !panel.hidden;
        closePeek();
        if (!wasOpen) {
          panel.hidden = false;
          refreshNav();
          row.classList.add('active');
        }
      });

      document.addEventListener('keydown', (event) => {
        if (event.key === 'Escape') { closePeek(); }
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

    /// Reopens the entry the user clicked before entering the password, so unlocking does not
    /// require a second click on the same file.
    private static func autoPeekScript(path: String?) -> String {
        guard let path, !path.isEmpty else { return "" }
        let json = (try? JSONSerialization.data(withJSONObject: [path], options: []))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return """
        (function () {
          var wanted = \(json)[0];
          var rows = document.querySelectorAll('.row[data-peek]');
          for (var i = 0; i < rows.length; i++) {
            if (rows[i].dataset.path === wanted) { rows[i].click(); return; }
          }
        })();
        """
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
