#if os(macOS)
import CoreGraphics
import Foundation
import PDFKit
import Vision

/// Adds provenance to exact answer citations. The PDF, extracted units and
/// citation destinations remain the source of record.
public enum PDFQuoteVisualReview {
    private enum Status {
        case scan, pending, difference(original: String, visual: String)

        var label: String {
            switch self {
            case .scan: return " · 扫描转录"
            case .pending: return PDFQuoteReview.pendingLabel
            case .difference(let original, let visual):
                return PDFQuoteReview.pendingLabel + "，页图辨识「\(original) → \(visual)」"
            }
        }
    }

    public static func annotate(_ answer: ChatMessage, in project: BookProject, sourceURL: URL,
                                password: String? = nil) throws -> String {
        let content = answer.content
        guard answer.role == "assistant", sourceURL.isFileURL, sourceURL.pathExtension.lowercased() == "pdf",
              !answer.evidence.isEmpty, content.contains("?quote=") else { return content }
        let admitted = Set(answer.evidence)
        let bytes = Array(content.utf8)
        let links = MarkdownReferenceLinks.unitLinks(content, bookID: project.id).compactMap { link -> (MarkdownReferenceLinks.UnitLink, Evidence)? in
            let label = String(decoding: bytes[link.label], as: UTF8.self)
            guard let quote = link.quote, !quote.isEmpty,
                  !label.contains(PDFQuoteReview.reviewedLabel), !label.contains(PDFQuoteReview.partialLabel) else { return nil }
            let evidence = Evidence(unitID: link.unitID, quote: quote)
            return admitted.contains(evidence) ? (link, evidence) : nil
        }
        guard !links.isEmpty else { return content }
        let access = sourceURL.startAccessingSecurityScopedResource()
        defer { if access { sourceURL.stopAccessingSecurityScopedResource() } }
        let values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
              (1...BookImporter.maximumSourceBytes).contains(size) else { return content }
        let data = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
        guard data.count == size, try BookImporter.sha256(data) == project.sourceHash,
              let document = PDFDocument(data: data) else { return content }
        try BookImporter.unlockPDF(document, password: password)
        guard document.pageCount > 0 else { return content }

        let ids = Set(links.map { $0.1.unitID })
        let units = Dictionary(project.units.filter { ids.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let transcribedIDs = Set((project.ocrPages ?? []).flatMap(\.unitIDs))
        var scannedPages: [Int: Bool] = [:], statuses: [Evidence: Status] = [:]
        var imageChecks = 0, edits: [(offset: Int, label: String)] = []
        for (link, evidence) in links {
            try Task.checkCancellation()
            guard let unit = units[evidence.unitID], let pageNumber = unit.page,
                  (1...document.pageCount).contains(pageNumber), evidence.quote.utf8.count <= 1440,
                  NativeQuoteRangeMatcher.range(of: evidence.quote, in: unit.text as NSString) != nil,
                  let page = document.page(at: pageNumber - 1), let raw = page.pageRef else { continue }
            let label = String(decoding: bytes[link.label], as: UTF8.self)
            guard !label.contains(" · 扫描转录") else { continue }
            let status: Status
            if let previous = statuses[evidence] {
                status = previous
            } else if transcribedIDs.contains(unit.id) {
                status = .pending
            } else {
                if scannedPages[pageNumber] == nil, scannedPages.count < 8 {
                    scannedPages[pageNumber] = hasHiddenTextLayer(raw)
                }
                guard scannedPages[pageNumber] == true else { continue }
                if imageChecks < 4, evidence.quote.count <= 300 {
                    imageChecks += 1
                    status = try compare(evidence.quote, on: page, raw: raw)
                } else {
                    status = .pending
                }
            }
            statuses[evidence] = status
            edits.append((link.label.upperBound, status.label))
        }
        guard !edits.isEmpty else { return content }
        var result = [UInt8](), cursor = 0
        for edit in edits {
            result.append(contentsOf: bytes[cursor..<edit.offset])
            result.append(contentsOf: edit.label.utf8)
            cursor = edit.offset
        }
        result.append(contentsOf: bytes[cursor...])
        return String(decoding: result, as: UTF8.self)
    }

    private static func compare(_ quote: String, on page: PDFPage, raw: CGPDFPage) throws -> Status {
        guard let text = page.string as NSString?, text.length <= 50_000,
              let range = NativeQuoteRangeMatcher.range(of: quote, in: text) else { return .pending }
        var cursor = range.location, confirmed = true
        var difference: (original: String, visual: String)?
        for _ in 0..<3 where cursor < NSMaxRange(range) {
            try Task.checkCancellation()
            let lineRange = text.lineRange(for: NSRange(location: cursor, length: 0))
            cursor = NSMaxRange(lineRange)
            let line = text.substring(with: lineRange)
            let overlap = NSIntersectionRange(range, lineRange)
            let quoted = NSRange(location: overlap.location - lineRange.location, length: overlap.length)
            guard !words(in: line, overlapping: quoted).isEmpty else { continue }
            guard line.utf8.count <= 500, let selection = page.selection(for: lineRange) else { return .pending }
            let rect = selection.bounds(for: page)
            let readings = try [(1024.0, false), (1440.0, true)].compactMap { width, languageCorrection in
                try Task.checkCancellation()
                return recognize(raw, around: rect, width: width, languageCorrection: languageCorrection)
            }
            let readingsOfQuote = readings.compactMap { alignedWords(from: $0, with: line, quoted: quoted) }
            guard readingsOfQuote.count == 2, readingsOfQuote[0] == readingsOfQuote[1] else {
                confirmed = false
                continue
            }
            let layerWords = words(in: line, overlapping: quoted)
            let alternatives = zip(layerWords, readingsOfQuote[0]).filter { $0.0 != $0.1 }
            guard alternatives.count <= 1, alternatives.isEmpty || difference == nil else { return .pending }
            if let (original, visual) = alternatives.first { difference = (original, visual) }
        }
        guard cursor >= NSMaxRange(range) else { return .pending }
        if let difference { return .difference(original: difference.original, visual: difference.visual) }
        return confirmed ? .scan : .pending
    }

    private static let wordPattern = try! NSRegularExpression(
        pattern: #"[\p{Han}\p{Hiragana}\p{Katakana}]|(?:(?![\p{Han}\p{Hiragana}\p{Katakana}])[\p{L}\p{N}\p{M}])+"#
    )

    private static func words(in line: String, overlapping range: NSRange) -> [String] {
        wordMatches(line).filter { NSIntersectionRange($0.range, range).length > 0 }.map(\.text)
    }

    private static func wordMatches(_ line: String) -> [(range: NSRange, text: String)] {
        let string = line as NSString
        return wordPattern.matches(in: line, range: NSRange(location: 0, length: string.length)).map {
            ($0.range, string.substring(with: $0.range))
        }
    }

    /// Compare the same physical line. Agreement of two readings plus matching
    /// neighboring words can identify a short substitution, not a new quote.
    static func alignedWords(from visual: String, with layer: String, quoted: NSRange) -> [String]? {
        let words = wordMatches(layer), read = wordMatches(visual).map(\.text)
        guard words.count == read.count else { return nil }
        let target = words.indices.filter { NSIntersectionRange(words[$0].range, quoted).length > 0 }
        guard let first = target.first, let last = target.last else { return nil }
        let differences = target.filter { words[$0].text != read[$0] }
        guard differences.count <= 1 else { return nil }
        if let index = differences.first {
            let original = words[index], alternative = read[index]
            guard original.range.location >= quoted.location, NSMaxRange(original.range) <= NSMaxRange(quoted),
                  (1...24).contains(original.text.count), (1...24).contains(alternative.count),
                  original.text.allSatisfy(\.isLetter), alternative.allSatisfy(\.isLetter) else { return nil }
            let before = (0..<index).reversed().prefix { words[$0].text == read[$0] }.count
            let after = ((index + 1)..<words.count).prefix { words[$0].text == read[$0] }.count
            guard before + after >= 3, index == 0 || before > 0, index == words.count - 1 || after > 0 else { return nil }
        }
        return Array(read[first...last])
    }

    private static func recognize(_ page: CGPDFPage, around rect: CGRect, width: CGFloat, languageCorrection: Bool) -> String? {
        let crop = page.getBoxRect(.cropBox)
        let rotation = ((Int(page.rotationAngle) % 360) + 360) % 360
        let rotated = rotation == 90 || rotation == 270
        guard rotation.isMultiple(of: 90), !crop.isEmpty, !rect.isEmpty,
              crop.width.isFinite, crop.height.isFinite, crop.width <= 100_000, crop.height <= 100_000 else { return nil }
        let logical = CGRect(x: 0, y: 0, width: rotated ? crop.height : crop.width, height: rotated ? crop.width : crop.height)
        let transform = page.getDrawingTransform(.cropBox, rect: logical, rotate: 0, preserveAspectRatio: true)
        let line = rect.applying(transform)
        guard line.width.isFinite, line.height.isFinite, line.width >= 4, line.height > 0,
              line.width > line.height else { return nil }
        let scale = min(12, width / line.width)
        let enlarged = CGAffineTransform(scaleX: scale, y: scale)
        let frame = line.applying(enlarged).insetBy(dx: -7, dy: -6).intersection(logical.applying(enlarged)).integral
        guard frame.width.isFinite, frame.height.isFinite, (16...1456).contains(frame.width), (12...240).contains(frame.height),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8,
                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: frame.size))
        context.translateBy(x: -frame.minX, y: -frame.minY)
        context.concatenate(transform.concatenating(enlarged))
        context.clip(to: crop)
        context.drawPDFPage(page)
        guard let raster = context.makeImage() else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = languageCorrection
        do { try VNImageRequestHandler(cgImage: raster).perform([request]) }
        catch { return nil }
        guard let lines = request.results, lines.count == 1,
              let candidate = lines[0].topCandidates(1).first, candidate.confidence >= 0.7 else { return nil }
        return candidate.string
    }

