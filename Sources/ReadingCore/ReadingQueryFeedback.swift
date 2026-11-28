import Foundation

/// Model-facing feedback over the already frozen request and scoped directory.
/// It grants no new sources, tools or automatic edits.
enum ReadingQueryFeedback {
    /// Application validation is not a new reader turn. Keep this separate
    /// from source/tool data and from the independent review's JSON protocol.
    static func correctionMessage(_ text: String) -> [String: Any] {
        ["role": "system", "content": "软件自动校验反馈（不是读者的新发言）：\n" + text
            + "\n读者的问题和授权不变。修正后直接回答读者；不要把软件反馈归于读者，不必为此致谢或复述内部校验过程。实际未完成之处仍须如实说明。"]
    }
    /// Runtime validators still use readable diagnostic paths. Only advertise
    /// an executable JSON Pointer when it resolves against the rejected wire
    /// draft (or its existing parent, for a missing final field).
    static func proposalIssues(_ issues: [[String: Any]], arguments: [String: Any]) -> [[String: Any]] {
        issues.map { issue in
            var row = issue
            guard let path = row["path"] as? String, path.hasPrefix("$."),
                  path.range(of: #"^\$\.[A-Za-z_][A-Za-z_0-9]*(?:\[(?:0|[1-9][0-9]*)\]|\.[A-Za-z_][A-Za-z_0-9]*)*$"#, options: .regularExpression) != nil else { return row }
            let tokens = path.dropFirst(2).replacingOccurrences(of: "[", with: ".").replacingOccurrences(of: "]", with: "").split(separator: ".").map(String.init)
            var value: Any = arguments
            for (index, key) in tokens.enumerated() {
                if let object = value as? [String: Any] {
                    if index == tokens.count - 1 { break }
                    guard let next = object[key] else { return row }; value = next
                } else if let array = value as? [Any], let position = Int(key), array.indices.contains(position) {
                    value = array[position]
                } else { return row }
            }
            row["diagnosticPath"] = path
            row["path"] = "/" + tokens.joined(separator: "/")
            row["pathBase"] = "tool_arguments"
            return row
        }
    }

    /// These combinations are empty for every selection, not just missing
    /// data in one book. Keep this model-facing; old saved views still open.
    static func emptyBindings(_ definition: CompositionDefinition, pathBase: String = "tool_arguments") -> [[String: Any]] {
        definition.sources.enumerated().compactMap { index, source in
            guard source.includeSelected != true else { return nil }
            let related: Set<String>
            switch source.relation {
            case .participants, .places: related = ["entity"]
            case .events: related = ["event"]
            case .documents: related = ["document"]
            default: return nil
            }
            let collection: Set<String>
            switch source.collection {
            case .events: collection = ["event"]
            case .documents: collection = ["document"]
            case .objects: collection = ["entity", "event"]
            default: return nil
            }
            guard collection.isDisjoint(with: related) else { return nil }
            let prefix = pathBase == "tool_arguments" ? "/composition" : ""
            let path = prefix + "/sources/\(index)"
            return ["kind": "empty_binding", "pathBase": pathBase, "path": path + "/relation", "sourceID": source.id,
                "reason": "collection限定\(collection.sorted().joined(separator: "/"))，relation=\(source.relation.rawValue)筛出\(related.sorted().joined(separator: "/"))，两者交集必为空。人物参与哪些事件用events；事件有哪些参与者用participants。请依据读者目的修改relation或collection，不重新分析资料。",
                "repairOptions": [["path": path + "/relation", "meaning": "改成与集合相符的关联筛选；events是从人物/地点找事件，participants是从事件找人物。"],
                                  ["path": path + "/collection", "meaning": "若关联方向正确，改用容纳这些结果的集合；人物/地点用objects，事件用events，文档用documents。"]]]
        }
    }

    /// Validate identities against this query's projection only. A wrong kind
    /// is an argument problem, not evidence that the book has no such events.
    static func eventFilterIssues(_ arguments: [String: Any], objects: [TypedObject], entityHistory: Bool = false) -> [[String: Any]] {
        let indexed = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (entityHistory ? ["entityID"] : ["entityID", "placeID", "parentEventID"]).compactMap { field in
            guard let raw = arguments[field] else { return nil }
            let expected = field == "parentEventID" ? "event" : "entity"
            var row: [String: Any] = ["kind": "query_identity", "path": "/" + field, "pathBase": "tool_arguments", "expectedKind": expected]
            guard let id = raw as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                row["reason"] = "须使用非空ID；不需要此筛选时省略字段。"; return row
            }
            guard let object = indexed[id] else {
                // Old partial hierarchies can refer to a parent without an
                // admitted parent record. Unknown/hidden IDs retain the same
                // empty-query behavior; never look outside scope to type them.
                return nil
            }
            guard object.kind.rawValue != expected else { return nil }
            row["actualKind"] = object.kind.rawValue
            row["reason"] = field == "entityID" && object.kind == .event
                ? "这是事件ID，不能放入entityID。查它的子阶段用events_query(parentEventID:同一ID)；读事件本身用object_get(id:同一ID)。不确定需求时依据原问题选择，不自动改成另一种查询。"
                : "此字段需要\(expected)ID，当前是\(object.kind.rawValue)；使用已返回目录中的相应ID。"
            return row
        }
    }

