import Foundation

/// Verifies verbatim passages attached to original-text links. An ordinary
/// sentence with a source link still receives the existing ID check.
enum ReadingQuotedCitation {
    struct Issue {
        let line: Int
        let quote: String
        let citedIDs: [String]
        let matchingIDs: [String]
        let inlineRange: Range<Int>?

        init(line: Int, quote: String, citedIDs: [String], matchingIDs: [String], inlineRange: Range<Int>? = nil) {
            self.line = line
            self.quote = quote
            self.citedIDs = citedIDs
            self.matchingIDs = matchingIDs
            self.inlineRange = inlineRange
        }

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
        var linkTargets: [Range<Int>: Set<[Evidence]>] = [:]
        var paragraphCitations: [ParagraphCitations] = []
        var issues: [Issue] = []

        mutating func record(_ evidence: [Evidence]) {
            for part in evidence where verified[part.unitID]?.contains(part.quote) != true {
                verified[part.unitID, default: []].append(part.quote)
            }
        }
    }

    struct ParagraphCitations {
        let movedFooter: Range<Int>?
        let links: [(offset: Int, evidence: [Evidence])]
    }

    private typealias UnitMark = (range: Range<Int>, id: String)

    private struct Claim {
        let line: Int
        let text: String
        let marks: [UnitMark]
        let requiresVerification: Bool
        let inlinePrefix: Range<Int>?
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
        #"(?i)^(?:(?:出自|出[处處](?:[见見])?|原文[见見]?|[见見]|sources?)[:： \t]*)?(?:(?:PDF[ \t]*)?(?:第[ \t]*)?"#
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
    static func repeatedLocatorEnd(after offset: Int, matching locators: [String], bytes: [UInt8]) -> Int {
        let tail = bytes[offset..<min(bytes.count, offset + 384)].prefix { $0 != 10 && $0 != 13 }
        let suffix = String(decoding: tail, as: UTF8.self)
        guard let start = suffix.firstIndex(where: { $0 != " " && $0 != "\t" }) else { return offset }
        let opening = suffix[start]
        guard opening == "（" || opening == "(" else { return offset }
        let closing: Character = opening == "（" ? "）" : ")"
        var depth = 1
        guard let end = suffix.indices.drop(while: { $0 <= start }).first(where: { index in
            if suffix[index] == opening { depth += 1 }
            if suffix[index] == closing { depth -= 1 }
            return depth == 0
        }) else { return offset }
        let supplied = suffix[suffix.index(after: start)..<end].trimmingCharacters(in: .whitespaces)
        func normalized(_ value: String) -> String {
            String(value.compactMap { character -> Character? in
                if character.isWhitespace { return nil }
                if "-–—至".contains(character) { return "–" }
                if character == "頁" { return "页" }
                return character
            }).lowercased()
        }
        guard !supplied.isEmpty, locators.contains(where: { normalized(supplied) == normalized($0) }) else { return offset }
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
        guard let parts = resolve(quote, in: [fragment], allowsPDFWordWrap: allowsPDFWordWrap),
              parts.count == 1, let literal = parts.first,
              let range = fragment.range(of: literal, options: .literal),
              fragment[range.upperBound...].range(of: literal, options: .literal) == nil else { return false }
        let before = String(fragment[..<range.lowerBound].suffix(360))
        let after = String(fragment[range.upperBound...].prefix(160))
        return openingAction.firstMatch(in: before, range: NSRange(before.startIndex..., in: before)) != nil
            && openingCue.firstMatch(in: after, range: NSRange(after.startIndex..., in: after)) != nil
    }

