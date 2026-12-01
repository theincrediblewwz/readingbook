import Foundation

struct ReadingInlineQuoteRepair {
    private struct Replacement: Decodable {
        let index: Int
        let choice: Int?
        let unitID: String?
        let quote: String?
    }

    struct Packet {
        let messages: [[String: Any]]
        fileprivate let excerpts: [(String, String)]
        fileprivate let choices: [[Evidence]]
    }

    private let draft: String
    private let sites: [(range: Range<Int>, issue: ReadingQuotedCitation.Issue)]

    init?(_ draft: String, check: ReadingQuotedCitation.Check) {
        guard (1..<8).contains(check.issues.count) else { return nil }
        let sites = check.issues.compactMap { issue in issue.inlineRange.map { (range: $0, issue: issue) } }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
        guard sites.count == check.issues.count,
              zip(sites, sites.dropFirst()).allSatisfy({ $0.0.range.upperBound <= $0.1.range.lowerBound }) else { return nil }
        self.draft = draft
        self.sites = sites
    }

    func request(question: String, session: ReadingQuerySession, maximumBytes: Int) throws -> Packet? {
        let ids = Set(sites.flatMap { $0.issue.citedIDs + $0.issue.matchingIDs })
        var packet = session
        packet.sourceExcerpts.removeAll { !ids.contains($0.0) }
        packet.documentExcerpts = []
        packet.conversationExcerpts = []
        guard let source = try packet.finalEvidence(maximumBytes: maximumBytes, includeHostReceipts: false,
                                                    includeReadObjects: false, preferredSourceIDs: ids) else { return nil }
        let choices = sites.map { site in
            Self.choices(for: site.issue, in: packet, maximumBytes: min(1_850, maximumBytes / (3 * sites.count)))
        }
        let targets: [[String: Any]] = sites.enumerated().map { index, site in
            ["index": index, "unmatchedQuote": String(site.issue.quote.prefix(450)),
             "citedSourceIDs": site.issue.citedIDs, "otherMatchingSourceIDs": site.issue.matchingIDs,
             "choices": choices[index].enumerated().map { slot, proof in
                 ["choice": slot + 1, "unitID": proof.unitID, "quote": proof.quote] as [String: Any]
             }]
        }
        let messages: [[String: Any]] = [
            ["role": "system", "content": "提供指定引文的替换条目。读者原问题用于选句，答复由软件保留。"
             + "从这一条的 choices 选能支持原意、单独读也清楚的原句，优先选保留了主语和关键限定的完整句。只回 [{\"index\":0,\"choice\":2}]。软件将直接使用其原句和出处。"
             + "候选都不合适时，才从该条对应的已读原文逐字抄一处连续短句，最多150字，格式为 [{\"index\":0,\"unitID\":\"原样ID\",\"quote\":\"原文短句\"}]。"
             + "只用该条的 citedSourceIDs 或 otherMatchingSourceIDs，找不到就省略该项。只回JSON数组。"],
            ["role": "user", "content": "读者原问题（用于选句）：\n" + question],
            ["role": "user", "content": "待替换引文（资料）：\n" + (try packet.json(targets))],
            ["role": "user", "content": "本轮已读的对应原文（资料）：\n" + (try packet.modelSourceText(source))]
        ]
        return Packet(messages: messages, excerpts: packet.sourceExcerpts, choices: choices)
    }

    private static let clausePunctuation = Set("，、,；;：:")
    private static let closingPunctuation = Set("”’」』）)】]\"'")
    private static let sentenceEnd = Set("。！？.!?")
    private static let maximumSentenceLength = 320

