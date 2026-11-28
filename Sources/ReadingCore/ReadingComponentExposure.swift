import Foundation

/// A provider-facing projection of an already frozen catalog. Discover only
/// the detailed forms needed by this task; never change admission or grants.
enum ReadingComponentExposure {
    struct Discovery {
        var discoveredComponents = false
        var requestedLayout = false
        var requestedWriting = false
        var offeredCompositionStart = false
        var forms: Set<String> = []
        var offeredTemplates = false
        var offeredTimelineEdit = false
        var offeredPartEdits = false
        var offeredCardPlacements = false
        var offeredCalendarForm = false
        var offeredKnowledgeForm = false
        var offeredRelationForm = false
        var offeredEventPlaceLinks = false
        var offeredEventPlaceSpelling = false
    }

    static func discovery(in messages: [[String: Any]], keeping previous: Discovery = .init()) -> Discovery {
        var directoryCalls = Set<String>()
        var formCalls: [String: String] = [:]
        var discovery = previous
        for message in messages where message["role"] as? String == "assistant" {
            for call in message["tool_calls"] as? [[String: Any]] ?? [] {
                guard let function = call["function"] as? [String: Any], let name = function["name"] as? String,
                      let id = call["id"] as? String else { continue }
                if name == "components_list" { directoryCalls.insert(id); discovery.requestedLayout = true }
                if name == ReadingWorkbenchStart.name { discovery.requestedLayout = true; discovery.requestedWriting = true }
                if ReadingQueryToolCatalog.proposalNames.contains(name) { discovery.requestedWriting = true }
                if name == "capabilities_list", let text = function["arguments"] as? String,
                   let data = text.data(using: .utf8), let arguments = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let group = arguments["schemaFor"] as? String {
                    formCalls[id] = group
                    if group == "composition" { discovery.requestedLayout = true }
                    else { discovery.requestedWriting = true }
                }
            }
        }
        for message in messages where message["role"] as? String == "tool" {
            guard let id = message["tool_call_id"] as? String, let content = message["content"] as? String,
                  let data = content.data(using: .utf8), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  value["ok"] as? Bool == true else { continue }
            if value["saved"] as? Bool == true, let edits = value["timelineProgressEdits"] as? [[String: Any]], !edits.isEmpty {
                discovery.offeredTimelineEdit = true
            }
            if value["applied"] as? Bool == true, let inputs = value["compositionInputs"] as? [String: Any],
               inputs["componentID"] as? String == "reading.composition" {
                discovery.offeredCompositionStart = true
            }
            if let content = value["boundContent"] as? [String: Any],
               let review = content["eventPlaceReview"] as? [String: Any], (review["count"] as? Int ?? 0) > 0 {
                discovery.offeredEventPlaceLinks = true
                if review["needsSpellingReview"] as? Bool == true { discovery.offeredEventPlaceSpelling = true }
            }
            if directoryCalls.contains(id), value["status"] as? String == "success", value["components"] is [[String: Any]] {
                discovery.discoveredComponents = true
            }
            if let group = formCalls[id], value["group"] as? String == group,
               value["schemaPartial"] as? Bool != true,
               let schema = value["schema"] as? [String: Any], schema["type"] as? String == "object", schema["properties"] is [String: Any] {
                discovery.forms.insert(group)
                if group == "composition" { discovery.discoveredComponents = true }
            }
        }
        return discovery
    }

    static func schemas(_ tools: [[String: Any]], messages: [[String: Any]], preferences: ReadingAnswerPreferences) -> [[String: Any]] {
        schemas(tools, discovery: discovery(in: messages))
    }

