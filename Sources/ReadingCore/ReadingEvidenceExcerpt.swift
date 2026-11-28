import Foundation

/// A compact event card can quote a short original span while retaining the
/// full saved evidence. Use only a literal that resolves uniquely in the unit.
public enum ReadingEvidenceExcerpt {
    /// Shorten each saved source in place. One relevant excerpt never replaces
    /// the separate evidence for another part of the event.
    public static func eventCardSources(_ sources: [ReadingEvidenceDestination], matching title: String,
                                        preferred: Evidence? = nil, in book: BookProject) -> [ReadingEvidenceDestination] {
        let candidates = URL(fileURLWithPath: book.originalName).pathExtension.lowercased() == "pdf"
            ? sources.map { pdfBodyExcerpt($0, in: book) } : sources
        let passages = candidates.map(\.evidence)
        var excerpts: [Int: Evidence] = [:]
        if passages.contains(where: { $0.quote.count > 180 }) {
            for result in ReadingWorkbenchExcerpts.rankedPassages(from: passages, matching: title) where result.score > 0 {
                excerpts[result.index] = result.proof
            }
        }
        if let preferred {
            let matches = passages.indices.filter {
                passages[$0].unitID == preferred.unitID && SourceTextLiteral.contains(preferred.quote, in: passages[$0].quote)
            }
            if matches.count == 1, let index = matches.first { excerpts[index] = preferred }
        }
        return candidates.enumerated().map { index, source in
            guard let excerpt = excerpts[index], excerpt != source.evidence,
                  let anchor = ReadingExperienceRuntime.excerptAnchor(excerpt.quote, within: source, in: book) else { return source }
            return .anchor(anchor)
        }
    }

    private static func pdfBodyExcerpt(_ source: ReadingEvidenceDestination, in book: BookProject) -> ReadingEvidenceDestination {
        let proof = source.evidence
        guard proof.quote.contains(where: \.isNewline),
              let index = book.units.firstIndex(where: { $0.id == proof.unitID }) else { return source }
        let unit = book.units[index]
        guard let page = unit.page, ReadingSentenceAnchors.syntax(for: unit, in: book) == .plainText else { return source }
        let neighbors = book.units[max(0, index - 4)..<min(book.units.count, index + 5)]
        var seen = Set([page])
        let peers = neighbors.compactMap { other -> PDFReadingStructure.EdgeDescriptor? in
            guard let neighbor = other.page, neighbor > 0, seen.insert(neighbor).inserted,
                  ReadingSentenceAnchors.syntax(for: other, in: book) == .plainText else { return nil }
            return PDFReadingStructure.edgeDescriptor(in: other.text)
        }
        guard let body = PDFReadingStructure.bodyRange(in: unit.text, page: page, peers: peers) else { return source }
        let located: NSRange?
        switch source {
        case .anchor(let anchor): located = (try? ReadingExperienceRuntime.resolve(anchor, in: book))?.range
        case .quotation(let proof): located = NativeQuoteRangeMatcher.range(of: proof.quote, in: unit.text as NSString)
        }
        guard let located else { return source }
        let shared = NSIntersectionRange(located, body)
        guard shared.length > 0, shared != located, let range = Range(shared, in: unit.text) else { return source }
        let quote = unit.text[range].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let anchor = ReadingExperienceRuntime.excerptAnchor(quote, within: source, in: book) else { return source }
        return .anchor(anchor)
    }

    private struct EventPageExcerpt {
        let page: Int
        let saved: ReadingEvidenceDestination
        let shown: NSRange

        var atStart: Bool { shown.location <= 24 }
        var atEnd: Bool { saved.evidence.quote.utf16.count - NSMaxRange(shown) <= 24 }