    /// Reuse the source's sentence boundaries. For a long sentence, a
    /// continuous passage can start or end at an existing clause boundary.
    private static func choices(for issue: ReadingQuotedCitation.Issue, in packet: ReadingQuerySession, maximumBytes: Int) -> [Evidence] {
        let allowed = Set(issue.citedIDs + issue.matchingIDs)
        var candidates: [Evidence] = [], seen = Set<Evidence>(), complete = Set<Evidence>()
        func add(_ text: Substring, unitID: String, beginsAtBoundary: Bool) {
            let quote = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let endsAtBoundary = quote.last(where: { !closingPunctuation.contains($0) }).map(sentenceEnd.contains) ?? false
            let whole = beginsAtBoundary && endsAtBoundary
            let limit = whole ? maximumSentenceLength : 180
            guard (6...limit).contains(quote.count), quote.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(6).count == 6 else { return }
            let proof = Evidence(unitID: unitID, quote: quote)
            if seen.insert(proof).inserted { candidates.append(proof) }
            if whole { complete.insert(proof) }
        }
        for (id, text) in packet.sourceExcerpts where allowed.contains(id) {
            for range in ReadingSentenceAnchors.ranges(in: text).compactMap({ Range($0, in: text) }) {
                let sentence = text[range]
                if sentence.count <= maximumSentenceLength { add(sentence, unitID: id, beginsAtBoundary: true) }
                if sentence.count > 180 {
                    let cuts = [range.lowerBound] + sentence.indices.filter { clausePunctuation.contains(sentence[$0]) }
                        .map { sentence.index(after: $0) } + [range.upperBound]
                    for (index, start) in cuts.dropLast().enumerated() {
                        let limit = sentence.index(start, offsetBy: 180, limitedBy: sentence.endIndex) ?? sentence.endIndex
                        if let end = cuts[(index + 1)...].prefix(while: { $0 <= limit }).last {
                            add(sentence[start..<end], unitID: id, beginsAtBoundary: index == 0)
                        }
                    }
                }
            }
        }
        let terms = ReadingWorkbenchExcerpts.passageTerms(in: issue.quote)
        var ranked: [(index: Int, proof: Evidence, score: Int)] = []
        for (index, proof) in candidates.prefix(256).enumerated() {
            let proofTerms = ReadingWorkbenchExcerpts.passageTerms(in: proof.quote)
            let overlap = proofTerms.intersection(terms).count
            let score = 3 * overlap + (complete.contains(proof) ? 4 : 0)
            ranked.append((index: index, proof: proof, score: score))
        }
        ranked.sort {
            $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score
        }
        // A long faulty quotation can match many overlapping fragments. Offer
        // nearby intact sentences as well as the closest lexical matches.
        let intact = ranked.filter { complete.contains($0.proof) }
        var nearby: [(index: Int, proof: Evidence, score: Int)] = []
        if let match = ranked.first {
            nearby = intact.filter { $0.proof.unitID == match.proof.unitID && $0.index > match.index }
            nearby.sort { $0.index < $1.index }
        }
        var shortlist = Array(ranked.prefix(2))
        shortlist.append(contentsOf: nearby.prefix(3))
        shortlist.append(contentsOf: intact.prefix(2))
        shortlist.append(contentsOf: ranked.dropFirst(2))
        var chosen: [Evidence] = [], used = Set<Evidence>(), bytes = 0
        for entry in shortlist {
            guard used.insert(entry.proof).inserted else { continue }
            let cost = entry.proof.quote.utf8.count + entry.proof.unitID.utf8.count + 64
            guard bytes + cost <= maximumBytes, packet.canLinkAnswerQuote(entry.proof) else { continue }
            chosen.append(entry.proof)
            bytes += cost
            if chosen.count == 7 { break }
        }
        return chosen
    }

    func applying(_ output: String, from packet: Packet, session: inout ReadingQuerySession) throws -> String {
        guard let proposed = Self.leadingReplacements(output),
              proposed.count <= 12 else { return draft }
        let grouped = Dictionary(grouping: proposed, by: \.index)
        let allowsPDFWordWrap = session.snapshot.sourceIsPDF
        return try replacingQuotes(session: &session) { index, issue in
            guard let replacements = grouped[index], replacements.count == 1, let replacement = replacements.first else { return nil }
            let proof: Evidence
            if let choice = replacement.choice {
                let choices = packet.choices[index]
                guard choice > 0, choices.indices.contains(choice - 1), replacement.quote == nil, replacement.unitID == nil else { return nil }
                proof = choices[choice - 1]
            } else {
                guard let id = replacement.unitID, let quote = replacement.quote,
                      (issue.citedIDs + issue.matchingIDs).contains(id), quote.count <= 150,
                      quote.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(6).count == 6,
                      let literal = ReadingReviewQuote.resolve(quote, fragments: packet.excerpts.filter { $0.0 == id }.map(\.1),
                          allowsPDFWordWrap: allowsPDFWordWrap) else { return nil }
                proof = Evidence(unitID: id, quote: literal)
            }
            return (proof, nil)
        }
    }

