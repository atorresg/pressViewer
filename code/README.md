# pressViewer

An archive viewer for macOS: **Finder thumbnails** and a **space-bar Quick Look preview**, using the
same visual language as [dotViewer](https://github.com/stianlars1/dotViewer). It lets you see what
is inside a `.zip`, `.rar`, `.7z`, `.tar.gz`… without opening or extracting it.

## What it does

- **Finder thumbnails** (thumbnail extension): a header with the format, file count and total size,
  plus a summary of the tree. dotViewer-style, with light/dark themes.
- **Quick Look preview**: the full folder tree, sizes, dates, padlocks on encrypted entries, search
  by name, expand/collapse all, and copy the listing. A **LIST / GRID** switch in the header turns
  the preview into a folder browser: the grid shows only the contents of the current folder (folders
  to open, files with thumbnails) with breadcrumbs to go back up.
- **Sort by column**: click **Name**, **Size** or **Date** in the header of the list (or the small
  *Sort by* control in the grid) to order every folder; click again to reverse. Folders always stay
  on top, entries without a date go last, and the order chosen stays for the rest of the Quick Look
  session.
- **Peek**: click a text or image file inside the archive to see its contents without extracting it,
  and move between the files of the same folder with the previous/next arrows (disabled on the first
  and last file).
- **Extract a single entry**: the icon next to the eye extracts just that file or folder next to the
  archive, never overwriting an existing item (a numeric suffix is added instead). The preview panel
  has the same action next to the navigation arrows.
- **Two engines**:
  - The system `libarchive` (fast, no subprocess) for most formats.
  - `7zz` (official 7-Zip) as a **fallback over XPC** when libarchive cannot list the archive
    (for example 7z with encrypted headers, or multi-volume archives).
- **Encrypted archives**: the preview lists the entries with padlocks; clicking one opens a small
  password dialog (Quick Look itself cannot receive keystrokes — Finder claims them for type-select)
  and, once unlocked, that entry opens immediately.
- **Settings app**: theme, default view (list or grid), header, columns, entry limits, peek and the
  fallback engine.

## Encrypted archives

Quick Look previews never get keyboard input (Finder claims the keys for type-select), so nothing is
asked automatically: browsing past encrypted archives never interrupts you.

- The preview lists the entries with padlocks. Clicking a locked entry (or the **Unlock…** button in
  the header) opens a small password dialog owned by pressViewer; typing works there.
- A wrong password brings the dialog back with a message and the listing stays locked.
- Once unlocked, encrypted entries lose their padlock, the folders you had expanded stay open, and
  the entry you clicked opens right away — no second click on the same file.
- The clicked entry is read on demand, so it is always available even in archives with thousands of
  entries (inline payloads are capped by a global budget). Any other file is read the same way when
  you click it or navigate to it with the arrows.
- Archives whose headers are encrypted (no names visible) show a card with the same **Unlock…**
  button.
- The password is only used to read that archive; nothing is stored.

## Formats

zip, zipx, tar and its variants (gz, bz2, xz, lz, zst), 7z, rar, cab, cpio, iso, xar, xip, pkg,
ipsw, jar, war, apk, deb, rpm, epub, whl, lha… The exact list of UTIs lives in `project.yml`
(`QLSupportedContentTypes`).

## Requirements

- macOS 14 or later.
- Xcode (build only) and `xcodegen` (`brew install xcodegen`).

## Repository layout

```
code/    the project (this folder)
icon/    artwork: pressViewer.svg, the source of the app icon
Casks/   Homebrew cask, so this repository can be tapped directly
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
  another copies the listing, and clicking a row with the eye icon shows that file without
  extracting it. Clicking a column header sorts by name, size or date.
- The `pressViewer` app (in Applications) configures the theme, the default view every preview
  opens with (list or grid), columns, limits and the fallback engine. Every file starts with that
  view; the LIST / GRID switch in the preview only changes the file currently open.

## Architecture

| Target | Role |
|---|---|
| `pressViewer` | Host app with the settings window |
| `PreviewExtension` | Quick Look preview extension (view-based, `WKWebView` + self-contained HTML) |
| `ThumbnailExtension` | Finder thumbnail extension |
| `SevenZipXPC` | XPC service (inside `PreviewExtension.appex`) that runs `7zz` and extracts entries |
| `pvctl` | Command line helper for development |

```
Sources/
  App/          settings app (SwiftUI) and the app icon asset catalog
  CArchive/     minimal shim with the libarchive declarations we use
  Shared/       model, engines, tree, theme, settings, HTML and thumbnail rendering
  PreviewExtension/  ThumbnailExtension/  SevenZipXPC/  pvctl/
scripts/make-icon.sh  regenerates the app icon from the SVG
project.yml     source of truth for the Xcode project (xcodegen)
```

`project.yml` is the source of truth: `build.sh` runs `xcodegen generate` before building.

The preview extension is view-based (a `WKWebView` hosting the HTML) because a password dialog has to
be shown and the page has to be re-rendered. WebKit needs `com.apple.security.network.client` and
`com.apple.security.cs.allow-jit` in the extension entitlements; without them the WebContent process
crashes and the preview stays blank.

### Engines

1. `LibArchiveEngine` reads the headers with the libarchive that ships with macOS (3.7.4) in a
   single pass, and while doing so stores the contents of small text and image entries for peek.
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

- Settings survive a reinstall: the mirrors live outside the app bundle, so `./build.sh` no longer
  wipes them, and the app does not have to be opened again after installing.
- Nothing is written inside the app bundle any more, so its code signature stays valid
  (`codesign --verify --deep --strict`).
- Quick Look keeps extension processes alive between previews, so both extensions re-read the mirror
  on **every** request (`SharedSettings.Snapshot.capture(refresh: true)`). A change in the settings
  app therefore applies to the next file previewed, not to the next process.
- `pvctl` reads the preview extension's mirror, so the CLI renders what the preview would render
  (`--sort name|size|date` and `--desc` reproduce a column sort without opening Quick Look).

## App icon

The icon lives in `../icon/pressViewer.svg`. After editing it, regenerate the PNG sizes macOS
expects and rebuild:

```bash
./scripts/make-icon.sh            # or: ./scripts/make-icon.sh path/to/other.svg
./build.sh
```

## Releasing

```bash
cd code
./release.sh 0.2.0              # build, zip and print the sha256
PUBLISH=1 ./release.sh 0.2.0    # also create the GitHub release (needs gh, logged in)
./scripts/update-cask.sh 0.2.0  # update ../Casks/pressviewer.rb with the new version and checksum
```

Pushing a `v*` tag runs the same steps in GitHub Actions and publishes the release. The cask lives at
the repository root (`Casks/pressviewer.rb`) so the repository itself can be tapped; copy it to a
dedicated `homebrew-pressviewer` repository if you prefer the shorter
`brew install --cask atorresg/pressviewer/pressviewer` form.

## Development

```bash
.build/Build/Products/Release/pvctl engines
.build/Build/Products/Release/pvctl list archive.zip [--password <pw>]
.build/Build/Products/Release/pvctl list7z archive.zip [--password <pw>]   # force the 7zz engine
.build/Build/Products/Release/pvctl html archive.zip /tmp/out.html [--password <pw>] [--open <entry>]

# extension logs
/usr/bin/log show --predicate 'subsystem == "com.alex.pressViewer"' --info --last 5m
```

Test fixtures live in `tests/fixtures/` (`plain.zip`, `encrypted.zip`,
`encrypted-headers.7z`); the password for the encrypted ones is `pressviewer`.

To test thumbnails from the terminal you must use `qlmanage -t -x` (without `-x`, `qlmanage` hangs
on archives on macOS 27; that is a bug in the tool, not in the extension).

## Known limitations

- **Peek with 7zz**: when the listing comes from the fallback engine (for example a 7z with
  encrypted headers), peek is not available — only the listing is.
- **Thumbnails without fallback**: thumbnails only use libarchive so they stay instant; if
  libarchive cannot open the archive, Finder shows the default icon.
- **Settings**: if the containers cannot be written, the extensions fall back to their defaults
  (the app tells you so).

## License

MIT (see [LICENSE](LICENSE)) and [THIRD_PARTY.md](THIRD_PARTY.md).

pressViewer is an independent implementation. It takes dotViewer (GPLv3) as a **design reference**
and MacRAR (MIT) and QLArchives (MIT) as **approach references**; it does not incorporate code from
any of them. If code from dotViewer is ever copied in, the project would have to move to GPLv3.
