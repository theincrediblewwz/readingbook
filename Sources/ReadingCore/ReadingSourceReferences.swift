import Foundation

extension ReadingQuerySession {
    func sourceReferenceID(unitID: String, text: String) throws -> String {
        "source-" + String(try BookImporter.sha256(Data((snapshot.scopeFingerprint + "\n" + unitID + "\n" + text).utf8)).prefix(32))
    }

    /// Expand references to text already supplied in this session. Evidence
    /// may reuse a uniquely declared anchor in the same knowledge batch.
    /// The ordinary literal, snapshot and proposal checks still run next.
    func resolveSourceReferences(in data: Data) throws -> Data {
        try resolveProposalSourceReferences(in: data, restoringPDFQuotes: false).data
    }

    func resolveProposalSourceReferences(in data: Data, restoringPDFQuotes: Bool) throws -> (data: Data, restored: Int) {
        guard data.count <= 262_144 else { throw invalid("整理批次过大，请先保存少量核心资料。") }
        let input = try JSONSerialization.jsonObject(with: data)
        let root = input as? [String: Any] ?? [:]
        let batch = root["batch"] as? [String: Any] ?? root
        let knowledge = batch["knowledge"] as? [String: Any] ?? batch
        let declarations: [[String: Any]]
        let anchorPath: String
        declarations = knowledge["anchors"] as? [[String: Any]] ?? []
        anchorPath = "$" + (root["batch"] == nil ? "" : ".batch") + (batch["knowledge"] == nil ? "" : ".knowledge") + ".anchors"
        func supplied(_ evidence: Evidence) -> Bool {
            !evidence.quote.isEmpty && snapshot.admits(evidence) && sourceExcerpts.contains {
                $0.0 == evidence.unitID && SourceTextLiteral.contains(evidence.quote, in: $0.1)
            }
        }
        let canRestore = restoringPDFQuotes && snapshot.sourceIsPDF
        struct QuoteKey: Hashable { let unitID: String; let quote: Data; let prefix: Data; let suffix: Data }
        var checked = Set<QuoteKey>(), restoredQuotes: [QuoteKey: String] = [:]
        func restoredRow(_ row: [String: Any], isAnchor: Bool) throws -> [String: Any]? {
            let fields: Set<String> = isAnchor ? ["clientID", "unitID", "quote", "prefix", "suffix"] : ["unitID", "quote"]
            guard canRestore, let project, Set(row.keys).isSubset(of: fields),
                  let id = row["unitID"] as? String, let quote = row["quote"] as? String, (1...32_768).contains(quote.utf8.count),
                  row["prefix"] == nil || row["prefix"] is String, row["suffix"] == nil || row["suffix"] is String,
                  let slice = snapshot.sourceSlice(id: id), sourceExcerpts.contains(where: { $0.0 == id }) else { return nil }
            let prefix = row["prefix"] as? String ?? "", suffix = row["suffix"] as? String ?? ""
            let key = QuoteKey(unitID: id, quote: Data(quote.utf8), prefix: Data(prefix.utf8), suffix: Data(suffix.utf8))
            if checked.insert(key).inserted {
                try Task.checkCancellation()
                // Resolve a unique layout-only variant, then prove that the
                // exact result was actually sent and can be anchored now.
                // Merely being in the frozen scope does not grant a quote.
                if !SourceTextLiteral.contains(quote, in: slice.text),
                   let literal = ReadingReviewQuote.resolvePDFProposal(quote, in: slice.text),
                   !literal.utf8.elementsEqual(quote.utf8), supplied(.init(unitID: id, quote: literal)),
                   (try? ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash, unitID: id,
                      quote: literal, prefix: prefix, suffix: suffix, in: project)) != nil {
                    restoredQuotes[key] = literal
                }
            }
            guard let literal = restoredQuotes[key] else { return nil }
            var result = row
            result["quote"] = literal
            return result
        }
        let anchorIDs = Dictionary(grouping: declarations.enumerated().compactMap { index, declaration in
            (declaration["clientID"] as? String).map { ($0, index) }
        }, by: \.0)
        var local = [String: (path: String, evidence: Evidence?)]()
        for (id, entries) in anchorIDs where entries.count == 1 && !id.isEmpty && id.utf8.count <= 128 && sourceReferences[id] == nil {
            let index = entries[0].1
            let raw = declarations[index]
            let row = try restoredRow(raw, isAnchor: true) ?? raw
            let evidence: Evidence?
            if Set(row.keys) == ["clientID", "sourceRef"], let reference = row["sourceRef"] as? String {
                evidence = sourceReferences[reference]
            } else if Set(row.keys).isSubset(of: ["clientID", "unitID", "quote", "prefix", "suffix"]),
                      let unitID = row["unitID"] as? String, let quote = row["quote"] as? String {
                evidence = .init(unitID: unitID, quote: quote)
            } else { evidence = nil }
            local[id] = ("\(anchorPath)[\(index)]", evidence.flatMap { supplied($0) ? $0 : nil })
        }
        var issues: [ReadingSourceReferenceError.Issue] = [], affected = 0, restored = 0
        var invalidDeclarations = Set<String>()
        func expand(_ value: Any, depth: Int, path: String, sourceField: String? = nil) throws -> Any {
            guard depth < 32 else { throw invalid("整理批次的嵌套层级过深。") }
            if let row = value as? [String: Any] {
                if sourceField != nil, let ref = row["sourceRef"] {
                    let reference = ref as? String
                    // Anchors can use a host reference. Only evidence can
                    // refer back to a declaration, so chains cannot form.
                    let declaration = sourceField == "evidence" ? reference.flatMap { local[$0] } : nil
                    let source = reference.flatMap { sourceReferences[$0] }.flatMap { supplied($0) ? $0 : nil }
                        ?? declaration?.evidence
                    let extra = Set(row.keys).subtracting(["sourceRef", "clientID"]).sorted()
                    guard let source, extra.isEmpty else {
                        affected += 1
                        if let declaration, declaration.evidence == nil {
                            if issues.count < 32, invalidDeclarations.insert(declaration.path).inserted {
                                issues.append(.init(path: declaration.path, sourceRef: reference ?? "",
                                    reason: "多个证据项可以共用这个锚点。请只修这里的clientID、原文编号或逐字引用，使它指向已提供且仍可用的片段。",
                                    removeFields: [], sourceRefIsValid: false, correctedShapeExample: nil))
                            }
                        } else if issues.count < 32 {
                            var example: [String: String]?
                            if source != nil, let reference {
                                example = ["sourceRef": reference]
                                if let id = row["clientID"] as? String { example?["clientID"] = String(id.prefix(128)) }
                            }
                            issues.append(.init(path: String(path.prefix(240)), sourceRef: String((reference ?? "[非字符串]").prefix(128)),
                                reason: source != nil ? "这个sourceRef有效，但与其他字段混用。请删除removeFields列出的字段后重交。" : "请使用本次实际提供且仍可用的原文编号，或在同批evidence引用唯一声明且核验通过的锚点。",
                                removeFields: extra, sourceRefIsValid: source != nil, correctedShapeExample: example))
                        }
                        return row
                    }
                    var result: [String: Any] = ["unitID": source.unitID, "quote": source.quote]
                    if let clientID = row["clientID"] { result["clientID"] = clientID }
                    return result
                }
                if let sourceField, let result = try restoredRow(row, isAnchor: sourceField == "anchors") {
                    restored += 1
                    return result
                }
                var result: [String: Any] = [:]
                for key in row.keys.sorted() {
                    result[key] = try expand(row[key]!, depth: depth + 1, path: path + "." + key,
                        sourceField: key == "evidence" || key == "anchors" ? key : nil)
                }
                return result
            }
            if let rows = value as? [Any] {
                return try rows.enumerated().map { try expand($0.element, depth: depth + 1, path: path + "[\($0.offset)]", sourceField: sourceField) }
            }
            return value
        }
        let value = try expand(input, depth: 0, path: "$")
        if affected > 0 { throw ReadingSourceReferenceError(issueValues: issues, affectedCount: affected) }
        let resolved = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        guard resolved.count <= 262_144 else { throw invalid("引用展开后的整理批次过大，请拆成较小批次。") }
        return (resolved, restored)
    }
}
