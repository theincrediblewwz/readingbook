import Foundation

/// An explicit reader choice, frozen before any request or write grant. This
/// uses canonical chapter boundaries and the reader's explicit selection.
public struct ReadingQueryRange: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case pages, chapters }
    public var kind: Kind
    public var pageStart: Int?
    public var pageEnd: Int?
    public var chapterStartID: String?
    public var chapterEndID: String?
    public init(pageStart: Int, pageEnd: Int) {
        kind = .pages; self.pageStart = pageStart; self.pageEnd = pageEnd
    }
    public init(chapterStartID: String, chapterEndID: String) {
        kind = .chapters; self.chapterStartID = chapterStartID; self.chapterEndID = chapterEndID
    }
    func resolve(in project: BookProject) throws -> (title: String, ranges: [ReadingSourceRange]) {
        let ordered = project.units.sorted { $0.order == $1.order ? $0.id < $1.id : $0.order < $1.order }
        switch kind {
        case .pages:
            guard chapterStartID == nil, chapterEndID == nil, let first = pageStart, let last = pageEnd,
                  first > 0, last >= first, ordered.contains(where: { $0.page == first }),
                  ordered.contains(where: { $0.page == last }) else { throw ReadingError.invalid("请选择书中已有的起止页码。") }
            let ranges = ordered.filter { $0.page.map { (first...last).contains($0) } ?? false }.filter { !$0.text.isEmpty }
                .map { ReadingSourceRange(unitID: $0.id, startUTF16: 0, endUTF16: $0.text.utf16.count) }
            guard !ranges.isEmpty else { throw ReadingError.invalid("所选页码没有可读取的原文。") }
            return (first == last ? "第 \(first) 页" : "第 \(first)–\(last) 页", ranges)
        case .chapters:
            guard pageStart == nil, pageEnd == nil, let first = chapterStartID, let last = chapterEndID else {
                throw ReadingError.invalid("请选择可信目录中的起止章节，或改用页码范围。")
            }
            let catalog = try BookChapterRuntime.queryChapterCatalog(in: project)
            let chosen = try catalog.select(from: first, through: last)
            let ranges = try SmartReadingRuntime.normalizedChapterRanges(chosen.flatMap(\.ranges), orderedUnits: ordered)
            let title = chosen.first?.title ?? ""
            return (first == last ? title : title + "—" + (chosen.last?.title ?? ""), ranges)
        }
    }
}

/// A read-only picker projection. A fresh catalog is built again at send time
/// from the actual source version. Unresolved bookmarks remain visible.
public struct ReadingQueryChapterCatalog: Sendable {
    public struct Chapter: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let level: Int
        public let isComplete: Bool
    }

    public let chapters: [Chapter]
    private let anchored: [String: BookChapterRange]
    private let blockers: [String: BookOutlineEntry]
    private let pages: [String: Int]
    private let isPDF: Bool

    init(index: BookChapterIndex?, nativeEntries: [BookOutlineEntry] = [], in project: BookProject) {
        let ranges = index?.chapters ?? []
        let anchored = Dictionary(uniqueKeysWithValues: ranges.map { ($0.id, $0) })
        var blockers: [String: BookOutlineEntry] = [:]
        var open: [BookOutlineEntry] = []
        for entry in nativeEntries {
            if entry.anchor == nil {
                // Every heading still open at this bookmark depends on a
                // boundary at or past it. A later verified heading starts anew.
                blockers[entry.id] = entry
                for chapter in open { blockers[chapter.id] = entry }
                open.removeAll(keepingCapacity: true)
            } else {
                while let previous = open.last, previous.level >= entry.level { open.removeLast() }
                open.append(entry)
            }
        }
        self.anchored = anchored
        self.blockers = blockers
        chapters = nativeEntries.isEmpty
            ? ranges.map { Chapter(id: $0.id, title: $0.title, level: $0.level, isComplete: $0.isComplete && !$0.ranges.isEmpty) }
            : nativeEntries.map {
                let range = anchored[$0.id]
                return Chapter(id: $0.id, title: $0.title, level: $0.level,
                               isComplete: blockers[$0.id] == nil && range?.isComplete == true && range?.ranges.isEmpty == false)
            }
        pages = Dictionary(project.units.compactMap { unit in unit.page.map { (unit.id, $0) } }, uniquingKeysWith: { first, _ in first })
        isPDF = URL(fileURLWithPath: project.originalName).pathExtension.lowercased() == "pdf"
    }

    public func location(from startID: String, through endID: String) throws -> String {
        let selection = try select(from: startID, through: endID)
        guard let firstID = selection.first?.ranges.first?.unitID, let lastID = selection.last?.ranges.last?.unitID,
              let first = pages[firstID], let last = pages[lastID] else { return "可以读取所选章节。" }
        let range = first == last ? "\(first)" : "\(first)–\(last)"
        return "\(isPDF ? "PDF " : "")第 \(range) 页 · 仅所选章节内的原文"
    }

    fileprivate func select(from startID: String, through endID: String) throws -> [BookChapterRange] {
        guard let start = chapters.firstIndex(where: { $0.id == startID }),
              let end = chapters.firstIndex(where: { $0.id == endID }),
              start <= end, chapters[start].level == chapters[end].level else {
            throw ReadingError.invalid("请选择有先后顺序的同层起止章节。")
        }
        for endpoint in [startID, endID] {
            if let entry = blockers[endpoint], entry.id == endpoint {
                throw issue(entry, "\(bookmark(entry))的章首还未与原文核对。可以改用页码。")
            }
        }
        let span = chapters[start...end]
        for chapter in span {
            if let entry = blockers[chapter.id], entry.id == chapter.id {
                throw issue(entry, "所选范围经过\(bookmark(entry))，其章首还未与原文核对。可以改用页码。")
            }
        }
        return try span.filter { $0.level == chapters[start].level }.map { chapter in
            if let entry = blockers[chapter.id] {
                throw issue(entry, "要确定「\(chapter.title)」在哪里结束，需先核对\(bookmark(entry))的章首。可以改用页码。")
            }
            guard chapter.isComplete, let range = anchored[chapter.id] else {
                throw ReadingError.invalid("「\(chapter.title)」的章尾还未确定。可以改用页码。")
            }
            return range
        }
    }

    private func bookmark(_ entry: BookOutlineEntry) -> String {
        "「\(entry.title)」" + (entry.page.map { "（PDF 第 \($0) 页）" } ?? "")
    }

    private func issue(_ entry: BookOutlineEntry, _ message: String) -> any Error {
        guard let target = PDFChapterReviewTarget(entry) else { return ReadingError.invalid(message) }
        return PDFChapterBoundaryIssue(target: target, message: message)
    }
}
