import Foundation

/// One rejected, in-memory tool draft per frozen query session. This is not a
/// saved proposal or a write grant. Every repaired draft re-enters the original
/// tool's complete decoder, source checks and host review.
struct ReadingToolDraft {
    let id = UUID().uuidString
    let tool: String
    let arguments: Data
    var rawJSON = false
    var feedback: String?
    var verifiedDatePaths: [String] = []

    var offer: [String: Any] {
        var details: [String: Any] = ["draftID": id, "tool": tool, "editTool": ReadingQueryToolCatalog.draftRepairName,
         "format": rawJSON ? "json_text" : "json_object",
         "originalBytes": arguments.count,
         "pathSyntax": rawJSON ? "使用textEdits:[{before,after}]替换唯一匹配的短原文，before包含错误附近足够上下文；不要计算字符下标。修正后重新解析并交原工具完整校验。" : "JSON Pointer。set改字段或用数组末尾/-追加一项；remove删字段；move用from/path移动已有内容，目标不能覆盖已有字段。草案在本次任务保留，无需重发整份资料。"]
        if !verifiedDatePaths.isEmpty { details["verifiedDatePaths"] = verifiedDatePaths }
        return details
    }

    func applying(_ request: [String: Any]) throws -> [String: Any] {
        if rawJSON { return try applyingText(request) }
        guard Set(request.keys) == (request["targetTool"] == nil ? ["draftID", "edits"] : ["draftID", "edits", "targetTool"]), request["draftID"] as? String == id,
              let edits = request["edits"] as? [[String: Any]], (1...32).contains(edits.count),
              try JSONSerialization.data(withJSONObject: request).count <= 16_384 else {
            throw ReadingError.invalid("局部修正需本次失败草案的draftID和1至32项edits，合计不超过16KiB。")
        }
        let original = try JSONSerialization.jsonObject(with: arguments)
        var root = original
        for (index, edit) in edits.enumerated() {
            do { root = try Self.apply(edit, to: root) }
            catch {
                var issue: [String: Any] = ["kind": "draft_patch", "path": "/edits/\(index)",
                    "pathBase": "repair_request", "reason": error.localizedDescription]
                for key in ["operation", "path", "from"] {
                    if let value = edit[key] as? String { issue[key == "path" ? "draftPath" : key] = String(value.prefix(512)) }
                }
                throw ReadingToolArgumentError(issues: [issue], rawArguments: nil)
            }
        }
        for path in verifiedDatePaths {
            let tokens = try Self.tokens(path)
            let previous = try Self.value(original, tokens: tokens[...])
            let revised = try? Self.value(root, tokens: tokens[...])
            let before = try JSONSerialization.data(withJSONObject: ["checked": previous], options: [.sortedKeys])
            let after = try revised.map { try JSONSerialization.data(withJSONObject: ["checked": $0], options: [.sortedKeys]) }
            guard before == after else {
                throw ReadingToolArgumentError(issues: [["kind": "verified_date_changed", "path": path,
                    "pathBase": "tool_arguments", "reason": "这项已经核对通过，保留原值，只修正反馈中的字段。"]], rawArguments: nil)
            }
        }
        guard let object = root as? [String: Any], try JSONSerialization.data(withJSONObject: object).count <= (tool == "component_show" ? 32_768 : 262_144) else {
            throw ReadingError.invalid("修正后的完整草案超过原工具大小上限；没有执行或保存。")
        }
        return object
    }

