import Foundation

/// The model names the evidence and chooses a layout. The host only translates
/// the small first-pass form to the existing knowledge and component operations.
enum ReadingWorkbenchStart {
    static let name = "workbench_start"
    static let enabled = "需要事件顺序或地图的初版时可用workbench_start，提交有出处的主线、地点与路线，或复用已有事件ID。" + eventFieldsGuide + routeFieldsGuide
        + "需要一次提交丰富的日期、参与人物、关系或自定义字段时，可直接用knowledge_changes_propose，再自由组装。人物关系、概念或说法辨析可用同一常规入口。"
    private static let eventFieldsGuide = "workbench_start的events每项填key、title、sourceRefs，可选summary、placeIDs、recordedDay。原文明示月日而未记年，用recordedDay附逐字原句。只有先后时省略日期。dateText和participantIDs属于完整提案，首版events中省略。"
    private static let routeFieldsGuide = "workbench_start的routes每项填title、placeIDs、sourceRefs，可选eventID、progress。标题写主体和动作，progress单独标明抵达、在途、计划或派遣。原文没有确认行动进程时省略。"

    struct Form: Decodable {
        struct Event: Decodable {
            struct Day: Decodable {
                let text: String
                let sourceRef: String
                let quote: String
                let role: RecordedEventDay.Role?
            }
            let key: String
            let title: String
            let summary: String?
            let sourceRefs: [String]
            let placeIDs: [String]?
            let recordedDay: Day?
        }
        struct Place: Decodable {
            let key: String
            let name: String
            let sourceRef: String
            let latitude: Double?
            let longitude: Double?
        }
        struct Route: Decodable {
            let title: String
            let placeIDs: [String]
            let sourceRefs: [String]
            let eventID: String?
            let progress: String?
        }
        let title: String
        let templateID: String
        let events: [Event]?
        let existingEventIDs: [String]?
        let places: [Place]?
        let routes: [Route]?
    }

    static func available(_ host: ReadingHostToolAccess?, _ proposals: ReadingProposalToolAccess?) -> Bool {
        host?.allowsWorkbenchStart == true && host?.savesWorkbenchInBackground == true
            && host?.viewActions.contains("component_show") == true
            && proposals?.proposalTools.contains("knowledge_changes_propose") == true
            && proposals?.currentProject != nil
    }

    private static var fields: [String: Any] {
        let id = ReadingProposalSchemas.id
        let ids = ReadingProposalSchemas.array(id, maximum: 20)
        var source = id
        source["description"] = "只用本次source_read或已提供正文显示的原文编号。不抄录正文，不填写自拟编号。"
        let sources = ReadingProposalSchemas.array(source, maximum: 4)
        let text = ReadingProposalSchemas.text(400)
        let object = ReadingProposalSchemas.object
        let array = ReadingProposalSchemas.array
        let action = text.merging(["description": "概括事件本身，日期写在recordedDay或完整日期提案。"], uniquingKeysWith: { _, new in new })
        let day = object(["text": ReadingProposalSchemas.text(48), "quote": ReadingProposalSchemas.text(360), "sourceRef": source,
                          "role": ["type": "string", "enum": ["occurrence", "agreement"]]], ["text", "quote", "sourceRef"])
            .merging(["description": "直接给出该事月和日、缺年份时填写。text是原样月日，quote是包含日标及事件或当日日记开头的短原句，sourceRef取该页。本段约定的日期用agreement并在事件标题写明约定，默认occurrence。只有先后或日期无从确认时留空。"], uniquingKeysWith: { _, new in new })
        let event = object(["key": id, "title": action, "summary": action, "sourceRefs": sources, "placeIDs": ids, "recordedDay": day],
                           ["key", "title", "sourceRefs"]).merging(["description": eventFieldsGuide]) { _, new in new }
        let place = object(["key": id, "name": text, "sourceRef": source,
                            "latitude": ReadingProposalSchemas.number, "longitude": ReadingProposalSchemas.number],
                           ["key", "name", "sourceRef"])
        let route = object(["title": text, "placeIDs": ids, "sourceRefs": sources, "eventID": id, "progress": ReadingProposalSchemas.routeProgress],
                           ["title", "placeIDs", "sourceRefs"]).merging(["description": routeFieldsGuide]) { _, new in new }
        return ["title": text,
                "templateID": ["type": "string", "enum": ReadingWorkbench.templateIDs,
                               "description": "reading-chronology用于时间轴、事件清单与出处，无需坐标；reading-time-map用于需要地图的读法；reading-workbench用于要素、关系和笔记。"],
                "events": array(event, 20), "existingEventIDs": ids, "places": array(place, 24),
                "routes": array(route, 16).merging(["description": "按原文顺序列至少两个不同地点。事件和地点可用本批key或已有ID。经纬度只作现代位置参考。"], uniquingKeysWith: { _, new in new })]
    }

