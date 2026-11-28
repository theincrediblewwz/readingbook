import Foundation

/// A disposable goal resolved from shared, admitted facts. No calendar dates,
/// source permissions or persisted knowledge are created by presenting an event.
public struct ReadingEventPresentationPlan: Sendable, Equatable {
    public let eventID: String
    public let version: String
    public let sourceUnitIDs: [String]
    public let knownRouteIDs: [String]
    public let knownPlaceIDs: [String]
    public let window: TemporalViewWindow
    public let timelineOnly: Bool
    public let dateLabel: String?
    fileprivate var timeGroup: String? = nil
    private let originalMonthDayLabel: String?
    let usesInferredDate: Bool

    public func acceptsSavedDateLabel(_ label: String?) -> Bool {
        guard let label else { return false }
        return label == dateLabel || label == originalMonthDayLabel
    }

    /// The renderer supplies only timelines that contain this event. An open
    /// tab is useful context; declaration order cannot choose between clocks.
    public static func targetTimeline(_ candidates: [CompositionPart], requestedID: String?, openIDs: Set<String>) -> CompositionPart? {
        if let requestedID { return candidates.first { $0.id == requestedID } }
        let open = candidates.filter { openIDs.contains($0.id) }
        let preferred = open.isEmpty ? candidates : open
        guard Set(preferred.map(\.timeGroup)).count == 1 else { return nil }
        return preferred.first
    }

