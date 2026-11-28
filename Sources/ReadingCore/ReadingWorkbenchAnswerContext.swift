import Foundation

/// Navigation from a saved answer returns to its existing renderer and exact
/// source scope. No coordinates, facts or tool operations come from Markdown.
public struct ReadingAnswerEventNavigation: Codable, Sendable {
    public let rendererID: String
    public let source: ReadingComponentSourceBookmark
    public let eventIDs: [String]
    public var timelineEventIDs: [String]? = nil
    public var dateLabels: [String: String]? = nil
    public var eventPanels: [String: String]? = nil
    public var eventTimelineParts: [String: String]? = nil
}

public struct ReadingAnswerWorkbenchNavigation: Codable, Sendable {
    private enum Presentation: String, Codable, Sendable {
        case standard, background, appendedScope
    }

    public let rendererID: String
    public let source: ReadingComponentSourceBookmark
    private var presentation: Presentation?

    init(rendererID: String, snapshot: ReadingQuerySnapshot, context: ReadingContext?) throws {
        self.rendererID = rendererID
        self.source = try ReadingComponentSourceBookmark(snapshot: snapshot, context: context)
    }

    func link(answerID: String) -> String? {
        var url = URLComponents()
        url.scheme = "readingbook"; url.host = "book"; url.path = "/\(source.bookID)/workbench/\(rendererID)"
        url.queryItems = [.init(name: "answer", value: answerID)]
        return url.string
    }

    private func footer(answerID: String, presentation: Presentation) -> String? {
        guard let link = link(answerID: answerID) else { return nil }
        let destination = link.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        switch presentation {
        case .standard: return "\n\n[打开工作台](\(destination))"
        case .background: return "\n\n已保存工作台 · [打开](\(destination))"
        case .appendedScope: return "\n\n[在同一工作台查看本次整理范围](\(destination))"
        }
    }

    func attach(to message: inout ChatMessage, savedInBackground: Bool) {
        attach(to: &message, presentation: savedInBackground ? .background : .standard)
    }

    private func attach(to message: inout ChatMessage, presentation: Presentation) {
        guard let footer = footer(answerID: message.id, presentation: presentation) else { return }
        var navigation = self
        navigation.presentation = presentation
        message.pendingWorkbench = navigation
        message.content += footer
    }

    public func isBackgroundResult(in message: ChatMessage) -> Bool {
        if let presentation { return presentation == .background }
        // Earlier answers recorded their origin in the footer added on save.
        return footer(answerID: message.id, presentation: .background).map(message.content.hasSuffix) == true
    }

    /// Offer a reader-controlled scope change when this turn added records
    /// beyond the source window of the same workbench.
    public static func attachAppendedScope(to message: inout ChatMessage, rendererID: String,
                                          previous: ReadingQuerySnapshot, snapshot: ReadingQuerySnapshot,
                                          context: ReadingContext?, grantID: String, in book: BookProject) {
        guard message.pendingWorkbench == nil,
              previous.bookID == book.id, snapshot.bookID == book.id,
              previous.sourceHash == book.sourceHash, snapshot.sourceHash == book.sourceHash,
              Set(previous.unitIDs).isStrictSubset(of: Set(snapshot.unitIDs)),
              book.views.contains(where: { $0.id == rendererID && $0.composition != nil }) else { return }
        let receipts = (book.controlledChanges?.receipts ?? []).filter {
            $0.grantID == grantID && $0.originBookID == book.id && $0.undoneAt == nil
        }
        let created = receipts.flatMap(\.patches).filter { $0.before == nil && $0.after != nil }
        func isNewlyVisible(_ evidence: [Evidence]) -> Bool {
            evidence.contains(where: snapshot.admits) && !evidence.contains(where: previous.admits)
        }
        let events = Set(created.filter { $0.collection == .events }.map(\.id))
        let entities = Set(created.filter { $0.collection == .entities }.map(\.id))
        let relations = Set(created.filter { $0.collection == .relations }.map(\.id))
        guard book.events.contains(where: { events.contains($0.id) && isNewlyVisible($0.evidence) })
                || book.entities.contains(where: { entities.contains($0.id) && isNewlyVisible($0.evidence) })
                || book.relations.contains(where: { relations.contains($0.id) && isNewlyVisible($0.evidence) }),
              let navigation = try? Self(rendererID: rendererID, snapshot: snapshot, context: context) else { return }
        navigation.attach(to: &message, presentation: .appendedScope)
    }

    func removingAttachedFooter(from message: ChatMessage) -> String {
        for presentation in presentation.map({ [$0] }) ?? [.background, .standard] {
            if let footer = footer(answerID: message.id, presentation: presentation), message.content.hasSuffix(footer) {
                return String(message.content.dropLast(footer.count))
            }
        }
        return message.content
    }
}

