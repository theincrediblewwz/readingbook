import Foundation

public enum ReadingProposalTools {
    public static func group(for tool: String) -> ControlledChangeGroup? {
        switch tool { case "knowledge_changes_propose": return .knowledge; case "graph_changes_propose": return .graph
        case "document_changes_propose": return .documents; case "book_scheme_propose": return .bookScheme; default: return nil }
    }
    /// Decode only a business payload. Model JSON never supplies host grant,
    /// operation identity, approval, revision or commit instructions.
    public static func decode(name: String, arguments: Data) throws -> ControlledChangeBatch {
        guard arguments.count <= 262_144, (try? JSONSerialization.jsonObject(with: arguments)) is [String: Any] else { throw ReadingError.invalid("变更提案须为小于256 KiB的JSON对象。") }
        let decoder = JSONDecoder()
        let input = try JSONSerialization.jsonObject(with: arguments) as! [String: Any]
        let normalized = try ReadingProposalPreparation.declaredCreations(name: name, in: input)
        let original = normalized.arguments
        func decode<T: Decodable>(_ type: T.Type, data: Data, prefix: [String] = []) throws -> T {
            do { return try decoder.decode(type, from: data) }
            catch let error as DecodingError { throw ReadingToolArguments.decoding(error, original: original, prefix: prefix) }
        }
        if let raw = original["batch"] {
            guard original.count == 1, let value = raw as? [String: Any] else { throw ReadingError.invalid("变更批次包含未声明的宿主字段。") }
            guard let group = group(for: name) else { throw ReadingError.invalid("未注册的提案组。") }
            try ReadingProposalShape.validate(value, wrapped: true, expectedGroup: group)
            let batch = try decode(ControlledChangeBatch.self, data: JSONSerialization.data(withJSONObject: value), prefix: ["batch"])
            let present: Bool
            switch group { case .knowledge: present = batch.knowledge != nil; case .graph: present = batch.graph != nil
            case .documents: present = batch.documents != nil; case .bookScheme: present = batch.bookScheme != nil }
            guard present else { throw ReadingError.invalid("提案必须包含该工具对应的业务组。") }
            return batch
        }
        guard let definition = group(for: name) else { throw ReadingError.invalid("未注册的提案组。") }
        try ReadingProposalShape.validate([definition.rawValue: original], wrapped: false)
        switch name {
        case "knowledge_changes_propose":
            let canonical = normalized.count == 0 ? arguments : try JSONSerialization.data(withJSONObject: original)
            return ControlledChangeBatch(knowledge: try decode(ControlledKnowledgeChanges.self, data: canonical))
        case "graph_changes_propose": return ControlledChangeBatch(graph: try decode(ControlledGraphChanges.self, data: arguments))
        case "document_changes_propose": return ControlledChangeBatch(documents: try decode(ControlledDocumentChanges.self, data: arguments))
        case "book_scheme_propose": return ControlledChangeBatch(bookScheme: try decode(ControlledBookSchemeChanges.self, data: arguments))
        default: throw ReadingError.invalid("未注册的提案组。")
        }
    }
}

enum ReadingProposalSchemas {
    static func referenceGuide(in project: BookProject) -> [String: Any] {
        let ids = Set(project.types.map(\.id)).sorted()
        var value: [String: Any] = ["knownTypeIDs": Array(ids.prefix(24)), "typesTruncated": ids.count > 24,
                "typeLookup": "book_schema_get(section:types)，按offset/limit分页读取完整类型。",
                "eventMetadataTypeID": "可省略；填写时须为本书已定义或本批明确新增的类型ID。对象kind为event不代表存在名为event的类型。",
                "newTypes": "新增类型在该条types记录填create:true和临时id；已有类型用这里的真实ID。如果knownTypeIDs为空且typesTruncated=false，本书尚无自定义类型。",
                "propertiesRule": "实体properties只用对应类型的fields.key，不能用中文label或自造字段；没有合适字段时写summary，properties用空对象。"]
        var fields = project.types.prefix(24).map { ["typeID": $0.id, "keys": Array($0.fields.prefix(16).map(\.key))] as [String: Any] }
        while true {
            value["entityPropertyFields"] = fields
            value["propertyFieldsPartial"] = fields.count < project.types.count || project.types.prefix(fields.count).contains { $0.fields.count > 16 }
            if (try? JSONSerialization.data(withJSONObject: value).count) ?? Int.max <= 4000 || fields.isEmpty { return value }
            fields.removeLast()
        }
    }