    static func check(_ content: String, excerpts: [(String, String)], allowsPDFWordWrap: Bool, guide: Bool,
                      selectedPassages: Bool = false, canLink: (Evidence) -> Bool) -> Check {
        guard content.contains(selectedPassages ? "[passage:" : "[unit:") else { return Check() }
        let marks = selectedPassages ? MarkdownReferenceLinks.answerQuoteSpans(content, prefix: "passage:")
            : MarkdownReferenceLinks.unitCitationSpans(content)
        guard !marks.isEmpty else { return Check() }
        let bytes = Array(content.utf8)
        let claims = claims(in: content, marks: marks, bytes: bytes)
        let supplied = Dictionary(grouping: excerpts.filter { !$0.1.isEmpty }, by: { $0.0 }).mapValues { $0.map(\.1) }
        var result = Check()
        for claim in claims {
            let cited = claim.marks.filter { supplied[$0.id] != nil }
            var matched = false
            for (range, id) in cited {
                if let parts = resolve(claim.text, in: supplied[id] ?? [], allowsPDFWordWrap: allowsPDFWordWrap) {
                    matched = true
                    let evidence = parts.map { Evidence(unitID: id, quote: $0) }
                    result.record(evidence)
                    result.linkTargets[range, default: []].insert(evidence)
                }
            }
            // Adjacent links can support different clauses of one sentence.
            // A quotation still has to resolve in one of those supplied
            // fragments. A single wrong page or a cross-page splice fails.
            if !matched, claim.requiresVerification, !cited.isEmpty {
                let citedIDs = Array(Set(cited.map(\.id))).sorted()
                let matches = guide ? Array(supplied.keys.sorted().lazy
                    .filter { !citedIDs.contains($0) && resolve(claim.text, in: supplied[$0] ?? [], allowsPDFWordWrap: allowsPDFWordWrap) != nil }.prefix(4)) : []
                let range = guide ? inlineRepairRange(for: claim, bytes: bytes) : nil
                result.issues.append(.init(line: claim.line, quote: claim.text, citedIDs: citedIDs, matchingIDs: matches, inlineRange: range))
                if result.issues.count == (guide ? 8 : 1) { break }
            }
        }
        if result.issues.isEmpty {
            result.paragraphCitations = paragraphCitations(in: content, marks: marks, supplied: supplied,
                                                          allowsPDFWordWrap: allowsPDFWordWrap, canLink: canLink,
                                                          direct: result.linkTargets)
            for group in result.paragraphCitations {
                for (_, evidence) in group.links { result.record(evidence) }
            }
        }
        return result
    }

    private static func inlineRepairRange(for claim: Claim, bytes: [UInt8]) -> Range<Int>? {
        guard let prefix = claim.inlinePrefix, let mark = claim.marks.first else { return nil }
        let text = String(decoding: bytes[prefix], as: UTF8.self)
        guard let match = inlineQuotation.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
              let span = Range(match.range, in: text), literal(in: match, text: text) == claim.text else { return nil }
        let end = prefix.lowerBound + text[..<span.upperBound].utf8.count
        guard let locator = accompanyingLocator(after: end, unit: mark.range, bytes: bytes) else { return nil }
        return (prefix.lowerBound + text[..<span.lowerBound].utf8.count)..<locator.upperBound
    }

