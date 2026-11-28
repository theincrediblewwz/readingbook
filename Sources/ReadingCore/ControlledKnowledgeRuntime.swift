import Foundation

struct ControlledIdentityMap {
    var values: [String: String] = [:]
    let operationID: String
    let existingIDs: Set<String>
    init(operationID: String, project: BookProject) {
        self.operationID = operationID
        existingIDs = Set(project.types.map(\.id) + project.entities.map(\.id) + project.events.map(\.id) + project.relations.map(\.id)
            + project.documents.map(\.id) + project.nodes.map(\.id) + project.edges.map(\.id) + (project.graphGroups ?? []).map(\.id)
            + (project.temporalKnowledge?.anchors ?? []).map(\.id) + (project.readingExperience?.anchors ?? []).map(\.id))
    }
    mutating func register(_ clientID: String, kind: String, hostID: String? = nil) throws {
        try ControlledChangeCoding.requireID(clientID)
        guard values[clientID] == nil, !existingIDs.contains(clientID), values.count < 512 else { throw ControlledChangeError.invalid("客户端 ID 重复、与既有对象混淆或批次过大：\(clientID)") }
        let generated = try hostID ?? ("w-" + String(BookImporter.sha256(Data("\(operationID)|\(kind)|\(clientID)".utf8)).prefix(40)))
        values[clientID] = generated
    }
    func resolve(_ id: String) -> String { values[id] ?? id }
}

public enum ControlledKnowledgeRuntime {
    /// Automatic reading uses this pure transaction. The host supplies a stable
    /// operation ID; model arguments cannot disable receipts or choose authority.
    @discardableResult public static func apply(_ changes: ControlledKnowledgeChanges, to project: inout BookProject, allowedUnitIDs: Set<String>, operationID: String) throws -> [String: String] {
        try ControlledChangeCoding.requireID(operationID)
        try SmartReadingRuntime.requireAnalysisAuthority(unitIDs: allowedUnitIDs, in: project)
        var identity = ControlledIdentityMap(operationID: operationID, project: project), candidate = project
        try apply(changes, to: &candidate, allowedUnitIDs: allowedUnitIDs, requiresReceipts: true, identity: &identity)
        project = candidate
        return identity.values
    }