    private static func apply(_ edit: [String: Any], to root: Any) throws -> Any {
        if edit["operation"] as? String == "move" {
            guard Set(edit.keys) == ["operation", "from", "path"], let from = edit["from"] as? String,
                  let path = edit["path"] as? String else { throw ReadingError.invalid("move只接收from和path，移动已有内容。") }
            let source = try tokens(from), destination = try tokens(path)
            guard !destination.starts(with: source) else { throw ReadingError.invalid("不能把字段移动到自身或自己的子字段。") }
            let moved = try value(root, tokens: source[...])
            let remaining = try self.edit(root, tokens: source[...], value: nil, remove: true)
            return try self.edit(remaining, tokens: destination[...], value: moved, remove: false, mustBeAbsent: true)
        }
        guard let operation = edit["operation"] as? String, ["set", "remove"].contains(operation),
              Set(edit.keys) == (operation == "set" ? ["operation", "path", "value"] : ["operation", "path"]),
              let path = edit["path"] as? String else { throw ReadingError.invalid("set须提供path和value，remove须提供path。") }
        let pathTokens = try tokens(path)
        return try self.edit(root, tokens: pathTokens[...], value: edit["value"], remove: operation == "remove")
    }

    private func applyingText(_ request: [String: Any]) throws -> [String: Any] {
        guard Set(request.keys) == (request["targetTool"] == nil ? ["draftID", "textEdits"] : ["draftID", "textEdits", "targetTool"]),
              request["targetTool"] == nil || request["targetTool"] as? String == tool,
              request["draftID"] as? String == id,
              let edits = request["textEdits"] as? [[String: String]], (1...32).contains(edits.count),
              try JSONSerialization.data(withJSONObject: request).count <= 16_384 else {
            throw ReadingError.invalid("语法草稿接收draftID和1至32项textEdits，每项before/after，合计不超过16KiB；targetTool可省略或重复原工具，不能切换工具。")
        }
        var text = String(decoding: arguments, as: UTF8.self)
        for edit in edits {
            guard Set(edit.keys) == ["before", "after"], let before = edit["before"], let after = edit["after"],
                  !before.isEmpty, before.count <= 512, after.count <= 2048,
                  let match = text.range(of: before, options: .literal),
                  text.range(of: before, options: .literal, range: text.index(after: match.lowerBound)..<text.endIndex) == nil else {
                throw ReadingError.invalid("before须唯一匹配当前草稿中的短文字（最多512字）；after最多2048字。匹配缺失或歧义时未修改草稿。")
            }
            text.replaceSubrange(match, with: after)
        }
        return try ReadingToolArguments.parse(Data(text.utf8), maximumBytes: tool == "component_show" ? 32_768 : 262_144)
    }

    private static func tokens(_ path: String) throws -> [String] {
        guard path.hasPrefix("/"), path.utf8.count <= 512 else { throw ReadingError.invalid("path需为非空JSON Pointer，不能替换整个草案。") }
        let raw = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard raw.count <= 16 else { throw ReadingError.invalid("修正字段路径超过16层。") }
        return try raw.map { token in
            var result = "", iterator = token.makeIterator()
            while let character = iterator.next() {
                if character == "~" {
                    guard let escaped = iterator.next(), escaped == "0" || escaped == "1" else { throw ReadingError.invalid("路径中的~须写成~0，字段名中的/须写成~1。") }
                    result.append(escaped == "0" ? "~" : "/")
                } else { result.append(character) }
            }
            return result
        }
    }
    private static func value(_ current: Any, tokens: ArraySlice<String>) throws -> Any {
        guard let key = tokens.first else { return current }
        if let object = current as? [String: Any], let child = object[key] {
            return try value(child, tokens: tokens.dropFirst())
        }
        if let array = current as? [Any], !key.isEmpty, key.allSatisfy({ $0.isASCII && $0.isNumber }),
           key == "0" || !key.hasPrefix("0"), let index = Int(key), array.indices.contains(index) {
            return try value(array[index], tokens: tokens.dropFirst())
        }
        throw ReadingError.invalid("要移动的草案字段不存在；没有丢弃任何内容。")
    }
    private static func edit(_ current: Any, tokens: ArraySlice<String>, value: Any?, remove: Bool, mustBeAbsent: Bool = false) throws -> Any {
        guard let key = tokens.first else { throw ReadingError.invalid("不能替换整个草案。") }
        let tail = tokens.dropFirst()
        if var object = current as? [String: Any] {
            if tail.isEmpty {
                if remove {
                    guard object.removeValue(forKey: key) != nil else { throw ReadingError.invalid("要删除的草案字段不存在。") }
                } else {
                    guard !mustBeAbsent || object[key] == nil else { throw ReadingError.invalid("移动目标已有内容；请先核对，不能覆盖。") }
                    object[key] = value
                }
            } else {
                guard let child = object[key] else { throw ReadingError.invalid("修正路径的上级字段不存在；请填写实际路径。") }
                object[key] = try edit(child, tokens: tail, value: value, remove: remove, mustBeAbsent: mustBeAbsent)
            }
            return object
        }
        if var array = current as? [Any] {
            if key == "-", tail.isEmpty, !remove, !mustBeAbsent, let value {
                array.append(value)
                return array
            }
            guard !key.isEmpty, key.allSatisfy({ $0.isASCII && $0.isNumber }), key == "0" || !key.hasPrefix("0"),
                  let index = Int(key), array.indices.contains(index) else { throw ReadingError.invalid("修正路径的数组下标无效；改动用已有下标，末尾新增用set与/-。") }
            if tail.isEmpty {
                guard !mustBeAbsent else { throw ReadingError.invalid("移动目标须为未占用的对象字段，不能覆盖数组项。") }
                if remove { array.remove(at: index) }
                else if let value { array[index] = value }
            } else { array[index] = try edit(array[index], tokens: tail, value: value, remove: remove, mustBeAbsent: mustBeAbsent) }
            return array
        }
        throw ReadingError.invalid("修正路径穿过了文字、数字或空值；没有执行任何修改。")
    }
}

