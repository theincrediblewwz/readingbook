import Foundation

extension ReadingQuerySession {
    /// The global directory avoids querying every endpoint separately. Names
    /// come only from the already scoped project; excerpts stay opt-in.
    func relationDiscovery(_ value: TemporalRelationSnapshot, includeEvidence: Bool, names: [String: String]) throws -> [String: Any] {
        if includeEvidence {
            var row = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
            if var relation = row["relation"] as? [String: Any], !value.relation.evidence.isEmpty {
                relation["evidence"] = try value.relation.evidence.map(relationQuote)
                row["relation"] = relation
            }
            return row
        }
        var compact = value
        let evidence = compact.relation.evidence
        compact.relation.evidence = []
        if var metadata = compact.metadata { metadata.explanation = ""; compact.metadata = metadata }
        var row = try JSONSerialization.jsonObject(with: JSONEncoder().encode(compact)) as? [String: Any] ?? [:]
        var relation = row["relation"] as? [String: Any] ?? [:]
        relation.removeValue(forKey: "evidence"); relation["evidenceOmitted"] = true
        relation["evidenceCount"] = evidence.count
        relation["sourceUnitIDs"] = Array(Set(evidence.map(\.unitID))).sorted()
        relation["fromName"] = names[value.relation.fromID]; relation["toName"] = names[value.relation.toID]
        row["relation"] = relation
        if value.metadata?.explanation.isEmpty == false { row["metadataExplanationOmitted"] = true }
        if let spatial = value.metadata?.spatial {
            row["actorNames"] = spatial.actorIDs.compactMap { names[$0] }
            row["eventName"] = spatial.eventID.flatMap { names[$0] }
        }
        return row
    }

    func relationDetails(_ value: TemporalRelationSnapshot, names: [String: String], anchors: [SourceAnchor],
                         includeEvidence: Bool, includeTimeDetails: Bool) throws -> [String: Any] {
        var projected = value
        // Narrative bounds already describe how this relation was ordered.
        // Their saved editorial explanation is not a date or a source excerpt.
        if projected.metadata?.validity.precision == .narrative { projected.metadata?.validity.explanation = nil }
        // The source axis can derive an order from evidence even for a dated
        // relation. Keep that projection off the exact saved-time receipt.
        projected.sourceExtent = nil
        var row = try relationDiscovery(projected, includeEvidence: includeEvidence, names: names)
        if var relation = row["relation"] as? [String: Any] {
            relation["fromName"] = names[value.relation.fromID]
            relation["toName"] = names[value.relation.toID]
            row["relation"] = relation
            let evidence = relation["evidence"] as? [[String: String]] ?? []
            if includeEvidence, !evidence.contains(where: { $0["answerQuote"] != nil }),
               let quote = try shortRelationQuote(value, names: names) {
                row["answerQuotes"] = [quote]
            }
        }
        row["timeSummary"] = value.metadata.map { TemporalDatePresentation.summary($0.validity) }
            ?? "这条关系没有单独记录日期，也没有单独标注叙事顺序。原文出处只定位这段文字。"
        if !includeTimeDetails, var metadata = row["metadata"] as? [String: Any] {
            metadata.removeValue(forKey: "validity")
            row["metadata"] = metadata
            if let validity = value.metadata?.validity, validity.isInferredDate {
                row["timeExplanation"] = TemporalDatePresentation.readerExplanation(validity)
            }
        }
        if includeEvidence, value.metadata == nil, let context = relationSourceContext(value.relation.evidence) {
            row["sourceContext"] = context
        }
        if includeEvidence, let metadata = value.metadata {
            let ids = Set(metadata.sourceAnchorIDs)
            let timeProof = anchors.filter { ids.contains($0.id) }.map { Evidence(unitID: $0.unitID, quote: $0.quote) }.filter(snapshot.admits)
            let known = Set(value.relation.evidence)
            let additional = timeProof.filter { !known.contains($0) }
            if !timeProof.isEmpty { row["timeSourceUnitIDs"] = Set(timeProof.map(\.unitID)).sorted() }
            if !additional.isEmpty { row["timeEvidence"] = try additional.map(relationQuote) }
        }
        return row
    }

