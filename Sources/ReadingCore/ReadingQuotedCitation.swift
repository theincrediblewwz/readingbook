import Foundation

/// Verifies verbatim passages attached to original-text links. An ordinary
/// sentence with a source link still receives the existing ID check.
enum ReadingQuotedCitation {
    struct Issue {
        let line: Int
        let quote: String
        let citedIDs: [String]
        let matchingIDs: [String]

        var feedback: [String: Any] {
            ["path": "answer.line.\(line)", "quote": String(quote.prefix(240)),
             "citedSourceIDs": citedIDs, "matchingSuppliedSourceIDs": matchingIDs,
             "reason": citedIDs.isEmpty
                 ? "这里把引号内的文字归给原文，已提供片段中没有完全相同的词句。保留卡内引文，相关前后文可按实际内容转述。"
                 : matchingIDs.isEmpty
                 ? "引用页的已提供片段找不到这处完整引文。请逐页逐字核对。跨页的半句各用自己的出处；没有原句可核对时改成有依据的转述。"
                 : "这处引文和当前出处对不上。下列已提供片段含有完整引文，请核对后修正对应的出处。"]
        }
    }

    struct Check {
        var verified: [String: [String]] = [:]
        var linkTargets: [Range<Int>: Set<Evidence>] = [:]
        var issues: [Issue] = []
    }

    private struct Claim {
        let line: Int
        let text: String
        let marks: [(range: Range<Int>, id: String)]
    }

