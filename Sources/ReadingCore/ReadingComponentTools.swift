import Foundation

/// A closed, declarative view request. It never contains executable code or
/// knowledge edits; the host resolves the renderer from its actual registry.
public struct ReadingComponentRequest: Codable, Sendable {
    static let layoutMutationKeys = ["layout", "composition", "templateID", "markerAssets", "markerOverrides", "restoreLayout",
                                     "compositionEdits", "layoutEdits", "bindingEdits", "progressGroups"]
    public let componentID: String?
    public let viewID: String?
    public let title: String?
    public private(set) var composition: CompositionDefinition?
    public let templateID: String?
    public let confirmationOnly: Bool?
    public let saveOnly: Bool?
    public let layout: [CompositionLayoutNode]?
    public let layoutEdits: [ReadingComponentPatch.LayoutEdit]?
    public let bindingEdits: [ReadingComponentPatch.BindingEdit]?
    public let compositionEdits: ReadingCompositionEdits?
    public let rootID: String?
    public let layoutRevision: String?
    public let restoreLayout: Bool?
    public let markerAssets: [String: [String: String]]?
    public let markerOverrides: [String: SpatialMarkerOverrides]?
    public let createNew: Bool?
    public let progressGroups: [TimelineProgressGroup]?
    public let timelinePartID: String?
    public init(componentID: String? = nil, viewID: String? = nil, title: String? = nil, composition: CompositionDefinition? = nil, templateID: String? = nil, confirmationOnly: Bool? = nil, layout: [CompositionLayoutNode]? = nil, rootID: String? = nil, layoutRevision: String? = nil, restoreLayout: Bool? = nil, markerAssets: [String: [String: String]]? = nil, markerOverrides: [String: SpatialMarkerOverrides]? = nil, createNew: Bool? = nil, progressGroups: [TimelineProgressGroup]? = nil, timelinePartID: String? = nil, layoutEdits: [ReadingComponentPatch.LayoutEdit]? = nil, bindingEdits: [ReadingComponentPatch.BindingEdit]? = nil, compositionEdits: ReadingCompositionEdits? = nil, saveOnly: Bool? = nil) {
        self.componentID = componentID; self.viewID = viewID; self.title = title; self.composition = composition
        self.templateID = templateID
        self.confirmationOnly = confirmationOnly
        self.saveOnly = saveOnly
        self.layout = layout; self.rootID = rootID; self.layoutRevision = layoutRevision; self.restoreLayout = restoreLayout
        self.markerAssets = markerAssets; self.markerOverrides = markerOverrides
        self.createNew = createNew; self.progressGroups = progressGroups; self.timelinePartID = timelinePartID
        self.layoutEdits = layoutEdits; self.bindingEdits = bindingEdits; self.compositionEdits = compositionEdits
    }
    public var patch: ReadingComponentPatch? {
        guard layoutEdits != nil || bindingEdits != nil else { return nil }
        return ReadingComponentPatch(layout: layoutEdits, bindings: bindingEdits)
    }
    public var resolvedComposition: CompositionDefinition? {
        guard var definition = templateID.flatMap(ReadingWorkbench.definition(for:)) else { return composition }
        if let progressGroups, let timeline = definition.parts.firstIndex(where: { $0.primitive == .timeline }) {
            definition.parts[timeline].progressGroups = progressGroups.isEmpty ? nil : progressGroups
        }
        return definition
    }
    public var submittedParts: [CompositionPart] {
        resolvedComposition?.parts ?? compositionEdits?.parts ?? []
    }
    private var submittedPartPath: String {
        compositionEdits == nil ? "/composition/parts" : "/compositionEdits/parts"
    }

