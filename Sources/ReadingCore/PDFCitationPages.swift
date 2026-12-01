import Foundation

/// Interpret printed folios as display metadata. Navigation always uses the
/// original PDF index and source unit, including when a book restarts numbering.
struct PDFCitationPages {
    private struct Margins {
        var first: SourceUnit
        var last: SourceUnit
    }

    private struct Folio {
        let number: Int
        let header: Bool
        let runningTitle: String?
    }

    private var margins: [Int: Margins] = [:]
    private var observed: [Int: [Folio]] = [:]
    private var labels: [Int: String] = [:]

    init(units: [SourceUnit]) {
        for unit in units {
            guard let page = unit.page, page > 0 else { continue }
            var pair = margins[page] ?? Margins(first: unit, last: unit)
            if unit.order < pair.first.order { pair.first = unit }
            if unit.order > pair.last.order { pair.last = unit }
            margins[page] = pair
        }
    }

    mutating func label(for page: Int) -> String {
        if let label = labels[page] { return label }
        let fileLabel = "PDF 第 \(page) 页"
        guard (1...20_000).contains(page) else { return fileLabel }
        let candidates = folios(on: page)
        var verified = Set<Int>()
        for candidate in candidates {
            let offset = candidate.number - page
            for start in (page - 2)...page {
                let run = (start...(start + 2)).compactMap { index in
                    folios(on: index).first {
                        $0.header == candidate.header && $0.number - index == offset
                            && ($0.runningTitle != nil) == (candidate.runningTitle != nil)
                    }
                }
                guard run.count == 3 else { continue }
                let titles = run.compactMap(\.runningTitle)
                guard titles.isEmpty || Set(titles).count < titles.count else { continue }
                verified.insert(candidate.number)
                break
            }
        }
        // A plate or other unnumbered page has no folio to corroborate. A
        // neighboring offset must never fill it in or resolve conflicting edges.
        var label = fileLabel
        if verified.count == 1, let number = verified.first, number != page {
            label += "（印刷第 \(number) 页）"
        }
        labels[page] = label
        return label
    }

    static func updating(_ locator: String, page: Int, with label: String) -> String {
        let prefix = "第 \(page) 页"
        return locator.hasPrefix(prefix) ? label + locator.dropFirst(prefix.count) : locator
    }

    private static let leadingLocator = try! NSRegularExpression(
        pattern: #"^( {0,3}(?:(?:[-+*]|[0-9]{1,9}[.)])[ \t]+)?)(\*\*|__|)((?:PDF[ \t]*)?第[ \t]*[0-9]+[ \t]*[页頁][^:*_：\r\n]{0,100})\2[ \t]*[:：][ \t]*"#,
        options: .caseInsensitive
    )