    private static let quoteBody = #"(?:“([^“”]+)”|「([^「」]+)」|『([^『』]+)』|"([^"]+)"|‘([^‘’]+)’)"#
    private static let quotation = try! NSRegularExpression(pattern: quoteBody + #"[ \t*_~，。！？、；;：:.,!?）)]*$"#)
    private static let appendedQuotation = try! NSRegularExpression(pattern:
        #"^[ \t]*(?:[—–:：，,、][ \t]*){0,3}"# + quoteBody + #"(?=[ \t]*[。.!?！？]?[ \t]*$)"#)
    private static let attributedQuotation = try! NSRegularExpression(pattern:
        #"(?i)(?:(?:原文|原[书書]|[书書]中|文中|正文|信中)(?:明[确確]?)?(?:[写寫](?:道|着|著|明|了|有)?|[记記載载]{1,2}|[说說称稱](?:道|了)?)|原句(?:是|[为為])?|逐字引文(?:是|[为為])?|\b(?:the (?:source|text|letter|passage)|the original) (?:says|reads|states)\b)[ \t：:*_~]*"# + quoteBody)
    private static let contextualQuotation = try! NSRegularExpression(pattern:
        #"(?i)(?:(?:喊|叫|问|問|答|[写寫]|[说說])(?:出|道)|自[称稱]|(?:前文|后文|後文|上文|下文)(?:[为為]|[写寫]道|[说說]道)|\b(?:said|wrote|cried|exclaimed|replied|called out)\b)[ \t，,:：]*"# + quoteBody)
    private static let fieldLabel = try! NSRegularExpression(pattern:
        #"(?<![\w-])(?:timeSummary|timeExplanation|source-order|source_order_only)(?![\w-])"#)
    private static let preservedInline = try! NSRegularExpression(pattern: quoteBody + #"|\x60+[^\x60]+\x60+|\[[^\]]*\]\([^\)]+\)"#)
    private static let documentEnding = try! NSRegularExpression(pattern:
        #"(?i)((?:(?:書信|书信|信件?|信函|文[章件稿]?|[记記]录|[报報]告|日[记記]|[备備]忘[录錄])的?(?:末尾|末端|[结結]尾|末)(?:的(?:落款|署名|日期|[时時][间間]|[说說]明))?)|(?:at|near) the (?:end|close) of (?:the|this) (?:letter|document|report|memorandum|entry))[ \t，,。:：—–\-*]{0,12}"# + quoteBody)
    private static let openingCue = try! NSRegularExpression(pattern:
        #"(?i)^[\s,，。]*?(?:(?:and\s+)?(?:(?:was|is|read|reads|ran|runs)\s+)?as follows|(?:其文|全文|正文|[内內]容)?如下)[ \t:：—–\-\u2060]*\s+[“「『"]"#)
    private static let openingAction = try! NSRegularExpression(pattern:
        #"(?i)(?:\b(?:opened|unfolded|began|begins|beginning)\b|[开開][啟启]|[展拆][开開]|[开開]始[阅閱讀读]|[讀读]到[开開][头頭])"#)
    private static let footer = try! NSRegularExpression(
        pattern: #"[（(]?[ \t]*(?:(?:出处|原文|见)[ \t:：]*)?第[ \t]*[0-9]+(?:[ \t]*[–—-][ \t]*[0-9]+)?[ \t]*(?:行|页(?:[ \t]*[·，,][ \t]*行[ \t]*[0-9]+(?:[–—-][0-9]+)?)?)[ \t]*[）)]?[ \t]*$"#)
    private static let sourceLabel = try! NSRegularExpression(
        pattern: #"(?i)^[（(]?[ \t*_]*(?:出处|来源|(?:原文|引文)(?:出处|来源)?|见原文|sources?|references?|citations?)[ \t*_]*[:：]?[ \t*_]*$"#)
    private static let namedSourceLabel = try! NSRegularExpression(
        pattern: #"(?i)[（(]?[ \t*_]*(?:出处|来源|(?:原文|引文)(?:出处|来源)?|sources?|references?|citations?)[ \t*_]*[:：][ \t*_]*[\p{L}\p{N}\p{M} \t·–—-]{1,64}[）)]?[ \t*_]*$"#)
    private static let quotePunctuation = CharacterSet(charactersIn: "。！？；，、，；.!?;,:：")
    private static let betweenLinks = CharacterSet(charactersIn: " \t、，,")
    private static let locatorNumbers = #"[0-9]+(?:[ \t]*[-–—至][ \t]*[0-9]+)?"#
    private static let locatorOnly = try! NSRegularExpression(pattern:
        #"(?i)^(?:(?:出自|出[处處](?:[见見])?|原文[见見]?|[见見]|sources?)[:： \t]*)?(?:(?:第[ \t]*)?"#
        + locatorNumbers + #"[ \t]*(?:[页頁](?:[ \t]*[·,，][ \t]*行[ \t]*"# + locatorNumbers +
        #")?|行)|(?:行|lines?|pp?\.?|pages?)[ \t]*"# + locatorNumbers + #")$"#)

    /// Recognize a bare unit mark or a parenthetical containing only its page
    /// or line locator. This shared boundary leaves prose and other links alone.
    static func accompanyingLocator(after quoteEnd: Int, unit: Range<Int>, bytes: [UInt8]) -> Range<Int>? {
        let gap = bytes[quoteEnd..<unit.lowerBound]
        if gap.allSatisfy({ $0 == 32 || $0 == 9 }) { return quoteEnd..<unit.upperBound }
        let text = String(decoding: gap, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        guard let opening = text.first, opening == "（" || opening == "(" else { return nil }
        let locator = text.dropFirst().trimmingCharacters(in: .whitespaces)
        guard locator.isEmpty || locatorOnly.firstMatch(in: locator, range: NSRange(locator.startIndex..., in: locator)) != nil else { return nil }
        let closing = Array((opening == "（" ? "）" : ")").utf8)
        let end = bytes[unit.upperBound...].drop(while: { $0 == 32 || $0 == 9 })
        guard end.starts(with: closing) else { return nil }
        return quoteEnd..<(end.startIndex + closing.count)
    }

    /// The generated link already carries the verified locator. Only consume
    /// a matching, standalone parenthetical immediately after that link.
    static func repeatedLocatorEnd(after offset: Int, matching locator: String, bytes: [UInt8]) -> Int {
        let tail = bytes[offset..<min(bytes.count, offset + 384)].prefix { $0 != 10 && $0 != 13 }
        let suffix = String(decoding: tail, as: UTF8.self)
        guard let start = suffix.firstIndex(where: { $0 != " " && $0 != "\t" }) else { return offset }
        let opening = suffix[start]
        guard opening == "（" || opening == "(",
              let end = suffix[suffix.index(after: start)...].firstIndex(of: opening == "（" ? "）" : ")") else { return offset }
        let supplied = suffix[suffix.index(after: start)..<end].trimmingCharacters(in: .whitespaces)
        func normalized(_ value: String) -> String {
            String(value.compactMap { character -> Character? in
                if character.isWhitespace { return nil }
                if "-–—至".contains(character) { return "–" }
                if character == "頁" { return "页" }
                return character
            }).lowercased()
        }
        guard !supplied.isEmpty, normalized(supplied) == normalized(locator) else { return offset }
        return offset + suffix[...end].utf8.count
    }

    /// Adjust reader labels outside inline literals and only correct a
    /// document position when the cited passage itself witnesses its opening.
    static func readerText(_ content: String, excerpts: [(String, String)], allowsPDFWordWrap: Bool) -> String {
        let supplied = Dictionary(grouping: excerpts, by: { $0.0 }).mapValues { $0.map(\.1) }
        let fields = ["timeSummary": "时间说明", "timeExplanation": "时间依据", "source-order": "原文先后", "source_order_only": "原文先后"]
        var fence: Character?
        return content.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let first = trimmed.first, first == "`" || first == "~", trimmed.prefix(while: { $0 == first }).count >= 3 {
                if fence == first { fence = nil }
                else if fence == nil { fence = first }
                return line
            }
            guard fence == nil, !trimmed.hasPrefix(">") else { return line }
            let span = NSRange(line.startIndex..., in: line)
            let protected = preservedInline.matches(in: line, range: span).map(\.range)
            var edits: [(NSRange, String)] = fieldLabel.matches(in: line, range: span).compactMap { match in
                guard !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                      let key = Range(match.range, in: line), let label = fields[String(line[key])] else { return nil }
                return (match.range, label)
            }
            if line.contains("[unit:") {
                let ids = MarkdownReferenceLinks.unitCitationSpans(line).map(\.id)
                for match in documentEnding.matches(in: line, range: span) {
                    let labelRange = match.range(at: 1)
                    guard !protected.contains(where: { NSIntersectionRange($0, labelRange).length > 0 }),
                          let label = Range(labelRange, in: line),
                          let quote = (2..<match.numberOfRanges).compactMap({ Range(match.range(at: $0), in: line).map { String(line[$0]) } }).first,
                          ids.contains(where: { id in supplied[id]?.contains(where: {
                              introducesDocument(quote, in: $0, allowsPDFWordWrap: allowsPDFWordWrap)
                          }) == true }) else { continue }
                    let before = line[..<label.lowerBound].trimmingCharacters(in: .whitespaces)
                    guard !before.hasSuffix("不是"), !before.hasSuffix("并非"), !before.hasSuffix("而非"),
                          !before.lowercased().hasSuffix("not") else { continue }
                    let wording = line[label].first?.isASCII == true ? "where the quoted text is introduced" : "引出正文前的交代"
                    edits.append((labelRange, wording))
                }
            }
            guard !edits.isEmpty else { return line }
            let result = NSMutableString(string: line)
            for (range, replacement) in edits.sorted(by: { $0.0.location > $1.0.location }) {
                result.replaceCharacters(in: range, with: replacement)
            }
            return result as String
        }.joined(separator: "\n")
    }

    private static func introducesDocument(_ quote: String, in fragment: String, allowsPDFWordWrap: Bool) -> Bool {
        guard let literal = resolve(quote, in: [fragment], allowsPDFWordWrap: allowsPDFWordWrap),
              let range = fragment.range(of: literal, options: .literal),
              fragment[range.upperBound...].range(of: literal, options: .literal) == nil else { return false }
        let before = String(fragment[..<range.lowerBound].suffix(360))
        let after = String(fragment[range.upperBound...].prefix(160))
        return openingAction.firstMatch(in: before, range: NSRange(before.startIndex..., in: before)) != nil
            && openingCue.firstMatch(in: after, range: NSRange(after.startIndex..., in: after)) != nil
    }

    static func check(_ content: String, excerpts: [(String, String)], allowsPDFWordWrap: Bool, guide: Bool) -> Check {
        let claims = claims(in: content)
        guard !claims.isEmpty else { return Check() }
        let supplied = Dictionary(grouping: excerpts.filter { !$0.1.isEmpty }, by: { $0.0 }).mapValues { $0.map(\.1) }
        var result = Check()
        for claim in claims {
            let cited = claim.marks.filter { supplied[$0.id] != nil }
            var matched = false
            for (range, id) in cited {
                if let original = resolve(claim.text, in: supplied[id] ?? [], allowsPDFWordWrap: allowsPDFWordWrap) {
                    matched = true
                    if result.verified[id]?.contains(original) != true { result.verified[id, default: []].append(original) }
                    result.linkTargets[range, default: []].insert(Evidence(unitID: id, quote: original))
                }
            }
            // Adjacent links can support different clauses of one sentence.
            // A quotation still has to resolve in one of those supplied
            // fragments. A single wrong page or a cross-page splice fails.
            if !matched, !cited.isEmpty {
                let citedIDs = Array(Set(cited.map(\.id))).sorted()
                let matches = guide ? Array(supplied.keys.sorted().lazy
                    .filter { !citedIDs.contains($0) && resolve(claim.text, in: supplied[$0] ?? [], allowsPDFWordWrap: allowsPDFWordWrap) != nil }.prefix(4)) : []
                result.issues.append(.init(line: claim.line, quote: claim.text, citedIDs: citedIDs, matchingIDs: matches))
                if result.issues.count == (guide ? 8 : 1) { break }
            }
        }
        return result
    }

    static func contextualIssues(in content: String, excerpts: [(String, String)], allowsPDFWordWrap: Bool) -> [Issue] {
        let fragments = excerpts.map(\.1)
        var issues: [Issue] = []
        for (index, line) in content.prefix(16_000).components(separatedBy: "\n").enumerated() {
            let span = NSRange(line.startIndex..., in: line)
            for pattern in [contextualQuotation, attributedQuotation] {
                for match in pattern.matches(in: line, range: span) {
                    guard let quote = literal(in: match, text: line), !quote.contains("[quote:"), !quote.contains("[unit:"),
                          quote.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(6).count == 6,
                          ReadingReviewQuote.resolve(quote, fragments: fragments, allowsPDFWordWrap: allowsPDFWordWrap) == nil else { continue }
                    // Do not trim off the end punctuation: "she act!" is
                    // not a literal quotation of "she acted!".
                    if !issues.contains(where: { $0.line == index + 1 && $0.quote == quote }) {
                        issues.append(.init(line: index + 1, quote: quote, citedIDs: [], matchingIDs: []))
                    }
                    if issues.count == 8 { return issues }
                }
            }
        }
        return issues
    }

    static func displaysQuote(_ prefix: String, displaying original: String, allowsPDFWordWrap: Bool) -> Bool {
        if quotationCopies(prefix).contains(where: { matchesDisplay($0, original, allowsPDFWordWrap: allowsPDFWordWrap) }) { return true }
        // The model may already have written the exact text in a list item
        // or after a source label, even without quotation marks.
        let line = prefix.trimmingCharacters(in: .whitespaces)
        let body = line.hasPrefix(">") ? String(line.dropFirst()) : line
        guard let literal = visibleProse(body) else { return false }
        return matchesDisplay(literal, original, allowsPDFWordWrap: allowsPDFWordWrap, atEnd: true)
    }

    static func appendedQuoteBytes(in suffix: String, displaying original: String, allowsPDFWordWrap: Bool) -> Int {
        guard let match = appendedQuotation.firstMatch(in: suffix, range: NSRange(suffix.startIndex..., in: suffix)),
              let range = Range(match.range, in: suffix), let copy = literal(in: match, text: suffix),
              let visible = visibleProse(copy), matchesDisplay(visible, original, allowsPDFWordWrap: allowsPDFWordWrap) else { return 0 }
        return suffix[range].utf8.count
    }

    private static let inlineQuotation = try! NSRegularExpression(pattern: quoteBody)

    private static func quotationCopies(_ value: String) -> [String] {
        guard let visible = visibleProse(value) else { return [] }
        return inlineQuotation.matches(in: visible, range: NSRange(visible.startIndex..., in: visible))
            .compactMap { literal(in: $0, text: visible) }
    }

    private static func visibleProse(_ value: String) -> String? {
        guard let styled = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return nil }
        return styled.runs.map { run -> String in
            if run.inlinePresentationIntent?.contains(.code) == true || run.link != nil { return "\u{fffc}" }
            return String(styled.characters[run.range])
        }.joined()
    }

    /// Markdown block quotes keep their own paragraph formatting. Index only
    /// real quote paragraphs, so an indented code example can't hide a quote.
    static func displayedBlocks(in text: String, lineStarts: [Int]) -> [(end: Int, text: String)] {
        guard text.contains(">"), let styled = try? AttributedString(markdown: text, options: .init(
            interpretedSyntax: .full, appliesSourcePositionAttributes: true)) else { return [] }
        var blocks: [PresentationIntent: (lastLine: Int, text: String)] = [:]
        for run in styled.runs {
            guard let intent = run.presentationIntent, let line = run.markdownSourcePosition?.endLine, line > 0,
                  intent.components.contains(where: { if case .blockQuote = $0.kind { return true }; return false }),
                  !intent.components.contains(where: { if case .codeBlock = $0.kind { return true }; return false }) else { continue }
            var block = blocks[intent] ?? (line, "")
            block.lastLine = max(block.lastLine, line)
            if run.inlinePresentationIntent?.contains(.code) == true || run.link != nil { block.text += "\u{fffc}" }
            else { block.text += String(styled.characters[run.range]) }
            blocks[intent] = block
        }
        return blocks.values.compactMap { block in
            guard lineStarts.indices.contains(block.lastLine) else { return nil }
            return (lineStarts[block.lastLine], block.text)
        }.sorted { $0.end < $1.end }
    }

    static func blockDisplaysQuote(_ value: String, displaying original: String, allowsPDFWordWrap: Bool) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = unwrappedQuote(trimmed) ?? trimmed
        return matchesDisplay(body, original, allowsPDFWordWrap: allowsPDFWordWrap, atEnd: true)
    }

    static func isStandaloneQuote(_ prefix: String, displaying original: String, allowsPDFWordWrap: Bool) -> Bool {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let block = trimmed.hasPrefix(">") && !trimmed.hasPrefix(">>")
        guard let visible = visibleProse(block ? String(trimmed.dropFirst()) : trimmed) else { return false }
        let copy = visible.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let body = unwrappedQuote(copy) ?? (block ? copy : nil) else { return false }
        return matchesDisplay(body, original, allowsPDFWordWrap: allowsPDFWordWrap)
    }

    private static func unwrappedQuote(_ trimmed: String) -> String? {
        let pairs: [Character: Character] = ["“": "”", "「": "」", "『": "』", "\"": "\"", "‘": "’"]
        guard trimmed.count > 2, trimmed.first.flatMap({ pairs[$0] }) == trimmed.last else { return nil }
        return String(trimmed.dropFirst().dropLast())
    }

    static func displayIdentity(_ original: String, allowsPDFWordWrap: Bool) -> String {
        normalizedDisplay(original, joiningPDFWords: allowsPDFWordWrap)
    }

    private static func normalizedDisplay(_ value: String, joiningPDFWords: Bool) -> String {
        ReadingReviewQuote.display(value, joiningPDFWords: joiningPDFWords)
            .trimmingCharacters(in: quotePunctuation.union(.whitespacesAndNewlines))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func matchesDisplay(_ copy: String, _ original: String, allowsPDFWordWrap: Bool, atEnd: Bool = false) -> Bool {
        let visible = normalizedDisplay(copy, joiningPDFWords: false)
        let preserving = normalizedDisplay(original, joiningPDFWords: false)
        let joining = allowsPDFWordWrap ? normalizedDisplay(original, joiningPDFWords: true) : preserving
        return [preserving, joining].contains { expected in
            guard !expected.isEmpty else { return false }
            if visible.utf8.elementsEqual(expected.utf8) { return true }
            guard atEnd, let range = visible.range(of: expected, options: [.anchored, .backwards, .literal]),
                  let boundary = visible[..<range.lowerBound].last else { return false }
            return boundary.isWhitespace || boundary == ":" || boundary == "："
        }
    }

    private static func inlineText(_ value: String) -> String? {
        guard let inline = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return nil }
        return String(inline.characters)
    }

    private static func resolve(_ quote: String, in excerpts: [String], allowsPDFWordWrap: Bool) -> String? {
        func part(_ text: String, in sources: [String]) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            func matching(_ value: String) -> String? {
                if let literal = ReadingReviewQuote.resolve(value, fragments: sources, allowsPDFWordWrap: allowsPDFWordWrap) { return literal }
                let plain = value.trimmingCharacters(in: quotePunctuation).trimmingCharacters(in: .whitespacesAndNewlines)
                return plain == value ? nil : ReadingReviewQuote.resolve(plain, fragments: sources, allowsPDFWordWrap: allowsPDFWordWrap)
            }
            if let literal = matching(trimmed) { return literal }
            guard let visible = inlineText(trimmed), visible != trimmed else { return nil }
            return matching(visible)
        }
        if let literal = part(quote, in: excerpts) { return literal }
        // Explicit omissions may skip words inside one supplied fragment.
        // They never stitch together two pages or separately read excerpts.
        let marked = quote.replacingOccurrences(of: "…", with: "\u{1f}").replacingOccurrences(of: "...", with: "\u{1f}")
        guard marked.contains("\u{1f}") else { return nil }
        let parts = marked
            .split(separator: "\u{1f}").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        for fragment in excerpts {
            var rest = fragment, first: String?
            for segment in parts {
                guard let exact = part(segment, in: [rest]), let range = rest.range(of: exact, options: .literal) else {
                    first = nil
                    break
                }
                if first == nil { first = exact }
                rest = String(rest[range.upperBound...])
            }
            if let first { return first }
        }
        return nil
    }

    private static func claims(in content: String) -> [Claim] {
        guard content.contains("[unit:") else { return [] }
        let marks = MarkdownReferenceLinks.unitCitationSpans(content)
        guard !marks.isEmpty else { return [] }
        let quoteMarks = MarkdownReferenceLinks.answerQuoteSpans(content)
        let bytes = Array(content.utf8)
        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        func quotedText(_ range: Range<Int>, preceding unit: Range<Int>? = nil) -> String {
            // A quotation ID is its own citation, including inside a
            // Markdown block quote. Check the visible passage against
            // any accompanying unit link without absorbing that ID.
            var end = range.upperBound
            for quote in quoteMarks.reversed() where quote.range.upperBound <= end && quote.range.lowerBound >= range.lowerBound {
                if !bytes[quote.range.upperBound..<end].allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) {
                    guard end == range.upperBound, let unit,
                          accompanyingLocator(after: quote.range.upperBound, unit: unit, bytes: bytes) != nil else { break }
                }
                end = quote.range.lowerBound
            }
            return text(range.lowerBound..<end)
        }
        var claims: [Claim] = [], block: [String] = []
        var previousLiteral: String?
        var start = 0, markIndex = 0
        for (index, line) in content.components(separatedBy: "\n").enumerated() {
            let end = start + line.utf8.count
            defer { start = end + 1 }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let quotedBlock = trimmed.hasPrefix(">") && !trimmed.hasPrefix(">>")
            func body(_ value: String) -> String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return quotedBlock && trimmed.hasPrefix(">")
                    ? trimmed.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
            }
            guard markIndex < marks.count else { break }
            if marks[markIndex].range.lowerBound >= end {
                let plain = body(quotedText(start..<end))
                if trimmed.isEmpty { continue }
                if quotedBlock && !plain.isEmpty, !plain.hasPrefix("```"), !plain.hasPrefix("~~~") { block.append(plain) }
                else { block.removeAll() }
                previousLiteral = plain.isEmpty ? nil : trailingQuote(plain)
                continue
            }
            var cursor = start
            while markIndex < marks.count, marks[markIndex].range.lowerBound < end {
                let mark = marks[markIndex]
                var limit = mark.range.upperBound
                var links = [mark]
                markIndex += 1
                while markIndex < marks.count, marks[markIndex].range.upperBound <= end,
                      text(limit..<marks[markIndex].range.lowerBound).trimmingCharacters(in: betweenLinks).isEmpty {
                    let next = marks[markIndex]
                    links.append(next)
                    limit = next.range.upperBound
                    markIndex += 1
                }
                let prefix = body(quotedText(cursor..<mark.range.lowerBound, preceding: mark.range))
                let range = NSRange(prefix.startIndex..<prefix.endIndex, in: prefix)
                let withoutLocation = footer.stringByReplacingMatches(in: prefix, range: range, withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let bareLabel = sourceLabel.firstMatch(in: withoutLocation,
                    range: NSRange(withoutLocation.startIndex..<withoutLocation.endIndex, in: withoutLocation)) != nil
                var withoutFooter = bareLabel ? "" : withoutLocation
                if !bareLabel, let match = namedSourceLabel.firstMatch(in: withoutLocation,
                    range: NSRange(withoutLocation.startIndex..<withoutLocation.endIndex, in: withoutLocation)),
                   let label = Range(match.range, in: withoutLocation) {
                    let prior = withoutLocation[..<label.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                    if prior.isEmpty || trailingQuote(prior) != nil { withoutFooter = prior }
                }
                let literals: [String]
                if quotedBlock || (withoutFooter.isEmpty && !block.isEmpty) {
                    let lines = (block + [withoutFooter]).filter { !$0.isEmpty }
                    let separate = lines.compactMap { trailingQuote($0, entire: true) }
                    let passage = lines.joined(separator: "\n")
                    literals = separate.count == lines.count ? separate : [trailingQuote(passage, entire: true) ?? passage]
                } else {
                    let trailing = trailingQuote(withoutFooter) ?? (withoutFooter.isEmpty ? previousLiteral : nil)
                    let embedded = attributedQuotation.matches(in: withoutFooter, range: NSRange(withoutFooter.startIndex..., in: withoutFooter))
                        .compactMap { literal(in: $0, text: withoutFooter) }
                    literals = embedded + (trailing.flatMap { embedded.contains($0) ? nil : [$0] } ?? [])
                }
                for literal in literals where !literal.contains("[doc:") && !literal.contains("[message:")
                    && literal.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(6).count == 6 {
                    claims.append(.init(line: index + 1, text: literal, marks: links))
                }
                cursor = limit
                block.removeAll()
                previousLiteral = nil
            }
        }
        return claims
    }

    private static func trailingQuote(_ text: String, entire: Bool = false) -> String? {
        guard let match = quotation.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) else { return nil }
        if entire {
            guard let span = Range(match.range, in: text),
                  text[..<span.lowerBound].allSatisfy({ $0.isWhitespace || "*_~".contains($0) }) else { return nil }
        }
        return literal(in: match, text: text)
    }

    private static func literal(in match: NSTextCheckingResult, text: String) -> String? {
        (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }.first
    }
}

extension ReadingQuerySession {
    func checkQuotedCitations(_ text: String, guide: Bool = false) -> ReadingQuotedCitation.Check {
        var result = ReadingQuotedCitation.check(text, excerpts: sourceExcerpts, allowsPDFWordWrap: snapshot.sourceIsPDF, guide: guide)
        if checksContextualQuotations, guide || result.issues.isEmpty {
            result.issues += ReadingQuotedCitation.contextualIssues(in: text, excerpts: sourceExcerpts, allowsPDFWordWrap: snapshot.sourceIsPDF)
        }
        return result
    }
}
