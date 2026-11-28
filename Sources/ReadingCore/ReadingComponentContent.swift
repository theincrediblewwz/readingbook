import Foundation

extension ReadingComponentManifest {
    private static var selectionEntries: Set<CompositionPrimitive> { [.objectList, .table, .relations, .map, .timeline, .documentGraph] }

    /// Project a named selection through the same source binding as its card.
    /// A relation graph's full roster alone does not identify a card's rows.
    static func namedCardSelectionExamples(_ definition: CompositionDefinition, partIDs: Set<String>,
                                           selectedNames: [String: String], project: BookProject,
                                           snapshot: ReadingQuerySnapshot) throws -> [[String: Any]] {
        let sources = Dictionary(definition.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let receivers = definition.parts.filter { part in
            guard partIDs.contains(part.id), [.objectList, .table].contains(part.primitive),
                  let source = sources[part.sourceID] else { return false }
            return source.relation != .none
        }
        guard !receivers.isEmpty, (1...3).contains(selectedNames.count) else { return [] }
        let prepared = try CompositionRuntime.prepare(definition, in: project, sourceSnapshot: snapshot)
        let unselected = try CompositionRuntime.project(prepared)
        var rows: [[String: Any]] = []
        for group in Set(receivers.map(\.selectionGroup)).sorted() {
            let entries = definition.parts.filter { part in
                part.selectionGroup == group && selectionEntries.contains(part.primitive) && sources[part.sourceID]?.relation == CompositionSelectionRelation.none
            }
            let selectable = Set(entries.flatMap { part in (unselected[part.sourceID]?.items ?? []).compactMap(\.objectID) })
            for id in selectedNames.keys.sorted() where selectable.contains(id) {
                let selection = [group: Set([id])]
                let projected = try CompositionRuntime.project(prepared, selections: selection, selectionContexts: selection)
                for receiver in receivers where receiver.selectionGroup == group {
                    guard let items = projected[receiver.sourceID], let name = selectedNames[id] else { continue }
                    let listed = items.items.filter { $0.objectID != id }
                    rows.append(["partID": receiver.id, "selectedName": name,
                        "otherNames": listed.prefix(8).map { String($0.title.prefix(100)) },
                        "includesSelected": items.items.contains { $0.objectID == id },
                        "partial": items.partial || listed.count > 8 || listed.prefix(8).contains { $0.title.count > 100 }])
                    if rows.count == 6 { return rows }
                }
            }
        }
        return rows
    }

    public static func validateEventPlaceLinks(_ links: [EventPlaceLink], project: BookProject, admits: (Evidence) -> Bool) throws {
        let issues = ReadingEventPlaceLinks.issues(links, in: project, admits: admits, path: "/batch/knowledge/eventPlaceLinks")
        if !issues.isEmpty { throw ReadingToolArgumentError(issues: issues, rawArguments: nil) }
    }

    /// A bounded census of the same scoped read-only projection used by the
    /// renderer. It describes available data, never pixels or new evidence.
    public static func boundContent(_ definition: CompositionDefinition, project: BookProject,
                                    snapshot: ReadingQuerySnapshot, reviewEventPlaces: Bool = false,
                                    preferredPartIDs: Set<String> = []) throws -> [String: Any] {
        let prepared = try CompositionRuntime.prepare(definition, in: project, sourceSnapshot: snapshot)
        let projections = try CompositionRuntime.project(prepared)
        let placeReview = reviewEventPlaces
            ? try ReadingEventPlaceLinks.review(definition, projections: projections, project: project, snapshot: snapshot)
            : nil
        var paths = try selectionPaths(definition, prepared: prepared, projections: projections)
        let typesByID = Dictionary(project.types.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let names = typesByID.mapValues(\.name)
        let sources = Dictionary(definition.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Graph subjects are otherwise especially easy to mistake from a title.
        let parts = definition.parts.sorted { a, b in
            if preferredPartIDs.contains(a.id) != preferredPartIDs.contains(b.id) { return preferredPartIDs.contains(a.id) }
            if (a.primitive == .relations) != (b.primitive == .relations) { return a.primitive == .relations }
            return a.id < b.id
        }
        // Run a few read-only selection projections through the production
        // query engine. Sharing a group broadcasts IDs; it does not by itself
        // make an unfiltered event list follow a person. No UI is clicked and
        // no current selection, fact or source permission is changed here.
        var checks: [[String: Any]] = [], sampledTypes = Set<String>(), samples = 0
        let selectors = selectionEntries
        let countsBySelectionGroup = Dictionary(grouping: parts, by: \.selectionGroup).mapValues(\.count)
        var unsharedSelectionParts = Array(parts.filter {
            selectors.contains($0.primitive) && countsBySelectionGroup[$0.selectionGroup] == 1
        }.prefix(8).map(\.id))
        let selectableGroups = Set(parts.filter { selectors.contains($0.primitive) }.map(\.selectionGroup))
        var selectionWithoutEntryParts = Array(parts.filter { part in
            guard !selectableGroups.contains(part.selectionGroup), let source = sources[part.sourceID] else { return false }
            return source.relation != .none || part.primitive == .objectDetail
        }.prefix(8).map(\.id))
        func receivers(from entry: CompositionPart) -> [CompositionPart] {
            parts.filter { part in
                guard part.id != entry.id, part.selectionGroup == entry.selectionGroup else { return false }
                return [.objectList, .table, .objectDetail].contains(part.primitive)
                    || (part.primitive == .sourceExcerpt && sources[part.sourceID]?.relation == .selected)
            }
        }
        func appendChecks(from entry: CompositionPart, item: CompositionItem, id: String,
                          to receiving: [CompositionPart], projected: [String: CompositionProjection]) {
            for receiver in receiving.prefix(4) {
                guard let source = sources[receiver.sourceID], let result = projected[receiver.sourceID] else { continue }
                let selected = result.items.first { ($0.objectID ?? $0.documentID) == id }
                var row: [String: Any] = ["fromPartID": entry.id, "selectedKind": item.kind, "selectedTypeID": item.typeID ?? "",
                    "toPartID": receiver.id, "primitive": receiver.primitive.rawValue,
                    "relation": source.relation.rawValue, "filtersBySelection": source.relation != .none,
                    "resultCount": result.items.count, "totalBeforeLimit": result.total, "partial": result.partial,
                    "resultKinds": Dictionary(grouping: result.items, by: \.kind).mapValues(\.count),
                    "detailUsesFocus": receiver.primitive == .objectDetail, "selectedRecordPresent": selected != nil]
                if let selected, [.objectDetail, .sourceExcerpt].contains(receiver.primitive) {
                    row["selectedEvidenceCount"] = selected.evidence.count
                }
                checks.append(row)
            }
        }
        // A table and a list can dispatch the same saved record. One shared
        // projection tests both entry points and the records they each reveal.
        pairing: for table in parts where table.primitive == .table && sources[table.sourceID]?.relation == CompositionSelectionRelation.none {
            guard let tableItems = projections[table.sourceID]?.items else { continue }
            for list in receivers(from: table) where list.primitive == .objectList && sources[list.sourceID]?.relation == CompositionSelectionRelation.none {
                let listIDs = Set((projections[list.sourceID]?.items ?? []).compactMap { $0.objectID ?? $0.documentID })
                guard let item = tableItems.first(where: { ($0.objectID ?? $0.documentID).map(listIDs.contains) == true }),
                      let id = item.objectID ?? item.documentID else { continue }
                let focus: [String: Set<String>] = [table.selectionGroup: [id]]
                let projected = try CompositionRuntime.project(prepared, selections: focus, selectionContexts: focus)
                let detailAndSources = receivers(from: table).filter { [.objectDetail, .sourceExcerpt].contains($0.primitive) }
                appendChecks(from: table, item: item, id: id, to: [list] + detailAndSources, projected: projected)
                appendChecks(from: list, item: item, id: id, to: [table] + detailAndSources, projected: projected)
                sampledTypes.insert(table.selectionGroup + ":" + item.kind + ":" + (item.typeID ?? ""))
                samples += 1
                break pairing
            }
        }
        for seedPart in parts where selectors.contains(seedPart.primitive) && samples < 2 {
            guard let seedSource = sources[seedPart.sourceID], seedSource.relation == .none,
                  let seedProjection = projections[seedPart.sourceID] else { continue }
            let receiving = receivers(from: seedPart)
            guard !receiving.isEmpty else { continue }
            for item in seedProjection.items where samples < 2 {
                let kind = seedPart.selectionGroup + ":" + item.kind + ":" + (item.typeID ?? "")
                guard let id = item.objectID ?? item.documentID, sampledTypes.insert(kind).inserted else { continue }
                samples += 1
                let projected = try CompositionRuntime.project(prepared, selections: [seedPart.selectionGroup: [id]],
                    selectionContexts: [seedPart.selectionGroup: [id]])
                appendChecks(from: seedPart, item: item, id: id, to: receiving, projected: projected)
            }
        }
        var rows: [[String: Any]] = [], rangeReading: [[String: Any]] = []
        var describedTables = 0
        let fullReadingParts = parts.filter { part in
            guard part.primitive == .sourceExcerpt, let source = sources[part.sourceID] else { return false }
            return source.collection == .evidence && source.relation == .none
        }
        if !fullReadingParts.isEmpty {
            let missingText = snapshot.sources.count(where: { !$0.text.contains(where: { !$0.isWhitespace }) })
            for part in fullReadingParts.prefix(8) {
                guard let projection = projections[part.sourceID] else { continue }
                let ordered = projection.items.compactMap { $0.evidence.first }
                let coversRange = missingText == 0 && !snapshot.sources.isEmpty && !projection.partial && ordered.count == snapshot.sources.count
                    && zip(ordered, snapshot.sources).allSatisfy { proof, unit in
                        proof.unitID == unit.unitID && proof.quote.utf8.elementsEqual(unit.text.utf8)
                    }
                let title = CompositionLabels.title(for: part, in: definition, types: project.types)
                rangeReading.append(["partID": part.id, "title": String(title.prefix(100)),
                    "coversSharedRange": coversRange, "availableUnits": ordered.count, "rangeUnits": snapshot.sources.count, "unitsWithoutText": missingText])
            }
        }
        func typeKey(_ item: CompositionItem) -> String { item.kind + ":" + (item.typeID ?? "") }
        for part in parts {
            try Task.checkCancellation()
            guard let source = sources[part.sourceID], let projection = projections[part.sourceID] else { continue }
            let kinds = Dictionary(grouping: projection.items, by: \.kind).mapValues(\.count)
            let types = Dictionary(grouping: projection.items, by: typeKey)
            let keys = types.keys.sorted { a, b in types[a]!.count == types[b]!.count ? a < b : types[a]!.count > types[b]!.count }
            let typeRows: [[String: Any]] = keys.prefix(8).map { key in
                let item = types[key]![0], id = item.typeID ?? ""
                return ["kind": item.kind, "typeID": String(id.prefix(128)),
                        "typeName": String((names[id] ?? id).prefix(80)), "count": types[key]!.count]
            }
            var row: [String: Any] = ["partID": part.id, "primitive": part.primitive.rawValue, "sourceID": source.id,
                "collection": source.collection.rawValue, "selectionGroup": part.selectionGroup, "relation": source.relation.rawValue,
                "selectionDependent": source.relation != .none,
                "availableItems": projection.items.count, "totalBeforeLimit": projection.total,
                "partial": projection.partial, "kindCounts": kinds, "types": typeRows, "typesPartial": keys.count > typeRows.count]
            if part.primitive == .table, describedTables < 2, preferredPartIDs.isEmpty || preferredPartIDs.contains(part.id) {
                let title = CompositionLabels.title(for: part, in: definition, types: project.types)
                row["table"] = try tableContent(part, title: title, projection: projection, types: typesByID)
                describedTables += 1
            }
            if !source.filters.isEmpty, [.objectList, .table].contains(part.primitive) {
                let samples = projection.items.prefix(preferredPartIDs.contains(part.id) ? 6 : 3)
                row["filteredItems"] = samples.map { String($0.title.prefix(90)) }
                row["filteredItemsPartial"] = projection.partial || projection.items.count > samples.count || samples.contains { $0.title.count > 90 }
                if preferredPartIDs.contains(part.id) {
                    row["filteredEvents"] = samples.compactMap { item -> [String: String]? in
                        guard item.kind == "event", let id = item.objectID, item.title.count <= 160 else { return nil }
                        return ["eventID": id, "title": item.title]
                    }
                }
            }
            if part.primitive == .relations {
                let items = Dictionary(projection.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                var pairs: [String: Int] = [:], pairTypes: [String: (CompositionItem, CompositionItem)] = [:], unresolved = 0
                for edge in projection.edges {
                    guard let from = items[edge.fromID], let to = items[edge.toID] else { unresolved += 1; continue }
                    let key = typeKey(from) + "→" + typeKey(to)
                    pairs[key, default: 0] += 1; pairTypes[key] = (from, to)
                }
                let pairKeys = pairs.keys.sorted { a, b in pairs[a] == pairs[b] ? a < b : pairs[a]! > pairs[b]! }
                row["edgeCount"] = projection.edges.count
                row["endpointTypes"] = pairKeys.prefix(8).map { key -> [String: Any] in
                    let pair = pairTypes[key]!
                    func endpoint(_ item: CompositionItem) -> [String: String] {
                        ["kind": item.kind, "typeID": String((item.typeID ?? "").prefix(128)),
                         "typeName": String((names[item.typeID ?? ""] ?? item.typeID ?? "").prefix(80))]
                    }
                    return ["from": endpoint(pair.0), "to": endpoint(pair.1), "count": pairs[key]!]
                }
                row["endpointTypesPartial"] = pairKeys.count > 8 || unresolved > 0
                let examples = projection.edges.prefix(6).compactMap { edge -> [String: String]? in
                    guard let from = items[edge.fromID], let to = items[edge.toID] else { return nil }
                    return ["fromName": String(from.title.prefix(80)), "toName": String(to.title.prefix(80)),
                            "label": String(edge.label.prefix(64))]
                }
                if !examples.isEmpty { row["connectionExamples"] = examples }
                row["connectionExamplesPartial"] = projection.partial || examples.count < projection.edges.count
            }
            if part.primitive == .map {
                let routeProjection = part.mapRouteProjection(in: projections) ?? projection
                let routes = routeProjection.mapRoutes
                row["mapPoints"] = projection.mapPoints.count
                row["routes"] = routes.count
                row["routeExamplesPartial"] = routeProjection.partial || routes.count > 4 || routes.prefix(4).contains { $0.placeNames.count > 12 }
                row["routeExamples"] = routes.prefix(4).map { route in
                    var example: [String: Any] = ["title": String(route.title.prefix(100)),
                        "placesInOrder": route.placeNames.prefix(12).map { String($0.prefix(60)) },
                        "relationID": route.relationID, "assertion": route.assertion.rawValue]
                    if let progress = route.progress { example["progress"] = progress.rawValue }
                    return example
                }
                if !projection.mapAreas.isEmpty { row["areas"] = projection.mapAreas.count }
            }
            if part.primitive == .timeline {
                if let groups = part.progressGroups, !groups.isEmpty {
                    let eventIDs = Set(projection.items.filter { $0.kind == "event" }.compactMap(\.objectID))
                    row["progressGroups"] = groups.compactMap { group -> [String: Any]? in
                        let count = eventIDs.intersection(group.eventIDs).count
                        guard count > 0 else { return nil }
                        return ["id": group.id, "title": group.title, "availableEvents": count]
                    }
                }
                let tracks = (part.timelineTracks ?? []).compactMap { projections[$0.sourceID] }
                var seenEvents = Set<String>()
                let dated = ([projection] + tracks).flatMap(\.items).compactMap { item -> [String: Any]? in
                    guard item.kind == "event", let id = item.objectID, let extent = item.extent,
                          extent.hasCalendarDate || extent.precision == .monthDay, seenEvents.insert(id).inserted else { return nil }
                    let premises = item.dateInferenceDestinations.map(\.evidence.unitID)
                    let units = premises + item.sourceDestinations.map(\.evidence.unitID)
                    var seenUnits = Set<String>()
                    var example: [String: Any] = ["eventID": id, "title": String(item.title.prefix(90)),
                        "calendar": extent.calendar ?? "",
                        "date": String(TemporalDatePresentation.calendarLabel(extent).prefix(100)),
                        "dateInferred": extent.hasInferredDateAssociation, "certainty": extent.uncertainty.rawValue,
                        "dateKind": extent.kind.rawValue, "datePrecision": extent.precision.rawValue,
                        "dateBasis": extent.assertion?.rawValue ?? "unknown",
                        "sourceUnitIDs": Array(units.filter { seenUnits.insert($0).inserted }.prefix(6))]
                    if extent.hasInferredDateAssociation, !premises.isEmpty, let explanation = TemporalDatePresentation.readerExplanation(extent) {
                        example["inferenceReason"] = String(explanation.prefix(280))
                    }
                    if extent.precision == .monthDay {
                        example["timeSummary"] = TemporalDatePresentation.summary(extent)
                        example["yearUnrecorded"] = true
                        example["dateRole"] = extent.recordedRole?.rawValue
                    }
                    return example
                }
                if !dated.isEmpty {
                    row["datedEventExamples"] = dated.count <= 4 ? dated : Array(dated.prefix(2)) + Array(dated.suffix(2))
                    row["datedEventExamplesPartial"] = dated.count > 4 || projection.partial || tracks.contains(where: \.partial)
                }
            }
            rows.append(row)
        }
        func result() -> [String: Any] {
            var result: [String: Any] = ["basis": "scoped_available_projection", "uiSelectionAndTimeFiltersApplied": false,
             "partCount": definition.parts.count, "parts": rows, "partial": rows.count < definition.parts.count,
             "selectionChecks": checks, "selectionCheckBasis": "bounded_read_only_sample_not_UI_observation",
             "selectionChecksPartial": true,
             "selectionPaths": paths, "selectionPathsPartial": true,
             "selectionPathBasis": "bounded_renderer_eligibility_default_tabs_not_UI_observation",
             "note": "类型和数量来自获准范围的有限投影。unsharedSelectionParts没有同组伙伴；selectionWithoutEntryParts需要选择，但本组无可点选的元件。按读者需要调整联动。清单依关系筛选，详情依焦点显示。"]
            if let placeReview { result["eventPlaceReview"] = placeReview }
            if !rangeReading.isEmpty { result["rangeReading"] = rangeReading }
            if !unsharedSelectionParts.isEmpty { result["unsharedSelectionParts"] = unsharedSelectionParts }
            if !selectionWithoutEntryParts.isEmpty { result["selectionWithoutEntryParts"] = selectionWithoutEntryParts }
            return result
        }
        while !checks.isEmpty, try JSONSerialization.data(withJSONObject: result()).count > 6_000 { checks.removeLast() }
        for index in rows.indices.reversed() where rows[index]["routeExamples"] != nil || rows[index]["connectionExamples"] != nil || rows[index]["datedEventExamples"] != nil {
            guard try JSONSerialization.data(withJSONObject: result()).count > 6_000 else { break }
            if rows[index].removeValue(forKey: "routeExamples") != nil { rows[index]["routeExamplesPartial"] = true }
            if rows[index].removeValue(forKey: "connectionExamples") != nil { rows[index]["connectionExamplesPartial"] = true }
            if rows[index].removeValue(forKey: "datedEventExamples") != nil { rows[index]["datedEventExamplesPartial"] = true }
        }
        for index in rows.indices.reversed() {
            guard try JSONSerialization.data(withJSONObject: result()).count > 6_000 else { break }
            if var table = rows[index]["table"] as? [String: Any], table.removeValue(forKey: "rows") != nil {
                table["rowsPartial"] = true
                rows[index]["table"] = table
            }
        }
        while !rows.isEmpty, try JSONSerialization.data(withJSONObject: result()).count > 6_000 { rows.removeLast() }
        while !paths.isEmpty, try JSONSerialization.data(withJSONObject: result()).count > 6_000 { paths.removeLast() }
        while !unsharedSelectionParts.isEmpty, try JSONSerialization.data(withJSONObject: result()).count > 6_000 { unsharedSelectionParts.removeLast() }
        while !selectionWithoutEntryParts.isEmpty, try JSONSerialization.data(withJSONObject: result()).count > 6_000 { selectionWithoutEntryParts.removeLast() }
        return result()
    }

    static func tableColumns(_ part: CompositionPart, projection: CompositionProjection)
        -> (visible: [CompositionTableColumn], folded: [CompositionTableColumn]) {
        let declared = part.columns ?? []
        let hidden = CompositionRuntime.emptyTableFields(declared, items: projection.items, partial: projection.partial)
        let name = CompositionTableColumn(field: "name", title: declared.first { $0.field == "name" }?.title ?? "对象")
        let displayed = [name] + declared.filter { $0.field != "name" && !hidden.contains($0.field) }
        return (displayed, declared.filter { hidden.contains($0.field) })
    }

    private static func tableContent(_ part: CompositionPart, title: String, projection: CompositionProjection,
                                     types: [String: EntityType]) throws -> [String: Any] {
        let (displayed, folded) = tableColumns(part, projection: projection)
        let type = projection.items.first?.typeID.flatMap { types[$0] }
        func heading(_ column: CompositionTableColumn) -> [String: String] {
            ["field": column.field, "title": String(CompositionLabels.title(for: column, type: type).prefix(64))]
        }
        let fields = displayed.prefix(8)
        let headings = fields.map(heading), foldedHeadings = folded.prefix(8).map(heading)
        let shortenedHeading = (Array(fields) + Array(folded.prefix(8))).contains {
            CompositionLabels.title(for: $0, type: type).count > 64
        }
        var result: [String: Any] = ["title": String(title.prefix(80)), "columns": headings,
            "foldedEmptyColumns": foldedHeadings,
            "columnsPartial": displayed.count > fields.count || folded.count > 8 || shortenedHeading]
        var samples: [[String: Any]] = []
        for item in projection.items.prefix(8) {
            var values: [String: String] = [:], shortened: [String] = []
            for column in fields {
                let field = column.field
                guard let value = CompositionRuntime.tableDisplayValue(field, in: item,
                    typeName: item.typeID.flatMap { types[$0]?.name }) else { continue }
                values[field] = String(value.prefix(120))
                if value.count > 120 { shortened.append(field) }
            }
            var row: [String: Any] = ["values": values]
            if !shortened.isEmpty { row["shortenedFields"] = shortened }
            if let id = item.objectID { row["objectID"] = id }
            samples.append(row)
        }
        while !samples.isEmpty, try JSONSerialization.data(withJSONObject: samples).count > 1_400 { samples.removeLast() }
        result["rows"] = samples
        result["rowsPartial"] = projection.partial || samples.count < projection.items.count
        return result
    }
}
