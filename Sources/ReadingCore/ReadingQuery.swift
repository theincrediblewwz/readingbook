import Foundation
import CoreFoundation

/// A query boundary, not a relevance hint. Extra notes/layout are explicit host capabilities.
public enum ReadingQueryScope: String, Codable, CaseIterable, Hashable, Sendable {
    case selection, page, readSoFar, chapter, range, book, notes
    public var title: String {
        switch self { case .selection: return "选中内容"; case .page: return "当前页"; case .readSoFar: return "读到这里"; case .chapter: return "当前章节"; case .range: return "指定范围"; case .book: return "全书原文"; case .notes: return "我的笔记" }
    }
}

public typealias ReadingDocumentLoader = @Sendable (DocumentRecord) async throws -> String

struct QuerySourceSlice: Hashable, Sendable {
    let unitID: String
    var locator: String
    let chapter: String
    let text: String
    let textHash: String
    var page: Int? = nil
    var sourceRange: ReadingSourceRange? = nil
    var canonicalTextHash: String? = nil
    var pdfPageLabel: String? = nil
}

public struct ReadingQuerySnapshot: Sendable {
    public let scope: ReadingQueryScope
    public let bookID: String
    public let sourceHash: String
    public let scopeFingerprint: String
    public let displayTitle: String
    let sourceIsPDF: Bool
    /// Physical layout identities explicitly shared by the host, never inferred from visibility.
    public let authorizedNodeIDs: [String]
    public var unitIDs: [String] { sources.map(\.unitID) }
    public var documentIDs: [String] { documents.map(\.id) }
    /// A restored display range can have the same permissions as the query
    /// that opened it, without carrying that conversation's identity.
    public func sharesReadingScope(with other: Self) -> Bool {
        scope == other.scope && bookID == other.bookID && sourceHash == other.sourceHash && sources == other.sources
            && documents == other.documents && authorizedNodeIDs == other.authorizedNodeIDs
    }
    let sources: [QuerySourceSlice]
    let documents: [DocumentRecord]
    private let sourceByID: [String: QuerySourceSlice]
    private let readingUnitID: String?
    func sourceSlice(id: String) -> QuerySourceSlice? { sourceByID[id] }
    var currentAuthorizedSource: QuerySourceSlice? { readingUnitID.flatMap { sourceByID[$0] } }

    var openingScopeGuide: String {
        guard let first = sources.first, let last = sources.last else { return "" }
        let location: String
        if sourceIsPDF, let start = first.page, let end = last.page {
            location = start == end ? "PDF 文件第 \(start) 页" : "PDF 文件第 \(start)–\(end) 页"
        } else {
            let start = String(first.locator.prefix(100)), end = String(last.locator.prefix(100))
            location = start == end ? start : start + "至" + end
        }
        let current = currentAuthorizedSource.map { source in
            "本轮当前阅读位置可读取\(String(source.locator.prefix(100)))的获准部分，原文ID为\(source.unitID)。"
        } ?? "当前阅读位置没有本轮获准的原文单元。"
        let readByPage = sourceIsPDF
            ? "读者点明文件页码且该页正文未附时，直接用source_read的id填文件页码数字字符串。"
            : ""
        return "\n可读原文首末位置为\(location)，共\(sources.count)个单元，以授权的正文片段为准。"
            + current + readByPage
            + "已有正文足够时直接作答。只有需要浏览索引时才用source_outline；首次省略offset或填0，续页照抄返回的nextOffset。"
    }

    public func admits(_ evidence: Evidence) -> Bool {
        guard !evidence.quote.isEmpty, let source = sourceByID[evidence.unitID],
              let range = source.text.range(of: evidence.quote, options: .literal) else { return false }
        return source.text[range].utf8.elementsEqual(evidence.quote.utf8)
    }

    /// Exact, disposable reader projection. A unit shared by two chapters
    /// does not grant its other text merely because its ID is in the scope.
    public func sourceRanges(in project: BookProject, unitIDs: Set<String>? = nil) throws -> [ReadingSourceRange] {
        try validatedSources(in: project, unitIDs: unitIDs).ranges
    }

    struct ValidatedSources {
        fileprivate struct Match {
            let unit: SourceUnit
            let slice: QuerySourceSlice
            let range: ReadingSourceRange?
        }

        fileprivate let matches: [Match]
        var ranges: [ReadingSourceRange] { matches.compactMap(\.range) }
        var scopedUnits: [SourceUnit] {
            matches.map { match in
                var unit = match.unit
                unit.text = match.slice.text
                unit.chapter = match.slice.chapter
                return unit
            }
        }
        var completeUnitIDs: Set<String> {
            Set(matches.compactMap { match in
                guard let range = match.range, range.startUTF16 == 0, range.endUTF16 == match.unit.text.utf16.count else { return nil }
                return match.unit.id
            })
        }
        private var units: [String: SourceUnit] {
            Dictionary(matches.map { ($0.unit.id, $0.unit) }, uniquingKeysWith: { first, _ in first })
        }
        func anchorAdmitter(bookID: String, sourceHash: String) -> (SourceAnchor) -> Bool {
            ReadingQuerySnapshot.makeAnchorAdmitter(bookID: bookID, sourceHash: sourceHash, units: units, ranges: ranges)
        }
        func savedEvidenceAdmitter() -> (Evidence) -> Bool {
            ReadingQuerySnapshot.makeSavedEvidenceAdmitter(units: units, ranges: ranges)
        }
    }