    static func object(_ fields: [String: Any], required: [String]? = nil) -> [String: Any] {
        ["type": "object", "additionalProperties": false, "properties": fields, "required": required ?? fields.keys.sorted()]
    }
    static func array(_ item: [String: Any], maximum: Int = 64) -> [String: Any] { ["type": "array", "items": item, "maxItems": maximum] }
    static func nonemptyArray(_ item: [String: Any]) -> [String: Any] { ["type": "array", "items": item, "minItems": 1, "maxItems": 64] }
    static func text(_ maximum: Int = 4000) -> [String: Any] { ["type": "string", "maxLength": maximum] }
    static let id: [String: Any] = ["type": "string", "minLength": 1, "maxLength": 128, "pattern": "^[A-Za-z0-9][A-Za-z0-9_.-]*$"]
    static let number: [String: Any] = ["type": "number"]
    static let integer: [String: Any] = ["type": "integer"]
    static let strings: [String: Any] = ["type": "object", "additionalProperties": ["type": "string"], "maxProperties": 64]
    static var evidence: [String: Any] {
        var result = object(["unitID": id, "quote": text(32_768), "sourceRef": id], required: [])
        result["description"] = "优先只传相符原句的sourceRef。也可用同批anchors中唯一的clientID。没有合适编号时传真实unitID与逐字quote。不要混填。"
        result["oneOf"] = sourceReferenceAlternatives
        return result
    }
    private static var sourceReferenceAlternatives: [[String: Any]] {
        [["required": ["sourceRef"], "not": ["anyOf": ["unitID", "quote", "prefix", "suffix"].map { ["required": [$0]] }]],
         ["required": ["unitID", "quote"], "not": ["required": ["sourceRef"]]]]
    }
    static var sourceAnchor: [String: Any] {
        var result = object(["clientID": id, "unitID": id, "quote": text(32_768), "prefix": text(1000), "suffix": text(1000), "sourceRef": id], required: ["clientID"])
        result["description"] = "出处表单二选一：优先只填clientID和本次已提供的sourceRef，不填unitID/quote/prefix/suffix；或填clientID、真实unitID和逐字quote，可选prefix/suffix，此时不填sourceRef。不要把所有字段都填满。"
        result["oneOf"] = sourceReferenceAlternatives
        return result
    }
    private static let create: [String: Any] = ["type": "boolean", "description": "新增时填true，id是本批临时编号，可供同批关系引用。沿用已有id时省略。此项已声明新增，无需再填new*IDs。"]
    private static var typeFields: [String: Any] {
        ["id": id, "name": text(400), "icon": text(128), "fields": array(object(["key": id, "label": text(400), "required": ["type": "boolean"]]))]
    }
    static var type: [String: Any] { object(typeFields.merging(["create": create]) { _, new in new }, required: Array(typeFields.keys).sorted()) }
    private static var bookType: [String: Any] { object(typeFields) }
    static var entity: [String: Any] {
        object(["id": id, "create": create, "typeID": id, "name": text(400), "summary": text(32_768), "properties": strings, "aliases": array(text(400)), "latitude": number, "longitude": number, "locationNote": text(), "evidence": nonemptyArray(evidence)],
            required: ["id", "typeID", "name", "summary", "properties", "aliases", "evidence"])
    }
    static var event: [String: Any] {
        object(["id": id, "create": create, "name": text(400), "summary": text(32_768), "dateText": text(), "startYear": integer, "endYear": integer,
            "placeIDs": array(id), "participantIDs": array(id), "evidence": nonemptyArray(evidence)], required: ["id", "name", "summary", "dateText", "placeIDs", "participantIDs", "evidence"])
    }
    static var relation: [String: Any] {
        object(["id": id, "create": create, "fromID": id, "toID": id, "label": text(400), "evidence": nonemptyArray(evidence)],
            required: ["id", "fromID", "toID", "label", "evidence"])
    }
    static var date: [String: Any] { object(["year": integer, "month": integer, "day": integer], required: ["year"]) }
    static var extent: [String: Any] {
        var source = text(); source["description"] = "逐字取自sourceAnchorIDs所指原文的时间语句；仅用source-order表示原文先后时可留空，不自造时间或章回标签。"
        var calendar = text(80); calendar["description"] = "沿用当前时间轴与原文共同支持的纪年名；年号数与start/end.year同制。例如建安十二年用calendar=建安、year=12。原书年号的月日仍属原历，单换公元年份不能证明公历月日。原文用不同纪年时分开记录，若需换算须有对应日期的依据。"
        var order = integer; order["minimum"] = 0; order["maximum"] = 1_000_000_000
        var span = object(["startAnchorID": id, "endAnchorID": id], required: ["startAnchorID"])
        span["description"] = "只用于原文位置刻度；与自拟叙事序号、日期二选一。使用本字段时不填narrativeStart/end、start/end/calendar，narrativeDomain省略或为source-order；独立叙事刻度省略本字段。"
        let kind: [String: Any] = ["type": "string", "enum": ["point", "interval", "uncertainRange"],
            "description": "point定位到一个日期、月份或年份，填start，end可省略。uncertainRange表示事件可能发生在两端之间，必须同时填写start/end，包含两个边界。interval表示事件实际持续的时间；只知一端时仅填已知端。"]
        var result = object(["sourceText": source, "calendar": calendar, "start": date, "end": date, "precision": ["type": "string", "enum": ["unknown", "year", "month", "day", "narrative"]],
            "uncertainty": ["type": "string", "enum": ["exact", "approximate", "disputed", "unknown"]], "kind": kind,
            "narrativeStart": order, "narrativeEnd": order,
            "sourceSpan": span,
            "narrativeDomain": ["type": "string", "maxLength": 80, "description": "叙事序号的共同基准。优先source-order，此时narrativeStart/end使用已提供原文的order，且须对应sourceAnchorIDs。章回号、自拟阶段号不能混为原文order；确需独立刻度须分别命名，不能混排。"],
            "assertion": attribution["assertion"]!, "explanation": text().merging(["description": "读者会直接看到这段话。用自然语言说明原文如何支持时间或可能的范围，以及无法确认之处。字段名、枚举值和保存操作留在表单。"], uniquingKeysWith: { _, new in new })],
            required: ["sourceText", "precision", "uncertainty", "kind", "assertion", "explanation"])
        result["description"] = "保存原书的历法和实际精度。在位年数、年龄、历时属于时长。只知年份用year；只知年月用month，省略day。季节、干支等保留原词，缺少依据的月日不填数字。事件的原文位置由出处另行生成。缺少可定位的纪年时用precision=narrative和sourceSpan={startAnchorID,可选endAnchorID}。unknown不填数字边界且uncertainty=unknown。explicit要求原文明示这个实际事件的相应精度。预定日期直接证明约定。由上下文推算实际日期时，用inferred及推算依据。"
        return result
    }
    static var attribution: [String: Any] { ["sourceAnchorIDs": nonemptyArray(id), "assertion": ["type": "string", "enum": ["explicit", "inferred", "unknown"]], "explanation": text()] }
    static var presence: [String: Any] {
        var fields = attribution; fields.merge(["id": id, "entityID": id, "placeID": id, "eventID": id, "extent": extent, "action": text()]) { _, next in next }
        return object(fields, required: ["id", "entityID", "extent", "action", "sourceAnchorIDs", "assertion", "explanation"])
    }
    static var participation: [String: Any] {
        var fields = attribution; fields.merge(["id": id, "entityID": id, "eventID": id, "role": text(400), "extent": extent]) { _, next in next }
        return object(fields, required: ["id", "entityID", "eventID", "role", "sourceAnchorIDs", "assertion", "explanation"])
    }
    static var eventMetadata: [String: Any] {
        var fields = attribution; var eventType = id; eventType["description"] = "可省略；只能使用本书实际定义或本批新增的类型ID，不能因对象kind为event就填event。"
        var phase = integer; phase["description"] = "只表示parentEventID下的子阶段顺序；没有parentEventID不能填。事件全线先后请用extent的narrativeStart/end，不能用phaseOrder冒充。"
        var area = object(["title": text(140), "placeIDs": array(id, maximum: 16), "sourceAnchorIDs": array(id, maximum: 8), "explanation": text()])
        area["description"] = "可选范围示意，随此事件筛选。原文确实支持覆盖或四向关系时才用。placeIDs按外圈顺序列3–16个不同的有参考坐标的已有或同批地点，首尾不重复。区域原文锚点应点名这些地点，explanation说清范围关系和坐标是参考，不能把连接关系说成实测边界。只有行进方向就用路线。"
        var inferredExtent = extent
        var inferredProperties = inferredExtent["properties"] as? [String: Any] ?? [:]
        var endCalendar = text(80)
        endCalendar["description"] = "仅跨年号的uncertainRange使用。calendar及precision描述start；endCalendar描述end的年号，end自身的month/day决定其精度。两端均需原文依据，说明改元关系及原文怎样限定事件。"
        inferredProperties["endCalendar"] = endCalendar
        inferredExtent["properties"] = inferredProperties
        inferredExtent["description"] = "assertion=inferred。sourceText取锚点中的一条逐字时语，explanation说明理由。跨年号用uncertainRange并分填calendar/start和endCalendar/end，精度可不同。附上两端及事件先后的出处，沿用原书纪年。"
        var inferredDate = object(["extent": inferredExtent, "sourceAnchorIDs": nonemptyArray(id)], required: ["extent", "sourceAnchorIDs"])
        inferredDate["description"] = "原文未直接给事件日期时可补。推测用到的日期上下文和相对时间线索写在inferredDate.sourceAnchorIDs。只补日期时沿用事件外层的sourceAnchorIDs、既有extent与assertion。只有先后顺序时不填此项。"
        var day = object(["text": text(48), "sourceAnchorID": id,
                          "role": ["type": "string", "enum": ["occurrence", "agreement"]]], required: ["text", "sourceAnchorID", "role"])
        day["description"] = "原文直接记录该事件的月和日且未记年份时使用。text为逐字月日，sourceAnchorID指含日期及该日动作或日记开头的短原句。role为实际发生occurrence，或事件本身记载约期agreement。原文位置仍按事件出处；无需为月日另找年份。已有叙事extent保留。"
        fields.merge(["eventID": id, "typeID": eventType, "kind": text(80), "parentEventID": id, "phaseOrder": phase, "extent": extent,
                      "recordedDay": day, "inferredDate": inferredDate, "area": area]) { _, next in next }
        var result = object(fields, required: ["eventID", "kind", "sourceAnchorIDs", "assertion", "explanation"])
        result["description"] = "复用eventID补充缺失元数据；已有extent/typeID/parentEventID/phaseOrder不覆盖。sourceAnchorIDs必须是已存在或同批anchors声明的真实锚点ID，不能为空，也不是unitID或sourceRef。已有记录的变更由宿主审阅。"
        return result
    }
    static let routeProgress: [String: Any] = ["type": "string", "enum": SpatialRouteProgress.allCases.map(\.rawValue),
        "description": "行动进程。arrived须有原文证明同一主体抵达终点，underway仅记主体已出发而未确认抵达，planned是计划或提议，dispatched是派遣他人且原文未确认该人抵达。证据未区分时省略。进程与地图线条、坐标及日期的精度相互独立。"]
    static var relationMetadata: [String: Any] {
        var spatial = object(["kind": text(80), "actorIDs": array(id), "viaPlaceIDs": array(id), "eventID": id, "progress": routeProgress],
                             required: ["kind", "actorIDs", "viaPlaceIDs"])
        spatial["description"] = "可选地图行动：关系fromID→toID是已有地点，途经点按顺序；参与者、事件复用共享ID。kind自由描述进攻、撤退、调兵等；线是方向示意，不冒充实测道路。推演路线用关系元数据assertion=inferred并说明；坐标由地点提供，locationNote注明现代参考或约略位置。"
        var fields = attribution; fields.merge(["id": id, "relationID": id, "validity": extent, "spatial": spatial]) { _, next in next }
        return object(fields, required: ["id", "relationID", "validity", "sourceAnchorIDs", "assertion", "explanation"])
    }
    static var provenance: [String: Any] { object(["label": text(), "url": text(), "workTitle": text(), "locator": text()], required: ["label"]) }
    static func eventPlaceLinks(includeSpelling: Bool) -> [String: Any] {
        var fields: [String: Any] = ["eventID": id, "placeIDs": array(id, maximum: 8)]
        var description = "用回执中的已有事件与地点ID，只增补事件的placeIDs。沿用原标题、日期和出处。"
        if includeSpelling {
            fields["spellingMatches"] = array(object(["placeID": id, "unitID": id, "sourceName": text(100)]), maximum: 8)
            description += "possibleSpelling须先核实确为同地，再按回执逐字填spellingMatches。"
        }
        var result = array(object(fields, required: ["eventID", "placeIDs"]), maximum: 24)
        result["description"] = description
        return result
    }
    static var knowledge: [String: Any] { knowledge(includePlaceSpelling: true) }
    private static func knowledge(includePlaceSpelling: Bool) -> [String: Any] {
        var layers = array(object(["id": id, "kind": text(80), "title": text(400), "markdown": text(128_000), "sourceAnchorIDs": array(id), "sourceLabel": text(), "parallelGroupID": id, "provenance": provenance], required: ["id", "kind", "title", "markdown", "sourceAnchorIDs", "sourceLabel"]))
        layers["description"] = "需已有逐段阅读回执。source_read提供原文，不产生回执。整理事件、时间轴、地图与出处可直接使用其他字段。"
        var alignments = array(object(["id": id, "sourceAnchorIDs": array(id), "title": text(400), "markdown": text(128_000), "provenance": provenance, "status": text(80)], required: ["id", "sourceAnchorIDs", "title", "markdown", "status"]))
        alignments["description"] = "需已有逐段阅读回执。工作台可以直接组合原文出处与已保存内容。"
        return object(["newTypeIDs": array(id), "newEntityIDs": array(id), "newEventIDs": array(id), "newRelationIDs": array(id), "types": array(type), "entities": array(entity), "events": array(event), "relations": array(relation),
            "eventPlaceLinks": eventPlaceLinks(includeSpelling: includePlaceSpelling),
            "anchors": array(sourceAnchor),
            "presences": array(presence), "participations": array(participation), "eventMetadata": array(eventMetadata), "relationMetadata": array(relationMetadata),
            "layers": layers, "alignments": alignments], required: [])
    }
    static var knowledgeDraft: [String: Any] {
        var result = object(["types": array(type), "entities": array(entity), "events": array(event),
                             "relations": array(relation), "anchors": array(sourceAnchor)], required: [])
        // The projection advertises common fields without disabling advanced
        // writes. The complete validator still checks submitted fields.
        result["additionalProperties"] = true
        return result
    }

