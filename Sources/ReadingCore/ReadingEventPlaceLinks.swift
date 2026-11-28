import Foundation

enum ReadingEventPlaceLinks {
    static func hasCoordinates(_ place: KnowledgeEntity) -> Bool {
        guard let latitude = place.latitude, let longitude = place.longitude else { return false }
        return (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    private static let nameOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
    private static let words = CharacterSet.alphanumerics.union(.nonBaseCharacters)
    private static let latinWord = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{M}\p{N}])[A-Za-z]{5,24}(?![\p{L}\p{M}\p{N}])"#)

    private static func key(_ value: String) -> String {
        value.folding(options: nameOptions, locale: Locale(identifier: "en_US_POSIX"))
    }

    private struct Name {
        let text: String
        let key: String
        let needsBoundary: Bool

        init(_ value: String) {
            text = value
            key = ReadingEventPlaceLinks.key(value)
            needsBoundary = !Self.usesUnspacedScript(value)
        }

        static func usesUnspacedScript(_ value: String) -> Bool {
            value.unicodeScalars.contains { glyph in
                switch glyph.value {
                case 0x3040...0x30FF, 0x3400...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: true
                default: false
                }
            }
        }

        var supportsSpellingReview: Bool {
            (5...24).contains(key.utf8.count) && key.utf8.allSatisfy { (97...122).contains($0) }
        }

        func occurrence(in value: String) -> Range<String.Index>? {
            var remaining = value[...]
            while let range = remaining.range(of: text, options: ReadingEventPlaceLinks.nameOptions) {
                if !needsBoundary || ((range.lowerBound == value.startIndex
                    || !value[value.index(before: range.lowerBound)].unicodeScalars.contains(where: words.contains))
                    && (range.upperBound == value.endIndex || !value[range.upperBound].unicodeScalars.contains(where: words.contains))) {
                    return range
                }
                remaining = remaining[range.upperBound...]
            }
            return nil
        }
    }

    private struct SourceWord {
        let text: String
        let key: String
        let range: NSRange

        static func inText(_ text: String) -> [Self] {
            let source = text as NSString
            let range = NSRange(location: 0, length: min(12_000, source.length))
            return latinWord.matches(in: text, options: .withTransparentBounds, range: range).map {
                let word = source.substring(with: $0.range)
                return .init(text: word, key: word.lowercased(), range: $0.range)
            }
        }
    }

    private struct Match {
        let place: KnowledgeEntity
        let evidence: Evidence
        let sourceName: String
        let range: NSRange
        let spelling: Bool
        var ambiguous = false

        var receipt: [String: String] {
            var row = ["id": place.id, "name": String(place.name.prefix(75)),
                "match": ambiguous ? "ambiguous" : spelling ? "possibleSpelling" : "named",
                "unitID": evidence.unitID, "sourceName": sourceName]
            if spelling || ambiguous, let found = Range(range, in: evidence.quote) {
                row["sourceExcerpt"] = String(evidence.quote[..<found.lowerBound].suffix(60)) + sourceName
                    + String(evidence.quote[found.upperBound...].prefix(70))
            }
            return row
        }
    }

    private struct Place {
        let record: KnowledgeEntity
        let names: [Name]
        let proofs: [Evidence]

        init(_ record: KnowledgeEntity, admits: (Evidence) -> Bool) {
            self.record = record
            // Bilingual display names can carry an alias. A same-script
            // qualifier such as the region in "Springfield (Illinois)" stays
            // attached unless separately saved as an alias.
            var seen = Set<String>()
            names = ([record.name] + Array(record.aliases.prefix(64))).flatMap { label -> [String] in
                let pieces = label.components(separatedBy: CharacterSet(charactersIn: "()（）"))
                guard let head = pieces.first else { return [label] }
                return [label] + head.components(separatedBy: "/") + pieces.dropFirst().flatMap { piece -> [String] in
                    guard piece.contains("/") || Name.usesUnspacedScript(piece) != Name.usesUnspacedScript(head) else { return [] }
                    return piece.components(separatedBy: "/")
                }
            }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { (2...100).contains($0.count) && seen.insert(key($0)).inserted }
                .map(Name.init).filter { !$0.needsBoundary || $0.text.count >= 3 }
                .sorted { $0.text.count == $1.text.count ? $0.text < $1.text : $0.text.count > $1.text.count }
            proofs = record.evidence.filter(admits)
        }