    public static func resolve(eventID: String, in project: BookProject, snapshot: ReadingQuerySnapshot, preferredAxis: String? = nil,
                               allowsFullIdentity: Bool = false, timelineOnly: Bool = false, focusDate: Bool = false) throws -> Self {
        guard project.id == snapshot.bookID, project.sourceHash == snapshot.sourceHash else { throw ReadingError.invalid("书籍或原文版本已改变，未展示事件。") }
        // Match ReadingAnswerEngine's explicit whole-book identity policy.
        // Scoped excerpts still redact aggregates and keep exact admission.
        let session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: project,
            allowsFullIdentity: allowsFullIdentity)
        guard !session.isIdentityStub(eventID), let scoped = session.scopedKnowledgeProject() else { throw ReadingError.invalid("当前范围不足以展示完整事件；请明确选择其完整原文范围。") }
        let boundary = KnowledgeReadBoundary(allowedUnitIDs: Set(snapshot.unitIDs))
        guard let event = try TemporalKnowledgeRuntime.events(in: scoped, boundary: boundary).first(where: { $0.object.id == eventID }),
              let source = sourceWindow(event.sourceExtent) else { throw ReadingError.invalid("事件在本范围没有完整、可定位的出处；未猜测时间或扩大范围。") }
        let allowed = Set(snapshot.unitIDs)
        let orders = Set(project.units.filter { allowed.contains($0.id) }.map { Double($0.order) })
        guard orders.contains(source.from), orders.contains(source.to) else { throw ReadingError.invalid("事件出处端点未落在本轮可用原文，未猜测范围。") }
        guard project.units.filter({ Double($0.order) >= source.from && Double($0.order) <= source.to }).allSatisfy({ allowed.contains($0.id) }) else {
            throw ReadingError.invalid("完整事件区间超过本次已分享原文，未扩大范围。")
        }
        let dateLabel = dateLinkLabel(event.extent)
        let window: TemporalViewWindow
        if focusDate {
            guard dateLabel != nil, let date = dateWindow(event.extent, source: event.sourceExtent, preferredAxis: preferredAxis) else {
                throw ReadingError.invalid("这条日期在原范围内已没有可核对的时间位置。")
            }
            window = date
        } else {
            window = presentationWindow(recorded: event.extent, source: event.sourceExtent, preferredAxis: preferredAxis) ?? source
        }
        guard let time = TemporalAxis(window.axis).window(from: window.from, to: window.to) else { throw ReadingError.invalid("事件时间体系无效，未定位。") }
        let routes = try TemporalKnowledgeRuntime.relations(in: scoped, within: time, boundary: boundary)
            .filter { $0.metadata?.spatial?.eventID == eventID }.map { $0.relation.id }
        let anchorUnits = Dictionary(((scoped.readingExperience?.anchors ?? []) + (scoped.temporalKnowledge?.anchors ?? []))
            .map { ($0.id, $0.unitID) }, uniquingKeysWith: { first, _ in first })
        let usesInferredDate = !TemporalAxis(window.axis).isNarrative && event.extent.isInferredDate
        let dateAnchors = usesInferredDate || (focusDate && event.extent.precision == .monthDay) ? event.metadata?.dateSourceAnchorIDs ?? [] : []
        let sourceUnitIDs = Set(event.object.evidence.map(\.unitID) + (event.object.sourceAnchorIDs + dateAnchors).compactMap { anchorUnits[$0] })
        return Self(eventID: eventID, version: event.object.version, sourceUnitIDs: sourceUnitIDs.sorted(),
                    knownRouteIDs: Array(Set(routes)).sorted(), knownPlaceIDs: Array(Set(event.object.references["places"] ?? [])).sorted(),
                    window: window, timelineOnly: timelineOnly, dateLabel: dateLabel,
                    originalMonthDayLabel: event.extent.precision == .monthDay ? TemporalDatePresentation.originalMonthDaySummary(event.extent) : nil,
                    usesInferredDate: usesInferredDate)
    }

    static func dateLinkLabel(_ extent: TemporalExtent) -> String? {
        if extent.precision == .monthDay { return TemporalDatePresentation.summary(extent) }
        guard extent.isInferredDate || (extent.assertion == .explicit && extent.uncertainty == .exact),
              dateWindow(extent) != nil else { return nil }
        return (extent.isInferredDate ? "推测 · " : "") + TemporalDatePresentation.calendarLabel(extent)
    }

    public static func dateWindow(_ extent: TemporalExtent?, source: TemporalExtent? = nil, preferredAxis: String? = nil) -> TemporalViewWindow? {
        if extent?.precision == .monthDay { return sourceWindow(source) }
        guard let extent, extent.hasCalendarDate, let start = extent.start, let calendar = extent.calendar else { return nil }
        func window(on axis: TemporalAxis, from: TemporalDate, through end: TemporalDate) -> TemporalViewWindow? {
            guard let first = axis.coordinate(for: from), let last = axis.coordinate(for: end) else { return nil }
            return .init(axis: axis, from: first, to: last, cursor: first)
        }
        func preciseAxis(_ date: TemporalDate, calendar: String) -> TemporalAxis {
            let key = date.day != nil ? "calendar-day:" : date.month != nil ? "calendar-month:" : "calendar:"
            return TemporalAxis(key + calendar)
        }
        if let endCalendar = extent.endCalendar, let end = extent.end {
            if let preferredAxis {
                let axis = TemporalAxis(preferredAxis)
                if axis.usesCalendar(endCalendar) {
                    return window(on: preciseAxis(end, calendar: endCalendar), from: end, through: end)
                }
            }
            return window(on: preciseAxis(start, calendar: calendar), from: start, through: start)
        }
        return window(on: preciseAxis(start, calendar: calendar), from: start, through: extent.end ?? start)
    }

    /// Shared with the production timeline button, so model actions do not
    /// implement a second interpretation of the same saved source interval.
    public static func sourceWindow(_ extent: TemporalExtent?) -> TemporalViewWindow? {
        guard let extent, extent.narrativeDomain == "source-order", let lower = extent.narrativeStart else { return nil }
        let upper = extent.narrativeEnd ?? lower
        guard let data = try? JSONSerialization.data(withJSONObject: ["at": ["narrativeOrder": lower, "narrativeDomain": "source-order"], "from": lower, "to": upper]) else { return nil }
        return try? TemporalViewWindow(arguments: data, availableAxes: ["narrative-domain:source-order"])
    }

    /// Source admission always uses the complete source interval above. A
    /// reliable recorded date controls presentation only; it grants no text.
    /// Named calendars remain independent, with no inferred conversion or
    /// fabricated first/last day for an uncertain or month-only date.
    public static func presentationWindow(recorded: TemporalExtent?, source: TemporalExtent?, preferredAxis: String? = nil) -> TemporalViewWindow? {
        let source = sourceWindow(source)
        if let preferredAxis, preferredAxis == source?.axis { return source }
        guard let recorded, recorded.isInferredDate ||
                (recorded.assertion == .explicit && recorded.uncertainty == .exact && recorded.kind != .uncertainRange),
              let calendar = recorded.calendar, !calendar.isEmpty,
              let first = recorded.start, recorded.kind == .point || recorded.end != nil,
              (try? TemporalKnowledgeRuntime.validateExtent(recorded)) != nil else { return source }
        let last = recorded.end ?? first
        func window(on axis: TemporalAxis) -> TemporalViewWindow? {
            guard axis.usesCalendar(calendar), let from = axis.coordinate(for: first), let to = axis.coordinate(for: last) else { return nil }
            return .init(axis: axis, from: from, to: to, cursor: from)
        }
        if let preferredAxis, let selected = window(on: TemporalAxis(preferredAxis)) { return selected }
        let prefix: String
        switch recorded.precision {
        case .year: prefix = "calendar:"
        case .month: prefix = "calendar-month:"
        case .day: prefix = "calendar-day:"
        default: return source
        }
        return window(on: TemporalAxis(prefix + calendar)) ?? source
    }

    func goal() -> [String: Any] {
        ["eventID": eventID, "coverage": "complete_saved_sources", "target": timelineOnly ? "timeline" : "linked",
         "axis": window.axis, "from": window.from, "to": window.to,
         "knownActionCount": knownRouteIDs.count, "sourceUnitIDs": Array(sourceUnitIDs.prefix(8)), "sourceListPartial": sourceUnitIDs.count > 8,
         "note": TemporalAxis(window.axis).isNarrative
            ? "原文出处区间，不是历史日期；只改变呈现，不产生新事实或引用权限。"
            : usesInferredDate ? "按有上下文依据的推测日期定位，回答须注明推测。"
            : "按已保存的明确时间展示，不换算历法；原文权限仍只来自本轮完整出处，不产生新事实。",
         "usesInferredDate": usesInferredDate, "dateLabel": dateLabel ?? ""]
    }

    fileprivate func confirmedClock(in workspace: ReadingWorkspaceSnapshot, timeGroup expectedGroup: String? = nil) -> ReadingViewTimeWindow? {
        let group = expectedGroup ?? timeGroup
        return workspace.timeWindows?.first {
            (group == nil || $0.groupID == group) && $0.axis == window.axis && $0.from == window.from && $0.to == window.to
        }
    }

    public func missing(in workspace: ReadingWorkspaceSnapshot?, timeGroup expectedGroup: String? = nil) -> [String] {
        guard let workspace else { return ["renderer_observation"] }
        var missing: [String] = []
        let confirmedClock = confirmedClock(in: workspace, timeGroup: expectedGroup) != nil
        // A mounted timeline can report its clock without a settled map. The
        // standalone renderer has no map visibility acknowledgement here.
        let awaitingMap = workspace.observationStatus == .pending || workspace.observationStatus == nil && confirmedClock
        if workspace.observationStatus?.permitsVisibility != true, !timelineOnly || !awaitingMap {
            missing.append("renderer_observation")
        }
        if !confirmedClock { missing.append("complete_source_window") }
        if !workspace.selectedObjectIDs.contains(eventID) { missing.append("event_selection") }
        if timelineOnly { return missing }
        let maps = workspace.mapViewports ?? []
        if maps.isEmpty { missing.append("map_observation") }
        else {
            let projected = Set(maps.flatMap(\.projectedRouteIDs)), visible = Set(maps.flatMap(\.visibleRouteIDs))
            // A place-based map can represent an event through its actually
            // drawn action instead of a second event marker. Selection or a
            // projected-but-occluded route alone is still insufficient.
            let eventMarker = maps.contains { $0.objectIDs.contains(eventID) }
            let eventAction = !Set(knownRouteIDs).intersection(projected).intersection(visible).isEmpty
            let eventArea = maps.contains { map in
                map.plottedAreaEventIDs?.contains(eventID) == true && map.visibleAreaOutlineEventIDs?.contains(eventID) == true
            }
            // Stationary events can be represented by an explicitly saved
            // place. This never substitutes places for missing action routes.
            let eventPlace = knownRouteIDs.isEmpty && !Set(knownPlaceIDs).isDisjoint(with: maps.flatMap(\.objectIDs))
            if !eventMarker && !eventAction && !eventPlace && !eventArea { missing.append("event_visible") }
            if !Set(knownRouteIDs).isSubset(of: projected) { missing.append("known_actions_projected") }
            if !Set(knownRouteIDs).isSubset(of: visible) { missing.append("known_actions_visible") }
        }
        return missing
    }
}

