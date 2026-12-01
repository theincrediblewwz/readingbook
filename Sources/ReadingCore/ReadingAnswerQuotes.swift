import Foundation

struct ReadingAnswerQuote: Codable, Equatable, Sendable {
    let unitID: String
    let quote: String
    let locator: String?
    let anchor: SourceAnchor?
    let reviewedScan: ReviewedScanQuotation?

    init(_ evidence: Evidence, locator: String? = nil, anchor: SourceAnchor? = nil, reviewedScan: ReviewedScanQuotation? = nil) {
        self.unitID = evidence.unitID
        self.quote = evidence.quote
        self.locator = locator
        self.anchor = anchor
        self.reviewedScan = reviewedScan
    }

    var evidence: Evidence { .init(unitID: unitID, quote: quote) }
}

extension ChatMessage {
    var modelReadableContent: String {
        guard role == "assistant" else { return content }
        let body = pendingWorkbench.map { $0.removingAttachedFooter(from: self) } ?? content
        let withoutRelations = MarkdownReferenceLinks.withoutNavigationLinks(body, kind: "relation")
        return MarkdownReferenceLinks.modelQuoteLinkText(MarkdownReferenceLinks.withoutNavigationLinks(withoutRelations, kind: "route"))
    }
}

extension ReadingQuerySession {
    func canLinkAnswerQuote(_ evidence: Evidence) -> Bool {
        guard evidence.quote.utf8.count <= ReadingExperienceRuntime.maximumAnchorQuoteBytes, snapshot.admits(evidence),
              let unit = project?.units.first(where: { $0.id == evidence.unitID }),
              NativeQuoteRangeMatcher.range(of: evidence.quote, in: unit.text as NSString) != nil else { return false }
        return true
    }

    func answerQuoteMarker(for evidence: Evidence, maximumLength: Int = 180) throws -> String? {
        guard evidence.quote.count <= maximumLength, canLinkAnswerQuote(evidence) else { return nil }
        return "[quote:\(try sourceReferenceID(unitID: evidence.unitID, text: evidence.quote))]"
    }

    /// The card passage has already resolved its stored anchor within the
    /// frozen scope. Identical text at two positions needs two reference IDs.
    func workbenchQuoteOffer(for source: ReadingEvidenceDestination, locator: String) throws -> (id: String, quote: ReadingAnswerQuote)? {
        let evidence = source.evidence
        guard evidence.quote.count <= 180 else { return nil }
        if canLinkAnswerQuote(evidence) {
            let id = try sourceReferenceID(unitID: evidence.unitID, text: evidence.quote)
            return (id, .init(evidence, locator: locator))
        }
        guard case .anchor(let anchor) = source, anchor.utf16Location != nil, anchor.utf16Length != nil else { return nil }
        return (anchor.id, .init(evidence, locator: locator, anchor: anchor))
    }

    mutating func retainAnswerQuote(_ evidence: Evidence, reviewedScan: ReviewedScanQuotation? = nil) throws {
        let reference = try sourceReferenceID(unitID: evidence.unitID, text: evidence.quote)
        if answerQuoteReferences[reference] == nil || reviewedScan != nil {
            answerQuoteReferences[reference] = .init(evidence, reviewedScan: reviewedScan)
        }
    }

    func admittedAnswerQuote(_ id: String) -> Evidence? {
        guard let reference = answerQuoteReferences[id],
              sourceExcerpts.contains(where: { $0.0 == reference.unitID && SourceTextLiteral.contains(reference.quote, in: $0.1) }) else { return nil }
        return reference.evidence
    }

    mutating func verifiedQuoteMarkers(in draft: String) throws -> [String] {
        let text = ReadingAnswerEngine.normalizedCitationDelimiters(draft)
        let accepted = checkQuotedCitations(text).verified
        let candidates = accepted.keys.sorted().flatMap { id in
            (accepted[id] ?? []).map { Evidence(unitID: id, quote: $0) }
        }
        var seen = Set<String>(), markers: [String] = []
        for mark in MarkdownReferenceLinks.answerQuoteSpans(text) where admittedAnswerQuote(mark.id) != nil && seen.insert(mark.id).inserted {
            markers.append("[quote:\(mark.id)]")
            if markers.count == 3 { return markers }
        }
        for item in candidates {
            guard item.quote.count <= 240, canLinkAnswerQuote(item) else { continue }
            let id = try sourceReferenceID(unitID: item.unitID, text: item.quote)
            guard seen.insert(id).inserted else { continue }
            if answerQuoteReferences[id] == nil { answerQuoteReferences[id] = .init(item) }
            markers.append("[quote:\(id)]")
            if markers.count == 3 { break }
        }
        return markers
    }

