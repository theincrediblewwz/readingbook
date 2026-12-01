import Foundation

/// WK's renderer measures its limit in JavaScript string units (UTF-16).
/// The repository supplies a verified byte range into the original Markdown.
enum KnowledgeAnswerReadingWindow: Equatable, Sendable {
    static let rendererLimit = 2_000_000

    case article(String)
    case section(String)
    case fragment

    init?(markdown: String, section: Range<Int>, isolateSection: Bool = false, prepare: (String) -> String) {
        let bytes = markdown.utf8
        guard section.lowerBound >= 0, section.upperBound <= bytes.count, !section.isEmpty else { return nil }
        if !isolateSection, markdown.utf16.count <= Self.rendererLimit {
            let rendered = prepare(markdown)
            if rendered.utf16.count <= Self.rendererLimit { self = .article(rendered); return }
        }
        let start = bytes.index(bytes.startIndex, offsetBy: section.lowerBound)
        let end = bytes.index(start, offsetBy: section.count)
        guard let body = String(bytes: bytes[start..<end], encoding: .utf8) else { return nil }
        if body.utf16.count <= Self.rendererLimit {
            let rendered = prepare(body)
            if rendered.utf16.count <= Self.rendererLimit { self = .section(rendered); return }
        }
        self = .fragment
    }
}
