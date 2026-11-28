import Foundation

/// A boundary in the imported source, independent of packing, model output,
/// or the content of any previously saved analysis.
public enum ReadingSourceContinuity: Equatable, Sendable {
    case sameLine, nextLine, nextPDFPage

    public static func between(_ left: Evidence, in first: SourceUnit, and right: Evidence, in second: SourceUnit,
                               format: String) -> Self? {
        guard ["txt", "md", "markdown", "pdf"].contains(format), first.id == left.unitID, second.id == right.unitID,
              first.order >= 0, second.order > first.order, second.order - first.order == 1,
              first.sourceLines != nil, second.sourceLines != nil,
              !left.quote.isEmpty, !right.quote.isEmpty,
              first.text.utf8.suffix(left.quote.utf8.count).elementsEqual(left.quote.utf8),
              second.text.utf8.prefix(right.quote.utf8.count).elementsEqual(right.quote.utf8) else { return nil }
        if format == "pdf" {
            guard let firstPage = first.page, let secondPage = second.page, firstPage > 0 else { return nil }
            if secondPage > firstPage, secondPage - firstPage == 1 { return .nextPDFPage }
        }
        guard first.page == second.page else { return nil }
        if first.lineEnd == second.lineStart, first.text.last != "\n",
           first.text.count == BookImporter.maximumSegmentCharacters { return .sameLine }
        if second.lineStart > first.lineEnd, second.lineStart - first.lineEnd == 1, first.text.last == "\n" { return .nextLine }
        return nil
    }

    var modelLabel: String {
        switch self {
        case .sameLine: return "同一原文行的软件分段，原样直接相接。"
        case .nextLine: return "相邻原文行，保留原有换行。"
        case .nextPDFPage: return "相邻 PDF 原页，按页翻读。提取版式以原页为准。"
        }
    }
}
