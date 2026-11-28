import Foundation

/// Attribute proposed claims against evidence before publishing a workbench.
/// The review sees neither the conversation that made the draft nor write tools.
struct ReadingSourceAttributionReview {
    struct Field {
        let path: String
        let text: String
    }

    let fields: [Field]
    let draft: String
    let packet: ReadingSemanticReview.Packet

    static func requested(_ question: String) -> Bool {
        let normalized = question.lowercased()
        let asksToDistinguish = ["区分", "區分", "分清", "区别", "區別", "辨别", "辨別", "是不是", "是否", "distinguish", "separate", "whether", "which"].contains(where: normalized.contains)
        let asksAboutWitnessing = ["亲眼", "親眼", "亲见", "親見", "亲历", "親歷", "目击", "目擊", "眼见", "眼見", "现场观察", "現場觀察", "实地观察", "實地觀察", "firsthand", "first-hand", "eyewitness", "direct observation"].contains(where: normalized.contains)
        let asksAboutAttribution = ["作者", "转引", "轉引", "转述", "轉述", "引述", "概述", "谁的说法", "誰的說法", "author", "reported", "hearsay", "narrator"].contains(where: normalized.contains)
        return asksToDistinguish && asksAboutWitnessing && asksAboutAttribution
    }

    static func prepare(_ data: Data, session: ReadingQuerySession) throws -> Self? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let wrapped = (root["batch"] as? [String: Any])?["knowledge"] as? [String: Any]
        let knowledge = wrapped ?? root
        let prefix = wrapped == nil ? "" : "/batch/knowledge"
        var fields: [Field] = [], rows: [String] = []
        for collection in ["entities", "events", "relations"] {
            for (index, row) in (knowledge[collection] as? [[String: Any]] ?? []).enumerated() {
                try Task.checkCancellation()
                let refs = Set((row["evidence"] as? [[String: Any]] ?? []).compactMap { $0["unitID"] as? String })
                guard !refs.isEmpty else { continue }
                let path = "\(prefix)/\(collection)/\(index)"
                var values = [Field]()
                for key in ["name", "summary", "label", "note"] {
                    if let text = row[key] as? String, !text.isEmpty { values.append(.init(path: path + "/" + key, text: text)) }
                }
                let properties = row["properties"] as? [String: String] ?? [:]
                for key in properties.keys.sorted() {
                    guard let text = properties[key], !text.isEmpty else { continue }
                    let escaped = key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
                    values.append(.init(path: path + "/properties/" + escaped, text: text))
                }
                guard !values.isEmpty else { continue }
                fields += values
                rows.append(values.map { "\($0.path)\n\($0.text)" }.joined(separator: "\n") + "\n" + refs.sorted().map { "[unit:\($0)]" }.joined(separator: " "))
            }
        }
        let draft = rows.joined(separator: "\n\n")
        guard !fields.isEmpty, let packet = try ReadingSemanticReview.packet(draft: draft, session: session) else { return nil }
        return .init(fields: fields, draft: draft, packet: packet)
    }

    func messages(question: String) -> [[String: Any]] {
        var messages = ReadingSemanticReview.messages(question: question, draft: draft, packet: packet)
        messages[0]["content"] = ReadingSemanticReview.instructions + """
        \n本次只查即将保存的读书资料的说法归属。首要查把作者概述的规律、对过去一段时间的概述、他人转引或作者推断写成作者当场亲见，以及因误解原句改变了转引的说法或时间。第一人称段落本身不能证明所有陈述都是亲见。区分当场发生、作者描述通常会怎样及对较长时间的记述。没有亲见依据时用作者记述，不声称相反事实。不要求固定类型、列名或组件。claim只复制同一字段内最具体的有问题的原样短句，不复制字段路径、多字段或通用标签。若分类标签和说明都要改，在reason点明这一点。每条quote只抄一小段连续原句，避免拼接。这次的归属问题可省略missingText。
        """
        return messages
    }

    func issues(_ answer: String) throws -> [[String: Any]] {
        let review = try ReadingSemanticReview.parse(answer, draft: draft, packet: packet, requiresMissingText: false)
        guard review.status != "insufficient" || review.findings.contains(where: { !$0.quote.isEmpty }) else {
            throw ReadingError.invalid("本次原文不足以独立核对资料归属。")
        }
        var seen = Set<String>()
        return try review.findings.filter { !$0.quote.isEmpty }.flatMap { finding -> [[String: Any]] in
            let matching = fields.filter { SourceTextLiteral.contains(finding.claim, in: $0.text) }
            guard !matching.isEmpty else { throw ReadingError.invalid("核对意见的claim须来自同一个待保存字段。") }
            return matching.filter { seen.insert($0.path).inserted }.map { field in
                ["kind": "source_attribution", "path": field.path, "pathBase": "tool_arguments", "claim": finding.claim,
                 "sourceID": finding.sourceID, "quote": finding.quote, "reason": finding.reason]
            }
        }
    }
}