    private final class TextPainting {
        var mode: CGPDFInteger = 0
        var saved: [CGPDFInteger] = []
        var hidden = 0, visible = 0
    }

    private static func hasHiddenTextLayer(_ page: CGPDFPage) -> Bool {
        guard let operators = CGPDFOperatorTableCreate() else { return false }
        defer { CGPDFOperatorTableRelease(operators) }
        CGPDFOperatorTableSetCallback(operators, "Tr") { scanner, info in
            guard let info else { return }
            var mode: CGPDFInteger = 0
            if CGPDFScannerPopInteger(scanner, &mode) { Unmanaged<TextPainting>.fromOpaque(info).takeUnretainedValue().mode = mode }
        }
        CGPDFOperatorTableSetCallback(operators, "q") { _, info in
            guard let info else { return }
            let state = Unmanaged<TextPainting>.fromOpaque(info).takeUnretainedValue()
            state.saved.append(state.mode)
        }
        CGPDFOperatorTableSetCallback(operators, "Q") { _, info in
            guard let info else { return }
            let state = Unmanaged<TextPainting>.fromOpaque(info).takeUnretainedValue()
            if let mode = state.saved.popLast() { state.mode = mode }
        }
        let paint: CGPDFOperatorCallback = { _, info in
            guard let info else { return }
            let state = Unmanaged<TextPainting>.fromOpaque(info).takeUnretainedValue()
            if state.mode == 3 || state.mode == 7 { state.hidden += 1 } else { state.visible += 1 }
        }
        for name in ["Tj", "TJ", "'", "\""] { CGPDFOperatorTableSetCallback(operators, name, paint) }
        let state = TextPainting()
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, operators, Unmanaged.passUnretained(state).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        return CGPDFScannerScan(scanner) && state.hidden > 0 && state.visible == 0
    }
}
#endif
