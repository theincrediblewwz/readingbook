import Foundation

/// A reader link to admitted original text. An existing anchor can identify
/// a particular occurrence even when the same words appear twice on a page.
public enum ReadingEvidenceDestination: Hashable, Sendable {
    case quotation(Evidence)
    case anchor(SourceAnchor)

    public var evidence: Evidence {
        switch self {
        case .quotation(let evidence): return evidence
        case .anchor(let anchor): return Evidence(unitID: anchor.unitID, quote: anchor.quote)
        }
    }

    /// Keep the chapter in the expanded locator and use the matching original
    /// line on small controls. With repeated text only the unit is established.
    public func locators(in unit: SourceUnit) -> (compact: String, full: String) {
        guard unit.id == evidence.unitID else { return ("原文", "原文") }
        let range: NSRange?
        switch self {
        case .quotation(let proof):
            range = NativeQuoteRangeMatcher.range(of: proof.quote, in: unit.text as NSString)
        case .anchor(let anchor):
            let found = NativeQuoteRangeMatcher.range(of: anchor.quote, prefix: anchor.prefix, suffix: anchor.suffix, in: unit.text as NSString)
            if let start = anchor.utf16Location, let length = anchor.utf16Length {
                range = found == NSRange(location: start, length: length) ? found : nil
            } else { range = anchor.utf16Location == nil && anchor.utf16Length == nil ? found : nil }
        }
        let exactLines = range.flatMap { unit.lines(containing: $0) }
        if let page = unit.page { return ("第 \(page) 页", exactLines.map { unit.locator(for: $0) } ?? unit.locator) }
        let label = (exactLines ?? unit.sourceLines).map(SourceUnit.lineLabel) ?? "原文"
        return (label, unit.chapter.isEmpty ? label : unit.chapter + " · " + label)
    }

    public static func ordered(evidence: [Evidence], anchors: [SourceAnchor], unitOrder: [String: Int]) -> [Self] {
        struct Quote: Hashable {
            let unitID: String
            let bytes: Data
            init(_ evidence: Evidence) { unitID = evidence.unitID; bytes = Data(evidence.quote.utf8) }
        }
        var seenAnchorIDs = Set<String>()
        let exact = anchors.filter { seenAnchorIDs.insert($0.id).inserted }.map(Self.anchor)
        var seenQuotes = Set(exact.map { Quote($0.evidence) })
        let unanchored = evidence.filter { seenQuotes.insert(Quote($0)).inserted }.map(Self.quotation)
        return (exact + unanchored).enumerated().sorted { a, b in
            (unitOrder[a.element.evidence.unitID] ?? Int.max, a.element.offset, a.offset)
                < (unitOrder[b.element.evidence.unitID] ?? Int.max, b.element.offset, b.offset)
        }.map(\.element)
    }

    private var offset: Int {
        if case .anchor(let anchor) = self { return anchor.utf16Location ?? Int.max }
        return Int.max
    }
}
