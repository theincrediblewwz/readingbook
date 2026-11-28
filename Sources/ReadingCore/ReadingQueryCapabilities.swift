import Foundation
import CoreFoundation

/// Only the renderer can supply real visibility; project membership is not visibility.
public struct ReadingVisibleConnection: Codable, Hashable, Sendable {
    public var fromID: String
    public var toID: String
    public var label: String
    public init(fromID: String, toID: String, label: String) { self.fromID = fromID; self.toID = toID; self.label = label }
}
public struct ReadingVisibleObjectsSnapshot: Codable, Hashable, Sendable {
    public var rendererID: String
    public var objectIDs: [String]
    public var partial: Bool
    public var description: String
    public var nodeIDs: [String]
    /// Host-only render ownership, never included in model tool payloads.
    public var contextID: String?
    public var connections: [ReadingVisibleConnection]?
    public init(rendererID: String, objectIDs: [String], partial: Bool = false, description: String = "", nodeIDs: [String] = [], contextID: String? = nil, connections: [ReadingVisibleConnection]? = nil) {
        self.rendererID = rendererID; self.objectIDs = objectIDs; self.partial = partial; self.description = description
        self.nodeIDs = nodeIDs
        self.contextID = contextID
        self.connections = connections
    }
}
public enum ReadingWorkspaceObservationStatus: String, Codable, Hashable, Sendable {
    case pending, ready, empty, obscured, failed, unsupported
    public var permitsVisibility: Bool { self == .ready || self == .empty }
}
public struct ReadingWorkspaceSnapshot: Codable, Hashable, Sendable {
    public var bookID: String
    public var sourceHash: String
    public var rendererID: String?
    public var selectedObjectIDs: [String]
    public var context: ReadingContext?
    public var visibleObjects: ReadingVisibleObjectsSnapshot?
    public var selectedNodeIDs: [String]
    public var timeAxis: String?
    public var timeFrom: Double?
    public var timeTo: Double?
    public var currentTime: Double?
    public var mapViewports: [ReadingMapViewport]?
    public var timeWindows: [ReadingViewTimeWindow]?
    public var sourceScopeTitle: String?
    public var observationStatus: ReadingWorkspaceObservationStatus?
    public var presentation: ReadingPresentationLayout?
    public init(bookID: String, sourceHash: String, rendererID: String? = nil, selectedObjectIDs: [String] = [], context: ReadingContext? = nil, visibleObjects: ReadingVisibleObjectsSnapshot? = nil, selectedNodeIDs: [String] = [], timeAxis: String? = nil, timeFrom: Double? = nil, timeTo: Double? = nil, currentTime: Double? = nil, mapViewports: [ReadingMapViewport]? = nil, timeWindows: [ReadingViewTimeWindow]? = nil, sourceScopeTitle: String? = nil, observationStatus: ReadingWorkspaceObservationStatus? = nil, presentation: ReadingPresentationLayout? = nil) {
        self.bookID = bookID; self.sourceHash = sourceHash; self.rendererID = rendererID; self.selectedObjectIDs = selectedObjectIDs
        self.context = context; self.visibleObjects = visibleObjects
        self.selectedNodeIDs = selectedNodeIDs
        self.timeAxis = timeAxis; self.timeFrom = timeFrom; self.timeTo = timeTo; self.currentTime = currentTime
        self.mapViewports = mapViewports; self.timeWindows = timeWindows; self.sourceScopeTitle = sourceScopeTitle
        self.observationStatus = observationStatus
        self.presentation = presentation
    }
}
public struct ReadingHostToolAccess: Sendable {
    public var savesWorkbenchInBackground: Bool
    public var allowsWorkbenchStart: Bool
    public var viewActions: Set<String>
    public var performViewAction: @Sendable (String, Data) async throws -> Data
    public var readWorkspace: (@Sendable () async throws -> ReadingWorkspaceSnapshot?)?
    public var readWorkbenchContents: (@Sendable () async throws -> ReadingWorkbenchContents?)?
    public var initialWorkbenchContents: ReadingWorkbenchContents?
    /// Optional same-render observation for a live screen check. Separate
    /// awaits could combine a new card with the previous renderer state.
    public var readWorkspaceWithWorkbench: (@Sendable () async throws -> (ReadingWorkspaceSnapshot?, ReadingWorkbenchContents?))?
    /// Optional, bounded local settlement after opening. It never calls a model
    /// or changes the reader's navigation to obtain an observation.
    public var readWorkspaceAfterOpening: (@Sendable (String) async throws -> ReadingWorkspaceSnapshot?)?
    var defersWorkspaceObservation: Bool {
        savesWorkbenchInBackground && readWorkspace == nil && readWorkspaceWithWorkbench == nil
    }
    public init(viewActions: Set<String>, performViewAction: @escaping @Sendable (String, Data) async throws -> Data,
                readWorkspace: (@Sendable () async throws -> ReadingWorkspaceSnapshot?)? = nil,
                readWorkspaceAfterOpening: (@Sendable (String) async throws -> ReadingWorkspaceSnapshot?)? = nil,
                readWorkbenchContents: (@Sendable () async throws -> ReadingWorkbenchContents?)? = nil,
                initialWorkbenchContents: ReadingWorkbenchContents? = nil,
                readWorkspaceWithWorkbench: (@Sendable () async throws -> (ReadingWorkspaceSnapshot?, ReadingWorkbenchContents?))? = nil,
                savesWorkbenchInBackground: Bool = false, allowsWorkbenchStart: Bool = false) {
        self.savesWorkbenchInBackground = savesWorkbenchInBackground
        self.allowsWorkbenchStart = allowsWorkbenchStart
        self.viewActions = viewActions; self.performViewAction = performViewAction
        self.readWorkspace = readWorkspace
        self.readWorkspaceAfterOpening = readWorkspaceAfterOpening
        self.readWorkbenchContents = readWorkbenchContents
        self.initialWorkbenchContents = initialWorkbenchContents
        self.readWorkspaceWithWorkbench = readWorkspaceWithWorkbench
    }
}
/// The host prepares previews and may commit explicitly authorized new content.
/// Approval/commit credentials are never model tools or arguments.
public struct ReadingProposalToolAccess: Sendable {
    public var proposalTools: Set<String>
    public var prepare: @Sendable (String, Data) async throws -> Data
    public var currentProject: (@Sendable () async throws -> BookProject?)?
    /// Host-only suspension. A reviewed result resumes the existing conversation,
    /// source evidence and task budget; it is never a model-callable approval.
    public var awaitReview: (@Sendable (String) async throws -> Data)?
    public init(proposalTools: Set<String>, prepare: @escaping @Sendable (String, Data) async throws -> Data,
                currentProject: (@Sendable () async throws -> BookProject?)? = nil,
                awaitReview: (@Sendable (String) async throws -> Data)? = nil) {
        self.proposalTools = proposalTools; self.prepare = prepare
        self.currentProject = currentProject
        self.awaitReview = awaitReview
    }
}

