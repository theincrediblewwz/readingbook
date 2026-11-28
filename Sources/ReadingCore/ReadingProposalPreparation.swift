import Foundation
import CoreFoundation

/// An uncommitted draft, retained with a real transaction receipt. It is never
/// projected as knowledge, a time extent, a location, or new source authority.
public struct DeferredKnowledgeProposal: Codable, Sendable {
    public var originalArguments: Data
    public var heldCounts: [String: Int]
    public var explanation: String
    public var preservesExisting: Bool? = nil
}

public struct ReadingPreparedProposal: Sendable {
    public var arguments: Data
    public var deferred: DeferredKnowledgeProposal?
    var originalRowIndices: [String: [Int]] = [:]

    func hostArguments(from original: Data, verified: Data) throws -> Data {
        guard deferred != nil else { return verified }
        guard deferred?.preservesExisting == true,
              var root = try JSONSerialization.jsonObject(with: original) as? [String: Any],
              var batch = root["batch"] as? [String: Any], var full = batch["knowledge"] as? [String: Any],
              let checked = try JSONSerialization.jsonObject(with: verified) as? [String: Any],
              let verifiedBatch = checked["batch"] as? [String: Any], let selected = verifiedBatch["knowledge"] as? [String: Any] else { return original }
        for (key, value) in selected {
            guard let indices = originalRowIndices[key], let rows = value as? [Any], var before = full[key] as? [Any] else {
                full[key] = value
                continue
            }
            for (index, row) in zip(indices, rows) { before[index] = row }
            full[key] = before
        }
        batch["knowledge"] = full; root["batch"] = batch
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    func originalPaths(_ issues: [[String: Any]]) -> [[String: Any]] {
        guard !originalRowIndices.isEmpty else { return issues }
        func path(_ value: String) -> String {
            for (field, indices) in originalRowIndices {
                let pointer = "/batch/knowledge/\(field)/", display = "$.batch.knowledge.\(field)["
                guard let prefix = [pointer, display].first(where: { value.hasPrefix($0) }) else { continue }
                let tail = value.dropFirst(prefix.count)
                let digits = tail.prefix(while: \.isNumber)
                if let index = Int(digits), indices.indices.contains(index) {
                    return prefix + String(indices[index]) + tail.dropFirst(digits.count)
                }
            }
            return value
        }
        return issues.map { issue in
            var row = issue
            if let value = row["path"] as? String { row["path"] = path(value) }
            if let value = row["conflictingPath"] as? String { row["conflictingPath"] = path(value) }
            if let verified = row["verifiedDatePaths"] as? [String] { row["verifiedDatePaths"] = verified.map(path) }
            if let edits = row["suggestedEdits"] as? [[String: Any]] {
                row["suggestedEdits"] = edits.map { edit in
                    var value = edit
                    for key in ["path", "from"] {
                        if let target = value[key] as? String { value[key] = path(target) }
                    }
                    return value
                }
            }
            return row
        }
    }
}

public enum ReadingProposalPreparation {
    /// The wire form can declare a new record beside its ID. The storage
    /// transaction still uses its existing explicit ID lists and validation.
    static func declaredCreations(name: String, in root: [String: Any]) throws -> (arguments: [String: Any], count: Int) {
        guard ReadingProposalTools.group(for: name) != nil else { return (root, 0) }
        var batch = root["batch"] as? [String: Any]
        let wrapped = batch != nil
        guard var knowledge = wrapped ? batch?["knowledge"] as? [String: Any]
                : name == "knowledge_changes_propose" ? root : nil else { return (root, 0) }
        var count = 0
        let base = wrapped ? "/batch/knowledge" : ""
        for (section, declaration) in [("types", "newTypeIDs"), ("entities", "newEntityIDs"),
                                       ("events", "newEventIDs"), ("relations", "newRelationIDs")] {
            guard var records = knowledge[section] as? [Any] else { continue }
            var ids = knowledge[declaration] as? [String] ?? []
            var known = Set(ids)
            for index in records.indices {
                guard var row = records[index] as? [String: Any], let choice = row.removeValue(forKey: "create") else { continue }
                let path = "\(base)/\(section)/\(index)"
                func issue(_ field: String, _ reason: String) -> ReadingToolArgumentError {
                    .init(issues: [["kind": "proposal_shape", "path": field, "pathBase": "tool_arguments", "reason": reason]], rawArguments: nil)
                }
                guard let flag = choice as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
                    throw issue(path + "/create", "新增记录填布尔值true。沿用已保存ID时省略create。")
                }
                guard let id = row["id"] as? String, (try? ControlledChangeCoding.requireID(id)) != nil else {
                    throw issue(path + "/id", "请填本批唯一的临时ID，或沿用已保存的真实ID。")
                }
                if flag.boolValue {
                    guard knowledge[declaration] == nil || knowledge[declaration] is [String] else {
                        throw issue(base + "/" + declaration, "已有新增编号清单须为字符串数组。若每条新增记录已标注create:true，可移除此旧格式字段。")
                    }
                    if known.insert(id).inserted { ids.append(id) }
                } else if known.contains(id) {
                    throw issue(path + "/create", "这条记录在新增编号清单中。请确认是否新增，再统一两处声明。")
                }
                records[index] = row
                count += 1
            }
            knowledge[section] = records
            if !ids.isEmpty { knowledge[declaration] = ids }
        }
        guard count > 0 else { return (root, 0) }
        if !wrapped { return (knowledge, count) }
        batch?["knowledge"] = knowledge
        var result = root
        result["batch"] = batch
        return (result, count)
    }