    public func validateProgressReferences(in scoped: BookProject, preserving existing: CompositionDefinition? = nil) throws {
        let eventIDs = Set(scoped.events.map(\.id))
        var issues: [[String: Any]] = []
        for (partIndex, part) in submittedParts.enumerated() {
            let prior = existing?.parts.first { $0.id == part.id }?.progressGroups ?? []
            for (groupIndex, group) in (part.progressGroups ?? []).enumerated() where !prior.contains(group) {
                for (eventIndex, id) in group.eventIDs.enumerated() where !eventIDs.contains(id) {
                    let field = progressGroups == nil ? "\(submittedPartPath)/\(partIndex)/progressGroups" : "/progressGroups"
                    let path = "\(field)/\(groupIndex)/eventIDs/\(eventIndex)"
                    issues.append(["kind": "component_reference", "path": path, "currentValue": id,
                        "reason": "本次获准资料里没有此事件，请使用已读到的本轴事件ID。"])
                    if issues.count == 32 { throw ReadingToolArgumentError(issues: issues, rawArguments: nil) }
                }
            }
        }
        if !issues.isEmpty { throw ReadingToolArgumentError(issues: issues, rawArguments: nil) }
    }

    /// Share the native host's reference boundary and point every rejected
    /// display override into the complete request, before any view is saved.
    public func validateMarkerReferences(in scoped: BookProject, preserving existing: CompositionDefinition? = nil) throws {
        var issues: [[String: Any]] = []
        func check(_ overrides: SpatialMarkerOverrides?, path: String) throws {
            guard let overrides else { return }
            do { try overrides.validateReferences(in: scoped) }
            catch {
                try QueryBudget.propagateControl(error)
                if issues.count < 32 {
                    issues.append(["kind": "component_reference", "path": path, "reason": error.localizedDescription,
                        "expected": "使用本次获准资料中的真实ID；也可移除此字段的单对象素材覆盖，保留地图及按类别配置的素材。不必为显示重新分析。"])
                }
            }
        }
        for (index, part) in submittedParts.enumerated() {
            if let prior = existing?.parts.first(where: { $0.id == part.id }), prior.markerOverrides == part.markerOverrides { continue }
            try check(part.markerOverrides, path: "\(submittedPartPath)/\(index)/markerOverrides")
        }
        for id in (markerOverrides ?? [:]).keys.sorted() {
            let escaped = id.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
            try check(markerOverrides?[id], path: "/markerOverrides/" + escaped)
        }
        if !issues.isEmpty { throw ReadingToolArgumentError(issues: issues, rawArguments: nil) }
    }
    static func unwrapDefinitions(_ fields: [String: Any]) -> [String: Any] {
        var result = fields
        for key in ["composition", "compositionEdits"] {
            guard let text = fields[key] as? String, text.utf8.count <= 32_768,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { continue }
            result[key] = object
        }
        return result
    }
    public static func decode(_ data: Data, types: [EntityType]? = nil) throws -> Self {
        guard data.count <= 32_768, let original = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ReadingError.invalid("组件请求结构无效。") }
        let fields = unwrapDefinitions(original)
        let allowed: Set<String> = ["componentID", "viewID", "title", "composition", "templateID", "confirmationOnly", "saveOnly", "layout", "rootID", "layoutRevision", "restoreLayout", "markerAssets", "markerOverrides", "createNew", "progressGroups", "timelinePartID", "layoutEdits", "bindingEdits", "compositionEdits"]
        var issues: [[String: Any]] = fields.keys.sorted().filter { !allowed.contains($0) }.map {
            ["kind": "unknown_field", "pathBase": "tool_arguments", "path": "/" + $0.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1"), "reason": "组件请求未声明此字段；其他合法设置保留。", "allowedFields": allowed.sorted()]
        }
        var knownFields = fields.filter { allowed.contains($0.key) }
        // The saved view determines its renderer. Accept the same saved ID
        // repeated in the legacy slot without resolving a second target.
        if let id = fields["viewID"] as? String, !id.isEmpty, id.utf8.count <= 128,
           fields["componentID"] as? String == id {
            knownFields.removeValue(forKey: "componentID")
        }
        for (key, schema) in [("composition", CompositionSchema.definition), ("layout", ["items": CompositionSchema.layoutNode]),
                              ("progressGroups", CompositionSchema.progressGroups), ("layoutEdits", ReadingComponentPatch.layoutSchema),
                              ("bindingEdits", ReadingComponentPatch.bindingSchema), ("compositionEdits", ReadingCompositionEdits.schema())] {
            guard let raw = fields[key] else { continue }
            if ["layoutEdits", "bindingEdits", "compositionEdits"].contains(key), raw is NSNull {
                issues.append(ReadingComponentPatch.issue("/" + key, "提供实际修改，或省略整个字段。"))
            }
            let inspected = CompositionSchema.inspect(raw, schema: schema, path: "/" + key)
            issues += inspected.issues
            knownFields[key] = inspected.knownFields
        }
        if fields["composition"] != nil {
            if let explicit = knownFields["componentID"] {
                if explicit as? String != "reading.composition" {
                    issues.append(["kind": "component_mode", "pathBase": "tool_arguments", "path": "/componentID", "expectedValue": "reading.composition", "reason": "完整组合可省略componentID，显式填写时使用reading.composition。原位完善保留viewID和最新layoutRevision。"])
                }
            } else if fields["viewID"] == nil {
                knownFields["componentID"] = "reading.composition"
            }
            for key in ["layout", "rootID", "templateID", "markerAssets", "markerOverrides", "restoreLayout", "layoutEdits", "bindingEdits", "compositionEdits"] where fields[key] != nil {
                issues.append(["kind": "component_mode", "pathBase": "tool_arguments", "path": "/" + key, "reason": "完整composition已包含元件与布局，不与局部布局/素材参数混用。完善已有工作台请保留viewID、最新layoutRevision和composition，不要另建升级副本。"])
            }
        }
        let rejectedWire = !issues.isEmpty
        if issues.count >= 32 { throw ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: data) }
        var value: Self
        do {
            let inspection = try JSONSerialization.data(withJSONObject: knownFields, options: [.sortedKeys])
            value = try JSONDecoder().decode(Self.self, from: inspection)
        }
        catch let error as DecodingError {
            issues += ReadingToolArguments.decoding(error, original: fields, prefix: []).issues.map {
                $0.merging(["pathBase": "tool_arguments"]) { _, new in new }
            }
            throw ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: data)
        }
        catch {
            if rejectedWire { throw ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: data) }
            throw error
        }
        issues += value.argumentIssues()
        if rejectedWire, let definition = value.composition, definition.version == 1,
           (1...12).contains(definition.sources.count), (1...24).contains(definition.parts.count),
           Set(definition.sources.map(\.id)).count == definition.sources.count,
           Set(definition.parts.map(\.id)).count == definition.parts.count {
            // Diagnostic pass over the same known fields. A submitted repair
            // still goes through the original decoder and scoped host checks.
            let layoutIssues = CompositionRuntime.repairIssues(definition).map { issue -> [String: Any] in
                var row: [String: Any] = ["kind": "composition", "path": issue.path, "reason": issue.reason]
                row["currentValue"] = issue.currentValue; row["expectedValue"] = issue.expectedValue
                return row
            }
            issues += ReadingQueryFeedback.compositionIssues(layoutIssues, arguments: fields)
        }
        var seen = Set<String>()
        issues = issues.filter { seen.insert($0["path"] as? String ?? "").inserted }
        if !issues.isEmpty { throw ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: data) }
        if value.viewID == nil, let types, var definition = value.composition {
            let sources = Dictionary(definition.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for index in definition.parts.indices where definition.parts[index].primitive == .table {
                guard let source = sources[definition.parts[index].sourceID], let columns = definition.parts[index].columns,
                      let keys = CompositionRuntime.tableFields(for: source, types: types) else { continue }
                definition.parts[index].columns = columns.map { column in
                    let qualified = "properties." + column.field
                    guard !column.field.hasPrefix("properties."), !keys.contains(column.field), keys.contains(qualified) else { return column }
                    return .init(field: qualified, title: column.title)
                }
            }
            value.composition = definition
        }
        return value
    }
}

