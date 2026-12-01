import Foundation

struct ReadingSourceDelivery {
    private struct Message: Hashable {
        let role: String
        let content: String
    }
    private var deliveries: [Message: Set<String>] = [:]

    static func completeIDs(in packet: String, snapshot: ReadingQuerySnapshot) throws -> Set<String> {
        guard let root = try JSONSerialization.jsonObject(with: Data(packet.utf8)) as? [String: Any] else { return [] }
        let preloaded = root["actualReadFragments"] as? [[String: Any]]
        let rows = preloaded ?? (root["ok"] as? Bool == true ? root["items"] as? [[String: Any]] ?? [root] : [])
        return Set(rows.compactMap { row -> String? in
            if preloaded != nil {
                guard row["kind"] as? String == "unit", row["fragmentTruncated"] as? Bool == false else { return nil }
            } else {
                guard row["ok"] as? Bool == true, row["offset"] as? Int == 0, row["nextOffset"] is NSNull else { return nil }
            }
            guard let id = row["id"] as? String, let source = snapshot.sourceSlice(id: id),
                  let text = row["text"] as? String, !text.isEmpty, source.text.utf8.elementsEqual(text.utf8) else { return nil }
            return id
        })
    }

    mutating func record(_ ids: Set<String>, role: String, content: String) {
        if !ids.isEmpty { deliveries[Message(role: role, content: content)] = ids }
    }

    func visible(in messages: [[String: Any]]) -> Set<String> {
        guard !deliveries.isEmpty else { return [] }
        var ids = Set<String>()
        for row in messages {
            guard let role = row["role"] as? String, role == "user" || role == "tool", let content = row["content"] as? String,
                  let delivered = deliveries[Message(role: role, content: content)] else { continue }
            ids.formUnion(delivered)
        }
        return ids
    }
}

extension ReadingQuerySession {
    private var currentBookSourceLine: String? {
        guard knowledgeChatMaterial != nil else { return nil }
        guard let project, project.id == snapshot.bookID, project.sourceHash == snapshot.sourceHash else { return "原文来源：当前书（书名未提供）" }
        let title = project.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? "原文来源：当前书（书名未提供）" : "原文来源：当前书《" + String(title.prefix(240)) + "》"
    }

    /// Present one successful on-demand read as book text, while retaining the
    /// canonical JSON result for host validation and diagnostics. References
    /// bind only the exact returned fragment, never an unread full page.
    mutating func modelSourceReadText(_ payload: String, showsNeighbors: Bool = true) throws -> String {
        if let batch = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
           batch["ok"] as? Bool == true, let rows = batch["items"] as? [[String: Any]], !rows.isEmpty {
            // Stage all reference changes: an inconsistent row must not issue
            // references for other rows in an envelope that was never sent.
            guard rows.count <= 8, Set(rows.compactMap { $0["id"] as? String }).count == rows.count else {
                throw invalid("批读原文的单元身份重复或超出上限。")
            }
            var staged = self, sections = [String]()
            for row in rows {
                guard let id = row["id"] as? String, let text = row["text"] as? String,
                      row["ok"] as? Bool == true else { throw invalid("批读原文的实际片段封装不完整。") }
                if text.isEmpty {
                    guard snapshot.sources.contains(where: { $0.unitID == id && $0.text.isEmpty }), !id.contains("\n"), !id.contains("\r") else {
                        throw invalid("批读的空白单元不在实际冻结原文中。")
                    }
                    sections.append("【原文 [unit:\(id)]｜空白单元】")
                }
                else { sections.append(try staged.modelSourceReadText(json(row), showsNeighbors: false)) }
            }
            if let remaining = batch["remainingIDs"] as? [String], !remaining.isEmpty {
                sections.append("尚未读取的单元：" + remaining.joined(separator: "、") + "（可用source_read的ids继续）。")
            }
            if let reused = batch["reusedIDs"] as? [String], !reused.isEmpty {
                sections.append(sourceReuseMessage(reused))
            }
            var text = sections.joined(separator: "\n\n")
            let displayed = rows.compactMap { row -> Evidence? in
                guard row["offset"] as? Int == 0, row["nextOffset"] as? Int == nil,
                      let id = row["id"] as? String, let text = row["text"] as? String, !text.isEmpty else { return nil }
                return Evidence(unitID: id, quote: text)
            }
            if let note = staged.continuityNotice(for: displayed, includingRecent: showsNeighbors, maximumBytes: payload.utf8.count - text.utf8.count) {
                text += note
            }
            guard text.utf8.count <= payload.utf8.count else { throw invalid("批读正文排版超过已核对预算，未发送正文。") }
            sourceReferences = staged.sourceReferences
            if showsNeighbors, let line = currentBookSourceLine { return line + "\n" + text }
            return text
        }
        guard let value = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              value["ok"] as? Bool == true, let id = value["id"] as? String, let text = value["text"] as? String, !text.isEmpty,
              let offset = value["offset"] as? Int else { return payload }
        let evidence = Evidence(unitID: id, quote: text), reference = try sourceReferenceID(unitID: id, text: text)
        guard sourceExcerpts.contains(where: { $0.0 == id && SourceTextLiteral.contains(text, in: $0.1) }),
              sourceReferences[reference] == nil || sourceReferences[reference] == evidence else {
            throw invalid("按需原文的实际片段与引用身份不一致，未发送正文。")
        }
        if !text.isEmpty, text.count <= 32_768 {
            sourceReferences[reference] = evidence
            if !id.hasPrefix("source-"), (try? ControlledChangeCoding.requireID(id)) != nil,
               sourceReferences[id] == nil || sourceReferences[id] == evidence { sourceReferences[id] = evidence }
        }
        let next = value["nextOffset"] as? Int
        var row: [String: Any] = ["kind": "unit", "id": id, "text": text,
            "fragmentTruncated": offset != 0 || next != nil, "sourceRef": reference]
        if let locator = value["locator"] as? String { row["locator"] = locator }
        var result = try modelSourceText(json(["actualReadFragments": [row]]), namesCurrentBook: false)
        if let next { result += "\n\n后续起点：\(next)（source_read 的 offset）。" }
        if showsNeighbors, offset == 0, next == nil,
           let note = continuityNotice(for: [evidence], includingRecent: true, maximumBytes: payload.utf8.count - result.utf8.count) {
            result += note
        }
        guard result.utf8.count <= payload.utf8.count else { throw invalid("按需原文排版超过已核对预算，未发送正文。") }
        if showsNeighbors, let line = currentBookSourceLine { return line + "\n" + result }
        return result
    }

