import Foundation

/// The stable draft remains with the host. The reviewer can edit only the
/// paragraphs with display claims, uncertain interpretation or bad citations.
struct ReadingFocusedPresentationReview {
    private let paragraphs: [String]
    private let indexes: [Int]
    let display: String
    let eventSourceIDs: Set<String>

    init?(body: String, display: String, eventSourceIDs: Set<String>, session: ReadingQuerySession) throws {
        guard !body.contains("```"), !body.contains("~~~"), !body.contains("[workbench:") else { return nil }
        var paragraphs = [String]()
        for block in body.components(separatedBy: "\n\n") {
            if let heading = paragraphs.last, Self.isHeading(heading), !block.isEmpty, !Self.isHeading(block) {
                paragraphs[paragraphs.count - 1] += "\n\n" + block
            } else { paragraphs.append(block) }
        }
        var indexes = [Int]()
        let uncertain = ["推测", "推断", "可能", "大概", "未给", "未写", "未说明", "不确定", "待考", "时段外", "同一天", "同一个月"]
        for (index, paragraph) in paragraphs.enumerated() where !paragraph.isEmpty {
            try Task.checkCancellation()
            if ReadingEventCloseout.hasDisplayClaims(paragraph) || uncertain.contains(where: paragraph.contains) {
                indexes.append(index)
            } else {
                do { _ = try ReadingAnswerEngine.citations(paragraph, session: session) }
                catch { try QueryBudget.propagateControl(error); indexes.append(index) }
            }
        }
        guard !indexes.isEmpty, indexes.count < paragraphs.filter({ !$0.isEmpty }).count else { return nil }
        self.paragraphs = paragraphs
        self.indexes = indexes
        self.display = display
        self.eventSourceIDs = eventSourceIDs
    }

    private static func isHeading(_ text: String) -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !line.contains(where: \.isNewline) && (line.hasPrefix("#") || (line.hasPrefix("**") && line.hasSuffix("**")))
    }

    var targets: [[String: String]] { indexes.map { ["id": String($0 + 1), "text": paragraphs[$0]] } }
    var unchangedBody: String {
        paragraphs.enumerated().filter { !indexes.contains($0.offset) && !$0.element.isEmpty }
            .map(\.element).joined(separator: "\n\n")
    }

    func apply(_ raw: Any?) -> (body: String, checked: String, repeatedCoverageIDs: [String])? {
        guard let edits = raw as? [String: String], Set(edits.keys).isSubset(of: Set(indexes.map { String($0 + 1) })) else { return nil }
        var revised = paragraphs
        for index in indexes {
            if let replacement = edits[String(index + 1)] {
                guard !replacement.isEmpty || !paragraphs[index].contains("[unit:") else { return nil }
                revised[index] = replacement
            }
        }
        let repeatedCoverageIDs = indexes.filter { Self.repeatsRouteCoverage(revised[$0]) }.map { String($0 + 1) }
        return (revised.filter { !$0.isEmpty }.joined(separator: "\n\n"), indexes.map { revised[$0] }.joined(separator: "\n\n"), repeatedCoverageIDs)
    }

    private static func repeatsRouteCoverage(_ content: String) -> Bool {
        let screen = ["地图", "画面", "图上", "此刻", "当前", "目前", "取景", "屏幕"]
        let coverage = ["只露出", "看得到", "看不到", "可见", "只画出", "只画了", "只绘出", "只绘了",
                        "画出的路线只有", "绘出的路线只有", "全段画出", "整条中心线", "路线共"]
        return content.split(whereSeparator: { $0.isNewline || "。！？!?".contains($0) }).contains { sentence in
            screen.contains(where: sentence.contains) && coverage.contains(where: sentence.contains)
        }
    }

    /// Supply original passages for the submitted paragraphs and the active
    /// event. Untouched prose keeps its original evidence in the host session.
    func selectEvidence(in session: inout ReadingQuerySession) {
        let text = indexes.map { paragraphs[$0] }.joined(separator: "\n")
        func uses(_ kind: String, _ id: String) -> Bool { text.contains("[\(kind):\(id)]") }
        let matches = Set(session.checkQuotedCitations(text, guide: true).issues.flatMap(\.matchingIDs))
        session.sourceExcerpts = session.sourceExcerpts.filter { eventSourceIDs.contains($0.0) || uses("unit", $0.0) || matches.contains($0.0) }
        session.documentExcerpts = session.documentExcerpts.filter { uses("doc", $0.0) }
        session.conversationExcerpts = session.conversationExcerpts.filter { uses("message", $0.0) }
    }
}