public struct ReadingComponentDirectoryRequest: Codable, Sendable {
    static let maximumPageSize = 8
    private static let sections = ["sources", "parts", "layout"]
    static let fields: [String: Any] = [
        "offset": ["type": "integer", "minimum": 0, "description": "下一页沿用回执的nextOffset。"],
        "limit": ["type": "integer", "minimum": 1, "default": maximumPageSize,
                  "description": "每页希望读取的条数。实际最多\(maximumPageSize)条，可按nextOffset继续。"],
        "viewID": ["type": "string", "minLength": 1, "maxLength": 128,
                   "description": "尚未取得定义时只填viewID，读取元件、布局、数据源和版本。已有版本及所需定义时可直接编辑。"],
        "section": ["type": "string", "enum": sections,
                    "description": "只需单个区段，或整份组合超过上限时，才指定此项。整份已返回时无需分段读取。"],
        "ids": ["type": "array", "minItems": 1, "maxItems": maximumPageSize, "uniqueItems": true, "items": ReadingProposalSchemas.id,
                "description": "已知精确ID时可随section读取这些条目，例如layout中的节点ID。按回执继续分页；未找到的ID单列。"],
        "layoutRevision": ["type": "string", "minLength": 64, "maxLength": 64,
                           "description": "按nextRead或nextReads继续分页时沿用回执中的版本，保证读取同一份定义。"]
    ]
    public var offset: Int = 0
    public var limit: Int = ReadingComponentDirectoryRequest.maximumPageSize
    public var viewID: String? = nil
    public var section: String? = nil
    public var layoutRevision: String? = nil
    public var ids: [String]? = nil
    public static func decode(_ data: Data) throws -> Self {
        let supplied = try ReadingToolArguments.parse(data, maximumBytes: 32_768)
        func issue(_ key: String, _ reason: String) -> [String: Any] {
            ["kind": "component_directory", "pathBase": "tool_arguments",
             "path": "/" + key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1"),
             "reason": reason]
        }
        let unknown = supplied.keys.sorted().filter { fields[$0] == nil }
        if !unknown.isEmpty {
            throw ReadingToolArgumentError(issues: unknown.prefix(32).map {
                issue($0, "目录可用参数为offset、limit、viewID、section、layoutRevision、ids。")
            }, rawArguments: data)
        }
        struct Options: Decodable { var offset: Int?; var limit: Int?; var viewID: String?; var section: String?; var layoutRevision: String?; var ids: [String]? }
        let options: Options
        do { options = try JSONDecoder().decode(Options.self, from: data) }
        catch let error as DecodingError { throw ReadingToolArguments.decoding(error, original: supplied, prefix: []) }
        let offset = options.offset ?? 0, limit = options.limit ?? maximumPageSize
        var issues: [[String: Any]] = []
        if offset < 0 { issues.append(issue("offset", "填写0或上一页回执中的nextOffset。")) }
        if limit < 1 { issues.append(issue("limit", "填写大于0的整数，或省略以读取默认页。")) }
        if let id = options.viewID, id.isEmpty || id.utf8.count > 128 {
            issues.append(issue("viewID", "填写已有工作台的非空ID，最多128字节。"))
        }
        if let section = options.section {
            if !sections.contains(section) { issues.append(issue("section", "区段可选sources、parts、layout。")) }
            if options.viewID == nil { issues.append(issue("viewID", "读取section时同时填写工作台viewID。")) }
        }
        if let ids = options.ids {
            if options.section == nil { issues.append(issue("section", "按ID读取时填写其所属的sources、parts或layout区段。")) }
            if !(1...maximumPageSize).contains(ids.count) || Set(ids).count != ids.count || !ids.allSatisfy(CompositionRuntime.validIdentifier) {
                issues.append(issue("ids", "填写回执中1至8个不同条目的精确ID。"))
            }
        }
        if let revision = options.layoutRevision {
            if revision.utf8.count != 64 { issues.append(issue("layoutRevision", "沿用这一工作台的64字节布局版本。")) }
            if options.viewID == nil { issues.append(issue("viewID", "按版本读取时同时填写工作台viewID。")) }
        }
        if !issues.isEmpty { throw ReadingToolArgumentError(issues: issues, rawArguments: data) }
        return Self(offset: offset, limit: min(limit, maximumPageSize), viewID: options.viewID, section: options.section,
                    layoutRevision: options.layoutRevision, ids: options.ids)
    }
}