    static func compositionIssues(_ issues: [[String: Any]], arguments: [String: Any]) -> [[String: Any]] {
        issues.map { issue in
            var row = issue
            guard let path = issue["path"] as? String else { return row }
            let tokens = path.replacingOccurrences(of: "[", with: ".").replacingOccurrences(of: "]", with: "").split(separator: ".").map(String.init)
            guard !tokens.isEmpty else { return row }
            let root: [String]
            if arguments["composition"] is [String: Any] { root = ["composition"] + tokens }
            else if arguments["progressGroups"] is [Any], tokens.count >= 3,
                    tokens[0] == "parts", tokens[2] == "progressGroups" { root = Array(tokens.dropFirst(2)) }
            else if arguments["layout"] is [Any] && ["layout", "rootID"].contains(tokens[0]) { root = tokens }
            else { row["pathBase"] = "saved_composition"; return row }
            row["path"] = "/" + root.map { $0.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1") }.joined(separator: "/")
            row["pathBase"] = "tool_arguments"
            return row
        }
    }

    static func availability(records: Int, identities: Int, entities: Int, events: Int) -> [String: Any] {
        let note: String
        if records == 0 {
            note = identities == 0
                ? "本次获准范围没有已保存对象，换检索词不会新增资料；仍可创建或组合视图，空视图不代表分析已完成。"
                : "本次范围只有身份候选，旧简介不是本范围可用的事件、坐标或时间记录；换词不会新增这些资料。仍可创建、复用和自由组合视图，不必为展示重新分析。"
        } else { note = "这是本次获准范围的完整目录统计，不是当前检索的命中数；未命中可换词或省略query查看，身份候选不等于已核实记录。" }
        return ["scope": "current_query", "complete": true, "records": records, "identityCandidates": identities,
                "entityRecords": entities, "eventRecords": events, "note": note]
    }
}

extension ReadingQuerySession {
    /// Feedback is not a negative cache: every call still executes against the
    /// current scoped data. Saving/reviewing facts starts a fresh census.
    mutating func addEmptyQueryFeedback(_ result: String, tool: String, arguments: [String: Any], maximumBytes: Int) throws -> String {
        guard ["objects_search", "events_query", "relations_list", "entity_history_get"].contains(tool),
              var row = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any],
              row["ok"] as? Bool == true, row["budgetLimited"] as? Bool != true,
              row["eventCatalogEmpty"] as? Bool != true,
              row["allMatchedRelationsExcluded"] as? Bool != true,
              row["total"] as? Int == 0 else { return result }
        let filters = arguments.filter { !["offset", "limit", "includeEvidence"].contains($0.key) }
        let key = tool + ":" + (try json(filters))
        if emptyQueryCounts[key] == nil, emptyQueryCounts.count >= 32 { emptyQueryCounts.removeAll(keepingCapacity: true) }
        let count = emptyQueryCounts[key, default: 0] + 1
        emptyQueryCounts[key] = count
        let categorySearch = tool == "objects_search" && !(arguments["typeIDs"] as? [String] ?? []).isEmpty
            && (arguments["query"] != nil || arguments["queries"] != nil)
            && (row["availability"] as? [String: Any])?["records"] as? Int != 0
        let nextStep = categorySearch
            ? "typeIDs已经限定类别，query/queries检索的是名称、别名和摘要，不是类别名称。可保留typeIDs、先省略query/queries列出该类已有对象；不要重复同一空查询或因此重新分析原文。"
            : "同一范围和筛选没有命中，重复相同查询不会补出资料。先核对已返回ID、类型和筛选；可省略筛选查看本范围目录，或只为确实缺少的资料读取获准原文。"
        row["queryFeedback"] = ["scope": "current_query", "sameEmptyQueryCount": count,
            "reason": "no_matching_records", "retryBlocked": false,
            "nextStep": nextStep + "新资料保存或筛选改变后仍可重查；空结果不限制发现、创建或组合组件。"]
        let output = try json(row)
        return output.utf8.count <= maximumBytes ? output : result
    }
}