        func adjacentText(before: Bool, in book: BookProject) -> ReadingEvidenceDestination? {
            let text = saved.evidence.quote
            guard let bounds = Range(shown, in: text) else { return nil }
            let neighbor = String(before ? text[..<bounds.lowerBound] : text[bounds.upperBound...])
            // Keep a single short passage on either side of the page break.
            // Several short sentences can belong to one exchange or action.
            let sentences = ReadingSentenceAnchors.ranges(in: neighbor)
            let nearest = Array(before ? sentences.suffix(3) : sentences.prefix(3))
            for count in (1..<(nearest.count + 1)).reversed() {
                let intervals = before ? nearest.suffix(count) : nearest.prefix(count)
                guard let first = intervals.first, let last = intervals.last,
                      let range = Range(NSUnionRange(first, last), in: neighbor),
                      range.lowerBound < range.upperBound else { continue }
                let gap = before ? neighbor[range.lowerBound...] : neighbor[..<range.upperBound]
                let literal = String(neighbor[range])
                guard literal.count <= 130,
                      gap.range(of: #"\r?\n[ \t]*\r?\n"#, options: .regularExpression) == nil,
                      let anchor = ReadingExperienceRuntime.excerptAnchor(literal, within: saved, in: book) else { continue }
                return .anchor(anchor)
            }
            return nil
        }
    }

    /// The short quotes retain their own links. Unambiguous context can come
    /// only from the saved proof that contains the same occurrence.
    static func adjacentEventText(shown: [ReadingEvidenceDestination], saved: [ReadingEvidenceDestination],
                                  in book: BookProject) -> [ReadingEvidenceDestination] {
        let units = Dictionary(grouping: shown.prefix(6), by: { $0.evidence.unitID })
        guard units.count > 1 else { return [] }
        let savedByUnit = Dictionary(grouping: saved, by: { $0.evidence.unitID })
        let pages = shown.prefix(6).compactMap { source -> EventPageExcerpt? in
            let proof = source.evidence
            guard units[proof.unitID]?.count == 1, let unit = book.units.first(where: { $0.id == proof.unitID }),
                  let page = unit.page, (1..<Int.max).contains(page),
                  ReadingSentenceAnchors.syntax(for: unit, in: book) == .plainText else { return nil }
            // Choose the narrowest containing saved span when the evidence
            // includes both a precise excerpt and a longer enclosing record.
            let candidates = (savedByUnit[unit.id] ?? []).sorted { $0.evidence.quote.utf16.count < $1.evidence.quote.utf16.count }
            for candidate in candidates {
                let body = pdfBodyExcerpt(candidate, in: book)
                let text = body.evidence.quote
                guard text.utf16.count <= 16_000,
                      let local = NativeQuoteRangeMatcher.range(of: proof.quote, in: text as NSString),
                      let exact = ReadingExperienceRuntime.excerptAnchor(proof.quote, within: body, in: book) else { continue }
                switch source {
                case .anchor(let stored) where stored.id != exact.id: continue
                case .quotation:
                    guard let located = NativeQuoteRangeMatcher.range(of: proof.quote, in: unit.text as NSString),
                          located.location == exact.utf16Location, located.length == exact.utf16Length else { continue }
                default: break
                }
                return .init(page: page, saved: body, shown: local)
            }
            return nil
        }
        var excerpts: [ReadingEvidenceDestination] = []
        var seen = Set<Int>()
        for earlier in pages where earlier.atEnd {
            guard let following = pages.first(where: { $0.page == earlier.page + 1 && $0.atStart }) else { continue }
            if seen.insert(earlier.page).inserted, let part = earlier.adjacentText(before: true, in: book) { excerpts.append(part) }
            if seen.insert(following.page).inserted, let part = following.adjacentText(before: false, in: book) { excerpts.append(part) }
        }
        return excerpts
    }