    /// Within a proposal, two references can expand to the exact same
    /// quotation. Preserve the first occurrence and the original ordering.
    static func normalizeRecords(in data: Data, name: String) throws -> (data: Data, duplicates: Int, wrapped: Int, redundantTitles: Int) {
        guard name == "knowledge_changes_propose",
              var outer = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (data, 0, 0, 0) }
        var batch = outer["batch"] as? [String: Any] ?? outer
        var knowledge = batch["knowledge"] as? [String: Any] ?? batch
        var duplicates = 0, wrapped = 0, redundantTitles = 0
        for key in ["entities", "events", "relations"] {
            guard var rows = knowledge[key] as? [[String: Any]] else { continue }
            for index in rows.indices {
                if key == "events", let title = rows[index]["title"] as? String,
                   let name = rows[index]["name"] as? String, title.utf8.elementsEqual(name.utf8) {
                    rows[index].removeValue(forKey: "title")
                    redundantTitles += 1
                }
                if let single = rows[index]["evidence"] as? [String: String], Set(single.keys) == ["unitID", "quote"] {
                    rows[index]["evidence"] = [single]
                    wrapped += 1
                }
                guard let items = rows[index]["evidence"] as? [[String: Any]] else { continue }
                var seen = Set<Data>()
                let kept = try items.filter {
                    try seen.insert(JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys])).inserted
                }
                duplicates += items.count - kept.count
                rows[index]["evidence"] = kept
            }
            knowledge[key] = rows
        }
        guard duplicates > 0 || wrapped > 0 || redundantTitles > 0 else { return (data, 0, 0, 0) }
        if batch["knowledge"] != nil { batch["knowledge"] = knowledge } else { batch = knowledge }
        if outer["batch"] != nil { outer["batch"] = batch } else { outer = batch }
        return (try JSONSerialization.data(withJSONObject: outer, options: [.sortedKeys]), duplicates, wrapped, redundantTitles)
    }

    /// Splitting is an explicit request, not automatic error recovery. Only a
    /// knowledge-only envelope can separate facts from optional presentation
    /// metadata; cross-group transactions must retain all their dependencies.
    public static func prepare(name: String, arguments originalData: Data) throws -> ReadingPreparedProposal {
        guard originalData.count <= 262_144,
              let input = try JSONSerialization.jsonObject(with: originalData) as? [String: Any] else {
            throw ReadingError.invalid("变更提案须为小于256 KiB的JSON对象。")
        }
        let normalized = try declaredCreations(name: name, in: input)
        var root = normalized.arguments
        let flags = ["saveCoreOnly", "saveNewOnly"].compactMap { key in root.removeValue(forKey: key).map { (key, $0) } }
        guard !flags.isEmpty else {
            let canonical = normalized.count == 0 ? originalData : try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
            return ReadingPreparedProposal(arguments: canonical, deferred: nil)
        }
        var active: [String] = []
        for (key, requested) in flags {
            guard let boolean = requested as? NSNumber, CFGetTypeID(boolean) == CFBooleanGetTypeID() else {
                throw ReadingToolArgumentError(issues: [["kind": "proposal_shape", "path": "/" + key, "pathBase": "tool_arguments",
                    "reason": "填写布尔值，或省略该字段。"]], rawArguments: nil)
            }
            if boolean.boolValue { active.append(key) }
        }
        if active.count > 1 {
            throw ReadingToolArgumentError(issues: [["kind": "proposal_shape", "path": "/saveNewOnly", "pathBase": "tool_arguments",
                "reason": "只选一种保存策略。先存新增用saveNewOnly；暂缓时间、坐标等附加资料用saveCoreOnly。"]], rawArguments: nil)
        }
        let original = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        guard let strategy = active.first else { return ReadingPreparedProposal(arguments: original, deferred: nil) }
        guard name == "knowledge_changes_propose", Set(root.keys) == ["batch"],
              var batch = root["batch"] as? [String: Any], Set(batch.keys) == ["knowledge"],
              var knowledge = batch["knowledge"] as? [String: Any] else {
            throw ReadingError.invalid("这项分批保存策略适用于单独的知识提案；有跨组依赖时按整批提交。")
        }
        try ReadingProposalShape.validate(batch, wrapped: true)
        if strategy == "saveNewOnly" {
            return try prepareAdditions(knowledge, retaining: original, name: name)
        }
        var counts = [String: Int]()
        if var entities = knowledge["entities"] as? [[String: Any]] {
            for index in entities.indices {
                if entities[index]["latitude"] != nil || entities[index]["longitude"] != nil {
                    counts["coordinates", default: 0] += 1
                    entities[index].removeValue(forKey: "latitude")
                    entities[index].removeValue(forKey: "longitude")
                }
            }
            knowledge["entities"] = entities
        }
        for key in ["eventPlaceLinks", "presences", "participations", "eventMetadata", "relationMetadata", "layers", "alignments"] {
            if let rows = knowledge[key] as? [Any], !rows.isEmpty {
                counts[key] = rows.count
                knowledge.removeValue(forKey: key)
            }
        }
        guard !counts.isEmpty else { throw ReadingError.invalid("本批没有可暂缓的附加资料，请按原提案校验，不必拆分。") }
        batch["knowledge"] = knowledge; root["batch"] = batch
        let core = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        _ = try ReadingProposalTools.decode(name: name, arguments: core)
        return ReadingPreparedProposal(arguments: core, deferred: .init(originalArguments: original, heldCounts: counts,
            explanation: "明确选择先保存基础资料；位置、时间和阅读附加内容的完整原稿随回执保留，尚未成为有效资料。补齐后须重新校验，沿用本次回执的真实ID。"))
    }

    private static func prepareAdditions(_ knowledge: [String: Any], retaining original: Data, name: String) throws -> ReadingPreparedProposal {
        // Decode the whole saved draft so malformed or unknown fields are not
        // silently discarded while extracting the separately requested writes.
        let draft = try ReadingProposalTools.decode(name: name, arguments: original)
        guard let changes = draft.knowledge else { throw ReadingError.invalid("缺少知识提案。") }
        var additions = knowledge, counts: [String: Int] = [:], keptIndices: [String: [Int]] = [:]
        let records = [("types", "id", changes.newTypeIDs), ("entities", "id", changes.newEntityIDs),
            ("events", "id", changes.newEventIDs), ("relations", "id", changes.newRelationIDs),
            ("eventMetadata", "eventID", changes.newEventIDs), ("relationMetadata", "relationID", changes.newRelationIDs)]
        let retainedKeys = Set(records.map { $0.0 } + ["newTypeIDs", "newEntityIDs", "newEventIDs", "newRelationIDs",
            "anchors", "presences", "participations"])
        for (section, identity, ids) in records {
            guard let rows = knowledge[section] as? [[String: Any]] else { continue }
            let newIDs = Set(ids ?? [])
            let indices = rows.indices.filter { (rows[$0][identity] as? String).map(newIDs.contains) == true }
            let retained = indices.map { rows[$0] }
            keptIndices[section] = indices
            additions[section] = retained.isEmpty ? nil : retained
            if retained.count != rows.count { counts[section] = rows.count - retained.count }
        }
        for key in knowledge.keys where !retainedKeys.contains(key) {
            if let rows = knowledge[key] as? [Any], !rows.isEmpty { counts[key] = rows.count }
            additions.removeValue(forKey: key)
        }
        let arguments = try JSONSerialization.data(withJSONObject: ["batch": ["knowledge": additions]], options: [.sortedKeys])
        let decoded = try ReadingProposalTools.decode(name: name, arguments: arguments)
        guard let retained = decoded.knowledge, [retained.newTypeIDs, retained.newEntityIDs, retained.newEventIDs, retained.newRelationIDs]
            .contains(where: { $0?.isEmpty == false }) else {
            throw ReadingToolArgumentError(issues: [["kind": "proposal_shape", "path": "/saveNewOnly", "pathBase": "tool_arguments",
                "reason": "当前没有用new*IDs明确声明的新增记录。按原问题填写新增，或移除此字段申请审阅已有资料的修改。"]], rawArguments: nil)
        }
        return ReadingPreparedProposal(arguments: arguments, deferred: .init(originalArguments: original, heldCounts: counts,
            explanation: "本次只保存通过核验的新增资料。其余改动随回执保留，后续可独立审阅；已取得的新ID可继续使用。",
            preservesExisting: true), originalRowIndices: keptIndices)
    }
}