    func renderAnswerQuotes(_ draft: String) -> String {
        let text = ReadingQuotedCitation.readerText(draft, excerpts: sourceExcerpts, allowsPDFWordWrap: snapshot.sourceIsPDF)
        func removeRepeatedHeadings(_ answer: String) -> String {
            guard snapshot.sourceIsPDF else { return answer }
            return PDFCitationPages.removeRepeatedHeadings(answer, bookID: snapshot.bookID,
                pageForUnit: { snapshot.sourceSlice(id: $0)?.page },
                labelForUnit: { snapshot.sourceSlice(id: $0)?.pdfPageLabel })
        }
        func escaped(_ value: String) -> String {
            value.map { "\\\u{60}*_{}[]()#+-.!<>|$".contains($0) ? "\\" + String($0) : String($0) }.joined()
        }
        func sourceLink(_ reference: ReadingAnswerQuote) -> (markdown: String, locatorForms: [String])? {
            let evidence = reference.evidence
            guard let unit = snapshot.sourceSlice(id: evidence.unitID) else { return nil }
            guard let url = reference.reviewedScan?.sourceLink ?? MarkdownReferenceLinks.sourceQuotationURL(
                bookID: snapshot.bookID, unitID: evidence.unitID, quote: evidence.quote, anchor: reference.anchor) else { return nil }
            let destination = MarkdownReferenceLinks.markdownDestination(url)
            let plainLocator = reference.locator ?? project?.units.first(where: { $0.id == evidence.unitID })
                .map { unit in
                    let label = ReadingEvidenceDestination.quotation(evidence).locators(in: unit)
                    return unit.page == nil ? label.compact : label.full
                } ?? unit.locator
            let locator = unit.page.flatMap { page in
                unit.pdfPageLabel.map { PDFCitationPages.updating(plainLocator, page: page, with: $0) }
            } ?? plainLocator
            let forms = locator == plainLocator ? [plainLocator] : [locator, plainLocator, "PDF " + plainLocator]
            let shownLocator: String
            let cropAction: String
            if let crop = reference.reviewedScan?.savedCropLink {
                shownLocator = locator + PDFQuoteReview.partialLabel
                cropAction = " · [查看已复核片段](\(crop.absoluteString))"
            } else {
                shownLocator = locator + (reference.reviewedScan == nil ? "" : PDFQuoteReview.reviewedLabel)
                cropAction = ""
            }
            return ("[" + escaped(shownLocator) + "](" + destination + ")" + cropAction, forms)
        }
        func finish(_ rendered: String) -> String {
            removeRepeatedHeadings(applyingSavedScanSpellings(to: rendered) { sourceLink($0)?.markdown })
        }
        let quoteMarks = MarkdownReferenceLinks.answerQuoteSpans(text)
        let unitMarks = MarkdownReferenceLinks.unitCitationSpans(text)
        let bytes = Array(text.utf8)
        let lineStarts = [0] + bytes.indices.filter { bytes[$0] == 10 }.map { $0 + 1 }
        let quotedBlocks = quoteMarks.isEmpty ? [] : ReadingQuotedCitation.displayedBlocks(in: text, lineStarts: lineStarts)
        let citationEnds = (quoteMarks.map(\.range.upperBound) + unitMarks.map(\.range.upperBound)).sorted()
        let verbatim = checkQuotedCitations(text)
        func displayKey(_ evidence: Evidence) -> Evidence {
            // Keep the canonical text for the anchor. Layout differences and
            // final punctuation only affect whether the same passage is shown twice.
            .init(unitID: evidence.unitID, quote: ReadingQuotedCitation.displayIdentity(evidence.quote, allowsPDFWordWrap: snapshot.sourceIsPDF))
        }
        var explicitQuotes: [Evidence: Int] = [:]
        for (range, alternatives) in verbatim.linkTargets where alternatives.count == 1 {
            for evidence in alternatives.first ?? [] where canLinkAnswerQuote(evidence) {
                let key = displayKey(evidence)
                explicitQuotes[key] = min(range.lowerBound, explicitQuotes[key] ?? Int.max)
            }
        }
        var displayed = Set<Evidence>()
        var redundantUnits = Set<Range<Int>>()
        var earliestDisplay = explicitQuotes
        var citationIndex = 0, blockIndex = 0
        var replacements: [(range: Range<Int>, text: String)] = quoteMarks.compactMap { mark in
            guard let evidence = admittedAnswerQuote(mark.id), let reference = answerQuoteReferences[mark.id],
                  let link = sourceLink(reference) else { return nil }
            let end = mark.range.lowerBound
            let recent = bytes[max(0, end - 1_024)..<end]
            let line = recent.lastIndex(where: { $0 == 10 || $0 == 13 }).map { recent[($0 + 1)...] } ?? recent
            while citationIndex < citationEnds.count, citationEnds[citationIndex] <= end { citationIndex += 1 }
            while blockIndex < quotedBlocks.count, quotedBlocks[blockIndex].end <= line.startIndex { blockIndex += 1 }
            let precedingCitation = citationIndex == 0 ? 0 : citationEnds[citationIndex - 1]
            let repeatedBlock = blockIndex > 0 && quotedBlocks[..<blockIndex].reversed().prefix(while: {
                $0.end > precedingCitation && end - $0.end <= 1400
            }).contains {
                ReadingQuotedCitation.blockDisplaysQuote($0.text, displaying: evidence.quote, allowsPDFWordWrap: snapshot.sourceIsPDF)
            }
            let lineStart = max(line.startIndex, precedingCitation)
            let repeatsLiteral = repeatedBlock || ReadingQuotedCitation.displaysQuote(String(decoding: bytes[lineStart..<end], as: UTF8.self),
                displaying: evidence.quote, allowsPDFWordWrap: snapshot.sourceIsPDF)
            let key = displayKey(evidence)
            let shown = !displayed.insert(key).inserted || explicitQuotes[key].map { $0 < end } == true
            earliestDisplay[key] = min(end, earliestDisplay[key] ?? Int.max)
            let quotation = shown || repeatsLiteral ? (line.isEmpty || [9, 32].contains(line.last ?? 0) ? "" : " ")
                : "「" + escaped(reference.reviewedScan?.text ?? ReadingReviewQuote.display(evidence.quote)) + "」 "
            var range = mark.range
            if let next = unitMarks.first(where: { $0.range.lowerBound >= range.upperBound }),
               next.id == evidence.unitID,
               let locator = ReadingQuotedCitation.accompanyingLocator(after: range.upperBound, unit: next.range, bytes: bytes) {
                redundantUnits.insert(next.range)
                range = range.lowerBound..<locator.upperBound
            }
            let tail = bytes[range.upperBound..<min(bytes.count, range.upperBound + 1024)].prefix { $0 != 10 && $0 != 13 }
            // An immediately repeated literal may follow the marker as well.
            // If the line extends into another citation, leave it separate.
            if tail.endIndex == bytes.endIndex || bytes[tail.endIndex] == 10 || bytes[tail.endIndex] == 13 {
                let count = ReadingQuotedCitation.appendedQuoteBytes(in: String(decoding: tail, as: UTF8.self),
                    displaying: evidence.quote, allowsPDFWordWrap: snapshot.sourceIsPDF)
                range = range.lowerBound..<(range.upperBound + count)
            }
            let finish = ReadingQuotedCitation.repeatedLocatorEnd(after: range.upperBound, matching: link.locatorForms, bytes: bytes)
            return (range.lowerBound..<finish, quotation + link.markdown)
        }
        for group in verbatim.paragraphCitations {
            for (offset, evidence) in group.links {
                let links = evidence.compactMap { sourceLink(.init($0))?.markdown }
                if !links.isEmpty { replacements.append((offset..<offset, " " + links.joined(separator: " · "))) }
            }
            if let footer = group.movedFooter { replacements.append((footer, "")) }
        }
        for (range, alternatives) in verbatim.linkTargets where !redundantUnits.contains(range)
            && !verbatim.paragraphCitations.contains(where: { $0.movedFooter?.overlaps(range) == true }) {
            guard alternatives.count == 1, let evidence = alternatives.first else { continue }
            let parts = evidence.filter(canLinkAnswerQuote)
            let links = parts.compactMap { sourceLink(.init($0)) }
            guard let link = links.first else { continue }
            if evidence.count > 1 {
                replacements.append((range, links.map(\.markdown).joined(separator: " · ")))
                continue
            }
            guard let evidence = parts.first else { continue }
            let key = displayKey(evidence)
            let repeated = earliestDisplay[key].map { $0 < range.lowerBound } == true
            let finish = ReadingQuotedCitation.repeatedLocatorEnd(after: range.upperBound, matching: link.locatorForms, bytes: bytes)
            let tail = bytes[finish...].prefix(while: { $0 != 10 && $0 != 13 })
            if repeated, tail.allSatisfy({ $0 == 32 || $0 == 9 }) {
                let previous = bytes[max(0, range.lowerBound - 1024)..<range.lowerBound]
                let line = previous.lastIndex(where: { $0 == 10 || $0 == 13 }).map { previous[($0 + 1)...] } ?? previous
                if (line.startIndex == 0 || bytes[line.startIndex - 1] == 10 || bytes[line.startIndex - 1] == 13),
                   ReadingQuotedCitation.isStandaloneQuote(String(decoding: line, as: UTF8.self), displaying: evidence.quote,
                                                            allowsPDFWordWrap: snapshot.sourceIsPDF) {
                    replacements.append((line.startIndex..<finish, link.markdown))
                    continue
                }
            }
            replacements.append((range.lowerBound..<finish, link.markdown))
        }
        guard !replacements.isEmpty else { return finish(text) }
        var result = [UInt8](), start = 0
        for replacement in replacements.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) where replacement.range.lowerBound >= start {
            result.append(contentsOf: bytes[start..<replacement.range.lowerBound])
            result.append(contentsOf: replacement.text.utf8)
            start = replacement.range.upperBound
        }
        result.append(contentsOf: bytes[start...])
        return finish(String(decoding: result, as: UTF8.self))
    }

    private func applyingSavedScanSpellings(to text: String, sourceLink: (ReadingAnswerQuote) -> String?) -> String {
        guard snapshot.sourceIsPDF, let book = project, book.pdfQuoteReviews?.isEmpty == false else { return text }
        let bytes = Array(text.utf8)
        let links = MarkdownReferenceLinks.unitLinks(text, bookID: snapshot.bookID)
        var result = [UInt8](), cursor = 0, previousEnd = 0
        for link in links {
            var lower = max(previousEnd, link.range.lowerBound - 2_048)
            while lower < link.range.lowerBound, bytes[lower] & 0xc0 == 0x80 { lower += 1 }
            defer { previousEnd = link.range.upperBound }
            let label = String(decoding: bytes[link.label], as: UTF8.self)
            guard !label.contains(PDFQuoteReview.reviewedLabel), !label.contains(PDFQuoteReview.partialLabel),
                  let quote = link.quote, (6...320).contains(quote.count) else { continue }
            let evidence = Evidence(unitID: link.unitID, quote: quote)
            guard canLinkAnswerQuote(evidence),
                  sourceExcerpts.contains(where: { $0.0 == evidence.unitID && SourceTextLiteral.contains(quote, in: $0.1) }),
                  let (_, review) = PDFQuoteReview.matchingQuotation(quote, in: book, verified: evidence, readFragments: { _ in [quote] }),
                  let (word, replacement) = ReadingQuotedCitation.copiedSpelling(
                    in: String(decoding: bytes[lower..<link.range.lowerBound], as: UTF8.self), quote: quote, reviewed: review.text),
                  let renderedLink = sourceLink(.init(evidence, reviewedScan: review)) else { continue }
            let change = (lower + word.lowerBound)..<(lower + word.upperBound)
            result.append(contentsOf: bytes[cursor..<change.lowerBound])
            result.append(contentsOf: replacement.utf8)
            result.append(contentsOf: bytes[change.upperBound..<link.range.lowerBound])
            result.append(contentsOf: renderedLink.utf8)
            cursor = link.range.upperBound
        }
        guard cursor > 0 else { return text }
        result.append(contentsOf: bytes[cursor...])
        return String(decoding: result, as: UTF8.self)
    }
}