    /// The host keeps its canonical evidence envelope for clipping, version
    /// checks and budgets. The model reads the original text with real line
    /// breaks, rather than another JSON string inside its message content.
    func modelSourceText(_ payload: String, namesCurrentBook: Bool = true) throws -> String {
        guard let value = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let rows = value["actualReadFragments"] as? [[String: Any]] else {
            throw invalid("阅读资料的内部封装不完整，未发送正文。")
        }
        var sections: [String] = []
        if let receipts = value["hostToolReceipts"] as? [[String: Any]], !receipts.isEmpty {
            sections.append("本次提问的软件回执（非正文）：\n" + (try json(receipts)))
        }
        if let objects = value["retainedReadObjects"] as? [[String: Any]], !objects.isEmpty {
            let locations = Dictionary(snapshot.sources.map { ($0.unitID, $0.locator) }, uniquingKeysWith: { first, _ in first })
            let lines = objects.map { object -> String in
                var lines = ["- \(object["name"] as? String ?? "资料")（资料ID：\(object["id"] as? String ?? "")）"]
                if let fields = object["fields"] as? [String: String], !fields.isEmpty {
                    lines.append("  已存字段：" + fields.keys.sorted().map { $0 + "=" + fields[$0]! }.joined(separator: "；"))
                }
                if let time = object["timeSummary"] as? String { lines.append("  时间说明：" + time) }
                if let references = object["references"] as? [String: [String]], !references.isEmpty {
                    lines.append("  关联：" + references.keys.sorted().map { $0 + "=" + references[$0]!.joined(separator: ",") }.joined(separator: "；"))
                }
                if let ids = object["sourceUnitIDs"] as? [String], !ids.isEmpty {
                    lines.append("  出处定位：" + ids.map { locations[$0] ?? $0 }.joined(separator: "；"))
                }
                if ["nameTruncated", "summaryTruncated", "fieldsPartial", "referencesPartial", "sourcesPartial"].contains(where: { object[$0] as? Bool == true }) {
                    lines.append("  仅保留部分字段或内容，不能视为完整记录。")
                }
                return lines.joined(separator: "\n")
            }.joined(separator: "\n")
            let jsonRows = try json(objects)
            sections.append("已查看资料目录（已有分析，非原文证据；\(value["readDirectoryPartial"] as? Bool == true ? "部分保留" : "保留的返回项")）：\n" + (lines.utf8.count <= jsonRows.utf8.count ? lines : jsonRows))
        }
        // Fit evidence by existing priority first. For reading, put the
        // complete source units back in original order and keep short
        // quotations separate from the continuous bodies.
        func fullOriginal(_ row: [String: Any]) -> Evidence? {
            guard row["kind"] as? String == "unit", row["fragmentTruncated"] as? Bool == false,
                  let id = row["id"] as? String, let text = row["text"] as? String, !text.isEmpty,
                  snapshot.sourceSlice(id: id)?.text.utf8.elementsEqual(text.utf8) == true else { return nil }
            return Evidence(unitID: id, quote: text)
        }
        let full = rows.enumerated().compactMap { index, row in fullOriginal(row).map { (index, row, $0) } }
            .sorted { (($0.1["order"] as? Int) ?? Int.max, $0.0) < (($1.1["order"] as? Int) ?? Int.max, $1.0) }
        let fullIndices = Set(full.map { $0.0 })
        let ordered = full.map { $0.1 } + rows.enumerated().filter { !fullIndices.contains($0.offset) }.map(\.element)
        let sourceLine = namesCurrentBook ? currentBookSourceLine : nil
        var originBytes = 0
        for row in ordered {
            guard let kind = row["kind"] as? String, ["unit", "doc", "message"].contains(kind),
                  let id = row["id"] as? String, !id.contains("\n"), !id.contains("\r"),
                  let text = row["text"] as? String, let partial = row["fragmentTruncated"] as? Bool else {
                throw invalid("阅读片段的内部身份不完整，未发送正文。")
            }
            let label = kind == "unit" ? "原文" : kind == "doc" ? "已分享笔记" : "旧问答"
            let complete = !partial && (kind != "unit" || fullOriginal(row) != nil)
            let status = text.isEmpty && kind == "unit" ? "所在单元无提取文字" : complete ? "本范围完整" : "节选"
            let page = kind == "unit" ? snapshot.sourceSlice(id: id)?.pdfPageLabel.map { "｜" + $0 } ?? "" : ""
            var heading = "【\(label) [\(kind):\(id)]\(page)｜\(status)】"
            if kind == "unit", originBytes == 0, let sourceLine {
                heading += "\n" + sourceLine
                originBytes = 1 + sourceLine.utf8.count
            }
            if kind == "doc", let title = row["title"] as? String {
                heading += "\n" + String(title.prefix(200)).components(separatedBy: .newlines).joined(separator: " ")
            }
            if let quote = row["answerQuote"] as? String { heading += "\n答复可用原句：" + quote }
            let reference = row["sourceRef"] as? String ?? (try? sourceReferenceID(unitID: id, text: text))
            if kind == "unit", text.count <= 32_768,
               sourceReferences[id] != Evidence(unitID: id, quote: text),
               let reference, sourceReferences[reference] == Evidence(unitID: id, quote: text) {
                // Unusual source IDs cannot be a proposal reference. Preserve
                // the actual issued reference instead of guessing a new one.
                heading += "\n整理引用编号：" + reference
            }
            sections.append(heading + "\n" + text)
        }
        var text = sections.joined(separator: "\n\n")
        // The host title is message metadata, outside the validated evidence envelope.
        // The enclosing request budget measures the complete string including the title.
        let displayBudget = payload.utf8.count + originBytes
        if let note = continuityNotice(for: full.map { $0.2 }, includingRecent: false, maximumBytes: displayBudget - text.utf8.count) {
            text += note
        }
        guard text.utf8.count <= displayBudget else { throw invalid("阅读资料排版超过已核对预算，未发送正文。") }
        return text
    }