    private static let paragraphGap = try! NSRegularExpression(pattern: #"\n[ \t\r]*\n"#)

    /// Link the exact quotes covered by a trailing source group. A page
    /// without a uniquely located quote keeps its original page link.
    private static func paragraphCitations(in content: String, marks: [UnitMark], supplied: [String: [String]],
                                           allowsPDFWordWrap: Bool, canLink: (Evidence) -> Bool,
                                           direct: [Range<Int>: Set<[Evidence]>]) -> [ParagraphCitations] {
        guard !supplied.isEmpty else { return [] }
        let bytes = Array(content.utf8)
        var cursor = 0, previousEnd = 0, result: [ParagraphCitations] = []
        while cursor < marks.count {
            let first = marks[cursor].range.lowerBound
            let start = cursor
            var end = marks[cursor].range.upperBound
            cursor += 1
            while cursor < marks.count,
                  bytes[end..<marks[cursor].range.lowerBound].count <= 24,
                  String(decoding: bytes[end..<marks[cursor].range.lowerBound], as: UTF8.self)
                      .trimmingCharacters(in: betweenLinks.union(.newlines)).isEmpty {
                end = marks[cursor].range.upperBound; cursor += 1
            }
            let lower = previousEnd
            previousEnd = end
            let tail = bytes[end...].prefix(while: { $0 != 10 && $0 != 13 })
            guard first - lower <= 8_192, tail.count <= 16,
                  String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespaces).allSatisfy({ ".。!?！？".contains($0) })
            else { continue }
            let group = marks[start..<cursor]
            let ids = Set(group.map(\.id))
            guard (1...8).contains(ids.count), ids.allSatisfy({ supplied[$0] != nil }) else { continue }

            let prefix = String(decoding: bytes[lower..<first], as: UTF8.self)
            // Leave fenced code, links, formulae and tables to the Markdown
            // renderer. These characters also guard the scope of the scan.
            guard !prefix.contains(where: { "\u{60}$\\[]<|~".contains($0) }),
                  !prefix.split(separator: "\n").contains(where: { $0.hasPrefix("    ") || $0.hasPrefix("\t") }) else { continue }
            let lastLine = prefix.lastIndex(of: "\n").map { prefix.index(after: $0) } ?? prefix.startIndex
            let label = prefix[lastLine...].trimmingCharacters(in: .whitespacesAndNewlines)
            let hasLabel = sourceLabel.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)) != nil
            let bodyEnd = hasLabel ? lastLine : prefix.endIndex
            guard let lastContent = prefix[..<bodyEnd].lastIndex(where: { !$0.isWhitespace }) else { continue }
            let preceding = String(prefix[...lastContent])
            let gaps = paragraphGap.matches(in: preceding, range: NSRange(preceding.startIndex..., in: preceding))
            let boundary = gaps.count >= 6
                ? Range(gaps[gaps.count - 6].range, in: preceding)?.upperBound ?? preceding.startIndex : preceding.startIndex
            let relative = preceding[..<boundary].utf8.count
            let paragraph = String(preceding[boundary...])
            let lastParagraphStart = paragraphGap.matches(in: paragraph, range: NSRange(paragraph.startIndex..., in: paragraph)).last
                .flatMap { Range($0.range, in: paragraph)?.upperBound }
                .map { paragraph[..<$0].utf8.count } ?? 0
            let existing = Set(group.flatMap { marker -> [Evidence] in
                guard let matches = direct[marker.range], matches.count == 1 else { return [] }
                return matches.first ?? []
            })
            var seen = Set<[Evidence]>()
            var links: [(offset: Int, evidence: [Evidence])] = []
            var movedFromEarlierParagraph = false
            var ambiguous = false
            for quote in footerQuotes(in: paragraph) {
                let matches: [[Evidence]] = ids.compactMap { id in
                    resolve(quote.text, in: supplied[id] ?? [], allowsPDFWordWrap: allowsPDFWordWrap)
                        .map { $0.map { Evidence(unitID: id, quote: $0) } }
                }
                if matches.count > 1 { ambiguous = true }
                guard matches.count == 1, let evidence = matches.first, evidence.allSatisfy(canLink),
                      seen.insert(evidence).inserted else { continue }
                movedFromEarlierParagraph = movedFromEarlierParagraph || quote.isBlock || quote.offset < lastParagraphStart
                links.append((lower + relative + quote.offset, evidence))
            }
            guard links.count >= 2 || (!links.isEmpty && movedFromEarlierParagraph) else { continue }
            let proofs = Set(links.flatMap(\.evidence))
            guard !proofs.isSubset(of: existing) else { continue }
            let move = !ambiguous && Set(proofs.map(\.unitID)) == ids && existing.isSubset(of: proofs)
            if !move { links.removeAll { $0.evidence.allSatisfy(existing.contains) } }
            guard !links.isEmpty else { continue }
            let footerOffset = hasLabel ? lower + prefix[..<lastLine].utf8.count : first
            result.append(.init(movedFooter: move ? footerOffset..<end : nil, links: links))
        }
        return result
    }

    private static func footerQuotes(in body: String) -> [(offset: Int, text: String, isBlock: Bool)] {
        // Each offset is the end of the displayed quote in the original
        // Markdown, so its text and surrounding formatting stay intact.
        var result: [(offset: Int, text: String, isBlock: Bool)] = []
        func add(_ text: String, at offset: Int, isBlock: Bool) {
            guard text.utf8.count <= 1_400,
                  text.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(6).count == 6,
                  isBlock || !text.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.letters.contains($0) }) else { return }
            result.append((offset, text, isBlock))
        }
        let bytes = Array(body.utf8)
        if body.contains(">") {
            let lineStarts = [0] + bytes.indices.filter { bytes[$0] == 10 }.map { $0 + 1 }
            let bounds = lineStarts.last == bytes.count ? lineStarts : lineStarts + [bytes.count]
            for block in displayedBlocks(in: body, lineStarts: bounds) {
                let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let last = bytes[..<block.end].lastIndex(where: { ![9, 10, 13, 32].contains($0) }) {
                    add(unwrappedQuote(text) ?? text, at: last + 1, isBlock: true)
                }
            }
        }
        var offset = 0
        for line in body.components(separatedBy: "\n") {
            defer { offset += line.utf8.count + 1 }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix(">"), !trimmed.hasPrefix("#") else { continue }
            let matches = inlineQuotation.matches(in: line, range: NSRange(line.startIndex..., in: line)).prefix(12)
            for match in matches {
                if let range = Range(match.range, in: line), let value = literal(in: match, text: line) {
                    add(value, at: offset + line[..<range.upperBound].utf8.count, isBlock: false)
                }
            }
        }
        return Array(result.sorted { $0.offset < $1.offset }.suffix(16))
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

    /// Find the copied spelling in a literal attached to an exact source link.
    /// Edit the word in place so quote marks and Markdown formatting survive.
    static func copiedSpelling(in prefix: String, quote: String, reviewed: String) -> (Range<Int>, String)? {
        let original = ReadingReviewQuote.display(quote, joiningPDFWords: true).split(whereSeparator: \.isWhitespace)
        let revised = reviewed.split(whereSeparator: \.isWhitespace)
        guard original.count == revised.count else { return nil }
        let differences = zip(original, revised).filter { $0.0 != $0.1 }
        guard differences.count == 1, let (old, new) = differences.first else { return nil }

        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let end = prefix.lastIndex(where: { !$0.isWhitespace }).map({ prefix.index(after: $0) }) else { return nil }
        let lineStart = prefix[..<end].lastIndex(where: \.isNewline).map { prefix.index(after: $0) } ?? prefix.startIndex
        let line = String(prefix[lineStart..<end])
        let range: Range<String.Index>
        if let match = quotation.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let body = (1..<match.numberOfRanges).compactMap({ Range(match.range(at: $0), in: line) }).first,
           let visible = visibleProse(String(line[body])), matchesDisplay(visible, quote, allowsPDFWordWrap: true) {
            let start = prefix.utf8.index(lineStart, offsetBy: line[..<body.lowerBound].utf8.count)
            range = start..<prefix.utf8.index(start, offsetBy: line[body].utf8.count)
        } else if let start = prefix.firstIndex(where: { !$0.isWhitespace }) {
            let block = trimmed.split(whereSeparator: \.isNewline)
            let body: String
            if block.allSatisfy({ $0.hasPrefix("> ") }) {
                body = block.map { $0.dropFirst(2) }.joined(separator: "\n")
            } else {
                body = line
            }
            guard let visible = visibleProse(body), matchesDisplay(unwrappedQuote(visible) ?? visible, quote, allowsPDFWordWrap: true) else { return nil }
            range = (body == line ? lineStart : start)..<end
        } else { return nil }
        let literal = String(prefix[range])
        let pattern = "(?<![\\p{L}\\p{M}])" + NSRegularExpression.escapedPattern(for: String(old)) + "(?![\\p{L}\\p{M}])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let occurrences = regex.matches(in: literal, range: NSRange(literal.startIndex..., in: literal))
        guard occurrences.count == 1, let match = occurrences.first, let word = Range(match.range, in: literal) else { return nil }
        let lower = prefix[..<range.lowerBound].utf8.count + literal[..<word.lowerBound].utf8.count
        return (lower..<(lower + literal[word].utf8.count), String(new))
    }

    static func appendedQuoteBytes(in suffix: String, displaying original: String, allowsPDFWordWrap: Bool) -> Int {
        guard let match = appendedQuotation.firstMatch(in: suffix, range: NSRange(suffix.startIndex..., in: suffix)),
              let range = Range(match.range, in: suffix), let copy = literal(in: match, text: suffix),
              let visible = visibleProse(copy), matchesDisplay(visible, original, allowsPDFWordWrap: allowsPDFWordWrap) else { return 0 }
        return suffix[range].utf8.count
    }

    private static let inlineQuotation = try! NSRegularExpression(pattern: quoteBody)
    private static let followingGloss = try! NSRegularExpression(pattern:
        #"(?i)^[ \t]*(?:（[^（）]{1,160}）|\([^()]{1,160}\)|[，,：:—–][ \t]*(?:即|也就是(?:说)?|意思是|意为|译[为作]|\b(?:that is|which means|meaning)\b)[ \t]*\S)"#)

    private static func quotationWithGloss(in text: String) -> String? {
        guard text.contains(where: { "“「『\"‘".contains($0) }), let plain = visibleProse(text) else { return nil }
        let candidates = inlineQuotation.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).compactMap { quote -> String? in
            guard let range = Range(quote.range, in: plain), let literal = literal(in: quote, text: plain) else { return nil }
            let tail = String(plain[range.upperBound...].prefix(162))
            return followingGloss.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)) == nil ? nil : literal
        }
        return candidates.count == 1 ? candidates.first : nil
    }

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

    private static func resolve(_ quote: String, in excerpts: [String], allowsPDFWordWrap: Bool) -> [String]? {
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
        if let literal = part(quote, in: excerpts) { return [literal] }
        // Explicit omissions may skip words inside one supplied fragment.
        // They never stitch together two pages or separately read excerpts.
        let marked = quote.replacingOccurrences(of: "…", with: "\u{1f}").replacingOccurrences(of: "...", with: "\u{1f}")
        guard marked.contains("\u{1f}") else { return nil }
        let parts = marked
            .split(separator: "\u{1f}").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        for fragment in excerpts {
            var rest = fragment
            var verified: [String] = []
            for segment in parts {
                guard let exact = part(segment, in: [rest]), let range = rest.range(of: exact, options: .literal) else {
                    break
                }
                verified.append(exact)
                rest = String(rest[range.upperBound...])
            }
            if verified.count == parts.count { return verified }
        }
        return nil
    }

    private static func claims(in content: String, marks: [UnitMark], bytes: [UInt8]) -> [Claim] {
        let quoteMarks = MarkdownReferenceLinks.answerQuoteSpans(content)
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
                var preceding = quotedText(cursor..<mark.range.lowerBound, preceding: mark.range)
                if links.count == 1, let opening = preceding.lastIndex(where: { $0 == "（" || $0 == "(" }),
                   let wrapper = accompanyingLocator(after: cursor + preceding[..<opening].utf8.count, unit: mark.range, bytes: bytes),
                   wrapper.upperBound > mark.range.upperBound {
                    preceding = String(preceding[..<opening])
                }
                let prefix = body(preceding)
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
                // An inline gloss can separate a quotation from its link.
                // Upgrade that link only when a single such quote matches
                // the cited, supplied text. Unmatched glosses stay prose.
                let optionalQuote = literals.isEmpty && !quotedBlock ? quotationWithGloss(in: withoutFooter) : nil
                let candidates = optionalQuote.map { [$0] } ?? literals
                let inlinePrefix = !quotedBlock && block.isEmpty && literals.count == 1 && links.count == 1
                    ? cursor..<mark.range.lowerBound : nil
                for literal in candidates where !literal.contains("[doc:") && !literal.contains("[message:")
                    && literal.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(6).count == 6 {
                    claims.append(.init(line: index + 1, text: literal, marks: links, requiresVerification: optionalQuote == nil,
                                        inlinePrefix: inlinePrefix))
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
        // A repair packet may include a verified quote as well as its whole
        // authorized unit. Use the full slice once when proving occurrences.
        let excerpts = Dictionary(grouping: sourceExcerpts, by: { $0.0 }).flatMap { id, rows in
            guard rows.count > 1, let source = snapshot.sourceSlice(id: id),
                  let complete = rows.first(where: { source.text.utf8.elementsEqual($0.1.utf8) }) else { return rows }
            return [complete]
        }
        var result = ReadingQuotedCitation.check(text, excerpts: excerpts, allowsPDFWordWrap: snapshot.sourceIsPDF,
                                                guide: guide, canLink: canLinkAnswerQuote)
        if checksContextualQuotations, guide || result.issues.isEmpty {
            let shared = knowledgeChatMaterial?.selectedSources?.map { ($0.id, $0.source.text) } ?? []
            result.issues += ReadingQuotedCitation.contextualIssues(in: text, excerpts: excerpts + shared, allowsPDFWordWrap: snapshot.sourceIsPDF)
        }
        return result
    }
}
