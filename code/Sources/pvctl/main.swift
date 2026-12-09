import Foundation

/// Command line harness used while developing: exercises the same engine and HTML builder
/// the Quick Look extensions use, without needing the GUI.
///
///   pvctl list <archive> [--password <pw>]
///   pvctl list7z <archive> [--password <pw>]   force the 7zz engine (no XPC, no libarchive)
///   pvctl html <archive> <out.html> [--password <pw>] [--open <entry>] [--ensure <entry>] [--expand a,b] [--collapsed] [--view list|grid] [--grid-path <carpeta>] [--sort name|size|date] [--desc]
///   pvctl engines

var arguments = CommandLine.arguments

// Optional --password <value> and --open <entry path> anywhere in the arguments.
var password: String?
if let index = arguments.firstIndex(of: "--password"), index + 1 < arguments.count {
    password = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
}

var autoPeekPath: String?
if let index = arguments.firstIndex(of: "--open"), index + 1 < arguments.count {
    autoPeekPath = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
}

// --ensure <entry> reads that entry on demand (what the preview does after unlocking).
var ensurePeekPath: String?
if let index = arguments.firstIndex(of: "--ensure"), index + 1 < arguments.count {
    ensurePeekPath = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
}

// --expand a,b reopens those folders after the re-render.
var restoreOpenPaths: [String] = []
if let index = arguments.firstIndex(of: "--expand"), index + 1 < arguments.count {
    restoreOpenPaths = arguments[index + 1].split(separator: ",").map(String.init)
    arguments.removeSubrange(index...(index + 1))
}

// --collapsed starts every folder closed, whatever the settings say (testing the toggle).
let forceCollapsed = arguments.contains("--collapsed")
if let index = arguments.firstIndex(of: "--collapsed") {
    arguments.remove(at: index)
}

// --view list|grid picks the preview layout; without it the configured default view is used.
var explicitViewMode: PreviewHTMLBuilder.ViewMode?
if let index = arguments.firstIndex(of: "--view"), index + 1 < arguments.count {
    explicitViewMode = PreviewHTMLBuilder.ViewMode(rawValue: arguments[index + 1]) ?? .list
    arguments.removeSubrange(index...(index + 1))
}

// --sort name|size|date orders the rows; --desc reverses the direction.
var sort = ArchiveSort.default
if let index = arguments.firstIndex(of: "--sort"), index + 1 < arguments.count {
    sort.column = ArchiveSortColumn(rawValue: arguments[index + 1]) ?? .name
    arguments.removeSubrange(index...(index + 1))
}
if let index = arguments.firstIndex(of: "--desc") {
    sort.ascending = false
    arguments.remove(at: index)
}

// --grid-path <folder> opens the grid view inside that folder.
var gridPath = ""
if let index = arguments.firstIndex(of: "--grid-path"), index + 1 < arguments.count {
    gridPath = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
}

// --force-7z skips libarchive (debugging the fallback engine).
let forceSevenZip = arguments.contains("--force-7z")
if let index = arguments.firstIndex(of: "--force-7z") {
    arguments.remove(at: index)
}

guard arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: pvctl list <archive> [--password <pw>] | pvctl list7z <archive> [--password <pw>] | pvctl html <archive> <out.html> [--password <pw>] | pvctl engines\n".utf8))
    exit(2)
}

var settings = SharedSettings.Snapshot.capture()
if forceCollapsed {
    settings = SharedSettings.Snapshot(
        theme: settings.theme,
        showHeader: settings.showHeader,
        showSizes: settings.showSizes,
        showDates: settings.showDates,
        maxEntries: settings.maxEntries,
        peekEnabled: settings.peekEnabled,
        sevenZipFallbackEnabled: settings.sevenZipFallbackEnabled,
        thumbnailRows: settings.thumbnailRows,
        defaultView: settings.defaultView,
        expandFoldersByDefault: false
    )
}
var viewMode = explicitViewMode ?? PreviewHTMLBuilder.ViewMode(rawValue: settings.defaultView) ?? .list
let command = arguments[1]

// Testing overrides: PV_THEME=githubDark PV_DARK=1 pvctl html …
if let theme = ProcessInfo.processInfo.environment["PV_THEME"] {
    settings = SharedSettings.Snapshot(
        theme: theme,
        showHeader: settings.showHeader,
        showSizes: settings.showSizes,
        showDates: settings.showDates,
        maxEntries: settings.maxEntries,
        peekEnabled: settings.peekEnabled,
        sevenZipFallbackEnabled: settings.sevenZipFallbackEnabled,
        thumbnailRows: settings.thumbnailRows,
        defaultView: settings.defaultView,
        expandFoldersByDefault: settings.expandFoldersByDefault
    )
}
let forcedDark = ProcessInfo.processInfo.environment["PV_DARK"].map { $0 == "1" }

func runList(_ url: URL) async -> ArchiveListing? {
    switch await ArchiveReader.list(url: url, settings: settings, password: password, ensurePeekPath: ensurePeekPath) {
    case .success(let listing): return listing
    case .failure(let error):
        FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
        return nil
    }
}

