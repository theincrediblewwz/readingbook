import Foundation

extension ReadingQuerySession {
    /// A fresh, scoped observation for the independent reviewer. Saved view
    /// definitions cannot stand in for the current selection, clock or map.
    func taskCurrentObservation(rendererID: String, includeEventWindows: Bool = false) throws -> [String: Any]? {
        guard let value = workspace, value.rendererID == rendererID else { return nil }
        try validateWorkspace(value)
        var result: [String: Any] = ["basis": "fresh_renderer_observation", "rendererID": rendererID,
            "observationStatus": value.observationStatus?.rawValue ?? "unsupported", "bodyProvided": false]
        guard value.observationStatus?.permitsVisibility == true, let scoped = scopedKnowledgeProject() else { return result }
        let boundary = KnowledgeReadBoundary(allowedUnitIDs: Set(snapshot.unitIDs))
        let objects = try TemporalKnowledgeRuntime.objects(in: scoped, boundary: boundary)
        let byID = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let units = Dictionary(scoped.units.filter { snapshot.unitIDs.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let relations = Dictionary(try TemporalKnowledgeRuntime.relations(in: scoped, boundary: boundary).map { ($0.relation.id, $0.relation) }, uniquingKeysWith: { first, _ in first })
        func named(_ id: String) -> [String: Any]? {
            guard let object = byID[id] else { return nil }
            return ["id": id, "name": String(object.name.prefix(64)), "kind": object.kind.rawValue]
        }
        let admitted = value.selectedObjectIDs.filter { byID[$0] != nil || readableDocumentIDs.contains($0) }
        var selected = admitted.prefix(4).compactMap { id -> [String: Any]? in
            if var row = named(id), let object = byID[id] {
                let evidence = object.evidence.filter { units[$0.unitID] != nil }
                row["sourceLocations"] = evidence.prefix(4).map { item -> [String: Any] in
                    var location: [String: Any] = ["unitID": item.unitID]
                    if let page = units[item.unitID]?.page { location["page"] = page }
                    return location
                }
                row["sourceLocationsPartial"] = evidence.count > 4
                return row
            }
            if readableDocumentIDs.contains(id), let document = scoped.activeDocuments.first(where: { $0.id == id }) {
                return ["id": id, "name": String(document.title.prefix(64)), "kind": "document"]
            }
            return nil
        }
        let windows = includeEventWindows
            ? try displayContext(value, scoped: scoped, boundary: boundary, includeTimeSummaries: true)?["eventWindows"] as? [[String: Any]] ?? []
            : []
        var clocks = (value.timeWindows ?? []).prefix(4).map { clock -> [String: Any] in
            let matches = windows.first {
                $0["groupID"] as? String == clock.groupID && $0["axis"] as? String == clock.axis
                    && $0["from"] as? Double == clock.from && $0["to"] as? Double == clock.to
            }
            var row = matches ?? ["groupID": clock.groupID, "axis": clock.axis, "from": clock.from, "to": clock.to,
                                  "rangeLabel": clock.rangeLabel(units: Array(units.values))]
            row["current"] = clock.current
            row.removeValue(forKey: "timeMatchSummary")
            return row
        }
        let admittedMaps = try admittedMapViewports(value, scoped: scoped, boundary: boundary)
        var maps = admittedMaps.prefix(4).map { map -> [String: Any] in
            var row: [String: Any] = [:]
            for key in ["partID", "camera", "visibleObjectCount", "visibleRouteCount", "fullyVisibleRouteCount", "projectedRouteCount", "screenMeasuredRouteCount", "markerGroupCount", "fullRouteVisibilityObserved", "partial", "withoutReadingPanels", "framing", "crossRegionRouteCount", "visibleCrossRegionRouteCount", "modernMapLabels", "plottedAreaCount", "visibleAreaOutlineCount"] { row[key] = map[key] }
            let ids = map["visibleObjectIDs"] as? [String] ?? []
            row["visibleObjects"] = ids.prefix(4).compactMap(named)
            let routeIDs = map["visibleRouteIDs"] as? [String] ?? []
            let viewport = (map["partID"] as? String).flatMap { readyMapViewport(rendererID: rendererID, partID: $0) }
            row["visibleRoutes"] = routeIDs.prefix(4).compactMap { id -> [String: Any]? in
                guard let route = relations[id] else { return nil }
                var line: [String: Any] = ["id": id, "label": String(route.label.prefix(64)),
                    "screenCoverage": (viewport?.routeCoverage(id) ?? .unverified).rawValue]
                line["from"] = named(route.fromID); line["to"] = named(route.toID)
                return line
            }
            row["namesPartial"] = ids.count > 4 || routeIDs.count > 4
            return row
        }
        var partial = value.selectedObjectIDs.count > selected.count || admittedMaps.count > maps.count || (value.timeWindows?.count ?? 0) > clocks.count
        func envelope() -> [String: Any] {
            var row = result
            row["selectedObjects"] = selected; row["timeWindows"] = clocks; row["maps"] = maps; row["partial"] = partial
            return row
        }
        while try json(envelope()).utf8.count > 8_000 {
            partial = true
            if let index = clocks.lastIndex(where: { ($0["events"] as? [[String: Any]])?.isEmpty == false }),
               var members = clocks[index]["events"] as? [[String: Any]] {
                members.removeLast()
                clocks[index]["events"] = members
                clocks[index]["eventsPartial"] = true
            } else if maps.count > 1 { maps.removeLast() }
            else if selected.count > 1 { selected.removeLast() }
            else if clocks.count > 1 { clocks.removeLast() }
            else if !maps.isEmpty { maps.removeLast() }
            else if !selected.isEmpty { selected.removeLast() }
            else if !clocks.isEmpty { clocks.removeLast() }
            else { break }
        }
        result = envelope()
        return result
    }

    /// Ordered host receipts retain transitions (collapse then open), while
    /// panelActions separately retains each panel's latest state. No model
    /// prose, source bodies or unscoped object directory enters this history.
    func taskInteractionHistory(_ receipts: [[String: Any]], rendererID: String) throws -> [String: Any]? {
        let tools: Set<String> = ["view_show_event", "view_set_time_window", "map_fit_objects", "view_focus", "panel_present", "workspace_context_get"]
        var rows = [[String: Any]](), count = 0
        for (index, receipt) in receipts.enumerated() {
            guard let tool = receipt["tool"] as? String, tools.contains(tool) else { continue }
            let actual = receipt["actualView"] as? [String: Any] ?? (tool == "workspace_context_get" ? receipt : [:])
            let owner = receipt["rendererID"] as? String ?? actual["rendererID"] as? String
            guard owner == rendererID else { continue }
            count += 1
            var row: [String: Any] = ["sequence": index + 1, "tool": tool]
            for key in ["status", "ok", "complete", "observed", "requestedPanelID", "requestedState", "requestedObjectID", "requestedObjectIDs", "requestedObjectsPartial", "missing"] { row[key] = receipt[key] }
            if let proof = receipt["panelPresentation"] as? [String: Any] { row["rendererConfirmation"] = proof }
            if let goal = receipt["goal"] as? [String: Any] {
                var compact: [String: Any] = [:]
                for key in ["eventID", "axis", "from", "to", "knownActionCount"] { compact[key] = goal[key] }
                row["eventGoal"] = compact
            }
            if let event = (receipt["eventContext"] as? [String: Any])?["event"] as? [String: Any] {
                row["event"] = ["id": event["id"] ?? NSNull(), "name": event["name"] ?? NSNull()]
            }
            if !actual.isEmpty {
                var compact = closingWorkspaceObservation(actual)
                compact.removeValue(forKey: "displayContext"); compact.removeValue(forKey: "note")
                row["observationAtAction"] = compact
            }
            rows.append(row)
            if rows.count > 20 { rows.removeFirst() }
        }
        guard !rows.isEmpty else { return nil }
        func envelope() -> [String: Any] {
            ["basis": "ordered_host_receipts_in_this_task", "actions": rows, "actionCount": count,
             "partial": rows.count < count, "historicalNotCurrent": true]
        }
        while rows.count > 1, try json(envelope()).utf8.count > 8_000 { rows.removeFirst() }
        return try json(envelope()).utf8.count <= 8_000 ? envelope() : ["basis": "ordered_host_receipts_in_this_task", "actions": [], "actionCount": count, "partial": true, "historicalNotCurrent": true]
    }
}
