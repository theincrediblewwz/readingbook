#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public struct PDFSavedReviewComparison: Sendable {
    public let png: Data
    public let textLayer: String?
    public let citation: KnowledgeCitation?
    public let difference: PDFReviewTextDifference?

    fileprivate init(png: Data, text: String?, citation: KnowledgeCitation?, review: PDFSavedReview) {
        self.png = png
        textLayer = citation?.quote ?? text
        self.citation = citation
        difference = textLayer.map { PDFReviewTextDifference(layer: $0, reviewed: review.transcription) }
    }
}

public struct PDFReviewTextDifference: Sendable {
    public let changes: Bool
    public let layer: IndexSet
    public let reviewed: IndexSet

    public init(layer: String, reviewed: String) {
        let original = layer.enumerated().filter { !$0.element.isWhitespace }
        let scan = reviewed.enumerated().filter { !$0.element.isWhitespace }
        let left = original.map(\.element), right = scan.map(\.element)
        changes = left != right
        var removed = IndexSet(), inserted = IndexSet()
        // Long crops still show both texts. Bound character alignment work.
        if changes, left.count + right.count <= 3_000 {
            for change in right.difference(from: left) {
                switch change {
                case .remove(let offset, _, _): removed.insert(original[offset].offset)
                case .insert(let offset, _, _): inserted.insert(scan[offset].offset)
                }
            }
        }
        self.layer = removed
        self.reviewed = inserted
    }
}

extension PDFQuoteReview {
    public static func prepareCrop(for target: PDFQuoteReviewTarget, in book: BookProject,
                                   file: URL, password: String? = nil) throws -> PDFQuoteReviewCrop {
        try Task.checkCancellation()
        guard contains(target, in: book) else { throw CancellationError() }
        return try quoteCrop(for: target, in: book, file: file, password: password)
    }

    public static func prepareSavedImage(for review: PDFSavedReview, in book: BookProject,
                                         file: URL, password: String? = nil) throws -> Data {
        guard saved(proofID: review.record.proofID, in: book) == review else { throw unavailableCrop }
        switch review.source {
        case .region(let region):
            return try prepareRegionCrop(region, in: book, file: file, password: password).png
        case .quote(let page, let link, let evidence):
            let target = PDFQuoteReviewTarget(messageID: "", bookID: book.id, sourceHash: book.sourceHash,
                page: page, proofID: review.record.proofID, evidence: evidence, sourceLink: link)
            return try quoteCrop(for: target, in: book, file: file, password: password).png
        }
    }

    public static func prepareSavedComparison(for review: PDFSavedReview, in book: BookProject,
                                              file: URL, password: String? = nil) throws -> PDFSavedReviewComparison {
        guard saved(proofID: review.record.proofID, in: book) == review else { throw unavailableCrop }
        let document = try openPDF(file, sourceHash: book.sourceHash, password: password)
        switch review.source {
        case .quote(let page, let link, let evidence):
            let target = PDFQuoteReviewTarget(messageID: "", bookID: book.id, sourceHash: book.sourceHash,
                page: page, proofID: review.record.proofID, evidence: evidence, sourceLink: link)
            let crop = try quoteCrop(for: target, in: book, document: document)
            let citation = target.layerCitation(in: book)
            return .init(png: crop.png, text: evidence.quote, citation: citation, review: review)
        case .region(let region):
            let crop = try prepareRegionCrop(region, sourceHash: book.sourceHash, in: document)
            let layer = try layerSelection(in: region, book: book, document: document)
            return .init(png: crop.png, text: layer?.text, citation: layer?.citation, review: review)
        }
    }

