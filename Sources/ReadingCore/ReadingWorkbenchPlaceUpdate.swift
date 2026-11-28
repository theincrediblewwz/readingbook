import Foundation

extension ReadingQuerySession {
    /// Compute the effect of the actual persisted patch against the same saved
    /// declaration and frozen sources used to build the workbench.
    mutating func modelKnowledgeWriteReceipt(_ text: String, maximumBytes: Int) throws -> String {
        var enriched = text
        if var decision = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
           decision["status"] as? String == "success", decision["applied"] as? Bool == true,
           decision["replayed"] as? Bool != true, let operation = decision["operationID"] as? String,
           let update = try workbenchPlaceUpdate(operationID: operation) {
            decision["workbenchPlaceUpdate"] = update
            let candidate = try json(decision)
            if candidate.utf8.count <= min(16_000, maximumBytes) {
                enriched = candidate
                if let raw = hostReceipts.last, var recorded = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                   recorded["operationID"] as? String == operation, recorded["tool"] as? String == "knowledge_changes_propose" {
                    recorded["workbenchPlaceUpdate"] = update
                    hostReceipts[hostReceipts.count - 1] = try json(recorded)
                }
            }
        }
        let withDates = try modelSavedTimeReceipt(enriched, maximumBytes: maximumBytes)
        return try receiptWithCompositionInputs(withDates, maximumBytes: maximumBytes)
    }