        func match(in title: String, evidence: [(Evidence, [SourceWord])], titleWords: Set<String>) -> Match? {
            let namedInTitle = names.contains { $0.occurrence(in: title) != nil }
            for name in names {
                for (original, _) in evidence {
                    // A legacy chapter-sized excerpt needs a named event
                    // and a place record citing the very same source unit.
                    guard original.quote.count <= 240 || namedInTitle && proofs.contains(where: { $0.unitID == original.unitID }),
                          let range = name.occurrence(in: original.quote) else { continue }
                    return .init(place: record, evidence: original, sourceName: String(original.quote[range]),
                        range: NSRange(range, in: original.quote), spelling: false)
                }
            }
            let variants = names.filter(\.supportsSpellingReview)
            guard !variants.isEmpty else { return nil }
            var possible: Match?
            for (original, words) in evidence {
                let shared = proofs.filter { $0.unitID == original.unitID }
                guard !shared.isEmpty else { continue }
                for word in words where titleWords.contains(word.key) || (namedInTitle && word.text.first?.isUppercase == true) {
                    guard variants.contains(where: { KnowledgeIdentitySuggestions.editDistance($0.key, word.key, maximum: 1) == 1 }),
                          shared.contains(where: { Name(word.text).occurrence(in: $0.quote) != nil }) else { continue }
                    if let possible, key(possible.sourceName) != word.key { return nil }
                    if possible == nil {
                        possible = .init(place: record, evidence: original, sourceName: word.text, range: word.range, spelling: true)
                    }
                }
            }
            return possible
        }
    }

    private static func candidates(in project: BookProject, admits: (Evidence) -> Bool) -> [Place] {
        let ids = TemporalKnowledgeRuntime.locationEntityIDs(in: project)
        return project.entities.filter { ids.contains($0.id) }.map { Place($0, admits: admits) }.filter { !$0.proofs.isEmpty }
    }

    private static func matches(_ event: KnowledgeEvent, evidence: [Evidence], places: [Place]) -> [Match] {
        guard !evidence.isEmpty, !places.isEmpty else { return [] }
        let excerpts = evidence.map { ($0, SourceWord.inText($0.quote)) }
        let titleWords = Set(SourceWord.inText(event.name).map(\.key))
        let hits = places.compactMap { $0.match(in: event.name, evidence: excerpts, titleWords: titleWords) }
        return hits.map { hit in
            var hit = hit
            hit.ambiguous = hits.contains { other in
                guard other.place.id != hit.place.id else { return false }
                if key(other.sourceName) == key(hit.sourceName) { return true }
                // When a qualified name covers the same mention, only it
                // can be used. Another place may have the shorter name.
                return other.evidence == hit.evidence && other.range.length > hit.range.length
                    && NSIntersectionRange(hit.range, other.range) == hit.range
            }
            return hit
        }
    }

