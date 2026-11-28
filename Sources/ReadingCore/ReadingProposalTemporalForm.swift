import Foundation

/// Repair feedback is scoped to text already supplied to this task. Failed
/// forms remain atomic: reporting several fields never applies a partial batch.
struct ReadingProposalTemporalError: LocalizedError {
    let issues: [[String: Any]]
    var metadataIssues: [[String: String]] = []
    var totalIssueCount: Int? = nil
    var errorDescription: String? { "时间资料有字段需要核对；请一起修正temporalIssues与metadataIssues后显式重交。整批未保存。" }
}

extension ReadingQuerySession {
    /// sourceSpan is a transport convenience, not a second stored time model.
    /// Resolve anchor identities to real SourceUnit.order; never parse IDs or
    /// search unseen book text to guess the model's intended location.
    func resolveTemporalSourceSpans(in data: Data) throws -> Data {
        var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        var batch = root["batch"] as? [String: Any] ?? root
        let wrapped = root["batch"] != nil
        let grouped = batch["knowledge"] != nil
        var knowledge = batch["knowledge"] as? [String: Any] ?? batch
        let path = (wrapped ? "$.batch" : "$") + (grouped ? ".knowledge" : "")
        let anchors = suppliedTemporalAnchors(knowledge: knowledge)
        var issues: [[String: Any]] = []
        for (collection, field) in [("presences", "extent"), ("participations", "extent"), ("eventMetadata", "extent"), ("relationMetadata", "validity")] {
            guard var rows = knowledge[collection] as? [[String: Any]] else { continue }
            for index in rows.indices {
                guard var extent = rows[index][field] as? [String: Any], let rawSpan = extent["sourceSpan"] else { continue }
                let prefix = path + ".\(collection)[\(index)].\(field)"
                func fail(_ reason: String) { issues.append(["path": prefix + ".sourceSpan", "reason": reason]) }
                guard let span = rawSpan as? [String: Any], Set(span.keys).isSubset(of: ["startAnchorID", "endAnchorID"]),
                      let startID = span["startAnchorID"] as? String, !startID.isEmpty,
                      span["endAnchorID"] == nil || span["endAnchorID"] is String else {
                    fail("只填startAnchorID及可选endAnchorID，使用本条sourceAnchorIDs中的真实锚点编号。"); continue
                }
                guard extent["precision"] as? String == "narrative",
                      extent["narrativeDomain"] == nil || extent["narrativeDomain"] as? String == "source-order",
                      ["start", "end", "calendar", "narrativeStart", "narrativeEnd"].allSatisfy({ extent[$0] == nil }) else {
                    // The conflict belongs to the whole extent, not to the
                    // valid sourceSpan child. Keep both supported time models
                    // available; the model chooses which one it intended.
                    issues.append(["path": prefix,
                        "reason": "两种刻度不能混填。按原文位置：保留sourceSpan、precision=narrative，narrativeDomain省略或为source-order，不填start/end/calendar/narrativeStart/narrativeEnd。独立叙事刻度：去掉sourceSpan，保留有据的独立narrativeDomain与序号；序号不是日期或页码。",
                        "conflictingFields": ["precision", "narrativeDomain", "start", "end", "calendar", "narrativeStart", "narrativeEnd"].filter { key in
                            if key == "precision" { return extent[key] as? String != "narrative" }
                            if key == "narrativeDomain" { return extent[key] != nil && extent[key] as? String != "source-order" }
                            return extent[key] != nil
                        }])
                    continue
                }
                let endID = span["endAnchorID"] as? String ?? startID
                let declared = Set(rows[index]["sourceAnchorIDs"] as? [String] ?? [])
                guard declared.contains(startID), declared.contains(endID), let start = anchors[startID], let end = anchors[endID] else {
                    // A malformed quotation must not look like a missing time
                    // endpoint. Return the existing evidence repair shape;
                    // never normalize or silently replace the proposed quote.
                    if declared.contains(startID), declared.contains(endID) {
                        let evidenceIssues = suppliedAnchorQuoteIssues(knowledge: knowledge, path: path,
                            ids: Set([startID, endID]).subtracting(anchors.keys))
                        if !evidenceIssues.isEmpty { throw ReadingProposalEvidenceError(issues: evidenceIssues) }
                    }
                    fail("两端都须在本条sourceAnchorIDs中，且其逐字原文已实际提供；不能借用未读取、范围外或未知锚点。"); continue
                }
                guard end.order >= start.order else { fail("结束锚点在开始锚点之前，请核对原文先后。"); continue }
                extent.removeValue(forKey: "sourceSpan")
                extent["narrativeDomain"] = "source-order"; extent["narrativeStart"] = start.order
                if span["endAnchorID"] != nil { extent["narrativeEnd"] = end.order }
                rows[index][field] = extent
            }
            knowledge[collection] = rows
        }
        if !issues.isEmpty { throw ReadingProposalTemporalError(issues: Array(issues.prefix(32)), totalIssueCount: issues.count) }
        if grouped { batch["knowledge"] = knowledge } else { batch = knowledge }
        if wrapped { root["batch"] = batch } else { root = batch }
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    private func suppliedAnchorQuoteIssues(knowledge: [String: Any], path: String, ids: Set<String>) -> [[String: String]] {
        let rows = knowledge["anchors"] as? [[String: Any]] ?? []
        let counts = Dictionary(rows.compactMap { ($0["clientID"] as? String).map { ($0, 1) } }, uniquingKeysWith: +)
        let existing = Set(((project?.readingExperience?.anchors ?? []) + (project?.temporalKnowledge?.anchors ?? [])).map(\.id))
        var issues = [[String: String]]()
        for (index, row) in rows.enumerated() {
            guard let id = row["clientID"] as? String, ids.contains(id), counts[id] == 1, !existing.contains(id),
                  let unitID = row["unitID"] as? String, snapshot.unitIDs.contains(unitID),
                  let quote = row["quote"] as? String, !quote.isEmpty,
                  sourceExcerpts.contains(where: { $0.0 == unitID }),
                  !sourceExcerpts.contains(where: { $0.0 == unitID && SourceTextLiteral.contains(quote, in: $0.1) }) else { continue }
            var issue = ["path": path + ".anchors[\(index)]", "unitID": unitID,
                "reason": "这个单元已提供，但锚点引文不逐字匹配（包括原始换行）；请核对quote。可保留clientID，用有效sourceRef替代unitID/quote，由软件定位已提供片段。"]
            if let ref = sourceReferences.keys.sorted().first(where: { key in
                guard let value = sourceReferences[key], value.unitID == unitID else { return false }
                return sourceExcerpts.contains { $0.0 == unitID && SourceTextLiteral.contains(value.quote, in: $0.1) }
            }) { issue["suppliedUnitSourceRef"] = ref }
            issues.append(issue)
            if issues.count == 4 { break }
        }
        return issues
    }

    private struct SuppliedTemporalAnchor {
        let anchor: SourceAnchor
        let order: Int
        var unitID: String { anchor.unitID }
        var quote: String { anchor.quote }
    }

    private func suppliedTemporalAnchors(knowledge: [String: Any]) -> [String: SuppliedTemporalAnchor] {
        guard let project else { return [:] }
        let units = Dictionary(project.units.filter { snapshot.unitIDs.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: SuppliedTemporalAnchor] = [:]
        var creators: [String: (String, String, String) throws -> SourceAnchor] = [:]
        func insert(id: String, unitID: String, quote: String, prefix: String, suffix: String) {
            guard let unit = units[unitID], !quote.isEmpty,
                  SourceTextLiteral.contains(quote, in: unit.text),
                  sourceExcerpts.contains(where: { $0.0 == unitID && SourceTextLiteral.contains(quote, in: $0.1) }) else { return }
            if creators[unitID] == nil {
                creators[unitID] = try? ReadingExperienceRuntime.anchorCreator(sourceHash: snapshot.sourceHash, unitID: unitID, in: project)
            }
            let anchor = (try? creators[unitID]?(quote, prefix, suffix))
                ?? SourceAnchor(id: id, sourceHash: snapshot.sourceHash, unitID: unitID, quote: quote)
            result[id] = .init(anchor: anchor, order: unit.order)
        }
        for anchor in (project.readingExperience?.anchors ?? []) + (project.temporalKnowledge?.anchors ?? []) {
            insert(id: anchor.id, unitID: anchor.unitID, quote: anchor.quote, prefix: anchor.prefix, suffix: anchor.suffix)
        }
        // A proposed alias cannot shadow an existing anchor, even in feedback.
        let existing = Set(((project.readingExperience?.anchors ?? []) + (project.temporalKnowledge?.anchors ?? [])).map(\.id))
        let rows = knowledge["anchors"] as? [[String: Any]] ?? []
        let counts = Dictionary(rows.compactMap { ($0["clientID"] as? String).map { ($0, 1) } }, uniquingKeysWith: +)
        for row in rows {
            if let id = row["clientID"] as? String, !existing.contains(id), counts[id] == 1,
               let unitID = row["unitID"] as? String, let quote = row["quote"] as? String {
                insert(id: id, unitID: unitID, quote: quote, prefix: row["prefix"] as? String ?? "", suffix: row["suffix"] as? String ?? "")
            }
        }
        return result
    }

    private func proposalEventTitles(_ knowledge: [String: Any]) -> [String: String] {
        var titles = Dictionary((project?.events ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for row in knowledge["events"] as? [[String: Any]] ?? [] {
            if let id = row["id"] as? String, let name = row["name"] as? String, titles[id] == nil { titles[id] = name }
        }
        return titles
    }

    /// Preserve a page supplied for the event, and use an independent short
    /// anchor for the date. The original form stays in the repair draft.
    func localizeRecordedDayAnchors(in data: Data) throws -> (data: Data, count: Int) {
        guard let project, var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (data, 0) }
        let wrapped = root["batch"] is [String: Any]
        var batch = root["batch"] as? [String: Any] ?? root
        let grouped = batch["knowledge"] is [String: Any]
        var knowledge = batch["knowledge"] as? [String: Any] ?? batch
        guard var rows = knowledge["eventMetadata"] as? [[String: Any]], rows.contains(where: { $0["recordedDay"] != nil }),
              knowledge["anchors"] == nil || knowledge["anchors"] is [[String: Any]] else { return (data, 0) }
        let titles = proposalEventTitles(knowledge)
        let anchors = suppliedTemporalAnchors(knowledge: knowledge)
        var proposed = knowledge["anchors"] as? [[String: Any]] ?? []
        let reservedIDs = Set(proposed.compactMap { $0["clientID"] as? String })
            .union(((project.readingExperience?.anchors ?? []) + (project.temporalKnowledge?.anchors ?? [])).map(\.id))
        var eventEvidence = Dictionary(project.events.map { ($0.id, $0.evidence) }, uniquingKeysWith: { first, _ in first })
        for row in knowledge["events"] as? [[String: Any]] ?? [] {
            guard let id = row["id"] as? String, let evidence = row["evidence"] as? [[String: String]] else { continue }
            eventEvidence[id, default: []] += evidence.compactMap { entry in
                guard let unit = entry["unitID"], let quote = entry["quote"] else { return nil }
                return Evidence(unitID: unit, quote: quote)
            }
        }
        func supplied(_ evidence: Evidence) -> Bool {
            snapshot.admits(evidence) && sourceExcerpts.contains {
                $0.0 == evidence.unitID && SourceTextLiteral.contains(evidence.quote, in: $0.1)
            }
        }
        func issuedReference(_ id: String) -> Evidence? {
            guard !reservedIDs.contains(id), let evidence = sourceReferences[id], supplied(evidence) else { return nil }
            return evidence
        }
        var takenIDs = reservedIDs.union(sourceReferences.keys)
        var localized: [Evidence: String] = [:]
        func materialize(_ evidence: Evidence) -> String? {
            if let prior = localized[evidence] { return prior }
            guard supplied(evidence), let anchor = try? ReadingExperienceRuntime.createAnchor(sourceHash: snapshot.sourceHash,
                unitID: evidence.unitID, quote: evidence.quote, in: project) else { return nil }
            // The repository recognizes retried writes by their normalized
            // payload, so the same source must produce the same client ID.
            let base = "recorded-day-proof-" + anchor.id
            var key = base, suffix = 0
            while !takenIDs.insert(key).inserted {
                suffix += 1
                key = "\(base)-\(suffix)"
            }
            proposed.append(["clientID": key, "unitID": evidence.unitID, "quote": evidence.quote])
            localized[evidence] = key
            return key
        }
        var count = 0
        for index in rows.indices {
            try Task.checkCancellation()
            guard var day = rows[index]["recordedDay"] as? [String: Any],
                  let id = rows[index]["eventID"] as? String, let title = titles[id],
                  let ref = day["sourceAnchorID"] as? String,
                  let source = anchors[ref].map({ Evidence(unitID: $0.unitID, quote: $0.quote) }) ?? issuedReference(ref),
                  let label = day["text"] as? String, let role = (day["role"] as? String).flatMap(RecordedEventDay.Role.init(rawValue:)),
                  let proof = ReadingCalendarWriteReview.recordedDayProof(label, role: role, title: title, quote: source.quote) else { continue }
            let dateEvidence = Evidence(unitID: source.unitID, quote: proof.quote)
            let keepsAnchor = anchors[ref] != nil && dateEvidence.quote.utf8.elementsEqual(source.quote.utf8)
            guard let dateAnchorID = keepsAnchor ? ref : materialize(dateEvidence) else { continue }
            var relatedChanged = false
            if let related = rows[index]["sourceAnchorIDs"] as? [String],
               ["extent", "inferredDate", "area"].allSatisfy({ rows[index][$0] == nil }) {
                // An issued page number can point to this date's exact proof or
                // a unique, already supplied excerpt of this same event.
                let resolved = related.map { other -> String in
                    guard let issued = issuedReference(other) else { return other }
                    if issued.unitID == dateEvidence.unitID, SourceTextLiteral.contains(dateEvidence.quote, in: issued.quote) {
                        return dateAnchorID
                    }
                    let candidates = Set((eventEvidence[id] ?? []).filter {
                        $0.unitID == issued.unitID && SourceTextLiteral.contains($0.quote, in: issued.quote)
                    })
                    guard candidates.count == 1, let evidence = candidates.first else { return other }
                    return materialize(evidence) ?? other
                }
                if resolved != related {
                    rows[index]["sourceAnchorIDs"] = resolved
                    relatedChanged = true
                }
            }
            guard proof.text != label || dateAnchorID != ref || relatedChanged else { continue }
            day["sourceAnchorID"] = dateAnchorID
            day["text"] = proof.text
            rows[index]["recordedDay"] = day
            count += 1
        }
        guard count > 0 else { return (data, 0) }
        knowledge["eventMetadata"] = rows
        if !proposed.isEmpty { knowledge["anchors"] = proposed }
        if grouped { batch["knowledge"] = knowledge } else { batch = knowledge }
        if wrapped { root["batch"] = batch } else { root = batch }
        let resolved = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        return resolved.count <= 262_144 ? (resolved, count) : (data, 0)
    }

    func temporalFormIssues(in data: Data) throws -> [[String: Any]] {
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let batch = raw["batch"] as? [String: Any] ?? raw
        let knowledge = batch["knowledge"] as? [String: Any] ?? batch
        let path = (raw["batch"] != nil ? "$.batch" : "$") + (batch["knowledge"] != nil ? ".knowledge" : "")
        let anchors = suppliedTemporalAnchors(knowledge: knowledge)
        var issues: [[String: Any]] = []
        let metadataRows = knowledge["eventMetadata"] as? [[String: Any]] ?? []
        if metadataRows.contains(where: { $0["recordedDay"] != nil }) {
            let titles = proposalEventTitles(knowledge)
            for (index, record) in metadataRows.enumerated() where issues.count < 16 {
                guard let day = record["recordedDay"] as? [String: Any], let id = record["eventID"] as? String,
                      let ref = day["sourceAnchorID"] as? String, let label = day["text"] as? String,
                      let role = (day["role"] as? String).flatMap(RecordedEventDay.Role.init(rawValue:)) else { continue }
                let prefix = path + ".eventMetadata[\(index)].recordedDay"
                guard let anchor = anchors[ref] else {
                    issues.append(["path": prefix + ".sourceAnchorID", "reason": "填写本轮已提供的逐字短句锚点，须含原文明示的月和日。"])
                    continue
                }
                let literal = ReadingTemporalSourceText.canonical(label, anchors: [anchor.anchor])
                if !ReadingCalendarWriteReview.acceptsRecordedDay(literal, role: role, title: titles[id] ?? "", quote: anchor.quote) {
                    issues.append(["path": prefix + ".text", "reason": "用该出处中完整、逐字的月日。须与当前事件对应，约期用agreement，推算日期使用独立的inferredDate。",
                        "providedAnchors": [["anchorID": ref, "unitID": anchor.unitID, "textPreview": String(anchor.quote.prefix(180))]]])
                }
            }
        }
        let dateFields = [("presences", "extent", false), ("participations", "extent", false),
                          ("eventMetadata", "extent", false), ("eventMetadata", "extent", true), ("relationMetadata", "validity", false)]
        for (collection, field, inference) in dateFields {
            for (index, record) in (knowledge[collection] as? [[String: Any]] ?? []).enumerated() {
                let row = inference ? record["inferredDate"] as? [String: Any] ?? [:] : record
                guard let rawExtent = row[field] as? [String: Any] else { continue }
                // The transport span is checked and resolved separately. A
                // pending span must not be misreported as a missing manual
                // narrativeStart, especially while source refs need repair.
                if !inference, rawExtent["sourceSpan"] != nil { continue }
                let prefix = path + ".\(collection)[\(index)]." + (inference ? "inferredDate." : "") + field
                let extentData = try JSONSerialization.data(withJSONObject: rawExtent)
                var extent: TemporalExtent
                do { extent = try JSONDecoder().decode(TemporalExtent.self, from: extentData) }
                catch let error as DecodingError where inference {
                    let position = prefix.dropFirst(2).replacingOccurrences(of: "[", with: ".").replacingOccurrences(of: "]", with: "")
                    let fields = position.split(separator: ".").map(String.init)
                    if issues.count < 16 { issues += ReadingToolArguments.decoding(error, original: raw, prefix: fields).issues }
                    continue
                }
                catch {
                    if issues.count < 16 {
                        issues.append(["path": prefix, "reason": "时间字段的类型、必填值或枚举不符；请核对本条extent结构。", "value": rawExtent])
                    }
                    continue
                }
                let ids = row["sourceAnchorIDs"] as? [String] ?? []
                let sources = ids.compactMap { anchors[$0] }
                var reasons: [(String, String)] = []
                var quoteEdits = [[String: Any]]()
                // Use the same newline-only matching as the controlled builder.
                // Punctuation, spelling, dates and unseen text are not repaired.
                extent.sourceText = ReadingTemporalSourceText.canonical(extent.sourceText, anchors: sources.map(\.anchor))
                if extent.hasCalendarDate && extent.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    reasons.append((".sourceText", "具体日期须保留一条锚点里的逐字时语，可用有据的短句。"))
                } else if !extent.sourceText.isEmpty, !sources.contains(where: { SourceTextLiteral.contains(extent.sourceText, in: $0.quote) }) {
                    if extent.hasCalendarDate {
                        quoteEdits = unwrappedDateQuoteEdits(extent.sourceText, ids: ids, knowledge: knowledge, root: path, extent: prefix)
                        let reason = quoteEdits.isEmpty
                            ? "时间短语不在本条引用的逐字原文中。具体日期须保留锚点中的逐字时语，修正引文及sourceText两处。"
                            : "这处原句有PDF换行。两条建议使用同一段实际原文，可一起修正锚点和时间短语。"
                        reasons.append((".sourceText", reason))
                    } else {
                        reasons.append((".sourceText", "时间短语不在本条引用的逐字原文中。若只表示原文先后，可用sourceSpan并将sourceText留空。"))
                    }
                }
                do {
                    if inference { try TemporalKnowledgeRuntime.validateInferredDate(extent) }
                    else { try TemporalKnowledgeRuntime.validateExtent(extent) }
                }
                catch {
                    let precise = Self.datePrecisionIssues(extent)
                    reasons += precise.isEmpty ? [("", error.localizedDescription)] : precise
                }
                if extent.narrativeDomain == "source-order" {
                    let orders = Set(sources.map(\.order))
                    // Missing position is already reported by validateExtent.
                    // Do not spend the bounded issue list twice on each row.
                    if extent.narrativeStart.map({ !orders.contains($0) }) == true || !(extent.narrativeEnd.map(orders.contains) ?? true) {
                        reasons.append((".narrativeStart", "序号不属于本条引用的原文。可用sourceSpan交给软件按真实order定位，无需手算页码或章回。"))
                    }
                }
                for (suffix, reason) in reasons where issues.count < 16 {
                    var issue: [String: Any] = ["path": prefix + suffix, "reason": reason]
                    if suffix == ".sourceText", !quoteEdits.isEmpty { issue["suggestedEdits"] = quoteEdits }
                    issue["providedAnchors"] = ids.prefix(4).compactMap { id -> [String: Any]? in
                        guard let anchor = anchors[id] else { return nil }
                        return ["anchorID": id, "unitID": anchor.unitID, "order": anchor.order, "textPreview": String(anchor.quote.prefix(160))]
                    }
                    issues.append(issue)
                }
            }
        }
        return issues
    }

    private func unwrappedDateQuoteEdits(_ requested: String, ids: [String], knowledge: [String: Any],
                                        root: String, extent: String) -> [[String: Any]] {
        guard requested.utf8.count <= 600, let project else { return [] }
        let anchors = knowledge["anchors"] as? [[String: Any]] ?? []
        var matches: [(index: Int, quote: String)] = []
        for (index, anchor) in anchors.enumerated() {
            guard anchor["sourceRef"] == nil, let id = anchor["clientID"] as? String, ids.contains(id),
                  let unit = anchor["unitID"] as? String, anchor["quote"] as? String == requested else { continue }
            let supplied = sourceExcerpts.filter { $0.0 == unit }.map {
                SourceAnchor(id: "", sourceHash: snapshot.sourceHash, unitID: unit, quote: $0.1)
            }
            let literal = ReadingTemporalSourceText.canonical(requested, anchors: supplied)
            guard literal != requested, snapshot.admits(Evidence(unitID: unit, quote: literal)),
                  (try? ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash, unitID: unit, quote: literal, in: project)) != nil else { continue }
            matches.append((index, literal))
        }
        guard matches.count == 1, let match = matches.first else { return [] }
        func pointer(_ path: String) -> String {
            "/" + path.dropFirst(2).replacingOccurrences(of: "[", with: ".").replacingOccurrences(of: "]", with: "")
                .replacingOccurrences(of: ".", with: "/")
        }
        return [
            ["operation": "set", "path": pointer(root + ".anchors[\(match.index)].quote"), "value": match.quote],
            ["operation": "set", "path": pointer(extent + ".sourceText"), "value": match.quote]
        ]
    }

    private static func datePrecisionIssues(_ extent: TemporalExtent) -> [(String, String)] {
        guard [.year, .month, .day].contains(extent.precision) else { return [] }
        let bounds = [("start", extent.start, false), ("end", extent.end, extent.isCrossEraRange)]
        return bounds.flatMap { name, value, independent -> [(String, String)] in
            guard let date = value else { return [] }
            let precision: TemporalPrecision = independent ? (date.day != nil ? .day : (date.month != nil ? .month : .year)) : extent.precision
            var issues = [(String, String)]()
            if precision == .year, date.month != nil || date.day != nil {
                if date.month != nil { issues.append((".\(name).month", "年份精度不填月份。原文确有月份时可提高precision并保留有据的月份。")) }
                if date.day != nil { issues.append((".\(name).day", "年份精度不填日期。")) }
            } else if precision != .year {
                if date.month == nil { issues.append((".\(name).month", "该精度需要有据的月份。缺少原文月份时，保留已知精度。")) }
                if (precision == .day) != (date.day != nil) {
                    issues.append((".\(name).day", precision == .day ? "日精度需要有据的日期。" : "月份精度不填具体日。"))
                }
            }
            return issues
        }
    }
}
