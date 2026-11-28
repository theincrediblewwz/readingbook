import Foundation

/// Resolves layout-only differences in a reviewer's quotation back to the
/// unchanged supplied text. This is not a fuzzy search or a new source grant.
enum ReadingReviewQuote {
    static func display(_ literal: String, joiningPDFWords: Bool = false) -> String {
        projection(literal, joiningHyphenatedLines: joiningPDFWords).text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    static func resolve(_ requested: String, fragments: [String], allowsPDFWordWrap: Bool = false) -> String? {
        guard !requested.isEmpty else { return nil }
        if fragments.contains(where: { SourceTextLiteral.contains(requested, in: $0) }) { return requested }
        if let restored = resolveLayout(requested, fragments: fragments, joiningHyphenatedLines: false) { return restored }
        guard allowsPDFWordWrap else { return nil }
        return resolveLayout(requested, fragments: fragments, joiningHyphenatedLines: true)
    }

    static func resolvePDFProposal(_ requested: String, in text: String) -> String? {
        if let literal = resolve(requested, fragments: [text], allowsPDFWordWrap: true) { return literal }
        // A copied excerpt can carry an outer pair of editorial quotation marks.
        // Keep the words and punctuation inside that pair, including any dialogue.
        let pairs: [Character: Character] = ["「": "」", "『": "』", "“": "”", "‘": "’", "\"": "\""]
        guard let first = requested.first, let last = requested.last, pairs[first] == last else { return nil }
        let content = requested.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        guard content.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(6).count == 6 else { return nil }
        return resolve(content, fragments: [text], allowsPDFWordWrap: true)
    }

    private static func resolveLayout(_ requested: String, fragments: [String], joiningHyphenatedLines: Bool) -> String? {
        let target = projection(requested).text
        guard !target.isEmpty else { return nil }
        var candidate: String?
        for source in fragments {
            let projected = projection(source, joiningHyphenatedLines: joiningHyphenatedLines), folded = projected.text as NSString
            var search = NSRange(location: 0, length: folded.length)
            while search.length > 0 {
                let found = folded.range(of: target, options: .literal, range: search)
                guard found.location != NSNotFound, found.length > 0 else { break }
                guard folded.substring(with: found).utf8.elementsEqual(target.utf8) else { return nil }
                // Exact repeated quotations retain the existing behavior above;
                // a layout repair must have a unique occurrence in this packet.
                guard candidate == nil else { return nil }
                let start = projected.starts[found.location], end = projected.ends[NSMaxRange(found) - 1]
                let original = (source as NSString).substring(with: NSRange(location: start, length: end - start))
                guard SourceTextLiteral.contains(original, in: source) else { return nil }
                candidate = original
                let next = found.location + 1
                search = NSRange(location: next, length: folded.length - next)
            }
        }
        return candidate
    }

    private static func projection(_ text: String, joiningHyphenatedLines: Bool = false) -> (text: String, starts: [Int], ends: [Int]) {
        let scalars = Array(text.unicodeScalars)
        var units: [UInt16] = [], starts: [Int] = [], ends: [Int] = [], offset = 0, index = 0
        func isBreak(_ value: Unicode.Scalar) -> Bool { value.value == 10 || value.value == 13 }
        func afterBreak(_ index: Int) -> Int {
            index + (scalars[index].value == 13 && index + 1 < scalars.count && scalars[index + 1].value == 10 ? 2 : 1)
        }
        func hanOrKana(_ value: Unicode.Scalar) -> Bool {
            switch value.value {
            case 0x3040...0x30FF, 0x3400...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return true
            default: return false
            }
        }
        func punctuationOrNumber(_ value: Unicode.Scalar) -> Bool {
            switch value.properties.generalCategory {
            case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                 .initialPunctuation, .finalPunctuation, .otherPunctuation, .decimalNumber, .letterNumber, .otherNumber: return true
            default: return false
            }
        }
        func boundary(_ value: Unicode.Scalar) -> Bool {
            switch value.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark, .format, .control: return false
            default: return !value.properties.isWhitespace
            }
        }
        while index < scalars.count {
            let value = scalars[index]
            if joiningHyphenatedLines, value == "-" || value.value == 0x00AD, index > 0,
               index + 1 < scalars.count, isBreak(scalars[index + 1]) {
                let next = afterBreak(index + 1)
                // A PDF word can run across an explicit discretionary line
                // hyphen. Plain newlines and hyphens within a line stay put.
                if next < scalars.count, scalars[index - 1].properties.isAlphabetic,
                   scalars[next].properties.isLowercase {
                    offset += next - index; index = next; continue
                }
            }
            if isBreak(value) {
                let next = afterBreak(index)
                if index > 0, next < scalars.count, boundary(scalars[index - 1]), boundary(scalars[next]) {
                    let left = scalars[index - 1], right = scalars[next]
                    let compact = (hanOrKana(left) && (hanOrKana(right) || punctuationOrNumber(right)))
                        || (punctuationOrNumber(left) && hanOrKana(right))
                    // Alphabetic word boundaries remain spaces: "not\nable"
                    // can match "not able", but never "notable".
                    if !compact { units.append(32); starts.append(offset); ends.append(offset + next - index) }
                    offset += next - index; index = next; continue
                }
            }
            for unit in String(value).utf16 {
                units.append(unit); starts.append(offset); offset += 1; ends.append(offset)
            }
            index += 1
        }
        return (String(decoding: units, as: UTF16.self), starts, ends)
    }
}