extension ReadingQueryToolCatalog {
    static let componentNames: Set<String> = ["components_list", "component_show"]
    static var componentSchemas: [[String: Any]] {
        [function("components_list", "发现组件和工作台。宿主已提供完整当前定义时可直接沿用。缺少目标的定义时用整理起点的readArguments。只传viewID可一次读取小工作台。较大时用panelIndex找目标，可按section和ids精读，或用nextReads连续分页。版本冲突按回执重读当前区段。",
            ReadingComponentDirectoryRequest.fields),
         function("component_show", "首次自由组装可直接提交title和composition。相同读法复用已有工作台，带当前viewID和layoutRevision提交compositionEdits增、换、取下元件或调整结构。尺寸和绑定可用layoutEdits、bindingEdits。明确另存独立读法才用createNew:true。",
            ["componentID": ["type": "string", "minLength": 1, "maxLength": 128, "description": "已有工作台只填viewID。打开内置组件时用目录里的种类ID，套模板时用reading.composition和templateID。首次自由组合可省略componentID。"],
             "viewID": ["type": "string", "minLength": 1, "maxLength": 128, "description": "填已有views.id。补元件也沿用这个ID；components_list(viewID)读取最新composition和layoutRevision。地图小样式用局部参数，无需重读原书。"],
             "layout": ["type": "array", "minItems": 1, "maxItems": 48, "items": CompositionSchema.layoutNode, "description": "只提交已有视图的完整几何布局，引用原有parts.id。只增删元件或调整联动可用compositionEdits。"],
             "layoutEdits": ReadingComponentPatch.layoutSchema,
             "bindingEdits": ReadingComponentPatch.bindingSchema,
             "compositionEdits": ReadingCompositionEdits.schema(compact: true),
             "markerAssets": ["type": "object", "minProperties": 1, "maxProperties": 24, "additionalProperties": CompositionSchema.markerAssets,
                "description": "已有视图的地图元件ID→kind到素材ID的局部修改；与viewID、最新layoutRevision一起传。只合并列出的kind，其他选择保留；某地图传{}才清空该地图的自选素材。同一kind的事件/行动共用一个素材，不重复写键。地图元件ID和素材目录由打开视图返回。"],
             "markerOverrides": ["type": "object", "minProperties": 1, "maxProperties": 24, "additionalProperties": CompositionSchema.markerOverrides,
                "description": "已有地图元件ID→{objects:{真实对象/事件ID:素材ID},actions:{真实关系ID:素材ID}}。需viewID和最新layoutRevision。单对象优先于kind；局部合并，其他选择保留；某地图传{}清空其单对象选择。ID从获准事件/关系查询取得，不猜、不另建事实。"],
             "rootID": ["type": "string", "maxLength": 128, "description": "仅随局部layout指定根layout.id；省略沿用原根。完整组合的根写在composition.rootID，不重复在顶层。"],
             "layoutRevision": ["type": "string", "minLength": 64, "maxLength": 64, "description": "填写同一viewID的当前定义回执中的版本，用于保护并发修改。"],
             "restoreLayout": ["type": "boolean", "description": "true恢复上次显示定义（含元件、布局与素材）；仍需viewID和最新layoutRevision，不与其他修改参数混用。"],
             "title": ["type": "string", "minLength": 1, "maxLength": 400, "description": "读法名称宜通用简短；原位改名需与composition和当前版本一起提交。"],
             "createNew": ["type": "boolean", "description": "已有相关工作台时，只有明确另存独立读法才设true。完善、切换战役/章节或修错不另存。"],
             "confirmationOnly": ["type": "boolean", "description": "仅纯打开或切换且无其他任务时设true，宿主随后结束任务；解释、布局/素材调整或整理必须false。先打开查看版本、尚未提交所需调整时也必须false。"],
             "saveOnly": ["type": "boolean", "description": "与已有viewID和compositionEdits一起用。true只保存并保留当前位置。阅读原文时这类修改默认只保存。读者要立即展示时填false，或保存后只传viewID打开。"],
             "templateID": ["type": "string", "enum": ReadingWorkbench.templateIDs, "description": "reading-chronology（时间轴、事件与出处）、reading-time-map（地图与时间轴）、reading-workbench（要素、关系与笔记）。也可直接组合元件。勿同时传composition/viewID；displayPurpose、actualView仅为返回字段。"],
             "progressGroups": CompositionSchema.progressGroups.merging(["description": "首次可随含时间轴的模板提交。只补已有时间轴阶段时，沿用回执的viewID、layoutRevision和timelinePartID，填短标题及该轴已有事件ID，其余布局和资料沿用。完整composition的分组写在对应时间轴元件内。"], uniquingKeysWith: { _, new in new }),
             "timelinePartID": ["type": "string", "maxLength": 128, "description": "只补已有时间轴阶段时，使用回执中的time.axis元件ID，并提交同一viewID、layoutRevision、progressGroups。"],
             "composition": CompositionSchema.definition], required: [])]
    }
}