struct ReadingProposalPreflightError: LocalizedError {
    var issues: [[String: Any]]
    var underlying: Error?
    var errorDescription: String? { "提案有多处字段需要核对，请按preflightIssues一起修正；整批未保存。也可明确选择saveCoreOnly先保存基础资料并保留待补原稿。" }
}

extension ReadingQuerySession {
    func preflightSourceReferences(in data: Data, restoringPDFQuotes: Bool = false) throws -> (data: Data, restored: Int) {
        do { return try resolveProposalSourceReferences(in: data, restoringPDFQuotes: restoringPDFQuotes) }
        catch let error as ReadingSourceReferenceError {
            let independent = try proposalEntityIssues(in: data) + proposalSpatialIssues(in: data) + ((try? temporalFormIssues(in: data)) ?? [])
            guard !independent.isEmpty else { throw error }
            throw ReadingProposalPreflightError(issues: Array((error.issues + independent).prefix(48)), underlying: error)
        }
    }

    /// Collect independent inexpensive checks before calling the write host.
    /// Keep the existing complete validation as the final authority.
    func preflightProposal(name: String, data: Data) throws -> Data {
        do { try ReadingProposalShape.validateReferences(name: name, data: data) }
        catch var shape as ReadingProposalShapeError {
            guard name == "knowledge_changes_propose", !shape.suggestedEdits.isEmpty,
                  shape.issues.contains(where: { $0["path"]?.contains("/inferredDate/") == true }) else { throw shape }
            // An unambiguous relocation can be checked locally in the same
            // receipt. The original draft is kept until the model submits it.
            let draft = ReadingToolDraft(tool: name, arguments: data)
            if let preview = try? draft.applying(["draftID": draft.id, "edits": shape.suggestedEdits]),
               let projected = try? JSONSerialization.data(withJSONObject: preview, options: [.sortedKeys]),
               (try? ReadingProposalShape.validateReferences(name: name, data: projected)) != nil {
                let resolved = (try? resolveTemporalSourceSpans(in: projected)) ?? projected
                var issues = try temporalFormIssues(in: resolved)
                do { try validateProposal(name: name, data: resolved) }
                catch {
                    try QueryBudget.propagateControl(error)
                    issues += Self.preflightIssues(error)
                }
                shape.relatedDateIssues = Array(issues.prefix(16))
            }
            throw shape
        }
        var issues = try proposalWorkflowLayerIssues(in: data)
        issues += try proposalEntityIssues(in: data) + proposalSpatialIssues(in: data)
        var resolved = data
        var firstError: Error?
        do { resolved = try resolveTemporalSourceSpans(in: data) }
        catch { firstError = error; issues += Self.preflightIssues(error) }
        // A failed span must not hide errors in the other time rows.
        if let more = try? temporalFormIssues(in: resolved) { issues += more }
        do { try validateProposal(name: name, data: resolved) }
        catch {
            if firstError == nil { firstError = error }
            issues += Self.preflightIssues(error)
        }
        func issueKey(_ issue: [String: Any]) -> String {
            String(describing: issue["path"] ?? "") + "|" + String(describing: issue["reason"] ?? "")
        }
        var seen = Set<String>()
        issues = issues.filter {
            seen.insert(issueKey($0)).inserted
        }
        if !issues.isEmpty {
            // Keep established error fields when they already describe every
            // issue; aggregate only when an independent check adds information.
            if let firstError, Set(Self.preflightIssues(firstError).map(issueKey)) == Set(issues.map(issueKey)) {
                throw firstError
            }
            throw ReadingProposalPreflightError(issues: Array(issues.prefix(48)), underlying: firstError)
        }
        if let firstError { throw firstError }
        return resolved
    }