switch command {
case "engines":
    print("libarchive: \(LibArchiveEngine.version())")
    print("7zz: \(SevenZipEngine.locateExecutable()?.path ?? "not found")")

case "list":
    guard arguments.count >= 3 else { exit(2) }
    let url = URL(fileURLWithPath: arguments[2])
    guard let listing = await runList(url) else { exit(1) }
    print("format: \(listing.format) · engine: \(listing.engine.displayName)")
    print("files: \(listing.fileCount) · folders: \(listing.directoryCount) · size: \(ArchiveFormatting.bytes(listing.totalSize))")
    if listing.truncated { print("listing truncated") }
    for note in listing.notes { print("note: \(note)") }
    let tree = ArchiveTree.build(entries: listing.visibleEntries, sort: sort)
    for (node, depth) in ArchiveTree.flatten(tree) {
        let indent = String(repeating: "  ", count: depth)
        let size = node.isDirectory ? "" : "  \(ArchiveFormatting.bytes(node.entry?.size ?? 0))"
        print("\(indent)\(node.isDirectory ? "▸" : "·") \(node.name)\(size)")
    }

case "list7z":
    guard arguments.count >= 3 else { exit(2) }
    let url = URL(fileURLWithPath: arguments[2])
    do {
        let listing = try SevenZipEngine.list(path: url.path, password: password, maxEntries: settings.maxEntries)
        print("format: \(listing.format) · engine: \(listing.engine.displayName)")
        print("files: \(listing.fileCount) · folders: \(listing.directoryCount) · size: \(ArchiveFormatting.bytes(listing.totalSize))")
        for note in listing.notes { print("note: \(note)") }
        let tree = ArchiveTree.build(entries: listing.visibleEntries, sort: sort)
        for (node, depth) in ArchiveTree.flatten(tree) {
            let indent = String(repeating: "  ", count: depth)
            let size = node.isDirectory ? "" : "  \(ArchiveFormatting.bytes(node.entry?.size ?? 0))"
            print("\(indent)\(node.isDirectory ? "▸" : "·") \(node.name)\(size)")
        }
    } catch {
        FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
        exit(1)
    }

case "extract":
    guard arguments.count >= 5 else {
        FileHandle.standardError.write(Data("usage: pvctl extract <archive> <entry> <destination> [--password <pw>]\n".utf8))
        exit(2)
    }
    let url = URL(fileURLWithPath: arguments[2])
    let entry = arguments[3]
    let destination = URL(fileURLWithPath: arguments[4])
    do {
        if forceSevenZip { throw ArchiveError.engineUnavailable("7zz") }
        let created = try LibArchiveEngine().extract(url: url, entry: entry, to: destination, password: password)
        print("extracted: \(created.map(\.path).joined(separator: ", "))")
    } catch {
        FileHandle.standardError.write(Data("libarchive failed: \(error.localizedDescription)\n".utf8))
        do {
            let created = try SevenZipEngine.extract(path: url.path, entry: entry, password: password, destination: destination)
            print("extracted (7zz): \(created.map(\.path).joined(separator: ", "))")
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

case "thumbs":
    guard arguments.count >= 4 else { exit(2) }
    let url = URL(fileURLWithPath: arguments[2])
    let out = URL(fileURLWithPath: arguments[3])
    let listing = try? SevenZipEngine.list(path: url.path, password: password, maxEntries: settings.maxEntries)
    let paths = (listing?.visibleEntries ?? [])
        .filter { !$0.isDirectory && ArchiveFormat.imageMimeType(for: $0.fileExtension) != nil }
        .map(\.path)
    print("imágenes en el archivo: \(paths.count)")
    let thumbnails = ThumbnailCollector.collect(url: url, paths: paths, password: password)
    print("miniaturas generadas: \(thumbnails.count)")
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    for (path, data) in thumbnails {
        let name = (path as NSString).lastPathComponent
        try? data.write(to: out.appendingPathComponent(name + ".jpg"))
    }

case "html":
    guard arguments.count >= 4 else { exit(2) }
    let url = URL(fileURLWithPath: arguments[2])
    let out = URL(fileURLWithPath: arguments[3])
    guard let listing = await runList(url) else { exit(1) }
    let palette = ThemePalette.palette(for: settings.theme, systemIsDark: forcedDark ?? SystemAppearance.isDark())
    let result = PreviewHTMLBuilder.build(
        listing: listing,
        url: url,
        settings: settings,
        palette: palette,
        autoPeekPath: autoPeekPath,
        restoreOpenPaths: restoreOpenPaths,
        viewMode: viewMode,
        gridPath: gridPath,
        sort: sort
    )
    try? result.html.write(to: out, atomically: true, encoding: .utf8)
    print("wrote \(out.path) (\(result.renderedRows) rows, \(result.html.count) bytes)")

default:
    FileHandle.standardError.write(Data("unknown command: \(command)\n".utf8))
    exit(2)
}
