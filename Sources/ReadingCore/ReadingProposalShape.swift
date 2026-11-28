import Foundation

/// Check the declared business envelope before Codable can silently discard
/// unknown fields. This does not close user-defined property/configuration maps
/// or replace the normal evidence, identity, permission and review checks.
struct ReadingProposalShapeError: LocalizedError {
    let issues: [[String: String]]
    let groupMoves: [[String: String]]
    let suggestedEdits: [[String: Any]]
    var automaticDateFieldCount = 0
    var relatedDateIssues: [[String: Any]] = []
    var errorDescription: String? {
        "提案有放错位置或未声明的字段；没有忽略内容，也没有进入审阅。请按shapeIssues修正；groupMoves可整体移动原草案，不必重写资料或重读原文。"
    }
}

enum ReadingProposalShape {
    private static let eventDateFields = Set((ReadingProposalSchemas.extent["properties"] as? [String: Any] ?? [:]).keys)
        .subtracting(["kind", "assertion", "explanation"])

    static func unwrapBatch(name: String, arguments: [String: Any]) -> [String: Any] {
        guard ReadingProposalTools.group(for: name) != nil, arguments.count == 1,
              let text = arguments["batch"] as? String, text.utf8.count <= 262_144,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            return arguments
        }
        return ["batch": object]
    }

    static func normalizeEventDateFields(name: String, arguments: [String: Any]) -> (arguments: [String: Any], count: Int) {
        guard name == "knowledge_changes_propose" else { return (arguments, 0) }
        let group = ((arguments["batch"] as? [String: Any])?["knowledge"] as? [String: Any]) ?? arguments
        guard let metadata = group["eventMetadata"] as? [[String: Any]],
              metadata.contains(where: { !eventDateFields.isDisjoint(with: $0.keys) }),
              let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]) else { return (arguments, 0) }
        do { try validateReferences(name: name, data: data) }
        catch let shape as ReadingProposalShapeError where shape.automaticDateFieldCount > 0 {
            let draft = ReadingToolDraft(tool: name, arguments: data)
            if let revised = try? draft.applying(["draftID": draft.id, "edits": shape.suggestedEdits]),
               let revisedData = try? JSONSerialization.data(withJSONObject: revised),
               (try? validateReferences(name: name, data: revisedData)) != nil {
                return (revised, shape.automaticDateFieldCount)
            }
        } catch {}
        return (arguments, 0)
    }

    /// Report malformed identity references before temporal checks interpret a
    /// failed cast as an empty list of evidence anchors.
    static func validateReferences(name: String, data: Data) throws {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let group = ReadingProposalTools.group(for: name) else { return }
        if raw.count == 1, let batch = raw["batch"] {
            guard let object = batch as? [String: Any] else {
                throw ReadingToolArgumentError(issues: [["kind": "proposal_shape", "path": "/batch", "pathBase": "tool_arguments",
                    "reason": "batch须为包含业务组的JSON对象。请将此字段设为对象，不能传字符串或数组。"]], rawArguments: nil)
            }
            try validate(object, wrapped: true, expectedGroup: group)
        }
        else if raw["batch"] is [String: Any] { throw ReadingError.invalid("变更批次包含未声明的宿主字段。") }
        else { try validate([group.rawValue: raw], wrapped: false) }
    }

    static func schema(_ group: ControlledChangeGroup) -> [String: Any] {
        switch group {
        case .knowledge: return ReadingProposalSchemas.knowledge
        case .graph: return ReadingProposalSchemas.graph
        case .documents: return ReadingProposalSchemas.documents
        case .bookScheme: return ReadingProposalSchemas.bookScheme
        }
    }
    static func validate(_ groups: [String: Any], wrapped: Bool, expectedGroup: ControlledChangeGroup? = nil) throws {
        var issues = [[String: String]](), moves = [[String: String]]()
        var edits = [[String: Any]]()
        let definitions: [ControlledChangeGroup] = [.knowledge, .graph, .documents, .bookScheme]
        var visited = 0
        var safeEventDates = 0
        func pointer(_ tokens: [String]) -> String {
            "/" + tokens.map { $0.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1") }.joined(separator: "/")
        }
        func walk(_ value: Any, _ schema: [String: Any], _ tokens: [String],
                  parent: (record: [String: Any], fields: [String: Any])? = nil) {
            guard issues.count < 24 else { return }
            visited += 1
            guard visited <= 16_384 else {
                issues.append(["path": pointer(tokens), "reason": "提案结构过大，请拆成较小的业务批次。"]); return
            }
            if tokens.last == "sourceAnchorIDs" {
                guard let ids = value as? [Any] else {
                    issues.append(["path": pointer(tokens), "reason": "sourceAnchorIDs须为锚点编号字符串数组。使用本批anchors.clientID或已保存的锚点id，不要放对象。"]); return
                }
                for (index, id) in ids.enumerated() where !(id is String) && issues.count < 24 {
                    issues.append(["path": pointer(tokens + [String(index)]), "reason": "这里须填写锚点编号字符串，例如本批anchors.clientID；不要填写{clientID:...}对象。先修正引用的结构，再核对时间或引文。"])
                }
            }
            if let object = value as? [String: Any], let fields = schema["properties"] as? [String: Any] {
                let dateParts = ["year", "month", "day"].filter { object[$0] != nil }
                let flatStart = tokens.suffix(2).elementsEqual(["inferredDate", "extent"])
                    && object["start"] == nil && object["year"] != nil
                    && dateParts.allSatisfy { object[$0] is Int }
                if flatStart {
                    edits.append(["operation": "set", "path": pointer(tokens + ["start"]), "value": [String: Int]()])
                }
                let supplementalFields = tokens.last == "inferredDate" ? (fields["extent"] as? [String: Any])?["properties"] as? [String: Any] : nil
                let supplementalExtent = object["extent"] as? [String: Any]
                let flatInference = object["extent"] == nil && object.keys.contains { fields[$0] == nil && supplementalFields?[$0] != nil }
                if flatInference {
                    edits.append(["operation": "set", "path": pointer(tokens + ["extent"]), "value": [String: Any]()])
                }
                let eventMetadata = tokens.dropLast().last == "eventMetadata" && fields["eventID"] != nil && fields["inferredDate"] != nil
                let extentFields = (fields["extent"] as? [String: Any])?["properties"] as? [String: Any]
                // Without an extent, a sourceSpan explicitly opts into the
                // original-text axis. Keep the outer event classification as
                // given and do not derive a calendar date or an interval.
                var narrativeExtent: [String: Any]?
                if eventMetadata, object["extent"] == nil, object["inferredDate"] == nil,
                   object["precision"] as? String == "narrative", object["sourceText"] is String,
                   let uncertainty = object["uncertainty"] as? String, TemporalUncertainty(rawValue: uncertainty) != nil,
                   let span = object["sourceSpan"] as? [String: Any], span["startAnchorID"] is String,
                   let kind = object["kind"] as? String,
                   (kind == "point" && span["endAnchorID"] == nil || kind == "interval" && span["endAnchorID"] is String),
                   ["calendar", "start", "end", "narrativeStart", "narrativeEnd"].allSatisfy({ object[$0] == nil }) {
                    narrativeExtent = ["kind": kind]
                    for field in ["assertion", "explanation"] { narrativeExtent?[field] = object[field] }
                    if let narrativeExtent {
                        edits.append(["operation": "set", "path": pointer(tokens + ["extent"]), "value": narrativeExtent])
                    }
                }
                if schema["additionalProperties"] as? Bool == false {
                    for key in Set(object.keys).subtracting(fields.keys).sorted() where issues.count < 24 {
                        var issue = ["path": pointer(tokens + [key]), "reason": "此位置未声明该字段，不能静默丢弃。"]
                        if flatStart, dateParts.contains(key) {
                            let target = pointer(tokens + ["start", key])
                            issue["belongsTo"] = target
                            issue["reason"] = "起点的年月日放在start内，沿用当前数字。"
                            edits.append(["operation": "move", "from": issue["path"]!, "path": target])
                        }
                        if tokens.count == (wrapped ? 2 : 0) {
                            let candidates = definitions.filter { (self.schema($0)["properties"] as? [String: Any])?[key] != nil }
                            if candidates.count == 1, let target = candidates.first {
                                issue["belongsTo"] = "/batch/" + target.rawValue + "/" + key
                            }
                        }
                        if supplementalFields?[key] != nil, flatInference || (supplementalExtent != nil && supplementalExtent?[key] == nil) {
                            let destination = pointer(tokens + ["extent", key])
                            issue["belongsTo"] = destination
                            issue["reason"] = "日期字段放入inferredDate.extent；原文锚点保留在inferredDate.sourceAnchorIDs。"
                            edits.append(["operation": "move", "from": issue["path"]!, "path": destination])
                        }
                        if eventMetadata, extentFields?[key] != nil {
                            let target = pointer(tokens + ["extent", key])
                            let path = pointer(tokens + [key])
                            issue["belongsTo"] = target
                            if let existing = supplementalExtent?[key], let misplaced = object[key] {
                                if let before = try? JSONSerialization.data(withJSONObject: ["value": existing], options: [.sortedKeys]),
                                   let after = try? JSONSerialization.data(withJSONObject: ["value": misplaced], options: [.sortedKeys]),
                                   before == after {
                                    issue["reason"] = "内外两处值相同，可删除外层重复字段。"
                                    edits.append(["operation": "remove", "path": path])
                                    safeEventDates += 1
                                } else {
                                    issue["reason"] = "外层和日期对象内填了不同的值，两个值均保留。请依据已读原文决定目标值，再删除外层字段。"
                                }
                            } else if (supplementalExtent != nil && object["inferredDate"] == nil) || narrativeExtent != nil {
                                issue["reason"] = "把原值移到extent；事件自身的出处和分类留在外层。"
                                edits.append(["operation": "move", "from": path, "path": target])
                                safeEventDates += 1
                            } else {
                                issue["reason"] = "具体日期字段属于时间对象。原文顺序放在extent；给已有顺序补推测时放在inferredDate.extent。请明确要填的时间对象。"
                            }
                        }
                        if key == "sourceAnchorIDs", let name = tokens.last, ["extent", "validity"].contains(name),
                           let parent, parent.fields[key] != nil {
                            let target = pointer(Array(tokens.dropLast()) + [key])
                            issue["belongsTo"] = target
                            if let ids = object[key] as? [String], !ids.isEmpty, !ids.contains(where: \.isEmpty) {
                                if parent.record[key] == nil {
                                    edits.append(["operation": "move", "from": issue["path"]!, "path": target])
                                } else if ids == parent.record[key] as? [String] {
                                    edits.append(["operation": "remove", "path": issue["path"]!])
                                } else {
                                    issue["reason"] = "锚点列表应在时间字段的上级。两处列表不同，请核对所指原文后合并或移动，已填内容保持在草稿里。"
                                }
                            }
                        }
                        issues.append(issue)
                    }
                }
                for key in object.keys.sorted() {
                    if let child = fields[key] as? [String: Any] { walk(object[key]!, child, tokens + [key], parent: (object, fields)) }
                }
            } else if let array = value as? [Any], let item = schema["items"] as? [String: Any] {
                for (index, child) in array.enumerated() { walk(child, item, tokens + [String(index)]) }
            }
        }
        if wrapped {
            let unknownKeys = Set(groups.keys).subtracting(definitions.map(\.rawValue)).sorted().prefix(24)
            let fields = expectedGroup.map { schema($0)["properties"] as? [String: Any] ?? [:] } ?? [:]
            let destination = expectedGroup.map { ["batch", $0.rawValue] }
            let current = expectedGroup.flatMap { groups[$0.rawValue] }
            let existing = current as? [String: Any]
            var flatFields: [String: Any] = [:]
            for key in unknownKeys {
                var issue = ["path": pointer(["batch", key]), "reason": "batch的下一级应是业务组。"]
                if let destination, fields[key] != nil {
                    issue["belongsTo"] = pointer(destination + [key])
                    flatFields[key] = groups[key]
                }
                issues.append(issue)
            }
            if let expectedGroup, let destination, !flatFields.isEmpty {
                // Repair children on the original wire paths before moving their parent.
                walk(flatFields, schema(expectedGroup), ["batch"])
                if current == nil { edits.append(["operation": "set", "path": pointer(destination), "value": [String: String]()]) }
                if current == nil || existing != nil {
                    for key in flatFields.keys.sorted() where existing?[key] == nil {
                        edits.append(["operation": "move", "from": pointer(["batch", key]), "path": pointer(destination + [key])])
                    }
                }
            }
        }
        for group in definitions {
            guard let value = groups[group.rawValue] else { continue }
            let fields = schema(group)["properties"] as? [String: Any] ?? [:]
            if wrapped, let object = value as? [String: Any], !Set(object.keys).isSubset(of: fields.keys) {
                let destinations = definitions.filter { other in
                    guard other != group, groups[other.rawValue] == nil,
                          let allowed = schema(other)["properties"] as? [String: Any] else { return false }
                    return Set(object.keys).isSubset(of: allowed.keys)
                }
                if destinations.count == 1, let destination = destinations.first {
                    moves.append(["from": "/batch/" + group.rawValue, "path": "/batch/" + destination.rawValue,
                        "targetTool": destination.rawValue == "bookScheme" ? "book_scheme_propose" : destination.rawValue == "knowledge" ? "knowledge_changes_propose" : destination.rawValue == "graph" ? "graph_changes_propose" : "document_changes_propose"])
                }
            }
            walk(value, schema(group), wrapped ? ["batch", group.rawValue] : [])
        }
        if !issues.isEmpty {
            throw ReadingProposalShapeError(issues: issues, groupMoves: moves, suggestedEdits: edits.count <= 32 ? edits : [],
                automaticDateFieldCount: issues.count == safeEventDates && edits.count <= 32 ? safeEventDates : 0)
        }
    }
}