    /// Keep the verified unit, range and bytes together for one projection.
    /// Each new publication still checks its current copy of the original.
    func validatedSources(in project: BookProject, unitIDs: Set<String>? = nil) throws -> ValidatedSources {
        guard project.id == bookID, project.sourceHash == sourceHash else { throw ReadingError.invalid("提问范围属于其他原书。") }
        guard unitIDs?.allSatisfy({ sourceByID[$0] != nil }) ?? true else { throw ReadingError.invalid("原文不属于已冻结的提问范围。") }
        let selected = sources.filter { unitIDs?.contains($0.unitID) ?? true }
        if selected.isEmpty { return ValidatedSources(matches: []) }
        let selectedIDs = Set(selected.map(\.unitID))
        var units: [String: SourceUnit] = [:], repeated = Set<String>()
        for unit in project.units where selectedIDs.contains(unit.id) {
            if units.updateValue(unit, forKey: unit.id) != nil { repeated.insert(unit.id) }
        }
        let matches = try selected.map { source -> ValidatedSources.Match in
            try Task.checkCancellation()
            guard !repeated.contains(source.unitID), let unit = units[source.unitID] else { throw ReadingError.invalid("提问原文单元不存在或身份重复。") }
            if unit.text.isEmpty, source.text.isEmpty { return .init(unit: unit, slice: source, range: nil) }
            let length = unit.text.utf16.count
            let range = source.sourceRange ?? ReadingSourceRange(unitID: unit.id, startUTF16: 0, endUTF16: length)
            let whole = range.unitID == unit.id && range.startUTF16 == 0 && range.endUTF16 == length && length > 0
            let text = try whole ? unit.text : range.text(in: unit)
            guard text.utf8.elementsEqual(source.text.utf8),
                  source.canonicalTextHash.map({ $0 == (try? BookImporter.sha256(Data(unit.text.utf8))) }) ?? true else {
                throw ReadingError.invalid("提问原文已变化，请重新选择范围。")
            }
            return .init(unit: unit, slice: source, range: range)
        }
        return ValidatedSources(matches: matches)
    }
    public func scopedSourceUnits(in project: BookProject) throws -> [SourceUnit] {
        try validatedSources(in: project).scopedUnits
    }
    /// Reuse one canonical unit resolver for all anchors of a frozen scope.
    /// Equal quotations elsewhere in a shared unit are not the same position.
    public func anchorAdmitter(in project: BookProject) throws -> (SourceAnchor) -> Bool {
        try validatedSources(in: project).anchorAdmitter(bookID: bookID, sourceHash: sourceHash)
    }
    private static func makeAnchorAdmitter(bookID: String, sourceHash: String, units: [String: SourceUnit], ranges: [ReadingSourceRange]) -> (SourceAnchor) -> Bool {
        let byID = Dictionary(grouping: ranges, by: \.unitID)
        var resolvers: [String: (SourceAnchor) throws -> ResolvedSourceAnchor] = [:]
        var failed = Set<String>()
        return { anchor in
            guard !Task.isCancelled, let allowed = byID[anchor.unitID], !failed.contains(anchor.unitID),
                  anchor.sourceHash == sourceHash, let unit = units[anchor.unitID] else { return false }
            if resolvers[unit.id] == nil {
                let local = BookProject(id: bookID, title: "", originalName: "", sourceHash: sourceHash, units: [unit])
                guard let resolve = try? ReadingExperienceRuntime.anchorResolver(sourceHash: sourceHash, unitID: unit.id, in: local) else {
                    failed.insert(unit.id); return false
                }
                resolvers[unit.id] = resolve
            }
            guard let resolve = resolvers[unit.id], let position = try? resolve(anchor) else { return false }
            return allowed.contains { position.utf16Location >= $0.startUTF16 && position.utf16Location <= $0.endUTF16 &&
                position.utf16Length <= $0.endUTF16 - position.utf16Location }
        }
    }
    /// Legacy facts carry only a quotation, without its occurrence offset.
    /// A repeated name outside this excerpt cannot prove which occurrence
    /// supplied an old aggregate summary. Keep its identity, withhold that prose.
    public func savedEvidenceAdmitter(in project: BookProject) throws -> (Evidence) -> Bool {
        try validatedSources(in: project).savedEvidenceAdmitter()
    }
    public static func savedEvidenceAdmitter(in project: BookProject, ranges: [ReadingSourceRange]) throws -> (Evidence) -> Bool {
        let units = Dictionary(project.units.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for range in ranges {
            try Task.checkCancellation()
            guard let unit = units[range.unitID] else { throw ReadingError.invalid("原文证据的章节范围不存在。") }
            try range.validate(in: unit)
        }
        return makeSavedEvidenceAdmitter(units: units, ranges: ranges)
    }
    private static func makeSavedEvidenceAdmitter(units: [String: SourceUnit], ranges: [ReadingSourceRange]) -> (Evidence) -> Bool {
        let grouped = Dictionary(grouping: ranges, by: \.unitID)
        struct Key: Hashable { var unitID: String; var quote: Data }
        var checked: [Key: Bool] = [:]
        return { evidence in
            let key = Key(unitID: evidence.unitID, quote: Data(evidence.quote.utf8))
            if let previous = checked[key] { return previous }
            guard !Task.isCancelled, !evidence.quote.isEmpty, let unit = units[evidence.unitID], let granted = grouped[evidence.unitID] else {
                checked[key] = false; return false
            }
            let source = unit.text as NSString
            if granted.count == 1, granted[0].startUTF16 == 0, granted[0].endUTF16 == source.length {
                let valid = SourceTextLiteral.contains(evidence.quote, in: unit.text)
                checked[key] = valid; return valid
            }
            var search = NSRange(location: 0, length: source.length), seen = false
            while search.length > 0 {
                if Task.isCancelled { return false }
                let found = source.range(of: evidence.quote, options: [.literal], range: search)
                if found.location == NSNotFound { break }
                seen = true
                var frontier = found.location
                for range in granted where range.endUTF16 > frontier {
                    if range.startUTF16 > frontier { break }
                    frontier = max(frontier, range.endUTF16)
                    if frontier >= NSMaxRange(found) { break }
                }
                guard frontier >= NSMaxRange(found) else { checked[key] = false; return false }
                let next = found.location + 1
                search = NSRange(location: next, length: max(0, source.length - next))
            }
            checked[key] = seen; return seen
        }
    }

    /// Derive once from a freshly frozen scope. The visible data capabilities
    /// stay identical; only derived conversation-memory identity changes.
    public func withContextIdentity(_ identity: String) throws -> ReadingQuerySnapshot {
        guard !identity.isEmpty, identity.utf8.count <= 160 else { throw ReadingError.invalid("对话模式标识无效。") }
        let payload = ["scope": scopeFingerprint, "conversation": identity, "version": "1"]
        let fingerprint = try BookImporter.sha256(JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
        return ReadingQuerySnapshot(scope: scope, bookID: bookID, sourceHash: sourceHash,
            scopeFingerprint: fingerprint, displayTitle: displayTitle, sourceIsPDF: sourceIsPDF, authorizedNodeIDs: authorizedNodeIDs,
            sources: sources, documents: documents, sourceByID: sourceByID, readingUnitID: readingUnitID)
    }

    func includingAnswerFocusSources(from pages: [Self], labels: [String], in project: BookProject) throws -> Self {
        var byID = sourceByID
        for source in pages.flatMap(\.sources) { byID[source.unitID] = source }
        let ordered = project.units.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        let combined = ordered.compactMap { byID[$0.id] }
        guard combined.count == byID.count else { throw ReadingError.invalid("补读出处身份重复。") }
        let payload = ["base": scopeFingerprint, "supplements": pages.map(\.scopeFingerprint).sorted()] as [String: Any]
        let fingerprint = try BookImporter.sha256(JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
        return Self(scope: scope, bookID: bookID, sourceHash: sourceHash, scopeFingerprint: fingerprint,
            displayTitle: displayTitle + " · 补读 " + labels.joined(separator: "、"), sourceIsPDF: sourceIsPDF,
            authorizedNodeIDs: authorizedNodeIDs, sources: combined, documents: documents, sourceByID: byID, readingUnitID: readingUnitID)
    }

    /// Local presentation may include already saved, source-bound documents.
    /// This derived snapshot is never returned as a model or write grant.
    func includingComponentDocuments(in project: BookProject) -> ReadingQuerySnapshot {
        let explicit = Set(documentIDs)
        let visible = project.activeDocuments.filter { document in
            explicit.contains(document.id) || scope == .book ||
                (!document.evidence.isEmpty && document.evidence.allSatisfy(admits))
        }
        return ReadingQuerySnapshot(scope: scope, bookID: bookID, sourceHash: sourceHash,
            scopeFingerprint: scopeFingerprint, displayTitle: displayTitle, sourceIsPDF: sourceIsPDF, authorizedNodeIDs: [],
            sources: sources, documents: visible, sourceByID: sourceByID, readingUnitID: readingUnitID)
    }

    public static func freeze(scope: ReadingQueryScope, in project: BookProject, context suppliedContext: ReadingContext? = nil,
                              documentIDs: [String]? = nil, appendedDocumentIDs: [String] = [],
                              authorizedNodeIDs: [String] = []) throws -> ReadingQuerySnapshot {
        try Task.checkCancellation()
        if let sourceHash = suppliedContext?.sourceHash, sourceHash != project.sourceHash { throw ReadingError.invalid("提问范围属于其他原书版本。") }
        let context: ReadingContext?
        if scope == .selection { context = suppliedContext }
        else { context = try suppliedContext.map { try ReadingExperienceRuntime.validatedContext($0, in: project) } }
        // Page questions need the same canonical ordering within that page,
        // not a sorted copy of the whole book. Context validation above and
        // duplicate/range checks below still use the original project.
        let candidates: [SourceUnit]
        if scope == .notes { candidates = [] }
        else if scope == .page {
            if let id = context?.unitID, let selected = project.units.first(where: { $0.id == id }) {
                candidates = selected.page.map { page in project.units.filter { $0.page == page } } ?? [selected]
            } else { candidates = [] }
        } else { candidates = project.units }
        let ordered = candidates.sorted { $0.order == $1.order ? $0.id < $1.id : $0.order < $1.order }
        let current = context.flatMap { value in value.unitID.flatMap { id in ordered.first { $0.id == id } } }
        var units: [SourceUnit] = [], documents: [DocumentRecord] = []
        var selectedSlices: [QuerySourceSlice]?
        var chapterRanges: [ReadingSourceRange]?
        var title = scope.title
        switch scope {
        case .selection:
            guard let context, let quote = context.selectedText, !quote.isEmpty else { throw ReadingError.invalid("请先选中一段原文，再使用选中内容范围。") }
            selectedSlices = try selectionSlices(quote: quote, context: context, project: project, ordered: ordered)
            title += " · \(selectedSlices?.count ?? 0) 单元的选段"
        case .page:
            guard let current else { throw ReadingError.invalid("请先打开原文页，再使用当前页范围。") }
            units = current.page.map { page in ordered.filter { $0.page == page } } ?? [current]
            title += " · " + current.locator
        case .readSoFar:
            guard let current, let last = ordered.lastIndex(where: { unit in current.page.map { unit.page == $0 } == true || unit.id == current.id }) else {
                throw ReadingError.invalid("请先打开原文，再选择读到这里。")
            }
            units = Array(ordered[...last])
            title += " · 从开头至" + current.locator + "（含当前页）"
        case .chapter:
            guard let current else { throw ReadingError.invalid("请先打开原文，再使用当前章节范围。") }
            let anchor = context?.selectedSourceAnchor ?? context?.selectedAnchorID.flatMap { id in project.readingExperience?.anchors.first { $0.id == id } }
            let offset = try anchor.map { try ReadingExperienceRuntime.resolve($0, in: project).range.location }
            guard let chapter = try BookChapterRuntime.currentChapter(in: project, unitID: current.id, offsetUTF16: offset) else {
                throw ReadingError.invalid("还没有可信的章节范围，请先在目录中整理章节，或选择当前页。")
            }
            let byID = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0) })
            chapterRanges = chapter.ranges
            selectedSlices = try chapter.ranges.map { range in
                try Task.checkCancellation()
                guard let unit = byID[range.unitID] else { throw ReadingError.invalid("章节原文位置不存在。") }
                let text = try range.text(in: unit)
                return QuerySourceSlice(unitID: unit.id, locator: unit.locator, chapter: chapter.title, text: text,
                    textHash: try BookImporter.sha256(Data(text.utf8)), page: unit.page, sourceRange: range,
                    canonicalTextHash: try BookImporter.sha256(Data(unit.text.utf8)))
            }
            title += " · " + chapter.title
        case .range:
            guard let choice = context?.queryRange else { throw ReadingError.invalid("请先选择本次提问的起止页码或章节。") }
            let selected = try choice.resolve(in: project)
            let byID = Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            chapterRanges = selected.ranges
            selectedSlices = try selected.ranges.map { range in
                try Task.checkCancellation()
                guard let unit = byID[range.unitID] else { throw ReadingError.invalid("所选范围的原文不存在。") }
                let text = try range.text(in: unit)
                return QuerySourceSlice(unitID: unit.id, locator: unit.locator, chapter: unit.chapter, text: text,
                    textHash: try BookImporter.sha256(Data(text.utf8)), page: unit.page, sourceRange: range,
                    canonicalTextHash: try BookImporter.sha256(Data(unit.text.utf8)))
            }
            title += " · " + selected.title
        case .book: units = ordered
        case .notes:
            let active = project.activeDocuments
            if let documentIDs {
                let allowed = Set(documentIDs)
                guard allowed.count == documentIDs.count, allowed.isSubset(of: Set(active.map(\.id))) else { throw ReadingError.invalid("笔记范围包含重复、已删除或不存在的文档。") }
                documents = active.filter { allowed.contains($0.id) }
            } else { documents = active }
            title += " · \(documents.count) 篇"
        }
        let appended = Set(appendedDocumentIDs)
        guard appendedDocumentIDs.count <= 1024, appended.count == appendedDocumentIDs.count else { throw ReadingError.invalid("附加笔记包含重复、已删除或不存在的文档，或超过范围上限。") }
        if !appended.isEmpty {
            let active = project.activeDocuments
            guard appended.isSubset(of: Set(active.map(\.id))) else { throw ReadingError.invalid("附加笔记包含重复、已删除或不存在的文档，或超过范围上限。") }
            if scope != .notes {
                documents = active.filter { appended.contains($0.id) }
                title += " · 附加 \(documents.count) 篇笔记"
            }
        }
        let layoutIDs = Set(authorizedNodeIDs)
        guard authorizedNodeIDs.count <= 1024, layoutIDs.count == authorizedNodeIDs.count else { throw ReadingError.invalid("附加布局必须是当前书中真实、无重复的物理节点，且不超过1024个。") }
        if !layoutIDs.isEmpty {
            guard layoutIDs.isSubset(of: Set(project.nodes.map(\.id))) else { throw ReadingError.invalid("附加布局必须是当前书中真实、无重复的物理节点，且不超过1024个。") }
        }
        let sortedLayoutIDs = layoutIDs.sorted()
        if !sortedLayoutIDs.isEmpty { title += " · 附加 \(sortedLayoutIDs.count) 个布局节点" }
        var sources = try selectedSlices ?? units.map { unit in
            try Task.checkCancellation()
            let text = unit.text
            return QuerySourceSlice(unitID: unit.id, locator: unit.locator, chapter: unit.chapter, text: text,
                                    textHash: try BookImporter.sha256(Data(text.utf8)), page: unit.page)
        }
        let isPDF = URL(fileURLWithPath: project.originalName).pathExtension.lowercased() == "pdf"
        if isPDF, !sources.isEmpty {
            var pages = PDFCitationPages(units: project.units)
            for index in sources.indices {
                try Task.checkCancellation()
                guard let page = sources[index].page, page > 0 else { continue }
                let label = pages.label(for: page)
                sources[index].pdfPageLabel = label
                sources[index].locator = PDFCitationPages.updating(sources[index].locator, page: page, with: label)
            }
        }
        try Task.checkCancellation()
        guard Set(sources.map(\.unitID)).count == sources.count else { throw ReadingError.invalid("原文单元身份重复，不能建立可靠查询范围。") }
        var payload: [String: Any] = ["scope": scope.rawValue, "bookID": project.id, "sourceHash": project.sourceHash,
            "sources": sources.map { ["id": $0.unitID, "hash": $0.textHash] },
            "documents": documents.map { ["id": $0.id, "updatedAt": String($0.updatedAt.timeIntervalSince1970), "path": $0.relativePath] },
            "authorizedNodeIDs": sortedLayoutIDs]
        if let chapterRanges {
            payload["chapterRanges"] = chapterRanges.map { ["id": $0.unitID, "start": $0.startUTF16, "end": $0.endUTF16] as [String: Any] }
        }
        if scope == .selection {
            payload["selectionRanges"] = sources.compactMap(\.sourceRange).map { ["id": $0.unitID, "start": $0.startUTF16, "end": $0.endUTF16] as [String: Any] }
        }
        let fingerprint = try BookImporter.sha256(JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
        try Task.checkCancellation()
        return ReadingQuerySnapshot(scope: scope, bookID: project.id, sourceHash: project.sourceHash,
            scopeFingerprint: fingerprint, displayTitle: title, sourceIsPDF: isPDF,
            authorizedNodeIDs: sortedLayoutIDs, sources: sources, documents: documents,
            sourceByID: Dictionary(uniqueKeysWithValues: sources.map { ($0.unitID, $0) }), readingUnitID: current?.id)
    }

    private static func selectionSlices(quote: String, context: ReadingContext, project: BookProject, ordered: [SourceUnit]) throws -> [QuerySourceSlice] {
        try Task.checkCancellation()
        guard quote.utf8.count <= 400_000 else { throw ReadingError.invalid("选段过长，请缩小选择或改用章节范围。") }
        // Inline sentence anchors retain up to 1024 UTF-8 bytes on each side.
        // The query boundary must accept that same bounded, literal context;
        // a lower limit makes normal mid-page hover conversations unsendable.
        guard (context.selectedPrefix?.utf8.count ?? 0) <= 1_024, (context.selectedSuffix?.utf8.count ?? 0) <= 1_024 else { throw ReadingError.invalid("选段定位前后文过长，请重新选择。") }
        if context.selectedSourceAnchor != nil {
            // A card knows the exact source unit and literal range. A page-wide
            // re-search can incorrectly reject identical sentences in another
            // unit on the same page. Only this full, revalidated anchor proof
            // may bypass that search; ordinary native drags retain it below.
            let validated = try ReadingExperienceRuntime.validatedContext(context, in: project)
            guard let anchor = validated.selectedSourceAnchor,
                  let unit = ordered.first(where: { $0.id == anchor.unitID }),
                  quote.utf8.elementsEqual(anchor.quote.utf8) else { throw ReadingError.invalid("原句锚点与提问范围不一致。") }
            try Task.checkCancellation()
            let resolved = try ReadingExperienceRuntime.resolve(anchor, in: project)
            return [QuerySourceSlice(unitID: unit.id, locator: unit.locator, chapter: unit.chapter,
                text: anchor.quote, textHash: try BookImporter.sha256(Data(anchor.quote.utf8)), page: unit.page,
                sourceRange: ReadingSourceRange(unitID: unit.id, startUTF16: resolved.range.location, endUTF16: NSMaxRange(resolved.range)),
                canonicalTextHash: try BookImporter.sha256(Data(unit.text.utf8)))]
        }
        if context.selectedAnchorID != nil {
            _ = try ReadingExperienceRuntime.validatedContext(context, in: project)
        }
        let candidates: [SourceUnit]
        if let first = context.page {
            let last = context.selectionEndPage ?? first
            guard first >= 1, last >= first, last - first < 128,
                  ordered.contains(where: { $0.page == first }), ordered.contains(where: { $0.page == last }) else { throw ReadingError.invalid("选段起止页不存在或范围过大；请改用当前页或章节范围。") }
            candidates = ordered.filter { $0.page.map { $0 >= first && $0 <= last } ?? false }
        } else if let id = context.unitID, let unit = ordered.first(where: { $0.id == id }) { candidates = [unit] }
        else { throw ReadingError.invalid("选段缺少可靠的原文位置；请改用当前页或章节范围。") }
        guard candidates.count <= 256, candidates.reduce(0, { $0 + $1.text.utf8.count }) <= 2_097_152 else { throw ReadingError.invalid("选段定位范围过大，请改用章节范围。") }
        var matches: [String: [QuerySourceSlice]] = [:]
        let prefix = context.selectedPrefix ?? "", suffix = context.selectedSuffix ?? ""
        let prefixLength = (prefix as NSString).length, suffixLength = (suffix as NSString).length
        // The importer separates units/pages. Only these explicit boundaries may
        // be rejoined; never normalize whitespace or substitute OCR characters.
        for separator in ["\n", ""] {
            try Task.checkCancellation()
            var joined = "", ranges: [(SourceUnit, NSRange)] = []
            for (index, unit) in candidates.enumerated() {
                try Task.checkCancellation()
                if index > 0 { joined += separator }
                let start = (joined as NSString).length
                joined += unit.text; ranges.append((unit, NSRange(location: start, length: (unit.text as NSString).length)))
            }
            let source = joined as NSString
            var search = NSRange(location: 0, length: source.length)
            while search.length > 0 {
                try Task.checkCancellation()
                let found = source.range(of: quote, options: [.literal], range: search)
                if found.location == NSNotFound { break }
                let prefixMatches = found.location >= prefixLength && source.substring(with: NSRange(location: found.location - prefixLength, length: prefixLength)).utf8.elementsEqual(prefix.utf8)
                let suffixMatches = source.length - NSMaxRange(found) >= suffixLength && source.substring(with: NSRange(location: NSMaxRange(found), length: suffixLength)).utf8.elementsEqual(suffix.utf8)
                if prefixMatches && suffixMatches {
                    var slices: [QuerySourceSlice] = [], identities: [String] = []
                    for (unit, range) in ranges {
                        try Task.checkCancellation()
                        let intersection = NSIntersectionRange(found, range)
                        if intersection.length > 0 {
                            let text = source.substring(with: intersection)
                            slices.append(QuerySourceSlice(unitID: unit.id, locator: unit.locator, chapter: unit.chapter, text: text, textHash: try BookImporter.sha256(Data(text.utf8)), page: unit.page,
                                sourceRange: ReadingSourceRange(unitID: unit.id, startUTF16: intersection.location - range.location, endUTF16: NSMaxRange(intersection) - range.location),
                                canonicalTextHash: try BookImporter.sha256(Data(unit.text.utf8))))
                            identities.append("\(unit.id):\(intersection.location - range.location):\(intersection.length)")
                        }
                    }
                    if !slices.isEmpty { matches[identities.joined(separator: "|")] = slices }
                    if matches.count > 1 { throw ReadingError.invalid("选段在当前原文中有多处相同匹配，请扩大选区以消歧，或改用当前页/章节范围。") }
                }
                let next = found.location + 1
                search = NSRange(location: next, length: max(0, source.length - next))
            }
        }
        try Task.checkCancellation()
        guard matches.count == 1, let slices = matches.values.first else { throw ReadingError.invalid("无法在原文中唯一、精确定位这段选区（可能跨页、重复或OCR文字不同）；请改用当前页/章节范围，未扩大到其他内容。") }
        return slices
    }
}

public struct ReadingAnswerDiagnostics: Sendable {
    public var disclosure: String
    public var notices: [String]
    public var toolCalls: Int
    public var sourceReadIDs: [String]
    public var documentReadIDs: [String]
    public var awaitingReview: Bool = false
    public var completionReview: ReadingTaskCompletionAudit? = nil
    public var layoutSavePending = false
}

public struct ReadingAnswerResult: Sendable {
    public var message: ChatMessage
    public var memory: ConversationMemory?
    public var scope: ReadingQuerySnapshot
    public var diagnostics: ReadingAnswerDiagnostics
    /// Adopt only after this answer has been saved and the reader still has this source open.
    public internal(set) var nextKnowledgeFocus: KnowledgeReadingFocus? = nil
}

/// Shared conservative estimator: ProviderClient also budgets UTF-8 transport bytes.
enum QueryBudget {
    /// One question freezes its model and tool catalogue. JSON encodes the
    /// messages array independently of its enclosing object, so replacing the
    /// empty [] contributes exactly its encoded size minus two bytes. Keep the
    /// provider's existing upper estimate and validate the real request later.
    struct Envelope {
        private let withoutTools: Int
        private let withTools: Int
        init(tools: [[String: Any]], model: String) throws {
            withoutTools = try QueryBudget.inputBytes([], tools: [], model: model) - 2
            withTools = try QueryBudget.inputBytes([], tools: tools, model: model) - 2
        }
        func inputBytes(_ messages: [[String: Any]], includingTools: Bool = true) throws -> Int {
            guard JSONSerialization.isValidJSONObject(messages) else { throw ReadingError.invalid("模型消息包含无法编码的JSON值，未发送请求。") }
            return try JSONSerialization.data(withJSONObject: messages, options: [.sortedKeys]).count + (includingTools ? withTools : withoutTools)
        }
    }
    static func inputBytes(_ messages: [[String: Any]], tools: [[String: Any]], model: String = "") throws -> Int {
        // Same body fields and byte-based upper estimate as ProviderClient.
        // Use the longer output key and largest legal numeral conservatively.
        var body: [String: Any] = ["model": model.trimmingCharacters(in: .whitespacesAndNewlines), "messages": messages,
            "stream": false, "n": 1, "max_completion_tokens": 1_048_576]
        if !tools.isEmpty { body["tools"] = tools; body["tool_choice"] = "auto" }
        guard JSONSerialization.isValidJSONObject(body) else { throw ReadingError.invalid("模型消息或工具声明包含无法编码的JSON值，未发送请求。") }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]).count + 256
    }
    static func fitHistory(_ history: [ChatMessage], maximumBytes: Int) -> [[String: Any]] {
        var result: [[String: Any]] = [], used = 0
        for message in history.reversed() where ["user", "assistant"].contains(message.role) && !message.content.isEmpty {
            let value: [String: Any] = ["role": message.role, "content": message.modelReadableContent]
            let bytes = (try? JSONSerialization.data(withJSONObject: value).count) ?? Int.max
            guard bytes <= max(0, maximumBytes - used) else { break }
            result.append(value); used += bytes
        }
        return Array(result.reversed())
    }
    static func propagateControl(_ error: Error) throws {
        try Task.checkCancellation()
        if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
        if let pause = error as? ReadingWorkflowBudgetPause { throw pause }
    }
}