    static func apply(_ changes: ControlledKnowledgeChanges, to project: inout BookProject, allowedUnitIDs: Set<String>, requiresReceipts: Bool, identity: inout ControlledIdentityMap) throws {
        let userEditsBaseline = project
        guard !allowedUnitIDs.isEmpty, allowedUnitIDs.isSubset(of: Set(project.units.map(\.id))), try ControlledChangeCoding.data(changes).count <= 262_144 else { throw ControlledChangeError.invalid("知识批次须有获准原文，且不能超过256 KiB。") }
        if requiresReceipts { try SmartReadingRuntime.requireAnalysisAuthority(unitIDs: allowedUnitIDs, in: project) }
        let counts = [(changes.types ?? []).count, (changes.entities ?? []).count, (changes.events ?? []).count, (changes.relations ?? []).count,
                      (changes.anchors ?? []).count, (changes.presences ?? []).count, (changes.participations ?? []).count, (changes.eventMetadata ?? []).count,
                      (changes.relationMetadata ?? []).count, (changes.layers ?? []).count, (changes.alignments ?? []).count,
                      (changes.eventPlaceLinks ?? []).count]
        guard counts.allSatisfy({ $0 <= 128 }), counts.reduce(0, +) <= 256 else { throw ControlledChangeError.invalid("单个知识批次最多256项，每类最多128项。") }
        let metadataIDs = (changes.eventMetadata ?? []).map(\.eventID)
        guard Set(metadataIDs).count == metadataIDs.count else { throw ControlledChangeError.invalid("eventMetadata中每个eventID只能提交一条。") }
        func registerNew(_ ids: [String]?, records: [String], existing: Set<String>, kind: String, map: inout ControlledIdentityMap) throws {
            let new = ids ?? []
            guard Set(records).count == records.count, Set(new).count == new.count, Set(new).isSubset(of: Set(records)), Set(new).isDisjoint(with: existing) else { throw ControlledChangeError.invalid("新增 ID 清单重复、越界或试图覆盖既有对象。") }
            for id in records { try ControlledChangeCoding.requireID(id); guard new.contains(id) || existing.contains(id) else { throw ControlledChangeError.invalid("未知对象须显式列入新增 ID 清单：\(id)") } }
            for id in new { try map.register(id, kind: kind) }
        }
        try registerNew(changes.newTypeIDs, records: (changes.types ?? []).map(\.id), existing: Set(project.types.map(\.id)), kind: "type", map: &identity)
        try registerNew(changes.newEntityIDs, records: (changes.entities ?? []).map(\.id), existing: Set(project.entities.map(\.id)), kind: "entity", map: &identity)
        try registerNew(changes.newEventIDs, records: (changes.events ?? []).map(\.id), existing: Set(project.events.map(\.id)), kind: "event", map: &identity)
        try registerNew(changes.newRelationIDs, records: (changes.relations ?? []).map(\.id), existing: Set(project.relations.map(\.id)), kind: "relation", map: &identity)
        let units = Dictionary(project.units.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let links = changes.eventPlaceLinks, !links.isEmpty {
            guard Set(links.map(\.eventID)).isDisjoint(with: (changes.events ?? []).map(\.id)) else {
                throw ControlledChangeError.invalid("同一事件请只用eventPlaceLinks补地点，或提交完整events记录。")
            }
            let issues = ReadingEventPlaceLinks.issues(links, in: project, admits: { proof in
                allowedUnitIDs.contains(proof.unitID) && units[proof.unitID].map { SourceTextLiteral.contains(proof.quote, in: $0.text) } == true
            }, path: "/batch/knowledge/eventPlaceLinks")
            if !issues.isEmpty { throw ReadingToolArgumentError(issues: issues, rawArguments: nil) }
            for link in links {
                if let index = project.events.firstIndex(where: { $0.id == link.eventID }) {
                    project.events[index].placeIDs = union(project.events[index].placeIDs, link.placeIDs)
                }
            }
        }
        func evidence(_ values: [Evidence]) throws {
            guard !values.isEmpty, values.count <= 64, Set(values).count == values.count else { throw ControlledChangeError.invalid("知识事实须有不重复的原文证据。") }
            for value in values {
                guard allowedUnitIDs.contains(value.unitID), let unit = units[value.unitID], !value.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      unit.text.range(of: value.quote, options: .literal) != nil else { throw ControlledChangeError.denied("知识证据超出获准原文或不能精确匹配。") }
            }
        }
        for var type in changes.types ?? [] {
            type.id = identity.resolve(type.id)
            try ControlledChangeCoding.text(type.name, maximum: 1600)
            guard type.fields.count <= 64, Set(type.fields.map(\.key)).count == type.fields.count else { throw ControlledChangeError.invalid("类型字段重复或过多。") }
            for field in type.fields { try ControlledChangeCoding.requireID(field.key); try ControlledChangeCoding.text(field.label, maximum: 1600) }
            if let old = project.types.first(where: { $0.id == type.id }) { guard old == type else { throw ControlledChangeError.conflict("不能覆盖已有类型定义。") } }
            else { project.types.append(type) }
        }
        for var entity in changes.entities ?? [] {
            entity.id = identity.resolve(entity.id); entity.typeID = identity.resolve(entity.typeID)
            guard let type = project.types.first(where: { $0.id == entity.typeID }), entity.properties.count <= 64,
                  Set(entity.properties.keys).isSubset(of: Set(type.fields.map(\.key))), entity.aliases.count <= 64,
                  (entity.latitude == nil) == (entity.longitude == nil), entity.latitude.map({ $0.isFinite && (-90...90).contains($0) }) ?? true,
                  entity.longitude.map({ $0.isFinite && (-180...180).contains($0) }) ?? true else { throw ControlledChangeError.invalid("实体类型、字段或坐标不合法。") }
            try ControlledChangeCoding.text(entity.name, maximum: 1600); try ControlledChangeCoding.text(entity.summary, maximum: 131_072, empty: true)
            try evidence(entity.evidence)
            if let index = project.entities.firstIndex(where: { $0.id == entity.id }) {
                var old = project.entities[index]
                if KnowledgeUserEditsRuntime.locked("typeID", id: entity.id, kind: .entity, in: project) { entity.typeID = old.typeID }
                if KnowledgeUserEditsRuntime.locked("latitude", id: entity.id, kind: .entity, in: project) { entity.latitude = old.latitude }
                if KnowledgeUserEditsRuntime.locked("longitude", id: entity.id, kind: .entity, in: project) { entity.longitude = old.longitude }
                guard old.typeID == entity.typeID, old.latitude == nil || entity.latitude == nil || old.latitude == entity.latitude,
                      old.longitude == nil || entity.longitude == nil || old.longitude == entity.longitude else { throw ControlledChangeError.conflict("不能改写已有实体类型或冲突坐标。") }
                old.aliases = union(old.aliases, entity.aliases + (old.name == entity.name ? [] : [entity.name]))
                old.summary = merge(old.summary, entity.summary)
                for (key, value) in entity.properties { old.properties[key] = merge(old.properties[key] ?? "", value) }
                old.latitude = old.latitude ?? entity.latitude; old.longitude = old.longitude ?? entity.longitude
                if let note = entity.locationNote { old.locationNote = merge(old.locationNote ?? "", note) }
                old.evidence = union(old.evidence, entity.evidence); project.entities[index] = old
                entity = old
            } else { project.entities.append(entity) }
            for field in type.fields where field.required {
                guard !(entity.properties[field.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ControlledChangeError.invalid("实体缺少类型要求的字段。") }
            }
        }
        for var event in changes.events ?? [] {
            event.id = identity.resolve(event.id); event.placeIDs = event.placeIDs.map(identity.resolve); event.participantIDs = event.participantIDs.map(identity.resolve)
            try ControlledChangeCoding.text(event.name, maximum: 1600); try evidence(event.evidence)
            let entityIDs = Set(project.entities.map(\.id))
            guard Set(event.placeIDs + event.participantIDs).isSubset(of: entityIDs), event.startYear.map({ (-1_000_000_000_000...1_000_000_000_000).contains($0) }) ?? true,
                  event.endYear.map({ (-1_000_000_000_000...1_000_000_000_000).contains($0) }) ?? true else { throw ControlledChangeError.invalid("事件实体引用或年份无效。") }
            if let index = project.events.firstIndex(where: { $0.id == event.id }) {
                var old = project.events[index]
                if KnowledgeUserEditsRuntime.locked("startYear", id: event.id, kind: .event, in: project) { event.startYear = old.startYear }
                if KnowledgeUserEditsRuntime.locked("endYear", id: event.id, kind: .event, in: project) { event.endYear = old.endYear }
                guard old.startYear == nil || event.startYear == nil || old.startYear == event.startYear,
                      old.endYear == nil || event.endYear == nil || old.endYear == event.endYear else { throw ControlledChangeError.conflict("事件年份与既有记录冲突。") }
                old.startYear = old.startYear ?? event.startYear; old.endYear = old.endYear ?? event.endYear
                old.summary = merge(old.summary, event.summary)
                if old.name != event.name { old.summary = merge(old.summary, "其他名称：" + event.name) }
                if event.dateText != "时间待考" { old.dateText = old.dateText == "时间待考" ? event.dateText : merge(old.dateText, event.dateText) }
                old.placeIDs = union(old.placeIDs, event.placeIDs); old.participantIDs = union(old.participantIDs, event.participantIDs)
                old.evidence = union(old.evidence, event.evidence); project.events[index] = old; event = old
            } else { project.events.append(event) }
            if let first = event.startYear, let last = event.endYear, first > last { throw ControlledChangeError.invalid("事件结束不能早于开始。") }
        }
        for var relation in changes.relations ?? [] {
            relation.id = identity.resolve(relation.id); relation.fromID = identity.resolve(relation.fromID); relation.toID = identity.resolve(relation.toID)
            try ControlledChangeCoding.text(relation.label, maximum: 1600); try evidence(relation.evidence)
            let targets = Set(project.entities.map(\.id)).union(project.events.map(\.id)).union(project.documents.map(\.id))
            guard targets.contains(relation.fromID), targets.contains(relation.toID) else { throw ControlledChangeError.invalid("知识关系引用了不存在的对象。") }
            if let index = project.relations.firstIndex(where: { $0.id == relation.id }) {
                if KnowledgeUserEditsRuntime.locked("label", id: relation.id, kind: .relation, in: project) { relation.label = project.relations[index].label }
                if KnowledgeUserEditsRuntime.locked("fromID", id: relation.id, kind: .relation, in: project) { relation.fromID = project.relations[index].fromID }
                if KnowledgeUserEditsRuntime.locked("toID", id: relation.id, kind: .relation, in: project) { relation.toID = project.relations[index].toID }
                guard project.relations[index].fromID == relation.fromID, project.relations[index].toID == relation.toID,
                      project.relations[index].label == relation.label else { throw ControlledChangeError.conflict("不能用同一关系 ID 改写含义或端点。") }
                project.relations[index].evidence = union(project.relations[index].evidence, relation.evidence)
            } else { project.relations.append(relation) }
        }
        let hasTemporal = !(changes.anchors ?? []).isEmpty || !(changes.presences ?? []).isEmpty || !(changes.participations ?? []).isEmpty || !(changes.eventMetadata ?? []).isEmpty || !(changes.relationMetadata ?? []).isEmpty
        var temporal = project.temporalKnowledge ?? TemporalKnowledgeState()
        for request in changes.anchors ?? [] {
            guard allowedUnitIDs.contains(request.unitID) else { throw ControlledChangeError.denied("新锚点超出获准原文。") }
            let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash, unitID: request.unitID, quote: request.quote, prefix: request.prefix ?? "", suffix: request.suffix ?? "", in: project)
            try identity.register(request.clientID, kind: "anchor", hostID: anchor.id)
            try appendImmutable(anchor, to: &temporal.anchors)
        }
        func registerRecords<T: Identifiable>(_ records: [T], existing: [T], kind: String, map: inout ControlledIdentityMap) throws where T.ID == String {
            guard Set(records.map(\.id)).count == records.count else { throw ControlledChangeError.invalid("知识记录 ID 重复。") }
            let known = Set(existing.map(\.id))
            for record in records where !known.contains(record.id) { try map.register(record.id, kind: kind) }
        }
        try registerRecords(changes.presences ?? [], existing: temporal.presences, kind: "presence", map: &identity)
        try registerRecords(changes.participations ?? [], existing: temporal.participations, kind: "participation", map: &identity)
        try registerRecords(changes.relationMetadata ?? [], existing: temporal.relationMetadata, kind: "relation-time", map: &identity)
        for var presence in changes.presences ?? [] {
            presence.id = identity.resolve(presence.id); presence.entityID = identity.resolve(presence.entityID)
            presence.placeID = presence.placeID.map(identity.resolve); presence.eventID = presence.eventID.map(identity.resolve); presence.sourceAnchorIDs = presence.sourceAnchorIDs.map(identity.resolve)
            try appendImmutable(presence, to: &temporal.presences)
        }
        for var participation in changes.participations ?? [] {
            participation.id = identity.resolve(participation.id); participation.entityID = identity.resolve(participation.entityID)
            participation.eventID = identity.resolve(participation.eventID); participation.sourceAnchorIDs = participation.sourceAnchorIDs.map(identity.resolve)
            try appendImmutable(participation, to: &temporal.participations)
        }
        let allAnchors = Dictionary(((project.readingExperience?.anchors ?? []) + temporal.anchors).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Distinct proposal aliases can name the same canonical quotation.
        // Raw duplicate IDs still go through normal storage validation.
        let identities = identity
        func resolvedAnchors(_ ids: [String]) -> [String] {
            let resolved = ids.map(identities.resolve)
            return Set(ids).count == ids.count ? union([], resolved) : resolved
        }
        let needsAreaPlaces = (changes.eventMetadata ?? []).contains { $0.area != nil }
        let areaPlaces = needsAreaPlaces ? Dictionary(project.entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let areaAdmitted = needsAreaPlaces ? try TemporalKnowledgeRuntime.objectIDs(in: project, boundary: .init(allowedUnitIDs: allowedUnitIDs)) : []
        for (index, supplied) in (changes.eventMetadata ?? []).enumerated() {
            var metadata = supplied
            metadata.eventID = identity.resolve(metadata.eventID); metadata.typeID = metadata.typeID.map(identity.resolve); metadata.parentEventID = metadata.parentEventID.map(identity.resolve)
            metadata.sourceAnchorIDs = resolvedAnchors(metadata.sourceAnchorIDs)
            guard !metadata.sourceAnchorIDs.isEmpty, metadata.sourceAnchorIDs.count <= 64,
                  Set(metadata.sourceAnchorIDs).count == metadata.sourceAnchorIDs.count else {
                throw ControlledChangeError.invalid("eventMetadata须用1–64个不重复的sourceAnchorIDs引用真实原文锚点。")
            }
            guard metadata.sourceAnchorIDs.allSatisfy({ allAnchors[$0].map { allowedUnitIDs.contains($0.unitID) } ?? false }) else {
                throw ControlledChangeError.denied("事件时间引用了获准原文之外或不存在的锚点。")
            }
            if var extent = metadata.extent {
                try ControlledChangeCoding.text(extent.sourceText, maximum: 4000, empty: true)
                extent.sourceText = ReadingTemporalSourceText.canonical(extent.sourceText, anchors: metadata.sourceAnchorIDs.compactMap { allAnchors[$0] })
                metadata.extent = extent
            }
            if var day = metadata.recordedDay {
                day.sourceAnchorID = resolvedAnchors([day.sourceAnchorID]).first ?? day.sourceAnchorID
                guard let source = allAnchors[day.sourceAnchorID], allowedUnitIDs.contains(source.unitID) else {
                    throw ControlledChangeError.denied("eventMetadata[\(index)].recordedDay.sourceAnchorID 须引用本次获准的原文锚点。")
                }
                day.text = ReadingTemporalSourceText.canonical(day.text, anchors: [source])
                metadata.recordedDay = day
            }
            if var inference = metadata.inferredDate {
                let path = "eventMetadata[\(index)].inferredDate"
                guard metadata.extent?.hasCalendarDate != true else {
                    throw ControlledChangeError.conflict("\(path) 仅用于补充没有记录日期的事件。")
                }
                inference.sourceAnchorIDs = resolvedAnchors(inference.sourceAnchorIDs)
                let sources = inference.sourceAnchorIDs.compactMap { allAnchors[$0] }
                guard sources.count == inference.sourceAnchorIDs.count, !sources.isEmpty, sources.count <= 64,
                      Set(inference.sourceAnchorIDs).count == sources.count,
                      sources.allSatisfy({ allowedUnitIDs.contains($0.unitID) }) else {
                    throw ControlledChangeError.denied("\(path).sourceAnchorIDs 须引用本轮已获准、支持日期推测的原文锚点。")
                }
                inference.extent.sourceText = ReadingTemporalSourceText.canonical(inference.extent.sourceText, anchors: sources)
                try TemporalKnowledgeRuntime.validateInferredDate(inference.extent)
                metadata.inferredDate = inference
            }
            if var area = metadata.area {
                let path = "eventMetadata[\(index)].area"
                area.placeIDs = area.placeIDs.map(identity.resolve)
                area.sourceAnchorIDs = resolvedAnchors(area.sourceAnchorIDs)
                guard areaAdmitted.contains(metadata.eventID) else {
                    throw ControlledChangeError.denied("\(path) 所属事件超出获准原文。")
                }
                let anchors = area.sourceAnchorIDs.compactMap { allAnchors[$0] }
                guard !anchors.isEmpty, anchors.count <= 8, Set(area.sourceAnchorIDs).count == anchors.count,
                      anchors.count == area.sourceAnchorIDs.count, anchors.allSatisfy({ allowedUnitIDs.contains($0.unitID) }) else {
                    throw ControlledChangeError.denied("\(path).sourceAnchorIDs 须引用1–8处已获准的不同原文锚点。")
                }
                // Naming a vertex in this explicit geographic relation is a
                // place role, just as event.placeIDs is. A user-defined type
                // keeps that role even after its proposal alias is remapped.
                guard (3...16).contains(area.placeIDs.count), Set(area.placeIDs).count == area.placeIDs.count,
                      area.placeIDs.allSatisfy({ areaAdmitted.contains($0) && areaPlaces[$0] != nil }) else {
                    throw ControlledChangeError.invalid("\(path).placeIDs 须沿外圈依次引用3–16个当前获准的不同地点实体；首尾不用重复。")
                }
                let places = area.placeIDs.compactMap { areaPlaces[$0] }
                let quotes = anchors.map(\.quote)
                for (offset, place) in places.enumerated() where !area.citesPlace(name: place.name, aliases: place.aliases, in: quotes) {
                    throw ControlledChangeError.invalid("\(path).placeIDs[\(offset)] 的地点\(place.name)未见于这块区域的原文锚点。请补相应原句或缩小范围。")
                }
                let ring = places.compactMap { place -> SpatialCoordinate? in
                    guard let lat = place.latitude, let lon = place.longitude else { return nil }
                    return .init(latitude: lat, longitude: lon)
                }
                guard ring.count == area.placeIDs.count, SpatialAreaGeometry.labelCoordinate(ring) != nil else {
                    throw ControlledChangeError.invalid("\(path).placeIDs 须能用已有参考坐标围出不交叉的区域。请核对外圈次序；只有一条行动线时保留路线。")
                }
                metadata.area = area
            }
            try enrichEventMetadata(metadata, in: &temporal.eventMetadata)
        }
        let spatialAdmitted = (changes.relationMetadata ?? []).contains { $0.spatial != nil }
            ? try TemporalKnowledgeRuntime.objectIDs(in: project, boundary: KnowledgeReadBoundary(allowedUnitIDs: allowedUnitIDs)) : []
        for var metadata in changes.relationMetadata ?? [] {
            metadata.id = identity.resolve(metadata.id); metadata.relationID = identity.resolve(metadata.relationID)
            metadata.sourceAnchorIDs = resolvedAnchors(metadata.sourceAnchorIDs)
            if var spatial = metadata.spatial {
                spatial.actorIDs = spatial.actorIDs.map(identity.resolve); spatial.viaPlaceIDs = spatial.viaPlaceIDs.map(identity.resolve)
                spatial.eventID = spatial.eventID.map(identity.resolve)
                guard spatial.referenceIDs.allSatisfy(spatialAdmitted.contains),
                      let relation = project.relations.first(where: { $0.id == metadata.relationID }),
                      spatialAdmitted.contains(relation.fromID), spatialAdmitted.contains(relation.toID) else {
                    throw ControlledChangeError.denied("地图行动引用了获准原文之外的参与者、地点或事件。")
                }
                metadata.spatial = spatial
            }
            metadata.validity.sourceText = ReadingTemporalSourceText.canonical(metadata.validity.sourceText, anchors: metadata.sourceAnchorIDs.compactMap { allAnchors[$0] })
            try enrichRelationMetadata(metadata, in: &temporal.relationMetadata)
        }
        for ids in (changes.presences ?? []).map(\.sourceAnchorIDs) + (changes.participations ?? []).map(\.sourceAnchorIDs) + (changes.eventMetadata ?? []).map(\.sourceAnchorIDs) + (changes.relationMetadata ?? []).map(\.sourceAnchorIDs) {
            guard ids.allSatisfy({ id in allAnchors[identity.resolve(id)].map { allowedUnitIDs.contains($0.unitID) } ?? false }) else { throw ControlledChangeError.denied("新时态记录引用了获准原文之外的锚点。") }
        }
        if hasTemporal { project.temporalKnowledge = temporal }
        if !(changes.layers ?? []).isEmpty || !(changes.alignments ?? []).isEmpty {
            try SmartReadingRuntime.requireAnalysisAuthority(unitIDs: allowedUnitIDs, in: project)
            var experience = project.readingExperience ?? ReadingExperienceState()
            try registerRecords(changes.layers ?? [], existing: experience.layers, kind: "layer", map: &identity)
            try registerRecords(changes.alignments ?? [], existing: experience.alignments, kind: "alignment", map: &identity)
            for var layer in changes.layers ?? [] {
                layer.id = identity.resolve(layer.id); layer.sourceAnchorIDs = layer.sourceAnchorIDs.map(identity.resolve); layer.sourceLabel = "AI 生成 · 待核对"
                for id in layer.sourceAnchorIDs { guard let anchor = allAnchors[id] else { throw ControlledChangeError.invalid("释义缺少真实原文锚点。") }; try appendImmutable(anchor, to: &experience.anchors) }
                try appendImmutable(layer, to: &experience.layers)
            }
            for var alignment in changes.alignments ?? [] {
                alignment.id = identity.resolve(alignment.id); alignment.sourceAnchorIDs = alignment.sourceAnchorIDs.map(identity.resolve); alignment.status = "needs-review"
                for id in alignment.sourceAnchorIDs { guard let anchor = allAnchors[id] else { throw ControlledChangeError.invalid("资料对读缺少真实原文锚点。") }; try appendImmutable(anchor, to: &experience.anchors) }
                try appendImmutable(alignment, to: &experience.alignments)
            }
            try ReadingExperienceTools.validateTransition(from: project.readingExperience, to: experience, allowedUnitIDs: allowedUnitIDs, in: project)
            project.readingExperience = experience
        }
        project = try KnowledgeUserEditsRuntime.preserving(project, from: userEditsBaseline)
        if let conflict = try KnowledgeIdentityIndex.conflict(in: project.entities, checking: Set((changes.newEntityIDs ?? []).map(identity.resolve))) {
            throw ControlledChangeError.conflict(KnowledgeIdentityIndex.conflictMessage(conflict))
        }
        try TemporalKnowledgeRuntime.validateStoredState(in: project)
    }

    static func appendImmutable<T: Codable & Identifiable>(_ value: T, to values: inout [T]) throws where T.ID == String {
        if let old = values.first(where: { $0.id == value.id }) {
            guard try ControlledChangeCoding.data(old) == ControlledChangeCoding.data(value) else { throw ControlledChangeError.conflict("不能改写已有知识记录：\(value.id)") }
        } else { values.append(value) }
    }
    /// Continue the same shared event, without replacing an established date,
    /// classification or parent. The proposal builder still requires review
    /// for any existing-record patch; all provenance is validated afterwards.
    private static func enrichEventMetadata(_ value: EventTemporalMetadata, in values: inout [EventTemporalMetadata]) throws {
        guard let index = values.firstIndex(where: { $0.eventID == value.eventID }) else { values.append(value); return }
        let existing = values[index]
        var old = existing
        func filling<T: Equatable>(_ before: T?, _ after: T?, field: String) throws -> T? {
            guard before == nil || after == nil || before == after else {
                throw ControlledChangeError.conflict("事件\(value.eventID)的\(field)与已有资料冲突；保留原值，请先核对。")
            }
            return before ?? after
        }
        old.typeID = try filling(old.typeID, value.typeID, field: "typeID")
        old.parentEventID = try filling(old.parentEventID, value.parentEventID, field: "parentEventID")
        old.phaseOrder = try filling(old.phaseOrder, value.phaseOrder, field: "phaseOrder")
        old.area = try filling(old.area, value.area, field: "area")
        old.recordedDay = try filling(old.recordedDay, value.recordedDay, field: "recordedDay")
        if value.inferredDate != nil, old.extent?.hasCalendarDate == true {
            throw ControlledChangeError.conflict("事件\(value.eventID)已有日期，请保留已记录的日期。")
        }
        let inference = try filling(old.inferredDate, value.inferredDate, field: "inferredDate")
        if let before = old.extent, let after = value.extent,
           before.precision == .narrative, after.precision == .narrative,
           before.narrativeDomain == "source-order", after.narrativeDomain == "source-order",
           before.start == nil, before.end == nil, before.calendar == nil,
           after.start == nil, after.end == nil, after.calendar == nil,
           before.assertion == after.assertion, before.uncertainty == after.uncertainty,
           let start = before.narrativeStart, let nextStart = after.narrativeStart,
           nextStart <= start, (after.narrativeEnd ?? nextStart) >= (before.narrativeEnd ?? start) {
            // Adding actually cited earlier/later passages enriches the same
            // source-order interval, without replacing a date or excluding the
            // old position. Interactive changes still produce a before/after
            // patch and require the normal host review; undo retains the old
            // complete metadata. Final provenance validation checks both ends.
            var extent = after
            let explanation = merge(before.explanation ?? "", after.explanation ?? "")
            extent.explanation = explanation.isEmpty ? nil : explanation
            old.extent = extent
        } else { old.extent = try filling(old.extent, value.extent, field: "extent") }
        guard old.kind == value.kind || old.kind == "event" || value.kind == "event" else {
            throw ControlledChangeError.conflict("事件\(value.eventID)的kind与已有分类冲突；保留原值。")
        }
        if old.kind == "event" { old.kind = value.kind }
        guard old.assertion == value.assertion || old.assertion == .unknown || value.assertion == .unknown else {
            throw ControlledChangeError.conflict("事件\(value.eventID)的assertion与已有依据分类冲突；保留原值。")
        }
        if old.assertion == .unknown { old.assertion = value.assertion }
        // A date-only patch may repeat its premises in the outer form fields.
        // Keep the established event independently readable in its own scope.
        if value.inferredDate == nil || existing != old {
            old.sourceAnchorIDs = union(old.sourceAnchorIDs, value.sourceAnchorIDs)
            old.explanation = merge(old.explanation, value.explanation)
        }
        old.inferredDate = inference
        values[index] = old
    }
    private static func enrichRelationMetadata(_ value: RelationTemporalMetadata, in values: inout [RelationTemporalMetadata]) throws {
        guard let index = values.firstIndex(where: { $0.id == value.id }) else { values.append(value); return }
        var old = values[index]
        guard old.relationID == value.relationID, old.validity == value.validity, old.assertion == value.assertion,
              old.spatial == nil || value.spatial == nil || old.spatial == value.spatial else {
            throw ControlledChangeError.conflict("同一行动的路线、时间或依据与已有资料冲突；保留原值，请先核对。")
        }
        old.spatial = old.spatial ?? value.spatial
        old.sourceAnchorIDs = union(old.sourceAnchorIDs, value.sourceAnchorIDs)
        old.explanation = merge(old.explanation, value.explanation)
        values[index] = old
    }
    private static func union<T: Hashable>(_ first: [T], _ second: [T]) -> [T] { var seen = Set(first); return first + second.filter { seen.insert($0).inserted } }
    private static func merge(_ first: String, _ second: String) -> String {
        if second.isEmpty || first == second || ("\n\n" + first + "\n\n").contains("\n\n" + second + "\n\n") { return first }
        return first.isEmpty ? second : first + "\n\n" + second
    }
}