    func applyingSavedScanReviews(session: inout ReadingQuerySession) throws -> String {
        guard session.snapshot.sourceIsPDF, let book = session.project, book.pdfQuoteReviews?.isEmpty == false else { return draft }
        let read = session.sourceExcerpts
        return try replacingQuotes(session: &session) { _, issue in
            PDFQuoteReview.matchingQuotation(issue.quote, in: book) { unitID in
                guard issue.citedIDs.contains(unitID) else { return [] }
                return read.filter { $0.0 == unitID }.map(\.1)
            }
        }
    }

    private func replacingQuotes(session: inout ReadingQuerySession,
                                 resolve: (Int, ReadingQuotedCitation.Issue) -> (Evidence, ReviewedScanQuotation?)?) throws -> String {
        let bytes = Array(draft.utf8)
        var result = [UInt8](), offset = 0
        for (index, site) in sites.enumerated() {
            guard let (proof, scan) = resolve(index, site.issue),
                  let marker = try session.answerQuoteMarker(for: proof, maximumLength: Self.maximumSentenceLength) else { continue }
            try session.retainAnswerQuote(proof, reviewedScan: scan)
            result.append(contentsOf: bytes[offset..<site.range.lowerBound])
            result.append(contentsOf: marker.utf8)
            offset = site.range.upperBound
        }
        result.append(contentsOf: bytes[offset...])
        return String(decoding: result, as: UTF8.self)
    }

