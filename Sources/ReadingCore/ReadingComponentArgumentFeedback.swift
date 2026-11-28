import Foundation

extension ReadingComponentRequest {
    /// Describe the rejected wire draft, without choosing another operation,
    /// deleting valid settings or expanding the query's permissions.
    func argumentIssues() -> [[String: Any]] {
        var issues: [[String: Any]] = []
        let patch = self.patch
        let structural = compositionEdits != nil
        let local = layout != nil || patch != nil || structural || rootID != nil || markerAssets != nil || markerOverrides != nil || restoreLayout == true
        let editsStages = timelinePartID != nil || (viewID != nil && progressGroups != nil)
        let mode = editsStages ? "timeline_progress" : (composition != nil ? "composition" : (restoreLayout == true ? "restore" : (local ? "layout" : "open")))
        func add(_ field: String, _ reason: String, kind: String = "component_mode") {
            issues.append(["kind": kind, "pathBase": "tool_arguments", "path": "/" + field, "mode": mode, "reason": reason])
        }
        func revision() {
            if layoutRevision?.utf8.count != 64 {
                add("layoutRevision", "需要当前工作台的64字节版本；先components_list(viewID)取最新layoutRevision，不猜版本，不另建工作台。")
            }
        }
        for (key, value, limit) in [("componentID", componentID, 128), ("viewID", viewID, 128), ("title", title, 400)] {
            if let value {
                let empty = key == "title" ? value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : value.isEmpty
                if empty || value.utf8.count > limit { add(key, "须为非空文字，不超过\(limit) UTF8字节。", kind: "component_value") }
            }
        }
        if componentID == nil && viewID == nil {
            add("viewID", "已有工作台用viewID；首次自由组合提交composition；打开内置组件或使用模板时按目录填写componentID。")
        }
        if saveOnly == true && !structural {
            add("saveOnly", "仅与已有工作台的compositionEdits一起使用。")
        }
        if let templateID, !ReadingWorkbench.templateIDs.contains(templateID) || componentID != "reading.composition" || composition != nil || viewID != nil {
            add("templateID", "templateID只用于首次组合且componentID=reading.composition，不与viewID/composition混用；已有读法保留viewID并移除templateID，可继续自由组合。")
        }
        let hasTemplateTimeline = templateID.flatMap(ReadingWorkbench.definition(for:))?.parts.contains { $0.primitive == .timeline } == true
        if progressGroups != nil && !editsStages && (!hasTemplateTimeline || local || composition != nil) {
            add("progressGroups", "顶层进程分组随含时间轴的模板提交；完整composition的分组放在对应time.axis元件。")
        }
        if editsStages {
            if viewID == nil { add("viewID", "沿用回执中的已有工作台ID。") }
            if timelinePartID?.isEmpty != false || (timelinePartID?.utf8.count ?? 0) > 128 { add("timelinePartID", "沿用回执中的时间轴元件ID。") }
            if progressGroups?.isEmpty != false { add("progressGroups", "填写至少一个有标题和已有事件ID的阶段。") }
            if let componentID, componentID != "reading.composition" { add("componentID", "请使用已有组合工作台，或省略componentID。") }
            revision()
            for (key, present) in [("composition", composition != nil), ("templateID", templateID != nil), ("layout", layout != nil),
                                   ("rootID", rootID != nil), ("markerAssets", markerAssets != nil), ("markerOverrides", markerOverrides != nil),
                                   ("layoutEdits", layoutEdits != nil), ("bindingEdits", bindingEdits != nil), ("compositionEdits", structural),
                                   ("restoreLayout", restoreLayout == true), ("confirmationOnly", confirmationOnly == true), ("title", title != nil)] where present {
                add(key, "阶段更新只需当前工作台版本、时间轴ID和阶段内容。请移除该字段，保留当前布局、标题和素材。")
            }
        } else if composition != nil {
            if viewID != nil { revision() }
        } else if structural {
            if viewID == nil { add("viewID", "沿用已有工作台的viewID。") }
            if let componentID, componentID != "reading.composition" { add("componentID", "已有组合工作台可省略componentID。") }
            revision()
            for (field, present) in [("layout", layout != nil), ("rootID", rootID != nil), ("layoutEdits", layoutEdits != nil),
                                     ("bindingEdits", bindingEdits != nil), ("markerAssets", markerAssets != nil), ("markerOverrides", markerOverrides != nil),
                                     ("restoreLayout", restoreLayout == true), ("confirmationOnly", confirmationOnly == true)] where present {
                add(field, "本次结构调整集中填在compositionEdits里。其他显示操作可单独提交。")
            }
            issues += compositionEdits?.argumentIssues ?? []
        } else if local {
            if viewID == nil { add("viewID", "局部显示调整或恢复需要已有工作台viewID，不会自动新建。") }
            revision()
            if title != nil {
                add("title", "局部显示调整请移除/title，保留已填的显示字段；确需改名时，沿用同一viewID和最新layoutRevision连同完整composition与title提交。")
            }
            if templateID != nil, !issues.contains(where: { $0["path"] as? String == "/templateID" }) {
                add("templateID", "局部显示调整不使用模板；保留viewID和局部布局，移除/templateID。新增或改联动仍可用完整composition原位提交。")
            }
            if restoreLayout == true {
                for (key, present) in [("layout", layout != nil), ("rootID", rootID != nil), ("markerAssets", markerAssets != nil), ("markerOverrides", markerOverrides != nil),
                                       ("layoutEdits", layoutEdits != nil), ("bindingEdits", bindingEdits != nil)] where present {
                    add(key, "恢复与修改是两种操作。要恢复请移除此字段，保留restoreLayout:true；要保留本次修改则移除/restoreLayout，不自动丢弃修改。")
                }
            } else if rootID != nil && layout == nil {
                add("rootID", "rootID仅随局部layout指定其根节点；请补完整layout或移除/rootID沿用原根，不影响已有素材。")
            }
            if let rootID, rootID.isEmpty || rootID.utf8.count > 128 {
                add("rootID", "须为当前布局中的非空根节点ID，不超过128 UTF8字节；省略则沿用原根。", kind: "component_value")
            }
            if let layout, layout.isEmpty || layout.count > 48 {
                add("layout", "提供完整的1至48项几何布局，只引用已有parts.id；增删元件或改联动可用完整composition原位提交。", kind: "component_value")
            }
            if patch != nil, layout != nil { add("layout", "局部编辑已列出要改的字段，请移除完整layout；若要重组层级，请用完整布局或composition。") }
            if patch != nil, confirmationOnly == true { add("confirmationOnly", "本次需要保存修改，请省略confirmationOnly，或设为false。") }
        } else {
            if layoutRevision != nil {
                add("layoutRevision", "纯打开不使用版本字段；只打开请移除/layoutRevision。调整显示则同时提供viewID和layout/素材；改联动用完整composition。")
            }
            if viewID != nil && title != nil {
                add("title", "纯打开不改名；只打开请移除/title。需要改名则与同一viewID、最新layoutRevision和完整composition一起提交。")
            }
        }
        if createNew == true && (viewID != nil || componentID != "reading.composition" || resolvedComposition == nil) {
            add("createNew", "createNew:true仅用于明确另存独立组合读法；完善已有viewID请移除/createNew，保留当前工作台，不新增升级副本。")
        }
        func validateMap<Value>(_ maps: [String: Value]?, field: String, validate: (Value) throws -> Void) {
            guard let maps else { return }
            if maps.isEmpty || maps.count > 24 { add(field, "需按1至24个已有地图元件ID提供映射。", kind: "component_value") }
            for id in maps.keys.sorted() {
                let escaped = id.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
                if id.isEmpty || id.utf8.count > 128 {
                    add(field + "/" + escaped, "地图元件ID须非空且不超过128 UTF8字节。", kind: "component_value")
                }
                do { try validate(maps[id]!) }
                catch { add(field + "/" + escaped, error.localizedDescription, kind: "component_value") }
            }
        }
        validateMap(markerAssets, field: "markerAssets") { try SpatialMarkerAssets.validate($0) }
        validateMap(markerOverrides, field: "markerOverrides") { try $0.validate() }
        issues += patch?.argumentIssues ?? []
        // A field can violate both size and mode. Give one editable pointer
        // rather than making the model repeat the same patch for each reason.
        var positions: [String: Int] = [:], combined: [[String: Any]] = []
        for issue in issues {
            let path = issue["path"] as? String ?? ""
            if let index = positions[path] {
                combined[index]["reason"] = (combined[index]["reason"] as? String ?? "") + " " + (issue["reason"] as? String ?? "")
            } else { positions[path] = combined.count; combined.append(issue) }
        }
        return combined
    }
}