    private func proposalWorkflowLayerIssues(in data: Data) throws -> [[String: Any]] {
        guard let project, let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let knowledge = (root["batch"] as? [String: Any])?["knowledge"] as? [String: Any] else { return [] }
        let fields = ["layers", "alignments"].filter { !(knowledge[$0] as? [Any] ?? []).isEmpty }
        guard !fields.isEmpty else { return [] }
        do { try ReadingLedger.requireComplete(unitIDs: Set(snapshot.unitIDs), in: project); return [] }
        catch { try QueryBudget.propagateControl(error) }
        return fields.map { field in
            let path = "/batch/knowledge/" + field
            return ["path": path, "pathBase": "tool_arguments",
                "reason": "该阅读层须由逐段阅读流程产生。source_read只传正文，继续读同一页不会补齐回执。通过tool_draft_repair暂移除此字段即可提交其余资料，已有的日期、位置、事件和行动不必重做。",
                "suggestedEdit": ["operation": "remove", "path": path]]
        }
    }

    static func preflightIssues(_ error: Error) -> [[String: Any]] {
        if let value = error as? ReadingProposalPreflightError { return value.issues }
        if let value = error as? ReadingToolArgumentError { return value.issues }
        if let value = error as? ReadingProposalTemporalError {
            return value.issues + value.metadataIssues.map { $0.mapValues { $0 as Any } }
        }
        if let value = error as? ReadingProposalEvidenceError { return value.issues.map { $0.mapValues { $0 as Any } } }
        if let value = error as? ReadingProposalMetadataError { return value.issues.map { $0.mapValues { $0 as Any } } }
        if let value = error as? ReadingProposalReferenceError { return value.receiptIssues }
        return []
    }