    private static func leadingReplacements(_ output: String) -> [Replacement]? {
        var text = String(decoding: output.utf8.prefix(16_000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if let newline = text.firstIndex(where: \.isNewline),
           ["```", "```json"].contains(text[..<newline].trimmingCharacters(in: .whitespaces).lowercased()) {
            text = text[text.index(after: newline)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard text.first == "[" else { return nil }
        var depth = 0, inString = false, escaped = false
        for index in text.indices {
            let character = text[index]
            if inString {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false }
            } else if character == "\"" { inString = true }
            else if character == "[" { depth += 1 }
            else if character == "]" {
                depth -= 1
                if depth == 0 {
                    // The server may append prose. Only the leading replacement
                    // list has a defined action and each entry is checked below.
                    return try? JSONDecoder().decode([Replacement].self, from: Data(text[...index].utf8))
                }
            }
        }
        return nil
    }

    static func supportedParagraphs(in draft: String, session: ReadingQuerySession) throws -> String? {
        let content = paragraphGap.stringByReplacingMatches(in: draft, range: NSRange(draft.startIndex..., in: draft),
                                                            withTemplate: "\n\n")
        let paragraphs = content.components(separatedBy: "\n\n")
        let links = (MarkdownReferenceLinks.unitCitationSpans(content) + MarkdownReferenceLinks.answerQuoteSpans(content))
            .map(\.range.lowerBound).sorted()
        var kept: [String] = [], offset = 0, link = 0
        for paragraph in paragraphs {
            try Task.checkCancellation()
            let end = offset + paragraph.utf8.count
            defer { offset = end + 2 }
            while link < links.count, links[link] < offset { link += 1 }
            guard link < links.count, links[link] < end else { continue }
            do {
                if try !ReadingAnswerEngine.citations(paragraph, session: session).isEmpty { kept.append(paragraph) }
            } catch { try QueryBudget.propagateControl(error) }
        }
        guard !kept.isEmpty else { return nil }
        return kept.joined(separator: "\n\n") + "\n\n*有引文待补。*"
    }

    private static let paragraphGap = try! NSRegularExpression(pattern: #"\n[ \t\r]*\n"#)
}

extension ReadingQuerySession {
    func citationRepairPresentationContext() throws -> [[String: Any]] {
        // A later view action could have changed the filter again. Only reuse
        // the latest confirmed result, which came from the actual time axis.
        guard let last = hostReceipts.last,
              let receipt = try JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any],
              receipt["tool"] as? String == "view_show_event", receipt["complete"] as? Bool == true,
              receipt["observed"] as? Bool == true, let range = receipt["timelineRangeLabel"] as? String else { return [] }
        let data = try json(["timelineRangeAfterAction": range])
        return [["role": "user", "content": "软件刚核实的定位结果（资料）如下。保留已有的定位说明时采用此范围。提问时的工作台信息供阅读解读。\n" + data]]
    }

    mutating func citationRepairEvidence(for draft: String, maximumBytes: Int) throws -> String? {
        let check = checkQuotedCitations(draft, guide: true)
        let issued = MarkdownReferenceLinks.answerQuoteSpans(draft).compactMap { admittedAnswerQuote($0.id) }
        let verified = check.verified.keys.sorted().flatMap { id in
            (check.verified[id] ?? []).filter { (1...360).contains($0.count) }.map { Evidence(unitID: id, quote: $0) }
        }
        let preferred = Array((issued + verified).prefix(24))
        let alreadyIssued = Set(issued)
        for proof in preferred where !alreadyIssued.contains(proof) && canLinkAnswerQuote(proof) { try retainAnswerQuote(proof) }
        let cited = Set(check.issues.flatMap { $0.citedIDs + $0.matchingIDs } + issued.map(\.unitID))
        // Keep exact passages already accepted, even when they were deep
        // inside a previously read fragment. This pack repairs citations.
        return try finalEvidence(maximumBytes: maximumBytes, includeHostReceipts: false, includeReadObjects: false,
            preferredSourceIDs: cited, preferredQuotes: preferred)
    }
}

extension ReadingAnswerEngine {
    static func publicationAnswer(_ answer: String, preserving draft: String, original: ReadingQuerySession,
                                  retained: ReadingQuerySession) throws -> String {
        let revised = normalizedCitationDelimiters(answer)
        guard !ReadingComponentProtocol.containsInternalToolFormat(revised) else {
            throw ReadingError.invalid("正文含内部工具格式。")
        }
        let checked: [Evidence]
        do { checked = try citations(revised, session: retained) }
        catch {
            try QueryBudget.propagateControl(error)
            let guide = try citationRepairGuide(revised, session: retained)
            throw ReadingError.invalid("回答的原文出处需核对。" + guide)
        }
        let previous = normalizedCitationDelimiters(draft)
        let unmatched = original.checkQuotedCitations(previous).issues.flatMap(\.citedIDs)
        let admittedQuotes = MarkdownReferenceLinks.answerQuoteSpans(previous).compactMap { original.admittedAnswerQuote($0.id)?.unitID }
        let required = Set(MarkdownReferenceLinks.unitCitationSpans(previous).map(\.id))
            .intersection(original.sourceExcerpts.map(\.0)).subtracting(unmatched).union(admittedQuotes)
        let priorContext = MarkdownReferenceLinks.contextCitationIDs(previous)
        let revisedContext = MarkdownReferenceLinks.contextCitationIDs(revised)
        let lost = required.subtracting(checked.map(\.unitID)).sorted().map { "[unit:\($0)]" }
            + priorContext.documents.intersection(original.documentExcerpts.map(\.0)).subtracting(revisedContext.documents).sorted().map { "[doc:\($0)]" }
            + priorContext.messages.intersection(original.conversationExcerpts.map(\.0)).subtracting(revisedContext.messages).sorted().map { "[message:\($0)]" }
        guard lost.isEmpty else {
            throw ReadingError.invalid("请恢复草稿中已通过校验的出处：" + lost.prefix(8).joined(separator: "、") + "。")
        }
        return revised
    }

    /// Only expand written identities. No range expansion, prefix guessing or
    /// book lookup; citations() still checks every resulting ID against the
    /// excerpts actually supplied to this final request.
    static func separatedCitationMarks(_ content: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\[(unit|doc|message):([^\\]\\r\\n]+)\\]"),
              let identity = try? NSRegularExpression(pattern: "^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$") else { return content }
        let original = content as NSString
        var result = content
        let separators = CharacterSet(charactersIn: "、,，;；")
        for match in regex.matches(in: content, range: NSRange(location: 0, length: original.length)).reversed() {
            let kind = original.substring(with: match.range(at: 1)), body = original.substring(with: match.range(at: 2))
            let parts = body.components(separatedBy: separators)
            guard (2...16).contains(parts.count) else { continue }
            let ids = parts.map { part -> String in
                let value = part.trimmingCharacters(in: .whitespaces)
                return value.hasPrefix(kind + ":") ? String(value.dropFirst(kind.count + 1)) : value
            }
            guard ids.allSatisfy({ identity.firstMatch(in: $0, range: NSRange($0.startIndex..<$0.endIndex, in: $0)) != nil }),
                  let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: ids.map { "[\(kind):\($0)]" }.joined())
        }
        return result
    }

    static func unreadCitedUnits(_ content: String, session: ReadingQuerySession) -> [String] {
        var seen = Set(session.sourceExcerpts.filter { !$0.1.isEmpty }.map { $0.0 })
        return Array(MarkdownReferenceLinks.unitCitationSpans(content).map(\.id).filter {
            session.snapshot.sourceSlice(id: $0) != nil && seen.insert($0).inserted
        }.prefix(8))
    }

    /// Give a format-repair request the missing identities, not another vague
    /// rejection. This reveals no new book data and grants no extra evidence.
    static func citationRepairGuide(_ content: String, session: ReadingQuerySession) throws -> String {
        let rows = ["unit": session.sourceExcerpts, "doc": session.documentExcerpts, "message": session.conversationExcerpts]
        let supplied = rows.mapValues { Array(Set($0.filter { !$0.1.isEmpty }.map { $0.0 })).sorted() }
        let regex = try NSRegularExpression(pattern: "\\[(unit|doc|message):([^\\]\\r\\n]+)\\]")
        let original = content as NSString
        var invalid: [[String: String]] = []
        for mark in regex.matches(in: content, range: NSRange(location: 0, length: original.length)) {
            let kind = original.substring(with: mark.range(at: 1)), id = original.substring(with: mark.range(at: 2))
            if !(supplied[kind]?.contains(id) ?? false), invalid.count < 12 {
                invalid.append(["kind": kind, "id": String(id.prefix(200)), "reason": "不在下方这次实际提供的片段中；请移除依赖它的结论或改用下方确有依据的片段，不猜编号。"])
            }
        }
        var result: [String: Any] = [
            "invalidCitationMarks": invalid, "suppliedCitationIDs": supplied.mapValues { Array($0.prefix(64)) },
            "suppliedIDsTruncated": supplied.mapValues { $0.count > 64 },
            "format": "每个出处独立写[unit:原样ID]、[doc:原样ID]或[message:原样ID]。直接复制片段中的 answerQuote 整个标记即可插入原句和出处。"
        ]
        let quoteIssues = session.checkQuotedCitations(content, guide: true).issues
        if !quoteIssues.isEmpty { result["quoteIssues"] = quoteIssues.map(\.feedback) }
        let expired = Array(MarkdownReferenceLinks.answerQuoteSpans(content).lazy
            .filter { session.admittedAnswerQuote($0.id) == nil }.prefix(8).map { String($0.id.prefix(128)) })
        if !expired.isEmpty {
            result["unavailableQuoteIDs"] = expired
            let issued = session.answerQuoteReferences.keys.sorted().filter {
                session.admittedAnswerQuote($0) != nil
            }.prefix(12).map { "[quote:\($0)]" }
            result["issuedQuoteMarkers"] = issued
            result["replaceUnavailableQuote"] = issued.isEmpty
                ? "没有可用的原句快捷编号。删除错误标记，从保留正文逐字摘录一小句，闭引号后紧接实际正文标题中的[unit:原样ID]，再写译文或释义。"
                : "用实际给出的原句标记，或逐字摘录保留正文并紧接[unit:原样ID]。正文单元号的unit:前缀保持原样。"
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self)
    }
}