    static var schema: [String: Any] {
        ReadingQueryToolCatalog.function(name, enabled, fields, required: ["title", "templateID"])
    }

    static func decode(_ arguments: [String: Any]) throws -> Form {
        let unknown = Set(arguments.keys).subtracting(fields.keys)
        if !unknown.isEmpty {
            throw problems(unknown.sorted().map { ("/" + $0, "此项留给后续资料提案或布局工具。") })
        }
        for name in ["events", "places", "routes"] {
            guard let rows = arguments[name] as? [[String: Any]],
                  let list = fields[name] as? [String: Any],
                  let item = list["items"] as? [String: Any], let keys = item["properties"] as? [String: Any] else { continue }
            let issues = rows.enumerated().flatMap { index, row in
                Set(row.keys).subtracting(keys.keys).sorted().map { key in
                    let advice: String
                    switch (name, key) {
                    case ("events", "dateText"):
                        advice = "首版删去dateText。原文只明示月日时用recordedDay，只有先后时留空。完整实际日期或推测用后续eventMetadata。"
                    case ("events", "participantIDs"):
                        advice = "首版删去participantIDs。需要保存参与人物时用knowledge_changes_propose，并沿用首版保存后的事件ID。"
                    default:
                        advice = "此处可填\(keys.keys.sorted().joined(separator: "、"))。其他内容留给后续资料提案。"
                    }
                    return ("/\(name)/\(index)/" + key, advice)
                }
            }
            if !issues.isEmpty { throw problems(issues) }
        }
        do { return try JSONDecoder().decode(Form.self, from: JSONSerialization.data(withJSONObject: arguments)) }
        catch let error as DecodingError { throw ReadingToolArguments.decoding(error, original: arguments, prefix: []) }
    }

    static func problems(_ issues: [(String, String)]) -> ReadingToolArgumentError {
        ReadingToolArgumentError(issues: issues.prefix(24).map {
            ["kind": "workbench_start", "path": $0.0, "pathBase": "tool_arguments", "reason": $0.1]
        }, rawArguments: nil)
    }
}

