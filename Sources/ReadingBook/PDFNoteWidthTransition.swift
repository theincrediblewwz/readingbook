import AppKit
import PDFKit

/// Presents clipped source pages while PDFKit rasterizes the new fit width.
/// Only the visible union is rasterized and the animation moves those images.
@MainActor final class PDFNoteWidthTransition: NSView {
    struct Sheet {
        let page: PDFPage
        let frame: CGRect
    }

    private struct Tile {
        let page: PDFPage
        let fraction: CGRect
        let layer: CALayer
        let initial: CGRect
    }

    private var tiles: [Tile] = []

    init?(viewport: CGRect, before: [Sheet], after: [Sheet], background: NSColor, pixelScale: CGFloat) {
        let prior = Dictionary(before.map { (ObjectIdentifier($0.page), $0.frame) }, uniquingKeysWith: { first, _ in first })
        let changes = after.compactMap { sheet -> (Sheet, CGRect, CGRect)? in
            let old = prior[ObjectIdentifier(sheet.page)] ?? sheet.frame
            let portion = Self.portion(old, in: viewport).union(Self.portion(sheet.frame, in: viewport))
            guard !portion.isNull, !portion.isEmpty else { return nil }
            return (sheet, old, portion)
        }
        guard viewport.width > 1, viewport.height > 1, !changes.isEmpty, changes.count <= 8 else { return nil }
        super.init(frame: viewport)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = background.cgColor
        setAccessibilityElement(false)
        let pixelBudget = CGFloat(5_000_000 / changes.count)
        for (sheet, old, portion) in changes {
            let pageSize = CGSize(width: max(old.width, sheet.frame.width), height: max(old.height, sheet.frame.height))
            let slice = Self.rect(portion, in: CGRect(origin: .zero, size: pageSize))
            let scale = min(max(1, pixelScale), 4096 / max(slice.width, slice.height),
                            sqrt(pixelBudget / (slice.width * slice.height)))
            guard scale.isFinite, scale > 0, let canvas = CGContext(data: nil,
                    width: max(1, Int(ceil(slice.width * scale))), height: max(1, Int(ceil(slice.height * scale))),
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            let fullPage = CGRect(x: -slice.minX * scale, y: -slice.minY * scale,
                                  width: pageSize.width * scale, height: pageSize.height * scale)
            guard PDFPaperCurl.paintPrintedPage(sheet.page, in: fullPage, canvas: canvas), let image = canvas.makeImage() else { return nil }
            let picture = CALayer()
            picture.contents = image
            picture.contentsGravity = .resize
            picture.frame = Self.rect(portion, in: sheet.frame).offsetBy(dx: -viewport.minX, dy: -viewport.minY)
            layer?.addSublayer(picture)
            let start = Self.rect(portion, in: old).offsetBy(dx: -viewport.minX, dy: -viewport.minY)
            tiles.append(.init(page: sheet.page, fraction: portion, layer: picture, initial: start))
        }
    }

    required init?(coder: NSCoder) { return nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func animate(duration: TimeInterval) {
        guard duration > 0 else { return }
        for tile in tiles {
            let position = CABasicAnimation(keyPath: "position")
            position.fromValue = CGPoint(x: tile.initial.midX, y: tile.initial.midY)
            position.toValue = tile.layer.position
            position.duration = duration
            let bounds = CABasicAnimation(keyPath: "bounds")
            bounds.fromValue = CGRect(origin: .zero, size: tile.initial.size)
            bounds.toValue = tile.layer.bounds
            bounds.duration = duration
            let group = CAAnimationGroup()
            group.animations = [position, bounds]
            group.duration = duration
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            tile.layer.add(group, forKey: "note-width")
        }
    }

    var presentedSheets: [Sheet] {
        tiles.compactMap { tile in
            let rect = (tile.layer.presentation() ?? tile.layer).frame
            guard rect.width > 0, rect.height > 0 else { return nil }
            let width = rect.width / tile.fraction.width, height = rect.height / tile.fraction.height
            return Sheet(page: tile.page, frame: CGRect(x: frame.minX + rect.minX - tile.fraction.minX * width,
                y: frame.minY + rect.minY - tile.fraction.minY * height, width: width, height: height))
        }
    }

    private static func portion(_ page: CGRect, in viewport: CGRect) -> CGRect {
        let overlap = page.intersection(viewport)
        guard overlap.width > 0, overlap.height > 0, !overlap.isNull else { return .null }
        return CGRect(x: (overlap.minX - page.minX) / page.width, y: (overlap.minY - page.minY) / page.height,
                      width: overlap.width / page.width, height: overlap.height / page.height)
    }

    private static func rect(_ fraction: CGRect, in page: CGRect) -> CGRect {
        CGRect(x: page.minX + fraction.minX * page.width, y: page.minY + fraction.minY * page.height,
               width: fraction.width * page.width, height: fraction.height * page.height)
    }
}