    private func workbenchPlaceUpdate(operationID: String) throws -> [String: Any]? {
        guard let project, let commit = project.controlledChanges?.receipts.last(where: {
            $0.operationID == operationID && $0.originBookID == snapshot.bookID && $0.undoneAt == nil
        }) else { return nil }
        let decoder = JSONDecoder()
        let additions = commit.patches.compactMap { patch -> (eventID: String, places: [String])? in
            guard patch.collection == .events, let from = patch.before, let to = patch.after,
                  let before = try? decoder.decode(KnowledgeEvent.self, from: from),
                  var after = try? decoder.decode(KnowledgeEvent.self, from: to),
                  let current = project.events.first(where: { $0.id == patch.id }), current.placeIDs == after.placeIDs else { return nil }
            let old = Set(before.placeIDs), saved = after.placeIDs
            after.placeIDs = before.placeIDs
            guard before == after, old.isSubset(of: saved) else { return nil }
            let added = saved.filter { !old.contains($0) }
            return added.isEmpty ? nil : (patch.id, added)
        }
        guard !additions.isEmpty else { return nil }
        let lastView = hostReceipts.reversed().lazy.compactMap { raw in
            (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
        }.first { row in
            ["component_show", "view_select"].contains(row["tool"] as? String ?? "") && row["ok"] as? Bool == true
                && ((row["opened"] as? Bool == true) || isSavedBackgroundWorkbench(row))
        }
        guard let id = lastView?["viewID"] as? String ?? workbenchAtStart?.id,
              let view = project.views.first(where: { $0.id == id }), let definition = view.composition,
              let revision = try? ReadingComponentLayout.revision(view) else { return nil }
        if let lastView {
            guard lastView["layoutRevision"] as? String == revision else { return nil }
        } else {
            guard workbenchAtStart == view else { return nil }
        }
        let maps = definition.parts.filter { $0.primitive == .map }
        let timelines = definition.parts.filter { $0.primitive == .timeline }
        guard !maps.isEmpty, !timelines.isEmpty else { return nil }
        let projections: [String: CompositionProjection]
        do {
            let input = try CompositionRuntime.prepare(definition, in: project, sourceSnapshot: snapshot)
            projections = try CompositionRuntime.project(input)
        } catch {
            try QueryBudget.propagateControl(error)
            return nil
        }
        let timelineItems = Dictionary(uniqueKeysWithValues: timelines.map { part in
            let items = ([part.sourceID] + (part.timelineTracks ?? []).map(\.sourceID)).flatMap { projections[$0]?.items ?? [] }
            return (part.id, Dictionary(items.filter { $0.kind == "event" }.compactMap { item in
                item.objectID.map { ($0, item) }
            }, uniquingKeysWith: { first, _ in first }))
        })
        let contextDetails = Set(definition.layout.filter { $0.presentation == .contextual }.flatMap { node in
            definition.visibleParts(inLayout: node.id).filter { $0.primitive == .objectDetail }.map(\.id)
        })
        let layout = definition.layout.first { $0.id == definition.rootID }
        let docked = Set((layout?.children ?? []).flatMap { child in
            definition.layout.first { $0.id == child }?.presentation == .contextual ? [] : definition.parts(inLayout: child).map(\.id)
        })
        let layoutProof: [String: Any] = ["backgroundMapPartID": definition.canvasMapPart?.id as Any? ?? NSNull(),
            "floatingTimelinePartIDs": layout?.kind == .overlay ? timelines.filter { docked.contains($0.id) }.prefix(3).map(\.id) : [],
            "selectionDetailPartIDs": definition.parts.filter { part in
                contextDetails.contains(part.id) && timelines.contains { $0.selectionGroup == part.selectionGroup }
            }.prefix(3).map(\.id),
            "originalOrderEventsByTimelinePart": timelines.prefix(3).reduce(into: [String: Int]()) { seen, part in
                seen[part.id] = timelineItems[part.id]?.values.filter { $0.sourceExtent?.narrativeDomain == "source-order" }.count ?? 0
            }]
        var entries = [[String: Any]](), allBound = additions.count <= 4
        for addition in additions.prefix(4) {
            try Task.checkCancellation()
            let displayedOn = timelines.filter { timelineItems[$0.id]?[addition.eventID] != nil }
            let item = displayedOn.lazy.compactMap { timelineItems[$0.id]?[addition.eventID] }.first
            // Use only links surviving the workbench's exact source scope.
            guard let item else { allBound = false; continue }
            let allowed = Set(item.references["places"] ?? [])
            let places = Array(addition.places.filter(allowed.contains).prefix(6))
            guard !places.isEmpty else { allBound = false; continue }
            var hits = [[String: Any]](), covered = Set<String>()
            for map in maps where displayedOn.contains(where: { $0.timeGroup == map.timeGroup && $0.selectionGroup == map.selectionGroup }) {
                guard let projected = projections[map.sourceID] else { continue }
                let markers = Set(projected.mapPoints.filter { $0.kind == "eventLocation" && $0.targetID == addition.eventID }.map(\.id))
                let fixed = Set(projected.mapPoints.filter { $0.kind == "entityLocation" }.map(\.targetID))
                let direct = places.filter { markers.contains(CompositionMapPoint.eventLocationID(eventID: addition.eventID, placeID: $0)) }
                let viaPlace = places.filter { fixed.contains($0) && !direct.contains($0) }
                guard !direct.isEmpty || !viaPlace.isEmpty else { continue }
                covered.formUnion(direct); covered.formUnion(viaPlace)
                if hits.count < 3 { hits.append(["partID": map.id, "eventMarkerPlaceIDs": direct, "existingPlaceMarkerIDs": viaPlace]) }
            }
            allBound = allBound && covered.count == addition.places.count
            entries.append(["eventID": addition.eventID, "title": String(item.title.prefix(80)), "addedPlaceIDs": places,
                "timelinePartIDs": displayedOn.prefix(3).map(\.id), "maps": hits])
        }
        return ["viewID": id, "layoutRevision": revision, "coversPlaceLinks": allBound, "updatedEventCount": additions.count, "existingLayout": layoutProof,
            "events": entries, "basis": "committed_patch_and_saved_view_projection", "screenObserved": false,
            "note": allBound
                ? "同一工作台的地图与时间轴已读取这次地点修正。existingLayout列出已核对的显示结构。原文顺序按出处生成，勿为此重设数据源排序。问题已完成即可答复；只有仍缺某项展示时继续读定义或调整。"
                : "地点关联已保存。此回执只列出能在已有地图和时间轴绑定中核对的部分。若原问题还有明确缺项，再核对对应绑定。"]
    }
}
