# pressViewer

An archive viewer for macOS: **Finder thumbnails** and a **space-bar Quick Look preview**, using the
same visual language as [dotViewer](https://github.com/stianlars1/dotViewer). It lets you see what
is inside a `.zip`, `.rar`, `.7z`, `.tar.gz`… without opening or extracting it.

## Screenshots

**Quick Look preview** — the folder tree with sizes and dates, sortable by column:

![Quick Look preview of an archive](docs/preview.png)

**Encrypted archive** — entries stay locked until the password is entered:

![Encrypted archive in the Quick Look preview](docs/encrypted.png)

**Finder thumbnail** — what Finder shows as the icon of an archive:

<img src="docs/thumbnail.png" alt="Finder thumbnail of an archive" width="256">

## What it does

- **Finder thumbnails** (thumbnail extension): a header with the format, file count and total size,
  plus a summary of the tree. dotViewer-style, with light/dark themes.
- **Quick Look preview**: the full folder tree, sizes, dates, padlocks on encrypted entries, search
  by name and expand/collapse all. The preview only reads the archive headers: no file content is
  ever loaded into the page, so archives full of photos stay cheap.
- **Sort by column**: click **Name**, **Size** or **Date** in the header of the list to order every
  folder; click again to reverse. Folders always stay on top, entries without a date go last, and
  the order chosen stays for the rest of the Quick Look session.
- **Extract a single entry**: the download icon on a row extracts just that file or folder next to
  the archive, never overwriting an existing item (a numeric suffix is added instead).
- **Two engines**:
  - The system `libarchive` (fast, no subprocess) for most formats.
  - `7zz` (official 7-Zip) as a **fallback over XPC** when libarchive cannot list the archive
    (for example 7z with encrypted headers, or multi-volume archives).
- **Encrypted archives**: the preview lists the entries with padlocks; clicking one opens a small
  password dialog (Quick Look itself cannot receive keystrokes — Finder claims them for type-select)
  and, once unlocked, that entry can be extracted.
- **Settings app**: theme, header, columns, entry limits and the fallback engine.

## Encrypted archives

Quick Look previews never get keyboard input (Finder claims the keys for type-select), so nothing is
asked automatically: browsing past encrypted archives never interrupts you.

- The preview lists the entries with padlocks. Clicking a locked entry (or the **Unlock…** button in
  the header) opens a small password dialog owned by pressViewer; typing works there.
- A wrong password brings the dialog back with a message and the listing stays locked.
- Once unlocked, encrypted entries lose their padlock and the folders you had expanded stay open.
- Archives whose headers are encrypted (no names visible) show a card with the same **Unlock…**
  button.
- The password is only used to read that archive; nothing is stored.

## Formats

zip, zipx, tar and its variants (gz, bz2, xz, lz, zst), 7z, rar, cab, cpio, iso, xar, xip, pkg,
ipsw, jar, war, apk, deb, rpm, epub, whl, lha… The exact list of UTIs lives in `code/project.yml`
(`QLSupportedContentTypes`).

## Requirements

- macOS 14 or later.
- Xcode (build only) and `xcodegen` (`brew install xcodegen`).

## Repository layout

```
code/    the Xcode project: sources, scripts, tests and fixtures
icon/    artwork: pressViewer.svg, the source of the app icon
Casks/   Homebrew cask, so this repository can be tapped directly
docs/    screenshots used by this README
```

## Install with Homebrew

```bash
brew tap atorresg/pressviewer https://github.com/atorresg/pressViewer
brew trust atorresg/pressviewer   # Homebrew asks you to trust third-party taps
brew install --cask pressviewer
```

Then open pressViewer once so macOS registers the Quick Look extensions (see *Usage*). The cask
removes the quarantine flag, because the app is signed ad-hoc rather than notarized.

## Install from source

```bash
cd code
./fetch-tools.sh   # downloads 7zz (fallback engine; recommended)
./build.sh         # generates the project, builds, ad-hoc signs, installs and registers the extensions
```

Options:

```bash
DEST=/Applications ./build.sh   # install in /Applications instead of ~/Applications
INSTALL=0 ./build.sh            # build only
```

After installing, **open pressViewer once** and check *System Settings → General → Login Items &
Extensions → Extensions → Quick Look* to make sure both extensions are enabled. To see thumbnails
in Finder: *View → View Options → Show icon previews*.

## Usage

- Select an archive in Finder and press the **space bar**.
- In the preview: the search button filters by name, another button expands/collapses everything,
  and the download icon on a row extracts that file or folder next to the archive. Clicking a
  column header sorts by name, size or date.
- The `pressViewer` app (in Applications) configures the theme, the header, the columns, the limits
  and the fallback engine.

## Architecture

| Target | Role |
|---|---|
| `pressViewer` | Host app with the settings window |
| `PreviewExtension` | Quick Look preview extension (view-based, `WKWebView` + self-contained HTML) |
| `ThumbnailExtension` | Finder thumbnail extension |
| `SevenZipXPC` | XPC service (inside `PreviewExtension.appex`) that runs `7zz` and extracts entries |
| `pvctl` | Command line helper for development |

```
code/
  Sources/
    App/          settings app (SwiftUI) and the app icon asset catalog
    CArchive/     minimal shim with the libarchive declarations we use
    Shared/       model, engines, tree, theme, settings, HTML and thumbnail rendering
    PreviewExtension/  ThumbnailExtension/  SevenZipXPC/  pvctl/
  scripts/make-icon.sh  regenerates the app icon from the SVG
  project.yml     source of truth for the Xcode project (xcodegen)
```

`code/project.yml` is the source of truth: `code/build.sh` runs `xcodegen generate` before building.

The preview extension is view-based (a `WKWebView` hosting the HTML) because a password dialog has to
be shown and the page has to be re-rendered. WebKit needs `com.apple.security.network.client` and
`com.apple.security.cs.allow-jit` in the extension entitlements; without them the WebContent process
crashes and the preview stays blank.

### Engines

1. `LibArchiveEngine` reads the headers with the libarchive that ships with macOS (3.7.4) in a
   single pass. Entry payloads are never read while listing; the only bytes read are one byte of
   the first encrypted entry, to tell a wrong password from a right one.
2. If that fails, `ArchiveReader` asks the XPC service for a listing; the service runs
   `7zz l -slt` and parses it (`SevenZipEngine`). For `tar.gz` and friends it uses a two-stage
   pipeline (`7zz x -so` → `7zz l -si -ttar -slt`).

### Shared settings

The app keeps its settings in `UserDefaults` and mirrors them into the **sandbox container** of each
extension:

```
~/Library/Containers/com.alex.pressViewer.PreviewExtension/Data/Library/Application Support/pressViewer/pressviewer-settings.json
~/Library/Containers/com.alex.pressViewer.ThumbnailExtension/Data/Library/Application Support/pressViewer/pressviewer-settings.json
```

That is the only place a sandboxed extension can read besides its own bundle: a sandboxed extension
**cannot** read the bundle of the app that contains it (the read fails with `Operation not
permitted`, and every setting silently falls back to its default). An app group would be the usual
answer, but it needs a real team and a provisioning profile, and ad-hoc signing cannot use one. The
host app is not sandboxed, so it can write into both containers.

Consequences worth knowing:

- Settings survive a reinstall: the mirrors live outside the app bundle, so `code/build.sh` no longer
  wipes them, and the app does not have to be opened again after installing.
- Nothing is written inside the app bundle any more, so its code signature stays valid
  (`codesign --verify --deep --strict`).
- Quick Look keeps extension processes alive between previews, so both extensions re-read the mirror
  on **every** request (`SharedSettings.Snapshot.capture(refresh: true)`). A change in the settings
  app therefore applies to the next file previewed, not to the next process.
- `pvctl` reads the preview extension's mirror, so the CLI renders what the preview would render
  (`--sort name|size|date` and `--desc` reproduce a column sort without opening Quick Look).
- Changing a setting that reaches the thumbnail (theme, header, sizes, rows, limits) regenerates the
  thumbnails Finder is showing, so the new look is visible right away. Finder only asks for a
  thumbnail again when the file changes, so the app purges the Quick Look cache and moves the
  modification date of the archives it rendered last, restoring it a moment later: the files end up
  exactly as they were.

## App icon

The icon lives in `icon/pressViewer.svg`. After editing it, regenerate the PNG sizes macOS
expects and rebuild:

```bash
code/scripts/make-icon.sh            # or: code/scripts/make-icon.sh path/to/other.svg
code/build.sh
```

## Releasing

```bash
cd code
./release.sh 0.2.0              # build, zip and print the sha256
PUBLISH=1 ./release.sh 0.2.0    # also create the GitHub release (needs gh, logged in)
./scripts/update-cask.sh 0.2.0  # update Casks/pressviewer.rb with the new version and checksum
```

Pushing a `v*` tag runs the same steps in GitHub Actions and publishes the release. The cask lives at
the repository root (`Casks/pressviewer.rb`) so the repository itself can be tapped; copy it to a
dedicated `homebrew-pressviewer` repository if you prefer the shorter
`brew install --cask atorresg/pressviewer/pressviewer` form.

## Development

```bash
code/.build/Build/Products/Release/pvctl engines
code/.build/Build/Products/Release/pvctl list archive.zip [--password <pw>]
code/.build/Build/Products/Release/pvctl list7z archive.zip [--password <pw>]   # force the 7zz engine
code/.build/Build/Products/Release/pvctl html archive.zip /tmp/out.html [--password <pw>]

# extension logs
/usr/bin/log show --predicate 'subsystem == "com.alex.pressViewer"' --info --last 5m
```

Test fixtures live in `code/tests/fixtures/` (`plain.zip`, `encrypted.zip`,
`encrypted-headers.7z`); the password for the encrypted ones is `pressviewer`.

To test thumbnails from the terminal you must use `qlmanage -t -x` (without `-x`, `qlmanage` hangs
on archives on macOS 27; that is a bug in the tool, not in the extension).

## Known limitations

- **Thumbnails without fallback**: thumbnails only use libarchive so they stay instant; if
  libarchive cannot open the archive, Finder shows the default icon.
- **Settings**: if the containers cannot be written, the extensions fall back to their defaults
  (the app tells you so).

## License

MIT (see [LICENSE](code/LICENSE)) and [THIRD_PARTY.md](code/THIRD_PARTY.md).

pressViewer is an independent implementation. It takes dotViewer (GPLv3) as a **design reference**
and MacRAR (MIT) and QLArchives (MIT) as **approach references**; it does not incorporate code from
any of them. If code from dotViewer is ever copied in, the project would have to move to GPLv3.
