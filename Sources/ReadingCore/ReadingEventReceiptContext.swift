import Foundation

extension ReadingQuerySession {
    /// A small explanation of admitted saved facts next to the actual renderer
    /// receipt. Optional quotations reuse admitted event and date evidence.
    /// Temporal variants keep their own record IDs.
    func eventReceiptContext(_ plan: ReadingEventPresentationPlan, maximumBytes: Int, includePassages: Bool = false) throws -> [String: Any]? {
        guard let scoped = scopedKnowledgeProject() else { return nil }
        let boundary = KnowledgeReadBoundary(allowedUnitIDs: Set(snapshot.unitIDs))
        guard let event = try TemporalKnowledgeRuntime.events(in: scoped, boundary: boundary)
            .first(where: { $0.object.id == plan.eventID && $0.object.version == plan.version }) else { return nil }
        guard let window = TemporalAxis(plan.window.axis).window(from: plan.window.from, to: plan.window.to) else { return nil }
        let included = Set(try TemporalKnowledgeRuntime.relations(in: scoped, within: window, boundary: boundary)
            .compactMap { $0.metadata?.id })
        let actions = try TemporalKnowledgeRuntime.relations(in: scoped, boundary: boundary)
            .filter { $0.metadata?.spatial?.eventID == plan.eventID }
        let names = Dictionary(scoped.entities.filter { !isIdentityStub($0.id) }.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let matchingGroups = Set((workspace?.timeWindows ?? []).filter {
            $0.axis == plan.window.axis && $0.from == plan.window.from && $0.to == plan.window.to
        }.map(\.groupID))
        let mapParts = workspace?.rendererID.flatMap { id in scoped.views.first(where: { $0.id == id })?.composition?.parts }
        let maps = (workspace?.mapViewports ?? []).filter { viewport in
            guard let mapParts else { return true }
            return mapParts.contains { $0.id == viewport.partID && matchingGroups.contains($0.timeGroup) }
        }
        let projected = Set(maps.flatMap(\.projectedRouteIDs)), visible = Set(maps.flatMap(\.visibleRouteIDs))
        let observed = workspace?.observationStatus?.permitsVisibility == true && !matchingGroups.isEmpty
        let locations = Dictionary(snapshot.sources.map { ($0.unitID, $0.locator) }, uniquingKeysWith: { first, _ in first })
        let pages = Dictionary(scoped.units.compactMap { unit in unit.page.map { (unit.id, $0) } }, uniquingKeysWith: { first, _ in first })
        func location(_ id: String) -> [String: Any] {
            var row: [String: Any] = ["unitID": id, "locator": locations[id] ?? id]
            if let page = pages[id] { row["page"] = page }
            return row
        }
        let sources = plan.sourceUnitIDs.prefix(8).map(location)
        let sourceIDs = Set(plan.sourceUnitIDs)
        let firstOrder = scoped.units.filter { sourceIDs.contains($0.id) }.map(\.order).min()
        let preceding = firstOrder.flatMap { order -> [[String: Any]]? in
            guard order > 0 else { return nil }
            return scoped.units.filter { $0.order >= max(0, order - 2) && $0.order < order && locations[$0.id] != nil }
                .sorted { $0.order > $1.order }.prefix(2).map { location($0.id) }
        } ?? []
        var rows = [[String: Any]](), inWindow = 0, outside = 0, visibleRelations = Set<String>()
        for action in actions {
            try Task.checkCancellation()
            guard let metadata = action.metadata, let spatial = metadata.spatial else { continue }
            let matches = included.contains(metadata.id)
            let extent = TemporalAxis(plan.window.axis).isNarrative ? action.sourceExtent ?? metadata.validity : metadata.validity
            let excludedByTime = !matches && TemporalKnowledgeRuntime.match(extent, within: window) == .outside
            if matches { inWindow += 1 }
            if excludedByTime { outside += 1 }
            let lineVisible = matches && observed && projected.contains(action.relation.id) && visible.contains(action.relation.id)
            if lineVisible { visibleRelations.insert(action.relation.id) }
            var row: [String: Any] = ["relationID": action.relation.id, "recordID": metadata.id,
                "label": String(action.relation.label.prefix(160)), "kind": String(spatial.kind.prefix(80)),
                "from": ["id": action.relation.fromID, "name": String((names[action.relation.fromID] ?? "").prefix(100))],
                "to": ["id": action.relation.toID, "name": String((names[action.relation.toID] ?? "").prefix(100))],
                "actors": spatial.actorIDs.prefix(8).compactMap { id -> [String: String]? in
                    names[id].map { ["id": id, "name": String($0.prefix(100))] }
                },
                "windowMatch": matches ? "included" : excludedByTime ? "outside_window" : "not_admitted_in_window",
                "relationLineVisible": lineVisible, "timeSummary": TemporalDatePresentation.summary(extent),
                "assertion": metadata.assertion.rawValue]
            if let progress = spatial.progress { row["progress"] = progress.rawValue }
            if action.relation.label.count > 160 { row["labelTruncated"] = true }
            if spatial.actorIDs.count > 8 { row["actorsPartial"] = true }
            rows.append(row)
        }
        rows.sort {
            let first = $0["relationLineVisible"] as? Bool == true ? 0 : $0["windowMatch"] as? String == "included" ? 1 : 2
            let second = $1["relationLineVisible"] as? Bool == true ? 0 : $1["windowMatch"] as? String == "included" ? 1 : 2
            return (first, $0["recordID"] as? String ?? "") < (second, $1["recordID"] as? String ?? "")
        }
        var kept = Array(rows.prefix(8))
        func envelope() -> [String: Any] {
            var result: [String: Any] = ["basis": "saved_analysis_and_actual_view", "bodyProvided": false,
             "event": ["id": plan.eventID, "name": String(event.object.name.prefix(200)),
                       "timeSummary": TemporalDatePresentation.summary(event.extent.precision == .monthDay || !TemporalAxis(plan.window.axis).isNarrative
                           ? event.extent : event.sourceExtent ?? event.extent)],
             "sourceLocations": sources, "sourceLocationsPartial": plan.sourceUnitIDs.count > sources.count,
             "actionRecordCount": rows.count, "recordsInWindow": inWindow, "recordsOutsideWindow": outside,
             "visibleRelationCount": visibleRelations.count, "actions": kept, "actionsPartial": kept.count < rows.count,
             "note": "已有分析概览。同一关系可有不同时间的行动记录，relationLineVisible只说明该关系的线有部分实际可见。previousSourceLocations是获准范围内紧邻事件出处的前文位置，只供按需补读。"]
            if !preceding.isEmpty { result["previousSourceLocations"] = preceding }
            return result
        }
        while !kept.isEmpty, try json(envelope()).utf8.count > maximumBytes { kept.removeLast() }
        var result = envelope()
        guard try json(result).utf8.count <= maximumBytes else { return nil }
        if includePassages {
            var dateProof: [Evidence] = []
            if plan.usesInferredDate, let inference = event.metadata?.inferredDate {
                let anchors = (scoped.readingExperience?.anchors ?? []) + (scoped.temporalKnowledge?.anchors ?? [])
                let byID = Dictionary(anchors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                dateProof = inference.sourceAnchorIDs.compactMap { id in
                    byID[id].map { Evidence(unitID: $0.unitID, quote: $0.quote) }
                }.filter(snapshot.admits)
            }
            let saved = event.object.evidence.filter(snapshot.admits)
            let compact = ReadingEvidenceExcerpt.short(saved, near: event.extent.sourceText) { snapshot.sourceSlice(id: $0)?.text }
            var references = saved
            var reduced: Evidence?
            if let compact, let index = saved.firstIndex(where: {
                $0.unitID == compact.unitID && SourceTextLiteral.contains(compact.quote, in: $0.quote)
            }), saved[index].quote.count > 110 {
                references.remove(at: index)
                references.insert(compact, at: 0)
                reduced = compact
            }
            var provided = [[String: Any]](), seen = Set<Evidence>()
            var partial = saved.count < event.object.evidence.count
            for reference in dateProof + references {
                guard seen.insert(reference).inserted else { continue }
                guard provided.count < 3, let passage = workbenchCardPassage(reference, limit: 1_200) else { partial = true; continue }
                let evidence = passage.evidence
                var row: [String: Any] = ["unitID": evidence.unitID, "locator": passage.locator, "citation": "[unit:\(evidence.unitID)]"]
                if sourceExcerpts.contains(where: { $0.0 == evidence.unitID && SourceTextLiteral.contains(evidence.quote, in: $0.1) }) {
                    row["alreadyProvided"] = true
                } else {
                    row["quote"] = evidence.quote
                    row["answerQuote"] = try answerQuoteMarker(for: evidence)
                }
                row["excerptTruncated"] = evidence != reference || reference == reduced
                var candidate = result
                candidate["sourcePassages"] = provided + [row]
                candidate["sourcePassagesPartial"] = true
                candidate["bodyProvided"] = candidate["bodyProvided"] as? Bool == true || row["quote"] != nil
                guard try json(candidate).utf8.count + 1 <= maximumBytes else { partial = true; continue }
                result = candidate; provided.append(row)
            }
            if !provided.isEmpty { result["sourcePassagesPartial"] = partial || provided.contains { $0["excerptTruncated"] as? Bool == true } }
        }
        return result
    }
}
