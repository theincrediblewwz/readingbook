import Foundation

/// On-demand display grammar from the latest host view. An authorized
/// organizing task can also receive a small directory of saved relation IDs.
public enum ReadingComponentDeclaration {
    static let reuseByteLimit = 8_000
    static let prefilledPrefix = "软件已提供点名工作台的完整保存定义。需要原位调整时沿用viewID、layoutRevision和相关字段；只在缺少定义、已读版本冲突或确需观察当下画面时再查询。保存定义不代表屏幕画面。\n"

    struct NamedCardMove {
        let viewID: String
        let specification: [String: String]

        init?(_ targets: [String: Any]?) {
            guard let viewID = targets?["viewID"] as? String, let specification = targets?["requestedMove"] as? [String: String] else { return nil }
            self.viewID = viewID; self.specification = specification
        }

        func isBlocked(by issues: [[String: Any]]) -> Bool {
            issues.contains { issue in
                issue["viewID"] as? String == viewID && issue["field"] as? String == "position"
                    && issue["targetID"] as? String == specification["partID"]
                    && (issue["path"] as? String)?.hasPrefix("/compositionEdits/partEdits/") == true
            }
        }

        func check(_ arguments: [String: Any]) throws {
            guard arguments["viewID"] as? String == viewID, let composition = arguments["compositionEdits"] as? [String: Any],
                  Set(composition.keys) == ["partEdits"], let changes = composition["partEdits"] as? [[String: Any]],
                  let index = changes.firstIndex(where: { $0["partID"] as? String == specification["partID"] }) else { return }
            let wanted = specification["beforePartID"] != nil ? "beforePartID" : "afterPartID"
            let opposite = wanted == "beforePartID" ? "afterPartID" : "beforePartID"
            guard let anchor = specification[wanted], let direction = specification["direction"] else { return }
            let edit = changes[index]
            let opposing = edit[opposite] is String
            guard opposing || edit[wanted] as? String != anchor else { return }
            let path = "/compositionEdits/partEdits/\(index)/"
            var suggestions: [[String: Any]] = []
            if opposing { suggestions.append(["operation": "remove", "path": path + opposite]) }
            suggestions.append(["operation": "set", "path": path + wanted, "value": anchor])
            throw ReadingToolArgumentError(issues: [["kind": "component_card_direction", "pathBase": "tool_arguments",
                "path": path + (opposing ? opposite : wanted), "reason": "读者指定放在\(direction)，使用\(wanted)。已填的卡片名称可沿用。",
                "suggestedEdits": suggestions]], rawArguments: nil)
        }
    }