extension ReadingQuerySession {
    func missingLayoutSave(in draft: String, viewID: String?, namedCards: [String]) -> Bool {
        ReadingLayoutSaveClaim.matches(draft, namedCards: namedCards) && lastLayoutSave(for: viewID) == nil
    }

    func lastLayoutSave(for viewID: String?) -> [String: Any]? {
        for receipt in hostReceipts.reversed() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
                  row["tool"] as? String == "component_show", row["ok"] as? Bool == true,
                  let savedID = row["viewID"] as? String, !savedID.isEmpty,
                  viewID == nil || viewID == savedID else { continue }
            if ReadingTaskCompletionReview.isSavedLayout(row) || isSavedBackgroundWorkbench(row) { return row }
            // Other layout forms can save before opening too. The host flags
            // an actual revision change independently of mounting the view.
            if row["status"] as? String == "success", (row["layoutRevision"] as? String)?.utf8.count == 64,
               ["created", "layoutAdjusted", "definitionUpdated"].contains(where: { row[$0] as? Bool == true }) { return row }
        }
        return nil
    }

    func unopenedLayoutSaveID() -> String? {
        var seenOpened = Set<String>()
        for receipt in hostReceipts.reversed() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
                  row["ok"] as? Bool == true, let id = row["viewID"] as? String else { continue }
            if row["opened"] as? Bool == true { seenOpened.insert(id) }
            if row["tool"] as? String == "component_show", row["openStatus"] as? String == "not_requested",
               row["opened"] as? Bool == false, !seenOpened.contains(id), ReadingTaskCompletionReview.isSavedLayout(row) { return id }
        }
        return nil
    }

    func componentPresentationConfirmation() -> String? {
        guard let lastComponentReceipt, let data = lastComponentReceipt.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              value["ok"] as? Bool == true, value["status"] as? String == "success", value["opened"] as? Bool == true,
              value["analysisCreated"] as? Bool == false, value["confirmationOnly"] as? Bool == true,
              value["viewID"] as? String != nil, value["rendererID"] as? String != nil else { return nil }
        let title = String((value["componentTitle"] as? String ?? "阅读组件").prefix(80))
        return "已打开“\(title)”。原有资料保留，这次没有重新生成分析。"
    }
    /// UI effects and the model's narrative are separate completion states. An
    /// already completed operation must not disappear behind malformed prose.
    /// A failed later request clears this receipt and cannot reuse old success.
    func componentCompletionFallback() -> String? {
        guard let lastComponentReceipt, let data = lastComponentReceipt.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              value["ok"] as? Bool == true, value["status"] as? String == "success",
              value["analysisCreated"] as? Bool == false, value["viewID"] as? String != nil, value["rendererID"] as? String != nil else { return nil }
        let title = String((value["componentTitle"] as? String ?? "阅读组件").prefix(80))
        if value["saved"] as? Bool == true && value["presentationDeferred"] as? Bool == true {
            return "“\(title)”已在后台保存，可从左下角打开。模型这次未返回完整说明。"
        }
        if ReadingTaskCompletionReview.isSavedLayout(value) {
            return "工作台「\(title)」的布局已保存。模型尚未给出完整说明，可在侧栏查看。"
        }
        guard value["opened"] as? Bool == true else { return nil }
        return "已打开“\(title)”。模型这次没有返回有效的文字说明，可继续追问。组件操作已完成，不代表新增分析已经完成。"
    }
}

