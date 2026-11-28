import Foundation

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
        let cited = Set(check.issues.flatMap { $0.citedIDs + $0.matchingIDs } + issued.map(\.unitID))
        // Keep exact passages already accepted, even when they were deep
        // inside a previously read fragment. This pack repairs citations.
        return try finalEvidence(maximumBytes: maximumBytes, includeHostReceipts: false, includeReadObjects: false,
            preferredSourceIDs: cited, preferredQuotes: Array((issued + verified).prefix(24)))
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
            result["issuedQuoteMarkers"] = session.answerQuoteReferences.keys.sorted().filter {
                session.admittedAnswerQuote($0) != nil
            }.prefix(12).map { "[quote:\($0)]" }
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self)
    }
}