extension ReadingQueryToolCatalog {
    static let draftRepairName = "tool_draft_repair"
    static var draftRepairSchema: [String: Any] {
        function(draftRepairName, "修正失败回执中repair所指的草案，再交回原工具完整校验与审阅。只提交错误字段，不重发整份提案；不是批准或提交权限，不能修改已保存数据。", [
            "draftID": ["type": "string", "maxLength": 128],
            "targetTool": ["type": "string", "enum": ReadingQueryToolCatalog.proposalNames.union(["component_show"]).sorted(), "description": "通常省略；可重复原工具名。仅提案业务组放错时切换到本次已授权的对应提案工具，不扩大授权。"],
            "textEdits": ["type": "array", "minItems": 1, "maxItems": 32, "description": "仅format=json_text语法草稿使用，与edits二选一；before须唯一匹配短文字，不使用字符下标。", "items": ["type": "object", "additionalProperties": false, "properties": ["before": ["type": "string", "minLength": 1, "maxLength": 512], "after": ["type": "string", "maxLength": 2048]], "required": ["before", "after"]]],
            "edits": ["type": "array", "minItems": 1, "maxItems": 32, "items": ["type": "object", "additionalProperties": false,
                "properties": ["operation": ["type": "string", "enum": ["set", "remove", "move"]],
                    "from": ["type": "string", "maxLength": 512, "description": "move的已有内容来源JSON Pointer，不与value混用。"],
                    "path": ["type": "string", "maxLength": 512, "description": "JSON Pointer，从/开始，数组用已有数字下标。set可补对象字段、替换值或用数组末尾/-追加；remove删除已有字段/数组项，同一数组删除从后往前。"],
                    "value": ["description": "set的JSON值，可为文字、数值、对象、数组或null；remove不填。"]], "required": ["operation", "path"]]]
        ], required: ["draftID"])
    }
}