enum ReadingLayoutSaveClaim {
    static let unconfirmed = "这次工作台布局还未确认保存。可以继续本次调整，原有资料保留。"

    static func matches(_ draft: String, namedCards: [String]) -> Bool {
        let completed = #"已(?:经|成功)?(?:(?:将|把|在|对)[^，。！？；、\n]{1,48}?)?(?:保存|写回|更新|调整|改名|重排|移至|移到)|(?:保存|调整|更新)完(?:成|毕)|\b(?:i(?: have|'ve)?\s+|successfully\s+|has been\s+|have been\s+)(?:saved|updated|renamed|reordered|moved)\b"#
        let declined = #"尚未|未(?:能|完成|保存|执行|改动|更改|调整)|没(?:有)?(?:保存|写回|调整)|无法|只(?:是|提供).*建议|(?:保持|维持|維持)[^，。]{0,24}(?:原样|原樣|原状|原狀|不变|不變)|(?:not|never)\s+(?:saved|updated|renamed|reordered|moved)|\bremains? unchanged\b"#
        let layoutTerms = #"工作台|佈局|布局|卡片|张卡|页签|頁籤|面板|\b(?:workbench|workspace|layout|panels?|tabs?|cards?)\b"#
        let location = #"(?:在|于|於)[^，。！？；：、\n]{0,48}?(?:工作台|卡片|页签|頁籤|面板)(?:中|内|內|里|裡|上)?|(?:工作台|卡片|页签|頁籤|面板)(?:中|内|內|里|裡|上)的?|\b(?:in|within)\s+(?:(?:the|this|that|a)\s+)?(?:workbench|workspace|panels?|tabs?|cards?)\b"#
        let localAdjustment = #"(?:保存|写回)(?:了|本次|这次|上述|这些|\s)*(?:调整(?:结果)?|改动|变更)\s*$|\bsaved\s+(?:the\s+)?(?:adjustments?|changes|edits)\s*$"#
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        var fenced = false
        for line in draft.prefix(16_000).split(whereSeparator: \.isNewline) {
            let row = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if row.hasPrefix("```") || row.hasPrefix("~~~") { fenced.toggle(); continue }
            guard !fenced, !row.hasPrefix(">"), !(row.hasPrefix("「") && row.hasSuffix("」")),
                  !(row.hasPrefix("“") && row.hasSuffix("”")) else { continue }
            for clause in row.replacingOccurrences(of: "**", with: "").split(whereSeparator: { "。！？；，!?;,".contains($0) }) {
                let text = String(clause)
                guard text.range(of: completed, options: options) != nil,
                      text.range(of: declined, options: options) == nil else { continue }
                // A workbench can be the place where a fact was saved, or
                // the thing whose layout was saved. A separate claim about
                // what stayed put does not change the subject of the save.
                let target = text.replacingOccurrences(of: location, with: "", options: options)
                if target.range(of: layoutTerms, options: options) != nil || namedCards.contains(where: target.localizedStandardContains)
                    || (target != text && target.range(of: localAdjustment, options: options) != nil) { return true }
            }
        }
        return false
    }
}