extension ReadingQuerySession {
    mutating func startWorkbench(_ arguments: [String: Any], maximumBytes: Int) async throws -> String {
        guard ReadingWorkbenchStart.available(hostTools, proposalAccess) else { throw invalid("本次未授权后台首版整理。") }
        if let initialWorkbenchReceipt { return initialWorkbenchReceipt }
        guard maximumBytes >= 6_000 else {
            return try json(["ok": false, "budgetLimited": true, "message": "本轮回执空间不足，首版资料尚未执行。"])
        }
        let form = try ReadingWorkbenchStart.decode(arguments)
        guard let scoped = scopedKnowledgeProject(), let definition = ReadingWorkbench.definition(for: form.templateID),
              !form.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, form.title.count <= 120 else {
            throw ReadingWorkbenchStart.problems([("/templateID", "须选择现有模板，并给出不超过120字的工作台标题。")])
        }
        var base: [String: Any] = ["ok": true, "status": "success", "coreSaved": true]
        let (changes, newEventKeys, dateIssues) = try initialKnowledge(form, scoped: scoped)
        var selectedIDs = form.existingEventIDs ?? []
        var eventKeyMap: [String: String] = [:]
        if !newEventKeys.isEmpty {
            let data = try JSONEncoder().encode(ControlledChangeBatch(knowledge: changes))
            let payload = try JSONSerialization.jsonObject(with: data)
            let core = try await executeExtended(name: "knowledge_changes_propose", arguments: ["batch": payload], maximumBytes: maximumBytes)
            guard let row = try JSONSerialization.jsonObject(with: Data(core.utf8)) as? [String: Any] else { throw invalid("首版资料缺少保存回执。") }
            if row["applied"] as? Bool != true {
                lastEffectiveTool = "knowledge_changes_propose"
                return core
            }
            base["coreOperationID"] = row["operationID"]
            base["savedTimeSources"] = row["savedTimeSources"]
            base["savedDateQuotes"] = row["savedDateQuotes"]
            let mapping = project?.controlledChanges?.receipts.last(where: { $0.operationID == row["operationID"] as? String && $0.undoneAt == nil })?.idMap
                ?? row["idMap"] as? [String: String] ?? [:]
            selectedIDs += newEventKeys.compactMap { mapping[$0] }
            for (event, key) in zip(form.events ?? [], newEventKeys) { eventKeyMap[event.key] = mapping[key] }
        }
        base["eventIDs"] = selectedIDs
        if !dateIssues.isEmpty { base["dateIssues"] = dateIssues }
        if !eventKeyMap.isEmpty { base["eventKeyMap"] = eventKeyMap }
        base["coreSavedAt"] = Date().timeIntervalSince1970
        base["coreReused"] = newEventKeys.isEmpty
        base["saved"] = false
        base["message"] = "主线资料已保存。查看首版组件回执，后续继续使用已保存的事件。"
        // Keep the write receipt if opening is declined or later fails. A
        // repeat in this task must not submit the same first batch again.
        initialWorkbenchReceipt = try json(base)
        do {
            guard let project else { throw invalid("无法确认首版的最新书籍资料。") }
            let content = try ReadingComponentManifest.boundContent(definition, project: project, snapshot: snapshot)
            let parts = content["parts"] as? [[String: Any]] ?? []
            let rendered = try ReadingComponentProjection.project(snapshot, in: project)
            let admittedIDs = Set(rendered.events.map(\.id))
            guard !selectedIDs.isEmpty, Set(selectedIDs).isSubset(of: admittedIDs) else {
                throw invalid("保存回执中的事件还无法在本次阅读范围显示。")
            }
            if form.templateID == ReadingWorkbench.timeMapTemplateID {
                guard parts.contains(where: { $0["primitive"] as? String == "geo.map" && ($0["mapPoints"] as? Int ?? 0) > 0 }),
                      parts.contains(where: { $0["primitive"] as? String == "time.axis" && ($0["availableItems"] as? Int ?? 0) > 0 }) else {
                    throw invalid("初版还缺可显示的地点或事件。请按原问题补齐，再用组件工具组装。")
                }
            }
            let layout = try await executeExtended(name: "component_show", arguments: ["componentID": "reading.composition",
                "templateID": form.templateID, "title": form.title], maximumBytes: maximumBytes)
            guard var row = try JSONSerialization.jsonObject(with: Data(layout.utf8)) as? [String: Any] else { throw invalid("初版缺少组件回执。") }
            for key in ["coreOperationID", "coreSavedAt", "coreReused", "eventKeyMap", "savedTimeSources", "savedDateQuotes", "dateIssues"] where row[key] == nil && base[key] != nil {
                row[key] = base[key]
            }
            row["coreSaved"] = true
            row["eventIDs"] = selectedIDs
            if row["saved"] as? Bool != true { row["message"] = "主线资料已保存。初版尚待组装。" + (row["message"] as? String ?? "") }
            for field in ["layout", "mapParts", "mapMarkerAssets", "mapKinds", "timelineProgressEdits", "savedDateQuotes"] where try json(row).utf8.count > maximumBytes {
                row.removeValue(forKey: field)
            }
            let receipt = try json(row)
            initialWorkbenchReceipt = receipt
            return receipt
        } catch {
            try QueryBudget.propagateControl(error)
            base["layoutIssue"] = String(error.localizedDescription.prefix(300))
            base["message"] = "主线资料已保存，初版暂待组装。保留已有事件，通过组件工具继续。"
            let receipt = try json(base)
            initialWorkbenchReceipt = receipt
            return receipt
        }
    }