    static var relationDraft: [String: Any] {
        var result = object(["relations": array(relation)], required: [])
        result["description"] = "人物、事件和观点之间的共享连线。复用已有fromID和toID，新增关系填create:true；跨页依据分成各自的evidence项。"
        result["additionalProperties"] = true
        return result
    }
    /// Small projection of the same accepted wire form, backed by the full
    /// proposal validator. Advanced fields can still be discovered or sent.
    static var calendarDraft: [String: Any] {
        var metadata = eventMetadata
        if var fields = metadata["properties"] as? [String: Any] {
            for key in ["area", "typeID", "parentEventID", "phaseOrder"] { fields.removeValue(forKey: key) }
            metadata["properties"] = fields
        }
        metadata["additionalProperties"] = true
        var datedEvent = event
        datedEvent["description"] = "只梳理事件和时间时，人物和地点可直接写入标题或摘要，placeIDs和participantIDs可先填空数组；确实需要人物、地图联动时再补共享对象与关系。"
        var participant = participation
        if var fields = participant["properties"] as? [String: Any] {
            fields.removeValue(forKey: "extent")
            participant["properties"] = fields
        }
        participant["additionalProperties"] = true
        participant["description"] = "用已有人物或本批人物entityID与eventID填写具体作用，sourceAnchorIDs引用支持这次参与的锚点。人物作用不要求该人物与主事件有相同的日期。"
        var person = entity
        if var fields = person["properties"] as? [String: Any] {
            for key in ["latitude", "longitude", "locationNote"] { fields.removeValue(forKey: key) }
            person["properties"] = fields
        }
        person["additionalProperties"] = true
        person["description"] = "复用已有身份。新增人物在该条填create:true。typeID用已保存或同批声明的类型ID。无新增属性可用properties:{}。"
        var schema = object(["newEventIDs": array(id), "events": array(datedEvent), "anchors": array(sourceAnchor),
                             "eventMetadata": array(metadata), "newEntityIDs": array(id), "entities": array(person),
                             "participations": array(participant), "types": array(type), "relations": array(relation)], required: [])
        schema["additionalProperties"] = true
        schema["description"] = "新增事件只提交新增行，在对应记录填create:true。事件日期、出处、人物与关系可直接提交；其他知识字段可逐项查询。"
        return schema
    }
    static var graph: [String: Any] {
        object(["createNodes": array(object(["clientID": id, "title": text(400), "targetID": id, "documentIDs": array(id), "x": number, "y": number], required: ["clientID", "title", "x", "y"])),
            "attachments": array(object(["nodeID": id, "documentIDs": array(id), "mode": ["type": "string", "enum": ["attach", "detach"]]])),
            "connections": array(object(["clientID": id, "fromNodeID": id, "toNodeID": id, "label": text(400)])),
            "moves": array(object(["nodeID": id, "x": number, "y": number])), "renames": array(object(["nodeID": id, "title": text(400)])), "removeNodeIDs": array(id), "removeEdgeIDs": array(id),
            "createGroups": array(object(["clientID": id, "title": text(400), "nodeIDs": array(id), "childGroupIDs": array(id)])),
            "moveGroups": array(object(["groupID": id, "deltaX": number, "deltaY": number]))], required: [])
    }
    static var documents: [String: Any] {
        object(["create": array(object(["clientID": id, "title": text(400), "markdown": text(128_000), "linkedIDs": array(id), "evidence": array(evidence)], required: ["clientID", "title", "markdown"])),
            "edits": array(object(["documentID": id, "expectedHash": text(64), "mode": ["type": "string", "enum": ["replace", "append"]], "markdown": text(128_000)]))], required: [])
    }
    static var bookScheme: [String: Any] {
        let execution = object(["stepIndex": integer, "actionID": text(128), "configuration": strings, "maxAttempts": integer], required: ["stepIndex", "actionID"])
        let method = object(["id": id, "name": text(400), "goal": text(), "steps": array(text(), maximum: 24), "executions": array(execution, maximum: 24)], required: ["id", "name", "goal", "steps"])
        let view = object(["id": id, "title": text(400), "kind": ["type": "string", "enum": ComponentKind.allCases.map(\.rawValue)], "typeIDs": array(id), "rendererID": text(128), "scope": text(80), "configuration": strings, "composition": CompositionSchema.definition], required: ["id", "title", "kind"])
        let profile = object(["genres": array(["type": "string", "enum": BookGenre.allCases.map(\.rawValue)]), "customGenres": array(text(80)), "entityTypeIDs": array(id), "locationTypeIDs": array(id), "methodIDs": array(id), "rendererIDs": array(id), "timeSystem": text(80), "avoidsSpoilers": ["type": "boolean"]], required: ["genres", "customGenres", "entityTypeIDs", "locationTypeIDs", "methodIDs", "rendererIDs", "avoidsSpoilers"])
        return object(["types": array(bookType), "methods": array(method), "views": array(view), "plan": object(["methodIDs": array(id), "rationale": text(8000), "focus": array(text(400))]), "profile": profile], required: [])
    }
    static func schemas(names: Set<String>) -> [[String: Any]] {
        names.sorted().compactMap { name in
            let schema: [String: Any]
            switch name { case "knowledge_changes_propose": schema = knowledge(includePlaceSpelling: false); case "graph_changes_propose": schema = graph
            case "document_changes_propose": schema = documents; case "book_scheme_propose": schema = bookScheme; default: return nil }
            guard let group = ReadingProposalTools.group(for: name) else { return nil }
            var fields: [String: Any] = [group.rawValue: schema]
            // Cross-group atomic companions are typed by the host decoder. Their
            // detailed schemas can be requested instead of repeated four times.
            for other in [ControlledChangeGroup.knowledge, .graph, .documents, .bookScheme] where other != group {
                fields[other.rawValue] = ["type": "object", "description": "可选同笔原子搭配，结构可用capabilities_list(schemaFor:\"\(other.rawValue)\")查询；仍须宿主授予该组权限。", "additionalProperties": true]
            }
            var parameters = object(["batch": object(fields, required: [group.rawValue])])
            if group == .knowledge {
                parameters = object(["batch": object(fields, required: [group.rawValue]),
                    "saveCoreOnly": ["type": "boolean", "description": "可选且须明确为true：仅限knowledge单组，先保存基础要素/事件/关系/锚点，所有坐标、时间和阅读附加原稿随回执保留待补；不表示全部完成，不免除校验或已有资料审阅。"],
                    "saveNewOnly": ["type": "boolean", "description": "仅限单组knowledge。混有旧记录的修改时设true可先保存独立的新增记录和对应日期，旧记录的改动随回执保留待审阅。纯新增可省略。与saveCoreOnly二选一。"]], required: ["batch"])
            }
            let purpose = group == .knowledge ? "为原文要素、事件与共享关系提出变更。阅读工作台的有向关系用batch.knowledge.relations。"
                : group == .graph ? "编辑导图节点、物理连线、坐标和文档挂载。fromNodeID和toNodeID指实际导图节点。"
                : ""
            return ["type": "function", "function": ["name": name, "description": purpose + "按batch结构提出具体变更；新文档和挂载节点须同批，局部clientID不可跨批引用。已有笔记修改须真实expectedHash和宿主审阅；applied=true才表示已保存。", "parameters": parameters]]
        }
    }
}