    static func namedCardEdits(in view: ViewDefinition, question: String, types: [EntityType]) throws -> [String: Any]? {
        guard let definition = view.composition else { return nil }
        let titles = definition.parts.map { (part: $0, title: CompositionLabels.title(for: $0, in: definition, types: types)) }
        let byTitle = Dictionary(grouping: titles, by: { $0.title.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil) })
        let named = titles.filter { item in
            item.title.count >= 2 && item.title.utf8.count <= 240 && question.localizedStandardContains(item.title)
                && byTitle[item.title.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)]?.count == 1
        }
        let focused = named.filter { item in
            !named.contains { other in other.title.count > item.title.count && other.title.localizedStandardContains(item.title) }
                || ["「\(item.title)」", "『\(item.title)』", "“\(item.title)”", "\"\(item.title)\""].contains(where: question.contains)
        }
        guard (1...6).contains(focused.count) else { return nil }
        var cards = focused.map { item -> [String: String] in
            var row = ["title": item.title, "partID": item.part.id]
            if let node = definition.layout.first(where: { $0.partID == item.part.id }),
               let parent = definition.layout.first(where: { $0.children.contains(node.id) }),
               parent.kind != .overlay || parent.children.first != node.id {
                row["reorderGroup"] = parent.id
                row["containerKind"] = parent.kind.rawValue
            }
            return row
        }
        var result: [String: Any] = ["viewID": view.id, "layoutRevision": try ReadingComponentLayout.revision(view), "cards": cards]
        result["requestedMove"] = explicitRelativeMove(cards, question: question)
        if Set(cards.compactMap { $0["reorderGroup"] }).count > 1 {
            for index in cards.indices where cards[index]["reorderGroup"] != nil {
                let partID = cards[index]["partID"]
                cards[index]["nodeID"] = definition.layout.first { $0.partID == partID }?.id
            }
            result["cards"] = cards
            result["canPlaceAcrossContainers"] = true
        }
        return result
    }

    /// Use only two matched cards and an explicit relative placement phrase.
    /// Other requests continue through the normal model-led layout tooling.
    private static func explicitRelativeMove(_ cards: [[String: String]], question: String) -> [String: String]? {
        guard cards.count >= 2 else { return nil }
        let clauses = ["放在", "移到", "挪到", "放到", "排在", "移至"]
        let quotes = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "「」『』“”\""))
        var match: [String: String]?
        for card in cards {
            guard let title = card["title"], let anchorID = card["partID"], let group = card["reorderGroup"],
                  let range = question.range(of: title, options: .backwards) else { continue }
            let prefix = question[..<range.lowerBound].trimmingCharacters(in: quotes)
            let suffix = question[range.upperBound...].trimmingCharacters(in: quotes)
            guard clauses.contains(where: prefix.hasSuffix) else { continue }
            let siblings = cards.filter { candidate in
                candidate["partID"] != anchorID && candidate["reorderGroup"] == group && candidate["title"].map(prefix.contains) == true
            }
            guard siblings.count == 1, let targetID = siblings.first?["partID"] else { continue }
            let directions: [(String, [String])] = [("beforePartID", ["之前", "前面"]), ("afterPartID", ["之后", "后面"])]
                + (card["containerKind"] == "column" ? [("beforePartID", ["上方", "上面"]), ("afterPartID", ["下方", "下面"])] : [])
                + (card["containerKind"] == "row" ? [("beforePartID", ["左侧", "左边"]), ("afterPartID", ["右侧", "右边"])] : [])
            for (field, expressions) in directions {
                if let direction = expressions.first(where: suffix.hasPrefix) {
                    guard match == nil else { return nil }
                    match = ["partID": targetID, field: anchorID, "direction": direction]
                }
            }
        }
        return match
    }

    /// A fresh host read checks the version. Only refer back to a definition
    /// the model still has in this conversation, including after compression.
    static func reuseSuppliedDefinition(_ result: String, in messages: [[String: Any]], prefilled: String? = nil) throws -> String {
        guard var row = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any],
              row["ok"] as? Bool == true, let viewID = row["viewID"] as? String,
              let revision = row["layoutRevision"] as? String else { return result }
        let section = row["section"] as? String
        guard section == "layout" && row["requestedIDs"] == nil || row["definitionComplete"] as? Bool == true else { return result }
        let previous = messages.reversed().lazy.compactMap { message -> [String: Any]? in
            guard let content = message["content"] as? String, content.contains(revision) else { return nil }
            let wire: Substring
            if message["role"] as? String == "tool" { wire = content[...] }
            else if content == prefilled, content.hasPrefix(prefilledPrefix) { wire = content.dropFirst(prefilledPrefix.count) }
            else { return nil }
            guard let value = try? JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [String: Any],
                  value["ok"] as? Bool == true, value["viewID"] as? String == viewID,
                  value["layoutRevision"] as? String == revision, value["definitionComplete"] as? Bool == true,
                  value["composition"] is [String: Any] else { return nil }
            return value
        }.first
        guard let previous, let definition = previous["composition"] as? [String: Any] else { return result }
        if section == "layout" {
            guard definition["layout"] is [[String: Any]] else { return result }
            for key in ["items", "nextRead", "nextOffset"] { row.removeValue(forKey: key) }
        } else {
            for key in ["composition", "definitionComplete"] { row.removeValue(forKey: key) }
            for key in ["listAndTableGuide", "tableFieldKeysBySource", "tableSourceOptions", "tableSourceOptionsPartial", "scopedRelationBindings"] {
                guard let old = previous[key], let fresh = row[key],
                      NSDictionary(dictionary: [key: old]).isEqual(to: [key: fresh]) else { continue }
                row.removeValue(forKey: key)
            }
        }
        let path = section == "layout" ? "composition.layout" : "composition"
        row["definitionAlreadySupplied"] = true
        row["reusePath"] = path
        row["message"] = "软件确认仍是已提供的同一版本。使用前面回执中的\(path)和当前layoutRevision继续所需操作。"
        return String(decoding: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), as: UTF8.self)
    }

    static func prefilledDefinition(_ view: ViewDefinition, project: BookProject, snapshot: ReadingQuerySnapshot) throws -> String? {
        let limit = 5_500
        var page = try Self.page(view, request: ReadingComponentDirectoryRequest(viewID: view.id), types: project.types)
        guard page["definitionComplete"] as? Bool == true, try JSONSerialization.data(withJSONObject: page).count <= limit else { return nil }
        try addTableSourceOptions(to: &page, view: view, project: project, snapshot: snapshot, maximumBytes: limit)
        page["ok"] = true
        let encoded = try JSONSerialization.data(withJSONObject: page, options: [.sortedKeys])
        guard encoded.count <= limit else { return nil }
        return prefilledPrefix + String(decoding: encoded, as: UTF8.self)
    }

    public static func page(_ view: ViewDefinition, request: ReadingComponentDirectoryRequest, types: [EntityType] = []) throws -> [String: Any] {
        guard let definition = view.composition, view.rendererID == "reading.composition" else { throw ReadingError.invalid("此视图没有可原位完善的组合定义。") }
        let revision = try ReadingComponentLayout.revision(view)
        func readArguments(_ section: String, offset: Int, pinned: Bool = true) -> [String: Any] {
            var value: [String: Any] = ["viewID": view.id, "section": section, "offset": offset]
            if pinned { value["layoutRevision"] = revision }
            if let ids = request.ids { value["ids"] = ids }
            if request.limit != ReadingComponentDirectoryRequest.maximumPageSize { value["limit"] = request.limit }
            return value
        }
        if let expected = request.layoutRevision, expected != revision {
            let restart = request.section.map { readArguments($0, offset: 0, pinned: false) } ?? ["viewID": view.id]
            throw ReadingToolArgumentError(issues: [["kind": "component_directory", "pathBase": "tool_arguments", "path": "/layoutRevision",
                "reason": "工作台已更新。用readArguments从当前区段首项重读，沿用返回的新版本，旧页不能混用；只需一个条目时可用ids。",
                "currentValue": expected, "expectedValue": revision, "readArguments": restart]], rawArguments: nil)
        }
        var result: [String: Any] = ["viewID": view.id, "title": view.title,
            "layoutRevision": revision, "rootID": definition.rootID, "version": definition.version,
            "counts": ["sources": definition.sources.count, "parts": definition.parts.count, "layout": definition.layout.count],
            "canRestoreLayout": view.previousLayout != nil]
        guard let section = request.section else {
            let data = try JSONEncoder().encode(definition)
            result["listAndTableGuide"] = CompositionSchema.listAndTableGuide
            let complete = data.count <= 12_000
            result["definitionComplete"] = complete
            if complete {
                result["composition"] = try JSONSerialization.jsonObject(with: data)
                let fieldKeys = definition.sources.compactMap { source -> [String: Any]? in
                    guard let keys = CompositionRuntime.tableFields(for: source, types: types) else { return nil }
                    return ["sourceID": source.id, "fieldKeys": Array(keys.prefix(20)), "partial": keys.count > 20]
                }
                if !fieldKeys.isEmpty { result["tableFieldKeysBySource"] = fieldKeys }
            } else {
                result["compositionOmitted"] = true
                result["nextReads"] = ["sources", "parts", "layout"].map { readArguments($0, offset: 0) }
                let layouts = Dictionary(definition.layout.compactMap { node in node.partID.map { ($0, node.id) } },
                                         uniquingKeysWith: { first, _ in first })
                result["panelIndex"] = definition.parts.map { part -> [String: String] in
                    var target = ["partID": part.id, "primitive": part.primitive.rawValue,
                                  "title": String(CompositionLabels.title(for: part, in: definition, types: []).prefix(60)), "sourceID": part.sourceID]
                    target["nodeID"] = layouts[part.id]
                    return target
                }
                result["nextStep"] = "定义较大。只改个别卡片时按panelIndex找ID，按所需区段和ids精读；需要完整区段才用nextReads和nextRead。"
            }
            return result
        }
        let encoder = JSONEncoder()
        let data: Data
        switch section {
        case "sources": data = try encoder.encode(definition.sources)
        case "parts": data = try encoder.encode(definition.parts)
        case "layout": data = try encoder.encode(definition.layout)
        default: throw ReadingError.invalid("这个工作台没有该定义区段。")
        }
        let sectionRows = (try JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        var all = sectionRows
        if let ids = request.ids {
            let indexed = Dictionary(sectionRows.compactMap { row in (row["id"] as? String).map { ($0, row) } },
                                     uniquingKeysWith: { first, _ in first })
            all = ids.compactMap { indexed[$0] }
            result["missingIDs"] = ids.filter { indexed[$0] == nil }
            result["requestedIDs"] = ids
        }
        var rows = Array(all.dropFirst(request.offset).prefix(request.limit))
        result["section"] = section; result["offset"] = request.offset; result["pageLimit"] = request.limit; result["total"] = all.count
        func current() -> [String: Any] {
            var output = result; output["items"] = rows
            let offset = request.offset + rows.count
            output["nextOffset"] = offset < all.count ? offset as Any : NSNull()
            if offset < all.count { output["nextRead"] = readArguments(section, offset: offset) }
            return output
        }
        while !rows.isEmpty, try JSONSerialization.data(withJSONObject: current()).count > 14_000 { rows.removeLast() }
        guard !rows.isEmpty || request.offset >= all.count else { throw ReadingError.invalid("这个定义条目超过单次读取大小，未返回残缺内容；可先使用已有工作台或调整局部布局，不要反复读取同一空页。") }
        return current()
    }

    /// A narrowed table can share selection and filters with its list without
    /// changing the saved source used by other parts.
    static func typedTableSource(_ source: CompositionDataSource, typeIDs: [String],
                                 in definition: CompositionDefinition) -> (source: CompositionDataSource, exists: Bool)? {
        guard source.collection == .objects, !typeIDs.isEmpty,
              source.typeIDs.isEmpty || Set(typeIDs).isSubset(of: source.typeIDs) else { return nil }
        var typed = source
        typed.typeIDs = typeIDs.sorted()
        for existing in definition.sources {
            typed.id = existing.id
            if existing == typed { return (existing, true) }
        }
        guard definition.sources.count < 12, let hash = try? BookImporter.sha256(Data(typed.typeIDs.joined(separator: "\n").utf8)) else { return nil }
        let stem = "\(source.id.prefix(96))-table-\(hash.prefix(12))"
        let used = Set(definition.sources.map(\.id))
        typed.id = stem
        for index in 2...13 where used.contains(typed.id) { typed.id = "\(stem)-\(index)" }
        return (typed, false)
    }

    static func addTableSourceOptions(to page: inout [String: Any], view: ViewDefinition, project: BookProject,
                                      snapshot: ReadingQuerySnapshot, maximumBytes: Int = reuseByteLimit) throws {
        guard let definition = view.composition, snapshot.bookID == project.id, snapshot.sourceHash == project.sourceHash,
              try JSONSerialization.data(withJSONObject: page).count + 300 <= maximumBytes else { return }
        let ids = (page["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
        let sources = definition.sources.filter {
            $0.collection == .objects && $0.relation == .none && $0.typeIDs.isEmpty && (ids?.contains($0.id) ?? true)
        }
        guard !sources.isEmpty else { return }
        let projections: [String: CompositionProjection]
        do { projections = try CompositionRuntime.project(CompositionRuntime.prepare(definition, in: project, sourceSnapshot: snapshot)) }
        catch { try QueryBudget.propagateControl(error); return }
        let types = Dictionary(project.types.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var options = [[String: Any]]()
        let encoder = JSONEncoder()
        for source in sources.prefix(6) {
            guard let projection = projections[source.id] else { continue }
            let counts = Dictionary(grouping: projection.items.compactMap(\.typeID), by: { $0 }).mapValues(\.count)
            let ranked = counts.keys.sorted { (-(counts[$0] ?? 0), $0) < (-(counts[$1] ?? 0), $1) }
            let candidates: [[String: Any]] = try ranked.prefix(4).compactMap { id in
                guard let variant = typedTableSource(source, typeIDs: [id], in: definition),
                      let keys = CompositionRuntime.tableFields(for: variant.source, types: project.types) else { return nil }
                let fields = (types[id]?.fields ?? []).filter { keys.contains("properties." + $0.key) }
                var row: [String: Any] = ["sourceID": variant.source.id, "typeID": id,
                    "typeName": String((types[id]?.name ?? (id == "event" ? "事件" : id)).prefix(80)), "recordsInProjection": counts[id] ?? 0,
                    "fieldKeys": Array(keys.prefix(20)), "fieldsPartial": keys.count > 20,
                    "fieldLabels": fields.prefix(12).map { ["field": "properties." + $0.key, "title": String($0.label.prefix(64))] }]
                if !variant.exists { row["sourceDefinition"] = try JSONSerialization.jsonObject(with: encoder.encode(variant.source)) }
                return row
            }
            var shared: [String: Any]?
            if !projection.partial, (2...8).contains(ranked.count), counts.values.reduce(0, +) == projection.items.count,
               let variant = typedTableSource(source, typeIDs: ranked, in: definition),
               let keys = CompositionRuntime.tableFields(for: variant.source, types: project.types) {
                var choice: [String: Any] = ["sourceID": variant.source.id, "typeIDs": variant.source.typeIDs,
                    "typeCounts": ranked.map { ["typeID": $0, "typeName": String((types[$0]?.name ?? ($0 == "event" ? "事件" : $0)).prefix(80)),
                        "count": counts[$0] ?? 0] as [String: Any] },
                    "fieldKeys": Array(keys.prefix(20)), "fieldsPartial": keys.count > 20]
                if !variant.exists { choice["sourceDefinition"] = try JSONSerialization.jsonObject(with: encoder.encode(variant.source)) }
                shared = choice
            }
            var remaining = candidates
            while !remaining.isEmpty || shared != nil {
                var row: [String: Any] = ["sourceID": source.id, "requiresTypedSource": true,
                    "candidates": remaining, "partial": projection.partial || remaining.count < ranked.count]
                row["sharedColumnsCandidate"] = shared
                var candidate = page
                candidate["tableSourceOptions"] = options + [row]
                candidate["tableSourceOptionsPartial"] = options.count + 1 < sources.count
                if try JSONSerialization.data(withJSONObject: candidate).count <= maximumBytes {
                    options.append(row); page = candidate; break
                }
                if !remaining.isEmpty { remaining.removeLast() } else { shared = nil }
            }
        }
    }

    /// Only include direct, fully admitted relations from the same canonical
    /// read as the layout revision. This directory supplies binding inputs,
    /// without granting passage citations or claiming that an edge is rendered.
    static func addScopedRelationBindings(to page: inout [String: Any], view: ViewDefinition, project: BookProject,
                                           snapshot: ReadingQuerySnapshot, maximumBytes: Int = reuseByteLimit) throws {
        guard view.composition != nil, !project.relations.isEmpty,
              snapshot.bookID == project.id, snapshot.sourceHash == project.sourceHash,
              try JSONSerialization.data(withJSONObject: page).count + 600 <= maximumBytes else { return }
        let admit: (Evidence) -> Bool
        do { admit = try snapshot.savedEvidenceAdmitter(in: project) }
        catch { try QueryBudget.propagateControl(error); return }
        let session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
            project: project, allowsFullIdentity: snapshot.scope == .book, savedEvidenceAdmission: admit)
        guard let scoped = session.scopedKnowledgeProject() else { return }
        try addScopedRelationBindings(to: &page, view: view, scoped: scoped, maximumBytes: maximumBytes)
    }

    static func addScopedRelationBindings(to page: inout [String: Any], view: ViewDefinition, scoped: BookProject, maximumBytes: Int) throws {
        guard let definition = view.composition, !scoped.relations.isEmpty else { return }
        try Task.checkCancellation()
        let variants = try TemporalKnowledgeRuntime.relations(in: scoped, boundary: .all)
        let labels = Set(definition.sources.flatMap { $0.traversal?.labels ?? [] })
        let types = Set(definition.sources.flatMap(\.typeIDs))
        let entityTypes = Dictionary(scoped.entities.map { ($0.id, $0.typeID) }, uniquingKeysWith: { first, _ in first })
        let names = Dictionary((scoped.entities.map { ($0.id, $0.name) } + scoped.events.map { ($0.id, $0.name) }),
                               uniquingKeysWith: { first, _ in first })
        var seen = Set<String>(), prioritized: [[KnowledgeRelation]] = [[], [], []]
        var endpointTotals: [String: Int] = [:]
        for relation in variants.map(\.relation) where seen.insert(relation.id).inserted {
            endpointTotals[relation.fromID, default: 0] += 1
            if relation.toID != relation.fromID { endpointTotals[relation.toID, default: 0] += 1 }
            if labels.contains(relation.label) { prioritized[0].append(relation) }
            else if let from = entityTypes[relation.fromID], let to = entityTypes[relation.toID],
                    from != to, types.contains(from), types.contains(to) { prioritized[1].append(relation) }
            else { prioritized[2].append(relation) }
        }
        guard !seen.isEmpty else { return }
        func directory(_ groups: [[String: Any]], names: [String: String], count: Int) -> [String: Any] {
            ["basis": "current_scoped_saved_relations", "total": seen.count, "returned": count, "partial": count < seen.count, "groups": groups,
             "endpointNames": names,
             "note": "links沿fromID至toID，端点用其ID对应的原名。partial=false已列全。endpointTotals给出各对象的直接关系数，两个方向都计。未列全按objectID补关系，时间和引文按需核对。"]
        }
        var groups: [[String: Any]] = [], indices: [String: Int] = [:], count = 0
        var shownNames: [String: String] = [:]
        for relation in prioritized.joined().prefix(16) {
            guard let fromName = names[relation.fromID], let toName = names[relation.toID] else { continue }
            var next = groups
            let link = ["id": relation.id, "fromID": relation.fromID, "toID": relation.toID]
            if let index = indices[relation.label] {
                next[index]["links"] = (next[index]["links"] as? [[String: String]] ?? []) + [link]
            } else { next.append(["label": relation.label, "links": [link]]) }
            var nextNames = shownNames
            nextNames[relation.fromID] = String(fromName.prefix(100))
            nextNames[relation.toID] = String(toName.prefix(100))
            var candidate = page
            candidate["scopedRelationBindings"] = directory(next, names: nextNames, count: count + 1)
            guard try JSONSerialization.data(withJSONObject: candidate).count <= maximumBytes else { continue }
            indices[relation.label] = indices[relation.label] ?? groups.count
            groups = next; shownNames = nextNames; count += 1
        }
        guard count > 0 else { return }
        let bindings = directory(groups, names: shownNames, count: count)
        page["scopedRelationBindings"] = bindings
        if count < seen.count {
            var detailed = bindings
            detailed["endpointTotals"] = endpointTotals.filter { shownNames[$0.key] != nil }
            var candidate = page
            candidate["scopedRelationBindings"] = detailed
            if try JSONSerialization.data(withJSONObject: candidate).count <= maximumBytes { page = candidate }
        }
    }
}