public struct ReadingComponentInstallation: Sendable {
    public let project: BookProject
    public let view: ViewDefinition
    public let created: Bool
    public let priorComposition: CompositionDefinition?
    public let editProtection: ReadingComponentEditProtection?
    public let patchRebased: Bool

    init(project: BookProject, view: ViewDefinition, created: Bool, priorComposition: CompositionDefinition? = nil,
         editProtection: ReadingComponentEditProtection? = nil, patchRebased: Bool = false) {
        self.project = project; self.view = view; self.created = created
        self.priorComposition = priorComposition
        self.editProtection = editProtection
        self.patchRebased = patchRebased
    }
}

extension LibraryRepository {
    /// Load and append in a single actor turn. A frozen chat project must never
    /// overwrite edits, analyses, notes or other components saved in the meantime.
    public func ensureReadingComponent(bookID: String, sourceHash: String, view: ViewDefinition,
                                       equivalentKinds: Set<ComponentKind> = [], forceNew: Bool = false, grant: ControlledWriteGrant? = nil) throws -> ReadingComponentInstallation {
        try Task.checkCancellation()
        let directory = try bookDirectory(bookID, mustExist: true)
        try recoverDocument(in: directory)
        var current = try readProject(in: directory)
        guard current.sourceHash == sourceHash else { throw ReadingError.invalid("原书版本已改变，未加入组件。") }
        guard view.scope == "current", view.configuration == nil, !view.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReadingError.invalid("只能按需追加当前范围的组件配置。")
        }
        let composition = view.rendererID == "reading.composition"
        guard composition == (view.composition != nil) else { throw ReadingError.invalid("组合组件缺少有效定义。") }
        guard !forceNew || composition else { throw ReadingError.invalid("只有组合工作台可另存独立读法，内建组件仍复用。") }
        let matches = current.views.filter { saved in
            if composition { return saved.rendererID == view.rendererID && saved.composition == view.composition && (ReadingWorkbench.isWorkbench(view) || saved.title == view.title) }
            return saved.rendererID == view.rendererID && (view.rendererID != nil || equivalentKinds.union([view.kind]).contains(saved.kind))
        }
        let disabledViews = PluginEngine.disabledViewIDs(in: current)
        let isDisabled: (ViewDefinition) -> Bool = { disabledViews.contains($0.id) }
        if !forceNew, let match = matches.first(where: { $0.configuration?["presentation"] != "inline" }) {
            guard !isDisabled(match) else { throw ReadingError.invalid("此组件属于停用的声明包，请先在插件页启用；没有创建重复副本。") }
            return .init(project: current, view: match, created: false)
        }
        // An inline-only renderer is not a navigable component. Preserve its
        // declaration and add a sidebar view, without bypassing disabled packs.
        guard !matches.contains(where: isDisabled) else { throw ReadingError.invalid("此组件属于停用的声明包，请先在插件页启用；没有创建重复副本。") }
        guard current.views.count < 128, !current.views.contains(where: { $0.id == view.id }) else { throw ReadingError.invalid("组件数量达到上限或标识已存在。") }
        if let definition = view.composition { try CompositionRuntime.validate(definition, in: current) }
        let before = current
        current.views.append(view)
        try Task.checkCancellation()
        let saved = try saveCanonicalProject(current)
        try followOwnComponentAppend(grant: grant, before: before, after: saved)
        return .init(project: saved, view: view, created: true)
    }
}
