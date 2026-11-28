import Foundation

extension ReadingQuerySession {
    /// Wire presentation only. Canonical knowledge and its hashes remain intact.
    /// A reference replaces only an entire, byte-identical quotation whose
    /// host-issued reference and original text are already in this session.
    func modelReadToolResult(_ result: String, tool: String) throws -> String {
        guard ["object_get", "relations_list"].contains(tool), !sourceReferences.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] else { return result }
        struct Key: Hashable { var unit: String; var bytes: Data }
        var references: [Key: String] = [:]
        for (ref, source) in sourceReferences.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            guard snapshot.unitIDs.contains(source.unitID), sourceExcerpts.contains(where: {
                $0.0 == source.unitID && SourceTextLiteral.contains(source.quote, in: $0.1)
            }) else { continue }
            let key = Key(unit: source.unitID, bytes: Data(source.quote.utf8))
            if references[key] == nil || ref == source.unitID { references[key] = ref }
        }
        var changed = false
        func compact(_ value: Any, depth: Int = 0, evidence: Bool = false) throws -> Any {
            try Task.checkCancellation()
            guard depth < 32 else { return value }
            if let row = value as? [String: Any] {
                if evidence, Set(row.keys).isSubset(of: ["unitID", "quote", "citation", "answerQuote", "locator"]),
                   let unit = row["unitID"] as? String, let quote = row["quote"] as? String,
                   let ref = references[Key(unit: unit, bytes: Data(quote.utf8))] {
                    changed = true
                    var entry = ["sourceRef": ref]
                    entry["citation"] = row["citation"] as? String
                    entry["answerQuote"] = row["answerQuote"] as? String
                    entry["locator"] = row["locator"] as? String
                    return entry
                }
                var output: [String: Any] = [:]
                for (key, child) in row { output[key] = try compact(child, depth: depth + 1, evidence: key == "evidence") }
                return output
            }
            if let rows = value as? [Any] {
                return try rows.map { try compact($0, depth: depth + 1, evidence: evidence) }
            }
            return value
        }
        let compacted = try compact(root)
        guard changed else { return result }
        let output = try json(compacted)
        return output.utf8.count < result.utf8.count ? output : result
    }

    func isSavedBackgroundWorkbench(_ row: [String: Any]) -> Bool {
        row["ok"] as? Bool == true && row["status"] as? String == "success"
            && row["saved"] as? Bool == true && row["presentationDeferred"] as? Bool == true
            && row["opened"] as? Bool == false && (row["viewID"] as? String)?.isEmpty == false
    }

    var hasSavedBackgroundWorkbench: Bool {
        savedBackgroundReplyRevision != nil
    }

    var savedBackgroundReplyRevision: (viewID: String, index: Int, layoutRevision: String?, title: String?)? {
        var lastAppliedChange: Int?
        for index in hostReceipts.indices.reversed() {
            let raw = hostReceipts[index]
            guard let row = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { continue }
            if row["tool"] as? String == "component_show", isSavedBackgroundWorkbench(row), let viewID = row["viewID"] as? String {
                return (viewID, lastAppliedChange ?? index, row["layoutRevision"] as? String, row["componentTitle"] as? String)
            }
            if lastAppliedChange == nil, row["applied"] as? Bool == true, row["replayed"] as? Bool != true {
                lastAppliedChange = index
            }
        }
        return nil
    }

    func savedBackgroundStatusMessage() throws -> [String: Any]? {
        guard hostTools?.savesWorkbenchInBackground == true, let saved = savedBackgroundReplyRevision else { return nil }
        var status: [String: Any] = ["viewID": saved.viewID, "saved": true, "opened": false, "presentationDeferred": true]
        status["componentTitle"] = saved.title.map { String($0.prefix(300)) }
        status["layoutRevision"] = saved.layoutRevision
        let usageKey = ReadingWorkbenchReply.panelUsageKey
        status[usageKey] = closingHostReceiptSummaries().compactMap {
            ($0["lastSavedWorkbench"] as? [String: Any])?[usageKey]
        }.last
        return ["role": "system", "content": """
            软件确认的操作状态（只用于答复中的工作台状态）：\(try json(status))
            \(ReadingWorkbenchReply.closeoutInstructions)
            """]
    }

    func savedBackgroundReplySummary() throws -> String? {
        let receipts = closingHostReceiptSummaries()
        guard let definition = receipts.compactMap({ $0["lastSavedWorkbench"] }).last else { return nil }
        let savedDates = receipts.compactMap { $0["savedTimeSources"] }.last
        var summary: [String: Any] = ["lastSavedWorkbench": definition, "savedTimeSources": savedDates ?? []]
        if let workbench = definition as? [String: Any], let viewID = workbench["viewID"] as? String,
           let revision = workbench["layoutRevision"] as? String, let places = receipts.compactMap({ $0["workbenchPlaceUpdate"] as? [String: Any] }).last(where: {
               $0["viewID"] as? String == viewID && $0["layoutRevision"] as? String == revision
           }) { summary["workbenchPlaceUpdate"] = places }
        var result = try json(summary)
        if result.utf8.count > 8_000 {
            summary.removeValue(forKey: "savedTimeSources")
            result = try json(summary)
        }
        if result.utf8.count > 8_000, summary["workbenchPlaceUpdate"] != nil, var view = definition as? [String: Any] {
            view.removeValue(forKey: "partDetails")
            summary["lastSavedWorkbench"] = view
            result = try json(summary)
        }
        return result.utf8.count <= 8_000 ? result : nil
    }

    /// Short, exact passages for the last answered workbench question. The
    /// current query still admits each quote, including exact slice boundaries.
    func componentReceiptWithReusedSources(_ receipt: String, maximumBytes: Int) throws -> String {
        guard var row = try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
              row["ok"] as? Bool == true, row["opened"] as? Bool == true, row["created"] as? Bool == false,
              row["definitionUpdated"] as? Bool == true || row["layoutAdjusted"] as? Bool == true,
              let start = workbenchAtStart, row["viewID"] as? String == start.id,
              let previous = history.last(where: { $0.role == "assistant" }),
              let navigation = previous.eventNavigation, navigation.rendererID == start.id,
              navigation.source.bookID == snapshot.bookID, navigation.source.sourceHash == snapshot.sourceHash,
              let project, project.id == snapshot.bookID, project.sourceHash == snapshot.sourceHash else { return receipt }
        let linked = Set(navigation.eventIDs.prefix(16))
        let current = project.events.lazy.filter { linked.contains($0.id) }.flatMap(\.evidence)
        let candidates = Array(current.prefix(24)) + Array(previous.evidence.prefix(12))
        var accepted: [[String: String]] = [], used = Set<Evidence>(), result = receipt
        for candidate in candidates {
            try Task.checkCancellation()
            guard let passage = workbenchCardPassage(candidate, limit: 160), used.insert(passage.evidence).inserted,
                  !sourceExcerpts.contains(where: { $0.0 == passage.evidence.unitID && SourceTextLiteral.contains(passage.evidence.quote, in: $0.1) }) else { continue }
            let proof = passage.evidence
            var example = ["unitID": proof.unitID, "quote": proof.quote, "locator": passage.locator, "citation": "[unit:\(proof.unitID)]"]
            example["answerQuote"] = try answerQuoteMarker(for: proof)
            let next = accepted + [example]
            row["reusedSourcePassages"] = next
            let encoded = try json(row)
            guard encoded.utf8.count <= min(16_000, maximumBytes, receipt.utf8.count + 2_000) else { continue }
            result = encoded; accepted = next
            if accepted.count == 6 { break }
        }
        return result
    }

    /// Pair the displayed dates with short, locally verified source excerpts.
    /// A date or page ID on its own grants no citation.
    func modelBackgroundWorkbenchReceipt(_ receipt: String, maximumBytes: Int) throws -> String {
        guard var value = try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
              isSavedBackgroundWorkbench(value), let manifest = value["boundContent"] as? [String: Any],
              let parts = manifest["parts"] as? [[String: Any]] else { return receipt }
        let datedEvents = parts.flatMap { $0["datedEventExamples"] as? [[String: Any]] ?? [] }
        let ids = datedEvents.compactMap { $0["eventID"] as? String }
        let saved = try savedWorkbenchDateQuotes(eventIDs: ids)
        if !saved.isEmpty {
            return try addingSavedDateQuotes(saved, to: value, maximumBytes: maximumBytes) ?? receipt
        }
        // Older records may carry exact sourceText and available input
        // fragments even though their canonical time anchors cannot resolve.
        let fragments = Dictionary(grouping: sourceExcerpts, by: { $0.0 }).mapValues { $0.map { $0.1 } }
        let dates = Dictionary((project?.temporalKnowledge?.eventMetadata ?? []).map { ($0.eventID, $0) },
            uniquingKeysWith: { first, _ in first })
        var seen = Set<String>(), examples = [[String: String]]()
        for row in datedEvents {
            try Task.checkCancellation()
            guard let event = row["eventID"] as? String, let ids = row["sourceUnitIDs"] as? [String],
                  let phrase = dates[event]?.calendarOrRecordedExtent?.sourceText, !phrase.isEmpty,
                  phrase.count <= 160, seen.insert(event).inserted else { continue }
            for id in ids {
                guard let alreadyRead = fragments[id], let source = snapshot.sourceSlice(id: id),
                      let quote = ReadingReviewQuote.resolve(phrase, fragments: alreadyRead), quote.count <= 180 else { continue }
                var example = ["eventID": event, "unitID": id, "literal": quote, "citation": "[unit:\(id)]", "locator": source.locator]
                example["answerQuote"] = try answerQuoteMarker(for: Evidence(unitID: id, quote: quote))
                examples.append(example)
                break
            }
            if examples.count == 4 { break }
        }
        guard !examples.isEmpty else { return receipt }
        value["previouslyReadDateQuotes"] = examples
        let enriched = try json(value)
        return enriched.utf8.count <= min(16_000, maximumBytes) ? enriched : receipt
    }

    private func savedWorkbenchDateQuotes(eventIDs: [String]) throws -> [[String: String]] {
        guard !eventIDs.isEmpty, let project, let state = project.temporalKnowledge,
              let admitsAnchor = try? snapshot.anchorAdmitter(in: project) else { return [] }
        let dates = Dictionary(state.eventMetadata.map { ($0.eventID, $0) }, uniquingKeysWith: { first, _ in first })
        let events = Dictionary(project.events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let anchors = Dictionary((state.anchors + (project.readingExperience?.anchors ?? [])).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        var result = [[String: String]](), seenEvents = Set<String>()
        for id in eventIDs where seenEvents.insert(id).inserted {
            try Task.checkCancellation()
            guard let metadata = dates[id], let extent = metadata.calendarOrRecordedExtent else { continue }
            let anchorIDs = metadata.dateSourceAnchorIDs
            let candidates = anchorIDs.compactMap { anchors[$0] }
            guard !candidates.isEmpty, candidates.count == anchorIDs.count, candidates.allSatisfy(admitsAnchor) else { continue }
            let ordered = candidates.filter { SourceTextLiteral.contains(extent.sourceText, in: $0.quote) }
                + candidates.filter { !SourceTextLiteral.contains(extent.sourceText, in: $0.quote) }
            var used = Set<Evidence>()
            for anchor in ordered {
                guard let source = snapshot.sourceSlice(id: anchor.unitID) else { continue }
                let quote: String
                if let complete = ReadingEvidenceExcerpt.date(.quotation(.init(unitID: anchor.unitID, quote: anchor.quote)),
                    near: extent.sourceText, in: source.text) { quote = complete.quote }
                else if anchor.quote.count <= 180 { quote = anchor.quote }
                else {
                    let phrases = [extent.sourceText] + [extent.calendar, extent.endCalendar].compactMap { $0 }
                        + (events[id]?.evidence.filter { $0.unitID == anchor.unitID }.map(\.quote) ?? [])
                    guard let hint = phrases.lazy.compactMap({ ReadingReviewQuote.resolve($0, fragments: [anchor.quote]) }).first,
                          hint.count <= 120,
                          let match = anchor.quote.range(of: hint, options: .literal) else { continue }
                    let lower = anchor.quote.index(match.lowerBound, offsetBy: -24, limitedBy: anchor.quote.startIndex) ?? anchor.quote.startIndex
                    let upper = anchor.quote.index(match.upperBound, offsetBy: 30, limitedBy: anchor.quote.endIndex) ?? anchor.quote.endIndex
                    quote = String(anchor.quote[lower..<upper])
                }
                let proof = Evidence(unitID: source.unitID, quote: quote)
                guard snapshot.admits(proof), used.insert(proof).inserted else { continue }
                var row = ["eventID": id, "unitID": source.unitID, "quote": quote,
                    "citation": "[unit:\(source.unitID)]", "locator": source.locator]
                row["answerQuote"] = try answerQuoteMarker(for: proof)
                result.append(row)
                if result.count == 8 { return result }
                if used.count == (extent.isCrossEraRange ? 3 : extent.hasCalendarDate ? 2 : 1) { break }
            }
        }
        return result
    }

    private func addingSavedDateQuotes(_ quotes: [[String: String]], to value: [String: Any], maximumBytes: Int) throws -> String? {
        var receipt = value
        for count in stride(from: quotes.count, through: 1, by: -1) {
            receipt["savedDateQuotes"] = Array(quotes.prefix(count))
            let encoded = try json(receipt)
            if encoded.utf8.count <= min(16_000, maximumBytes) { return encoded }
        }
        return nil
    }

    mutating func recordWorkbenchDateQuotes(_ result: String) throws {
        guard let value = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] else { return }
        let rows = (value["savedDateQuotes"] as? [[String: String]] ?? [])
            + (value["previouslyReadDateQuotes"] as? [[String: String]] ?? [])
        for row in rows {
            guard let id = row["unitID"], let quote = row["quote"] ?? row["literal"],
                  row["citation"] == "[unit:\(id)]", snapshot.admits(Evidence(unitID: id, quote: quote)) else { continue }
            let proof = Evidence(unitID: id, quote: quote)
            recordSourceExcerpt(id, text: quote)
            if let marker = row["answerQuote"], marker == (try answerQuoteMarker(for: proof)) {
                try retainAnswerQuote(proof)
            }
            if !workbenchDateExcerpts.contains(proof) { workbenchDateExcerpts.append(proof) }
        }
        if workbenchDateExcerpts.count > 16 { workbenchDateExcerpts.removeFirst(workbenchDateExcerpts.count - 16) }
    }

    /// Tool origin is recorded by the host, never inferred from model prose.
    mutating func recordHostReceipt(_ result: String, tool: String) throws {
        guard var row = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] else { return }
        row["tool"] = tool
        hostReceipts.append(try json(row))
    }

    /// A later decision supersedes the pending state of that exact proposal.
    /// Discovery success is not a saved analysis or an opened component.
    func closingHostReceiptSummaries() -> [[String: Any]] {
        let originals = hostReceipts.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let lastOpened = originals.last { ["component_show", "view_select"].contains($0["tool"] as? String ?? "") && $0["opened"] as? Bool == true
            && $0["ok"] as? Bool != false && ($0["viewID"] as? String)?.isEmpty == false }
        let lastLayoutSave = originals.last(where: ReadingTaskCompletionReview.isSavedLayout)
        let acknowledgedBackground = hostTools?.savesWorkbenchInBackground == true
            ? originals.last { $0["tool"] as? String == "component_show" && isSavedBackgroundWorkbench($0) } : nil
        var lastBackground = acknowledgedBackground
        if let acknowledgedBackground, acknowledgedBackground["confirmationOnly"] as? Bool == true,
           let view = acknowledgedBackground["viewID"] as? String, let revision = acknowledgedBackground["layoutRevision"] as? String {
            lastBackground = originals.last {
                $0["tool"] as? String == "component_show" && isSavedBackgroundWorkbench($0)
                    && $0["viewID"] as? String == view && $0["layoutRevision"] as? String == revision && $0["compositionParts"] != nil
            } ?? acknowledgedBackground
        }
        var retainedSavedView = false, retainedBackgroundView = false, retainedLayoutSave = false
        var seenProposals = Set<String>(), receipts: [[String: Any]] = []
        var supersededEventGoals = Set<String>()
        var retainedObservation = false
        for original in originals.reversed() {
            guard original["tool"] as? String != "components_list" else { continue }
            if original["tool"] as? String == "component_show", original["confirmationOnly"] as? Bool == true,
               isSavedBackgroundWorkbench(original), let lastBackground, lastBackground["compositionParts"] != nil,
               original["viewID"] as? String == lastBackground["viewID"] as? String,
               let revision = original["layoutRevision"] as? String, revision == lastBackground["layoutRevision"] as? String {
                continue
            }
            if let id = original["proposalID"] as? String, !seenProposals.insert(id).inserted { continue }
            var summary: [String: Any] = [:]
            for key in ["tool", "status", "message", "summary", "proposalID", "digest", "operationID", "applied", "replayed", "saved", "presentationDeferred", "opened", "viewID", "componentTitle", "rendererID", "complete", "observed", "newlyApplied", "layoutAdjusted", "definitionUpdated", "requestedPanelID", "requestedState"] {
                if let string = original[key] as? String { summary[key] = String(string.prefix(300)) }
                else if let values = original[key] as? [String] { summary[key] = values.prefix(4).map { String($0.prefix(120)) } }
                else if let number = original[key] as? NSNumber { summary[key] = number }
            }
            if let proof = original["panelPresentation"] as? [String: Any] { summary["panelPresentation"] = proof }
            // Saving two anchors is not saving two actions. Keep the actual
            // typed effect counts when the full tool conversation is compacted.
            if let changes = original["actualChanges"] as? [String: Any] {
                var bounded: [String: [String: Int]] = [:]
                for key in changes.keys.sorted() where ControlledChangeCollection(rawValue: key) != nil {
                    guard let row = changes[key] as? [String: Any] else { continue }
                    var counts = [String: Int]()
                    for action in ["created", "updated", "removed"] {
                        if let count = row[action] as? Int, (0...10_000).contains(count) { counts[action] = count }
                    }
                    if !counts.isEmpty { bounded[key] = counts }
                }
                summary["actualChanges"] = bounded
                summary["changeCountsMeaning"] = "仅这些类别有实际保存；temporalAnchors是原文锚点，relationMetadata才是关系/行动的时间记录。锚点成功不代表行动或地图已完成。"
            }
            if original["tool"] as? String == "knowledge_changes_propose", original["applied"] as? Bool == true,
               original["replayed"] as? Bool != true, let operationID = original["operationID"] as? String {
                summary["savedTimeSources"] = closingSavedTimeSources(operationID: operationID)
                summary["workbenchPlaceUpdate"] = original["workbenchPlaceUpdate"]
            }
            if let retired = original["supersededPresentationGoal"] as? [String: String],
               retired["status"] == "superseded_by_new_view", let id = retired["eventID"] {
                supersededEventGoals.insert(id)
                summary["supersededPresentationGoal"] = ["eventID": String(id.prefix(400)), "status": "superseded_by_new_view"]
            }
            if let goal = original["goal"] as? [String: Any] {
                summary["goal"] = goal
                if let id = goal["eventID"] as? String, supersededEventGoals.contains(id) {
                    summary["goalStatus"] = "superseded_by_later_view"
                }
            }
            if let missing = original["missing"] as? [String] { summary["missing"] = missing }
            // Keep the latest actual observation even when the final request
            // drops the tool conversation. Opening alone cannot answer what
            // was displayed. Never replace a newer pending/covered snapshot
            // with an earlier ready one, or copy its large object ID arrays.
            let observation = original["actualView"] as? [String: Any]
                ?? (original["tool"] as? String == "workspace_context_get"
                    && (original["rendererID"] is String || original["status"] as? String == "unsupported") ? original : nil)
            if !retainedObservation, let observation {
                summary["actualView"] = closingWorkspaceObservation(observation)
                retainedObservation = true
            }
            // Recent focus/camera checks can displace the earlier save from
            // the six-receipt window. Keep one small saved-definition record,
            // independently labelled from the latest visible observation.
            if !summary.isEmpty, !retainedSavedView, let lastOpened, let id = lastOpened["viewID"] as? String {
                var saved: [String: Any] = ["basis": "last_successfully_opened_definition", "viewID": id,
                    "note": "这是本次最后成功打开时的保存定义，不是当前可见画面。DuringTask仅说明本任务确实有过该操作；最后一次重开未调整不代表之前未保存。情境卡片无对应选择时隐藏，未选页签也不在当前layout中，不能据此说未创建。"]
                for key in ["componentTitle", "layoutRevision"] {
                    if let value = lastOpened[key] as? String { saved[key] = String(value.prefix(300)) }
                }
                saved["rangeReading"] = lastOpened["rangeReading"]
                saved.merge(ReadingTaskCompletionReview.taskChanges(viewID: id, receipts: originals)) { _, new in new }
                if let manifest = lastOpened["compositionParts"] as? [String: Any],
                   let data = try? JSONSerialization.data(withJSONObject: manifest), data.count <= 4_000 {
                    saved["compositionParts"] = manifest
                } else { saved["definitionOmitted"] = true }
                summary["lastOpenedWorkbench"] = saved
                retainedSavedView = true
            }
            if !retainedLayoutSave, let lastLayoutSave {
                summary["lastSavedLayout"] = lastLayoutSave.filter { ["viewID", "componentTitle", "layoutRevision", "opened", "openStatus",
                    "layoutSaved", "savedCardPositions", "savedCardPositionsPartial", "savedContainerOrders", "savedContainerOrdersPartial"].contains($0.key) }
                retainedLayoutSave = true
            }
            if !summary.isEmpty, !retainedBackgroundView, let lastBackground {
                var saved = lastBackground.filter { ["viewID", "componentTitle", "compositionParts", "layoutRevision", "rangeReading"].contains($0.key) }
                saved["basis"] = "saved_workbench_scope_without_screen_observation"
                saved["note"] = "布局和绑定统计来自上次实际保存的回执。后续资料变更以对应写入回执为准；后台保存不代表查看过当前画面。"
                let usage = ReadingWorkbenchReply.panelUsage(in: saved)
                if !usage.isEmpty { saved[ReadingWorkbenchReply.panelUsageKey] = usage }
                if let content = lastBackground["boundContent"] as? [String: Any], let parts = content["parts"] as? [[String: Any]] {
                    saved["partDetails"] = parts.map { row in
                        row.filter { ["partID", "availableItems", "partial", "routes", "routeExamples", "routeExamplesPartial",
                                      "edgeCount", "connectionExamples", "connectionExamplesPartial",
                                      "progressGroups", "datedEventExamples", "datedEventExamplesPartial"].contains($0.key) }
                    }
                }
                summary["lastSavedWorkbench"] = saved
                retainedBackgroundView = true
            }
            if !summary.isEmpty { receipts.append(summary) }
            if receipts.count == 6 { break }
        }
        return receipts.reversed()
    }

    /// Closing can drop the proposal/tool conversation. Keep a small sample
    /// of the actual committed time fields, rather than making the model infer
    /// a repair from counts or treating omitted rows as still uncorrected.
    /// A later edit/undo or a narrower source scope invalidates that row.
    func closingSavedTimeSources(operationID: String) -> [String: Any]? {
        guard let project, project.id == snapshot.bookID, project.sourceHash == snapshot.sourceHash,
              let receipt = project.controlledChanges?.receipts.last(where: {
                  $0.operationID == operationID && $0.originBookID == snapshot.bookID
              }), receipt.undoneAt == nil,
              let admitsAnchor = try? snapshot.anchorAdmitter(in: project) else { return nil }
        let anchors = Dictionary(((project.temporalKnowledge?.anchors ?? []) + (project.readingExperience?.anchors ?? []))
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let events = Dictionary((project.temporalKnowledge?.eventMetadata ?? []).map { ($0.eventID, $0) }, uniquingKeysWith: { first, _ in first })
        let relations = Dictionary((project.temporalKnowledge?.relationMetadata ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var rows: [[String: Any]] = []
        let decoder = JSONDecoder()
        // Action time fields first: unlike event names they are normally absent
        // from the retained object directory. No story-specific IDs or words.
        let patches = receipt.patches.filter { $0.collection == .relationMetadata }
            + receipt.patches.filter { $0.collection == .eventMetadata }
        let scopedEvents = Dictionary((scopedKnowledgeProject()?.events ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for patch in patches {
            guard let data = patch.after, data.count <= 65_536 else { continue }
            let extent: TemporalExtent, sourceIDs: [String]
            if patch.collection == .relationMetadata {
                guard let saved = try? decoder.decode(RelationTemporalMetadata.self, from: data), saved.id == patch.id,
                      let current = relations[patch.id],
                      let committed = try? ControlledChangeCoding.data(saved), (try? ControlledChangeCoding.data(current)) == committed else { continue }
                extent = saved.validity; sourceIDs = saved.sourceAnchorIDs
            } else {
                guard let saved = try? decoder.decode(EventTemporalMetadata.self, from: data), saved.eventID == patch.id,
                      let current = events[patch.id],
                      let committed = try? ControlledChangeCoding.data(saved), (try? ControlledChangeCoding.data(current)) == committed,
                      let value = saved.readableExtent else { continue }
                extent = value
                sourceIDs = saved.dateSourceAnchorIDs
            }
            let sources = sourceIDs.compactMap { anchors[$0] }
            guard !sources.isEmpty, sources.count == sourceIDs.count,
                  sources.allSatisfy(admitsAnchor) else { continue }
            var row: [String: Any] = ["collection": patch.collection.rawValue, "recordID": patch.id,
                "sourceText": String(extent.sourceText.prefix(160)), "sourceTextPartial": extent.sourceText.count > 160,
                "unitIDs": Set(sources.map(\.unitID)).sorted()]
            let event = patch.collection == .eventMetadata ? scopedEvents[patch.id] : nil
            if let event { row["title"] = String(event.name.prefix(72)) }
            if extent.precision == .monthDay {
                let label = TemporalDatePresentation.calendarLabel(extent)
                row["date"] = label
                row["dateStatus"] = extent.recordedRole == .agreement ? "agreement" : "recorded_month_day"
                row["recordedMonthDay"] = label
                row["datePrecision"] = extent.precision.rawValue
                row["yearUnrecorded"] = true
                row["dateInferred"] = extent.hasInferredDateAssociation
                row["timeSummary"] = TemporalDatePresentation.summary(extent)
                if let reason = TemporalDatePresentation.readerExplanation(extent) {
                    row["inferenceReason"] = String(reason.prefix(200))
                }
            } else if extent.hasCalendarDate {
                row["date"] = String(TemporalDatePresentation.calendarLabel(extent).prefix(96))
                row["calendar"] = extent.calendar
                row["endCalendar"] = extent.endCalendar
                row["dateInferred"] = extent.isInferredDate
                row["datePrecision"] = extent.precision.rawValue
                if extent.isInferredDate, let explanation = TemporalDatePresentation.readerExplanation(extent) {
                    row["inferenceReason"] = String(explanation.prefix(200))
                }
                if let event {
                    let evidence = event.evidence.sorted { $0.quote.utf8.count < $1.quote.utf8.count }
                    let agreement = TemporalDatePresentation.agreementSource(extent, title: event.name, in: evidence) != nil
                    row["dateStatus"] = agreement ? "agreement" : extent.isInferredDate ? "inferred" : extent.assertion == .explicit ? "recorded" : "unconfirmed"
                    if let monthDay = TemporalDatePresentation.recordedMonthDay(extent, in: evidence) {
                        row["recordedMonthDay"] = monthDay.text
                        row["inferredYear"] = monthDay.inferredYear
                    }
                }
            } else if event != nil {
                row["dateStatus"] = extent.precision == .narrative ? "source_order_only" : "unconfirmed"
            }
            rows.append(row)
        }
        let recordedIDs = Set(rows.compactMap { $0["recordID"] as? String })
        let createdEvents = receipt.patches.filter { $0.collection == .events && $0.before == nil }
        for patch in createdEvents where !recordedIDs.contains(patch.id) {
            guard let event = scopedEvents[patch.id], events[patch.id]?.calendarOrRecordedExtent == nil,
                  event.startYear == nil, event.endYear == nil, event.dateText.isEmpty || event.dateText == "时间待考",
                  let after = patch.after, let committed = try? decoder.decode(KnowledgeEvent.self, from: after), event.evidence == committed.evidence else { continue }
            rows.append(["collection": "eventMetadata", "recordID": patch.id, "title": String(event.name.prefix(72)),
                "dateStatus": "source_order_only", "unitIDs": Set(event.evidence.map(\.unitID)).sorted()])
        }
        guard !rows.isEmpty else { return nil }
        let total = rows.count
        func result(_ retained: [[String: Any]]) -> [String: Any] {
            ["basis": "current_saved_records_matching_this_commit", "rows": retained, "recordCount": total,
             "partial": retained.count < total || retained.count < patches.count,
             "note": ReadingSavedDateReply.receiptGuide]
        }
        func fits(_ retained: [[String: Any]]) -> Bool {
            (try? JSONSerialization.data(withJSONObject: result(retained)).count).map { $0 <= 3200 } ?? false
        }
        if fits(rows) { return result(rows) }
        // Keep each saved time, its precision and assertion before spending
        // the receipt on explanations. Full evidence remains on the records.
        let concise = rows.map { row -> [String: Any] in
            var shorter = row
            // The labeled date already carries its calendar. Save room for
            // the individual dates before removing an entire confirmed row.
            if row["date"] != nil { shorter["calendar"] = nil }
            if row["sourceTextPartial"] as? Bool == false { shorter["sourceTextPartial"] = nil }
            for field in ["sourceText", "inferenceReason"] {
                guard let text = row[field] as? String, text.count > 48 else { continue }
                shorter[field] = String(text.prefix(48))
                shorter[field + "Partial"] = true
            }
            return shorter
        }
        var low = 0, high = concise.count
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(Array(concise.prefix(middle))) { low = middle }
            else { high = middle - 1 }
        }
        return low == 0 ? nil : result(Array(concise.prefix(low)))
    }

    func modelSavedTimeReceipt(_ receipt: String, maximumBytes: Int) throws -> String {
        guard var value = try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
              value["status"] as? String == "success", value["applied"] as? Bool == true,
              value["replayed"] as? Bool != true, let operation = value["operationID"] as? String,
              let sources = closingSavedTimeSources(operationID: operation) else { return receipt }
        value["savedTimeSources"] = sources
        let enriched = try json(value)
        guard enriched.utf8.count <= min(16_000, maximumBytes) else { return receipt }
        let ids = (sources["rows"] as? [[String: Any]] ?? []).compactMap { row in
            row["collection"] as? String == ControlledChangeCollection.eventMetadata.rawValue
                ? row["recordID"] as? String : nil
        }
        let quotes = try savedWorkbenchDateQuotes(eventIDs: ids)
        return try addingSavedDateQuotes(quotes, to: value, maximumBytes: maximumBytes) ?? enriched
    }

    func closingWorkspaceObservation(_ value: [String: Any]) -> [String: Any] {
        func fields(_ row: [String: Any], strings: [String], numbers: [String]) -> [String: Any] {
            var result: [String: Any] = [:]
            for key in strings { if let text = row[key] as? String { result[key] = String(text.prefix(300)) } }
            for key in numbers { if let number = row[key] as? NSNumber, number.doubleValue.isFinite { result[key] = number } }
            return result
        }
        var result = fields(value, strings: ["status", "observationStatus", "rendererID", "sourceScope", "timeAxis"],
            numbers: ["partial", "timeFilterApplied", "timeFrom", "timeTo", "currentTime", "mapVisibilityIncluded", "selectionMatchesRequest", "selectionPartial", "sourceScopePartial"])
        if let ids = value["selectedObjectIDs"] as? [String] { result["selectedObjectIDs"] = Array(ids.prefix(8)) }
        if let selected = value["selectedObjects"] as? [[String: Any]] {
            result["selectedObjects"] = selected.prefix(8).map { fields($0, strings: ["id", "name", "kind"], numbers: []) }
        }
        if let maps = value["mapViewports"] as? [[String: Any]] {
            result["mapViewports"] = maps.prefix(4).map { map in
                var row = fields(map, strings: ["partID", "itemOrder", "visibilitySummary", "openMarkerGroupSummary"], numbers: ["partial", "projectedRouteCount", "visibleRouteCount", "fullyVisibleRouteCount", "fullRouteVisibilityObserved", "visibleObjectCount", "markerGroupCount", "groupedObjectCount", "groupedRouteCount", "markerGroupsExpandable", "plottedAreaCount", "visibleAreaOutlineCount"])
                if let uncovered = map["withoutReadingPanels"] as? [String: Any] {
                    row["withoutReadingPanels"] = fields(uncovered, strings: [], numbers: ["visibleRouteCount", "fullyVisibleRouteCount", "visibleObjectCount", "markerGroupCount"])
                }
                return row
            }
            if maps.count > 4 { result["partial"] = true }
        }
        if let clocks = value["timeWindows"] as? [[String: Any]] {
            result["timeWindows"] = clocks.prefix(4).map { fields($0, strings: ["groupID", "axis", "rangeLabel"], numbers: ["from", "to", "current"]) }
            if clocks.count > 4 { result["partial"] = true }
        }
        func cardObservation(_ group: [String: Any]) -> [String: Any] {
            var observation = fields(group, strings: ["status"], numbers: ["detailsPartial", "unchangedFromQuestion"])
            if let cards = group["cards"] as? [[String: Any]] {
                observation["cards"] = cards.prefix(4).map { fields($0, strings: ["partID", "title", "eventID", "summary"], numbers: []) }
            }
            return observation
        }
        if let mapCards = value["mapCards"] as? [String: Any] { result["mapCards"] = cardObservation(mapCards) }
        if let timeline = value["timelineFocus"] as? [String: Any] {
            var focus = fields(timeline, strings: ["status"], numbers: ["detailsPartial", "unchangedFromQuestion"])
            if let summary = timeline["summary"] as? String { focus["summary"] = String(summary.prefix(1_500)) }
            if let eventCards = timeline["eventCards"] as? [String: Any] { focus["eventCards"] = cardObservation(eventCards) }
            result["timelineFocus"] = focus
        }
        if let context = value["displayContext"] as? [String: Any],
           ["actual_renderer_and_scoped_saved_events", "actual_renderer_selection_and_layout"].contains(context["basis"] as? String ?? ""),
           let encoded = try? JSONSerialization.data(withJSONObject: context), encoded.count <= 6_000 {
            result["displayContext"] = context
        }
        result["note"] = value["mapVisibilityIncluded"] as? Bool == false
            ? "动作后的选择、布局和时窗概要；不是原书事实，不是地图标记可见性核对，也不保证此后画面未变化。未包含的统计仍可按需查询。"
            : "对应工具返回时的实际画面概要，已省略对象列表；不是原书事实，也不保证此后画面未变化。路线可见仅指有部分线段可见；合并标记成员不算单独可见，ID顺序不表示时间先后。markerGroupsExpandable说明界面支持点击分组展开列表或放大，不代表本次已实际展开。"
        return result
    }
}
