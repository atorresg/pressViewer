import AppKit
import QuickLookThumbnailing

extension NSColor {
    /// `#RRGGBB` / `#RRGGBBAA`
    convenience init?(pvHex hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6 || value.count == 8, let raw = UInt32(value, radix: 16) else { return nil }
        let hasAlpha = value.count == 8
        let r = CGFloat((raw >> (hasAlpha ? 24 : 16)) & 0xFF) / 255
        let g = CGFloat((raw >> (hasAlpha ? 16 : 8)) & 0xFF) / 255
        let b = CGFloat((raw >> (hasAlpha ? 8 : 0)) & 0xFF) / 255
        let a = hasAlpha ? CGFloat(raw & 0xFF) / 255 : 1
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }
}

/// Draws the Finder thumbnail: same visual language as the Quick Look preview.
enum ArchiveThumbnailRenderer {
    private static let logger = PVLog.logger("ThumbnailCanvas")

    struct Row {
        let name: String
        let depth: Int
        let isDirectory: Bool
        let size: String
        let isEncrypted: Bool
    }

    struct Input {
        let badge: String
        let meta: String
        let rows: [Row]
        let remainingRows: Int
        let palette: ThemePalette
        let showHeader: Bool
    }

    /// Canvas size, in pixels, below which the rows of the card cannot be read. Finder asks for
    /// 16×16 thumbnails of every file in a folder, and each of those requests used to pay a full
    /// listing of the archive (hundreds of milliseconds) to draw something illegible.
    static let listingFreeCanvasLimit: CGFloat = 128

    /// Card for a thumbnail that is too small to show rows: the format badge and the size of the
    /// archive on disk, which costs a `stat` instead of reading the archive.
    static func makePlaceholderInput(
        url: URL,
        settings: SharedSettings.Snapshot,
        palette: ThemePalette
    ) -> Input {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

        return Input(
            badge: ArchiveFormat.badge(for: url, listing: nil),
            meta: ArchiveFormatting.bytes(size),
            rows: [],
            remainingRows: 0,
            palette: palette,
            showHeader: settings.showHeader
        )
    }

    static func makeInput(
        listing: ArchiveListing,
        url: URL,
        settings: SharedSettings.Snapshot,
        palette: ThemePalette
    ) -> Input {
        let tree = ArchiveTree.build(entries: listing.visibleEntries)
        let flattened = ArchiveTree.flatten(tree)
        let visible = Array(flattened.prefix(settings.thumbnailRows))

        let rows = visible.map { node, depth in
            Row(
                name: node.name,
                depth: depth,
                isDirectory: node.isDirectory,
                size: settings.showSizes
                    ? ArchiveFormatting.bytes(node.isDirectory ? node.totalSize : (node.entry?.size ?? 0))
                    : "",
                isEncrypted: node.entry?.isEncrypted == true
            )
        }

        var metaParts = ["\(listing.fileCount) \(listing.fileCount == 1 ? "file" : "files")"]
        metaParts.append(ArchiveFormatting.bytes(listing.totalSize))

        return Input(
            badge: ArchiveFormat.badge(for: url, listing: listing),
            meta: metaParts.joined(separator: " • "),
            rows: rows,
            remainingRows: max(0, flattened.count - visible.count),
            palette: palette,
            showHeader: settings.showHeader
        )
    }

    static func makeReply(size: CGSize, input: Input) -> QLThumbnailReply {
        let reply = QLThumbnailReply(contextSize: size) { context in
            draw(in: context, size: size, input: input)
            return true
        }
        reply.extensionBadge = input.badge
        return reply
    }

    // MARK: - Drawing