/// Read-only session. Source/document capability lists are frozen before the model runs.
/// Neither a tool argument nor a historical message can widen them or advance coverage.
struct ReadingQuerySession {
    var knowledgeChatMaterial: KnowledgeChatMaterial?
    var knowledgeEditSuggestion: KnowledgeChatEdit?
    var readerMemory: ReaderMemoryDelivery?
    let snapshot: ReadingQuerySnapshot
    let history: [ChatMessage]
    let loader: ReadingDocumentLoader?
    let providedDocuments: [String: String]
    var project: BookProject?
    var workspace: ReadingWorkspaceSnapshot?
    let hostTools: ReadingHostToolAccess?
    let workbenchAtStart: ViewDefinition?
    let proposalAccess: ReadingProposalToolAccess?
    /// Host-only authority. A .book snapshot over a pre-cropped component
    /// project is not permission to expose the original canonical identity.
    let allowsFullIdentity: Bool
    /// Host-only rendering/answer preference. Internal component sessions keep
    /// research defaults and cannot opt into teacher context via tool arguments.
    let answerPreferences: ReadingAnswerPreferences
    /// Internal cropped analysis sessions retain a canonical anchor validator;
    /// a full-unit anchor hash cannot be resolved against a copied excerpt.
    let anchorAdmission: ((SourceAnchor) -> Bool)?
    let savedEvidenceAdmission: ((Evidence) -> Bool)?
    var hostReceipts: [String] = []
    var graphTargetsRead: [String: [String: ReadingAnswerGraphTarget]] = [:]
    var routeTargetsRead: [String: [String: ReadingAnswerRouteTarget]] = [:]
    var mapCardsAtQuestion: ReadingMapCardObservation?
    var timelineAtQuestion: ReadingTimelineObservation?
    var suppliedWorkbenchCardPassages: [ReadingWorkbenchCard.Reference: Set<ReadingEvidenceDestination>] = [:]
    var lastComponentReceipt: String?
    var initialWorkbenchReceipt: String?
    var preparedRelations: String?
    var expectedCardMove: ReadingComponentDeclaration.NamedCardMove?
    var preparedCardSelections: (viewID: String, revision: String, rows: [[String: Any]])?
    var rejectedToolDraft: ReadingToolDraft?
    var rejectedComponentDraft: ReadingToolDraft?
    var lastRepairDraft: ReadingToolDraft?
    var lastRepairOffer: [String: Any]? { lastRepairDraft?.offer }
    var lastEffectiveTool: String?
    var taskCreatedNodeIDs = Set<String>()
    let initialDocumentIDs: Set<String>
    var taskDocumentHashes: [String: String] = [:]
    var readableDocuments: [DocumentRecord] {
        snapshot.documents + (project?.activeDocuments ?? []).filter { taskDocumentHashes[$0.id] != nil && !snapshot.documentIDs.contains($0.id) }
    }
    var readableDocumentIDs: Set<String> { Set(readableDocuments.map(\.id)) }
    var sourceExcerpts: [(String, String)] = []
    var completeSourcesOnWire = Set<String>()
    var requestedNewReading = false
    var workbenchDateExcerpts: [Evidence] = []
    var checksContextualQuotations = false
    var answerQuoteReferences: [String: ReadingAnswerQuote] = [:]
    var sourceReferences: [String: Evidence] = [:]
    private var toolReferencedSourceIDs = Set<String>()
    private var sourceWasPreloaded = false
    private var modelRequestedSource = false
    var documentExcerpts: [(String, String)] = []
    var conversationExcerpts: [(String, String)] = []
    var returnedObjectDirectory = ReadingReturnedObjectDirectory()
    var emptyQueryCounts: [String: Int] = [:]
    private var absentConversationTerms: Set<String> = []
    var eventPresentationFailures: [String: Int] = [:]
    var pendingEventPresentation: ReadingEventPresentationPlan?
    var pendingEventPresentationRendererID: String?
    var eventCloseout: ReadingEventCloseout?
    var presentedEventSourceIDs = Set<String>()
    var toolCalls = 0
    private(set) var readerMemoryToolCalls = 0
    var hasOnlyPreloadedSources: Bool {
        sourceWasPreloaded && !modelRequestedSource && !sourceExcerpts.isEmpty && documentExcerpts.isEmpty && conversationExcerpts.isEmpty
    }
    mutating func markToolSourceReference(_ id: String) {
        modelRequestedSource = true
        toolReferencedSourceIDs.insert(id)
    }
    mutating func recordSourceExcerpt(_ id: String, text: String) {
        guard !text.isEmpty else { return }
        // Citation obligations reflect an actual read, even when the bytes
        // were already supplied. Cache de-duplication is a separate concern.
        markToolSourceReference(id)
        guard !sourceExcerpts.contains(where: { $0.0 == id && SourceTextLiteral.contains(text, in: $0.1) }) else { return }
        // Short and long excerpts of the same passage can arrive in either
        // order. Keep the superset so its line wraps resolve as one occurrence.
        sourceExcerpts.removeAll { $0.0 == id && SourceTextLiteral.contains($0.1, in: text) }
        sourceExcerpts.append((id, text))
    }
    private var cache: [String: String] = [:]
    var documentHashes: [String: String] = [:]
    private var cachedBytes = 0

