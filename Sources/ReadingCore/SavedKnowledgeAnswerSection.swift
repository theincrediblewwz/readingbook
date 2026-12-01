import Foundation

/// An address within the note itself. The conversation marker in older saves
/// identifies a message but does not attest which book supplied its evidence.
struct SavedKnowledgeAnswerSection {
    let messageID: String
    let question, answer: Substring
    let range: Range<String.Index>
    let bytes: Range<Int>

    static func find(in markdown: String) -> [Self] {
        let marker = "<!-- conversation-message: "
        guard markdown.contains(marker) else { return [] }
        let questionHeading = "\n\n### 对应问题\n\n"
        let bodyHeading = "\n\n### 回答内容\n\n"
        var start: String.Index?, questionStart: String.Index?, split: Range<String.Index>?
        var fence: (marker: UInt8, count: Int)?
        var result: [Self] = []
        var cursor = markdown.startIndex
        while cursor < markdown.endIndex, !Task.isCancelled {
            let end = markdown[cursor...].firstIndex(of: "\n") ?? markdown.endIndex
            let line = markdown[cursor..<end]
            defer { cursor = end == markdown.endIndex ? end : markdown.index(after: end) }
            guard !MarkdownReferenceLinks.consumeFence(line, open: &fence) else { continue }
            if line.hasPrefix("## "), let dot = line.firstIndex(of: "."),
               [" 完整回答", " Markdown 原文片段", " 渲染区语义摘录"].contains(line.suffix(from: line.index(after: dot))),
               let number = Int(line.dropFirst(3).prefix(while: { $0.isNumber })), (1...64).contains(number),
               line[..<dot] == "## " + String(number), markdown[end...].hasPrefix(questionHeading) {
                start = cursor
                questionStart = markdown.index(end, offsetBy: questionHeading.count)
                split = nil
            } else if start != nil, split == nil, line == "### 回答内容", markdown[end...].hasPrefix("\n\n"),
                      markdown[..<cursor].hasSuffix("\n\n") {
                let lower = markdown.index(cursor, offsetBy: -2)
                split = lower..<markdown.index(lower, offsetBy: bodyHeading.count)
            } else if line.hasPrefix(marker), line.hasSuffix(" -->"), let from = start,
                      let q = questionStart, let split, q < split.lowerBound, split.upperBound < cursor,
                      markdown[..<cursor].hasSuffix("\n\n") {
                let id = line.dropFirst(marker.count).dropLast(4)
                guard !id.isEmpty, id.utf8.count <= 128, id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }) else { continue }
                let bodyEnd = markdown.index(cursor, offsetBy: -2)
                guard split.upperBound < bodyEnd else { continue }
                result.append(.init(messageID: String(id), question: markdown[q..<split.lowerBound],
                                    answer: markdown[split.upperBound..<bodyEnd], range: from..<end,
                                    bytes: markdown.utf8.distance(from: markdown.startIndex, to: from)..<markdown.utf8.distance(from: markdown.startIndex, to: end)))
                start = nil
            }
        }
        return result
    }
}
