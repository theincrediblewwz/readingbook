import Foundation

// Compile together with Sources/ReadingBook/KnowledgeAnswerReadingWindow.swift.
@main struct NativeKnowledgeAnswerWindowProbe {
    static func main() throws {
        let limit = KnowledgeAnswerReadingWindow.rendererLimit
        let target = "## 书内追问\n\n边缘的问答 🧭\n"
        let large = String(repeating: "文", count: limit) + "🌊\n" + target
        let tail = large.utf8.count - target.utf8.count..<large.utf8.count
        var renderedBytes: [Int] = []
        let located = KnowledgeAnswerReadingWindow(markdown: large, section: tail) {
            renderedBytes.append($0.utf8.count); return $0
        }
        precondition(located == .section(target) && renderedBytes == [target.utf8.count])
        let exact = String(repeating: "🧭", count: limit / 2)
        let exactWindow = KnowledgeAnswerReadingWindow(markdown: exact, section: 0..<exact.utf8.count) { $0 }
        precondition(exactWindow == .article(exact))
        let over = exact + "x"
        let oneLargeAnswer = KnowledgeAnswerReadingWindow(markdown: over, section: 0..<over.utf8.count) { _ in
            preconditionFailure("An oversized exchange must stay out of WK")
        }
        precondition(oneLargeAnswer == .fragment)
        let afterPreparation = KnowledgeAnswerReadingWindow(markdown: "a" + target, section: 1..<(1 + target.utf8.count)) {
            $0.hasPrefix("a") ? over : $0
        }
        precondition(afterPreparation == .section(target))
        let invalid = KnowledgeAnswerReadingWindow(markdown: large, section: tail.lowerBound + 1..<large.utf8.count + 1) { $0 }
        precondition(invalid == nil)
        let report: [String: Any] = ["status": "passed", "limitUTF16": limit,
            "longArticleUTF16": large.utf16.count, "longArticleUTF8": large.utf8.count,
            "onlyTargetPreparedBytes": renderedBytes, "literalSectionPreserved": true,
            "exactLimitRenders": true, "singleOversizedAnswerShowsExcerpt": true,
            "checksLengthAfterPreparingMarkdown": true, "outOfBoundsRejected": true]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]))
        print()
    }
}