extension ReadingQuerySession {
    mutating func presentEvent(_ arguments: [String: Any], host: ReadingHostToolAccess, maximumBytes: Int) async throws -> String {
        eventCloseout = nil
        let suppliedID = (arguments["eventID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let suppliedName = (arguments["eventName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let timelinePartID = arguments["timelinePartID"] as? String
        guard Set(arguments.keys).isSubset(of: ["eventID", "eventName", "viewID", "target", "answerMode", "timelinePartID"]),
              (arguments["eventID"] == nil) != (arguments["eventName"] == nil),
              let identifier = suppliedID ?? suppliedName, !identifier.isEmpty, identifier.count <= 400,
              arguments["timelinePartID"] == nil || timelinePartID.map(CompositionRuntime.validIdentifier) == true,
              arguments["target"] == nil || arguments["target"] as? String == "timeline",
              arguments["answerMode"] == nil || arguments["answerMode"] as? String == "source_explanation",
              let project else { throw invalid("view_show_event 接收 eventID 或 eventName（二选一），可选已有 viewID、timelinePartID、target:timeline 和 answerMode:source_explanation。") }
        var timelineOnly = arguments["target"] as? String == "timeline" || workspaceRequest == .locateInTimeline
        let viewID = arguments["viewID"] as? String
        if arguments["viewID"] != nil {
            guard let viewID, !viewID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, viewID.utf8.count <= 128,
                  host.viewActions.contains("component_show") else {
                throw invalid("请使用本轮已授权打开的已有视图ID；此动作不创建组件或增加权限。")
            }
        }
        guard maximumBytes >= 6_000 else { return try json(["ok": false, "budgetLimited": true, "message": "展示目标和实际回执所需预算不足，未操作。"] ) }
        let id: String
        if let suppliedID { id = suppliedID }
        else {
            let boundary = KnowledgeReadBoundary(allowedUnitIDs: Set(snapshot.unitIDs))
            let stubs = identityStubIDs()
            let events = try scopedKnowledgeProject().map { try TemporalKnowledgeRuntime.events(in: $0, boundary: boundary) } ?? []
            let matches = events.lazy.map(\.object).filter { object in
                !stubs.contains(object.id) && ReadingObjectSearchOrder.ranks(name: object.name, aliases: object.aliases,
                    descriptions: [], queries: [identifier]).contains(where: { $0 <= 1 })
            }
            let candidates = Array(matches.prefix(9))
            guard candidates.count == 1, let match = candidates.first else {
                let rows = candidates.prefix(8).map { ["eventID": $0.id, "eventName": String($0.name.prefix(100))] }
                return try json(["ok": false, "status": rows.isEmpty ? "event_not_found" : "ambiguous_event_name",
                    "candidates": rows, "partial": candidates.count > rows.count,
                    "nextStep": rows.isEmpty ? "本轮没有可定位的精确名称。按名称片段用 objects_search 查看已保存事件。"
                        : "同名事件有多条。按本轮原文或读者指定的场景核对，再用其中一个 eventID。"])
            }
            id = match.id
        }
        if viewID == nil || viewID == workspace?.rendererID, let refresh = host.readWorkspace {
            // A user or an earlier time-window action may have changed the
            // clock since the last model receipt. Read the actual preference
            // locally rather than applying a cached axis to another action.
            workspace = nil
            do {
                if let fresh = try await refresh() { try validateWorkspace(fresh); workspace = fresh }
                try Task.checkCancellation()
            } catch { try QueryBudget.propagateControl(error) }
        }
        var plan = try ReadingEventPresentationPlan.resolve(eventID: id, in: project, snapshot: snapshot, preferredAxis: workspace?.timeAxis,
            allowsFullIdentity: allowsFullIdentity, timelineOnly: timelineOnly)
        let attempts = eventPresentationFailures[id, default: 0]
        guard attempts < 3 else {
            let result = try json(["ok": false, "status": "retry_limit", "message": "同一事件初次展示和两次修正仍未完成，已停止重复操作；已有成果保留。", "goal": plan.goal()])
            try recordHostReceipt(result, tool: "view_show_event")
            return result
        }
        if let viewID, viewID != workspace?.rendererID {
            // Reuse exactly the existing open capability, then the existing
            // event capability. The model need not spend a round trip merely
            // relaying success from one deterministic host action to another.
            let opened = try await executeExtended(name: "component_show",
                arguments: ["viewID": viewID, "confirmationOnly": true], maximumBytes: min(16_000, maximumBytes))
            lastComponentReceipt = nil
            try Task.checkCancellation()
            let receipt = try JSONSerialization.jsonObject(with: Data(opened.utf8)) as! [String: Any]
            guard receipt["ok"] as? Bool == true, receipt["opened"] as? Bool == true,
                  receipt["viewID"] as? String == viewID, workspace?.rendererID == viewID else {
                pendingEventPresentation = plan; pendingEventPresentationRendererID = viewID
                eventPresentationFailures[id] = attempts + 1
                let output = try json(["ok": false, "status": receipt["status"] as? String == "needs_confirmation" ? "needs_confirmation" : "partial", "applied": false, "complete": false,
                    "requestedViewID": viewID, "openingStatus": receipt["status"] ?? "unavailable", "missing": ["component_opened"], "goal": plan.goal(),
                    "openingMessage": String((receipt["message"] as? String ?? "").prefix(1000)),
                    "message": "目标组件尚未确认打开，没有在其他窗口执行事件定位；已有资料保留。"])
                try recordHostReceipt(output, tool: "view_show_event")
                return output
            }
            // The host owns the current view registry, including a view just
            // created in this question. The frozen knowledge project need not
            // contain that new display declaration to authorize an open.
            plan = try ReadingEventPresentationPlan.resolve(eventID: id, in: project, snapshot: snapshot, preferredAxis: workspace?.timeAxis,
                allowsFullIdentity: allowsFullIdentity, timelineOnly: timelineOnly)
        }
        let presentationRendererID = workspace?.rendererID
        workspace = nil
        var command = ["eventID": id, "expectedVersion": plan.version]
        if timelineOnly { command["target"] = "timeline" }
        if let timelinePartID { command["timelinePartID"] = timelinePartID }
        let data = try JSONSerialization.data(withJSONObject: command, options: [.sortedKeys])
        let raw = try hostResult(await host.performViewAction("view_show_event", data))
        var result = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
        if let viewID { result["openedViewID"] = viewID }
        let applied = result["ok"] as? Bool == true
        if applied {
            let axis = result["timelineAxis"] as? String ?? plan.window.axis
            timelineOnly = timelineOnly || result["timelineOnly"] as? Bool == true
            if axis != plan.window.axis || timelineOnly != plan.timelineOnly {
                plan = try ReadingEventPresentationPlan.resolve(eventID: id, in: project, snapshot: snapshot, preferredAxis: axis,
                    allowsFullIdentity: allowsFullIdentity, timelineOnly: timelineOnly)
            }
            plan.timeGroup = result["timelineTimeGroup"] as? String
        }
        result["goal"] = plan.goal()
        result["applied"] = applied
        var packed = try json(result)
        if applied, let route = result["rendererID"] as? String {
            packed = try await receiptWithActualView(packed, route: route, maximumBytes: maximumBytes, timelineOnly: timelineOnly)
            result = try JSONSerialization.jsonObject(with: Data(packed.utf8)) as! [String: Any]
        }
        let missing = applied ? plan.missing(in: workspace) : ["event_presentation_applied"]
        let complete = applied && missing.isEmpty
        result["complete"] = complete
        result["observed"] = timelineOnly ? complete : applied && workspace?.observationStatus?.permitsVisibility == true
        result["missing"] = missing
        if applied {
            if let context = try eventReceiptContext(plan, maximumBytes: min(5_000, maximumBytes / 2), includePassages: true) {
                result["eventContext"] = context
            } else { result["eventContextOmitted"] = true }
        }
        let choose = result["status"] as? String == "choose_timeline"
        pendingEventPresentation = complete || choose ? nil : plan
        pendingEventPresentationRendererID = complete || choose ? nil : (result["rendererID"] as? String ?? presentationRendererID)
        if complete {
            let confirmation = timelineOnly
                ? "本轮已核实时间轴选中与筛选，可以直接确认定位。未要求地图取景，无需再取景或核对路线。"
                : "事件、时间和当前画面已确认。actualView已有当前标记和路线是否可见的证据，可以直接回答，无需重复查同一画面或取景。"
            var next = confirmation + "先用eventContext.sourcePassages；逐字引用时复制其中的answerQuote。问事件如何承接前文时，可从previousSourceLocations定位缺少的相邻原文。"
            if timelineOnly, let workspace, let clock = plan.confirmedClock(in: workspace) {
                let allowed = Set(snapshot.unitIDs)
                result["timelineRangeLabel"] = clock.rangeLabel(units: project.units.filter { allowed.contains($0.id) })
                next += "说明定位后的时间筛选时使用timelineRangeLabel。提问时的筛选是旧状态，from、to是轴坐标。"
            }
            if let dateLabel = plan.dateLabel { next += "回答中提到这条日期时，可写成[\(dateLabel)](date:\(id))。" }
            if let workspace, let context = result["eventContext"] as? [String: Any],
               let event = context["event"] as? [String: Any], let name = event["name"] as? String,
               let closeout = try ReadingEventCloseout(plan: plan, workspace: workspace, session: self, eventName: name,
                   usesSourceOnlyReply: arguments["answerMode"] as? String == "source_explanation") {
                eventCloseout = closeout
                next += "\n" + ReadingEventCloseout.instruction
            }
            result["nextStep"] = next
        } else {
            eventPresentationFailures[id] = attempts + 1
            result["applicationStatus"] = result["status"]
            result["ok"] = false
            if !choose, result["status"] as? String != "needs_confirmation" { result["status"] = "partial" }
            result["repair"] = ["kind": "presentation", "attemptsRemaining": 2 - attempts,
                "message": choose ? "按读者指明的时间轴，从timelineChoices取timelinePartID重试。无法确定时请让读者选择。"
                    : "已有应用结果保留；按missing与实际画面只修正缺口。未就绪可重试本动作；布局不支持时先打开合适的已有组合。没有有据地点或行动时说明缺少资料，不造路线。"]
        }
        var output = try json(result)
        if output.utf8.count > min(16_000, maximumBytes), let actual = result["actualView"] as? [String: Any] {
            result["actualView"] = closingWorkspaceObservation(actual); output = try json(result)
        }
        if output.utf8.count > min(16_000, maximumBytes), result.removeValue(forKey: "eventContext") != nil {
            result["eventContextOmitted"] = true; output = try json(result)
        }
        if output.utf8.count > min(16_000, maximumBytes) {
            result.removeValue(forKey: "actualView")
            result["observationDetailOmitted"] = true
            output = try json(result)
        }
        guard output.utf8.count <= min(16_000, maximumBytes) else { throw invalid("展示回执超过预算；不应重复创建资料。") }
        try recordHostReceipt(output, tool: "view_show_event")
        if applied { presentedEventSourceIDs = Set(plan.sourceUnitIDs.prefix(8)) }
        return output
    }
}

extension ReadingQuerySession {
    /// A later successful explicit navigation replaces the old renderer goal;
    /// it does not prove that goal complete. A failed open, the same renderer,
    /// or a directory lookup must keep its still-useful repair feedback.
    mutating func supersedeEventPresentation(afterOpening receipt: String, maximumBytes: Int) throws -> String {
        guard let plan = pendingEventPresentation, let oldRoute = pendingEventPresentationRendererID,
              var row = try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
              row["ok"] as? Bool == true, row["opened"] as? Bool == true,
              let route = row["viewID"] as? String, !route.isEmpty, route != oldRoute,
              workspace == nil || workspace?.rendererID == route else { return receipt }
        pendingEventPresentation = nil; pendingEventPresentationRendererID = nil
        row["supersededPresentationGoal"] = ["eventID": plan.eventID, "status": "superseded_by_new_view",
            "note": "新打开的组件替代了先前定位目标；不代表旧定位已经完成，也不要求切回旧图。"]
        let annotated = try json(row)
        return annotated.utf8.count <= min(16_000, maximumBytes) ? annotated : receipt
    }
    mutating func presentationRepairFeedback() throws -> String? {
        guard let plan = pendingEventPresentation else { return nil }
        let missing = plan.missing(in: workspace)
        if missing.isEmpty { pendingEventPresentation = nil; pendingEventPresentationRendererID = nil; return nil }
        guard eventPresentationFailures[plan.eventID, default: 0] < 3 else { return nil }
        let goal = try json(["goal": plan.goal(), "missing": missing])
        return "宿主呈现核验：刚才的展示尚未完成。" + goal + "。请依据实际回执，只修正缺口或明确说明无法完成；保留已有结果，不重新分析或创建重复资料，不改变原问题和权限。可重试view_show_event，界面不支持时先选合适的已有组合；无需再读原文来猜坐标。"
    }
    mutating func presentationIncompleteNotice() -> String? {
        guard let plan = pendingEventPresentation else { return nil }
        if plan.missing(in: workspace).isEmpty { pendingEventPresentation = nil; pendingEventPresentationRendererID = nil; return nil }
        return plan.timelineOnly ? "显示核验尚未确认事件在时间轴上的定位；已有资料与已应用结果保留。"
            : "显示核验尚未确认完整阶段和行动都已呈现；已有资料与已应用结果保留。"
    }
}