    private func relationSourceContext(_ evidence: [Evidence]) -> [String: String]? {
        guard evidence.count == 1, let proof = evidence.first, (1...180).contains(proof.quote.count),
              let source = snapshot.sourceSlice(id: proof.unitID),
              let match = NativeQuoteRangeMatcher.range(of: proof.quote, in: source.text as NSString),
              let range = Range(match, in: source.text) else { return nil }
        // One short proof often ends inside a paragraph. Give only its bounded
        // neighborhood from the same admitted slice, without extending scope.
        let start = source.text.index(range.lowerBound, offsetBy: -96, limitedBy: source.text.startIndex) ?? source.text.startIndex
        let end = source.text.index(range.upperBound, offsetBy: 720, limitedBy: source.text.endIndex) ?? source.text.endIndex
        let literal = source.text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        guard literal.count >= proof.quote.count + 48,
              !sourceExcerpts.contains(where: { $0.0 == proof.unitID && SourceTextLiteral.contains(literal, in: $0.1) }) else { return nil }
        return sourceQuote(.init(unitID: proof.unitID, quote: literal))
    }

    private func shortRelationQuote(_ value: TemporalRelationSnapshot, names: [String: String]) throws -> [String: String]? {
        let relation = value.relation
        let ids = [relation.fromID, relation.toID] + (value.metadata?.spatial?.actorIDs ?? [])
        let terms = Set((ids.compactMap { names[$0] } + [relation.label]).filter { $0.count >= 2 })
        guard let project, !terms.isEmpty else { return nil }
        var best: [String: String]?, bestScore = 0
        // Extract only from saved evidence admitted by the frozen reading scope.
        // Keep the original bytes, including PDF line wraps, in the link.
        for evidence in relation.evidence.prefix(4) where evidence.quote.count > 180 && snapshot.admits(evidence) {
            try Task.checkCancellation()
            guard let unit = project.units.first(where: { $0.id == evidence.unitID }) else { continue }
            let passage = String(evidence.quote.prefix(12_000))
            let source = passage as NSString
            let ranges = ReadingSentenceAnchors.ranges(in: passage, maximumUTF16Length: 360, chapterTitle: unit.chapter,
                syntax: ReadingSentenceAnchors.syntax(for: unit, in: project))
            for range in ranges {
                let literal = source.substring(with: range)
                guard (6...180).contains(literal.count),
                      let end = literal.reversed().drop(while: { "”’\"'」』）》】)]".contains($0) }).first,
                      "。！？.!?；;".contains(end) else { continue }
                let visible = ReadingReviewQuote.display(literal)
                let score = terms.count(where: { visible.localizedCaseInsensitiveContains($0) })
                guard score > bestScore else { continue }
                let proof = Evidence(unitID: evidence.unitID, quote: literal)
                let item = try relationQuote(proof)
                guard item["answerQuote"] != nil else { continue }
                best = item
                bestScore = score
            }
        }
        return best
    }

    private func sourceQuote(_ proof: Evidence) -> [String: String] {
        var item = ["unitID": proof.unitID, "quote": proof.quote, "citation": "[unit:\(proof.unitID)]"]
        if let unit = project?.units.first(where: { $0.id == proof.unitID }) {
            item["locator"] = ReadingEvidenceDestination.quotation(proof).locators(in: unit).full
        }
        return item
    }

    private func relationQuote(_ proof: Evidence) throws -> [String: String] {
        guard snapshot.admits(proof) else { return ["unitID": proof.unitID, "quote": proof.quote] }
        var item = sourceQuote(proof)
        item["answerQuote"] = try answerQuoteMarker(for: proof)
        return item
    }

    func eventDateAnswerQuote(_ record: TemporalEventSnapshot, anchors: [String: SourceAnchor]) throws -> [String: String]? {
        guard record.extent.hasCalendarDate || record.extent.precision == .monthDay,
              let metadata = record.metadata else { return nil }
        for id in metadata.dateSourceAnchorIDs.prefix(8) {
            guard let anchor = anchors[id], let source = snapshot.sourceSlice(id: anchor.unitID),
                  let excerpt = ReadingEvidenceExcerpt.date(.quotation(.init(unitID: anchor.unitID, quote: anchor.quote)),
                    near: record.extent.sourceText, in: source.text) else { continue }
            let item = try relationQuote(excerpt)
            if item["answerQuote"] != nil { return item }
        }
        return nil
    }