    /// A short, saved reference near the end of a page can fall outside the
    /// head of a much longer proof for the same event. Keep exact sentences
    /// near that position instead of sending the start of the long record.
    static func eventContext(in source: ReadingEvidenceDestination, around references: [ReadingEvidenceDestination],
                             book: BookProject) -> ReadingEvidenceDestination? {
        let proof = source.evidence
        let text = proof.quote as NSString
        guard text.length <= 16_000, let unit = book.units.first(where: { $0.id == proof.unitID }) else { return nil }
        let focus = references.lazy.compactMap { reference -> NSRange? in
            let excerpt = reference.evidence
            guard excerpt.unitID == proof.unitID, excerpt.quote.count <= 180,
                  let local = NativeQuoteRangeMatcher.range(of: excerpt.quote, in: text),
                  let anchored = ReadingExperienceRuntime.excerptAnchor(excerpt.quote, within: source, in: book) else { return nil }
            if case .anchor(let prior) = reference { return anchored.id == prior.id ? local : nil }
            return NativeQuoteRangeMatcher.range(of: excerpt.quote, in: unit.text as NSString)?.location == anchored.utf16Location
                ? local : nil
        }.first
        guard let focus else { return nil }
        let position = focus.location + focus.length / 2
        let sentences = ReadingSentenceAnchors.ranges(in: proof.quote)
        guard let index = sentences.firstIndex(where: { NSMaxRange($0) > position }) else { return nil }
        // Keep a short date heading if it is immediately before the sentence.
        let start = index > 0 && sentences[index].location - sentences[index - 1].location <= 24 ? index - 1 : index
        let first = sentences[start]
        guard let last = sentences[start...].prefix(while: { NSMaxRange($0) - first.location <= 480 }).last else { return nil }
        let literal = text.substring(with: NSUnionRange(first, last))
        guard !literal.contains("\n\n"), let anchor = ReadingExperienceRuntime.excerptAnchor(literal, within: source, in: book) else { return nil }
        return .anchor(anchor)
    }

    static func eventQuoteSentences(in source: ReadingEvidenceDestination, book: BookProject) -> [ReadingEvidenceDestination] {
        let quote = source.evidence.quote
        let text = quote as NSString
        let sentences = ReadingSentenceAnchors.ranges(in: quote).filter {
            (25...180).contains($0.length) && text.substring(with: $0).last.map(".。；;！？!?".contains) == true
        }
        let chosen = sentences.prefix(1) + sentences.dropFirst().suffix(3)
        return chosen.compactMap {
            ReadingExperienceRuntime.excerptAnchor(text.substring(with: $0), within: source, in: book).map(ReadingEvidenceDestination.anchor)
        }
    }

    public static func short(_ evidence: [Evidence], near phrase: String?, sourceText: (String) -> String?) -> Evidence? {
        let focus = phrase?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let boundary = CharacterSet(charactersIn: "。！？!?；;")
        let whitespace = CharacterSet.whitespacesAndNewlines
        // PDF pages can wrap the same date with different spacing. Find its
        // position tolerantly, then return only the original literal span.
        let pattern = focusPattern(focus)
        var shortFallback: Evidence?
        for proof in evidence {
            guard let source = sourceText(proof.unitID) else { continue }
            let quote = proof.quote.trimmingCharacters(in: whitespace)
            let focusedRange = pattern.flatMap { uniqueFocus($0, in: quote) }
            if !quote.isEmpty, quote.count <= 110,
               NativeQuoteRangeMatcher.range(of: quote, in: source as NSString) != nil {
                let excerpt = Evidence(unitID: proof.unitID, quote: quote)
                if focus.isEmpty || focusedRange != nil { return excerpt }
                if shortFallback == nil { shortFallback = excerpt }
                continue
            }
            guard let focusedRange, let range = Range(focusedRange, in: quote) else { continue }
            let before = quote[..<range.lowerBound].suffix(28)
            let remaining = max(0, 110 - quote[range].count - before.count)
            let after = quote[range.upperBound...].prefix(min(54, remaining))
            let start = before.lastIndex { $0.unicodeScalars.contains(where: boundary.contains) }.map { quote.index(after: $0) }
                ?? range.lowerBound
            var end = after.firstIndex { $0.unicodeScalars.contains(where: boundary.contains) }.map { quote.index(after: $0) }
                ?? after.endIndex
            // A time phrase at the end of its sentence may only say when.
            // Include the next complete sentence when it fits the preview.
            if after.distance(from: after.startIndex, to: end) <= 6,
               let next = after[end...].firstIndex(where: { $0.unicodeScalars.contains(where: boundary.contains) }) {
                end = quote.index(after: next)
            }
            let excerpt = quote[start..<end].trimmingCharacters(in: whitespace)
            if excerpt.count <= 110, NativeQuoteRangeMatcher.range(of: excerpt, in: source as NSString) != nil {
                return Evidence(unitID: proof.unitID, quote: excerpt)
            }
        }
        return shortFallback
    }