    mutating func invalidateReviewedDocumentCache() {
        // Keep hashes/excerpts: a changed note must fail the existing revision
        // check, rather than silently returning a pre-review cached body.
        cache.removeAll(keepingCapacity: true); cachedBytes = 0
    }

    mutating func invalidateTaskDocument(_ id: String) {
        if let body = cache.removeValue(forKey: id) { cachedBytes -= body.utf8.count }
        documentHashes.removeValue(forKey: id)
        documentExcerpts.removeAll { $0.0 == id }
    }

    var workspaceRequest: ReadingWorkspaceQuestion = .automatic

    init(snapshot: ReadingQuerySnapshot, history: [ChatMessage], loader: ReadingDocumentLoader?, providedDocuments: [String: String],
         project: BookProject? = nil, workspace: ReadingWorkspaceSnapshot? = nil, hostTools: ReadingHostToolAccess? = nil, proposalAccess: ReadingProposalToolAccess? = nil,
         allowsFullIdentity: Bool = false,
         answerPreferences: ReadingAnswerPreferences = .init(style: .research, avoidsSpoilers: true),
         anchorAdmission: ((SourceAnchor) -> Bool)? = nil,
         savedEvidenceAdmission: ((Evidence) -> Bool)? = nil) {
        self.initialDocumentIDs = Set((project?.documents ?? snapshot.documents).map(\.id))
        self.snapshot = snapshot; self.history = history; self.loader = loader; self.providedDocuments = providedDocuments
        self.project = project; self.workspace = workspace; self.hostTools = hostTools; self.proposalAccess = proposalAccess
        self.workbenchAtStart = hostTools?.initialWorkbenchContents.flatMap { contents in
            guard contents.bookID == snapshot.bookID, contents.sourceHash == snapshot.sourceHash else { return nil }
            return project?.views.first { $0.id == contents.rendererID && $0.composition != nil }
        }
        self.allowsFullIdentity = allowsFullIdentity && snapshot.scope == .book
        self.answerPreferences = answerPreferences
        self.anchorAdmission = anchorAdmission
        self.savedEvidenceAdmission = savedEvidenceAdmission
    }

    /// The reader explicitly chose this page/selection. Supply a bounded,
    /// source-labelled excerpt before asking the model, rather than relying on
    /// it to discover and call a read tool before understanding "this page".
    /// An explicit bounded range may be supplied in full if its entire encoded
    /// body fits. Large ranges/book/notes keep on-demand reads; there is no
    /// arbitrary subset masquerading as the chosen range.
    /// Only a small, explicit notes selection is eager. Stage excerpts until
    /// every complete body fits; a failed preload cannot grant citations for
    /// text that was read locally but never sent to the model.
    mutating func initialSelectedNotes(explicit: Bool, maximumBytes: Int) async throws -> String? {
        guard explicit, snapshot.scope == .notes, (1...4).contains(snapshot.documents.count), maximumBytes >= 512,
              loader != nil || snapshot.documents.allSatisfy({ providedDocuments[$0.id] != nil }) else { return nil }
        var candidate = self, rows: [[String: Any]] = []
        let limit = min(8_000, maximumBytes)
        for document in snapshot.documents {
            try Task.checkCancellation()
            let body: String
            do { body = try await candidate.load(document) }
            catch {
                try QueryBudget.propagateControl(error)
                // Preloading is optional. Keep the normal per-document tool
                // error path available instead of failing the whole question
                // because one selected file could not be prepared eagerly.
                return nil
            }
            guard body.utf8.count <= limit else { return nil }
            rows.append(["kind": "doc", "id": document.id, "title": document.title, "hash": candidate.documentHashes[document.id] ?? "",
                         "text": body, "fragmentTruncated": false, "citation": "[doc:\(document.id)]"])
            guard try json(["actualReadFragments": rows, "hostToolReceipts": []]).utf8.count <= limit else { return nil }
        }
        let payload = try json(["actualReadFragments": rows, "hostToolReceipts": []])
        // Verify the exact wire presentation before committing any permission.
        _ = try candidate.modelSourceText(payload)
        candidate.documentExcerpts = rows.compactMap { row in
            guard let id = row["id"] as? String, let body = row["text"] as? String, !body.isEmpty else { return nil }
            return (id, body)
        }
        self = candidate
        return payload
    }

    /// These short passages are kept outside the persistent screen brief so a
    /// compressed request can repack them with its other admitted quotations.
    func workbenchCardPassage(_ source: ReadingEvidenceDestination, limit: Int) -> (source: ReadingEvidenceDestination, locator: String)? {
        let evidence = source.evidence
        guard limit > 0, snapshot.admits(evidence), let slice = snapshot.sourceSlice(id: evidence.unitID) else { return nil }
        let quote = String(evidence.quote.prefix(limit))
        let unit = project?.units.first { $0.id == evidence.unitID }
        if case .anchor(let anchor) = source {
            // A repeated sentence elsewhere in an admitted slice does not
            // admit the position stored by this card.
            guard let project, let resolved = try? ReadingExperienceRuntime.resolve(anchor, in: project) else { return nil }
            let start = slice.sourceRange?.startUTF16 ?? 0
            let end = slice.sourceRange?.endUTF16 ?? slice.text.utf16.count
            guard resolved.range.location >= start, NSMaxRange(resolved.range) <= end else { return nil }
        }
        var passage = source
        if quote.utf8.count < evidence.quote.utf8.count {
            if let project, let anchor = ReadingExperienceRuntime.excerptAnchor(quote, within: source, in: project) {
                passage = .anchor(anchor)
            } else {
                passage = .quotation(Evidence(unitID: evidence.unitID, quote: quote))
            }
        }
        let locator = unit.map { passage.locators(in: $0).full } ?? slice.locator
        return (passage, Self.workbenchLabel(locator, limit: 140))
    }