    /// Tool history keeps the complete receipt. On the wire, reuse fields present
    /// verbatim in a callable proposal tool for this request.
    static func referencingProposalForms(in messages: [[String: Any]], tools: [[String: Any]]) throws -> [[String: Any]] {
        let offered = tools.compactMap { tool -> (path: String, name: String, schema: [String: Any])? in
            guard let function = tool["function"] as? [String: Any], let name = function["name"] as? String,
                  let group = ReadingProposalTools.group(for: name)?.rawValue,
                  let parameters = function["parameters"] as? [String: Any], let fields = parameters["properties"] as? [String: Any],
                  let batch = fields["batch"] as? [String: Any], let groups = batch["properties"] as? [String: Any],
                  let schema = groups[group] as? [String: Any], schema["properties"] is [String: Any] else { return nil }
            return ("/batch/" + group, name, schema)
        }
        guard !offered.isEmpty else { return messages }
        return try messages.map { message in
            guard message["role"] as? String == "tool", let content = message["content"] as? String,
                  content.contains("\"toolArgumentPath\""),
                  var receipt = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any],
                  receipt["ok"] as? Bool == true, receipt["schemaPartial"] as? Bool != true,
                  let path = receipt["toolArgumentPath"] as? String, let form = offered.first(where: { $0.path == path }),
                  var schema = receipt["schema"] as? [String: Any], let fields = schema["properties"] as? [String: Any],
                  let offeredFields = form.schema["properties"] as? [String: Any],
                  NSDictionary(dictionary: schema.filter { $0.key != "properties" }).isEqual(to: form.schema.filter { $0.key != "properties" }) else { return message }

            let differences = fields.filter { key, value in
                guard let offered = offeredFields[key] else { return true }
                return !NSDictionary(dictionary: [key: value]).isEqual(to: [key: offered])
            }
            guard differences.count < fields.count else { return message }
            schema["properties"] = differences
            receipt["schema"] = differences.isEmpty ? nil : schema
            receipt["schemaFromTool"] = form.name
            receipt["note"] = "本次请求的\(form.name)参数已提供\(path)的表单。"
                + (differences.isEmpty ? "请按该表单填写。" : "这里的schema只列差异，同名字段以这里为准。")
            var updated = message
            updated["content"] = String(decoding: try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]), as: UTF8.self)
            return updated
        }
    }

    static func schemas(_ tools: [[String: Any]], discovery: Discovery, backgroundSave: Bool = false) -> [[String: Any]] {
        tools.map { tool in
            guard var function = tool["function"] as? [String: Any], let name = function["name"] as? String,
                  var parameters = function["parameters"] as? [String: Any], var properties = parameters["properties"] as? [String: Any] else { return tool }
            if name == "component_show" {
                if !discovery.discoveredComponents {
                    let fields = ["componentID", "viewID", "title", "confirmationOnly"]
                        + (discovery.offeredTemplates ? ["templateID", "progressGroups"] : [])
                        + (discovery.offeredTimelineEdit ? ["timelinePartID", "layoutRevision", "progressGroups"] : [])
                        + (discovery.offeredPartEdits ? ["layoutRevision", "saveOnly"] : [])
                    properties = properties.filter { fields.contains($0.key) }
                    let templates = discovery.offeredTemplates ? "软件已给出模板参数，可直接提交模板和阶段分组。" : ""
                    let stageEdit = discovery.offeredTimelineEdit ? "只补已有时间轴的阶段，沿用timelineProgressEdits给的三个参数并填写progressGroups。" : ""
                    let edit = "缺少所需定义或寻找其他组件时可用components_list读取。"
                    function["description"] = "打开或加入组件。" + templates + stageEdit + edit
                    if discovery.offeredCompositionStart {
                        properties["composition"] = ["type": "object", "additionalProperties": true,
                            "required": ["sources", "parts", "layout", "rootID"],
                            "description": "完整组合，可与title直接提交。sources声明id、collection等；parts声明id、primitive、sourceID；layout用id、kind、children或partID，rootID引用根节点。表格列用保存回执compositionInputs的完整键。高级字段可用components_list取得。"]
                        function["description"] = "可打开已有viewID，或按已保存资料用title和composition创建自由布局。" + templates + stageEdit + edit
                    }
                    if discovery.offeredPartEdits {
                        var fields = ["partEdits": ReadingCompositionEdits.partEditsSchema]
                        if discovery.offeredCardPlacements {
                            fields["placements"] = ReadingCompositionEdits.placementsSchema
                            if !discovery.offeredCompositionStart { properties.removeValue(forKey: "title") }
                        }
                        properties["compositionEdits"] = ReadingProposalSchemas.object(fields,
                            required: discovery.offeredCardPlacements ? [] : ["partEdits"])
                        let guide = discovery.offeredCardPlacements
                            ? "沿用cardEditTargets的viewID和版本。跨组移位填compositionEdits.placements，parentID取目标卡的reorderGroup，afterNodeID取目标卡的nodeID。改卡名用compositionEdits.partEdits的title。外层title用于整座工作台命名。beforePartID和afterPartID仅用于同组。"
                            : "cardEditTargets已给目标时，沿用其中版本和requestedMove，用partEdits改名或换位。竖列上方、横排左侧都用beforePartID，无需读整份布局。"
                        function["description"] = (function["description"] as? String ?? "") + guide
                    }
                }
                if backgroundSave {
                    properties.removeValue(forKey: "confirmationOnly")
                    function["description"] = (function["description"] as? String ?? "")
                        + "此次在后台保存。saved=true即已取得此次有效的保存回执；只在需要继续调整、选择其他成果或新建时调用。"
                } else if properties["compositionEdits"] != nil {
                    function["description"] = (function["description"] as? String ?? "")
                        + "阅读原文时编辑已有布局默认只保存。读者明确要求看到修改后的画面时设saveOnly:false，或随后只传viewID打开。"
                }
            } else if let group = ReadingProposalTools.group(for: name)?.rawValue,
                      var batch = properties["batch"] as? [String: Any], var groups = batch["properties"] as? [String: Any], groups[group] != nil {
                if discovery.forms.contains(group) {
                    guard group == "knowledge", discovery.offeredEventPlaceSpelling else { return tool }
                    groups[group] = ReadingProposalSchemas.knowledge
                } else {
                    // Keep the function name, batch envelope, atomic companion
                    // groups and flags. Only nested field documentation is deferred.
                    if group == "knowledge", discovery.offeredCalendarForm {
                        groups[group] = ReadingProposalSchemas.calendarDraft
                        function["description"] = (function["description"] as? String ?? "") + " 事件、日期、人物与参与可直接用本次简表提交。细项用capabilities_list(schemaFor:\"knowledge\",fields:[待查字段])。"
                    } else if group == "knowledge", discovery.offeredKnowledgeForm {
                        groups[group] = ReadingProposalSchemas.knowledgeDraft
                        function["description"] = (function["description"] as? String ?? "") + " 常见资料可直接用简表提交。其他字段按需查看具体表项。"
                    } else if group == "knowledge", discovery.offeredRelationForm {
                        groups[group] = ReadingProposalSchemas.relationDraft
                        function["description"] = (function["description"] as? String ?? "") + " 当前关系图可直接用relations简表追加带原文的连线。其他字段可按需发现。"
                    } else if group == "knowledge", discovery.offeredEventPlaceLinks {
                        groups[group] = ["type": "object", "additionalProperties": true]
                    } else {
                        groups[group] = ["type": "object", "additionalProperties": true,
                            "description": "需要填写时先用capabilities_list(schemaFor:\"\(group)\")取得完整表单；下一轮自动展开此工具的完整参数。不增加权限，已有成果不必重做。"]
                        function["description"] = (function["description"] as? String ?? "") + " 详细字段按需提供：需要本组提案时先capabilities_list(schemaFor:\"\(group)\")。"
                    }
                    if group == "knowledge", discovery.offeredEventPlaceLinks, var form = groups[group] as? [String: Any] {
                        var fields = form["properties"] as? [String: Any] ?? [:]
                        fields["eventPlaceLinks"] = ReadingProposalSchemas.eventPlaceLinks(includeSpelling: discovery.offeredEventPlaceSpelling)
                        form["properties"] = fields
                        groups[group] = form
                        function["description"] = (function["description"] as? String ?? "")
                            + " 回执已有eventPlaceReview时，直接提交batch.knowledge.eventPlaceLinks，无需再查询表单或重交原文。"
                    }
                }
                batch["properties"] = groups; properties["batch"] = batch
            } else { return tool }
            parameters["properties"] = properties; function["parameters"] = parameters
            var value = tool; value["function"] = function; return value
        }
    }
}