    static func issues(_ updates: [EventPlaceLink], in project: BookProject, admits: (Evidence) -> Bool,
                       path: String) -> [[String: Any]] {
        let events = Dictionary(project.events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let places = candidates(in: project, admits: admits)
        var seen = Set<String>(), issues = [[String: Any]]()
        func issue(_ location: String, _ reason: String) {
            issues.append(["kind": "event_place_link", "path": location, "pathBase": "tool_arguments", "reason": reason])
        }
        guard updates.count <= 24 else {
            issue(path, "每批最多核对24个已有事件。"); return issues
        }
        for (index, update) in updates.enumerated() {
            let row = path + "/\(index)"
            guard seen.insert(update.eventID).inserted, let event = events[update.eventID] else {
                issue(row + "/eventID", "每行须引用不同的、已保存且在本次原文范围的事件。"); continue
            }
            guard !KnowledgeUserEditsRuntime.locked("placeIDs", id: event.id, kind: .event, in: project) else {
                issue(row + "/placeIDs", "这条事件的地点已由读者校定。请沿用读者的记录。"); continue
            }
            guard (1...8).contains(update.placeIDs.count), Set(update.placeIDs).count == update.placeIDs.count else {
                issue(row + "/placeIDs", "请填写1至8个不同的已有地点ID。"); continue
            }
            let spellings = update.spellingMatches ?? []
            let spellingIDs = Set(spellings.map(\.placeID))
            guard spellings.count == spellingIDs.count, spellingIDs.isSubset(of: Set(update.placeIDs)) else {
                issue(row + "/spellingMatches", "每个拼法核对须指向本行一个不同的placeID。"); continue
            }
            let found = matches(event, evidence: event.evidence.filter(admits), places: places)
            for (offset, id) in update.placeIDs.enumerated() {
                let field = row + "/placeIDs/\(offset)"
                guard let match = found.first(where: { $0.place.id == id }), hasCoordinates(match.place) else {
                    issue(field, "这条事件的已存原文未能核对该地点，或该地点缺少已核坐标。可保留时间轴上的事件。"); continue
                }
                guard !match.ambiguous else {
                    issue(field, "原文里的“\(match.sourceName)”对应多个已存地点。请用可区分的原文依据核实；这条可先留在时间轴。"); continue
                }
                guard match.spelling else { continue }
                let path = row + "/spellingMatches"
                guard let index = spellings.firstIndex(where: { $0.placeID == id }) else {
                    issue(path, "如核实为同一地点，请为\(id)填写unitID: \(match.evidence.unitID)，sourceName: \(match.sourceName)。"); continue
                }
                if spellings[index].unitID != match.evidence.unitID {
                    issue(path + "/\(index)/unitID", "拼法出处应填写\(match.evidence.unitID)。")
                }
                if !spellings[index].sourceName.utf8.elementsEqual(match.sourceName.utf8) {
                    issue(path + "/\(index)/sourceName", "请逐字沿用原文拼法“\(match.sourceName)”。")
                }
            }
        }
        return Array(issues.prefix(24))
    }

    static func review(_ definition: CompositionDefinition, projections: [String: CompositionProjection],
                       project: BookProject, snapshot: ReadingQuerySnapshot) throws -> [String: Any]? {
        let timelines = definition.parts.filter { $0.primitive == .timeline }
        let linkedMaps = definition.parts.filter { part in
            part.primitive == .map && timelines.contains { $0.timeGroup == part.timeGroup }
        }
        guard !linkedMaps.isEmpty else { return nil }
        let maps = linkedMaps.compactMap { part -> (CompositionPart, CompositionProjection)? in
            guard let projection = projections[part.sourceID] else { return nil }
            return (part, projection)
        }
        let mapCanDrawEvents = maps.contains { $0.1.items.contains { $0.kind == "event" } }
        let visiblePlaceIDs = Set(maps.flatMap { $0.1.mapPoints.filter { $0.kind == "entityLocation" }.map(\.targetID) })
        guard mapCanDrawEvents || !visiblePlaceIDs.isEmpty else { return nil }
        let admits = try snapshot.savedEvidenceAdmitter(in: project)
        let scoped = try ReadingComponentProjection.project(snapshot, in: project)
        let places = candidates(in: scoped, admits: admits)
        let events = Dictionary(scoped.events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var proposed = [[String: Any]](), visited = Set<String>(), count = 0, needsSpellingReview = false
        for (map, projection) in maps {
            let mapPlaces = Set(projection.mapPoints.filter { $0.kind == "entityLocation" }.map(\.targetID))
            let located = Set(projection.mapPoints.filter { $0.kind == "eventLocation" }.map(\.targetID))
                .union(projection.mapAreas.map(\.eventID))
                .union((map.mapRouteProjection(in: projections) ?? projection).mapRoutes.compactMap(\.eventID))
            let paired = timelines.filter { $0.timeGroup == map.timeGroup }
            let items = paired.flatMap { timeline in
                ([timeline.sourceID] + (timeline.timelineTracks ?? []).map(\.sourceID)).flatMap { projections[$0]?.items ?? [] }
            }
            let mapEvents = Set(projection.items.filter { $0.kind == "event" }.compactMap(\.objectID))
            for item in items where item.kind == "event" {
                try Task.checkCancellation()
                guard item.sourceExtent != nil, let id = item.objectID, !located.contains(id), let event = events[id],
                      !visited.contains(id), mapPlaces.isDisjoint(with: event.placeIDs),
                      !KnowledgeUserEditsRuntime.locked("placeIDs", id: id, kind: .event, in: project) else { continue }
                let evidence = item.evidence.filter(admits)
                guard !evidence.isEmpty else { continue }
                let matches = matches(event, evidence: evidence, places: places).filter {
                    hasCoordinates($0.place) && (mapEvents.contains(id) || mapPlaces.contains($0.place.id))
                }
                guard !matches.isEmpty else { continue }
                // Other maps in the same workbench may already represent
                // this event. Keep review focused on missing navigation.
                if maps.contains(where: { part, state in
                    part.timeGroup == map.timeGroup && (state.mapPoints.contains { $0.targetID == id || event.placeIDs.contains($0.targetID) }
                        || state.mapAreas.contains { $0.eventID == id }
                        || (part.mapRouteProjection(in: projections) ?? state).mapRoutes.contains { $0.eventID == id })
                }) { continue }
                visited.insert(id)
                count += 1
                guard proposed.count < 6 else { continue }
                let shown = matches.prefix(4)
                needsSpellingReview = needsSpellingReview || shown.contains { $0.spelling && !$0.ambiguous }
                proposed.append(["eventID": id, "event": String(item.title.prefix(60)), "field": "placeIDs",
                    "places": shown.map(\.receipt), "placeCount": matches.count,
                    "sourceUnitIDs": Array(Set(evidence.map(\.unitID)).sorted().prefix(3))])
            }
        }
        guard !proposed.isEmpty else { return nil }
        return ["count": count, "partial": count > proposed.count, "events": proposed, "needsSpellingReview": needsSpellingReview,
            "repairTool": "knowledge_changes_propose",
            "repairPath": "/batch/knowledge/eventPlaceLinks",
            "message": "地图和时间轴已保存。核对原文后只用eventPlaceLinks补关联并走审阅。possibleSpelling不是已证实别名：结合短句核对确为同地，再填spellingMatches。ambiguous说明原文不能区分同名地点，请先留在时间轴。原文、时间和布局均沿用。"]
    }
}
