import Foundation

/// Timeline lists are open panels. The selected event and applied time window
/// can outlive a list, and each belongs to its renderer's own linked group.
struct ReadingTimelineObservation: Equatable {
    struct Row: Equatable {
        let id: String
        let title: String
        let pages: String?
        let time: String?
        var timePosition: String? = nil
        var timePrecision: TemporalPrecision? = nil
        var inferredKind: TemporalExtentKind? = nil

        var label: String {
            [title, pages, timePosition, time, "eventID: " + id].compactMap { $0 }.joined(separator: "｜")
        }
    }

    struct List: Equatable {
        let phaseID: String?
        let title: String?
        let rows: [Row]
        let partial: Bool
    }

    struct Panel: Equatable {
        let id: String
        let title: String
        let axis: String?
        let filter: String?
        let selection: [Row]
        let selectionPartial: Bool
        let list: List?
        let intervals: [TimelineRangeAnnotation]?
    }

    let rendererID: String
    let panels: [Panel]
    let panelsPartial: Bool
    let eventCardCount: Int
    let eventCards: [ReadingWorkbenchCard]

    var eventCardsPartial: Bool { eventCardCount > eventCards.count || eventCards.contains(where: \.isPartial) }

    var timelineBrief: [String] {
        guard !panels.isEmpty else { return ["没有展开时间轴或它的阶段、事件清单。"] }
        var lines: [String] = []
        for panel in panels {
            let axis = panel.axis.map { "｜" + $0 } ?? ""
            lines.append("时间轴「\(panel.title)」\(axis) (partID: \(panel.id))")
            lines.append(panel.filter.map { "当前时间筛选：\($0)。" } ?? "未加时间筛选，沿用工作台范围。")
            if let list = panel.list {
                let kind = list.phaseID == nil ? "事件清单" : "阶段清单"
                lines.append("已展开\(kind)" + (list.title.map { "「\($0)」" } ?? "") + "。下列按这个清单的显示顺序。")
                lines += list.rows.map { "- " + $0.label }
                if list.partial { lines.append("用 workspace_content_read 的 timeline_events 继续读取这份清单内可读的其余记录。") }
            } else {
                lines.append("没有展开阶段清单或事件清单，无需读取 timeline_events。")
            }
            if let intervals = panel.intervals {
                lines.append("已展开区间清单（画面 \(intervals.count) 项）。用 workspace_content_read 的 timeline_intervals 读取其中本轮可读的条目。")
            } else {
                lines.append("没有展开区间清单，无需读取 timeline_intervals。")
            }
            if panel.selection.isEmpty && !panel.selectionPartial { lines.append("这条时间轴没有选中事件。") }
            else {
                lines += panel.selection.map { "时间轴选中｜" + $0.label }
                if panel.selectionPartial { lines.append("部分选中事件不可读或未列出。") }
            }
        }
        if panelsPartial { lines.append("还有其他时间轴，可按需查对应面板。") }
        return lines
    }

    var brief: [String] {
        var lines = ["提问时的时间轴与事件详情"] + timelineBrief
        if eventCardCount == 0 { lines.append("没有展开事件详情卡。") }
        for card in eventCards { lines.append("已展开事件详情\(card.panel)\n\(card.summary)") }
        if eventCardsPartial { lines.append("展开的事件详情含本轮不可读或未列出的部分。") }
        return lines
    }
}

extension ReadingQuerySession {
    private func canObserveTimeline(_ contents: ReadingWorkbenchContents) -> Bool {
        guard contents.observesReadingFocus, let workspace, workspace.bookID == snapshot.bookID,
              workspace.sourceHash == snapshot.sourceHash, contents.bookID == workspace.bookID, contents.sourceHash == workspace.sourceHash,
              contents.rendererID == workspace.rendererID, contents.parts.count <= 32 else { return false }
        return workspace.observationStatus?.permitsVisibility != false
    }

