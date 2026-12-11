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
        let journal = SharedSettings.shared.companionFileURL(ThumbnailJournal.fileName)

        // Finder asks for 16×16 thumbnails of every file in a folder, and each of those requests
        // used to pay a full listing of the archive. At that size the rows cannot be read, so the
        // archive is only listed when a listing is already cached; otherwise the card is drawn from
        // the attributes of the file.
        let pixels = min(request.maximumSize.width, request.maximumSize.height) * request.scale
        if pixels <= ArchiveThumbnailRenderer.listingFreeCanvasLimit,
           ListingCache.lookup(url: url, settings: settings, allowFallback: false) == nil {
            let input = ArchiveThumbnailRenderer.makePlaceholderInput(
                url: url,
                settings: settings,
                palette: palette
            )
            logger.info("Thumbnail \(url.lastPathComponent, privacy: .public): placeholder at \(Int(pixels)) px, archive not listed")
            completionHandler(ArchiveThumbnailRenderer.makeReply(size: request.maximumSize, input: input), nil)
            // Finder keeps this icon until the file changes, so the host app needs to know which
            // archives are on screen to regenerate them when a setting changes.
            ThumbnailJournal.record(path: url.path, in: journal)
            return
        }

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
                ThumbnailJournal.record(path: url.path, in: journal)

            case .failure(let error):
                logger.error("Thumbnail failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                completionHandler(nil, error)
            }
        }
    }

}