    private static func layerSelection(in region: PDFScanRegion, book: BookProject,
                                       document: PDFDocument) throws -> (text: String, citation: KnowledgeCitation?)? {
        guard let page = document.page(at: region.page - 1), let raw = page.pageRef, let geometry = PDFScanPageGeometry(raw),
              let native = page.string, native.utf8.count <= 2 * 1_024 * 1_024,
              let selection = page.selection(for: geometry.pdfBounds(of: region)), let selected = selection.string,
              selected.utf8.count <= ReadingExperienceRuntime.maximumAnchorQuoteBytes else { return nil }
        let text = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lines = selection.selectionsByLine(), pageText = native as NSString
        guard (1...64).contains(lines.count) else { return (text, nil) }
        var ranges: [NSRange] = []
        for line in lines {
            try Task.checkCancellation()
            guard let checked = NativePDFTextLine.ownedPhysicalLine(line, on: page, pageText: pageText) else { return (text, nil) }
            ranges += checked.text.ranges
        }
        guard let first = ranges.first, let last = ranges.last,
              zip(ranges, ranges.dropFirst()).allSatisfy({ NSMaxRange($0.0) <= $0.1.location }) else { return (text, nil) }
        // Confirm the segment between the measured bounds contains only the
        // selected text and separators before attaching a durable anchor.
        let range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        guard pageText.substring(with: range).split(whereSeparator: \.isWhitespace) == text.split(whereSeparator: \.isWhitespace) else {
            return (text, nil)
        }
        let units = book.units.filter { $0.page == region.page }.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        let source = try PDFImportedPageText(native: native, units: units)
        let citation = source?.anchor(forNativeRange: range, in: book).flatMap { try? KnowledgeCitation(anchor: $0, in: book) }
        return (text, citation)
    }

    public static func preparePagePreview(_ number: Int, in book: BookProject,
                                          file: URL, password: String? = nil) throws -> Data {
        let document = try openPDF(file, sourceHash: book.sourceHash, password: password)
        return try preparePagePreview(number, in: document)
    }

    static func preparePagePreview(_ number: Int, in document: PDFDocument) throws -> Data {
        guard number > 0, let page = document.page(at: number - 1)?.pageRef,
              let geometry = PDFScanPageGeometry(page) else { throw unavailableCrop }
        return try renderRegion(geometry.box, of: page, geometry: geometry, longestSide: 1_160)
    }

    public static func prepareRegionCrop(_ region: PDFScanRegion, in book: BookProject,
                                         file: URL, password: String? = nil) throws -> PDFQuoteReviewCrop {
        guard contains(region, in: book) else { throw unavailableCrop }
        let document = try openPDF(file, sourceHash: book.sourceHash, password: password)
        return try prepareRegionCrop(region, sourceHash: book.sourceHash, in: document)
    }

    static func prepareRegionCrop(_ region: PDFScanRegion, sourceHash: String,
                                  in document: PDFDocument) throws -> PDFQuoteReviewCrop {
        guard region.isValid else { throw unavailableCrop }
        guard let page = document.page(at: region.page - 1)?.pageRef,
              let geometry = PDFScanPageGeometry(page) else { throw unavailableCrop }
        let png = try renderRegion(geometry.displayBounds(region), of: page, geometry: geometry, longestSide: 2_048)
        return PDFQuoteReviewCrop(png: png, region: region, sourceHash: sourceHash)
    }

    private static func quoteCrop(for target: PDFQuoteReviewTarget, in book: BookProject,
                                  file: URL, password: String?) throws -> PDFQuoteReviewCrop {
        let document = try openPDF(file, sourceHash: target.sourceHash, password: password)
        return try quoteCrop(for: target, in: book, document: document)
    }

    private static func quoteCrop(for target: PDFQuoteReviewTarget, in book: BookProject,
                                  document: PDFDocument) throws -> PDFQuoteReviewCrop {
        guard let unit = book.units.first(where: { $0.id == target.evidence.unitID }),
              (unit.text as NSString).range(of: target.evidence.quote, options: .literal).location != NSNotFound else {
            throw unavailableCrop
        }
        guard target.page <= document.pageCount, let page = document.page(at: target.page - 1), let raw = page.pageRef,
              let text = page.string as NSString?, text.length <= 100_000,
              let range = nativeRange(for: target, text: text, in: book),
              NSMaxRange(range) <= page.numberOfCharacters,
              let selection = page.selection(for: range),
              let geometry = PDFScanPageGeometry(raw) else { throw unavailableCrop }

        let selectedLines = selection.selectionsByLine()
        guard (1...maximumLines).contains(selectedLines.count) else { throw unavailableCrop }

        var covered = IndexSet(), strips: [CGRect] = []
        for selected in selectedLines {
            guard let line = NativePDFTextLine.ownedPhysicalLine(selected, on: page, pageText: text) else { throw unavailableCrop }
            for span in line.text.ranges {
                let overlap = NSIntersectionRange(span, range)
                guard overlap.length > 0 else { continue }
                try appendStrips(for: overlap, text: text, on: page, transform: geometry.transform,
                                 within: geometry.box, to: &strips)
                covered.insert(integersIn: overlap.location..<NSMaxRange(overlap))
            }
        }
        // Some PDF text layers omit geometry or mark one PDFKit line across
        // columns. Send only the witnessed glyph runs, never a page fallback.
        guard !strips.isEmpty, strips.count <= maximumLines, (range.location..<NSMaxRange(range)).allSatisfy({
            covered.contains($0) || isSpacing(text.character(at: $0))
        }) else { throw unavailableCrop }
        return try PDFQuoteReviewCrop(png: renderStrips(strips, of: raw, geometry: geometry), target: target, lineCount: strips.count)
    }