    private func continuityNotice(for displayed: [Evidence], includingRecent: Bool, maximumBytes: Int) -> String? {
        guard let project, !displayed.isEmpty, maximumBytes >= 110 else { return nil }
        let freshIDs = Set(displayed.map(\.unitID))
        let recent = includingRecent ? sourceExcerpts.suffix(16).compactMap { id, text -> Evidence? in
            guard !freshIDs.contains(id), snapshot.sourceSlice(id: id)?.text.utf8.elementsEqual(text.utf8) == true else { return nil }
            return .init(unitID: id, quote: text)
        } : []
        let byID = Dictionary((displayed + recent).map { ($0.unitID, $0) }, uniquingKeysWith: { first, _ in first })
        guard byID.count >= 2 else { return nil }
        let ordered = project.units.filter { byID[$0.id] != nil }.sorted { $0.order < $1.order }
        let format = URL(fileURLWithPath: project.originalName).pathExtension.lowercased()
        let title = "\n\n软件核对的原文衔接（正文标题和节选边界是显示信息）："
        var note = title
        for (first, second) in zip(ordered, ordered.dropFirst()) {
            guard freshIDs.contains(first.id) || freshIDs.contains(second.id), let left = byID[first.id], let right = byID[second.id],
                  let join = ReadingSourceContinuity.between(left, in: first, and: right, in: second, format: format) else { continue }
            let row = "\n[unit:\(first.id)] → [unit:\(second.id)] \(join.modelLabel)"
            guard note.utf8.count + row.utf8.count <= min(1_350, maximumBytes) else { break }
            note += row
        }
        return note == title ? nil : note
    }

    /// A short reference means the exact initial fragment, not the entire
    /// canonical page. Never overwrite an already issued reference or grant
    /// evidence for an index entry which was not actually supplied.
    mutating func registerInitialSourceReferences() throws {
        // Reserve canonical hashes first, so a deliberately unusual unit ID
        // cannot overwrite another fragment's existing reference.
        var entries: [Evidence] = []
        for (id, text) in sourceExcerpts where text.count <= 32_768 {
            let evidence = Evidence(unitID: id, quote: text)
            let stable = try sourceReferenceID(unitID: id, text: text)
            guard sourceReferences[stable] == nil || sourceReferences[stable] == evidence else {
                throw invalid("原文引用身份发生冲突，未重新绑定。")
            }
            sourceReferences[stable] = evidence
            entries.append(evidence)
        }
        for evidence in entries {
            let id = evidence.unitID
            guard (try? ControlledChangeCoding.requireID(id)) != nil,
                  sourceReferences[id] == nil || sourceReferences[id] == evidence else { continue }
            sourceReferences[id] = evidence
        }
    }
}