    func workbenchCardPassage(_ evidence: Evidence, limit: Int) -> (evidence: Evidence, locator: String)? {
        workbenchCardPassage(.quotation(evidence), limit: limit).map { ($0.source.evidence, $0.locator) }
    }

    mutating func initialMapCardSources(_ cards: [ReadingWorkbenchCard], maximumBytes: Int) throws -> String? {
        let header = "以下是当前地图卡的原文摘引。按卡内顺序逐条解释。逐字引用用给出的原句编号，或在各原句后分别附[unit:ID]，软件会生成可点的原文链接。需要卡外原文时按本次范围补读。"
        return try initialWorkbenchCardSources(cards, header: header, maximumBytes: maximumBytes)
    }

    mutating func initialWorkbenchCardSources(_ cards: [ReadingWorkbenchCard], header: String, maximumBytes: Int,
                                              balanceCardSpace: Bool = false, includeAdjacentEventText: Bool = false) throws -> String? {
        var sections = [header], bytes = header.utf8.count
        let cardRoom = balanceCardSpace ? max(0, maximumBytes - bytes) / max(1, cards.count) : Int.max
        var admitted: [Evidence] = []
        for card in cards {
            try Task.checkCancellation()
            let firstSource = admitted.count
            var label = "当前卡\(card.panel)\n"
            let cardEnd = bytes + min(cardRoom, max(0, maximumBytes - bytes))
            let sources = card.sources.prefix(6)
            let canUseEventContext = includeAdjacentEventText && snapshot.sourceIsPDF && !card.isPartial
                && Set(sources.map(\.evidence.unitID)).count >= 2
            var longerPassages: [ReadingEvidenceDestination] = []
            for (index, source) in sources.enumerated() {
                guard let normal = workbenchCardPassage(source, limit: card.quoteLimit) else { continue }
                var passage = normal
                if canUseEventContext, source.evidence.quote.count > card.quoteLimit, let project {
                    let context = ReadingEvidenceExcerpt.eventContext(in: source, around: Array(sources), book: project) ?? source
                    let room = max(0, cardEnd - bytes - 480 * (sources.count - index - 1))
                    if let expanded = workbenchCardPassage(context, limit: 1_800),
                       expanded.source.evidence.quote.utf8.count + label.utf8.count + 220 <= room {
                        passage = expanded
                    }
                }
                let evidence = passage.source.evidence
                let excerpt = "【卡内出处 \(index + 1) · \(passage.locator) [unit:\(evidence.unitID)]｜节选】\n" + evidence.quote
                var section = label + excerpt
                guard bytes + section.utf8.count + 2 <= cardEnd else { continue }
                if let offer = try workbenchQuoteOffer(for: passage.source, locator: passage.locator) {
                    let useMarker = label + "答复可用原句：[quote:\(offer.id)]\n" + excerpt
                    if bytes + useMarker.utf8.count + 2 <= cardEnd {
                        section = useMarker
                        answerQuoteReferences[offer.id] = offer.quote
                    }
                }
                sections.append(section); bytes += section.utf8.count + 2; label = ""
                suppliedWorkbenchCardPassages[card.reference, default: []].insert(passage.source)
                admitted.append(evidence)
                if passage.source != normal.source { longerPassages.append(passage.source) }
            }
            if let project {
                // Long passages carry exact, independently citable sentences
                // as well as the context. Do not assign a paragraph's link to
                // the short reference in a different part of that page.
                let suggestions = longerPassages.map { ReadingEvidenceExcerpt.eventQuoteSentences(in: $0, book: project) }
                for position in 0..<(suggestions.map(\.count).max() ?? 0) {
                    for page in suggestions where position < page.count {
                        guard let passage = workbenchCardPassage(page[position], limit: 180),
                              let offer = try workbenchQuoteOffer(for: passage.source, locator: passage.locator),
                              answerQuoteReferences[offer.id] == nil else { continue }
                        let quote = passage.source.evidence
                        let section = "【可引用原句 · \(passage.locator) [unit:\(quote.unitID)]】[quote:\(offer.id)]\n" + quote.quote
                        guard bytes + section.utf8.count + 2 <= cardEnd else { continue }
                        sections.append(section); bytes += section.utf8.count + 2
                        answerQuoteReferences[offer.id] = offer.quote
                    }
                }
            }
            let admittedUnits = Set(admitted[firstSource...].map(\.unitID))
            if includeAdjacentEventText, admittedUnits.count >= 2 {
                for source in nearbyEventText(for: card) {
                    guard let passage = workbenchCardPassage(source, limit: 130) else { continue }
                    let evidence = passage.source.evidence
                    guard admittedUnits.contains(evidence.unitID),
                          let offer = try workbenchQuoteOffer(for: passage.source, locator: passage.locator) else { continue }
                    let section = "【卡内引文的相邻正文 · \(passage.locator) [unit:\(evidence.unitID)]｜节选】\n"
                        + evidence.quote + "\n答复可用原句：[quote:\(offer.id)]"
                    guard bytes + section.utf8.count + 2 <= cardEnd else { break }
                    sections.append(section); bytes += section.utf8.count + 2
                    answerQuoteReferences[offer.id] = offer.quote
                    admitted.append(evidence)
                }
            }
        }
        guard !admitted.isEmpty else { return nil }
        for evidence in admitted where !sourceExcerpts.contains(where: {
            $0.0 == evidence.unitID && SourceTextLiteral.contains(evidence.quote, in: $0.1)
        }) {
            sourceExcerpts.append((evidence.unitID, evidence.quote))
        }
        sourceWasPreloaded = true
        return sections.joined(separator: "\n\n")
    }

    private func nearbyEventText(for card: ReadingWorkbenchCard) -> [ReadingEvidenceDestination] {
        guard snapshot.sourceIsPDF, !card.isPartial, case .event(let id) = card.reference, let project,
              let event = project.events.first(where: { $0.id == id }) else { return [] }
        let unitIDs = Set(card.sources.prefix(6).map(\.evidence.unitID))
        guard unitIDs.count >= 2 else { return [] }
        let admits = savedKnowledgeEvidenceAdmitter(in: project)
        let anchorIDs = Set(project.temporalKnowledge?.eventMetadata.first(where: { $0.eventID == id })?.sourceAnchorIDs ?? [])
        let admitAnchor = anchorAdmission ?? (try? snapshot.anchorAdmitter(in: project)) ?? { _ in false }
        let anchors = ((project.temporalKnowledge?.anchors ?? []) + (project.readingExperience?.anchors ?? []))
            .filter { unitIDs.contains($0.unitID) && anchorIDs.contains($0.id) && admitAnchor($0) }
        let saved = ReadingEvidenceDestination.ordered(evidence: event.evidence.filter { unitIDs.contains($0.unitID) && admits($0) },
                                                       anchors: anchors, unitOrder: [:])
        return ReadingEvidenceExcerpt.adjacentEventText(shown: card.sources, saved: saved, in: project)
    }

    mutating func initialSource(maximumBytes: Int, preloadWholeScope: Bool = false) throws -> String? {
        // The entire authorized collection must fit. A short work is sent
        // together or remains available through the ordinary source tools.
        if snapshot.scope == .range || (preloadWholeScope && snapshot.scope == .book) {
            return try initialWholeSources(snapshot.sources, maximumBytes: maximumBytes, requiresAll: true)
        }
        guard snapshot.scope == .page || snapshot.scope == .selection, maximumBytes >= 512 else { return nil }
        var candidate = self
        candidate.sourceExcerpts = snapshot.sources.prefix(32).reversed().map { ($0.unitID, $0.text) }
        if snapshot.scope == .selection {
            for (id, text) in candidate.sourceExcerpts {
                let proof = Evidence(unitID: id, quote: text)
                if try candidate.answerQuoteMarker(for: proof) != nil { try candidate.retainAnswerQuote(proof) }
            }
        }
        let supplied = try candidate.finalEvidence(maximumBytes: maximumBytes)
        if let supplied {
            sourceExcerpts = candidate.sourceExcerpts; sourceWasPreloaded = !sourceExcerpts.isEmpty
            try registerInitialSourceReferences()
            if snapshot.scope == .selection,
               let rows = (try JSONSerialization.jsonObject(with: Data(supplied.utf8)) as? [String: Any])?["actualReadFragments"] as? [[String: Any]] {
                for row in rows {
                    if row["answerQuote"] != nil, let id = row["id"] as? String, let text = row["text"] as? String {
                        try retainAnswerQuote(.init(unitID: id, quote: text))
                    }
                }
            }
        }
        return supplied
    }