    private func initialKnowledge(_ form: ReadingWorkbenchStart.Form, scoped: BookProject) throws -> (ControlledKnowledgeChanges, [String], [[String: String]]) {
        let events = form.events ?? [], existing = form.existingEventIDs ?? []
        let places = form.places ?? [], routes = form.routes ?? []
        guard !events.isEmpty || !existing.isEmpty, events.count + existing.count <= 20, places.count <= 24, routes.count <= 16,
              !events.isEmpty || (places.isEmpty && routes.isEmpty) else {
            throw ReadingWorkbenchStart.problems([("/events", "首批填1至20个主线事件或已有ID。只有已有事件时先组装，新增资料用正常提案。")])
        }
        var eventIDs = Dictionary(scoped.events.map { ($0.id, $0.id) }, uniquingKeysWith: { first, _ in first })
        let knownPlaces = TemporalKnowledgeRuntime.locationEntityIDs(in: scoped)
        var placeIDs = Dictionary(knownPlaces.map { ($0, $0) }, uniquingKeysWith: { first, _ in first })
        let knownTypes = TemporalKnowledgeRuntime.declaredLocationTypeIDs(in: scoped)
        let locationType = scoped.types.first { knownTypes.contains($0.id) && !$0.fields.contains(where: \.required) }
        var standard = PluginEngine.standardLocationType
        standard.id = "wb-location-type"
        let typeID = locationType?.id ?? standard.id
        let declaresLocationType = !places.isEmpty && locationType == nil
        guard Set(existing).count == existing.count, existing.allSatisfy({ eventIDs[$0] != nil }) else {
            throw ReadingWorkbenchStart.problems([("/existingEventIDs", "请使用本次范围内不同的已保存事件ID。")])
        }
        for (index, place) in places.enumerated() {
            guard !place.key.isEmpty, placeIDs[place.key] == nil,
                  !place.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, place.name.count <= 120 else {
                throw ReadingWorkbenchStart.problems([("/places/\(index)", "新地点须有名称和唯一key。已有地点直接引用ID。")])
            }
            placeIDs[place.key] = "wb-place-\(index)"
        }
        for (index, event) in events.enumerated() {
            guard !event.key.isEmpty, eventIDs[event.key] == nil,
                  !event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, event.title.count <= 120 else {
                throw ReadingWorkbenchStart.problems([("/events/\(index)", "新事件须用不重复的key和短标题。")])
            }
            eventIDs[event.key] = "wb-event-\(index)"
        }
        func sources(_ refs: [String], path: String) throws -> [Evidence] {
            guard (1...4).contains(refs.count) else {
                throw ReadingWorkbenchStart.problems([(path, "请引用1至4段本次已提供的原文。")])
            }
            var evidence = [Evidence]()
            for (index, ref) in refs.enumerated() {
                guard let proof = sourceReferences[ref], snapshot.admits(proof),
                      sourceExcerpts.contains(where: { $0.0 == proof.unitID && SourceTextLiteral.contains(proof.quote, in: $0.1) }) else {
                    throw ReadingWorkbenchStart.problems([(path + "/\(index)", "原文编号未提供或已不在上下文。请用仍可用的sourceRef。")])
                }
                if !evidence.contains(proof) { evidence.append(proof) }
            }
            return evidence
        }
        func mapPlaces(_ ids: [String], path: String) throws -> [String] {
            try ids.enumerated().map { index, id in
                guard let place = placeIDs[id] else {
                    throw ReadingWorkbenchStart.problems([(path + "/\(index)", "请用本次已保存地点ID或这批places中的key。")])
                }
                return place
            }
        }
        let entities = try places.enumerated().map { index, place -> KnowledgeEntity in
            let at = "/places/\(index)"
            guard (place.latitude == nil) == (place.longitude == nil),
                  place.latitude.map({ (-90...90).contains($0) }) ?? true,
                  place.longitude.map({ (-180...180).contains($0) }) ?? true else {
                throw ReadingWorkbenchStart.problems([(at, "坐标需同时填写且在合法范围。位置待考时两个字段均留空。")])
            }
            if let known = scoped.entities.first(where: { knownPlaces.contains($0.id) && $0.name == place.name }) {
                throw ReadingWorkbenchStart.problems([(at + "/key", "本范围已有同名地点，请核对并复用ID \(known.id)。")])
            }
            return .init(id: "wb-place-\(index)", typeID: typeID, name: place.name, latitude: place.latitude, longitude: place.longitude,
                locationNote: place.latitude == nil ? nil : "现代位置约略参照", evidence: try sources([place.sourceRef], path: at + "/sourceRef"))
        }
        let recorded = try events.enumerated().map { index, event in
            KnowledgeEvent(id: "wb-event-\(index)", name: event.title, summary: String((event.summary ?? "").prefix(400)),
                placeIDs: try mapPlaces(event.placeIDs ?? [], path: "/events/\(index)/placeIDs"),
                evidence: try sources(event.sourceRefs, path: "/events/\(index)/sourceRefs"))
        }
        let unitOrder = Dictionary(scoped.units.map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
        var anchors: [ProposedSourceAnchor] = []
        var referenceKeys: [Evidence: String] = [:]
        func anchorKey(_ proof: Evidence) -> String {
            if let existing = referenceKeys[proof] { return existing }
            let key = "wb-anchor-\(anchors.count)"
            referenceKeys[proof] = key
            anchors.append(.init(clientID: key, unitID: proof.unitID, quote: proof.quote))
            return key
        }
        var eventMetadata: [EventTemporalMetadata] = [], dateIssues: [[String: String]] = []
        for (index, event) in events.enumerated() {
            guard let day = event.recordedDay else { continue }
            let role = day.role ?? .occurrence
            let path = "/events/\(index)/recordedDay"
            func proof() throws -> (Evidence, String)? {
                guard day.quote.count <= 360, day.text.count <= 48,
                      let page = try sources([day.sourceRef], path: path + "/sourceRef").first,
                      let literal = ReadingReviewQuote.resolve(day.quote, fragments: [page.quote]),
                      let resolved = ReadingCalendarWriteReview.recordedDayProof(day.text, role: role, title: event.title, quote: literal) else { return nil }
                return (.init(unitID: page.unitID, quote: resolved.quote), resolved.text)
            }
            guard let (evidence, text) = try? proof() else {
                dateIssues.append(["path": path, "pathBase": "tool_arguments", "eventKey": event.key,
                    "reason": "事件已单独保存。该月日须来自已提供原文的逐字短句，含月和日，且与约期或实际发生相符。需要补录时使用已有事件ID及eventMetadata.recordedDay。"])
                continue
            }
            let id = recorded[index].id
            let key = anchorKey(evidence)
            eventMetadata.append(.init(eventID: id, sourceAnchorIDs: recorded[index].evidence.map(anchorKey), assertion: .explicit,
                recordedDay: .init(text: text, sourceAnchorID: key, role: role)))
        }
        var relations: [KnowledgeRelation] = []
        var metadata: [RelationTemporalMetadata] = []
        for (index, route) in routes.enumerated() {
            let path = "/routes/\(index)"
            let stops = try mapPlaces(route.placeIDs, path: path + "/placeIDs")
            guard (2...16).contains(stops.count), Set(stops).count == stops.count,
                  !route.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, route.title.count <= 120,
                  route.eventID.map({ eventIDs[$0] != nil }) ?? true else {
                throw ReadingWorkbenchStart.problems([(path, "请填写短标题、2至16个不同地点，以及可选的本范围事件ID。")])
            }
            let progress = route.progress.flatMap(SpatialRouteProgress.init(rawValue:))
            if route.progress != nil, progress == nil {
                throw ReadingWorkbenchStart.problems([(path + "/progress", "请选择 arrived、underway、planned 或 dispatched。证据未区分时可省略。")])
            }
            let evidence = try sources(route.sourceRefs, path: path + "/sourceRefs")
            let order = evidence.compactMap { unitOrder[$0.unitID] }.min()
            guard let order, let from = stops.first, let to = stops.last else { throw invalid("初版路线缺少可定位的出处。") }
            let ids = evidence.map(anchorKey)
            let id = "wb-route-\(index)"
            relations.append(.init(id: id, fromID: from, toID: to, label: route.title, evidence: evidence))
            metadata.append(.init(id: "wb-route-source-\(index)", relationID: id,
                validity: .init(precision: .narrative, uncertainty: .approximate, narrativeStart: order, narrativeDomain: "source-order"),
                sourceAnchorIDs: ids, assertion: .inferred, explanation: "按所列原文地点连接的方向示意。",
                spatial: .init(kind: "行进", viaPlaceIDs: Array(stops.dropFirst().dropLast()),
                               eventID: route.eventID.flatMap { eventIDs[$0] }, progress: progress)))
        }
        let keys = recorded.map(\.id)
        return (.init(types: declaresLocationType ? [standard] : nil, entities: entities, events: recorded, relations: relations,
            newTypeIDs: declaresLocationType ? [typeID] : nil, newEntityIDs: entities.map(\.id),
            newEventIDs: keys, newRelationIDs: relations.map(\.id), anchors: anchors, eventMetadata: eventMetadata, relationMetadata: metadata), keys, dateIssues)
    }
}