enum ReadingQueryToolCatalog {
    static let maximumCallsPerResponse = 32
    static let readNames: Set<String> = ["capabilities_list", "book_schema_get", "source_outline", "source_search", "source_read", "source_locate", "reading_coverage_get",
        "objects_search", "object_get", "relations_list", "events_query", "entity_history_get", "documents_list", "documents_search", "document_read",
        "conversation_search", "conversation_read", "workspace_context_get", "visible_objects_list", "workspace_content_read"]
    static let viewNames: Set<String> = ["view_select", "view_focus", "view_set_time_window", "view_show_event", "map_fit_objects", "graph_focus", "panel_present"]
    static let proposalNames: Set<String> = ["knowledge_changes_propose", "graph_changes_propose", "document_changes_propose", "book_scheme_propose"]
    static func function(_ name: String, _ description: String, _ fields: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["type": "function", "function": ["name": name, "description": description,
            "parameters": ["type": "object", "additionalProperties": false, "properties": fields, "required": required]]]
    }
    static let string: [String: Any] = ["type": "string", "maxLength": 400]
    static let ids: [String: Any] = ["type": "array", "items": string, "maxItems": 128]
    static let integer: [String: Any] = ["type": "integer", "minimum": 0, "maximum": 1_000_000_000]
    static let paging: [String: Any] = ["offset": integer, "limit": ["type": "integer", "minimum": 1, "maximum": 20]]
    private static let timeDetails: [String: Any] = ["type": "boolean", "default": false,
        "description": "写回日期、操作时间轴或明确检查数据字段时设true。普通阅读用timeSummary与timeExplanation。"]
    static var timeParameter: [String: Any] { ["type": "object", "additionalProperties": false, "properties": [
        "calendar": string, "year": ["type": "integer", "minimum": -1_000_000_000_000, "maximum": 1_000_000_000_000],
        "month": ["type": "integer", "minimum": 1, "maximum": 12], "day": ["type": "integer", "minimum": 1, "maximum": 31], "narrativeOrder": integer,
        "narrativeDomain": ["type": "string", "maxLength": 80]]]
    }
    /// One contract for the advertised filters and runtime rejection. Ignoring
    /// an unknown filter would silently turn a narrow lookup into a census.
    static var eventQueryProperties: [String: Any] {
        var fields = paging
        fields["entityID"] = string.merging(["description": "按参与者筛选，用参与者实体的ID。按关联地点筛选用placeID，查某事件的子阶段用parentEventID。"], uniquingKeysWith: { _, new in new })
        fields["placeID"] = string.merging(["description": "按关联地点筛选，用地点实体的ID。"], uniquingKeysWith: { _, new in new })
        fields["parentEventID"] = string.merging(["description": "已保存的父事件ID；省略则不按父事件过滤。"], uniquingKeysWith: { _, new in new })
        fields["includeEvidence"] = ["type": "boolean", "default": false, "description": "需要逐字核对出处时设true；默认只列资料概览与来源ID，不重复长引文。"]
        fields["at"] = timeParameter
        fields["includeTimeDetails"] = timeDetails
        return fields
    }
    static func schemas(snapshot: ReadingQuerySnapshot, host: ReadingHostToolAccess?, proposals: ReadingProposalToolAccess?) -> [[String: Any]] {
        let base = ReadingQuerySession.tools.filter { tool in
            let name = (tool["function"] as? [String: Any])?["name"] as? String ?? ""
            if name.hasPrefix("source_") { return !snapshot.sources.isEmpty }
            if ["documents_list", "documents_search", "document_read"].contains(name) { return !snapshot.documents.isEmpty || proposals?.proposalTools.contains("document_changes_propose") == true }
            return true
        }
        let evidenceOption: [String: Any] = ["type": "boolean", "default": false, "description": "需要逐字核对出处时设true；默认只列资料概览与来源ID，不重复长引文。"]
        var query = paging; query["query"] = string; query["typeIDs"] = ids; query["includeEvidence"] = evidenceOption
        query["queries"] = ["type": "array", "items": string, "minItems": 1, "maxItems": 16,
            "description": "一次核对多个姓名或概念时使用，每项独立匹配、结果合并去重；与query二选一，不把多个人名拼成一个检索词。"]
        var object: [String: Any] = ["id": string]; object["expectedHash"] = string
        object["ids"] = ["type": "array", "items": string, "minItems": 1, "maxItems": 20,
            "description": "与id二选一，批量核对已知对象的字段、位置和关联；默认省略长引文。按nextOffset续读。"]
        object["offset"] = paging["offset"]; object["limit"] = paging["limit"]
        object["includeEvidence"] = ["type": "boolean", "description": "组织已有资料先用false，只取字段和来源ID；逐字核对才用true。ids默认false，单个id默认true；不自动读取笔记正文。"]
        var relation = paging; relation["objectID"] = string
        relation["relationID"] = ["type": "string", "minLength": 1, "maxLength": 400,
                                  "description": "已知一条关系的ID时传此项，timeSummary报告该条已存时间，包括未记录日期。核对该条即可直接回答；关联事件的时间是另一项资料。"]
        relation["includeEvidence"] = ["type": "boolean", "description": "设true取逐字依据。已随本轮提供的对象或excludeIDs补查默认只列缺失概要，其余按objectID的查询默认返回完整内容。"]
        relation["includeKnown"] = ["type": "boolean", "description": "仅在读者明确要求重新查询已经提供的概要时设true。要求答复讲齐关系时，合用已给资料和补查结果，此项省略。"]
        relation["excludeIDs"] = ["type": "array", "items": string, "minItems": 1, "maxItems": 32, "uniqueItems": true,
                                  "description": "补查尚缺的关系可传本轮已给的ID，软件会一并省略当前目录中内容一致的已给概要，再分页。核对时间或引文时按显式ID筛选，要查的ID请保留。"]
        let event = eventQueryProperties
        let time = timeParameter
        relation["at"] = time
        relation["includeTimeDetails"] = timeDetails
        var entity = paging; entity["entityID"] = string; entity["at"] = time
        var result = base + [
            function("capabilities_list", "按需查看已加载能力和表单。schemaFor选业务，fields填要查的字段名，例如knowledge的relations和relationMetadata。省略fields读取完整表单。", [
                "schemaFor": ["type": "string", "enum": ["knowledge", "graph", "documents", "bookScheme", "composition"]],
                "fields": ReadingProposalSchemas.array(ReadingProposalSchemas.id, maximum: 8)
            ]),
            function("book_schema_get", "按section分页读本书类型/方法/视图/画布节点目录；operations仅列本次已应用回执的完整idMap，按保存回执idMapContinuation续读遗漏编号。不传section只返目录计数，配置与布局不是原书事实。", paging.merging([
                "section": ["type": "string", "enum": ["types", "methods", "workflowActions", "views", "profile", "graph", "operations"]],
                "operationID": ["type": "string", "maxLength": 400, "description": "仅operations使用；限定本次已应用的某次保存回执，不扩大访问范围。"]
            ]) { _, next in next })
        ]
        if host?.defersWorkspaceObservation != true {
            result += [
                function("workspace_context_get", "复查现在的实际界面，或补查简报缺失的画面信息。timelineFocus报告当前时间轴、打开的阶段或事件清单、选中事件及详情；mapCards报告路线和范围卡。详情可能附本轮可读摘引。各段unchangedFromQuestion比较该段和提问时的状态。没有接入时返回unsupported。"),
                function("visible_objects_list", "仅返回渲染器给出的真实可见对象ID；范围外对象隐藏，可见不等于正文已读。", paging)
            ]
        }
        if host?.readWorkbenchContents != nil {
            result.append(function("workspace_content_read", "当前工作台。无参数列已展开面板，按partID读对应条目。recordKind=connection读已展开关系图的箭头和端点名称；只有一张关系图时可省略partID，多张时先返回图的目录。只有画面已展开清单时才用timeline_events（阶段或事件清单）或timeline_intervals（区间清单），续页带listID和nextOffset。两类清单都收起时直接用view_show_event定位已知事件，或用objects_search检索已保存资料；无需试读两类清单。source行的unitID、offset、length供source_read直接读原文，引用[unit:ID]生成点击链接。单张地图可用recordKind=route，其中screenCoverage为complete（中心线完整）、segment（仅片段）、not_visible（已绘但画面看不到）、not_drawn（本面板未绘）、visible（有线段可见，完整性未核实）、unverified（未取得屏幕核对）。area读范围多边形，outlineVisible表示部分轮廓可见。", paging.merging([
                "partID": string, "rendererID": string, "listID": string,
                "recordKind": ["type": "string", "enum": ["object", "document", "source", "route", "area", "connection", "timeline_events", "timeline_intervals"]]
            ]) { _, value in value }))
        }
        if !snapshot.sources.isEmpty {
            result += [function("reading_coverage_get", "本次范围的实际处理状态/缺口；查询不增加覆盖，不证明理解无遗漏。", paging),
                function("objects_search", "按名称/别名/概述和类型检索范围内对象；精确名称、别名优先，多词先覆盖各词候选，同名仍需核对。索引不是独立证据。", query),
                function("object_get", "id读取单个对象；ids批量读取已知对象。组织组件先批量取字段/关联，再按需核对原文；返回本范围版本，不自动读取挂载Markdown。", object),
                function("relations_list", "按relationID读取单条关系。用timeSummary说明记录的时间，用answerQuote引用原句。sourceContext有同段原文和实际行页位置。片段边界不足以说明整章或整封信从哪儿起止。按objectID补查对象关系，合用本轮目录。省略两者则分页。", relation),
                function("events_query", "按人物、地点或时间查已存事件。读者同时问关系和事件时可与relations_list同批调用。事件时间用timeSummary说明。eventCatalogEmpty表示当前范围没有已存事件。parentEventID按phaseOrder列子阶段，includeEvidence:true附依据。参与事件不推出位置。", event),
                function("entity_history_get", "查询一个实体的有证据出现/参与/关系；footprints是明确出现点，不推造连续路线。", entity, required: ["entityID"])]
        }
        if let host {
            result += componentSchemas.filter { tool in
                guard let name = (tool["function"] as? [String: Any])?["name"] as? String else { return false }
                return host.viewActions.contains(name)
            }
            for name in host.viewActions.intersection(viewNames).sorted() {
                let fields: [String: Any], purpose: String, required: [String]
                switch name {
                case "view_select":
                    fields = ["rendererID": string]; required = ["rendererID"]
                    purpose = "只切换/打开已有组件，不选择事件、不筛选时间。选择对象用view_focus；阶段筛选用view_set_time_window。"
                case "view_show_event":
                    fields = ["eventID": string, "eventName": ["type": "string", "description": "与eventID二选一。填写本轮读者给出的完整事件名或别名；唯一精确匹配时直接定位，无需先查ID。"],
                        "viewID": ["type": "string", "minLength": 1, "maxLength": 128,
                        "description": "可选，已保存组件视图的ID；同一次动作先打开它再展示事件。不能传新组件或布局；省略则使用当前已打开的组合。仍需component_show权限。"],
                        "target": ["type": "string", "enum": ["timeline"], "description": "只要求在时间轴定位时传timeline。指定的轴没有联动地图时可省略。"],
                        "timelinePartID": ["type": "string", "maxLength": 128, "description": "定位指定的已有时间轴；沿用实际元件ID或回执中的候选。"],
                        "answerMode": ["type": "string", "enum": ["source_explanation"],
                            "description": "定位后讲原文、且可由软件直接列当前筛选和已绘路线时，用source_explanation。软件写界面段落，你只提交原文解读。需要比对原文行动和已绘路线或判断其他画面信息时省略，使用完整回执。"]]; required = []
                    purpose = "展示已有事件，传eventID或eventName。按已有出处完成选中和时间筛选，按目标决定是否调整地图镜头。当前视图适用时无需传viewID。complete=true时直接用eventContext提供的原句。"
                case "view_focus":
                    fields = ["objectID": string, "anchorID": string, "documentID": string,
                        "partID": ["type": "string", "minLength": 1, "maxLength": 128, "description": "仅objectID可用；多个独立选择组包含同一对象时指定选择器元件。原文、详情或笔记页签用panel_present展示。"]]; required = []
                    purpose = "定位一个共享对象，或打开文档、回到原文锚点；三个ID选一种。组合内等元件确认选择后返回，成功时附actualView选择/布局概要；信息已够时无需重复读全工作台，需要完整地图统计仍可按需查。此操作不设置时间筛选。"
                case "view_set_time_window":
                    fields = ["at": time, "from": ["type": "number"], "to": ["type": "number"],
                        "fromDate": ReadingProposalSchemas.date, "toDate": ReadingProposalSchemas.date]; required = ["at"]
                    purpose = "只在需要改变当前时间窗时调用。view_show_event成功且已定位要求的事件时，直接使用回执。传at和一对边界。年份或原文顺序只传from/to；原文顺序在at传narrativeOrder与narrativeDomain:source-order。年/月或年/月/日只传fromDate/toDate，at带calendar；按月省略day。两对边界不能混用。"
                case "map_fit_objects":
                    fields = ["objectIDs": ids]; required = ["objectIDs"]
                    purpose = "调整镜头以容纳当前地图与时间窗内有据位置的对象。已有事件优先view_show_event，它会一并取景。只在需要新的取景范围时调用；同一视图、时间和目标不因重复调整而产生位置。"
                case "graph_focus":
                    fields = ["nodeID": string, "nodeIDs": ids]; required = []
                    purpose = "聚焦当前图谱中的物理节点；nodeID或nodeIDs选一种，不能用共享对象ID替代节点ID。"
                default:
                    fields = ["panelID": string, "state": ["type": "string", "enum": ["open", "collapse", "close"]]]
                    required = ["panelID", "state"]; purpose = "展示当前组合已有面板/页签，panelID用partID或layoutID。open切换必要页签并展开；collapse收起内容，close隐藏所属面板；不选择数据、不创建组件。等实际渲染确认。"
                }
                result.append(function(name, purpose + " 不修改原文、笔记或知识。", fields, required: required))
            }
        }
        // Typed proposal schemas are added separately when the host grants a group.
        if let proposals { result += ReadingProposalSchemas.schemas(names: proposals.proposalTools.intersection(proposalNames)) }
        if ReadingWorkbenchStart.available(host, proposals) { result.append(ReadingWorkbenchStart.schema) }
        if host?.viewActions.contains("component_show") == true || proposals?.proposalTools.isDisjoint(with: proposalNames) == false {
            result.append(draftRepairSchema)
        }
        return result
    }
}