    private func proposalSpatialIssues(in data: Data) -> [[String: Any]] {
        guard let scoped = scopedKnowledgeProject(),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let batch = raw["batch"] as? [String: Any] ?? raw
        let knowledge = batch["knowledge"] as? [String: Any] ?? batch
        let path = (raw["batch"] == nil ? "$" : "$.batch") + (batch["knowledge"] == nil ? "" : ".knowledge")
        // Only frozen, admitted objects may be named in diagnostic feedback.
        // New objects are supplied by this proposal, not by a wider book read.
        var types = Dictionary(scoped.entities.map { ($0.id, $0.typeID) }, uniquingKeysWith: { first, _ in first })
        let newEntities = Set(knowledge["newEntityIDs"] as? [String] ?? [])
        for entity in knowledge["entities"] as? [[String: Any]] ?? [] {
            if let id = entity["id"] as? String, let type = entity["typeID"] as? String,
               types[id] != nil || newEntities.contains(id) { types[id] = type }
        }
        var endpoints = Dictionary(scoped.relations.filter { types[$0.fromID] != nil && types[$0.toID] != nil }
            .map { ($0.id, [$0.fromID, $0.toID]) }, uniquingKeysWith: { first, _ in first })
        let newRelations = Set(knowledge["newRelationIDs"] as? [String] ?? [])
        for relation in knowledge["relations"] as? [[String: Any]] ?? [] {
            if let id = relation["id"] as? String, endpoints[id] != nil || newRelations.contains(id),
               let from = relation["fromID"] as? String, let to = relation["toID"] as? String,
               types[from] != nil, types[to] != nil { endpoints[id] = [from, to] }
        }
        let newTypeIDs = Set(knowledge["newTypeIDs"] as? [String] ?? [])
        let proposedTypes = (knowledge["types"] as? [[String: Any]] ?? []).compactMap { row -> EntityType? in
            guard let id = row["id"] as? String, newTypeIDs.contains(id),
                  let bytes = try? JSONSerialization.data(withJSONObject: row) else { return nil }
            return try? JSONDecoder().decode(EntityType.self, from: bytes)
        }
        let locations = TemporalKnowledgeRuntime.declaredLocationTypeIDs(in: scoped, adding: proposedTypes)
        var declaredPlaces = TemporalKnowledgeRuntime.locationEntityIDs(in: scoped)
        let eventIDs = Set(scoped.events.map(\.id)).union(knowledge["newEventIDs"] as? [String] ?? [])
        for event in knowledge["events"] as? [[String: Any]] ?? [] {
            if let id = event["id"] as? String, eventIDs.contains(id) {
                declaredPlaces.formUnion((event["placeIDs"] as? [String] ?? []).filter { types[$0] != nil })
            }
        }
        var issues = [[String: Any]]()
        let areaRows = (knowledge["eventMetadata"] as? [[String: Any]] ?? []).enumerated().compactMap { index, row in
            (row["area"] as? [String: Any]).map { (index, $0) }
        }
        if !areaRows.isEmpty {
            var coordinates: [String: SpatialCoordinate] = [:]
            for entity in scoped.entities {
                if let latitude = entity.latitude, let longitude = entity.longitude {
                    coordinates[entity.id] = .init(latitude: latitude, longitude: longitude)
                }
            }
            for entity in knowledge["entities"] as? [[String: Any]] ?? [] {
                if let id = entity["id"] as? String, types[id] != nil, coordinates[id] == nil,
                   let latitude = entity["latitude"] as? Double, let longitude = entity["longitude"] as? Double {
                    coordinates[id] = .init(latitude: latitude, longitude: longitude)
                }
            }
            let pointer = (raw["batch"] == nil ? "" : "/batch") + (batch["knowledge"] == nil ? "" : "/knowledge")
            for (index, area) in areaRows {
                guard let ids = area["placeIDs"] as? [String] else { continue }
                let ring = ids.compactMap { coordinates[$0] }
                let field = pointer + "/eventMetadata/\(index)/area/placeIDs"
                if !(3...16).contains(ids.count) || Set(ids).count != ids.count {
                    issues.append(["path": field, "pathBase": "tool_arguments", "reason": "沿外圈写3–16个不同地点的ID，首尾不用重复。"])
                } else if ids.allSatisfy({ types[$0] != nil }), ring.count != ids.count {
                    issues.append(["path": field, "pathBase": "tool_arguments", "missingCoordinates": ids.filter { coordinates[$0] == nil },
                                   "reason": "这些地点缺参考坐标。只在能确定参考位置时补坐标；否则保留原文或已有路线。"])
                } else if ring.count == ids.count, SpatialAreaGeometry.labelCoordinate(ring) == nil {
                    issues.append(["path": field, "pathBase": "tool_arguments", "reason": "地点构成的外圈交叉或接近一条线。按实际地理外圈顺序排列，避免交叉；不能围成范围时保留路线。"])
                } else { declaredPlaces.formUnion(ids) }
            }
        }
        for (index, row) in (knowledge["presences"] as? [[String: Any]] ?? []).enumerated() {
            guard let placeID = row["placeID"] as? String, types[placeID] != nil,
                  !locations.contains(types[placeID] ?? ""), !declaredPlaces.contains(placeID) else { continue }
            issues.append(["path": path + ".presences[\(index)].placeID", "value": placeID,
                "reason": "此对象尚未在本次已存事件placeIDs或地点类型中声明为地点。若原文确有依据，可在对应事件补充placeIDs并保留原ID和已有内容；否则明确暂缓这条新增出现记录，保留其他有效修正。不要把人物当地点，也不必重生成整份资料。"])
        }
        for (index, row) in (knowledge["relationMetadata"] as? [[String: Any]] ?? []).enumerated() {
            guard let spatial = row["spatial"] as? [String: Any] else { continue }
            let prefix = path + ".relationMetadata[\(index)]"
            guard let id = row["relationID"] as? String, let ends = endpoints[id] else {
                issues.append(["path": prefix + ".relationID", "reason": "地图行动须引用本次范围内已有关系，或本批明确新增的关系；未读取范围外的起止地点。"])
                continue
            }
            let via = spatial["viaPlaceIDs"] as? [String] ?? []
            let places = [ends[0]] + via + [ends[1]]
            let invalidPlaces = places.filter { !locations.contains(types[$0] ?? "") && !declaredPlaces.contains($0) }
            if !invalidPlaces.isEmpty {
                issues.append(["path": prefix + ".spatial", "relationID": id, "fromID": ends[0], "toID": ends[1],
                    "invalidPlaceIDs": invalidPlaces, "reason": "路线起止和途经点须为地点实体；人物与部队填写actorIDs，不可充当地点。"])
            }
            var seen = Set<String>()
            for (offset, place) in places.enumerated() where !seen.insert(place).inserted {
                issues.append(["path": prefix + ".spatial" + (offset <= via.count ? ".viaPlaceIDs[\(offset - 1)]" : ""),
                    "relationID": id, "fromID": ends[0], "toID": ends[1], "repeatedPlaceID": place,
                    "reason": "此地点与路线前面的地点重复。起点、途经点、终点须互不重复；同地火攻或伏击保留事件标记即可，可移除此条spatial，勿删除原事件或编造另一地点。"])
            }
        }
        return issues
    }