    private func timelineRow(_ event: TemporalEventSnapshot, axis: TemporalAxis?,
                             anchors: [String: SourceAnchor], units: [String: SourceUnit]) -> ReadingTimelineObservation.Row {
        let proof = event.object.evidence + event.object.sourceAnchorIDs.compactMap { anchors[$0] }.map { Evidence(unitID: $0.unitID, quote: $0.quote) }
        let source = proof.filter(snapshot.admits).compactMap { units[$0.unitID] }
        let pages = Set(source.compactMap(\.page)).sorted()
        let pageLabel: String?
        if let first = pages.first, let last = pages.last, first < last, last - first < 1_000, pages.count == last - first + 1 {
            pageLabel = "第\(first)–\(last)页"
        } else if !pages.isEmpty {
            pageLabel = pages.prefix(6).map { "第\($0)页" }.joined(separator: "、") + (pages.count > 6 ? "等" : "")
        } else { pageLabel = source.first.map { Self.workbenchLabel($0.locator, limit: 64) } }
        let time = Self.workbenchLabel(event.extent.sourceText, limit: 60)
        let inferred = event.extent.isInferredDate
        var row = ReadingTimelineObservation.Row(id: event.object.id, title: Self.workbenchLabel(event.object.name, limit: 84),
            pages: pageLabel, time: inferred || event.extent.precision == .monthDay ? TemporalDatePresentation.summary(event.extent) : (time.isEmpty ? nil : time),
            inferredKind: inferred ? event.extent.kind : nil)
        if let axis, axis.calendar != nil {
            if let start = axis.value(event.extent) {
                let end = axis.value(event.extent, end: true) ?? start
                row.timePosition = start == end ? axis.label(start) : axis.label(start) + " — " + axis.label(end)
            } else { row.timePosition = "此刻度未定位" }
            row.timePrecision = event.extent.precision
        }
        return row
    }