struct ReadingConfirmedEventLink {
    let rendererID: String
    let id: String
    let title: String
    var timelineOnly = false
    var dateLabel: String? = nil
    var timelinePartID: String? = nil
}

enum ReadingOpenCardQuestion {
    case area, event

    private static let compared = try! NSRegularExpression(pattern: #"(?i)比较|比較|对比|對比|对照|對照|\b(?:compare|contrast)\b"#)
    private static let areaReference = try! NSRegularExpression(pattern:
        #"(?i)(?:[这這此](?:[张張个個片])?|(?:当前|當前|目前|刚|剛)?(?:打开|打開|点开|點開|展[开開])的|(?:当前|當前|目前)的?)\s*(?:地图|地圖)?(?:範圍|范围)(?:卡|示意)|[这這]片(?:範圍|范围)|\b(?:this|(?:the\s+)?(?:current|open|opened))\s+(?:(?:map\s+)?area\s+card|map\s+area|area\s+outline)\b"#)
    private static let eventReference = try! NSRegularExpression(pattern:
        #"(?i)(?:[这這此](?:[张張个個条條])?|(?:当前|當前|目前|刚|剛)?(?:打开|打開|点开|點開|展[开開])的|(?:当前|當前|目前)的?)\s*(?:事件(?:详情|詳情)卡?|事件卡)|\b(?:this|(?:the\s+)?(?:current|open|opened))\s+event\s+(?:card|details)\b"#)

    static func match(_ question: String) -> Self? {
        let range = NSRange(question.startIndex..., in: question)
        guard compared.firstMatch(in: question, range: range) == nil else { return nil }
        let area = areaReference.firstMatch(in: question, range: range) != nil
        let event = eventReference.firstMatch(in: question, range: range) != nil
        if area == event { return nil }
        return area ? .area : .event
    }
}

struct ReadingWorkbenchAnswerContext {
    let rendererID: String
    let stages: Set<String>
    let stageTitles: [String: String]
    var dateLabels: [String: String] = [:]
    let text: String
    let hasMapObservation: Bool
    let mapCardObservation: ReadingMapCardObservation?
    let timelineObservation: ReadingTimelineObservation?
    var sourcePanelBrief: [String] = []
    var graphBrief: [String] = []
    var graphCards: [ReadingWorkbenchCard] = []
    var graphTargets: [String: ReadingAnswerGraphTarget] = [:]
    var routeTargets: [String: ReadingAnswerRouteTarget] = [:]
    var focusedRouteLinkID: String?
    var focusedMapRoute = false
    var selectedRelationOnly = false
    var initialMapEvidenceCards: [ReadingWorkbenchCard]? = nil
    var mapCards: [ReadingWorkbenchCard] { initialMapEvidenceCards ?? mapCardObservation?.cards ?? [] }

    func openCard(for question: ReadingOpenCardQuestion?) -> ReadingWorkbenchCard? {
        switch question {
        case .area:
            guard let mapCardObservation, !mapCardObservation.detailsPartial else { return nil }
            let areas = mapCardObservation.cards.filter { if case .map(.area) = $0.reference { return true }; return false }
            return areas.count == 1 ? areas.first : nil
        case .event:
            guard let timelineObservation, timelineObservation.eventCardCount == 1 else { return nil }
            return timelineObservation.eventCards.first
        case nil:
            return nil
        }
    }

    func bounded(to maximumBytes: Int) -> Self? {
        if text.utf8.count <= maximumBytes { return self }
        let essentials = sourcePanelBrief + (timelineObservation?.brief ?? [])
        let withGraph = (essentials + graphBrief).joined(separator: "\n")
        let keepGraph = withGraph.utf8.count <= maximumBytes
        let focus = keepGraph ? withGraph : essentials.joined(separator: "\n")
        guard !focus.isEmpty, focus.utf8.count <= maximumBytes else { return nil }
        return .init(rendererID: rendererID, stages: stages, stageTitles: stageTitles, dateLabels: dateLabels, text: focus,
                     hasMapObservation: false, mapCardObservation: nil, timelineObservation: timelineObservation,
                     sourcePanelBrief: sourcePanelBrief, graphBrief: keepGraph ? graphBrief : [], graphCards: keepGraph ? graphCards : [],
                     graphTargets: keepGraph ? graphTargets : [:],
                     selectedRelationOnly: keepGraph && selectedRelationOnly)
    }

    static func bindLinks(in message: inout ChatMessage, snapshot: ReadingQuerySnapshot, context: ReadingContext?,
                          observed: Self?, confirmed: ReadingConfirmedEventLink?, edited: ReadingEditedWorkbenchReply? = nil) {
        let rendererID = confirmed?.rendererID ?? edited?.rendererID ?? observed?.rendererID
        let sameRenderer = observed.flatMap { $0.rendererID == rendererID ? $0 : nil }
        let publishedEdit = edited.flatMap { $0.rendererID == rendererID ? $0 : nil }
        var stages = sameRenderer?.stages ?? []
        if let publishedEdit { stages.formUnion(publishedEdit.eventPanels.keys) }
        var dateLabels = sameRenderer?.dateLabels ?? [:]
        if let confirmed {
            stages.insert(confirmed.id)
            dateLabels[confirmed.id] = confirmed.dateLabel ?? dateLabels[confirmed.id]
        }
        let source = stages.isEmpty && dateLabels.isEmpty ? nil : try? ReadingComponentSourceBookmark(snapshot: snapshot, context: context)
        var linkedIDs = Set<String>()
        var linkedDates: [String: String] = [:]
        let messageID = message.id
        func url(_ type: String, _ id: String) -> String? {
            var url = URLComponents()
            url.scheme = "readingbook"; url.host = "book"; url.path = "/\(snapshot.bookID)/\(type)/\(id)"
            url.queryItems = [URLQueryItem(name: "answer", value: messageID)]
            return url.string
        }
        func destination(_ id: String) -> String? {
            guard source != nil, stages.contains(id), linkedIDs.count < 64 || linkedIDs.contains(id),
                  let destination = url("event", id) else { return nil }
            linkedIDs.insert(id)
            return destination
        }
        let titles = (sameRenderer?.stageTitles ?? [:]).merging(publishedEdit?.eventTitles ?? [:]) { actual, _ in actual }
        message.content = MarkdownReferenceLinks.bindAnswerEventLinks(message.content, titles: titles,
            dateDestination: { id in
                guard source != nil, let label = dateLabels[id], linkedDates.count < 64 || linkedDates[id] != nil,
                      let destination = url("date", id) else { return nil }
                linkedDates[id] = label
                return (label, destination)
            }, editedTitles: publishedEdit?.eventTitles ?? [:], displayNames: edited?.displayNames ?? [:],
            originalForEvent: publishedEdit.map { reply in { reply.originals[$0]?.markdown } }, destination: destination)
        if let confirmed, source != nil, !linkedIDs.contains(confirmed.id), linkedIDs.count < 64, let url = url("event", confirmed.id) {
            let inline = MarkdownReferenceLinks.bindFirstEventTitle(message.content, title: confirmed.title, destination: url)
            if inline != message.content {
                message.content = inline
                linkedIDs.insert(confirmed.id)
            } else if linkedDates[confirmed.id] == nil {
                let title = confirmed.title.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
                message.content += "\n\n[\(title)](\(url))"
                linkedIDs.insert(confirmed.id)
            }
        }
        if let source, let rendererID, !linkedIDs.isEmpty || !linkedDates.isEmpty {
            let timelineIDs = confirmed.flatMap { $0.timelineOnly && linkedIDs.contains($0.id) ? [$0.id] : nil }
            let panels = publishedEdit?.eventPanels.filter { linkedIDs.contains($0.key) && $0.key != confirmed?.id }
            let timelines = confirmed.flatMap { event in
                event.timelinePartID.flatMap { partID in
                    linkedIDs.contains(event.id) || linkedDates[event.id] != nil ? [event.id: partID] : nil
                }
            }
            message.eventNavigation = .init(rendererID: rendererID, source: source, eventIDs: linkedIDs.sorted(),
                timelineEventIDs: timelineIDs, dateLabels: linkedDates.isEmpty ? nil : linkedDates,
                eventPanels: panels?.isEmpty == false ? panels : nil, eventTimelineParts: timelines)
        }
    }
}

struct ReadingWorkbenchCard: Equatable {
    enum Reference: Hashable {
        case map(ReadingWorkbenchContents.OpenMapCard)
        case event(String)
        case connection(String)
    }

    let partID: String
    let title: String
    let reference: Reference
    let summary: String
    let sources: [ReadingEvidenceDestination]
    var isPartial = false

    var evidence: [Evidence] { sources.map(\.evidence) }
    var panel: String { "「\(title)」(partID: \(partID))" }
    var quoteLimit: Int {
        if case .event = reference { return 1_200 }
        return 220
    }
}

extension ReadingWorkbenchCard {
    init(partID: String, title: String, reference: Reference, summary: String, evidence: [Evidence], isPartial: Bool = false) {
        self.init(partID: partID, title: title, reference: reference, summary: summary,
                  sources: evidence.map(ReadingEvidenceDestination.quotation), isPartial: isPartial)
    }
}

struct ReadingMapCardObservation: Equatable {
    let rendererID: String
    let openCount: Int
    let cards: [ReadingWorkbenchCard]

    var detailsPartial: Bool { cards.count < openCount }
    var status: String { openCount == 0 ? "closed" : "open" }

    var brief: [String] {
        guard openCount > 0 else { return ["提问时没有展开路线或范围卡。"] }
        var lines = cards.map { "提问时展开的地图卡\($0.panel)\n\($0.summary)" }
        if detailsPartial { lines.append("提问时仍有地图卡展开，部分详情在本轮范围内不可读或未列出。") }
        return lines
    }
}

extension ReadingQuerySession {
    var confirmedAnswerEvent: ReadingConfirmedEventLink? {
        let receipt = hostReceipts.reversed().lazy.compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }.first { $0["tool"] as? String == "view_show_event" }
        guard let receipt, receipt["complete"] as? Bool == true, receipt["observed"] as? Bool == true,
              let rendererID = receipt["rendererID"] as? String, rendererID == workspace?.rendererID,
              let goal = receipt["goal"] as? [String: Any], let id = goal["eventID"] as? String,
              MarkdownReferenceLinks.isAnswerEventID(id),
              let context = receipt["eventContext"] as? [String: Any],
              let event = context["event"] as? [String: Any], event["id"] as? String == id,
              let name = event["name"] as? String else { return nil }
        let title = Self.workbenchLabel(name, limit: 200)
        let dateLabel = (goal["dateLabel"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return title.isEmpty ? nil : .init(rendererID: rendererID, id: id, title: title,
            timelineOnly: goal["target"] as? String == "timeline", dateLabel: dateLabel,
            timelinePartID: (receipt["timelinePartID"] as? String).flatMap { CompositionRuntime.validIdentifier($0) ? $0 : nil })
    }

    func readyMapViewport(rendererID: String, partID: String) -> ReadingMapViewport? {
        guard let workspace, workspace.bookID == snapshot.bookID, workspace.sourceHash == snapshot.sourceHash,
              workspace.rendererID == rendererID, workspace.observationStatus == .ready else { return nil }
        return workspace.mapViewports?.first { $0.partID == partID && $0.isValid }
    }

    func workbenchAnswerContext(_ contents: ReadingWorkbenchContents, arrowFocus: ReadingGraphQuestion.Focus? = nil,
                                comparisonQuestion: String? = nil) throws -> ReadingWorkbenchAnswerContext? {
        guard let workspace, workspace.bookID == snapshot.bookID, workspace.sourceHash == snapshot.sourceHash,
              contents.bookID == snapshot.bookID, contents.sourceHash == snapshot.sourceHash,
              contents.rendererID == workspace.rendererID, contents.parts.count <= 32 else { return nil }
        let maps = contents.parts.filter { $0.primitive == .map }
        let hasGraph = contents.parts.contains { $0.primitive == .relations }
        guard !maps.isEmpty || hasGraph || contents.observesReadingFocus || !contents.sourceExcerptTitles.isEmpty,
              let project, let scoped = scopedKnowledgeProject() else { return nil }
        let focusesMap = arrowFocus == .map && !maps.isEmpty
        let graph = focusesMap ? ReadingGraphObservation() : try observeGraphs(contents, scoped: scoped, selectedOnly: arrowFocus == .graph,
                                                                               comparisonQuestion: comparisonQuestion)
        if graph.focused {
            return .init(rendererID: contents.rendererID, stages: [], stageTitles: [:], text: graph.brief.joined(separator: "\n"),
                         hasMapObservation: false, mapCardObservation: nil, timelineObservation: nil,
                         graphBrief: graph.brief, graphCards: graph.cards, graphTargets: graph.targets, selectedRelationOnly: true)
        }
        let allowed = Set(snapshot.unitIDs), boundary = KnowledgeReadBoundary(allowedUnitIDs: allowed)
        let labelUnits = project.units.filter { allowed.contains($0.id) }
        let routeVersions = try workbenchRoutes(maps.flatMap(\.records), in: scoped, boundary: boundary)
        let mapCardObservation = try observeMapCards(contents, scoped: scoped, boundary: boundary, routeVersions: routeVersions)
        let mapRoute = focusesMap ? mapCardObservation?.cards.first(where: { card in
            guard case .map(.route(_, let version)) = card.reference else { return false }
            if case .mapRoute(_, let selectedVersion) = contents.mostRecentArrow { return version == selectedVersion }
            return mapCardObservation?.cards.count == 1
        }) : nil
        let cardObservation = mapRoute.map { ReadingMapCardObservation(rendererID: contents.rendererID, openCount: 1, cards: [$0]) } ?? mapCardObservation
        if let mapRoute, case .map(.route(let relationID, let version)) = mapRoute.reference,
           let route = routeVersions.first(where: { $0.id == version && $0.relationID == relationID }),
           let map = maps.first(where: { part in
               (contents.mostRecentArrow == nil || contents.mostRecentArrow == .mapRoute(partID: part.id, versionID: version))
                   && part.records.contains { if case .route(let id, _, let exact) = $0 { return id == relationID && exact == version }; return false }
           }), let target = ReadingAnswerRouteTarget.make(partID: map.id, route: route) {
            let viewport = readyMapViewport(rendererID: contents.rendererID, partID: map.id)
            let coverage = map.routeCoverage(relationID, in: viewport)
            if coverage != .notDrawn {
                let brief = "本题指向点开的地图路线。\n\(mapRoute.summary)\n画面：\(coverage.label)｜路线链接ID: \(target.key)"
                return .init(rendererID: contents.rendererID, stages: [], stageTitles: [:], text: brief,
                             hasMapObservation: viewport != nil,
                             mapCardObservation: mapCardObservation, timelineObservation: nil,
                             routeTargets: [target.key: target], focusedRouteLinkID: target.key, focusedMapRoute: true,
                             initialMapEvidenceCards: [mapRoute])
            }
        }
        let timelineObservation = try observeTimeline(contents, scoped: scoped, boundary: boundary, labels: labelUnits)
        guard !maps.isEmpty || timelineObservation != nil || !contents.sourceExcerptTitles.isEmpty || !graph.brief.isEmpty else { return nil }
        let groupObjects = try workspace.mapViewports?.contains(where: { $0.openGroupMarkers != nil }) == true
            ? TemporalKnowledgeRuntime.objectIDs(in: scoped, boundary: boundary) : []
        var mapLines: [String] = mapRoute.map { ["本题指向点开的地图路线。\n" + $0.summary] } ?? []
        var routeTargets: [String: ReadingAnswerRouteTarget] = [:]
        var routeCount = 0
        var hasMapObservation = false
        for map in maps.prefix(4) {
            try Task.checkCancellation()
            var seen = Set<String>()
            let available = map.records.compactMap { record -> (route: SpatialRoute, exact: Bool)? in
                guard case .route(let id, _, let version) = record,
                      let route = routeVersions.first(where: { $0.relationID == id && (version == nil || $0.id == version) }),
                      seen.insert(route.id).inserted else { return nil }
                return (route, version != nil)
            }
            let shown = available.prefix(max(0, 20 - routeCount))
            routeCount += shown.count
            let incomplete = map.partial || available.count != map.records.filter { $0.category == "route" }.count || shown.count != available.count
            let viewport = readyMapViewport(rendererID: contents.rendererID, partID: map.id)
            let framing = viewport?.framing
                .map { $0 == .local ? "，局部视角" : "，全览视角" } ?? ""
            let readableRouteIDs = Set(available.map { $0.route.relationID })
            mapLines.append("「\(Self.workbenchLabel(map.title, limit: 40))」\(framing)")
            if viewport != nil, let group = map.timeGroup, let clocks = workspace.timeWindows {
                let label = clocks.first { $0.groupID == group }.map { clock -> String in
                    let axis = TemporalAxis(clock.axis)
                    guard clock.isValid, axis.window(from: clock.from, to: clock.to) != nil else { return "尚未核实" }
                    return Self.workbenchLabel(clock.rangeLabel(units: labelUnits), limit: 120)
                        + "（" + Self.workbenchLabel(axis.title, limit: 72) + "）"
                } ?? "全段（沿用工作台原文范围，未加时间筛选）"
                mapLines.append("当前地图时间筛选：\(label)。")
            }
            let screen = viewport?.routeVisibility(admitting: readableRouteIDs)
            let exposed = screen.flatMap { viewport?.routesWithoutReadingPanels(among: $0.projected) }
            mapLines.append(screen?.summary ?? "未取得提问时的画面实测。")
            if let screen, let complete = screen.fullyVisible, let exposed,
               exposed.visible != screen.visible || exposed.fullyVisible != complete {
                mapLines.append("只收起伴读与进度，取景和筛选保持原样：本轮可读路线有线段可见 \(exposed.visible.count) 条，其中中心线完整可见 \(exposed.fullyVisible.count) 条。")
            }
            hasMapObservation = hasMapObservation || viewport != nil
            var openGroupRouteIDs = Set<String>()
            if let summary = viewport?.openMarkerGroupSummary(objects: groupObjects, routes: readableRouteIDs) {
                mapLines.append(summary)
                openGroupRouteIDs = Set((viewport?.openGroupMarkers ?? []).filter { $0.category == .route }.map(\.targetID))
            }
            if incomplete { mapLines.append("下列仅列出本次可读的部分路线。") }
            for (route, exact) in shown {
                let places = route.placeNames.map { Self.workbenchLabel($0, limit: 24) }
                let direction = places.count > 3 ? places.prefix(2).joined(separator: " → ") + " → … → " + (places.last ?? "") : places.joined(separator: " → ")
                let layer = map.crossRegionRouteIDs.map { $0.contains(route.relationID) ? "｜跨区绘图层" : "｜本地绘图层" } ?? ""
                let coverage = map.routeCoverage(route.relationID, in: viewport)
                var exposure = ""
                if coverage != .complete, exposed?.fullyVisible.contains(route.relationID) == true {
                    exposure = "｜收起后：中心线完整可见"
                } else if coverage == .notVisible, exposed?.visible.contains(route.relationID) == true {
                    exposure = "｜收起后：只露出一段"
                }
                let group = openGroupRouteIDs.contains(route.relationID) ? "｜属于当前展开组" : ""
                var link = ""
                if exact, workspace.observationStatus?.permitsVisibility != false, coverage != .notDrawn,
                   let target = ReadingAnswerRouteTarget.make(partID: map.id, route: route) {
                    routeTargets[target.key] = target
                    link = "｜路线链接ID: \(target.key)"
                }
                let progress = route.progress.map { "｜进程：\($0.title)" } ?? ""
                mapLines.append("- \(Self.workbenchLabel(route.title, limit: 64))｜画面：\(coverage.label)\(exposure)｜\(Self.workbenchLabel(route.kind, limit: 20))\(progress)｜\(direction)\(layer)\(group)\(link)")
            }
        }
        if maps.count > 4 { mapLines.append("还有其他地图面板，可用 workspace_content_read 查阅。") }

        let eventIDs = Set(contents.navigableEventIDs)
        let timelineIDs = Set(contents.timelineDateEventIDs)
        let navigationIDs = eventIDs.union(timelineIDs)
        var stages: [(id: String, title: String, label: String, order: Double)] = []
        var dates: [(id: String, title: String, label: String)] = []
        if !navigationIDs.isEmpty {
            let orders = Set(labelUnits.map(\.order))
            let omittedOrders = project.units.compactMap { allowed.contains($0.id) ? nil : $0.order }
            let partial = identityStubIDs()
            for event in try TemporalKnowledgeRuntime.events(in: scoped, boundary: boundary) {
                let id = event.object.id
                guard navigationIDs.contains(id), !partial.contains(id), MarkdownReferenceLinks.isAnswerEventID(id),
                      let span = ReadingEventPresentationPlan.sourceWindow(event.sourceExtent),
                      let from = Int(exactly: span.from), let to = Int(exactly: span.to), orders.contains(from), orders.contains(to),
                      !omittedOrders.contains(where: { (from...to).contains($0) }) else { continue }
                let title = Self.workbenchLabel(event.object.name, limit: 64)
                if eventIDs.contains(id) { stages.append((id, event.object.name, title, span.from)) }
                if timelineIDs.contains(id), let label = ReadingEventPresentationPlan.dateLinkLabel(event.extent) { dates.append((id, title, label)) }
            }
            stages.sort { $0.order == $1.order ? $0.id < $1.id : $0.order < $1.order }
        }
        var lines = [maps.isEmpty ? "提问时的阅读工作台画面。" : "提问时的地图画面。读眼前路线数量用有线段可见数，组内路线标记另计。下方箭头列路线资料的全程，片段能否看到起终点需另有画面证据。引用书里写的行动时附原文依据。"]
        if (hasMapObservation || timelineObservation != nil), let title = workspace.sourceScopeTitle, !title.isEmpty {
            lines.append("工作台原文范围：\(Self.workbenchLabel(title, limit: 160))。")
        }
        if let timelineObservation { lines += timelineObservation.brief }
        else if contents.observesReadingFocus { lines.append("提问时的时间轴与事件详情状态尚未核实。") }
        if !maps.isEmpty { lines += cardObservation?.brief ?? ["提问时未核实路线或范围卡是否展开。"] }
        let sourcePanels = Set(contents.rangeSourcePanelIDs).union(contents.sourceExcerptTitles.keys)
        let sourcePanelBrief = sourcePanels.sorted().prefix(7).map { id in
            let state = contents.parts.contains { $0.id == id } ? "已打开" : "已收起"
            if contents.rangeSourcePanelIDs.contains(id) {
                return "范围原文\(state)（panelID: \(id)）。用panel_present展开或收起。卡内列本范围已收录的出处，未列页可从原文阅读器翻阅。"
            }
            let title = Self.workbenchLabel(contents.sourceExcerptTitles[id] ?? "原文", limit: 60)
            return "原文面板「\(title)」\(state)（panelID: \(id)）。用panel_present展开或收起。"
        }
        if !sourcePanelBrief.isEmpty {
            lines += sourcePanelBrief
            lines.append("只开合已经列出的面板时直接用panel_present；无需先查组件目录、原文或时间轴。")
        }
        lines += graph.brief
        lines += mapLines
        var stageTitles: [String: String] = [:]
        if !stages.isEmpty {
            let groupIDs = Set((workspace.mapViewports ?? []).flatMap { $0.openGroupEventIDs ?? [] })
            let group = stages.filter { groupIDs.contains($0.id) }
            let shownGroup = group.prefix(12)
            let shownIDs = Set(shownGroup.map(\.id))
            let others = stages.filter { !shownIDs.contains($0.id) }
            let listedIDs = shownIDs.union(others.prefix(24).map(\.id))
            stageTitles = Dictionary(grouping: stages, by: \.title).compactMapValues { entries in
                guard entries.count == 1, let entry = entries.first, entry.title == entry.label, listedIDs.contains(entry.id) else { return nil }
                return entry.id
            }
            lines.append("用下列实际事件 ID 写点击链接 [阶段名](event:对应ID)。原文依据另用[unit:ID]。")
            if !shownGroup.isEmpty {
                lines.append("提问时展开的标记组关联的可定位事件")
                lines += shownGroup.map { "- \($0.label)｜\($0.id)" }
            }
            if !others.isEmpty {
                lines.append("其余可定位事件")
                lines += others.prefix(24).map { "- \($0.label)｜\($0.id)" }
                if others.count > 24 { lines.append("更多阶段可按需读时间轴。") }
            }
        }
        if !dates.isEmpty {
            dates.sort { $0.id < $1.id }
            dates = Array(dates.prefix(32))
            lines.append("回答提到下列已存日期时，日期本身写成 [日期](date:对应事件ID)，点日期可看时间轴及推测依据。软件会在链接内标明推测，用自然语言说明两端依据。出处仍用[unit:ID]。")
            lines += dates.map { "- \($0.title)｜\($0.label)｜\($0.id)" }
        }
        return .init(rendererID: contents.rendererID, stages: Set(stages.map(\.id)), stageTitles: stageTitles,
                     dateLabels: Dictionary(uniqueKeysWithValues: dates.map { ($0.id, $0.label) }),
                     text: lines.joined(separator: "\n"), hasMapObservation: hasMapObservation,
                     mapCardObservation: cardObservation, timelineObservation: timelineObservation,
                     sourcePanelBrief: sourcePanelBrief, graphBrief: graph.brief, graphCards: graph.cards,
                     graphTargets: graph.targets, routeTargets: routeTargets,
                     focusedMapRoute: mapRoute != nil)
    }

    func observeMapCards(_ contents: ReadingWorkbenchContents, scoped: BookProject, boundary: KnowledgeReadBoundary,
                         routeVersions: [SpatialRoute]? = nil) throws -> ReadingMapCardObservation? {
        guard let workspace, workspace.bookID == snapshot.bookID, workspace.sourceHash == snapshot.sourceHash,
              contents.bookID == workspace.bookID, contents.sourceHash == workspace.sourceHash,
              contents.rendererID == workspace.rendererID, contents.parts.count <= 32,
              workspace.observationStatus?.permitsVisibility != false else { return nil }
        let maps = contents.parts.filter { $0.primitive == .map }
        guard !maps.isEmpty else { return nil }
        let parts = contents.parts.filter { $0.primitive == .objectDetail && $0.openMapCard != nil }
        guard !parts.isEmpty else { return .init(rendererID: contents.rendererID, openCount: 0, cards: []) }
        let cards = try openedMapCards(Array(parts.prefix(4)), maps: maps, routeVersions: routeVersions, scoped: scoped, boundary: boundary)
        return .init(rendererID: contents.rendererID, openCount: parts.count, cards: cards)
    }

    private func plottedRouteIDs(_ maps: [ReadingWorkbenchContents.Part]) -> Set<String> {
        Set(maps.flatMap { map in map.records.compactMap { record -> String? in
            if case .route(let id, _, _) = record { return id }
            return nil
        } })
    }

    private func openedMapCards(_ parts: [ReadingWorkbenchContents.Part], maps: [ReadingWorkbenchContents.Part],
                                routeVersions: [SpatialRoute]?, scoped: BookProject,
                                boundary: KnowledgeReadBoundary) throws -> [ReadingWorkbenchCard] {
        func openRoutes() throws -> [SpatialRoute] {
            let plotted = plottedRouteIDs(maps)
            let references = parts.compactMap { part -> ReadingWorkbenchContents.Record? in
                if case .route(let id, let version) = part.openMapCard, plotted.contains(id) { return .route(id, .unknown, versionID: version) }
                return nil
            }
            return try workbenchRoutes(references, in: scoped, boundary: boundary)
        }
        let routes = try routeVersions ?? openRoutes()
        let plottedAreas = Set(maps.flatMap { $0.records.compactMap { record -> String? in
            if case .area(let id, _) = record { return id }
            return nil
        } })
        let areaIDs = Set(parts.compactMap { part -> String? in
            if case .area(let id) = part.openMapCard, plottedAreas.contains(id) { return id }
            return nil
        })
        let areas = areaIDs.isEmpty ? [] : try SpatialKnowledgeRuntime.areas(in: scoped, boundary: boundary, eventIDs: areaIDs)
        return parts.compactMap { part in
            guard let reference = part.openMapCard else { return nil }
            let title = Self.workbenchLabel(part.title, limit: 50)
            switch reference {
            case .route(let relationID, let versionID):
                guard let route = routes.first(where: { $0.relationID == relationID && $0.id == versionID }) else { return nil }
                let direction = route.placeNames.prefix(8).map { Self.workbenchLabel($0, limit: 24) }.joined(separator: " → ")
                let basis = route.assertion == .explicit ? "原文记载的行动" : "依据原文推断的行动"
                let name = Self.workbenchLabel(route.title, limit: 100)
                return .init(partID: part.id, title: title, reference: .map(reference), summary: "当前路线「\(name)」\n\(direction)｜\(basis) · 方向示意",
                             sources: route.cardSources(in: scoped))
            case .area(let eventID):
                guard let area = areas.first(where: { $0.eventID == eventID }) else { return nil }
                let places = area.placeNames.map { Self.workbenchLabel($0, limit: 24) }.joined(separator: "、")
                let name = Self.workbenchLabel(area.title, limit: 100), explanation = Self.workbenchLabel(area.explanation, limit: 220)
                return .init(partID: part.id, title: title, reference: .map(reference), summary: "当前范围「\(name)」\n\(places)｜范围示意\n\(explanation)",
                             sources: area.sourceDestinations)
            }
        }
    }

    mutating func mapCardReceipt(_ observation: ReadingMapCardObservation?, maximumBytes: Int) throws -> [String: Any]? {
        let unchanged = observation.flatMap { current in
            mapCardsAtQuestion.flatMap { start in !start.detailsPartial && !current.detailsPartial ? start == current : nil }
        }
        return try workbenchCardReceipt(observation?.cards ?? [], status: observation?.status ?? "unverified",
            detailsPartial: observation?.detailsPartial ?? false, unchanged: unchanged, maximumBytes: maximumBytes)
    }

    mutating func workbenchCardReceipt(_ opened: [ReadingWorkbenchCard], status: String, detailsPartial: Bool,
                                      unchanged: Bool? = nil, maximumBytes: Int) throws -> [String: Any]? {
        var result: [String: Any] = ["status": status]
        guard try json(result).utf8.count <= maximumBytes else { return nil }
        guard status != "unverified" else { return result }
        result["detailsPartial"] = detailsPartial
        result["unchangedFromQuestion"] = unchanged
        var cards: [[String: Any]] = []
        var supplied: [ReadingWorkbenchCard.Reference: Set<ReadingEvidenceDestination>] = [:]
        var quoteOffers: [String: ReadingAnswerQuote] = [:]
        var limited = detailsPartial
        for card in opened {
            var row: [String: Any] = ["partID": card.partID, "title": card.title, "summary": card.summary]
            if case .event(let id) = card.reference { row["eventID"] = id }
            func fits(_ row: [String: Any]) throws -> Bool {
                var candidate = result
                candidate["cards"] = cards + [row]
                return try json(candidate).utf8.count + 1 <= maximumBytes
            }
            guard try fits(row) else { limited = true; break }
            var excerpts: [[String: Any]] = []
            for (index, reference) in card.sources.prefix(6).enumerated() {
                guard let passage = workbenchCardPassage(reference, limit: card.quoteLimit) else { limited = true; continue }
                let evidence = passage.source.evidence
                let alreadyProvided = suppliedWorkbenchCardPassages[card.reference]?.contains(passage.source) == true && sourceExcerpts.contains {
                    $0.0 == evidence.unitID && SourceTextLiteral.contains(evidence.quote, in: $0.1)
                }
                var excerpt: [String: Any] = ["number": index + 1, "unitID": evidence.unitID, "locator": passage.locator,
                    "citation": "[unit:\(evidence.unitID)]"]
                if alreadyProvided { excerpt["alreadyProvided"] = true }
                else { excerpt["quote"] = evidence.quote }
                let offer = try workbenchQuoteOffer(for: passage.source, locator: passage.locator)
                if let offer, !alreadyProvided || admittedAnswerQuote(offer.id) != nil {
                    excerpt["answerQuote"] = "[quote:\(offer.id)]"
                }
                var candidate = row
                candidate["sources"] = excerpts + [excerpt]
                guard try fits(candidate) else { limited = true; break }
                if !alreadyProvided { supplied[card.reference, default: []].insert(passage.source) }
                if let offer, excerpt["answerQuote"] != nil { quoteOffers[offer.id] = offer.quote }
                excerpts.append(excerpt)
                row = candidate
            }
            limited = limited || card.sources.count > 6
            cards.append(row)
        }
        result["detailsPartial"] = limited
        if !cards.isEmpty { result["cards"] = cards }
        guard try json(result).utf8.count <= maximumBytes else { return ["status": status] }
        for (card, passages) in supplied { suppliedWorkbenchCardPassages[card, default: []].formUnion(passages) }
        answerQuoteReferences.merge(quoteOffers) { _, exact in exact }
        return result
    }

    static func workbenchLabel(_ value: String, limit: Int) -> String {
        String(value.prefix(limit)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