    private static func openPDF(_ file: URL, sourceHash: String, password: String?) throws -> PDFDocument {
        try Task.checkCancellation()
        guard file.isFileURL else { throw unavailableCrop }
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
              (1...BookImporter.maximumSourceBytes).contains(size) else { throw unavailableCrop }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count == size, try BookImporter.sha256(data) == sourceHash,
              let document = PDFDocument(data: data) else {
            throw ReadingError.invalid("当前 PDF 与书库记录的原书版本不符。")
        }
        try BookImporter.unlockPDF(document, password: password)
        return document
    }

    private static var unavailableCrop: ReadingError {
        .invalid("这条引文在页图上的位置无法可靠确认。可以打开原页核对。")
    }

    private static func nativeRange(for target: PDFQuoteReviewTarget, text: NSString, in book: BookProject) -> NSRange? {
        let quote = target.evidence.quote
        if let range = NativeQuoteRangeMatcher.range(of: quote, in: text) { return range }
        guard let anchor = target.recordedAnchor(in: book) else { return nil }
        return NativeQuoteRangeMatcher.range(of: quote, prefix: anchor.prefix, suffix: anchor.suffix, in: text)
    }

    private static func isSpacing(_ code: UInt16) -> Bool {
        UnicodeScalar(code).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
    }

    private static func appendStrips(for range: NSRange, text: NSString, on page: PDFPage, transform: CGAffineTransform,
                                     within box: CGRect, to strips: inout [CGRect]) throws {
        var joined: CGRect?, last: CGRect?
        var index = range.location
        while index < NSMaxRange(range) {
            try Task.checkCancellation()
            let cluster = text.rangeOfComposedCharacterSequence(at: index)
            guard cluster.location == index, NSMaxRange(cluster) <= NSMaxRange(range) else { throw unavailableCrop }
            index = NSMaxRange(cluster)
            if (cluster.location..<index).allSatisfy({ isSpacing(text.character(at: $0)) }) { continue }
            // PDFKit can expose differing glyph and selection order on a
            // scanned text layer. Require the same text as the selection.
            guard let selection = page.selection(for: cluster), let selected = selection.string,
                  selected.utf8.elementsEqual(text.substring(with: cluster).utf8) else { throw unavailableCrop }
            let bounds = selection.bounds(for: page)
            let glyph = bounds.applying(transform).intersection(box)
            guard NativePDFTextLine.usable(glyph), glyph.height <= 100 else { throw unavailableCrop }
            if let previous = last, let current = joined {
                let gap = max(previous.minX - glyph.maxX, glyph.minX - previous.maxX)
                let verticalOverlap = min(previous.maxY, glyph.maxY) - max(previous.minY, glyph.minY)
                if gap > max(previous.height, glyph.height) * 2.4 || verticalOverlap < min(previous.height, glyph.height) * 0.35 {
                    strips.append(current)
                    guard strips.count < maximumLines else { throw unavailableCrop }
                    joined = glyph
                } else { joined = current.union(glyph) }
            } else { joined = glyph }
            last = glyph
        }
        if let joined { strips.append(joined) }
    }