    func observeTimeline(_ contents: ReadingWorkbenchContents, scoped: BookProject, boundary: KnowledgeReadBoundary,
                         labels: [SourceUnit]) throws -> ReadingTimelineObservation? {
        guard canObserveTimeline(contents), let workspace else { return nil }
        let panels = contents.parts.filter { $0.primitive == .timeline && $0.timelineFocus != nil }
        var detailParts = contents.parts.filter { $0.primitive == .objectDetail && $0.openEventCard != nil }
        for panel in panels {
            guard let event = panel.openEventCard,
                  !detailParts.contains(where: { $0.openEventCard == event }) else { continue }
            detailParts.append(panel)
        }
        // Put open lists ahead of idle panels when several timelines coexist.
        func isExpanded(_ part: ReadingWorkbenchContents.Part) -> Bool {
            part.timelineFocus?.openList != nil || part.timelineFocus?.openIntervals != nil
        }
        let orderedPanels = Array((panels.filter(isExpanded) + panels.filter { !isExpanded($0) }).prefix(2))
        let needed = Set(orderedPanels.flatMap { part -> [String] in
            guard let focus = part.timelineFocus else { return [] }
            return Array(focus.selectedEventIDs.prefix(4)) + Array((focus.openList?.eventIDs ?? []).prefix(8))
        } + detailParts.prefix(4).compactMap { $0.openEventCard?.eventID })
        let events = needed.isEmpty ? [] : try TemporalKnowledgeRuntime.events(in: scoped, boundary: boundary)
        let stubIDs = needed.isEmpty ? [] : identityStubIDs()
        let readable = events.filter { !stubIDs.contains($0.object.id) }
        let readableIDs = Set(readable.map(\.object.id))
        let byID = Dictionary(readable.filter { needed.contains($0.object.id) }
            .map { ($0.object.id, $0) }, uniquingKeysWith: { first, _ in first })
        let units = Dictionary(labels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let anchors = Dictionary((scoped.temporalKnowledge?.anchors ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func row(_ id: String, axis: TemporalAxis? = nil) -> ReadingTimelineObservation.Row? {
            guard let event = byID[id], MarkdownReferenceLinks.isAnswerEventID(id) else { return nil }
            return timelineRow(event, axis: axis, anchors: anchors, units: units)
        }
        let timelines = orderedPanels.compactMap { part -> ReadingTimelineObservation.Panel? in
            guard let focus = part.timelineFocus else { return nil }
            let axis = focus.axis.map(TemporalAxis.init)
            let filter = timelineFilter(part: part, axis: axis, workspace: workspace, labels: labels)
            let selection = focus.selectedEventIDs.prefix(4).compactMap { row($0, axis: axis) }
            let list = focus.openList.map { list -> ReadingTimelineObservation.List in
                let rows = list.eventIDs.prefix(8).compactMap { row($0, axis: axis) }
                let titleShared = list.eventIDs.allSatisfy(readableIDs.contains)
                let title = titleShared || list.phaseID == nil ? Self.workbenchLabel(list.title, limit: 84) : nil
                return .init(phaseID: list.phaseID, title: title, rows: rows, partial: rows.count < list.eventIDs.count || part.partial)
            }
            return .init(id: part.id, title: Self.workbenchLabel(part.title, limit: 60), axis: axis.map { Self.workbenchLabel($0.title, limit: 70) },
                         filter: filter, selection: selection, selectionPartial: selection.count < focus.selectedEventIDs.count, list: list,
                         intervals: focus.openIntervals)
        }
        let cards = detailParts.prefix(4).compactMap { part -> ReadingWorkbenchCard? in
            guard let detail = part.openEventCard else { return nil }
            let localSources = detail.outsideTimeFilter ? [] : detail.sources.filter { snapshot.admits($0.evidence) }
            if stubIDs.contains(detail.eventID), !localSources.isEmpty,
               scoped.events.contains(where: { $0.id == detail.eventID }) {
                return .init(partID: part.id, title: "事件详情", reference: .event(detail.eventID),
                    summary: "卡片已展开。下方的编号原文是这张卡在本轮范围内可读的出处。完整事件说明和其他出处需在对应原文范围内查看。",
                    sources: localSources, isPartial: true)
            }
            guard let event = byID[detail.eventID], let target = row(detail.eventID) else { return nil }
            var summary = "当前事件「\(target.title)」｜eventID: \(target.id)"
            if detail.outsideTimeFilter {
                summary += "\n卡片提示此事件不在当前时间筛选内。"
            } else {
                summary += [target.pages, target.time, Self.workbenchLabel(event.object.summary, limit: 240)].compactMap { $0 }.filter { !$0.isEmpty }
                    .map { "\n" + $0 }.joined()
            }
            return .init(partID: part.id, title: Self.workbenchLabel(part.title, limit: 60), reference: .event(detail.eventID),
                         summary: summary, sources: localSources, isPartial: !detail.outsideTimeFilter && localSources.count < detail.sources.count)
        }
        return .init(rendererID: contents.rendererID, panels: timelines, panelsPartial: orderedPanels.count < panels.count,
                     eventCardCount: detailParts.count, eventCards: cards)
    }

    func readOpenTimeline(_ contents: ReadingWorkbenchContents, kind: String, arguments: [String: Any], maximumBytes: Int,
                          scoped: BookProject, labels: [SourceUnit], boundary: KnowledgeReadBoundary) throws -> String {
        guard canObserveTimeline(contents) else {
            return try json(["ok": false, "status": "unavailable", "message": "目前没有已核实的时间轴清单。"])
        }
        guard arguments["rendererID"] as? String ?? contents.rendererID == contents.rendererID else {
            return try json(["ok": false, "status": "workspace_changed", "message": "工作台已切换，请重新查看当前面板。"])
        }
        let id = arguments["partID"] as? String
        let matching = contents.parts.filter { $0.primitive == .timeline && (id == nil || $0.id == id) }
        guard matching.count == 1, let part = matching.first, let focus = part.timelineFocus else {
            return try json(["ok": false, "status": "part_unavailable", "message": "请指定当前已展开的时间轴面板 partID。"])
        }
        let axis = focus.axis.map(TemporalAxis.init)
        let stubIDs = identityStubIDs()
        let rows: [[String: Any]]
        let expectedCount: Int
        var title: String?
        switch kind {
        case "timeline_events":
            guard let list = focus.openList else { return try timelineListClosed(focus, rendererID: contents.rendererID, partID: part.id, kind: kind) }
            let events = try TemporalKnowledgeRuntime.events(in: scoped, boundary: boundary)
            let byID = Dictionary(events.lazy.filter { !stubIDs.contains($0.object.id) }.map { ($0.object.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
            let units = Dictionary(labels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let anchors = Dictionary((scoped.temporalKnowledge?.anchors ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            expectedCount = list.eventIDs.count
            rows = list.eventIDs.compactMap { id in
                guard let event = byID[id], MarkdownReferenceLinks.isAnswerEventID(id) else { return nil }
                let row = timelineRow(event, axis: axis, anchors: anchors, units: units)
                var result: [String: Any] = ["eventID": id, "title": row.title]
                result["pages"] = row.pages
                result["recordedTime"] = row.time
                result["axisPosition"] = row.timePosition
                result["timePrecision"] = row.timePrecision?.rawValue
                result["inferredKind"] = row.inferredKind?.rawValue
                return result
            }
            if rows.count == expectedCount || list.phaseID == nil { title = Self.workbenchLabel(list.title, limit: 84) }
        default:
            guard let intervals = focus.openIntervals, let axis else { return try timelineListClosed(focus, rendererID: contents.rendererID, partID: part.id, kind: kind) }
            let admitted = try TemporalKnowledgeRuntime.objectIDs(in: scoped, boundary: boundary).subtracting(stubIDs)
            let sourceOrders = axis.narrativeDomain == "source-order" ? Set(labels.map { Double($0.order) }) : []
            expectedCount = intervals.count
            rows = intervals.compactMap { row in
                guard (row.envelopeObjectIDs ?? [row.objectID]).allSatisfy(admitted.contains),
                      axis.narrativeDomain != "source-order" || (sourceOrders.contains(row.range.lowerBound) && sourceOrders.contains(row.range.upperBound)) else { return nil }
                let start = axis.label(row.range.lowerBound, units: labels), end = axis.label(row.range.upperBound, units: labels)
                var item: [String: Any] = ["id": row.id, "title": Self.workbenchLabel(row.title, limit: 84),
                    "range": start == end ? start : start + " — " + end,
                    "sourceUnitIDs": Array(Set(row.sourceDestinations.map(\.evidence).filter(snapshot.admits).map(\.unitID))).sorted().prefix(12).map { $0 }]
                if row.envelopeObjectIDs == nil { item["objectID"] = row.objectID }
                return item
            }
        }
        var context: [String: Any] = ["partID": part.id, "rendererID": contents.rendererID, "recordKind": kind,
            "axis": focus.axis as Any? ?? NSNull(), "partial": rows.count < expectedCount || part.partial]
        context["title"] = title
        // Bind the offset to the order and exact rows from the mounted list,
        // so a switch of stage, axis, or library cannot splice two lists.
        var identity = context
        if kind == "timeline_events" { identity["phaseID"] = focus.openList?.phaseID }
        identity["rows"] = rows
        let listID = try BookImporter.sha256(Data(try json(identity).utf8))
        let offset = try number(arguments, "offset", fallback: 0, maximum: Int.max)
        if offset > 0 || arguments["listID"] != nil {
            guard arguments["listID"] as? String == listID else {
                return try json(["ok": false, "status": "list_changed", "message": "清单已变化或缺少 listID，请从第一页重新读取。"])
            }
        }
        context["listID"] = listID
        return try page(rows, arguments, maximumBytes, metadata: context)
    }

    private func timelineListClosed(_ focus: ReadingWorkbenchContents.TimelineFocus, rendererID: String,
                                    partID: String, kind: String) throws -> String {
        let lists = ["timeline_events": focus.openList == nil ? "closed" : "open",
                     "timeline_intervals": focus.openIntervals == nil || focus.axis == nil ? "closed" : "open"]
        return try json(["ok": false, "status": "list_closed", "rendererID": rendererID, "partID": partID,
            "recordKind": kind, "listStates": lists,
            "message": "该清单已收起。listStates 给出了同一面板两类清单的状态；画面变化后可重新读取。定位已保存事件可直接用 view_show_event。"])
    }

    private func timelineFilter(part: ReadingWorkbenchContents.Part, axis: TemporalAxis?, workspace: ReadingWorkspaceSnapshot,
                                labels: [SourceUnit]) -> String? {
        guard let axis else { return "当前时间轴没有可用刻度" }
        let filter: ReadingViewTimeWindow?
        if let group = part.timeGroup {
            filter = workspace.timeWindows?.first { $0.groupID == group }
        } else if workspace.timeAxis == axis.id, let from = workspace.timeFrom, let to = workspace.timeTo,
                  let cursor = workspace.currentTime {
            filter = .init(groupID: part.id, axis: axis.id, from: from, to: to, current: cursor)
        } else { filter = nil }
        guard let filter else { return nil }
        guard filter.isValid, filter.axis == axis.id else { return "尚未核实" }
        if axis.narrativeDomain == "source-order" {
            let available = Set(labels.map(\.order))
            guard let from = Int(exactly: filter.from), let to = Int(exactly: filter.to),
                  available.contains(from), available.contains(to) else { return "已应用，部分范围超出本轮可读原文" }
        }
        let span: String
        if axis.id == "legacy" {
            func year(_ value: Double) -> String { value < 0 ? "公元前\(abs(Int(value)))年" : "\(Int(value))年" }
            span = filter.from == filter.to ? year(filter.from) : year(filter.from) + " — " + year(filter.to)
        } else { span = filter.rangeLabel(units: labels) }
        return Self.workbenchLabel(span, limit: 120)
    }

    mutating func timelineFocusReceipt(_ observation: ReadingTimelineObservation?, maximumBytes: Int) throws -> [String: Any]? {
        let status = observation == nil ? "unverified" : "ready"
        var receipt: [String: Any] = ["status": status]
        guard try json(receipt).utf8.count <= maximumBytes else { return nil }
        guard let observation else { return receipt }
        if let atQuestion = timelineAtQuestion { receipt["unchangedFromQuestion"] = atQuestion == observation }
        receipt["summary"] = observation.timelineBrief.joined(separator: "\n")
        let available = maximumBytes - (try json(receipt).utf8.count) - 32
        guard available >= 120 else { return ["status": status, "detailsPartial": true] }
        receipt["eventCards"] = try workbenchCardReceipt(observation.eventCards,
            status: observation.eventCardCount == 0 ? "closed" : "open", detailsPartial: observation.eventCardsPartial, maximumBytes: available)
        return receipt
    }
}