    /// A saved offset may identify a fragment ending inside a word. Prefer
    /// a complete nearby sentence from the same supplied text, if it links
    /// back to the same occurrence. A short literal date is a safe fallback.
    public static func date(_ destination: ReadingEvidenceDestination, near phrase: String?, in source: String) -> Evidence? {
        let proof = destination.evidence
        let original = source as NSString
        let located: NSRange?
        switch destination {
        case .quotation:
            located = NativeQuoteRangeMatcher.range(of: proof.quote, in: original)
        case .anchor(let anchor):
            let match = NativeQuoteRangeMatcher.range(of: proof.quote, prefix: anchor.prefix, suffix: anchor.suffix, in: original)
            if let offset = anchor.utf16Location, let length = anchor.utf16Length {
                located = match == NSRange(location: offset, length: length) ? match : nil
            } else { located = anchor.utf16Location == nil && anchor.utf16Length == nil ? match : nil }
        }
        guard let located,
              let match = focusPattern(phrase ?? "").flatMap({ uniqueFocus($0, in: proof.quote) }),
              let focus = Range(NSRange(location: located.location + match.location, length: match.length), in: source) else { return nil }
        let maximum = 180
        let text = String(source[focus])
        func word(_ character: Character?) -> Bool {
            character.map { $0.isASCII && ($0.isLetter || $0.isNumber) } == true
        }
        if word(text.first), focus.lowerBound > source.startIndex, word(source[source.index(before: focus.lowerBound)]) { return nil }
        if word(text.last), focus.upperBound < source.endIndex, word(source[focus.upperBound]) { return nil }
        let windowStart = source.index(focus.lowerBound, offsetBy: -maximum, limitedBy: source.startIndex) ?? source.startIndex
        let windowEnd = source.index(focus.upperBound, offsetBy: maximum * 2, limitedBy: source.endIndex) ?? source.endIndex
        let passage = String(source[windowStart..<windowEnd])
        let offset = source[..<windowStart].utf16.count
        let endings = ".。！？!?；;"
        let closing = "”’\"'」』）》】)]"
        func complete(_ sentence: String) -> Bool {
            sentence.reversed().drop(while: closing.contains).first.map(endings.contains) == true
        }
        func literal(_ range: NSRange) -> Evidence? {
            guard let bounds = Range(range, in: passage), range.location > 0 || windowStart == source.startIndex else { return nil }
            let quote = String(passage[bounds])
            guard (1...maximum).contains(quote.count), complete(quote),
                  NativeQuoteRangeMatcher.range(of: quote, in: original) == NSRange(location: offset + range.location, length: range.length) else { return nil }
            return Evidence(unitID: proof.unitID, quote: quote)
        }
        let sentences = ReadingSentenceAnchors.ranges(in: passage, maximumUTF16Length: 1_200)
        let range = NSRange(focus, in: source)
        let local = NSRange(location: range.location - offset, length: range.length)
        if let index = sentences.firstIndex(where: { NSIntersectionRange($0, local) == local }) {
            let sentence = sentences[index]
            // A dated heading and its following action can form one excerpt.
            if NSMaxRange(sentence) - NSMaxRange(local) <= 5, index + 1 < sentences.count,
               let joined = literal(NSUnionRange(sentence, sentences[index + 1])) { return joined }
            if let quote = literal(sentence) { return quote }
        }
        guard NativeQuoteRangeMatcher.range(of: text, in: original) == range else { return nil }
        return Evidence(unitID: proof.unitID, quote: text)
    }

    private static func focusPattern(_ phrase: String) -> NSRegularExpression? {
        let characters = phrase.filter { !$0.isWhitespace }
        guard (2...56).contains(characters.count) else { return nil }
        return try? NSRegularExpression(pattern: characters.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s*"))
    }

    private static func uniqueFocus(_ pattern: NSRegularExpression, in text: String) -> NSRange? {
        let length = text.utf16.count
        guard let first = pattern.firstMatch(in: text, range: NSRange(location: 0, length: length)) else { return nil }
        let afterStart = first.range.location + 1
        guard pattern.firstMatch(in: text, range: NSRange(location: afterStart, length: length - afterStart)) == nil else { return nil }
        return first.range
    }
}