    private static func renderRegion(_ rect: CGRect, of page: CGPDFPage, geometry: PDFScanPageGeometry,
                                     longestSide: CGFloat) throws -> Data {
        try Task.checkCancellation()
        guard NativePDFTextLine.usable(rect) else { throw unavailableCrop }
        let scale = min(12, longestSide / max(rect.width, rect.height))
        let content = rect.applying(CGAffineTransform(scaleX: scale, y: scale))
        let width = max(1, Int(ceil(content.width))), height = max(1, Int(ceil(content.height)))
        let context = try imageContext(width: width, height: height)
        // Keep the fractional edge of the chosen area, rather than showing
        // adjacent text from a pixel-rounded source rectangle.
        context.clip(to: CGRect(x: 0, y: CGFloat(height) - content.height, width: content.width, height: content.height))
        context.translateBy(x: -content.minX, y: CGFloat(height) - content.maxY)
        context.scaleBy(x: scale, y: scale)
        context.concatenate(geometry.transform)
        context.clip(to: geometry.crop)
        context.drawPDFPage(page)
        return try encodePNG(context, limit: 8 * 1024 * 1024)
    }

    private static func renderStrips(_ strips: [CGRect], of page: CGPDFPage, geometry: PDFScanPageGeometry) throws -> Data {
        let padded = strips.map { rect -> CGRect in
            rect.insetBy(dx: -min(6, max(1.5, rect.height * 0.45)),
                         dy: -min(3, max(0.9, rect.height * 0.17))).intersection(geometry.box)
        }
        guard let width = padded.map(\.width).max(), width > 0 else { throw unavailableCrop }
        let scale = min(10, 1480 / width)
        let enlarged = CGAffineTransform(scaleX: scale, y: scale)
        let rows = padded.map { $0.applying(enlarged).integral }
        let spacing = 18
        let pixelsWide = Int(rows.map(\.width).max() ?? 0)
        let pixelsHigh = rows.reduce(spacing * (rows.count - 1)) { $0 + Int($1.height) }
        guard (8...1490).contains(pixelsWide), (10...1_500).contains(pixelsHigh) else { throw unavailableCrop }
        let context = try imageContext(width: pixelsWide, height: pixelsHigh)
        var top = CGFloat(pixelsHigh)
        for row in rows {
            try Task.checkCancellation()
            let bottom = top - row.height
            context.saveGState()
            context.clip(to: CGRect(x: 0, y: bottom, width: row.width, height: row.height))
            context.translateBy(x: -row.minX, y: bottom - row.minY)
            context.concatenate(geometry.transform.concatenating(enlarged))
            context.clip(to: geometry.crop)
            context.drawPDFPage(page)
            context.restoreGState()
            top = bottom - CGFloat(spacing)
        }
        return try encodePNG(context, limit: 4 * 1024 * 1024)
    }

    private static func imageContext(width: Int, height: Int) throws -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw unavailableCrop }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        return context
    }

    private static func encodePNG(_ context: CGContext, limit: Int) throws -> Data {
        try Task.checkCancellation()
        guard let image = context.makeImage() else { throw unavailableCrop }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { throw unavailableCrop }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), png.length <= limit else { throw unavailableCrop }
        return png as Data
    }
}

public struct PDFScanPageGeometry {
    let crop: CGRect
    let box: CGRect
    let transform: CGAffineTransform

    public init?(_ page: CGPDFPage) {
        crop = page.getBoxRect(.cropBox)
        let rotation = ((Int(page.rotationAngle) % 360) + 360) % 360
        guard rotation.isMultiple(of: 90), NativePDFTextLine.usable(crop),
              crop.width <= 100_000, crop.height <= 100_000 else { return nil }
        let turned = rotation == 90 || rotation == 270
        box = CGRect(x: 0, y: 0, width: turned ? crop.height : crop.width, height: turned ? crop.width : crop.height)
        transform = page.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: true)
    }

    func displayBounds(_ region: PDFScanRegion) -> CGRect {
        let rect = region.normalizedBounds
        return CGRect(x: rect.minX * box.width, y: (1 - rect.maxY) * box.height,
                      width: rect.width * box.width, height: rect.height * box.height)
    }

    public func pdfBounds(of region: PDFScanRegion) -> CGRect {
        displayBounds(region).applying(transform.inverted())
    }

    func normalizedBounds(ofPDFRectangle rectangle: CGRect) -> CGRect {
        let rect = rectangle.applying(transform).intersection(box)
        return CGRect(x: rect.minX / box.width, y: 1 - rect.maxY / box.height,
                      width: rect.width / box.width, height: rect.height / box.height)
    }
}
#endif
