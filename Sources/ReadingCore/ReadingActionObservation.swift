import Foundation

extension ReadingQuerySession {
    /// A small observation after a completed action. This intentionally does
    /// not recalculate map statistics or retransmit all time/event members.
    mutating func receiptWithActionObservation(_ text: String, name: String, arguments: [String: Any], maximumBytes: Int) async throws -> String {
        guard var root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], root["ok"] as? Bool == true,
              name == "view_set_time_window" || name == "panel_present" || name == "map_fit_objects" || name == "view_focus" && arguments["objectID"] is String else { return text }
        let route = root["rendererID"] as? String ?? workspace?.rendererID
        guard let route, !route.isEmpty else { return text }
        workspace = nil
        let unavailable: [String: Any] = ["status": "unsupported", "mapVisibilityIncluded": false,
            "note": "未取得动作后的同一渲染器快照；操作回执不等于画面确认。没有沿用旧快照。"]
        var actual = unavailable
        do {
            let fresh: ReadingWorkspaceSnapshot?
            if let settle = hostTools?.readWorkspaceAfterOpening { fresh = try await settle(route) }
            else if let read = hostTools?.readWorkspace { fresh = try await read() }
            else { return text }
            try Task.checkCancellation()
            if let fresh, fresh.rendererID == route {
                try validateWorkspace(fresh)
                workspace = fresh
                let status = fresh.observationStatus
                actual["status"] = status?.permitsVisibility == true ? "success" : (status?.rawValue ?? "unsupported")
                actual["rendererID"] = route
                actual["observationStatus"] = status?.rawValue ?? "unsupported"
                if let project {
                    let scoped = scopedKnowledgeProject() ?? project
                    let objects = try TemporalKnowledgeRuntime.objects(in: scoped, boundary: .init(allowedUnitIDs: Set(snapshot.unitIDs)))
                    let byID = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let selected = fresh.selectedObjectIDs.filter { byID[$0] != nil }
                    actual["selectedObjectIDs"] = Array(selected.prefix(8))
                    actual["selectionPartial"] = selected.count > 8 || selected.count != fresh.selectedObjectIDs.count
                    actual["selectedObjects"] = selected.prefix(8).compactMap { id -> [String: String]? in
                        guard let object = byID[id] else { return nil }
                        return ["id": id, "name": String(object.name.prefix(80)), "kind": object.kind.rawValue]
                    }
                    if let id = arguments["objectID"] as? String { actual["selectionMatchesRequest"] = selected.contains(id) }
                }
                if let scope = fresh.sourceScopeTitle { actual["sourceScope"] = String(scope.prefix(180)); actual["sourceScopePartial"] = scope.count > 180 }
                if status?.permitsVisibility == true, let layout = fresh.presentation {
                    var parts = [[String: Any]]()
                    let receipts = hostReceipts.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                    let manifest = receipts.last { $0["tool"] as? String == "component_show" && $0["viewID"] as? String == route && $0["opened"] as? Bool == true }?["compositionParts"] as? [String: Any] ?? [:]
                    let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(layout)) as? [String: Any] ?? [:]
                    for row in ReadingTaskCompletionReview.namedLayout(raw, manifest: manifest)["parts"] as? [[String: Any]] ?? [] {
                        parts.append(row.filter { ["partID", "title", "primitive", "placement", "collapsed"].contains($0.key) })
                    }
                    actual["displayContext"] = ["basis": "actual_renderer_selection_and_layout", "layout": ["parts": parts, "partial": layout.partial], "dimensionsOmitted": true]
                }
                if status?.permitsVisibility == true, let clocks = fresh.timeWindows, !clocks.isEmpty {
                    let units = (scopedKnowledgeProject() ?? project)?.units.filter { snapshot.unitIDs.contains($0.id) } ?? []
                    actual["timeWindows"] = clocks.prefix(4).map { clock -> [String: Any] in
                        let axis = TemporalAxis(clock.axis)
                        return ["groupID": clock.groupID, "axis": clock.axis, "from": clock.from, "to": clock.to, "current": clock.current,
                            "rangeLabel": axis.label(clock.from, units: units) + " — " + axis.label(clock.to, units: units)]
                    }
                    actual["timeWindowsPartial"] = clocks.count > 4
                }
                actual["note"] = "动作后的选择、布局和时窗概要；仅本轮获准对象。布局只说明可见元件与方位，不是内容核对。未重查地图可见性，不证明原文已读；需要完整画面或标记统计时可再workspace_context_get/visible_objects_list。"
            }
        } catch {
            try QueryBudget.propagateControl(error)
            workspace = nil
            actual = unavailable
        }
        let cap = min(4_000, maximumBytes)
        root["actualView"] = actual
        while try json(root).utf8.count > cap {
            if var context = actual["displayContext"] as? [String: Any], var layout = context["layout"] as? [String: Any],
               var parts = layout["parts"] as? [[String: Any]], !parts.isEmpty {
                parts.removeLast(); layout["parts"] = parts; layout["partial"] = true; context["layout"] = layout; actual["displayContext"] = context
            } else if actual.removeValue(forKey: "selectedObjects") != nil { actual["selectionPartial"] = true }
            else if actual.removeValue(forKey: "timeWindows") != nil { actual["timeWindowsPartial"] = true }
            else if actual.removeValue(forKey: "sourceScope") != nil { actual["sourceScopePartial"] = true }
            else { return text }
            root["actualView"] = actual
        }
        return try json(root)
    }
}