extension ReadingQuerySession {
    func validateProposal(name: String, data: Data) throws {
        let batch = try ReadingProposalTools.decode(name: name, arguments: data)
        guard let project, let scoped = scopedKnowledgeProject() else { throw invalid("宿主未提供冻结范围的项目，不能准备变更。") }
        let admitted = (try TemporalKnowledgeRuntime.objectIDs(in: scoped, boundary: KnowledgeReadBoundary(allowedUnitIDs: Set(snapshot.unitIDs)))).union(readableDocumentIDs)
        let newObjects = Set((batch.knowledge?.newEntityIDs ?? []) + (batch.knowledge?.newEventIDs ?? []) + (batch.documents?.create ?? []).map(\.clientID))
        let targets = admitted.union(newObjects)
        let known = Set(project.entities.map(\.id) + project.events.map(\.id) + project.documents.map(\.id))
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let root = raw["batch"] == nil ? "$" : "$.batch"
        func groupPath(_ group: String) -> String { raw["batch"] != nil || raw[group] != nil ? root + "." + group : root }
        var references: [(path: String, id: String)] = []
        func add(_ id: String?, _ path: String) { if let id { references.append((path, id)) } }
        func addList(_ ids: [String], _ path: String) { for (index, id) in ids.enumerated() { add(id, path + "[\(index)]") } }
        if let k = batch.knowledge {
            let p = groupPath("knowledge")
            for (i, v) in (k.entities ?? []).enumerated() { add(v.id, p + ".entities[\(i)].id") }
            for (i, v) in (k.events ?? []).enumerated() {
                let path = p + ".events[\(i)]"
                add(v.id, path + ".id"); addList(v.placeIDs, path + ".placeIDs"); addList(v.participantIDs, path + ".participantIDs")
            }
            for (i, v) in (k.eventPlaceLinks ?? []).enumerated() {
                let path = p + ".eventPlaceLinks[\(i)]"
                add(v.eventID, path + ".eventID"); addList(v.placeIDs, path + ".placeIDs")
                addList(v.spellingMatches?.map(\.placeID) ?? [], path + ".spellingMatches.placeID")
            }
            for (i, v) in (k.relations ?? []).enumerated() { add(v.fromID, p + ".relations[\(i)].fromID"); add(v.toID, p + ".relations[\(i)].toID") }
            for (i, v) in (k.presences ?? []).enumerated() {
                let path = p + ".presences[\(i)]"
                add(v.entityID, path + ".entityID"); add(v.placeID, path + ".placeID"); add(v.eventID, path + ".eventID")
            }
            for (i, v) in (k.participations ?? []).enumerated() { add(v.entityID, p + ".participations[\(i)].entityID"); add(v.eventID, p + ".participations[\(i)].eventID") }
            for (i, v) in (k.eventMetadata ?? []).enumerated() {
                let path = p + ".eventMetadata[\(i)]"
                add(v.eventID, path + ".eventID"); add(v.parentEventID, path + ".parentEventID")
                addList(v.area?.placeIDs ?? [], path + ".area.placeIDs")
            }
            for (i, v) in (k.relationMetadata ?? []).enumerated() {
                guard let spatial = v.spatial else { continue }
                let path = p + ".relationMetadata[\(i)].spatial"
                add(spatial.eventID, path + ".eventID"); addList(spatial.actorIDs, path + ".actorIDs"); addList(spatial.viaPlaceIDs, path + ".viaPlaceIDs")
            }
        }
        for (i, v) in (batch.documents?.create ?? []).enumerated() { addList(v.linkedIDs ?? [], groupPath("documents") + ".create[\(i)].linkedIDs") }
        for (i, v) in (batch.graph?.createNodes ?? []).enumerated() {
            let path = groupPath("graph") + ".createNodes[\(i)]"
            add(v.targetID, path + ".targetID"); addList(v.documentIDs ?? [], path + ".documentIDs")
        }
        for (i, v) in (batch.graph?.attachments ?? []).enumerated() { addList(v.documentIDs, groupPath("graph") + ".attachments[\(i)].documentIDs") }
        let identities = scoped.entities.map { ReadingProposalReferenceError.Candidate(id: $0.id, name: String($0.name.prefix(40)), kind: "entity") }
            + scoped.events.map { .init(id: $0.id, name: String($0.name.prefix(40)), kind: "event") }
            + project.documents.filter { readableDocumentIDs.contains($0.id) }.map { .init(id: $0.id, name: String($0.title.prefix(40)), kind: "document") }
        do { try ReadingProposalReferenceError.check(references, allowed: targets, known: known, identities: identities) }
        catch let reference as ReadingProposalReferenceError {
            let evidence = literalProposalEvidenceIssues(in: raw)
            guard !evidence.isEmpty else { throw reference }
            throw ReadingProposalPreflightError(issues: reference.receiptIssues + evidence.map { $0.mapValues { $0 as Any } }, underlying: reference)
        }
        var metadataConflicts: [[String: String]] = []
        if let metadata = batch.knowledge?.eventMetadata {
            let previous = Dictionary((scoped.temporalKnowledge?.eventMetadata ?? []).map { ($0.eventID, $0) }, uniquingKeysWith: { first, _ in first })
            var conflicts: [[String: String]] = []
            for (index, value) in metadata.enumerated() {
                guard let old = previous[value.eventID], old.assertion != value.assertion,
                      old.assertion != .unknown, value.assertion != .unknown else { continue }
                if conflicts.count < 4 {
                    conflicts.append(["path": groupPath("knowledge") + ".eventMetadata[\(index)].assertion", "eventID": value.eventID,
                        "currentValue": old.assertion.rawValue, "proposedValue": value.assertion.rawValue,
                        "reason": "这是事件本身已有的依据分类，应保持currentValue。有上下文支持的推测日期请用inferredDate；保留已有的extent和事件assertion。"])
                }
            }
            metadataConflicts = conflicts
        }
        func requireTargets(_ ids: [String]) throws {
            let undeclared = Set(ids).subtracting(targets).subtracting(known).sorted()
            guard undeclared.isEmpty else { throw invalid("以下ID既不是已有对象，也未在本批声明为新增：" + undeclared.prefix(8).joined(separator: "、") + "。新增实体和事件须提供对应记录，并在该条填写create:true。请保持原文范围。") }
            guard ids.allSatisfy(targets.contains) else { throw invalid("变更引用了冻结范围之外的已有对象；请先切换范围。") }
        }
        if let knowledge = batch.knowledge {
            if let updates = knowledge.eventPlaceLinks, !updates.isEmpty {
                let admits = try snapshot.savedEvidenceAdmitter(in: project)
                let issues = ReadingEventPlaceLinks.issues(updates, in: scoped, admits: admits,
                    path: raw["batch"] == nil ? "/eventPlaceLinks" : "/batch/knowledge/eventPlaceLinks")
                if !issues.isEmpty { throw ReadingToolArgumentError(issues: issues, rawArguments: nil) }
            }
            try requireTargets((knowledge.entities ?? []).map(\.id) + (knowledge.events ?? []).map(\.id))
            try requireTargets((knowledge.events ?? []).flatMap { $0.placeIDs + $0.participantIDs })
            try requireTargets((knowledge.relations ?? []).flatMap { [$0.fromID, $0.toID] })
            try requireTargets((knowledge.presences ?? []).flatMap { [$0.entityID] + [$0.placeID, $0.eventID].compactMap { $0 } })
            try requireTargets((knowledge.participations ?? []).flatMap { [$0.entityID, $0.eventID] })
            try requireTargets((knowledge.eventMetadata ?? []).flatMap { [$0.eventID] + [$0.parentEventID].compactMap { $0 } + ($0.area?.placeIDs ?? []) })
            try requireTargets((knowledge.relationMetadata ?? []).flatMap { $0.spatial?.referenceIDs ?? [] })
            let relations = Set(scoped.relations.filter { admitted.contains($0.fromID) && admitted.contains($0.toID) }.map(\.id)).union(knowledge.newRelationIDs ?? [])
            guard (knowledge.relations ?? []).allSatisfy({ relations.contains($0.id) }),
                  (knowledge.relationMetadata ?? []).allSatisfy({ relations.contains($0.relationID) }) else { throw invalid("变更引用了范围外的关系。") }
        }
        for document in batch.documents?.create ?? [] { try requireTargets(document.linkedIDs ?? []) }
        if let graph = batch.graph {
            let nodes = Set(project.nodes.filter { admitsNode($0.id, admitted: admitted, project: project) }.map(\.id))
                .union((graph.createNodes ?? []).map(\.clientID))
            func requireNodes(_ ids: [String]) throws {
                guard ids.allSatisfy(nodes.contains) else { throw invalid("画布变更引用了本次范围外节点；未执行。") }
            }
            for node in graph.createNodes ?? [] { try requireTargets([node.targetID].compactMap { $0 } + (node.documentIDs ?? [])) }
            for attachment in graph.attachments ?? [] { try requireNodes([attachment.nodeID]); try requireTargets(attachment.documentIDs) }
            try requireNodes((graph.connections ?? []).flatMap { [$0.fromNodeID, $0.toNodeID] } + (graph.moves ?? []).map(\.nodeID) + (graph.renames ?? []).map(\.nodeID) + (graph.removeNodeIDs ?? []))
            for edgeID in graph.removeEdgeIDs ?? [] {
                guard let edge = project.edges.first(where: { $0.id == edgeID }) else { throw invalid("要删除的连线不存在。") }
                try requireNodes([edge.fromID, edge.toID])
            }
            let groups = Dictionary((project.graphGroups ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let newGroups = Set((graph.createGroups ?? []).map(\.clientID))
            func requireGroups(_ ids: [String]) throws {
                var pending = ids, seen = Set<String>()
                while let id = pending.popLast() {
                    if newGroups.contains(id) || !seen.insert(id).inserted { continue }
                    guard let group = groups[id] else { throw invalid("布局组不存在。") }
                    try requireNodes(group.nodeIDs); pending += group.childGroupIDs
                }
            }
            for group in graph.createGroups ?? [] { try requireNodes(group.nodeIDs); try requireGroups(group.childGroupIDs) }
            try requireGroups((graph.moveGroups ?? []).map(\.groupID))
        }
        var issues = literalProposalEvidenceIssues(in: raw)
        if let knowledge = batch.knowledge {
            let proposed = Set((knowledge.anchors ?? []).map(\.clientID))
            let anchors = Dictionary(((project.readingExperience?.anchors ?? []) + (project.temporalKnowledge?.anchors ?? [])).map { ($0.id, $0) },
                                     uniquingKeysWith: { first, _ in first })
            let path = raw["batch"] == nil ? "" : "/batch/knowledge"
            func check(_ ids: [String], at field: String) {
                for (i, id) in ids.enumerated() where !proposed.contains(id) && issues.count < 32 {
                    if let anchor = anchors[id], wasSuppliedForProposal(anchor.unitID, anchor.quote) { continue }
                    issues.append(["path": path + field + "/\(i)", "pathBase": "tool_arguments", "anchorID": String(id.prefix(128)),
                        "reason": "使用本批anchors中已经声明的clientID，或有本轮原文支持的已保存锚点。原文编号可填到anchors的sourceRef，再在这里填对应clientID。"])
                }
            }
            for (i, row) in (knowledge.presences ?? []).enumerated() { check(row.sourceAnchorIDs, at: "/presences/\(i)/sourceAnchorIDs") }
            for (i, row) in (knowledge.participations ?? []).enumerated() { check(row.sourceAnchorIDs, at: "/participations/\(i)/sourceAnchorIDs") }
            for (i, row) in (knowledge.eventMetadata ?? []).enumerated() {
                check(row.sourceAnchorIDs, at: "/eventMetadata/\(i)/sourceAnchorIDs")
                check(row.inferredDate?.sourceAnchorIDs ?? [], at: "/eventMetadata/\(i)/inferredDate/sourceAnchorIDs")
            }
            for (i, row) in (knowledge.relationMetadata ?? []).enumerated() { check(row.sourceAnchorIDs, at: "/relationMetadata/\(i)/sourceAnchorIDs") }
            for (i, row) in (knowledge.layers ?? []).enumerated() { check(row.sourceAnchorIDs, at: "/layers/\(i)/sourceAnchorIDs") }
            for (i, row) in (knowledge.alignments ?? []).enumerated() { check(row.sourceAnchorIDs, at: "/alignments/\(i)/sourceAnchorIDs") }
        }
        if !issues.isEmpty { throw ReadingProposalEvidenceError(issues: issues) }
        let temporalIssues = try temporalFormIssues(in: data)
        if !temporalIssues.isEmpty { throw ReadingProposalTemporalError(issues: temporalIssues, metadataIssues: metadataConflicts) }
        if !metadataConflicts.isEmpty { throw ReadingProposalMetadataError(issues: metadataConflicts) }
        for edit in batch.documents?.edits ?? [] {
            guard readableDocumentIDs.contains(edit.documentID), documentHashes[edit.documentID] == edit.expectedHash else { throw invalid("修改已有笔记前须在本次授权范围内读取正文并使用其真实hash。") }
        }
    }

    private func wasSuppliedForProposal(_ id: String, _ quote: String) -> Bool {
        !quote.isEmpty && sourceExcerpts.contains { $0.0 == id && SourceTextLiteral.contains(quote, in: $0.1) }
    }

    func literalProposalEvidenceIssues(in raw: [String: Any]) -> [[String: String]] {
        var issues: [[String: String]] = []
        let references = sourceReferences.keys.sorted()
        func scan(_ value: Any, path: String, depth: Int) {
            guard issues.count < 32, depth < 32 else { return }
            if let object = value as? [String: Any] {
                if let id = object["unitID"] as? String, let quote = object["quote"] as? String, !wasSuppliedForProposal(id, quote) {
                    var issue = ["path": String(path.prefix(240)), "unitID": String(id.prefix(200)), "quotePreview": String(quote.prefix(120)),
                        "reason": "请用该单元中实际提供的逐字原文，或选能支持这条记录的已提供原句编号。"]
                    let matches = Set(sourceExcerpts.filter { SourceTextLiteral.contains(quote, in: $0.1) }.map { $0.0 })
                    if matches.count == 1, let actual = matches.first {
                        issue["matchingSuppliedUnitID"] = actual
                        issue["reason"] = "另一个本次已提供的单元有完全相同的原句；核对记录依据后只改unitID即可。"
                        if let ref = references.filter({ key in
                            guard let proof = sourceReferences[key], proof.unitID == actual else { return false }
                            return SourceTextLiteral.contains(quote, in: proof.quote) && wasSuppliedForProposal(actual, proof.quote)
                        }).min(by: { sourceReferences[$0]!.quote.utf8.count < sourceReferences[$1]!.quote.utf8.count }) {
                            issue["matchingSuppliedSourceRef"] = ref
                        }
                    } else if let ref = references.first(where: { key in
                        guard let proof = sourceReferences[key], proof.unitID == id else { return false }
                        return sourceExcerpts.contains { $0.0 == id && $0.1.utf8.elementsEqual(proof.quote.utf8) }
                    }) {
                        issue["suppliedUnitSourceRef"] = ref
                        issue["reason"] = "该单元的手写引文不逐字匹配。可引用题意相符的已提供原句编号，或逐字核对后更新这里。"
                    }
                    issues.append(issue)
                }
                for key in object.keys.sorted() { scan(object[key]!, path: path + "." + key, depth: depth + 1) }
            } else if let rows = value as? [Any] {
                for (index, child) in rows.enumerated() { scan(child, path: path + "[\(index)]", depth: depth + 1) }
            }
        }
        scan(raw, path: "$", depth: 0)
        return issues
    }
}
