import Foundation

extension ReadingQuerySession {
    private var savedCompositionWorkbenches: [ViewDefinition] {
        guard let project else { return [] }
        let disabled = PluginEngine.disabledViewIDs(in: project)
        return project.views.filter { $0.composition != nil && $0.rendererID == "reading.composition"
            && $0.configuration?["presentation"] != "inline" && !disabled.contains($0.id) }
    }

    private func namedWorkbenches(in question: String, among views: [ViewDefinition]) -> [ViewDefinition] {
        views.filter { view in
            let title = view.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return !title.isEmpty && ["「\(title)」", "『\(title)』", "“\(title)”", "\"\(title)\""].contains(where: question.contains)
        }
    }

    func uniquelyNamedWorkbench(in question: String) -> ViewDefinition? {
        let named = namedWorkbenches(in: question, among: savedCompositionWorkbenches)
        return named.count == 1 ? named.first : nil
    }

    func receiptWithCompositionInputs(_ text: String, maximumBytes: Int) throws -> String {
        guard hostTools?.viewActions.contains("component_show") == true, let project,
              var receipt = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              receipt["applied"] as? Bool == true, receipt["replayed"] as? Bool != true,
              let operationID = receipt["operationID"] as? String,
              let commit = project.controlledChanges?.receipts.last(where: {
                  $0.operationID == operationID && $0.originBookID == snapshot.bookID && $0.undoneAt == nil
              }) else { return text }
        let livePatches = commit.patches.filter {
            ($0.collection == .types || $0.collection == .entities) && $0.after != nil && $0.after != $0.before
        }
        guard !livePatches.isEmpty else { return text }
        let objectIDs = Set(livePatches.filter { $0.collection == .entities }.map(\.id))
        let typeIDs = Set(livePatches.filter { $0.collection == .types }.map(\.id))
            .union(project.entities.lazy.filter { objectIDs.contains($0.id) }.map(\.typeID))
        let types = project.types.filter { typeIDs.contains($0.id) && !$0.fields.isEmpty }
        guard !types.isEmpty else { return text }
        var rows: [[String: Any]] = types.prefix(8).compactMap { type in
            let source = CompositionDataSource(id: "objects", collection: .objects, typeIDs: [type.id])
            guard let fields = CompositionRuntime.tableFields(for: source, types: [type]) else { return nil }
            return ["typeID": type.id, "fieldKeys": Array(fields.prefix(24)), "partial": fields.count > 24]
        }
        while !rows.isEmpty {
            receipt["compositionInputs"] = ["componentID": "reading.composition", "tableFieldKeysByType": rows,
                "typesPartial": rows.count < types.count,
                "note": "首次自由组装可传title和composition。表格的objects源用对应typeID，columns[].field直接复制fieldKeys中的完整键，标题另填。复用已有工作台用它的viewID和layoutRevision。"] as [String: Any]
            let candidate = try json(receipt)
            if candidate.utf8.count <= min(16_000, maximumBytes, text.utf8.count + 2_500) { return candidate }
            rows.removeLast()
        }
        return text
    }

