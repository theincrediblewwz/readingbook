import Foundation

extension LibraryRepository {
    /// Host-only metadata publication. Re-read canonical state so another
    /// window's notes, chat and analysis are never replaced by the PDF worker.
    public func saveOriginalBookOutline(bookID: String, outline: BookChapterOutline) throws -> BookProject {
        let directory = try bookDirectory(bookID, mustExist: true)
        let current = try readProject(in: directory)
        try BookChapterRuntime.validateStored(outline)
        guard current.originalName.lowercased().hasSuffix(".pdf"),
              outline.sourceHash == current.sourceHash,
              outline.sourceFingerprint == (try BookOutlineRuntime.fingerprint(in: current)),
              outline.totalUnitCount == current.units.count else {
            throw ReadingError.invalid("原文已更新，目录范围未覆盖已有内容；请重新读取目录。")
        }
        // A native bookmark may navigate to an image/OCR page whose exact text
        // is unavailable. Keep navigation metadata, but never invent a range.
        let units = Dictionary(grouping: current.units, by: \.id)
        for entry in outline.entries {
            try Task.checkCancellation()
            guard let anchor = entry.anchor else { continue }
            guard let matches = units[anchor.unitID], matches.count == 1, let unit = matches.first else { throw ReadingError.invalid("章节原文位置不存在。") }
            let local = BookProject(id: current.id, title: current.title, originalName: current.originalName, sourceHash: current.sourceHash, units: [unit])
            guard try ReadingExperienceRuntime.resolve(anchor, in: local).page == entry.page else { throw ReadingError.invalid("章节原文页码不一致。") }
        }
        let merged = outline.retainingReviewedStarts(from: current.originalBookOutline)
        if merged.reviewedStarts != nil { try BookChapterRuntime.validateChapterStarts(merged, in: current) }
        return try saveCanonicalProject(current, originalBookOutline: merged)
    }

#if os(macOS)
    public func confirmPDFChapterStart(_ candidate: PDFChapterReviewCandidate, password: String?) throws -> BookProject {
        let current = try loadPDFReviewBook(candidate.bookID)
        guard var outline = current.originalBookOutline, outline.sourceHash == current.sourceHash,
              outline.sourceFingerprint == candidate.sourceFingerprint,
              outline.sourceFingerprint == (try BookOutlineRuntime.fingerprint(in: current)),
              candidate.start.anchor.sourceHash == current.sourceHash,
              candidate.crop.matches(candidate.region, sourceHash: current.sourceHash) else {
            throw ReadingError.invalid("原书或目录已变化，请重新打开章首。")
        }
        _ = try BookOutlineRuntime.originalPDFDocument(at: sourceURL(for: current), expectedSourceHash: current.sourceHash, password: password)
        if outline.reviewedStarts?.contains(candidate.start) == true { return stampForPublication(current) }
        guard outline.needsReview(candidate.start.target) else {
            throw ReadingError.invalid("这个章首已经确定，请重新打开章节范围。")
        }
        outline.reviewedStarts = (outline.reviewedStarts ?? []) + [candidate.start]
        try BookChapterRuntime.validateStored(outline)
        try BookChapterRuntime.validateChapterStarts(outline, in: current)
        try Task.checkCancellation()
        return try saveCanonicalProject(current, originalBookOutline: outline)
    }
#endif
}
