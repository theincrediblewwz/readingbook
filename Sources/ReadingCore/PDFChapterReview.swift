import Foundation

public struct PDFChapterReviewTarget: Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let level: Int
    public let page: Int

    init?(_ entry: BookOutlineEntry) {
        guard let page = entry.page, page > 0 else { return nil }
        id = entry.id
        title = entry.title
        level = entry.level
        self.page = page
    }
}

public struct PDFChapterBoundaryIssue: LocalizedError, Sendable {
    public let target: PDFChapterReviewTarget
    let message: String
    public var errorDescription: String? { message }
}

/// The reader's chosen physical line and its exact position in the unedited
/// extraction. The bookmark and the original PDF remain separate evidence.
public struct ReviewedPDFChapterStart: Codable, Hashable, Sendable {
    public let target: PDFChapterReviewTarget
    public let region: PDFScanRegion
    public let anchor: SourceAnchor
}

extension BookChapterOutline {
    public var effectiveEntries: [BookOutlineEntry] {
        guard let reviewedStarts, !reviewedStarts.isEmpty else { return entries }
        let anchors = Dictionary(reviewedStarts.map { ($0.target, $0.anchor) }, uniquingKeysWith: { first, _ in first })
        return entries.map { raw in
            var entry = raw
            if entry.anchor == nil, let target = PDFChapterReviewTarget(entry) { entry.anchor = anchors[target] }
            return entry
        }
    }

    public func retainingReviewedStarts(from previous: BookChapterOutline?) -> Self {
        var result = self
        result.reviewedStarts = nil
        guard let previous, previous.sourceHash == sourceHash, previous.sourceFingerprint == sourceFingerprint,
              previous.totalUnitCount == totalUnitCount, let reviews = previous.reviewedStarts else { return result }
        let retained = Set(entries.compactMap(PDFChapterReviewTarget.init))
        let matching = reviews.filter { retained.contains($0.target) }
        result.reviewedStarts = matching.isEmpty ? nil : matching
        return result
    }

    public func needsReview(_ target: PDFChapterReviewTarget) -> Bool {
        effectiveEntries.contains { $0.anchor == nil && PDFChapterReviewTarget($0) == target }
    }
}

public struct PDFChapterReviewCandidate: Sendable {
    let bookID: String
    let sourceFingerprint: String
    let start: ReviewedPDFChapterStart
    public let crop: PDFQuoteReviewCrop
    public var region: PDFScanRegion { start.region }
    public var originalText: String { start.anchor.quote.trimmingCharacters(in: .whitespacesAndNewlines) }
}

public enum PDFChapterReviewMaterial: Sendable {
    case page(Data)
    case candidate(PDFChapterReviewCandidate)
}

#if os(macOS)
import PDFKit

extension BookChapterRuntime {
    /// A same-kind heading can suggest a crop even when OCR read its number
    /// incorrectly. Only a reader action can turn that crop into a boundary.
    public static func preparePDFChapterReview(_ target: PDFChapterReviewTarget, in project: BookProject,
                                              file: URL, password: String?, selection: PDFScanRegion? = nil) throws -> PDFChapterReviewMaterial {
        let fingerprint = try BookOutlineRuntime.fingerprint(in: project)
        guard let outline = project.originalBookOutline, outline.sourceHash == project.sourceHash,
              outline.sourceFingerprint == fingerprint, outline.totalUnitCount == project.units.count,
              outline.needsReview(target), selection.map({ $0.page == target.page && $0.isValid }) != false else {
            throw ReadingError.invalid("书签位置已更新，请重新打开章节范围。")
        }
        let document = try BookOutlineRuntime.originalPDFDocument(at: file, expectedSourceHash: project.sourceHash, password: password)
        guard let page = document.page(at: target.page - 1), let raw = page.pageRef,
              let geometry = PDFScanPageGeometry(raw) else { throw ReadingError.invalid("无法打开该书签指向的原页。") }
        let units = project.units.filter { $0.page == target.page }.sorted { $0.order == $1.order ? $0.id < $1.id : $0.order < $1.order }
        guard let native = page.string, let source = try PDFImportedPageText(native: native, units: units) else {
            throw ReadingError.invalid("这页没有可定位的文字层。可直接看原页，或按页码提问。")
        }
        if let start = try chapterReviewStart(target, source: source, native: native as NSString, page: page,
                                              geometry: geometry, selection: selection, project: project) {
            let crop = try PDFQuoteReview.prepareRegionCrop(start.region, sourceHash: project.sourceHash, in: document)
            return .candidate(.init(bookID: project.id, sourceFingerprint: fingerprint, start: start, crop: crop))
        }
        if selection != nil {
            throw ReadingError.invalid("请框住章首第一行的开头，选区里只留这一行。")
        }
        return .page(try PDFQuoteReview.preparePagePreview(target.page, in: document))
    }

    private static func chapterReviewStart(_ target: PDFChapterReviewTarget, source: PDFImportedPageText, native: NSString,
                                           page: PDFPage, geometry: PDFScanPageGeometry, selection: PDFScanRegion?,
                                           project: BookProject) throws -> ReviewedPDFChapterStart? {
        let selected = selection.map { geometry.pdfBounds(of: $0) }
        var offset = 0
        var match: (offset: Int, region: PDFScanRegion)?
        for row in source.text.components(separatedBy: "\n") {
            try Task.checkCancellation()
            defer { offset += row.utf16.count + 1 }
            let text = row.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, text.utf16.count <= 512,
                  selected != nil || sameNumberedHeadingFamily(row, bookmark: target.title) else { continue }
            let first = offset + String(row.prefix(while: \.isWhitespace)).utf16.count
            guard let start = source.nativeIndex(first), let last = source.nativeIndex(first + text.utf16.count - 1),
                  start <= last, let lead = PDFNativeTextGeometry.midpoint(in: native.rangeOfComposedCharacterSequence(at: start), on: page),
                  selected?.contains(CGPoint(x: lead.midX, y: lead.midY)) != false else { continue }
            let textRange = NSRange(location: start, length: last - start + 1)
            guard let selection = page.selection(for: textRange),
                  let line = NativePDFTextLine.ownedPhysicalLine(selection, on: page, pageText: native),
                  line.text.enclosingRange == textRange, line.rectangle.contains(CGPoint(x: lead.midX, y: lead.midY)) else { continue }
            let bounds = geometry.normalizedBounds(ofPDFRectangle: line.rectangle.insetBy(dx: -5, dy: -2))
            guard let region = PDFScanRegion(page: target.page, normalizedBounds: bounds) else { continue }
            guard match == nil else { return nil }
            match = (offset, region)
        }
        guard let match, let anchor = source.anchor(at: match.offset, in: project) else { return nil }
        return .init(target: target, region: match.region, anchor: anchor)
    }
}
#endif