extension ReadingQuerySession {
    func savedKnowledgeEvidenceAdmitter(in project: BookProject) -> (Evidence) -> Bool {
        savedEvidenceAdmission ?? (try? snapshot.savedEvidenceAdmitter(in: project)) ?? { _ in false }
    }
    /// Identity can be reused when this scope has a genuine appearance. Aggregate
    /// descriptions and attributes backed by other scopes are withheld.
    func isIdentityStub(_ id: String) -> Bool {
        guard let project else { return false }
        let evidence = project.entities.first(where: { $0.id == id })?.evidence
            ?? project.events.first(where: { $0.id == id })?.evidence ?? []
        let admitted = savedKnowledgeEvidenceAdmitter(in: project)
        return evidence.contains(where: snapshot.admits) && !evidence.allSatisfy(admitted)
    }
    func identityStubIDs() -> Set<String> {
        guard let project else { return [] }
        var result = Set<String>()
        let admitted = savedKnowledgeEvidenceAdmitter(in: project)
        for entity in project.entities where entity.evidence.contains(where: snapshot.admits) && !entity.evidence.allSatisfy(admitted) { result.insert(entity.id) }
        for event in project.events where event.evidence.contains(where: snapshot.admits) && !event.evidence.allSatisfy(admitted) { result.insert(event.id) }
        return result
    }
    func scopedKnowledgeProject() -> BookProject? {
        guard var project else { return nil }
        let admitsAnchor: (SourceAnchor) -> Bool = anchorAdmission ?? (try? snapshot.anchorAdmitter(in: project)) ?? { _ in false }
        let admitsSavedEvidence = savedKnowledgeEvidenceAdmitter(in: project)
        var admittedLabels = Set<String>()
        func permitted(_ evidence: [Evidence]) -> Bool {
            !evidence.isEmpty && evidence.allSatisfy(snapshot.admits)
        }
        project.entities = project.entities.compactMap { original in
            let local = original.evidence.filter(snapshot.admits)
            guard !local.isEmpty else { return nil }
            var value = original
            if local.count != original.evidence.count || !original.evidence.allSatisfy(admitsSavedEvidence) {
                value.summary = ""; value.properties = [:]
                value.latitude = nil; value.longitude = nil; value.locationNote = nil
                value.aliases = value.aliases.filter { alias in local.contains { $0.quote.contains(alias) } }
                if !local.contains(where: { $0.quote.contains(value.name) }) { value.name = value.aliases.first ?? "本段关联实体" }
            } else if snapshot.scope == .range { admittedLabels.insert("entity/" + original.id) }
            value.evidence = local
            return value
        }
        project.events = project.events.compactMap { original in
            let local = original.evidence.filter(snapshot.admits)
            guard !local.isEmpty else { return nil }
            var value = original
            if local.count != original.evidence.count || !original.evidence.allSatisfy(admitsSavedEvidence) {
                value.summary = ""; value.dateText = "时间待考"; value.startYear = nil; value.endYear = nil
                value.placeIDs = []; value.participantIDs = []
                if !local.contains(where: { $0.quote.contains(value.name) }) { value.name = "本段关联事件" }
            } else if snapshot.scope == .range { admittedLabels.insert("event/" + original.id) }
            value.evidence = local
            return value
        }
        var visible = ReadingSpoilerProjection.Context(project: project, allowedUnitIDs: allowsFullIdentity ? nil : Set(snapshot.unitIDs))
        visible.admittedAnalysisLabels = admittedLabels
        project.entities = project.entities.compactMap { visible.entity($0) }
        project.events = project.events.compactMap { visible.event($0) }
        project.relations = project.relations.filter { permitted($0.evidence) && $0.evidence.allSatisfy(admitsSavedEvidence) }
        if var edits = project.knowledgeUserEdits {
            let visibleIDs = Set(project.entities.map(\.id) + project.events.map(\.id) + project.relations.map(\.id))
            edits.records.removeAll { !visibleIDs.contains($0.objectID) }
            project.knowledgeUserEdits = edits
        }
        project.documents = readableDocuments
        let anchors = ((project.readingExperience?.anchors ?? []) + (project.temporalKnowledge?.anchors ?? [])).filter {
            permitted([Evidence(unitID: $0.unitID, quote: $0.quote)]) && admitsAnchor($0)
        }
        let anchorIDs = Set(anchors.map(\.id))
        if var experience = project.readingExperience {
            func permits(_ ids: [String]) -> Bool { !ids.isEmpty && Set(ids).isSubset(of: anchorIDs) }
            experience.anchors = anchors
            experience.mentions = experience.mentions.filter { anchorIDs.contains($0.anchorID) }
            let archived = Set(project.readerCollections?.archivedCompanionIDs ?? [])
            experience.layers = experience.layers.filter { !archived.contains("layer:" + $0.id) && permits($0.sourceAnchorIDs) }
            experience.alignments = experience.alignments.filter { !archived.contains("alignment:" + $0.id) && permits($0.sourceAnchorIDs) }
            experience.decisions = experience.decisions.filter { permits($0.sourceAnchorIDs) }
            project.readingExperience = experience
        }
        if var temporal = project.temporalKnowledge {
            temporal.anchors = anchors
            func permits(_ ids: [String]) -> Bool { !ids.isEmpty && Set(ids).isSubset(of: anchorIDs) }
            temporal.presences = temporal.presences.filter { permits($0.sourceAnchorIDs) }
            temporal.participations = temporal.participations.filter { permits($0.sourceAnchorIDs) }
            let visibleIDs = Set(project.entities.map(\.id) + project.events.map(\.id))
            temporal.eventMetadata = temporal.eventMetadata.filter { permits($0.sourceAnchorIDs) }
                .map {
                    TemporalKnowledgeRuntime.redactingHiddenSupportingEvidence(TemporalKnowledgeRuntime.redactingHiddenParent($0, visibleIDs: visibleIDs),
                        visibleIDs: visibleIDs, permits: permits)
                }
            temporal.relationMetadata = temporal.relationMetadata.filter { permits($0.sourceAnchorIDs) }.map { value in
                var admitted = value
                if !(value.spatial?.referenceIDs.allSatisfy(visibleIDs.contains) ?? true) { admitted.spatial = nil }
                return admitted
            }
            project.temporalKnowledge = temporal
        }
        return project
    }
    mutating func recordReturnedEvidence(_ result: String) throws {
        guard let data = result.data(using: .utf8), let root = try? JSONSerialization.jsonObject(with: data) else { return }
        func scan(_ value: Any, depth: Int) throws {
            guard depth < 32 else { return }
            if let object = value as? [String: Any] {
                if let id = object["unitID"] as? String, let quote = object["quote"] as? String {
                    let proof = Evidence(unitID: id, quote: quote)
                    if snapshot.admits(proof) {
                        recordSourceExcerpt(id, text: quote)
                        if let marker = object["answerQuote"] as? String, try marker == answerQuoteMarker(for: proof) {
                            try retainAnswerQuote(proof)
                        }
                    }
                }
                for child in object.values { try scan(child, depth: depth + 1) }
            } else if let list = value as? [Any] { for child in list { try scan(child, depth: depth + 1) } }
        }
        try scan(root, depth: 0)
    }
    mutating func executeExtended(name: String, arguments: [String: Any], maximumBytes: Int,
                                  reviewDates: ((ReadingCalendarWriteReview) async throws -> [[String: Any]])? = nil,
                                  reviewAttribution: ((ReadingSourceAttributionReview) async throws -> [[String: Any]])? = nil) async throws -> String {
        if name == "workspace_content_read" {
            let kind = arguments["recordKind"] as? String
            let timeline = kind == "timeline_events" || kind == "timeline_intervals"
            guard Set(arguments.keys).isSubset(of: ["partID", "rendererID", "recordKind", "offset", "limit", "listID"]),
                  ["partID", "rendererID"].allSatisfy({ key in
                      arguments[key] == nil || (arguments[key] as? String).map { !$0.isEmpty && $0.utf8.count <= 400 } == true
                  }), arguments["listID"] == nil || (timeline && (arguments["listID"] as? String)?.utf8.count == 64),
                  timeline || arguments["recordKind"] == nil || kind.map(["route", "area", "connection"].contains) == true ||
                      (arguments["partID"] != nil && kind.map(["object", "document", "source"].contains) == true)
            else { throw invalid("请提供有效的面板ID、工作台ID或条目类型。") }
            if timeline, let kind {
                guard let read = hostTools?.readWorkspaceWithWorkbench else {
                    return try json(["ok": false, "status": "unavailable", "message": "当前界面没有接入已展开时间轴清单。"])
                }
                let (current, workbench) = try await read()
                try Task.checkCancellation()
                workspace = current
                guard let workbench, let project else {
                    return try json(["ok": false, "status": "unavailable", "message": "当前没有已准备好的时间轴。"])
                }
                let ids = Set(snapshot.unitIDs)
                return try readOpenTimeline(workbench, kind: kind, arguments: arguments, maximumBytes: maximumBytes,
                    scoped: scopedKnowledgeProject() ?? project, labels: project.units.filter { ids.contains($0.id) },
                    boundary: KnowledgeReadBoundary(allowedUnitIDs: ids))
            }
            guard let read = hostTools?.readWorkbenchContents, let contents = try await read() else {
                return try json(["ok": false, "status": "unavailable", "message": "目前没有已准备好的工作台面板。原文仍可按本次阅读范围查阅。"])
            }
            try Task.checkCancellation()
            guard let project else { throw invalid("缺少本次问题的原文或资料范围。") }
            let requestsRecords = arguments["partID"] != nil || arguments["recordKind"] != nil
            let requestedPart = arguments["partID"] as? String
            if requestsRecords, contents.parts.contains(where: { $0.primitive == .map && (requestedPart == nil || $0.id == requestedPart) }),
               let refresh = hostTools?.readWorkspace {
                workspace = try await refresh(); try Task.checkCancellation()
            }
            let scoped = requestsRecords ? scopedKnowledgeProject() ?? project : project
            return try readWorkbench(contents, arguments: arguments, maximumBytes: maximumBytes, scoped: scoped,
                                     boundary: KnowledgeReadBoundary(allowedUnitIDs: Set(snapshot.unitIDs)))
        }
        var observedWorkbench: ReadingWorkbenchContents?
        if ["workspace_context_get", "visible_objects_list"].contains(name) {
            if hostTools?.defersWorkspaceObservation == true {
                return try json(["ok": false, "status": "unsupported", "message": "后台整理沿用保存回执，实际画面请打开成果后核对。"])
            }
            if name == "workspace_context_get", let readTogether = hostTools?.readWorkspaceWithWorkbench {
                (workspace, observedWorkbench) = try await readTogether()
            } else if let refresh = hostTools?.readWorkspace {
                workspace = try await refresh()
            }
            try Task.checkCancellation()
        }
        if ReadingQueryToolCatalog.componentNames.contains(name), let hostTools, hostTools.viewActions.contains(name) {
            if name == "component_show" { lastComponentReceipt = nil }
            guard maximumBytes >= (name == "components_list" ? 8_000 : 2_000) else {
                return try json(["ok": false, "budgetLimited": true, "message": "没有足够空间返回组件目录或操作回执，未执行。"])
            }
            let data = try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
            if name == "components_list" { _ = try ReadingComponentDirectoryRequest.decode(data) }
            else {
                let request = try ReadingComponentRequest.decode(data, types: project?.types)
                if let definition = request.resolvedComposition {
                    guard let project else { throw invalid("缺少本书组件结构。") }
                    // View data still passes the renderer's reading boundary;
                    // a book-wide binding grants no new source tools here.
                    try CompositionRuntime.validate(definition, in: project)
                    if request.composition != nil {
                        let issues = ReadingQueryFeedback.emptyBindings(definition)
                        if !issues.isEmpty { throw ReadingToolArgumentError(issues: issues, rawArguments: nil) }
                    }
                }
            }
            try Task.checkCancellation()
            let returned = try await hostTools.performViewAction(name, data)
            try Task.checkCancellation()
            let checked = try hostResult(returned)
            var result = name == "component_show" ? try await componentReceiptWithActualView(checked, maximumBytes: maximumBytes)
                : checked
            if name == "component_show" {
                result = try supersedeEventPresentation(afterOpening: result, maximumBytes: maximumBytes)
                result = try componentReceiptWithReusedSources(result, maximumBytes: maximumBytes)
                result = try componentReceiptWithNamedSelection(result, arguments: arguments, maximumBytes: maximumBytes)
            }
            try recordHostReceipt(result, tool: name)
            if name == "component_show" { lastComponentReceipt = result }
            return result
        }
        if ReadingQueryToolCatalog.viewNames.contains(name), let hostTools, hostTools.viewActions.contains(name) {
            lastComponentReceipt = nil
            guard maximumBytes >= 1024 else { return try json(["ok": false, "budgetLimited": true, "message": "没有足够空间返回界面操作回执，未执行。"] ) }
            let data = try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
            try validateViewArguments(arguments)
            if name == "panel_present" { _ = try CompositionPanelTarget.request(arguments) }
            if name == "view_focus" {
                let keys = ["objectID", "anchorID", "documentID"].filter { arguments[$0] != nil }
                guard keys.count == 1, Set(arguments.keys).isSubset(of: Set(keys + ["partID"])),
                      keys.allSatisfy({ (arguments[$0] as? String)?.isEmpty == false }) else { throw invalid("view_focus须且只须提供objectID、anchorID、documentID之一；partID仅用于对象元件。") }
                if let part = arguments["partID"] {
                    guard keys == ["objectID"], let id = part as? String, !id.isEmpty, id.utf8.count <= 128 else { throw invalid("partID须是当前组合的元件ID，且仅与objectID一起使用。") }
                }
            }
            if name == "view_show_event" { return try await presentEvent(arguments, host: hostTools, maximumBytes: maximumBytes) }
            let returned = try await hostTools.performViewAction(name, data)
            try Task.checkCancellation()
            var raw = try hostResult(returned)
            if name == "view_select" { raw = try await componentReceiptWithActualView(raw, maximumBytes: maximumBytes) }
            if name == "panel_present", var row = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] {
                row["requestedPanelID"] = arguments["panelID"]; row["requestedState"] = arguments["state"]
                raw = try json(row)
            }
            let result = try await receiptWithActionObservation(raw, name: name, arguments: arguments, maximumBytes: maximumBytes)
            // Keep bounded action intent next to the host acknowledgement for
            // independent process review, without enlarging every tool reply.
            var recorded = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] ?? [:]
            if let id = arguments["objectID"] as? String { recorded["requestedObjectID"] = id }
            if let ids = arguments["objectIDs"] as? [String] {
                recorded["requestedObjectIDs"] = Array(ids.prefix(8)); recorded["requestedObjectsPartial"] = ids.count > 8
            }
            try recordHostReceipt(try json(recorded), tool: name); return result
        }
        if name == ReadingWorkbenchStart.name { return try await startWorkbench(arguments, maximumBytes: maximumBytes) }
        if ReadingQueryToolCatalog.proposalNames.contains(name), let proposalAccess, proposalAccess.proposalTools.contains(name) {
            guard maximumBytes >= 4000 else { return try json(["ok": false, "budgetLimited": true, "message": "没有足够空间返回保存/提案回执，未调用宿主。"] ) }
            let creation = try ReadingProposalPreparation.declaredCreations(name: name, in: arguments)
            let data = try JSONSerialization.data(withJSONObject: creation.arguments, options: [.sortedKeys])
            let resolution = try preflightSourceReferences(in: data, restoringPDFQuotes: name == "knowledge_changes_propose")
            let records = try ReadingProposalPreparation.normalizeRecords(in: resolution.data, name: name)
            let recordedDays = try name == "knowledge_changes_propose" ? localizeRecordedDayAnchors(in: records.data) : (data: records.data, count: 0)
            let sourceResolved = recordedDays.data
            let prepared = try ReadingProposalPreparation.prepare(name: name, arguments: sourceResolved)
            let resolved: Data
            do {
                resolved = try preflightProposal(name: name, data: prepared.arguments)
                if name == "knowledge_changes_propose", let reviewDates, let check = try calendarWriteReview(in: resolved) {
                    let localIssues = check.missingEvidenceIssues + check.unsupportedConversionIssues
                        + check.unattestedEraIssues(readExcerpts: sourceExcerpts)
                    if !localIssues.isEmpty { throw ReadingProposalPreflightError(issues: localIssues) }
                    let issues = try await reviewDates(check)
                    if !issues.isEmpty { throw ReadingProposalPreflightError(issues: issues) }
                }
                if name == "knowledge_changes_propose", let reviewAttribution,
                   let check = try ReadingSourceAttributionReview.prepare(resolved, session: self) {
                    let issues = try await reviewAttribution(check)
                    if !issues.isEmpty { throw ReadingProposalPreflightError(issues: issues) }
                }
            } catch {
                try QueryBudget.propagateControl(error)
                let issues = Self.preflightIssues(error)
                if !prepared.originalRowIndices.isEmpty, !issues.isEmpty {
                    throw ReadingProposalPreflightError(issues: prepared.originalPaths(issues), underlying: error)
                }
                throw error
            }
            // The host independently derives the same split and persists the
            // full held draft with its actual transaction, never in fact arrays.
            let returned = try await proposalAccess.prepare(name, prepared.hostArguments(from: sourceResolved, verified: resolved))
            var result = try hostResult(returned); try recordHostReceipt(result, tool: name)
            if let refresh = proposalAccess.currentProject {
                guard let fresh = try await refresh(), fresh.id == snapshot.bookID, fresh.sourceHash == snapshot.sourceHash,
                      let prior = project, fresh.units.count == prior.units.count,
                      zip(fresh.units, prior.units).allSatisfy({ pair in pair.0 == pair.1 && pair.0.text.utf8.elementsEqual(pair.1.text.utf8) }) else { throw invalid("宿主操作后原书或OCR版本改变；原提案/回执保留，停止混用不同版本。") }
                project = fresh
                emptyQueryCounts.removeAll(keepingCapacity: true)
                refreshTaskCreatedNodes(in: fresh)
                refreshTaskDocuments(in: fresh)
                try recordSavedIdentities(result)
                result = try await receiptWithSavedDocuments(result, maximumBytes: maximumBytes)
                if name == "knowledge_changes_propose" {
                    result = try modelKnowledgeWriteReceipt(result, maximumBytes: maximumBytes)
                }
            }
            try Task.checkCancellation()
            if creation.count > 0 || records.duplicates > 0 || records.wrapped > 0 || records.redundantTitles > 0 || resolution.restored > 0 || recordedDays.count > 0,
               var row = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] {
                if creation.count > 0 { row["rowCreationDeclarations"] = creation.count }
                if records.duplicates > 0 { row["duplicateEvidenceCoalesced"] = records.duplicates }
                if records.wrapped > 0 { row["singleEvidenceWrapped"] = records.wrapped }
                if records.redundantTitles > 0 { row["redundantEventTitles"] = records.redundantTitles }
                if resolution.restored > 0 { row["restoredPDFQuotes"] = resolution.restored }
                if recordedDays.count > 0 { row["localizedRecordedDayAnchors"] = recordedDays.count }
                let receipt = try json(row)
                if receipt.utf8.count <= maximumBytes { result = receipt }
            }
            return result
        }
        guard let project else { return try json(["ok": false, "status": "unsupported", "message": "宿主尚未连接该读取能力。"] ) }
        // Capability/coverage metadata does not depend on projected knowledge.
        // Defer that projection to calls which actually read scoped objects.
        switch name {
        case "capabilities_list":
            if arguments["fields"] != nil, arguments["schemaFor"] == nil { throw invalid("查看字段时同时填写schemaFor。") }
            if let group = arguments["schemaFor"] as? String {
                let isComponent = group == "composition"
                guard isComponent ? hostTools?.viewActions.contains("component_show") == true : proposalAccess != nil else {
                    throw invalid("本次未加载这类表单。")
                }
                var schema: [String: Any]
                switch group { case "knowledge": schema = ReadingProposalSchemas.knowledge; case "graph": schema = ReadingProposalSchemas.graph
                case "documents": schema = ReadingProposalSchemas.documents; case "bookScheme": schema = ReadingProposalSchemas.bookScheme
                case "composition": schema = ReadingCompositionEdits.schema()
                default: throw invalid("未知表单。") }
                let selected = arguments["fields"] as? [String] ?? []
                if arguments["fields"] != nil {
                    let properties = schema["properties"] as? [String: Any] ?? [:]
                    guard (1...8).contains(selected.count), Set(selected).count == selected.count else {
                        throw invalid("fields需填写1–8个不同字段。")
                    }
                    let unknown = selected.enumerated().filter { properties[$0.element] == nil }
                    if !unknown.isEmpty {
                        throw ReadingToolArgumentError(issues: unknown.map { index, _ in
                            ["kind": "schema_field", "path": "/fields/\(index)", "pathBase": "tool_arguments",
                             "reason": "此表中找不到指定字段。", "availableFields": properties.keys.sorted()]
                        }, rawArguments: nil)
                    }
                    schema["properties"] = properties.filter { selected.contains($0.key) }
                    schema["required"] = (schema["required"] as? [String] ?? []).filter(selected.contains)
                }
                var result: [String: Any] = ["ok": true, "group": group, "schema": schema,
                    "toolArgumentPath": isComponent ? "/compositionEdits" : "/batch/" + group,
                    "note": isComponent ? "用同一viewID和layoutRevision提交；未请求的字段省略或按需继续查询。" : "schema是该路径下的对象结构，提案时保留batch与业务组。"]
                if !selected.isEmpty { result["schemaPartial"] = true }
                else if group == "knowledge" { result["referenceGuide"] = ReadingProposalSchemas.referenceGuide(in: project) }
                return try json(result)
            }
            let schemas = ReadingQueryToolCatalog.schemas(snapshot: snapshot, host: hostTools, proposals: proposalAccess)
            return try json(["ok": true, "tools": schemas.compactMap { ($0["function"] as? [String: Any])?["name"] }, "maximumCallsPerResponse": ReadingQueryToolCatalog.maximumCallsPerResponse, "scope": snapshot.scope.rawValue,
                "writes": proposalAccess == nil ? "disabled" : "host_controlled_proposals",
                "workspace": hostTools?.defersWorkspaceObservation != true && workspace != nil,
                "visibleObjects": hostTools?.defersWorkspaceObservation != true && workspace?.visibleObjects != nil])
        case "book_schema_get":
            // Only the graph section reads scoped objects. Other sections are
            // declarations or this run's receipts, not a knowledge projection.
            return try schemaSection(arguments, scoped: arguments["section"] as? String == "graph" ? (scopedKnowledgeProject() ?? project) : project, maximumBytes: maximumBytes)
        case "reading_coverage_get":
            let units = Dictionary(project.units.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return try page(snapshot.unitIDs.map { id in ["id": id, "status": project.coverage[id]?.status.rawValue ?? "pending", "warning": units[id]?.warning as Any? ?? NSNull()] as [String: Any] }, arguments, maximumBytes)
        default: break
        }
        let scoped = scopedKnowledgeProject() ?? project
        let boundary = KnowledgeReadBoundary(allowedUnitIDs: Set(snapshot.unitIDs))
        // Construct this index once, rather than rebuilding it per result row.
        // Previous sources stay derived context, never current citation grants.
        let reuse = ["objects_search", "object_get"].contains(name) ? SavedKnowledgeReuse(project: project, currentUnitIDs: Set(snapshot.unitIDs),
            currentSlices: Dictionary(snapshot.sources.map { ($0.unitID, $0.text) }, uniquingKeysWith: { first, _ in first }),
            currentRanges: try snapshot.sourceRanges(in: project)) : nil
        switch name {
        case "objects_search":
            let types = Set(arguments["typeIDs"] as? [String] ?? [])
            let queries: [String]
            if let raw = arguments["queries"] {
                guard arguments["query"] == nil, let batch = raw as? [String], (1...16).contains(batch.count),
                      batch.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 400 }) else {
                    throw invalid("queries须为1–16个非空检索词，与query二选一。")
                }
                var seen = Set<String>(); queries = batch.filter { seen.insert($0).inserted }
            } else {
                if let raw = arguments["query"], !(raw is String) { throw invalid("query须为文字。") }
                let single = arguments["query"] as? String ?? ""
                guard single.count <= 400 else { throw invalid("检索词过长。") }
                queries = single.isEmpty ? [] : [single]
            }
            let query = queries.count == 1 ? queries[0] : ""
            let identityStubs = identityStubIDs()
            let objects = try TemporalKnowledgeRuntime.objects(in: scoped, boundary: boundary)
            var candidates = [ReadingObjectSearchOrder.Candidate](), returned = Set<String>()
            for object in objects where types.isEmpty || types.contains(object.typeID) {
                let saved = reuse?.record(id: object.id, includeSourceExcerpts: false)
                let descriptions = [object.summary, saved?["summary"] as? String ?? ""] + (identityStubs.contains(object.id) ? object.evidence.map(\.quote) : [])
                let ranks = ReadingObjectSearchOrder.ranks(name: object.name, aliases: object.aliases, descriptions: descriptions, queries: queries)
                guard queries.isEmpty || ranks.contains(where: { $0 < 5 }) else { continue }
                var row: [String: Any] = ["id": object.id, "typeID": object.typeID, "kind": object.kind.rawValue, "name": object.name, "summary": String(object.summary.prefix(400)), "version": object.version, "identityOnly": identityStubs.contains(object.id),
                    "sourceUnitIDs": Array(Set(object.evidence.map(\.unitID))).sorted()]
                if let value = arguments["includeEvidence"] as? Bool == true ? reuse?.record(id: object.id, includeSourceExcerpts: true) : saved { row["previouslySaved"] = value }
                candidates.append(.init(row: row, ranks: ranks)); returned.insert(object.id)
            }
            let possibleIdentities = PluginEngine.analysisIdentityCandidates(project, allowedUnitIDs: Set(snapshot.unitIDs), occurrenceTexts: snapshot.sources.map(\.text))
            for candidate in possibleIdentities where !returned.contains(candidate.id) {
                guard types.isEmpty || types.contains(candidate.typeID), let saved = reuse?.record(id: candidate.id, includeSourceExcerpts: false) else { continue }
                let ranks = ReadingObjectSearchOrder.ranks(name: candidate.name, aliases: candidate.aliases, descriptions: [saved["summary"] as? String ?? ""], queries: queries)
                guard queries.isEmpty || ranks.contains(where: { $0 < 5 }) else { continue }
                let row: [String: Any] = ["id": candidate.id, "typeID": candidate.typeID, "kind": candidate.kind, "name": candidate.name, "summary": "", "identityOnly": true,
                    "sourceUnitIDs": [], "previouslySaved": arguments["includeEvidence"] as? Bool == true ? reuse?.record(id: candidate.id, includeSourceExcerpts: true) ?? saved : saved, "notice": "当前原文出现同名/称谓，先核对是否为同一对象；旧简介不能当作本页已核实的新事实。"]
                candidates.append(.init(row: row, ranks: ranks))
            }
            let rows = ReadingObjectSearchOrder.ordered(candidates, queries: queries)
            // Count the admitted directory, not the keyword/type-filtered page.
            // Cross-scope identities remain candidates, never usable positions or dates.
            let objectIDs = Set(objects.map(\.id))
            let extraIdentities = possibleIdentities.filter { !objectIDs.contains($0.id) && reuse?.record(id: $0.id, includeSourceExcerpts: false) != nil }.count
            let availability = ReadingQueryFeedback.availability(records: objects.filter { !identityStubs.contains($0.id) }.count,
                identities: identityStubs.intersection(objectIDs).count + extraIdentities,
                entities: objects.filter { $0.kind == .entity && !identityStubs.contains($0.id) }.count,
                events: objects.filter { $0.kind == .event && !identityStubs.contains($0.id) }.count)
            let metadataBytes = try JSONSerialization.data(withJSONObject: ["availability": availability], options: [.sortedKeys]).count + 8
            let includeAvailability = maximumBytes >= metadataBytes + 400
            let basePage = try page(rows, arguments, includeAvailability ? maximumBytes - metadataBytes : maximumBytes)
            var output = try JSONSerialization.jsonObject(with: Data(basePage.utf8)) as? [String: Any] ?? [:]
            if includeAvailability { output["availability"] = availability }
            let pageResult = try json(output)
            if !query.isEmpty, rows.count < 3,
               var output = try JSONSerialization.jsonObject(with: Data(pageResult.utf8)) as? [String: Any] {
                let returnedIDs = Set(rows.compactMap { $0["id"] as? String })
                var suggestions = try KnowledgeIdentitySuggestions.find(query, in: scoped, allowedUnitIDs: Set(snapshot.unitIDs), typeIDs: types, limit: 6)
                    .filter { !returnedIDs.contains($0.id) }.map { try encoded($0) }
                while !suggestions.isEmpty {
                    output["identitySuggestions"] = suggestions
                    output["identitySuggestionNotice"] = "仅为本次可见范围内的相近名称候选；先核对身份，不自动合并，也不授予新事实或原文引用权限。"
                    let result = try json(output)
                    if result.utf8.count <= maximumBytes { return result }
                    suggestions.removeLast()
                }
            }
            return pageResult
        case "object_get":
            return try objectLookup(arguments, scoped: scoped, project: project, reuse: reuse, maximumBytes: maximumBytes)
        case "relations_list":
            let relationID = arguments["relationID"] as? String
            if let raw = arguments["relationID"],
               !(raw is String) || relationID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
                    || (relationID?.utf8.count ?? 0) > 400 {
                throw ReadingToolArgumentError(issues: [["kind": "relation_query", "pathBase": "tool_arguments", "path": "/relationID",
                    "reason": "填写目录里一条关系的完整ID。按对象或查目录时省略。"]], rawArguments: nil)
            }
            if let raw = arguments["objectID"], !(raw is String) { throw invalid("objectID须为对象ID；查询全部关系时请省略。") }
            let id = arguments["objectID"] as? String
            if let id, id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw invalid("objectID不能为空；查询全部关系时请省略。") }
            var excluded = Set<String>()
            if let value = arguments["excludeIDs"] {
                guard let ids = value as? [String], (1...32).contains(ids.count),
                      ids.allSatisfy({ (1...400).contains($0.utf8.count) }), Set(ids).count == ids.count else {
                    throw ReadingToolArgumentError(issues: [["kind": "relation_query", "pathBase": "tool_arguments", "path": "/excludeIDs",
                        "reason": "填写本次已取得的1至32个不同关系ID；无需排除时省略。"]], rawArguments: nil)
                }
                excluded = Set(ids)
            }
            var selected = scoped
            if let relationID { selected.relations.removeAll { $0.id != relationID } }
            let point = try timePoint(arguments)
            let rows = try id.map { try TemporalKnowledgeRuntime.relations(objectID: $0, in: selected, at: point, boundary: boundary) }
                ?? TemporalKnowledgeRuntime.relations(in: selected, at: point, boundary: boundary)
            let names = Dictionary((scoped.entities.map { ($0.id, $0.name) } + scoped.events.map { ($0.id, $0.name) }), uniquingKeysWith: { first, _ in first })
            if let relationID {
                let includeEvidence = arguments["includeEvidence"] as? Bool ?? true
                let includeTimeDetails = arguments["includeTimeDetails"] as? Bool == true
                let anchors = scoped.temporalKnowledge?.anchors ?? []
                var items = try rows.filter { !excluded.contains($0.relation.id) }.map {
                    try relationDetails($0, names: names, anchors: anchors, includeEvidence: includeEvidence, includeTimeDetails: includeTimeDetails)
                }
                let metadata = ["relationID": relationID]
                let result = try page(items, arguments, maximumBytes, metadata: metadata)
                // Optional excerpts should never displace the original reply.
                if items.contains(where: { $0["answerQuotes"] != nil || $0["sourceContext"] != nil }),
                   (try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])?["budgetLimited"] as? Bool == true {
                    for index in items.indices {
                        items[index].removeValue(forKey: "answerQuotes")
                        items[index].removeValue(forKey: "sourceContext")
                    }
                    return try page(items, arguments, maximumBytes, metadata: metadata)
                }
                return result
            }
            let requestedEvidence = arguments["includeEvidence"] as? Bool
            let supplements = arguments["at"] == nil && (id != nil || !excluded.isEmpty)
                && arguments["includeKnown"] as? Bool != true && requestedEvidence != true
            let reused = supplements ? try preparedRelationIDs(matching: rows, names: names) : []
            let includeEvidence = requestedEvidence ?? (id != nil && (arguments["at"] != nil || (excluded.isEmpty && reused.isEmpty)))
            let additionalExclusions = reused.subtracting(excluded).count
            excluded.formUnion(reused)
            let remaining = rows.filter { !excluded.contains($0.relation.id) }
            var covered: [String: Any] = remaining.isEmpty && !rows.isEmpty
                ? ["allMatchedRelationsExcluded": true, "message": "符合筛选的关系已经列过，无额外关系。需要其中某条的详情时可以保留该条ID。"] : [:]
            if additionalExclusions > 0 { covered["reusedPreparedRelations"] = additionalExclusions }
            return try page(remaining.map {
                try relationDiscovery($0, includeEvidence: includeEvidence, names: names)
            }, arguments, maximumBytes, metadata: covered)
        case "events_query":
            let allowedFields = Set(ReadingQueryToolCatalog.eventQueryProperties.keys)
            let unknownFields = arguments.keys.filter { !allowedFields.contains($0) }.sorted()
            if !unknownFields.isEmpty {
                throw ReadingToolArgumentError(issues: unknownFields.map { field in
                    ["kind": "unknown_query_argument", "pathBase": "tool_arguments",
                     "path": "/" + field.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1"),
                     "allowedFields": allowedFields.sorted(),
                     "reason": field == "eventID"
                        ? "events_query没有eventID筛选；未执行，未返回全量事件。读此事件本身用object_get(id:同一ID)，查子阶段用events_query(parentEventID:同一ID)；按原问题选择，不自动替换。"
                        : "events_query不支持此字段，未执行；请按allowedFields修正筛选，不会忽略筛选后返回全量事件。"]
                }, rawArguments: nil)
            }
            if ["entityID", "placeID", "parentEventID"].contains(where: { arguments[$0] != nil }) {
                let issues = ReadingQueryFeedback.eventFilterIssues(arguments, objects: try TemporalKnowledgeRuntime.objects(in: scoped, boundary: boundary))
                if !issues.isEmpty { throw ReadingToolArgumentError(issues: issues, rawArguments: nil) }
            }
            let parent = arguments["parentEventID"] as? String
            var rows = try TemporalKnowledgeRuntime.events(in: scoped, entityID: arguments["entityID"] as? String, placeID: arguments["placeID"] as? String, at: timePoint(arguments), boundary: boundary)
            if let parent {
                rows = rows.filter { $0.object.references["parentEvent"] == [parent] }.sorted {
                    ($0.metadata?.phaseOrder ?? Int.max, $0.object.id) < ($1.metadata?.phaseOrder ?? Int.max, $1.object.id)
                }
            }
            let metadata: [String: Any] = scoped.events.isEmpty
                ? ["eventCatalogEmpty": true, "message": "当前获准范围没有已存事件。改查人物、地点或时间也不会得到事件。"] : [:]
            let includeEvidence = arguments["includeEvidence"] as? Bool == true
            let includeTimeDetails = arguments["includeTimeDetails"] as? Bool == true
            let items = try rows.map { try eventDiscovery($0, includeEvidence: includeEvidence, includeTimeDetails: includeTimeDetails) }
            return try page(items, arguments, maximumBytes, metadata: metadata)
        case "entity_history_get":
            guard let id = arguments["entityID"] as? String else { throw invalid("缺少entityID。") }
            let issues = ReadingQueryFeedback.eventFilterIssues(arguments, objects: try TemporalKnowledgeRuntime.objects(in: scoped, boundary: boundary), entityHistory: true)
            if !issues.isEmpty { throw ReadingToolArgumentError(issues: issues, rawArguments: nil) }
            let result = try TemporalKnowledgeRuntime.entitySnapshot(entityID: id, in: scoped, at: timePoint(arguments), boundary: boundary)
            var rows: [[String: Any]] = []
            func append<T: Encodable>(_ kind: String, _ values: [T]) throws { rows += try values.map { ["kind": kind, "value": try encoded($0)] } }
            try append("presence", result.presences); try append("uncertainPresence", result.uncertainPresences)
            try append("participation", result.participations); try append("uncertainParticipation", result.uncertainParticipations)
            try append("event", result.events); try append("relation", result.relations)
            return try page(rows, arguments, maximumBytes)
        case "workspace_context_get":
            guard let workspace else { return try json(["ok": false, "status": "unsupported", "message": "宿主尚未提供实际界面快照。"] ) }
            try validateWorkspace(workspace)
            let admitted = (try TemporalKnowledgeRuntime.objectIDs(in: scoped, boundary: boundary)).union(readableDocumentIDs)
            var result: [String: Any] = ["ok": true, "rendererID": workspace.rendererID as Any? ?? NSNull(), "selectedObjectIDs": workspace.selectedObjectIDs.filter(admitted.contains),
                "selectedNodeIDs": workspace.selectedNodeIDs.filter { admitsNode($0, admitted: admitted, project: project) },
                "context": ["page": workspace.context?.page as Any? ?? NSNull(), "timeFrom": workspace.context?.timeFrom as Any? ?? NSNull(), "timeTo": workspace.context?.timeTo as Any? ?? NSNull()],
                "timeAxis": workspace.timeAxis as Any? ?? NSNull(), "timeFrom": workspace.timeFrom as Any? ?? NSNull(), "timeTo": workspace.timeTo as Any? ?? NSNull(), "currentTime": workspace.currentTime as Any? ?? NSNull(),
                "observationStatus": workspace.observationStatus?.rawValue as Any? ?? NSNull(),
                "timeFilterApplied": !(workspace.timeWindows ?? []).isEmpty || workspace.timeFrom != nil || workspace.timeTo != nil,
                "sourceScope": workspace.sourceScopeTitle as Any? ?? NSNull(),
                "displayContext": try displayContext(workspace, scoped: scoped, boundary: boundary) as Any? ?? NSNull(),
                "mapViewports": try admittedMapViewports(workspace, scoped: scoped, boundary: boundary),
                "timeWindows": try (workspace.timeWindows ?? []).map { try encoded($0) },
                "note": "宿主界面状态仅用于定位，不是原书事实；范围外对象已隐藏。"]
            if observedWorkbench?.observesReadingFocus == true || timelineAtQuestion != nil {
                let labels = project.units.filter { boundary.allowedUnitIDs?.contains($0.id) == true }
                let observation = try observedWorkbench.flatMap { try observeTimeline($0, scoped: scoped, boundary: boundary, labels: labels) }
                let room = min(7_200, maximumBytes - (try json(result).utf8.count) - 36)
                result["timelineFocus"] = try timelineFocusReceipt(observation, maximumBytes: room)
            }
            if observedWorkbench != nil || mapCardsAtQuestion != nil {
                let observation = try observedWorkbench.flatMap { try observeMapCards($0, scoped: scoped, boundary: boundary) }
                let room = min(5_500, maximumBytes - (try json(result).utf8.count) - 32)
                result["mapCards"] = try mapCardReceipt(observation, maximumBytes: room)
            }
            return try json(result)
        case "visible_objects_list":
            guard let workspace, workspace.observationStatus?.permitsVisibility ?? true, let visible = workspace.visibleObjects else {
                var result = unavailableActualView(workspace?.observationStatus)
                result["ok"] = false
                return try json(result)
            }
            try validateWorkspace(workspace)
            let admitted = (try TemporalKnowledgeRuntime.objectIDs(in: scoped, boundary: boundary)).union(readableDocumentIDs)
            var rows = visible.objectIDs.filter(admitted.contains).map { ["objectID": $0, "rendererID": visible.rendererID, "partial": visible.partial] as [String: Any] }
            rows += visible.nodeIDs.filter { admitsNode($0, admitted: admitted, project: project) }.map { ["nodeID": $0, "rendererID": visible.rendererID, "partial": visible.partial] as [String: Any] }
            return try page(rows, arguments, maximumBytes)
        default: throw invalid("本次问答未注册该工具。")
        }
    }
    private func encoded<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    func admitsNode(_ id: String, admitted: Set<String>, project: BookProject) -> Bool {
        guard let node = project.nodes.first(where: { $0.id == id }) else { return false }
        return admitted.contains(node.targetID) || !(Set(node.documentIDs ?? []).intersection(admitted)).isEmpty
            || snapshot.authorizedNodeIDs.contains(id) || taskCreatedNodeIDs.contains(id)
    }
    mutating func refreshReviewedProject() async throws {
        guard let refresh = proposalAccess?.currentProject, let fresh = try await refresh(),
              let prior = project, fresh.id == snapshot.bookID, fresh.sourceHash == snapshot.sourceHash,
              fresh.units.count == prior.units.count,
              zip(fresh.units, prior.units).allSatisfy({ pair in pair.0 == pair.1 && pair.0.text.utf8.elementsEqual(pair.1.text.utf8) }) else {
            throw ReadingWorkflowBudgetPause(message: "审阅期间原书或OCR版本改变，已停止原任务；已保存的修改保留。")
        }
        invalidateReviewedDocumentCache()
        returnedObjectDirectory.removeAll()
        emptyQueryCounts.removeAll(keepingCapacity: true)
        // A reviewed publication supersedes both an old presentation goal and
        // its renderer observation. Re-resolve the event against fresh facts.
        pendingEventPresentation = nil; pendingEventPresentationRendererID = nil; eventPresentationFailures.removeAll(); workspace = nil
        project = fresh; refreshTaskCreatedNodes(in: fresh); refreshTaskDocuments(in: fresh)
    }

    private mutating func refreshTaskCreatedNodes(in project: BookProject) {
        let operations = Set(hostReceipts.compactMap { value -> String? in
            guard let raw = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any], raw["applied"] as? Bool == true else { return nil }
            return raw["operationID"] as? String
        })
        // The callback's claim alone is insufficient. A real transaction receipt
        // must show that this task created the physical node in this exact book.
        let physical = Set(project.nodes.filter { $0.isStandalone == true && $0.targetID == $0.id && ($0.documentIDs ?? []).isEmpty }.map(\.id))
        taskCreatedNodeIDs = Set((project.controlledChanges?.receipts ?? []).filter {
            $0.originBookID == snapshot.bookID && operations.contains($0.operationID) && $0.undoneAt == nil
        }.flatMap(\.patches).filter { $0.collection == .nodes && $0.before == nil && $0.after != nil }.map(\.id)).intersection(physical)
    }
    private func schemaSection(_ arguments: [String: Any], scoped: BookProject, maximumBytes: Int) throws -> String {
        guard let project else { throw invalid("没有当前项目。") }
        if arguments["operationID"] != nil, arguments["section"] as? String != "operations" {
            throw invalid("operationID只用于section=operations的保存编号续读。")
        }
        let methods = PluginEngine.activeMethods(in: project), actions = PluginEngine.activeWorkflowActions
        guard let section = arguments["section"] as? String else {
            return try json(["ok": true, "sections": ["types": project.types.count, "methods": methods.count, "workflowActions": actions.count,
                "views": project.views.count, "profile": project.temporalKnowledge?.profile == nil ? 0 : 1, "graph": project.nodes.count, "operations": hostReceipts.count],
                "note": "按section分页读取；声明与读者偏好不是原文事实，graph只返回本次范围关联的物理节点，不提供文档正文。"])
        }
        var rows: [[String: Any]]
        func values<T: Encodable>(_ items: [T]) throws -> [[String: Any]] { try items.map { try encoded($0) as? [String: Any] ?? [:] } }
        switch section {
        case "types": rows = try values(project.types)
        case "methods": rows = try values(methods)
        case "workflowActions": rows = try values(actions)
        case "views":
            rows = try project.views.map { view in
                var current = view; current.previousLayout = nil
                var row = try encoded(current) as? [String: Any] ?? [:]
                if current.composition != nil {
                    row["layoutRevision"] = try ReadingComponentLayout.revision(current)
                    row["definitionNote"] = "本次会话的声明快照；原位完善前用components_list(viewID)读取宿主当前版本。"
                }
                return row
            }
        case "profile":
            if let profile = project.temporalKnowledge?.profile { rows = [try encoded(profile) as? [String: Any] ?? [:]] } else { rows = [] }
        case "graph":
            let admitted = (try TemporalKnowledgeRuntime.objectIDs(in: scoped, boundary: KnowledgeReadBoundary(allowedUnitIDs: Set(snapshot.unitIDs)))).union(readableDocumentIDs)
            let nodes = project.nodes.filter { admitsNode($0.id, admitted: admitted, project: project) }, nodeIDs = Set(nodes.map(\.id))
            rows = try nodes.map { node in
                var value = try encoded(node) as? [String: Any] ?? [:]
                let targetShared = admitted.contains(node.targetID) || node.isStandalone == true && node.targetID == node.id || node.targetID.isEmpty
                let documents = node.documentIDs ?? []
                let sharedDocuments = documents.filter { snapshot.documentIDs.contains($0) }
                if !targetShared { value.removeValue(forKey: "targetID") }
                if sharedDocuments.count != documents.count { value["documentIDs"] = sharedDocuments }
                return ["kind": "node", "value": value, "contentRestricted": !targetShared || sharedDocuments.count != documents.count,
                    "note": "布局授权不共享范围外目标或文档正文。"] as [String: Any]
            }
            rows += try project.edges.filter { nodeIDs.contains($0.fromID) && nodeIDs.contains($0.toID) }.map { ["kind": "edge", "value": try encoded($0)] }
            // Group titles can reveal unrelated contents; only fully admitted groups are returned.
            rows += try (project.graphGroups ?? []).filter { !$0.nodeIDs.isEmpty && Set($0.nodeIDs).isSubset(of: nodeIDs) && $0.childGroupIDs.isEmpty }.map { ["kind": "group", "value": try encoded($0)] }
        case "operations":
            let operationIDs = Set(hostReceipts.compactMap { value -> String? in
                guard let data = value.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["applied"] as? Bool == true else { return nil }
                return object["operationID"] as? String
            })
            let requestedOperation = arguments["operationID"] as? String
            rows = (project.controlledChanges?.receipts ?? []).filter {
                $0.originBookID == snapshot.bookID && operationIDs.contains($0.operationID) && (requestedOperation == nil || requestedOperation == $0.operationID)
            }.flatMap { receipt in
                receipt.inlineMappingKeys.map { ["operationID": receipt.operationID, "clientID": $0, "id": receipt.idMap[$0] ?? "", "undone": receipt.undoneAt != nil] as [String: Any] }
            }
        default: throw invalid("未知目录section。")
        }
        return try page(rows, arguments, maximumBytes)
    }
    private func validateViewArguments(_ arguments: [String: Any]) throws {
        guard let project, let scoped = scopedKnowledgeProject() else { throw invalid("没有当前范围项目，不能定位对象。") }
        let admitted = (try TemporalKnowledgeRuntime.objectIDs(in: scoped, boundary: KnowledgeReadBoundary(allowedUnitIDs: Set(snapshot.unitIDs)))).union(readableDocumentIDs)
        let objects = (arguments["objectIDs"] as? [String] ?? []) + [arguments["objectID"] as? String, arguments["documentID"] as? String, arguments["eventID"] as? String].compactMap { $0 }
        let nodes = (arguments["nodeIDs"] as? [String] ?? []) + [arguments["nodeID"] as? String].compactMap { $0 }
        guard objects.allSatisfy(admitted.contains), nodes.allSatisfy({ admitsNode($0, admitted: admitted, project: project) }) else { throw invalid("视图目标不在本次获准范围内；请切换范围后再定位。") }
        if let anchorID = arguments["anchorID"] as? String {
            let anchors = (scoped.readingExperience?.anchors ?? []) + (scoped.temporalKnowledge?.anchors ?? [])
            guard anchors.contains(where: { $0.id == anchorID }) else { throw invalid("原文锚点不在本次获准范围内。") }
        }
    }
    func hostResult(_ data: Data) throws -> String {
        guard data.count <= 16_000, (try? JSONSerialization.jsonObject(with: data)) is [String: Any], let text = String(data: data, encoding: .utf8) else { throw invalid("宿主工具必须返回有界JSON对象回执。") }; return text
    }
    /// A successful navigation receipt is not evidence about canvas contents.
    /// Attach only a fresh, authorized renderer snapshot; absent snapshots remain
    /// explicitly unavailable rather than being replaced with project membership.
    private mutating func componentReceiptWithActualView(_ receipt: String, maximumBytes: Int) async throws -> String {
        guard let result = try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
              result["ok"] as? Bool == true, result["opened"] as? Bool == true,
              let route = result["viewID"] as? String else { return receipt }
        return try await receiptWithActualView(receipt, route: route, maximumBytes: maximumBytes)
    }
    mutating func receiptWithActualView(_ receipt: String, route: String, maximumBytes: Int, timelineOnly: Bool = false) async throws -> String {
        var result = try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as! [String: Any]
        workspace = nil
        var actual = unavailableActualView(nil)
        if hostTools?.readWorkspaceAfterOpening != nil || hostTools?.readWorkspace != nil {
            do {
                if timelineOnly, let refresh = hostTools?.readWorkspace { workspace = try await refresh() }
                else if let settle = hostTools?.readWorkspaceAfterOpening { workspace = try await settle(route) }
                else if let refresh = hostTools?.readWorkspace { workspace = try await refresh() }
                try Task.checkCancellation()
                if let workspace, workspace.rendererID == route {
                    try validateWorkspace(workspace)
                    actual = unavailableActualView(workspace.observationStatus)
                    if timelineOnly, let clocks = workspace.timeWindows, !clocks.isEmpty {
                        actual = ["status": "success", "rendererID": route, "timeWindows": try clocks.map { try encoded($0) },
                                  "sourceScope": workspace.sourceScopeTitle as Any? ?? NSNull(), "mapVisibilityIncluded": false]
                    } else if !timelineOnly, workspace.observationStatus?.permitsVisibility ?? true,
                       let visible = workspace.visibleObjects, visible.rendererID == route, let project {
                        let scoped = scopedKnowledgeProject() ?? project
                        let boundary = KnowledgeReadBoundary(allowedUnitIDs: Set(snapshot.unitIDs))
                        let objects = try TemporalKnowledgeRuntime.objects(in: scoped, boundary: boundary)
                        let byID = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                        let admitted = Set(byID.keys).union(readableDocumentIDs)
                        let rows: [[String: Any]] = visible.objectIDs.filter(admitted.contains).map { id in
                            var row: [String: Any] = ["objectID": id]
                            if let object = byID[id] { row["kind"] = object.kind.rawValue; row["name"] = String(object.name.prefix(80)) }
                            return row
                        } + visible.nodeIDs.filter { admitsNode($0, admitted: admitted, project: project) }.map { ["nodeID": $0] }
                        actual = ["status": workspace.observationStatus == .empty ? "empty" : "success", "rendererID": route, "items": Array(rows.prefix(24)),
                            "partial": visible.partial || rows.count > 24 || rows.count < visible.objectIDs.count + visible.nodeIDs.count || (visible.connections?.count ?? 0) > 24,
                            "note": "只描述当前画布可见且本轮获准的项目；渲染器已知的遮挡、未分享笔记、范围外内容已排除，不能据此断言整个工作台没有资料或某节点没有关系。"]
                        actual["mapViewports"] = try admittedMapViewports(workspace, scoped: scoped, boundary: boundary)
                        actual["sourceScope"] = workspace.sourceScopeTitle as Any? ?? NSNull()
                        actual["timeWindows"] = try (workspace.timeWindows ?? []).map { try encoded($0) }
                        actual["timeFilterApplied"] = !(workspace.timeWindows ?? []).isEmpty || workspace.timeFrom != nil || workspace.timeTo != nil
                        actual["displayContext"] = try displayContext(workspace, scoped: scoped, boundary: boundary) as Any? ?? NSNull()
                        if workspace.observationStatus == .empty { actual["note"] = "当前地图范围的投影没有点或路线；不代表本书或其他组件没有资料。" }
                        actual["connections"] = Array((visible.connections ?? []).filter { admitted.contains($0.fromID) && admitted.contains($0.toID) }.prefix(24)).map {
                            ["fromID": $0.fromID, "toID": $0.toID, "label": String($0.label.prefix(80))]
                        }
                    }
                }
            } catch {
                try QueryBudget.propagateControl(error)
                workspace = nil
                // The operation may already be applied. An unavailable
                // observation must not reuse a stale or invalid workspace.
            }
        }
        if workspace?.rendererID != route { workspace = nil }
        result["actualView"] = actual
        let cap = min(16_000, maximumBytes)
        if try json(result).utf8.count > cap { result["actualView"] = closingWorkspaceObservation(actual) }
        // Prefer the actual display receipt over optional declarations already
        // discoverable elsewhere. Large layouts must not erase the observation.
        for key in ["layout", "mapMarkerAssets", "mapKinds", "mapParts"] where result[key] != nil {
            if try json(result).utf8.count <= cap { break }
            result.removeValue(forKey: key)
            result["declarationDetailsOmitted"] = true
        }
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        guard data.count <= cap else { return receipt }
        return String(decoding: data, as: UTF8.self)
    }
    private func unavailableActualView(_ status: ReadingWorkspaceObservationStatus?) -> [String: Any] {
        switch status {
        case .pending: return ["status": "pending", "note": "组件已打开，当前画面还在准备。无需重新打开或生成资料；稍后可读取workspace_context_get，不能据此判断画布为空。"]
        case .obscured: return ["status": "obscured", "note": "当前画面被界面遮挡，未使用旧快照；不表示资料为空。"]
        case .failed: return ["status": "failed", "note": "组件画面未能完成准备，请查看界面提示；已有资料保留，没有用项目成员数冒充可见结果。"]
        default: return ["status": "unsupported", "note": "尚未取得当前渲染器的可见快照；不表示画布为空，也不表示某人物孤立。"]
        }
    }
    func admittedMapViewports(_ value: ReadingWorkspaceSnapshot, scoped: BookProject, boundary: KnowledgeReadBoundary) throws -> [[String: Any]] {
        guard value.observationStatus?.permitsVisibility ?? true, let maps = value.mapViewports, !maps.isEmpty else { return [] }
        let objects = try TemporalKnowledgeRuntime.objectIDs(in: scoped, boundary: boundary)
        let relations = Set(try TemporalKnowledgeRuntime.relations(in: scoped, boundary: boundary).map { $0.relation.id })
        return try maps.map { map in
            let points = Array(Set(map.objectIDs).intersection(objects)).sorted()
            let routes = map.routeVisibility(admitting: relations)
            let projected = routes.projected
            let visible = routes.visible.sorted()
            let groups: [(id: String, objects: [String], routes: [String])] = (map.markerGroups ?? []).compactMap { group in
                let objectIDs = Array(Set(group.objectIDs).intersection(objects)).sorted()
                let routeIDs = Array(Set(group.routeIDs).intersection(projected)).sorted()
                guard !objectIDs.isEmpty || !routeIDs.isEmpty else { return nil }
                // Group IDs can encode an out-of-scope leader. Return an opaque
                // ordinal instead of exposing that renderer-internal identity.
                return ("group", objectIDs, routeIDs)
            }
            var result: [String: Any] = ["partID": map.partID, "camera": ["latitude": map.latitude, "longitude": map.longitude,
                "latitudeDelta": map.latitudeDelta, "longitudeDelta": map.longitudeDelta],
                "visibleObjectIDs": Array(points.prefix(24)), "visibleRouteIDs": Array(visible.prefix(24)),
                "visibleRouteCount": visible.count, "projectedRouteCount": projected.count,
                "visibleObjectCount": points.count, "markerGroupCount": groups.count,
                "markerGroupsExpandable": map.markerGroups != nil,
                "groupedObjectCount": Set(groups.flatMap(\.objects)).count,
                "groupedRouteCount": Set(groups.flatMap(\.routes)).count,
                "markerGroups": groups.prefix(6).enumerated().map { index, group -> [String: Any] in
                    ["id": "display-group-\(index + 1)", "objectIDs": Array(group.objects.prefix(8)), "routeIDs": Array(group.routes.prefix(8)),
                     "objectCount": group.objects.count, "routeCount": group.routes.count]
                },
                "partial": points.count > 24 || visible.count > 24 || groups.count > 6 || groups.contains(where: { $0.objects.count > 8 || $0.routes.count > 8 }),
                "itemOrder": "stable ID order, not chronology",
                "note": "画面以相机停稳后扣除工作台已知遮挡为准。projectedRouteCount为已绘数。visibleRouteCount为确认有线段可见数，含中心线完整可见。markerGroups是可展开的显示分组，成员单独计数。列表按ID排序。"]
            if let framing = map.framing { result["framing"] = framing.rawValue }
            if let detail = map.modernMapLabelDetail {
                var labels: [String: Any] = ["detail": detail.identifier, "title": detail.title]
                if let basemap = map.basemap {
                    labels["basemap"] = basemap.rawValue
                    labels["nativeLabels"] = detail == .standard ? "normal" : basemap == .street ? "withoutPOI" : "hidden"
                }
                if let count = map.modernPlaceCount { labels["referencePlaceCount"] = count }
                result["modernMapLabels"] = labels
            }
            if let cross = map.crossRegionRouteIDs {
                let regional = Set(cross).intersection(projected)
                result["crossRegionRouteCount"] = regional.count
                result["visibleCrossRegionRouteCount"] = regional.intersection(visible).count
            }
            if let openEventIDs = map.openGroupEventIDs {
                let ids = openEventIDs.filter(objects.contains)
                result["openGroupEventIDs"] = Array(ids.prefix(24))
                result["openGroupEventsPartial"] = ids.count > 24
            }
            if let summary = map.openMarkerGroupSummary(objects: objects, routes: projected) {
                result["openMarkerGroupSummary"] = summary
            }
            if let full = routes.fullyVisible {
                result["fullyVisibleRouteIDs"] = Array(full.sorted().prefix(24))
                result["fullyVisibleRouteCount"] = full.count
                result["fullRouteVisibilityObserved"] = true
            }
            if let count = routes.measuredCount { result["screenMeasuredRouteCount"] = count }
            if let plottedAreaIDs = map.plottedAreaEventIDs {
                let areas = try SpatialKnowledgeRuntime.areas(in: scoped, boundary: boundary, eventIDs: Set(plottedAreaIDs))
                let admitted = Set(areas.filter { $0.evidence.allSatisfy(snapshot.admits) }.map(\.eventID))
                result["plottedAreaCount"] = admitted.count
                if let outlines = map.visibleAreaOutlineEventIDs {
                    result["visibleAreaOutlineCount"] = admitted.intersection(outlines).count
                }
            }
            if value.observationStatus?.permitsVisibility == true {
                var summary = routes.summary + "当前画面还有 \(points.count) 个独立对象标记和 \(groups.count) 个合并标记，合并成员另计。"
                if let count = result["plottedAreaCount"] as? Int, count > 0 {
                    summary += "另有\(count)块已绘制的范围示意多边形。"
                    if let visibleCount = result["visibleAreaOutlineCount"] as? Int { summary += "其中\(visibleCount)块有轮廓当前可见。" }
                }
                result["visibilitySummary"] = summary
            }
            if let uncovered = map.withoutReadingPanels, let exposed = map.routesWithoutReadingPanels(among: projected) {
                let uncoveredPoints = Set(uncovered.objectIDs).intersection(objects)
                let uncoveredGroups = uncovered.markerGroups.filter { group in
                    group.objectIDs.contains(where: objects.contains) || group.routeIDs.contains(where: projected.contains)
                }
                if exposed.visible.count != visible.count || exposed.fullyVisible.count != routes.fullyVisible?.count
                    || uncoveredPoints.count != points.count || uncoveredGroups.count != groups.count {
                    result["withoutReadingPanels"] = ["visibleRouteCount": exposed.visible.count, "fullyVisibleRouteCount": exposed.fullyVisible.count,
                        "visibleObjectCount": uncoveredPoints.count, "markerGroupCount": uncoveredGroups.count]
                }
            }
            return result
        }
    }
    func validateWorkspace(_ value: ReadingWorkspaceSnapshot) throws {
        guard value.bookID == snapshot.bookID, value.sourceHash == snapshot.sourceHash, value.selectedObjectIDs.count <= 1024,
              value.selectedNodeIDs.count <= 1024,
              (value.mapViewports?.count ?? 0) <= 8, (value.mapViewports ?? []).allSatisfy(\.isValid),
              (value.timeWindows?.count ?? 0) <= 32, (value.timeWindows ?? []).allSatisfy(\.isValid),
              (value.sourceScopeTitle?.utf8.count ?? 0) <= 4096, (value.visibleObjects?.objectIDs.count ?? 0) <= 10_000,
              value.presentation?.isValid ?? true,
              (value.visibleObjects?.nodeIDs.count ?? 0) <= 10_000,
              (value.visibleObjects?.connections?.count ?? 0) <= 10_000,
              [value.timeFrom, value.timeTo, value.currentTime].compactMap({ $0 }).allSatisfy({ $0.isFinite && abs($0) <= 1_000_000_000_000 }) else { throw invalid("界面快照属于其他书或超过界限。") }
        if value.observationStatus == .empty {
            guard let visible = value.visibleObjects, visible.objectIDs.isEmpty, visible.nodeIDs.isEmpty,
                  (value.mapViewports ?? []).allSatisfy({ $0.objectIDs.isEmpty && $0.visibleRouteIDs.isEmpty && $0.projectedRouteIDs.isEmpty
                      && ($0.markerGroups?.isEmpty ?? true) && ($0.plottedAreaEventIDs?.isEmpty ?? true) }) else {
                throw invalid("空画面回执与渲染器提供的可见数据不一致。")
            }
        }
    }
    private func timePoint(_ arguments: [String: Any]) throws -> TemporalQueryPoint? {
        guard let raw = arguments["at"] else { return nil }
        guard let at = raw as? [String: Any] else { throw invalid("at须为时间对象。") }
        if let narrative = at["narrativeOrder"] {
            if let domain = at["narrativeDomain"] as? String {
                guard Set(at.keys) == ["narrativeOrder", "narrativeDomain"], !domain.isEmpty, domain.count <= 80, !domain.contains("\0") else { throw invalid("叙事查询须使用同一有效基准。") }
                return .ordered(try number(["value": narrative], "value", fallback: 0, maximum: 1_000_000_000), domain: domain)
            }
            guard at.count == 1 else { throw invalid("叙事次序不能混入历法日期。") }
            return .narrative(try number(["value": narrative], "value", fallback: 0, maximum: 1_000_000_000))
        }
        guard Set(at.keys).isSubset(of: ["calendar", "year", "month", "day"]), let calendar = at["calendar"] as? String, !calendar.isEmpty, calendar.count <= 80, let year = at["year"] as? NSNumber,
              CFGetTypeID(year) != CFBooleanGetTypeID(),
              year.doubleValue.isFinite, year.doubleValue.rounded() == year.doubleValue, abs(year.doubleValue) <= 1_000_000_000_000 else { throw invalid("数字时间必须给出明确历法和年份。") }
        let month = try at["month"].map { try number(["value": $0], "value", fallback: 0, maximum: 12) }
        let day = try at["day"].map { try number(["value": $0], "value", fallback: 0, maximum: 31) }
        let date = TemporalDate(year: year.intValue, month: month, day: day)
        try TemporalKnowledgeRuntime.validateExtent(TemporalExtent(sourceText: "查询时间", calendar: calendar, start: date,
            precision: day != nil ? .day : (month != nil ? .month : .year), uncertainty: .exact))
        return .date(date, calendar: calendar)
    }
}