    private func proposalEntityIssues(in data: Data) throws -> [[String: Any]] {
        guard let project, let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let batch = raw["batch"] as? [String: Any] ?? raw
        let knowledge = batch["knowledge"] as? [String: Any] ?? batch
        let path = (raw["batch"] == nil ? "$" : "$.batch") + (batch["knowledge"] == nil ? "" : ".knowledge")
        let pointer = (raw["batch"] == nil ? "" : "/batch") + (batch["knowledge"] == nil ? "" : "/knowledge")
        let newIDs = Set(knowledge["newEntityIDs"] as? [String] ?? [])
        var types = Dictionary(project.types.map { ($0.id, Set($0.fields.map(\.key))) }, uniquingKeysWith: { first, _ in first })
        for row in knowledge["types"] as? [[String: Any]] ?? [] {
            if let id = row["id"] as? String {
                types[id] = Set((row["fields"] as? [[String: Any]] ?? []).compactMap { $0["key"] as? String })
            }
        }
        var issues = [[String: Any]](), names: [KnowledgeIdentityIndex.DraftName] = []
        for (index, row) in (knowledge["entities"] as? [[String: Any]] ?? []).enumerated() {
            let prefix = path + ".entities[\(index)]"
            for (field, limit) in [("latitude", 90.0), ("longitude", 180.0)] {
                guard let rawValue = row[field] else { continue }
                guard let number = rawValue as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue.isFinite, abs(number.doubleValue) <= limit else {
                    issues.append(["path": prefix + "." + field, "value": rawValue,
                        "reason": field == "latitude" ? "纬度须为-90至90的数值。请核对经纬度顺序，不会自动交换；不确定可先不填写。" : "经度须为-180至180的数值。请核对地理依据，不会自动修正；不确定可先不填写。"])
                    continue
                }
            }
            if let typeID = row["typeID"] as? String {
                if let id = row["id"] as? String, newIDs.contains(id) {
                    let base = pointer + "/entities/\(index)"
                    if let name = row["name"] as? String {
                        names.append(.init(typeID: typeID, objectID: id, text: name, path: base + "/name"))
                    }
                    for (aliasIndex, alias) in (row["aliases"] as? [String] ?? []).enumerated() {
                        names.append(.init(typeID: typeID, objectID: id, text: alias, path: base + "/aliases/\(aliasIndex)"))
                    }
                }
                if let fields = types[typeID], let properties = row["properties"] as? [String: Any] {
                    for key in Set(properties.keys).subtracting(fields).sorted().prefix(8) {
                        issues.append(["path": prefix + ".properties." + key, "reason": "此类型没有这个字段；请使用已定义的fields.key，说明文字可放summary。"])
                    }
                } else if types[typeID] == nil {
                    issues.append(["path": prefix + ".typeID", "value": typeID, "reason": "类型ID不存在。请复用本书类型，或在该条types记录填create:true后引用它的临时ID。"])
                }
            }
        }
        return issues + (try KnowledgeIdentityIndex.draftConflicts(names))
    }
}