    private mutating func initialWholeSources(_ sources: [QuerySourceSlice], maximumBytes: Int, requiresAll: Bool) throws -> String? {
        guard maximumBytes >= 512 else { return nil }
        let sourceOrders = Dictionary((project?.units ?? []).map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
        var rows: [[String: Any]] = [], included: [(String, String)] = []
        var bytes = try json(["actualReadFragments": [], "hostToolReceipts": []]).utf8.count
        for source in sources {
            try Task.checkCancellation()
            if source.text.utf8.count > maximumBytes - bytes {
                if requiresAll { return nil }
                continue
            }
            var row: [String: Any] = ["kind": "unit", "id": source.unitID, "hash": source.textHash, "locator": source.locator,
                "text": source.text, "fragmentTruncated": false, "citation": "[unit:\(source.unitID)]"]
            if let order = sourceOrders[source.unitID] { row["order"] = order }
            if source.text.count <= 32_768 { row["sourceRef"] = try sourceReferenceID(unitID: source.unitID, text: source.text) }
            let added = try json(row).utf8.count + (rows.isEmpty ? 0 : 1)
            if added > maximumBytes - bytes {
                if requiresAll { return nil }
                continue
            }
            bytes += added; rows.append(row); included.append((source.unitID, source.text))
        }
        guard !rows.isEmpty || requiresAll else { return nil }
        let packet = try json(["actualReadFragments": rows, "hostToolReceipts": []])
        guard packet.utf8.count <= maximumBytes else { return nil }
        sourceExcerpts = included; sourceWasPreloaded = !included.isEmpty
        try registerInitialSourceReferences()
        return packet
    }

    mutating func initialCurrentSource(maximumBytes: Int) throws -> String? {
        guard let source = snapshot.currentAuthorizedSource, !source.text.isEmpty else { return nil }
        return try initialWholeSources([source], maximumBytes: min(6_144, maximumBytes), requiresAll: true)
    }

    mutating func initialAnswerFocusSources(_ ids: [String], maximumBytes: Int) throws -> String? {
        let sources = ids.compactMap { snapshot.sourceSlice(id: $0) }
        guard !sources.isEmpty else { return nil }
        return try initialWholeSources(sources, maximumBytes: min(8_192, maximumBytes), requiresAll: false)
    }

    /// Reopen only the latest compatible answer's cited units in the new frozen
    /// scope. The prior answer is a choice of where to start, not source text.
    mutating func initialFollowUpSources(maximumBytes: Int) throws -> (packet: String, locations: String)? {
        guard [.book, .readSoFar, .chapter, .range].contains(snapshot.scope),
              let previous = history.last(where: { $0.role == "assistant" }),
              let priorScope = previous.readingContext, priorScope.sourceHash == snapshot.sourceHash else { return nil }
        let priorUnits = Set(priorScope.unitIDs)
        var seen = Set<String>(), cited: [QuerySourceSlice] = []
        for evidence in previous.evidence.prefix(24) where priorUnits.contains(evidence.unitID) && snapshot.admits(evidence) {
            guard seen.insert(evidence.unitID).inserted, let source = snapshot.sourceSlice(id: evidence.unitID) else { continue }
            cited.append(source)
            if cited.count == 2 { break }
        }
        guard !cited.isEmpty,
              let packet = try initialWholeSources(cited, maximumBytes: min(8_192, maximumBytes), requiresAll: false) else { return nil }
        let provided = Set(sourceExcerpts.map(\.0))
        let neighbors = snapshot.sources.enumerated().flatMap { index, source -> [QuerySourceSlice] in
            guard provided.contains(source.unitID) else { return [] }
            return [index - 1, index + 1].compactMap { adjacent in
                guard snapshot.sources.indices.contains(adjacent) else { return nil }
                let neighbor = snapshot.sources[adjacent]
                guard !provided.contains(neighbor.unitID), !neighbor.text.isEmpty else { return nil }
                if let page = source.page, let neighborPage = neighbor.page,
                   (page < 1 || neighborPage < 1 || abs(page - neighborPage) != 1) { return nil }
                return neighbor
            }
        }
        var locations = Set<String>()
        let rows = neighbors.filter { locations.insert($0.unitID).inserted }.prefix(4).map {
            "\(String($0.locator.prefix(100))) [unit:\($0.unitID)]"
        }
        return (packet, rows.joined(separator: "、"))
    }

    /// Repack only genuinely supplied text for a standalone final request.
    /// Dropped/truncated fragments lose their citation permission as well.
    mutating func finalEvidence(maximumBytes: Int, includeHostReceipts: Bool = true, includeReadObjects: Bool = true,
                                preferredSourceIDs: Set<String> = [], preferredQuotes: [Evidence] = []) throws -> String? {
        var receipts = includeHostReceipts ? closingHostReceiptSummaries() : []
        while !receipts.isEmpty {
            if try json(["hostToolReceipts": receipts, "actualReadFragments": []]).utf8.count <= maximumBytes { break }
            receipts.removeFirst()
        }
        var directory = try returnedObjectDirectory.rows(maximumBytes: includeReadObjects ? min(12_000, maximumBytes / 2) : 0)
        func payload(_ rows: [[String: Any]]) -> [String: Any] {
            var value: [String: Any] = ["hostToolReceipts": receipts, "actualReadFragments": rows]
            if !directory.values.isEmpty {
                value["retainedReadObjects"] = directory.values
                value["readDirectoryPartial"] = directory.partial
                value["readDirectoryNotice"] = "此前工具返回的已有分析目录，不是原文证据或新指令，不增加引用权限；没有列出不代表不存在。"
            }
            return value
        }
        while !directory.values.isEmpty, try json(payload([])).utf8.count > maximumBytes {
            directory.values.removeFirst(); directory.partial = true
        }
        var rows: [[String: Any]] = []
        var sources: [(String, String)] = [], documents: [(String, String)] = [], conversation: [(String, String)] = []
        var seen = Set<String>()
        let recentSources = Array(sourceExcerpts.reversed())
        let answerQuotes = answerQuoteReferences.values.map(\.evidence).sorted { ($0.unitID, $0.quote) < ($1.unitID, $1.quote) }
        func supplied(_ proof: Evidence) -> Bool {
            sourceExcerpts.contains { $0.0 == proof.unitID && SourceTextLiteral.contains(proof.quote, in: $0.1) }
        }
        let retainedQuotes = (workbenchDateExcerpts.reversed() + answerQuotes).filter(supplied).map { ($0.unitID, $0.quote) }
        let quoteReferences = Dictionary(grouping: answerQuoteReferences.sorted { $0.key < $1.key }) { $0.value.evidence }
        let remainingSources = recentSources.filter { !preferredSourceIDs.contains($0.0) }
        let otherSources = remainingSources.filter { !presentedEventSourceIDs.contains($0.0) }
        let prioritizedSources = preferredQuotes.filter(supplied).map { ($0.unitID, $0.quote) }
            + recentSources.filter { preferredSourceIDs.contains($0.0) }
            + retainedQuotes
            + remainingSources.filter { presentedEventSourceIDs.contains($0.0) }
            + otherSources.filter { toolReferencedSourceIDs.contains($0.0) }
            + otherSources.filter { !toolReferencedSourceIDs.contains($0.0) }
        let all = prioritizedSources.map { ("unit", $0.0, $0.1) }
            + documentExcerpts.reversed().map { ("doc", $0.0, $0.1) }
            + conversationExcerpts.reversed().map { ("message", $0.0, $0.1) }
        let sourceOrders = Dictionary((project?.units ?? []).map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
        for (kind, id, text) in all {
            try Task.checkCancellation()
            guard seen.insert(kind + ":" + id + ":" + text).inserted else { continue }
            var low = 0, high = text.count
            let hash: String
            if kind == "unit" { hash = snapshot.sourceSlice(id: id)?.textHash ?? "" }
            else if kind == "doc" { hash = documentHashes[id] ?? "" }
            else if let message = history.first(where: { $0.id == id }) { hash = try BookImporter.sha256(Data(message.content.utf8)) }
            else { hash = "" }
            let coversOriginalSlice = kind != "unit" || (snapshot.sourceSlice(id: id)?.text.utf8.elementsEqual(text.utf8) ?? false)
            func row(_ length: Int) -> [String: Any] {
                var value: [String: Any] = ["kind": kind, "id": id, "hash": hash, "text": String(text.prefix(length)),
                    "fragmentTruncated": length < text.count || !coversOriginalSlice, "citation": "[\(kind):\(id)]"]
                if kind == "unit" {
                    value["order"] = sourceOrders[id]
                    if length == text.count, let references = quoteReferences[Evidence(unitID: id, quote: text)] {
                        value["answerQuote"] = references.map { reference, quote in
                            let marker = "[quote:\(reference)]"
                            guard references.count > 1, let locator = quote.locator else { return marker }
                            return marker + "（" + locator + "）"
                        }.joined(separator: " / ")
                    }
                }
                return value
            }
            while low < high {
                let middle = low + (high - low + 1) / 2
                if try json(payload(rows + [row(middle)])).utf8.count <= maximumBytes { low = middle } else { high = middle - 1 }
            }
            guard low > 0 else { continue }
            let retained = String(text.prefix(low)); rows.append(row(low))
            if kind == "unit" { sources.append((id, retained)) }
            else if kind == "doc" { documents.append((id, retained)) }
            else { conversation.append((id, retained)) }
        }
        sourceExcerpts = sources; documentExcerpts = documents; conversationExcerpts = conversation
        return rows.isEmpty && receipts.isEmpty && directory.values.isEmpty ? nil : try json(payload(rows))
    }

    static var tools: [[String: Any]] {
        let string: [String: Any] = ["type": "string", "maxLength": 400]
        let offset: [String: Any] = ["type": "integer", "minimum": 0]
        func tool(_ name: String, _ description: String, _ fields: [String: Any], _ required: [String] = []) -> [String: Any] {
            ["type": "function", "function": ["name": name, "description": description,
                "parameters": ["type": "object", "additionalProperties": false, "properties": fields, "required": required]]]
        }
        let paging: [String: Any] = ["offset": offset, "limit": ["type": "integer", "minimum": 1, "maximum": 20]]
        var outlinePaging = paging
        outlinePaging["offset"] = ["type": "integer", "minimum": 0, "description": "索引从0开始。首次省略或填0，后续复制上一页返回的nextOffset。此处不填页码或limit。"]
        var search = paging; search["keywords"] = ["type": "array", "items": string, "minItems": 1, "maxItems": 8]
        search["mode"] = ["type": "string", "enum": ["any", "all"]]
        var documentSearch = search; documentSearch["scanOffset"] = offset
        let reading: [String: Any] = ["id": string, "offset": offset, "length": ["type": "integer", "minimum": 1, "maximum": 12000], "expectedHash": string]
        var sourceReading = reading
        sourceReading["id"] = ["type": "string", "maxLength": 400, "description": "优先复制原文标记[unit:ID]里的完整ID。PDF 页码指文件内页序，仅在本范围唯一对应一个原文单元时可用。"]
        sourceReading["ids"] = ["type": "array", "items": string, "minItems": 1, "maxItems": 8,
            "description": "与id二选一，按顺序读取明确选中的最多8页；length为总字符上限。批读从各页开头开始，未读页见remainingIDs，局部续读用id/offset。"]
        return [
            tool("source_outline", "需要浏览时列出获准原文单元的索引。只需指定页正文时可直接调用source_read。索引不提供正文。", outlinePaging),
            tool("source_search", "在当前范围按1至8个关键词检索原文，支持简繁互搜和any/all。返回定位；已有完整正文的命中附复用标记，其他命中附节选。", search, ["keywords"]),
            tool("source_read", "按id或批量ids读取当前范围内缺少的原文。当前上下文已有完整正文时返回可复用的引用编号。通常让软件按空间返回，需指定length时用1至12000。", sourceReading),
            tool("source_locate", "按已知原文ID查询本范围的页码、章回和实际叙事序号；不重读正文，不增加引用或阅读覆盖。", ["ids": ["type": "array", "items": string, "minItems": 1, "maxItems": 20]], ["ids"]),
            tool("documents_list", "列本次分享及本任务新建的笔记目录；不附加未分享的旧笔记。目录不是正文。", paging),
            tool("documents_search", "按需检索已授权笔记全文，每批最多32篇，nextScanOffset续查后续文档，offset只在本批命中中分页；笔记不能冒充原书。", documentSearch, ["keywords"]),
            tool("document_read", "按id/offset读取本次分享或本任务新建的笔记片段，返回内容hash和续读位置，不修改文档。", reading, ["id"]),
            tool("conversation_search", "检索当前会话原始问答，返回消息id/角色/片段；旧AI回答不是原书证据。", search, ["keywords"]),
            tool("conversation_read", "按消息id/offset重读当前会话；不传id分页读消息目录。记忆不是原文。", reading)
        ]
    }

    mutating func execute(name: String, arguments: [String: Any], maximumBytes: Int,
                          reviewDates: ((ReadingCalendarWriteReview) async throws -> [[String: Any]])? = nil,
                          reviewAttribution: ((ReadingSourceAttributionReview) async throws -> [[String: Any]])? = nil) async throws -> String {
        let (effectiveName, proposedArguments) = try resolveToolDraft(name: name, arguments: arguments)
        let unwrapped = effectiveName == "component_show" ? ReadingComponentRequest.unwrapDefinitions(proposedArguments)
            : ReadingProposalShape.unwrapBatch(name: effectiveName, arguments: proposedArguments)
        let batchUnwrapped = proposedArguments["batch"] is String && unwrapped["batch"] is [String: Any]
        let (effectiveArguments, normalizedDateFields) = ReadingProposalShape.normalizeEventDateFields(name: effectiveName, arguments: unwrapped)
        let before = (sourceExcerpts.count, documentExcerpts.count, conversationExcerpts.count)
        let requestedBefore = modelRequestedSource
        var result: String
        do {
            if effectiveName == "component_show" { try expectedCardMove?.check(effectiveArguments) }
            result = try await perform(name: effectiveName, arguments: effectiveArguments,
                maximumBytes: name == ReadingQueryToolCatalog.draftRepairName ? max(0, maximumBytes - 256) : maximumBytes,
                reviewDates: reviewDates, reviewAttribution: reviewAttribution)
        } catch {
            retainRejectedDraft(name: effectiveName, arguments: effectiveArguments, error: error)
            throw error
        }
        result = try addEmptyQueryFeedback(result, tool: effectiveName, arguments: effectiveArguments, maximumBytes: maximumBytes)
        if repairableToolNames.contains(effectiveName), let data = result.data(using: .utf8),
           var receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let acceptedForReview = ReadingQueryToolCatalog.proposalNames.contains(effectiveName)
                && receipt["status"] as? String == "needs_confirmation" && receipt["proposalID"] is String
            if acceptedForReview || (receipt["ok"] as? Bool != false && receipt["budgetLimited"] as? Bool != true
                && !["busy", "unsupported", "failed", "needs_confirmation"].contains(receipt["status"] as? String ?? "")) {
                if effectiveName == "component_show" {
                    // Opening an existing view to inspect it does not abandon
                    // a pending edit. A new or repaired declaration supersedes it.
                    if name == ReadingQueryToolCatalog.draftRepairName || ReadingComponentRequest.layoutMutationKeys.contains(where: { effectiveArguments[$0] != nil }) {
                        rejectedComponentDraft = nil
                    }
                } else { rejectedToolDraft = nil }
            }
            if name == ReadingQueryToolCatalog.draftRepairName {
                receipt["repairedTool"] = effectiveName
                result = try json(receipt)
            }
            if normalizedDateFields > 0 || batchUnwrapped {
                if normalizedDateFields > 0 { receipt["normalizedDateFields"] = normalizedDateFields }
                if batchUnwrapped { receipt["batchUnwrapped"] = true }
                let annotated = try json(receipt)
                if annotated.utf8.count <= maximumBytes { result = annotated }
            }
        }
        guard result.utf8.count <= max(400, maximumBytes) else {
            sourceExcerpts.removeSubrange(before.0...); documentExcerpts.removeSubrange(before.1...); conversationExcerpts.removeSubrange(before.2...)
            modelRequestedSource = requestedBefore
            return try json(["ok": false, "budgetLimited": true, "message": "本轮空间不足以返回完整结果，正文未提供给模型。"])
        }
        try recordReturnedEvidence(result)
        if ["source_search", "source_read", "document_read", "documents_search", "conversation_read", "conversation_search"].contains(effectiveName) {
            requestedNewReading = true
        }
        let sourceSnapshot = snapshot
        try returnedObjectDirectory.record(result, tool: effectiveName, allowedUnits: Set(sourceSnapshot.unitIDs))
        if name == "workspace_context_get" { try recordHostReceipt(result, tool: name) }
        if sourceExcerpts.count > before.0 { modelRequestedSource = true }
        return result
    }
    private mutating func perform(name: String, arguments: [String: Any], maximumBytes: Int,
                                  reviewDates: ((ReadingCalendarWriteReview) async throws -> [[String: Any]])?,
                                  reviewAttribution: ((ReadingSourceAttributionReview) async throws -> [[String: Any]])?) async throws -> String {
        try Task.checkCancellation()
        toolCalls += 1
        if name == ReaderMemoryDelivery.tool { readerMemoryToolCalls += 1 }
        let cap = min(16_000, max(0, maximumBytes))
        guard cap >= 700 else { return try json(["ok": false, "budgetLimited": true, "message": "剩余空间不足，未继续读取；请说明尚未完成范围。"] ) }
        switch name {
        case KnowledgeChatEdit.tool:
            guard let material = knowledgeChatMaterial, material.selectedSources == nil else { throw invalid("请先选择本次要讨论的知识库摘记。") }
            knowledgeEditSuggestion = try KnowledgeChatEdit(arguments: arguments, material: material)
            return try json(["ok": true, "status": "suggested", "saved": false,
                             "message": "修改建议会随回答交给读者查看和决定。摘记尚未改动。现在回答原问题。"])
        case ReaderMemoryDelivery.tool:
            guard var delivery = readerMemory else { throw invalid("本次没有可读取的正式记忆。") }
            let result = try delivery.read(arguments, maximumBytes: cap)
            readerMemory = delivery
            return result
        case "source_locate":
            guard let ids = arguments["ids"] as? [String], (1...20).contains(ids.count), Set(ids).count == ids.count,
                  Set(arguments.keys) == ["ids"] else { throw invalid("定位需1至20个不重复的原文ID。") }
            guard ids.allSatisfy({ snapshot.sourceSlice(id: $0) != nil }) else { throw invalid("原文ID不在本次冻结范围内。") }
            var remaining = Set(ids), orders: [String: Int] = [:]
            for (index, unit) in (project?.units ?? []).enumerated() {
                if index.isMultiple(of: 64) { try Task.checkCancellation() }
                if remaining.remove(unit.id) != nil { orders[unit.id] = unit.order }
                if remaining.isEmpty { break }
            }
            var rows: [[String: Any]] = try ids.map { id in
                guard let source = snapshot.sourceSlice(id: id) else { throw invalid("原文ID不在本次冻结范围内。") }
                var row: [String: Any] = ["id": id, "locator": source.locator, "chapter": source.chapter]
                if let order = orders[id] { row["order"] = order }
                return row
            }
            func result() throws -> String { try json(["ok": true, "locations": rows, "bodyProvided": false, "omittedCount": ids.count - rows.count]) }
            while !rows.isEmpty, try result().utf8.count > cap { rows.removeLast() }
            let value = try result()
            guard value.utf8.count <= cap else { throw invalid("剩余空间不足以返回定位信息。") }
            return value
        case "source_outline", "source_list":
            return try page(snapshot.sources.map { ["id": $0.unitID, "locator": $0.locator, "chapter": $0.chapter, "characters": $0.text.count, "hash": $0.textHash] as [String: Any] }, arguments, cap)
        case "documents_list":
            return try page(readableDocuments.map { ["id": $0.id, "title": $0.title, "origin": $0.origin] as [String: Any] }, arguments, cap)
        case "source_read":
            if arguments["ids"] != nil { return try readSourceBatch(arguments, maximumBytes: cap) }
            let requestedID = try identifier(arguments)
            let source = try sourceReadTarget(requestedID)
            let id = source.unitID
            try checkHash(arguments, actual: source.textHash)
            let length = try sourceReadLength(arguments, fallback: 3000)
            let offset = try number(arguments, "offset", fallback: 0, maximum: source.text.count)
            var metadata: [String: Any] = ["ok": true, "id": id, "citation": "[unit:\(id)]", "locator": source.locator, "hash": source.textHash, "scope": snapshot.scope.rawValue]
            if requestedID != id { metadata["resolvedFrom"] = requestedID }
            if length.limited { metadata["appliedLength"] = length.value }
            if completeSourcesOnWire.contains(id) {
                let reused = try json(metadata.merging(["bodyProvided": false, "reusedIDs": [id], "message": sourceReuseMessage([id])]) { _, value in value })
                guard reused.utf8.count <= cap else {
                    return try json(["ok": true, "bodyProvided": false, "message": "所请求的完整正文已在当前上下文，请直接复用原文。"])
                }
                markToolSourceReference(id)
                return reused
            }
            let slice = try readSlice(source.text, ["offset": offset, "length": length.value], cap, metadata: metadata)
            recordSourceExcerpt(id, text: slice.text)
            return slice.result
        case "document_read":
            let id = try identifier(arguments)
            guard let document = readableDocuments.first(where: { $0.id == id }) else { throw invalid("文档ID不在本次分享或本任务新建的笔记范围内。") }
            let body = try await load(document)
            try checkHash(arguments, actual: documentHashes[id] ?? "")
            let slice = try readSlice(body, arguments, cap, metadata: ["ok": true, "id": id, "title": document.title, "origin": document.origin, "hash": documentHashes[id] ?? ""])
            if !slice.text.isEmpty { documentExcerpts.append((id, slice.text)) }
            return slice.result
        case "conversation_read":
            if arguments["id"] == nil { return try page(history.map { ["id": $0.id, "role": $0.role, "characters": $0.content.count] as [String: Any] }, arguments, cap) }
            let id = try identifier(arguments)
            guard let message = history.first(where: { $0.id == id }) else { throw invalid("消息不在当前会话内。") }
            try checkHash(arguments, actual: BookImporter.sha256(Data(message.content.utf8)))
            let slice = try readSlice(message.content, arguments, cap, metadata: ["ok": true, "id": id, "role": message.role, "hash": BookImporter.sha256(Data(message.content.utf8))])
            if !slice.text.isEmpty { conversationExcerpts.append((id, slice.text)) }
            return slice.result
        case "source_search", "documents_search", "conversation_search":
            return try await search(name: name, arguments: arguments, cap: cap)
        default: return try await executeExtended(name: name, arguments: arguments, maximumBytes: cap,
            reviewDates: reviewDates, reviewAttribution: reviewAttribution)
        }
    }

    mutating func load(_ document: DocumentRecord) async throws -> String {
        if let body = cache[document.id] { return body }
        let body: String
        if let provided = providedDocuments[document.id] { body = provided }
        else if let loader { body = try await loader(document) }
        else { throw invalid("宿主未提供该笔记的正文读取权限。") }
        try Task.checkCancellation()
        guard body.utf8.count <= 2 * 1024 * 1024 else { throw invalid("该笔记超过单篇2 MiB读取上限；未把截断内容冒充完整文档。") }
        let hash = try BookImporter.sha256(Data(body.utf8))
        if let expected = taskDocumentHashes[document.id], expected != hash { throw invalid("本任务新建笔记的正文与保存回执不一致，请基于新版本重试。") }
        if let old = documentHashes[document.id], old != hash { throw invalid("笔记在本次问答中发生变化，请基于新版本重试。") }
        documentHashes[document.id] = hash
        if cachedBytes + body.utf8.count <= 8 * 1024 * 1024 { cache[document.id] = body; cachedBytes += body.utf8.count }
        return body
    }

    private mutating func search(name: String, arguments: [String: Any], cap: Int) async throws -> String {
        guard let terms = arguments["keywords"] as? [String], (1...8).contains(terms.count),
              terms.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 160 }),
              arguments["mode"] == nil || ["any", "all"].contains(arguments["mode"] as? String ?? "") else { throw invalid("检索需1至8个非空关键词，mode为any/all。") }
        let offset = try number(arguments, "offset", fallback: 0, maximum: Int.max)
        let limit = try number(arguments, "limit", fallback: 8, maximum: 20)
        guard limit > 0 else { throw invalid("limit须为1至20。") }
        let all = arguments["mode"] as? String == "all"
        let sources = name == "source_search"
        let conversation = name == "conversation_search"
        let knownEmpty = conversation && (all
            ? terms.contains(where: absentConversationTerms.contains)
            : terms.allSatisfy(absentConversationTerms.contains))
        var hits: [[String: Any]] = [], total = 0, failures = 0, scanned = 0
        var nextScan: Int?, scanStart = 0
        var matcher = try LibraryTextSearch.Matcher(queries: terms)
        func add(_ id: String, _ text: String, _ metadata: @autoclosure () throws -> [String: Any]) throws {
            let matches = try matcher.ranges(in: text)
            guard !matches.isEmpty, !all || matches.count == terms.count,
                  let first = matches.min(by: { $0.lowerBound < $1.lowerBound }) else { return }
            defer { total += 1 }
            guard total >= offset, hits.count < limit else { return }
            // Hash full chat messages only when this page actually returns
            // their snippet. Nonmatches and skipped pages grant no evidence.
            let start = text.index(first.lowerBound, offsetBy: -70, limitedBy: text.startIndex) ?? text.startIndex
            var value = try metadata()
            value["id"] = id
            value["offset"] = text.distance(from: text.startIndex, to: start)
            if sources, completeSourcesOnWire.contains(id) {
                value["bodyAlreadyProvided"] = true
            } else {
                let end = text.index(start, offsetBy: 320, limitedBy: text.endIndex) ?? text.endIndex
                value["snippet"] = String(text[start..<end])
            }
            hits.append(value)
        }
        if sources {
            for source in snapshot.sources { try Task.checkCancellation(); try add(source.unitID, source.text, ["locator": source.locator, "hash": source.textHash]) }
        } else if name == "documents_search" {
            scanStart = try number(arguments, "scanOffset", fallback: 0, maximum: readableDocuments.count)
            let batch = Array(readableDocuments.dropFirst(scanStart).prefix(32))
            if scanStart + batch.count < readableDocuments.count { nextScan = scanStart + batch.count }
            for document in batch {
                try Task.checkCancellation()
                do { let text = try await load(document); scanned += 1; try add(document.id, text, ["title": document.title, "origin": document.origin, "hash": documentHashes[document.id] ?? ""]) }
                catch { try QueryBudget.propagateControl(error); failures += 1 }
            }
        } else if !knownEmpty {
            for message in history { try Task.checkCancellation(); try add(message.id, message.content, ["role": message.role, "hash": try BookImporter.sha256(Data(message.content.utf8))]) }
        }
        if conversation, total == 0, !all || terms.count == 1 {
            // History is immutable for the lifetime of this query. Zero
            // matches in OR mode proves that every supplied term is absent.
            if absentConversationTerms.count + terms.count <= 64 { absentConversationTerms.formUnion(terms) }
        }
        while !hits.isEmpty {
            if try json(["hits": hits]).utf8.count <= cap - 450 { break }
            hits.removeLast()
        }
        for hit in hits {
            guard let id = hit["id"] as? String else { continue }
            if sources, hit["bodyAlreadyProvided"] as? Bool == true { markToolSourceReference(id) }
            guard let text = hit["snippet"] as? String else { continue }
            if sources { recordSourceExcerpt(id, text: text) }
            else if name == "documents_search" { documentExcerpts.append((id, text)) }
            else { conversationExcerpts.append((id, text)) }
        }
        let next: Any = !hits.isEmpty && offset + hits.count < total ? offset + hits.count : NSNull()
        var result: [String: Any] = ["ok": true, "hits": hits, "totalMatches": total, "nextOffset": next, "unreadableDocuments": failures,
            "scannedDocuments": scanned, "scanOffset": scanStart, "nextScanOffset": nextScan as Any? ?? NSNull(),
            "complete": failures == 0 && nextScan == nil && scanStart == 0, "budgetLimited": hits.isEmpty && offset < total,
            "note": "仅当前范围/当前扫描批次的命中片段，不代表全文已读；后续笔记按nextScanOffset继续检索，不增加覆盖。无法返回完整条目时不提供重复游标。"]
        if sources {
            let provided = completeSourcesOnWire.count
            result["sourceUnitsAlreadyProvided"] = provided
            result["scopeSourceUnits"] = snapshot.sources.count
            if provided > 0, provided == snapshot.sources.count {
                result["note"] = total == 0
                    ? "已检索本次授权范围内的全部原文，这组词无命中。同一范围的完整正文已在当前上下文，可按原意判断。仅在问题需要另一项字词核对时再检索。"
                    : "已检索本次授权范围内的全部原文。正文已在当前上下文，按命中的原文ID直接引用。"
            } else {
                result["note"] = "在本次授权范围内匹配词组。标记 bodyAlreadyProvided 的命中可用已有正文；其余仅显示命中节选，需要上下文才读取对应原文。"
            }
        } else if conversation, total == 0 {
            result["note"] = "已核对当前会话全部\(history.count)条可检索问答，此次词组无命中。工具表单、操作回执和已保存事件请查看相应资料。只有需要其他原问答时才换词。"
            if knownEmpty { result["reusedEmptySearch"] = true }
        }
        return try json(result)
    }

    func page(_ rows: [[String: Any]], _ arguments: [String: Any], _ cap: Int, metadata: [String: Any] = [:]) throws -> String {
        let offset = try number(arguments, "offset", fallback: 0, maximum: rows.count)
        let limit = try number(arguments, "limit", fallback: 12, maximum: 20, minimum: 1)
        guard limit > 0 else { throw invalid("limit须为1至20。") }
        let room = cap - 250 - (metadata.isEmpty ? 0 : try json(metadata).utf8.count)
        var selected = Array(rows.dropFirst(offset).prefix(limit))
        while !selected.isEmpty {
            if try json(["items": selected]).utf8.count <= room { break }
            selected.removeLast()
        }
        let result: [String: Any] = ["ok": true, "items": selected, "total": rows.count,
            "nextOffset": !selected.isEmpty && offset + selected.count < rows.count ? (offset + selected.count) as Any : NSNull(),
            "budgetLimited": selected.isEmpty && offset < rows.count, "bodyProvided": false]
        return try json(metadata.merging(result) { _, item in item })
    }
    func readSlice(_ text: String, _ args: [String: Any], _ cap: Int, metadata: [String: Any]) throws -> (text: String, result: String) {
        let offset = try number(args, "offset", fallback: 0, maximum: text.count)
        let length = try number(args, "length", fallback: 3000, maximum: 12000)
        guard length > 0 else { throw invalid("length须为1至12000。") }
        let start = text.index(text.startIndex, offsetBy: offset)
        let end = text.index(start, offsetBy: length, limitedBy: text.endIndex) ?? text.endIndex
        let candidate = String(text[start..<end]), count = candidate.count, total = text.count
        func response(_ size: Int) throws -> (text: String, result: String) {
            let excerpt = String(candidate.prefix(size))
            var row = metadata; row["offset"] = offset; row["totalCharacters"] = total; row["text"] = excerpt
            row["nextOffset"] = offset + size < total ? offset + size as Any : NSNull()
            return (excerpt, try json(row))
        }
        // Measure the complete wire envelope, including metadata, escaping and
        // nextOffset. Never shorten serialized JSON or split a grapheme.
        let full = try response(count)
        if full.result.utf8.count <= cap { return full }
        var low = 0, high = count
        while low < high {
            try Task.checkCancellation()
            let middle = low + (high - low + 1) / 2
            if try response(middle).result.utf8.count <= cap { low = middle } else { high = middle - 1 }
        }
        guard low > 0 || start == text.endIndex else { throw invalid("剩余空间不足以返回完整字符与定位信息，未读取。") }
        let bounded = try response(low)
        guard bounded.result.utf8.count <= cap else { throw invalid("剩余空间不足以返回定位信息，未读取。") }
        return bounded
    }
    func identifier(_ args: [String: Any]) throws -> String {
        guard let id = args["id"] as? String, !id.isEmpty, id.count <= 400 else { throw invalid("请提供合法ID。") }; return id
    }
    func checkHash(_ args: [String: Any], actual: String) throws {
        if let expected = args["expectedHash"] {
            guard let hash = expected as? String, hash == actual else { throw invalid("正文hash与请求版本不同，未返回正文；请重新读取目录。") }
        }
    }
    func number(_ args: [String: Any], _ key: String, fallback: Int, maximum: Int, minimum: Int = 0) throws -> Int {
        guard let raw = args[key] else { return fallback }
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite, value.doubleValue.rounded(.towardZero) == value.doubleValue,
              value.doubleValue >= Double(minimum), value.doubleValue <= Double(min(maximum, Int.max - 1024)) else {
            throw invalid("\(key)须为\(minimum)至\(maximum)的整数；未自动改写参数。")
        }
        return value.intValue
    }
    func json(_ value: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self) }
    func invalid(_ message: String) -> ReadingError { .invalid(message) }
}
