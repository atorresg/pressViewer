import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Small JPEG thumbnails for the grid view. The extension downscales entries itself so the page
/// only ever receives a few kilobytes per image.
enum ThumbnailCollector {
    /// Largest side of a generated thumbnail, in pixels.
    static let maxPixel = 256
    /// Entries bigger than this are not worth decoding for a thumbnail.
    static let maxEntryBytes = 12 * 1024 * 1024

    static func thumbnail(from data: Data, maxPixel: Int = ThumbnailCollector.maxPixel) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            encoded,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }

        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return encoded as Data
    }

    /// Reads the requested entries in a single pass and returns their thumbnails. Each entry is
    /// reduced to a small JPEG as soon as it is read, so peak memory is one image, not all of them.
    static func collect(
        url: URL,
        paths: [String],
        password: String?,
        maxCount: Int = 400
    ) -> [String: Data] {
        guard !paths.isEmpty else { return [:] }

        let wanted = Set(paths.prefix(maxCount))
        var thumbnails: [String: Data] = [:]

        try? LibArchiveEngine().forEachEntry(
            url: url,
            paths: wanted,
            password: password,
            maxBytesPerEntry: maxEntryBytes
        ) { path, data in
            if let thumbnail = thumbnail(from: data) {
                thumbnails[path] = thumbnail
            }
        }

        return thumbnails
    }
}