extension ReadingQuerySession {
    var repairableToolNames: Set<String> {
        (proposalAccess?.proposalTools.intersection(ReadingQueryToolCatalog.proposalNames) ?? [])
            .union(hostTools?.viewActions.contains("component_show") == true ? ["component_show"] : [])
            .union(ReadingWorkbenchStart.available(hostTools, proposalAccess) ? [ReadingWorkbenchStart.name] : [])
    }
    mutating func resolveToolDraft(name: String, arguments: [String: Any]) throws -> (String, [String: Any]) {
        lastRepairDraft = nil; lastEffectiveTool = nil
        guard name == ReadingQueryToolCatalog.draftRepairName else { lastEffectiveTool = name; return (name, arguments) }
        let id = arguments["draftID"] as? String
        guard let draft = [rejectedComponentDraft, rejectedToolDraft].compactMap({ $0 }).first(where: { $0.id == id }),
              repairableToolNames.contains(draft.tool) else { throw invalid("失败草案已失效或不属于本次授权；没有调用宿主或写入数据。") }
        do {
            let target: String
            if let raw = arguments["targetTool"] {
                guard let requested = raw as? String,
                      (requested == draft.tool || (ReadingQueryToolCatalog.proposalNames.contains(draft.tool) &&
                      proposalAccess?.proposalTools.contains(requested) == true &&
                      ReadingQueryToolCatalog.proposalNames.contains(requested))) else {
                    throw invalid("targetTool须为本次已授权的提案工具；不能切换到未授权操作。")
                }
                target = requested
            } else { target = draft.tool }
            let value = try draft.applying(arguments)
            lastEffectiveTool = target
            return (target, value)
        } catch let error as ReadingToolArgumentError {
            if let raw = error.rawArguments { retainRejectedRawDraft(name: draft.tool, arguments: raw) }
            else { lastRepairDraft = draft }
            throw error
        } catch { lastRepairDraft = draft; throw error }
    }
    private mutating func retain(_ draft: ReadingToolDraft) {
        if draft.tool == "component_show" { rejectedComponentDraft = draft }
        else { rejectedToolDraft = draft }
        lastRepairDraft = draft
    }

    /// Keep the original actionable errors if a later edit itself is invalid.
    /// A newly validated draft gets its own feedback and supersedes this one.
    mutating func retainComponentRepairFeedback(_ receipt: [String: Any]) throws {
        guard var draft = rejectedComponentDraft, draft.id == lastRepairDraft?.id, draft.feedback == nil else { return }
        var feedback = receipt.filter { ["error", "repair", "repairRule", "patchRepair"].contains($0.key) }
        for key in ["compositionIssues", "argumentIssues"] {
            guard let rows = receipt[key] as? [[String: Any]] else { continue }
            var included = [[String: Any]]()
            for row in rows {
                feedback[key] = included + [row]
                if try json(feedback).utf8.count > 4_500 { break }
                included.append(row)
            }
            feedback[key] = included
            if included.count < rows.count { feedback["remainingIssueCount"] = rows.count - included.count }
        }
        draft.feedback = try json(feedback)
        rejectedComponentDraft = draft
    }

    mutating func retainRejectedRawDraft(name: String, arguments: Data) {
        guard repairableToolNames.contains(name), arguments.count <= (name == "component_show" ? 32_768 : 262_144) else { return }
        retain(ReadingToolDraft(tool: name, arguments: arguments, rawJSON: true))
    }
    mutating func retainRejectedDraft(name: String, arguments: [String: Any], error: Error) {
        // A later repository validation must retain the *repaired* arguments,
        // just as the earlier source/shape checks do. Otherwise the next patch
        // silently starts from the older rejected draft and loses valid edits.
        let invalidHostValue: Bool
        if error is ReadingError { invalidHostValue = true }
        else if let controlled = error as? ControlledChangeError, case .invalid = controlled { invalidHostValue = true }
        else { invalidHostValue = false }
        guard repairableToolNames.contains(name),
              invalidHostValue || error is ReadingProposalPreflightError || error is ReadingProposalTemporalError || error is ReadingProposalEvidenceError || error is ReadingSourceReferenceError ||
                error is ReadingProposalReferenceError || error is ReadingProposalMetadataError || error is ReadingProposalShapeError || error is ReadingCompositionError || error is ReadingToolArgumentError || error is DecodingError,
              let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]), data.count <= (name == "component_show" ? 32_768 : 262_144) else { return }
        var draft = ReadingToolDraft(tool: name, arguments: data)
        if let review = error as? ReadingProposalPreflightError {
            draft.verifiedDatePaths = review.issues.lazy.compactMap { $0["verifiedDatePaths"] as? [String] }.first ?? []
        }
        retain(draft)
    }
}