    /// The first request can read saved facts without reading or anticipating
    /// edits to the layout. Layout revisions still come from the live host.
    mutating func followUpWorkbenchReading(question: String, maximumBytes: Int) throws -> String? {
        preparedRelations = nil
        guard let project, let hostTools, hostTools.savesWorkbenchInBackground,
              hostTools.viewActions.contains("components_list"), hostTools.viewActions.contains("component_show") else { return nil }
        let prior = history.last(where: { $0.role == "assistant" })
        let context = try ReadingChatContext(snapshot: snapshot, avoidsSpoilers: answerPreferences.avoidsSpoilers)
        let followsSameRange = prior?.readingContext == context
        let views = savedCompositionWorkbenches
        let named = namedWorkbenches(in: question, among: views)
        let current = [workbenchAtStart?.id, workspace?.rendererID].compactMap { $0 }.compactMap { id in views.first { $0.id == id } }.first
        let priorID = prior?.pendingWorkbench?.rendererID ?? prior?.eventNavigation?.rendererID
        let previous = followsSameRange ? views.first(where: { $0.id == priorID }) ?? (views.count == 1 ? views.first : nil) : nil
        guard named.count <= 1, let view = named.first ?? current ?? previous else { return nil }
        var row: [String: Any] = ["viewID": view.id, "title": String(view.title.prefix(160))]
        guard let local = scopedKnowledgeProject() else { return nil }
        @discardableResult func add(_ key: String, _ content: Any) throws -> Bool {
            var candidate = row
            candidate[key] = content
            guard try json(candidate).utf8.count <= maximumBytes else { return false }
            row = candidate
            return true
        }
        func mentioned(_ name: String) -> Bool {
            name.count >= 2 && question.localizedStandardContains(name)
        }
        if let edits = try ReadingComponentDeclaration.namedCardEdits(in: view, question: question, types: local.types),
           try add("cardEditTargets", edits), let definition = view.composition,
           let cards = edits["cards"] as? [[String: String]] {
            let targets = Set(cards.compactMap { $0["partID"] })
            let names = selectionNames(mentionedBy: question, in: local)
            do {
                let selections = try ReadingComponentManifest.namedCardSelectionExamples(definition, partIDs: targets,
                    selectedNames: names, project: project, snapshot: snapshot)
                if !selections.isEmpty { try add("selectionExamples", selections) }
            } catch { try QueryBudget.propagateControl(error) }
        }
        let objects = local.entities.filter { mentioned($0.name) || $0.aliases.contains(where: mentioned) }.prefix(8)
        if !objects.isEmpty {
            let places = TemporalKnowledgeRuntime.locationEntityIDs(in: local)
            try add("namedObjects", objects.map { entity in
                var item = ["id": entity.id, "name": String(entity.name.prefix(100))]
                if places.contains(entity.id) { item["eventLookupField"] = "placeID" }
                return item
            })
        }
        let requested = local.relations.filter { $0.label.count >= 4 && mentioned($0.label) }.prefix(2)
        if requested.count == 1 {
            var selected = local
            selected.relations = Array(requested)
            if let value = try TemporalKnowledgeRuntime.relations(in: selected, boundary: .all).first {
                let names = Dictionary((local.entities.map { ($0.id, $0.name) } + local.events.map { ($0.id, $0.name) }),
                    uniquingKeysWith: { first, _ in first })
                let detail = try relationDetails(value, names: names, anchors: local.temporalKnowledge?.anchors ?? [],
                    includeEvidence: true, includeTimeDetails: false)
                if let relation = detail["relation"] as? [String: Any] {
                    var fact = relation.filter { ["id", "label", "fromName", "toName"].contains($0.key) }
                    for key in ["timeSummary", "timeExplanation", "answerQuotes", "sourceContext", "timeEvidence"] {
                        fact[key] = detail[key]
                    }
                    if fact["answerQuotes"] == nil, let evidence = relation["evidence"] as? [[String: String]] {
                        fact["answerQuotes"] = Array(evidence.filter { $0["answerQuote"] != nil }.prefix(2))
                    }
                    try add("namedRelation", fact)
                }
            }
        }
        let events = local.events.filter { local.events.count <= 8 || mentioned($0.name) }.prefix(8)
        if !events.isEmpty {
            var selected = local
            selected.events = Array(events)
            let records = try TemporalKnowledgeRuntime.events(in: selected, boundary: .all)
            var summaries = records.map { record in
                var event: [String: Any] = ["id": record.object.id, "title": String(record.object.name.prefix(120)),
                    "summary": String(record.object.summary.prefix(180)), "dateStatus": TemporalDatePresentation.summary(record.extent),
                    "sourceUnitIDs": Array(Set(record.object.evidence.map(\.unitID))).sorted()]
                if let reason = TemporalDatePresentation.readerExplanation(record.extent) {
                    event["timeExplanation"] = String(reason.prefix(200))
                }
                return event
            }
            if try add("scopedEventsForReuse", summaries) {
                let anchors = Dictionary((local.temporalKnowledge?.anchors ?? []).map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first })
                let named = records.indices.filter { mentioned(records[$0].object.name) }
                for index in (named.isEmpty ? Array(records.indices) : named).prefix(3) {
                    guard let citation = try eventDateAnswerQuote(records[index], anchors: anchors) else { continue }
                    var expanded = summaries
                    expanded[index]["dateEvidence"] = citation
                    if try add("scopedEventsForReuse", expanded) { summaries = expanded }
                }
            }
        }
        try ReadingComponentDeclaration.addScopedRelationBindings(to: &row, view: view, scoped: local, maximumBytes: maximumBytes)
        if let relations = row["scopedRelationBindings"] { preparedRelations = try json(relations) }
        let text = try json(row)
        return text.utf8.count <= maximumBytes ? text : nil
    }

    private func selectionNames(mentionedBy question: String, in project: BookProject) -> [String: String] {
        let objects = project.entities.map { ($0.id, $0.name, $0.aliases) } + project.events.map { ($0.id, $0.name, [String]()) }
        func names(_ value: String) -> [String] {
            [value] + value.split(whereSeparator: { "·・‧".contains($0) || $0.isWhitespace })
                .filter { $0.count >= 3 }.map(String.init)
        }
        let matching = objects.flatMap { id, title, aliases in
            (names(title) + aliases).filter { $0.count >= 2 && question.localizedStandardContains($0) }
                .map { (term: $0.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil), id: id, title: title) }
        }
        return Dictionary(Dictionary(grouping: matching, by: \.term).values.compactMap { matches in
            guard let only = matches.first, matches.allSatisfy({ $0.id == only.id }) else { return nil }
            return (only.id, only.title)
        }, uniquingKeysWith: { first, _ in first })
    }

    func componentReceiptWithNamedSelection(_ receipt: String, arguments: [String: Any], maximumBytes: Int) throws -> String {
        guard let preparedCardSelections, arguments["layoutRevision"] as? String == preparedCardSelections.revision,
              let edits = arguments["compositionEdits"] as? [String: Any],
              Set(edits.keys) == ["partEdits"], let parts = edits["partEdits"] as? [[String: Any]],
              var row = try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
              row["ok"] as? Bool == true, row["saved"] as? Bool == true,
              row["viewID"] as? String == preparedCardSelections.viewID else { return receipt }
        let ids = Set(parts.compactMap { $0["partID"] as? String })
        let selections = preparedCardSelections.rows.filter { item in
            (item["partID"] as? String).map(ids.contains) == true
        }
        guard !selections.isEmpty else { return receipt }
        row["verifiedCardSelections"] = selections
        row["verifiedCardSelectionNote"] = "改名和换位不改筛选。按verifiedCardSelections逐项交代这张卡会显示谁，otherNames列出其他人，includesSelected说明选中者本人是否也显示。"
        let enriched = try json(row)
        return enriched.utf8.count <= maximumBytes ? enriched : receipt
    }

    func preparedRelationIDs(matching rows: [TemporalRelationSnapshot], names: [String: String]) throws -> Set<String> {
        guard let preparedRelations,
              let preview = try JSONSerialization.jsonObject(with: Data(preparedRelations.utf8)) as? [String: Any],
              let groups = preview["groups"] as? [[String: Any]],
              let shownNames = preview["endpointNames"] as? [String: String] else { return [] }
        var shown: [String: (label: String, from: String, to: String)] = [:]
        for group in groups {
            guard let label = group["label"] as? String, let links = group["links"] as? [[String: String]] else { continue }
            for link in links {
                guard let id = link["id"], let from = link["fromID"], let to = link["toID"] else { continue }
                shown[id] = (label, from, to)
            }
        }
        return Set(rows.compactMap { row in
            let link = row.relation
            guard let entry = shown[link.id], entry.label == link.label, entry.from == link.fromID, entry.to == link.toID,
                  let from = shownNames[entry.from], from == names[entry.from],
                  let to = shownNames[entry.to], to == names[entry.to] else { return nil }
            return link.id
        })
    }

    /// Only an actual, still-active write in this run can advance a background
    /// task to layout. A rejected layout also proves where to resume.
    var backgroundLayoutCheckpoint: String? {
        if let draft = rejectedComponentDraft, draft.feedback != nil { return draft.id }
        guard let project, let receipts = project.controlledChanges?.receipts else { return nil }
        let active = Set(receipts.filter { $0.undoneAt == nil && $0.originBookID == snapshot.bookID }.map(\.operationID))
        return hostReceipts.reversed().lazy.compactMap { raw -> String? in
            guard let receipt = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                  receipt["tool"] as? String == "knowledge_changes_propose", receipt["applied"] as? Bool == true,
                  receipt["replayed"] as? Bool != true, let id = receipt["operationID"] as? String, active.contains(id) else { return nil }
            return id
        }.first
    }

    func backgroundLayoutDirectory(maximumBytes: Int, requiresSavedEvent: Bool = false) throws -> String? {
        guard let scoped = scopedKnowledgeProject() else { return nil }
        let units = Dictionary(snapshot.sources.enumerated().map { ($0.element.unitID, ($0.offset, $0.element.locator)) },
            uniquingKeysWith: { first, _ in first })
        let events = try scoped.events.map { event in
            try Task.checkCancellation()
            let locations = event.evidence.compactMap { units[$0.unitID] }.sorted { $0.0 < $1.0 }
            return (event, locations)
        }.sorted { ($0.1.first?.0 ?? Int.max, $0.0.id) < ($1.1.first?.0 ?? Int.max, $1.0.id) }
        guard !requiresSavedEvent || events.contains(where: { !$0.1.isEmpty }) else { return nil }
        var rows = events.prefix(40).map { (event, locations) -> [String: String] in
            var row = ["id": event.id, "title": String(event.name.prefix(60))]
            if let start = locations.first?.1, let end = locations.last?.1 {
                row["eventSource"] = String((start == end ? start : start + " — " + end).prefix(120))
            }
            return row
        }
        let disabled = PluginEngine.disabledViewIDs(in: scoped)
        var views = scoped.views.filter { $0.rendererID == "reading.composition" && $0.configuration?["presentation"] != "inline" && !disabled.contains($0.id) }
            .prefix(8).map { ["viewID": $0.id, "title": String($0.title.prefix(60))] }
        let templates = ReadingWorkbench.templateIDs.map { id in
            ["title": ReadingWorkbench.title(for: id), "componentShowArguments": ["componentID": "reading.composition", "templateID": id]] as [String: Any]
        }
        while true {
            let value = try json(["savedEvents": rows, "savedEventCount": events.count, "savedRelationCount": scoped.relations.count,
                "reusableWorkbenches": views, "optionalTemplates": templates])
            if value.utf8.count <= maximumBytes { return value }
            if !rows.isEmpty { rows.removeLast() }
            else if !views.isEmpty { views.removeLast() }
            else { return nil }
        }
    }

    /// Small, read-only declarations already held by the host. This is built
    /// only for an explicitly authorized organizing question. It does not read
    /// private documents, grant citations, create objects or mark pages read.
    func organizationStartingPoint(maximumBytes: Int) throws -> String? {
        guard let project, proposalAccess != nil, maximumBytes >= 1200 else { return nil }
        var value: [String: Any] = ["scope": snapshot.displayTitle, "sourceUnitCount": snapshot.sources.count,
            "bodyProvided": false, "indexIsNotEvidence": true,
            "firstLocator": snapshot.sources.first?.locator ?? "", "lastLocator": snapshot.sources.last?.locator ?? "",
            "writes": "host_controlled_proposals", "workbenchUse": "相同读法复用已有工作台，补元件也可原位完善；范围是本次场景，不因换战役/章节复制入口。明确另存独立读法才新增。"]
        var status: [String: Int] = [:]
        for id in snapshot.unitIDs { try Task.checkCancellation(); status[project.coverage[id]?.status.rawValue ?? "pending", default: 0] += 1 }
        value["coverageCounts"] = status
        // Existence here is only scoped identity, never an unread description
        // or permission to overwrite an old user correction.
        let local = project.entities.isEmpty && project.events.isEmpty ? nil : scopedKnowledgeProject()
        let objectCount = (local?.entities.count ?? 0) + (local?.events.count ?? 0)
        let metadata = Dictionary((local?.temporalKnowledge?.eventMetadata ?? []).map { ($0.eventID, $0) }, uniquingKeysWith: { first, _ in first })
        let entities = (local?.entities ?? []).prefix(32).map { ["id": $0.id, "name": String($0.name.prefix(60)), "kind": "entity", "typeID": $0.typeID] }
        let events = (local?.events ?? []).prefix(32).map { ["id": $0.id, "name": String($0.name.prefix(60)), "kind": "event", "timeState": metadata[$0.id]?.extent?.precision.rawValue ?? "missing"] }
        // Alternate kinds before applying the byte limit, so a book with many
        // people cannot hide every event from the continuation's first turn.
        var objects: [[String: String]] = []
        for index in 0..<max(entities.count, events.count) {
            if index < entities.count { objects.append(entities[index]) }
            if index < events.count { objects.append(events[index]) }
        }
        objects = Array(objects.prefix(48))
        value["savedCounts"] = ["entities": local?.entities.count ?? 0, "events": local?.events.count ?? 0,
            "relations": local?.relations.count ?? 0, "eventsWithoutTime": (local?.events ?? []).filter { metadata[$0.id]?.extent == nil }.count]
        value["otherSavedObjectsMayBeReusable"] = project.entities.count + project.events.count > objectCount
        // These are layout declarations, not their unshared document bodies or
        // book facts. Listing actual reusable views avoids a discovery round;
        // it does not prescribe a template, enable a plugin or authorize data.
        let disabled = PluginEngine.disabledViewIDs(in: project)
        let views = hostTools?.viewActions.contains("component_show") == true ? project.views.filter { !disabled.contains($0.id) } : []
        var viewRows = views.prefix(12).map { ["id": $0.id, "title": String($0.title.prefix(60)), "kind": $0.kind.rawValue, "rendererID": $0.rendererID ?? $0.kind.rawValue] }
        if let current = workbenchAtStart, current.rendererID == "reading.composition",
           current.configuration?["presentation"] != "inline",
           views.contains(where: { $0.id == current.id }), hostTools?.viewActions.contains("components_list") == true {
            value["currentWorkbench"] = ["title": String(current.title.prefix(60)), "readArguments": ["viewID": current.id],
                "readTool": "components_list"]
        }
        if hostTools?.savesWorkbenchInBackground == true {
            let timelines = views.filter { $0.configuration?["presentation"] != "inline" && $0.composition?.parts.contains(where: { $0.primitive == .timeline }) == true }
            let target = timelines.first { $0.id == workspace?.rendererID } ?? (timelines.count == 1 ? timelines.first : nil)
            if let target, let edits = try? ReadingTimelineProgressDirectory.make(view: target, in: project, snapshot: snapshot,
                maximumBytes: min(4_500, maximumBytes / 2)), !edits.isEmpty {
                value["timelineProgressEdits"] = edits
            }
        }
        var chapters: [[String: String]] = []
        var chapterCount = 0
        if let index = try? BookChapterRuntime.index(in: project) {
            let ranges = Dictionary(snapshot.sources.compactMap { source in source.sourceRange.map { (source.unitID, $0) } }, uniquingKeysWith: { first, _ in first })
            let allowed = Set(snapshot.unitIDs)
            let selected = index.chapters.filter { chapter in
                guard let start = chapter.ranges.first, allowed.contains(start.unitID) else { return false }
                return ranges[start.unitID].map { $0.startUTF16 <= start.startUTF16 && start.startUTF16 < $0.endUTF16 } ?? true
            }
            chapterCount = selected.count
            chapters = selected.prefix(12).compactMap { chapter -> [String: String]? in
                guard let first = chapter.ranges.first else { return nil }
                return ["title": String(chapter.title.prefix(80)), "firstUnitID": first.unitID]
            }
        }
        var types = Array(project.types.prefix(24))
        var rows = snapshot.sources.prefix(20).map { ["id": $0.unitID, "locator": String($0.locator.prefix(100))] }
        while true {
            value["types"] = types.map { ["id": $0.id, "name": String($0.name.prefix(60))] }
            value["typesPartial"] = types.count < project.types.count
            value["typeFields"] = types.map { ["typeID": $0.id, "keys": Array($0.fields.prefix(16).map(\.key)), "partial": $0.fields.count > 16] as [String: Any] }
            value["savedObjects"] = objects; value["savedObjectsPartial"] = objectCount > objects.count
            value["availableViews"] = viewRows; value["availableViewsPartial"] = views.count > viewRows.count
            value["chapters"] = chapters; value["chaptersPartial"] = chapters.count < chapterCount
            value["sourceIndex"] = rows
            value["nextIndexOffset"] = rows.count < snapshot.sources.count ? rows.count as Any : NSNull()
            let encoded = try json(value)
            if encoded.utf8.count <= maximumBytes { return encoded }
            if !rows.isEmpty { rows.removeLast() }
            else if !chapters.isEmpty { chapters.removeLast() }
            else if objects.count > 2 { objects.removeLast() }
            else if !viewRows.isEmpty { viewRows.removeLast() }
            else if value.removeValue(forKey: "timelineProgressEdits") != nil { continue }
            else if value.removeValue(forKey: "currentWorkbench") != nil { continue }
            // Optional usage guidance is also in the component catalog. Do not
            // let it displace the last entity/event identities in a tiny index.
            else if value.removeValue(forKey: "workbenchUse") != nil { continue }
            else if !types.isEmpty { types.removeLast() }
            else if !objects.isEmpty { objects.removeLast() }
            else { return nil }
        }
    }
}