    static func draw(in context: CGContext, size: CGSize, input: Input) {
        let palette = input.palette

        // Quick Look does not always hand us a context that matches `size`: in icon mode it renders
        // at 2x, so a thumbnail drawn against the declared size ends up in a corner. Measure the
        // real canvas and lay out against it.
        var canvas = context.boundingBoxOfClipPath
        if canvas.isEmpty || canvas.width < 1 || canvas.height < 1 {
            canvas = CGRect(origin: .zero, size: size)
        }

        context.saveGState()
        context.translateBy(x: canvas.minX, y: canvas.maxY)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer {
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
        }

        logger.info("canvas \(Int(canvas.width))x\(Int(canvas.height)) declarado \(Int(size.width))x\(Int(size.height))")
        let rect = CGRect(origin: .zero, size: canvas.size)
        // Everything below is authored for a 512 pt wide card and scaled to the real canvas.
        let scale = min(max(rect.width / 512.0, 0.3), 6.0)

        let padding = 8 * scale
        let cornerRadius = 6 * scale
        let headerHeight: CGFloat = input.showHeader ? 20 * scale : 0

        let background = NSColor(pvHex: palette.background) ?? .windowBackgroundColor
        let text = NSColor(pvHex: palette.text) ?? .labelColor
        let muted = NSColor(pvHex: palette.comment) ?? text.withAlphaComponent(0.6)
        let accent = NSColor(pvHex: palette.accent) ?? .systemBlue
        let folderColor = NSColor(pvHex: palette.function) ?? accent
        let headerColor = NSColor(pvHex: palette.header) ?? background
        let borderColor = muted.withAlphaComponent(0.18)
        let fileColor = text.blended(withFraction: 0.58, of: muted) ?? muted

        NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
        background.setFill()
        rect.fill()

        if input.showHeader {
            let headerRect = CGRect(x: 0, y: 0, width: rect.width, height: headerHeight)
            headerColor.setFill()
            headerRect.fill()

            let chipFont = NSFont.systemFont(ofSize: 9 * scale, weight: .semibold)
            let chipText = input.badge.uppercased()
            let chipAttributes: [NSAttributedString.Key: Any] = [
                .font: chipFont,
                .foregroundColor: accent
            ]
            let chipSize = chipText.size(withAttributes: chipAttributes)
            let chipPaddingX = 6 * scale
            let chipPaddingY = 2 * scale
            let chipHeight = chipSize.height + chipPaddingY * 2
            let chipWidth = min(chipSize.width + chipPaddingX * 2, rect.width - padding * 2)
            let chipRect = CGRect(x: padding, y: (headerHeight - chipHeight) / 2, width: chipWidth, height: chipHeight)

            accent.withAlphaComponent(palette.isDark ? 0.25 : 0.2).setFill()
            NSBezierPath(roundedRect: chipRect, xRadius: chipHeight / 2, yRadius: chipHeight / 2).fill()
            chipText.draw(
                at: CGPoint(x: chipRect.minX + chipPaddingX, y: chipRect.minY + chipPaddingY - 0.5 * scale),
                withAttributes: chipAttributes
            )

            let metaAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9 * scale),
                .foregroundColor: muted,
                .paragraphStyle: truncatingParagraphStyle
            ]
            let metaX = chipRect.maxX + 8 * scale
            let metaRect = CGRect(
                x: metaX,
                y: (headerHeight - 11 * scale) / 2,
                width: max(0, rect.width - metaX - padding),
                height: 12 * scale
            )
            input.meta.draw(in: metaRect, withAttributes: metaAttributes)
        }

        let contentTop = headerHeight + padding
        let contentHeight = rect.height - contentTop - padding
        guard contentHeight > 4 * scale, !input.rows.isEmpty else {
            if input.rows.isEmpty, contentHeight > 8 * scale {
                // No rows (the archive was not listed, or it is empty): a centred folder keeps the
                // card from looking blank.
                let side = min(contentHeight * 0.5, rect.width * 0.3)
                let iconRect = CGRect(
                    x: (rect.width - side) / 2,
                    y: contentTop + (contentHeight - side * 0.875) / 2,
                    width: side,
                    height: side * 0.875
                )
                drawFolderIcon(in: iconRect, color: folderColor)
            }
            strokeBorder(rect: rect, color: borderColor, radius: cornerRadius)
            return
        }

        let rowCount = input.rows.count + (input.remainingRows > 0 ? 1 : 0)
        let lineHeight = max(11 * scale, min(20 * scale, contentHeight / CGFloat(max(rowCount, 1))))
        let fontSize = max(6 * scale, min(13 * scale, lineHeight * 0.74))
        let nameFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let dirFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
        let sizeFont = NSFont.monospacedSystemFont(ofSize: max(5 * scale, fontSize - scale), weight: .regular)
        let sizeColumnWidth: CGFloat = input.rows.contains(where: { !$0.size.isEmpty }) ? 64 * scale : 0
        let iconWidth = 11 * scale
        let iconHeight = 11 * scale
        let indentStep = 12 * scale

        var y = contentTop
        for row in input.rows {
            guard y + lineHeight <= rect.height - padding + 1 else { break }
            let indent = CGFloat(row.depth) * indentStep
            let iconX = padding + indent
            let iconRect = CGRect(
                x: iconX,
                y: y + (lineHeight - iconHeight) / 2,
                width: iconWidth,
                height: iconHeight
            )

            if row.isDirectory {
                drawFolderIcon(in: iconRect, color: folderColor)
            } else {
                drawFileIcon(in: iconRect, color: fileColor, lineWidth: max(1, scale))
            }

            let nameX = iconRect.maxX + 5 * scale
            let nameWidth = rect.width - nameX - padding - sizeColumnWidth - (sizeColumnWidth > 0 ? 6 * scale : 0)
            if nameWidth > 8 * scale {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: row.isDirectory ? dirFont : nameFont,
                    .foregroundColor: row.isDirectory ? folderColor : text,
                    .paragraphStyle: truncatingParagraphStyle
                ]
                let label = row.isEncrypted ? "🔒 " + row.name : row.name
                label.draw(
                    in: CGRect(x: nameX, y: y + (lineHeight - fontSize * 1.25) / 2, width: nameWidth, height: lineHeight),
                    withAttributes: attributes
                )
            }

            if sizeColumnWidth > 0, !row.size.isEmpty {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: sizeFont,
                    .foregroundColor: muted,
                    .paragraphStyle: rightAlignedParagraphStyle
                ]
                row.size.draw(
                    in: CGRect(
                        x: rect.width - padding - sizeColumnWidth,
                        y: y + (lineHeight - fontSize * 1.25) / 2,
                        width: sizeColumnWidth,
                        height: lineHeight
                    ),
                    withAttributes: attributes
                )
            }

            y += lineHeight
        }

        if input.remainingRows > 0, y + lineHeight <= rect.height - padding + 1 {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: sizeFont,
                .foregroundColor: muted,
                .paragraphStyle: truncatingParagraphStyle
            ]
            "… and \(input.remainingRows) more".draw(
                in: CGRect(x: padding, y: y + (lineHeight - fontSize * 1.25) / 2, width: rect.width - padding * 2, height: lineHeight),
                withAttributes: attributes
            )
        }

        strokeBorder(rect: rect, color: borderColor, radius: cornerRadius)
    }

    // MARK: - Row icons

    /// The preview draws its row icons as inline SVG (`RowIcon` in `PreviewHTMLBuilder.swift`); the
    /// thumbnail draws the same glyphs with AppKit, in the coordinates of those SVG view boxes.
    private static func iconTransform(viewBox: CGSize, in rect: CGRect) -> AffineTransform {
        let fit = min(rect.width / viewBox.width, rect.height / viewBox.height)
        var transform = AffineTransform()
        transform.translate(x: rect.minX + (rect.width - viewBox.width * fit) / 2, y: rect.minY + (rect.height - viewBox.height * fit) / 2)
        transform.scale(x: fit, y: fit)
        return transform
    }

    /// Two-tone folder: the tab and the back at 45%, the front panel at full colour.
    private static func drawFolderIcon(in rect: CGRect, color: NSColor) {
        let transform = iconTransform(viewBox: CGSize(width: 16, height: 14), in: rect)

        let back = NSBezierPath()
        back.append(NSBezierPath(roundedRect: CGRect(x: 1.6, y: 3.26, width: 12.8, height: 9.48), xRadius: 1.5, yRadius: 1.5))
        back.append(NSBezierPath(roundedRect: CGRect(x: 1.6, y: 1.6, width: 5.9, height: 3.4), xRadius: 1.4, yRadius: 1.4))
        back.transform(using: transform)
        color.withAlphaComponent(0.45).setFill()
        back.fill()

        let front = NSBezierPath(roundedRect: CGRect(x: 1.6, y: 6.1, width: 12.8, height: 6.64), xRadius: 1.5, yRadius: 1.5)
        front.transform(using: transform)
        color.setFill()
        front.fill()
    }

    /// Document with a folded corner and two text lines.
    private static func drawFileIcon(in rect: CGRect, color: NSColor, lineWidth: CGFloat) {
        let transform = iconTransform(viewBox: CGSize(width: 16, height: 18), in: rect)

        let body = NSBezierPath()
        body.move(to: CGPoint(x: 4.4, y: 1.7))
        body.line(to: CGPoint(x: 8.8, y: 1.7))
        body.line(to: CGPoint(x: 12.7, y: 5.6))
        body.line(to: CGPoint(x: 12.7, y: 14.8))
        body.curve(to: CGPoint(x: 11.2, y: 16.3), controlPoint1: CGPoint(x: 12.7, y: 15.63), controlPoint2: CGPoint(x: 12.03, y: 16.3))
        body.line(to: CGPoint(x: 4.4, y: 16.3))
        body.curve(to: CGPoint(x: 2.9, y: 14.8), controlPoint1: CGPoint(x: 3.57, y: 16.3), controlPoint2: CGPoint(x: 2.9, y: 15.63))
        body.line(to: CGPoint(x: 2.9, y: 3.2))
        body.curve(to: CGPoint(x: 4.4, y: 1.7), controlPoint1: CGPoint(x: 2.9, y: 2.37), controlPoint2: CGPoint(x: 3.57, y: 1.7))
        body.close()
        body.transform(using: transform)
        color.withAlphaComponent(0.18).setFill()
        body.fill()
        color.setStroke()
        body.lineWidth = lineWidth
        body.lineJoinStyle = .round
        body.stroke()

        let fold = NSBezierPath()
        fold.move(to: CGPoint(x: 8.8, y: 1.8))
        fold.line(to: CGPoint(x: 8.8, y: 5.6))
        fold.line(to: CGPoint(x: 12.6, y: 5.6))
        fold.close()
        fold.transform(using: transform)
        color.setFill()
        fold.fill()

        let lines = NSBezierPath()
        lines.move(to: CGPoint(x: 5.3, y: 9.6))
        lines.line(to: CGPoint(x: 10.7, y: 9.6))
        lines.move(to: CGPoint(x: 5.3, y: 12.4))
        lines.line(to: CGPoint(x: 10.7, y: 12.4))
        lines.transform(using: transform)
        color.setStroke()
        lines.lineWidth = lineWidth
        lines.lineCapStyle = .round
        lines.stroke()
    }

    // MARK: - Helpers

    private static var truncatingParagraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }

    private static var rightAlignedParagraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        style.lineBreakMode = .byTruncatingTail
        return style
    }

    private static func strokeBorder(rect: CGRect, color: NSColor, radius: CGFloat) {
        color.setStroke()
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        path.lineWidth = 1
        path.stroke()
    }
}