    /// Discovery retains the canonical version, links and temporal semantics.
    /// Full evidence stays available explicitly; omitted text never grants a
    /// citation and is never removed from the shared project or its version.
    func eventDiscovery(_ value: TemporalEventSnapshot, includeEvidence: Bool, includeTimeDetails: Bool) throws -> [String: Any] {
        let timeSummary = TemporalDatePresentation.summary(value.extent)
        if includeEvidence {
            var row = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
            row["timeSummary"] = timeSummary
            return includeTimeDetails ? row : eventReaderTime(row, value: value)
        }
        var compact = value
        let evidence = compact.object.evidence
        let fullSummary = compact.object.summary
        compact.object.evidence = []
        compact.object.summary = String(fullSummary.prefix(400))
        var row = try JSONSerialization.jsonObject(with: JSONEncoder().encode(compact)) as? [String: Any] ?? [:]
        var object = row["object"] as? [String: Any] ?? [:]
        object.removeValue(forKey: "evidence")
        object["evidenceOmitted"] = true
        object["evidenceCount"] = evidence.count
        object["sourceUnitIDs"] = Array(Set(evidence.map(\.unitID))).sorted()
        if compact.object.summary != fullSummary { object["summaryTruncated"] = true }
        row["object"] = object
        row["timeSummary"] = timeSummary
        if var metadata = row["metadata"] as? [String: Any],
           let explanation = metadata["explanation"] as? String, !explanation.isEmpty {
            metadata.removeValue(forKey: "explanation")
            row["metadataExplanationOmitted"] = true
            row["metadata"] = metadata
        }
        if !includeTimeDetails { return eventReaderTime(row, value: value) }
        // A stage used to repeat one identical extent four times. Keep one
        // complete value (including calendar/assertion/explanation) and name
        // the exact aliases; different factual/source extents stay separate.
        var sameAs = [String: String]()
        func identical(_ lhs: Any?, _ rhs: Any?) -> Bool {
            guard let lhs = lhs as? NSDictionary, let rhs = rhs as? NSDictionary else { return false }
            return lhs.isEqual(rhs)
        }
        if identical(object["temporalExtent"], row["extent"]) {
            object.removeValue(forKey: "temporalExtent"); sameAs["object.temporalExtent"] = "extent"
        }
        if identical(row["sourceExtent"], row["extent"]) {
            row.removeValue(forKey: "sourceExtent"); sameAs["sourceExtent"] = "extent"
        }
        if var metadata = row["metadata"] as? [String: Any] {
            if identical(metadata["extent"], row["extent"]) {
                metadata.removeValue(forKey: "extent"); sameAs["metadata.extent"] = "extent"
            }
            row["metadata"] = metadata
        }
        if !sameAs.isEmpty { row["sameAs"] = sameAs }
        row["object"] = object
        return row
    }

    private func eventReaderTime(_ row: [String: Any], value: TemporalEventSnapshot) -> [String: Any] {
        var result = row
        result.removeValue(forKey: "extent")
        result.removeValue(forKey: "sourceExtent")
        if var object = result["object"] as? [String: Any] {
            object.removeValue(forKey: "temporalExtent")
            result["object"] = object
        }
        if var metadata = result["metadata"] as? [String: Any] {
            for key in ["extent", "inferredDate", "recordedDay"] { metadata.removeValue(forKey: key) }
            result["metadata"] = metadata
        }
        if let anchors = value.metadata?.dateSourceAnchorIDs, !anchors.isEmpty { result["dateSourceAnchorIDs"] = anchors }
        if value.extent.isInferredDate || value.extent.precision == .monthDay && value.extent.recordedRole == .occurrence {
            result["timeExplanation"] = TemporalDatePresentation.readerExplanation(value.extent).map { String($0.prefix(720)) }
        } else if value.extent.precision == .monthDay, value.metadata?.assertion != .explicit,
                  let reason = value.metadata?.explanation.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            result["timeExplanation"] = String(reason.prefix(720))
        }
        for (key, extents) in [("participations", value.participations.map(\.extent)), ("presences", value.presences.map { Optional($0.extent) })] {
            guard let records = result[key] as? [[String: Any]], records.count == extents.count else { continue }
            result[key] = zip(records, extents).map { record, extent -> [String: Any] in
                var item = record
                item.removeValue(forKey: "extent")
                item["timeSummary"] = extent.map(TemporalDatePresentation.summary)
                return item
            }
        }
        return result
    }
}