    static func removeRepeatedHeadings(_ source: String, bookID: String,
                                       pageForUnit: (String) -> Int?, labelForUnit: (String) -> String?) -> String {
        guard source.contains("页") || source.contains("頁") else { return source }
        let bytes = Array(source.utf8)
        let shorthand = MarkdownReferenceLinks.unitCitationSpans(source)
        let links = MarkdownReferenceLinks.unitLinks(source, bookID: bookID)
        let citations = (shorthand.map { (range: $0.range, id: $0.id, label: Optional<Range<Int>>.none) }
            + links.map { (range: $0.range, id: $0.unitID, label: Optional($0.label)) })
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
        guard !citations.isEmpty else { return source }

        func normalized(_ value: String) -> String {
            String(value.replacingOccurrences(of: "頁", with: "页")
                .replacingOccurrences(of: "（", with: "(").replacingOccurrences(of: "）", with: ")")
                .replacingOccurrences(of: "／", with: "/").filter { !$0.isWhitespace }).lowercased()
        }

        var removed: [Range<Int>] = []
        var firstCitation = citations.startIndex
        for line in bytes.split(separator: 10, omittingEmptySubsequences: false) {
            let start = firstCitation
            while firstCitation < citations.endIndex, citations[firstCitation].range.lowerBound < line.endIndex {
                firstCitation += 1
            }
            guard start < firstCitation, citations[start].range.lowerBound > line.startIndex,
                  citations[start].range.lowerBound - line.startIndex <= line.count else { continue }
            let leading = String(decoding: line.prefix(384), as: UTF8.self)
            guard let match = leadingLocator.firstMatch(in: leading, range: NSRange(leading.startIndex..., in: leading)),
                  let listPrefix = Range(match.range(at: 1), in: leading),
                  let heading = Range(match.range(at: 3), in: leading),
                  let matched = Range(match.range, in: leading),
                  let page = pageForUnit(citations[start].id), let label = labelForUnit(citations[start].id),
                  citations[start..<firstCitation].allSatisfy({ citation in
                      guard citation.range.upperBound <= line.endIndex, pageForUnit(citation.id) == page else { return false }
                      return citation.label.map { normalized(String(decoding: bytes[$0], as: UTF8.self)).hasPrefix(normalized(label)) } ?? true
                  }) else { continue }
            let local = "第 \(page) 页", physical = "PDF " + local
            var forms = [local, label, physical]
            if label.hasPrefix(physical + "（"), label.hasSuffix("）") {
                let printed = String(label.dropFirst(physical.count + 1).dropLast())
                forms += [local + "（" + printed + "）", local + "（" + physical + " / " + printed + "）",
                          physical + " / " + printed]
            }
            guard forms.contains(where: { normalized($0) == normalized(String(leading[heading])) }) else { continue }
            let end = line.startIndex + leading[matched].utf8.count
            guard end < citations[start].range.lowerBound,
                  String(decoding: bytes[end..<citations[start].range.lowerBound], as: UTF8.self)
                    .contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            removed.append((line.startIndex + leading[listPrefix].utf8.count)..<end)
        }
        var result = [UInt8](), cursor = 0
        guard !removed.isEmpty else { return source }
        for range in removed {
            result.append(contentsOf: bytes[cursor..<range.lowerBound])
            cursor = range.upperBound
        }
        result.append(contentsOf: bytes[cursor...])
        return String(decoding: result, as: UTF8.self)
    }

    private mutating func folios(on page: Int) -> [Folio] {
        if let previous = observed[page] { return previous }
        guard let pair = margins[page] else { return [] }
        var values: [Folio] = []
        if pair.first.lineStart == 1, let line = Self.marginLine(in: pair.first.text, header: true),
           let candidate = Self.folio(line, header: true) { values.append(candidate) }
        if let line = Self.marginLine(in: pair.last.text, header: false),
           let candidate = Self.folio(line, header: false) { values.append(candidate) }
        observed[page] = values
        return values
    }

    private static func marginLine(in text: String, header: Bool) -> String? {
        let edge = header ? text.prefix(192) : text.suffix(192)
        let lines = edge.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count >= 2, let line = header ? lines.first : lines.last,
              line.count <= 100 else { return nil }
        return line
    }

    private static func folio(_ line: String, header: Bool) -> Folio? {
        func number(_ text: Substring) -> Int? {
            guard (1...5).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(text), value > 0 else { return nil }
            return value
        }
        let digits = line.hasPrefix("第") && (line.hasSuffix("页") || line.hasSuffix("頁"))
            ? line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)[...] : line[...]
        if let value = number(digits) { return Folio(number: value, header: header, runningTitle: nil) }
        let words = line.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2 else { return nil }
        let first = number(words[0]), last = number(words[words.count - 1])
        guard (first == nil) != (last == nil), let value = first ?? last else { return nil }
        let title = (first != nil ? words.dropFirst() : words.dropLast()).joined(separator: " ")
        let letters = title.filter(\.isLetter)
        guard letters.count >= 5, letters.allSatisfy(\.isUppercase), !title.contains(where: \.isNumber) else { return nil }
        return Folio(number: value, header: header, runningTitle: title)
    }
}
