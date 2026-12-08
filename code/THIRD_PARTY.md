# Third party

## Bundled in the app

| Component | Use | License |
|---|---|---|
| **libarchive** (`/usr/lib/libarchive.2.dylib`, the one that ships with macOS) | Main engine for reading archives | BSD 2-Clause. Not redistributed: we link the system library and only declare the functions we use in `Sources/CArchive/pressviewer_libarchive.h`. |
| **7-Zip (`7zz`)** | Fallback engine, run by the XPC service | LGPL-2.1 (with the unRAR restriction) and BSD 3-Clause for some parts. `fetch-tools.sh` downloads the binary from [7-zip.org](https://www.7-zip.org) and it is copied together with its license (`7zip-license.txt`) inside the XPC service. |

## References (no code included)

| Project | License | What was taken |
|---|---|---|
| [dotViewer](https://github.com/stianlars1/dotViewer) | GPLv3 | Design reference: visual language of the header, thumbnails and preview. Own implementation. |
| [MacRAR](https://github.com/mstcvk/MacRAR) | MIT | Approach for the fallback engine: `7zz l -slt` and the two-stage pipeline for `tar.gz`. Own implementation. |
| [QLArchives](https://github.com/relikd/QLArchives) | MIT | List of UTIs (`QLSupportedContentTypes`) for archive formats. |

## Color palettes

The Atom One, GitHub, Xcode, Solarized, Tokyo Night and Blackout themes use the public colors of
those palettes.
