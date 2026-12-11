import AppKit
import QuickLookThumbnailing

/// Finder thumbnails: a compact tree with the same look as the preview.
final class ThumbnailProvider: QLThumbnailProvider {
    private let logger = PVLog.logger("Thumbnail")

    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ completionHandler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let url = request.fileURL
        logger.info("Request max \(Int(request.maximumSize.width))x\(Int(request.maximumSize.height)) min \(Int(request.minimumSize.width))x\(Int(request.minimumSize.height)) scale \(request.scale, format: .fixed(precision: 2))")
        let settings = SharedSettings.Snapshot.capture(refresh: true)
        let palette = ThemePalette.palette(for: settings.theme, systemIsDark: SystemAppearance.isDark())

        Task {
            switch await ArchiveReader.list(url: url, settings: settings, allowFallback: false) {
            case .success(let listing):
                let input = ArchiveThumbnailRenderer.makeInput(
                    listing: listing,
                    url: url,
                    settings: settings,
                    palette: palette
                )
                let size = request.maximumSize
                logger.info("Thumbnail \(url.lastPathComponent, privacy: .public): \(listing.fileCount) files via \(listing.engine.rawValue, privacy: .public)")
                completionHandler(ArchiveThumbnailRenderer.makeReply(size: size, input: input), nil)
                // Finder keeps this icon until the file changes, so the host app needs to know which
                // archives are on screen to regenerate them when a setting changes.
                ThumbnailJournal.record(
                    path: url.path,
                    in: SharedSettings.shared.companionFileURL(ThumbnailJournal.fileName)
                )

            case .failure(let error):
                logger.error("Thumbnail failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                completionHandler(nil, error)
            }
        }
    }

}
