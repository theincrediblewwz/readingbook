import SwiftUI
import AppKit
import CoreFoundation
import ReadingCore

struct WorkspaceAICommand: Equatable {
    let id = UUID()
    let name: String
    let arguments: Data
    var timeWindow: TemporalViewWindow? = nil
    var eventID: String? = nil
    var timelinePartID: String? = nil
    var timeGroup: String? = nil
    var revealEventPanels = false
    var raiseEventDetail = false
    var timelineOnly = false
    var focusDate = false
    var revealPanelObjectID: String? = nil
    var revealLayoutCard = false
    var revealRelationID: String? = nil
    var revealRoute: ReadingAnswerRouteNavigation.Target? = nil
}

@MainActor extension AppStore {
    /// Visibility belongs to an exact library, publication, component scope and
    /// route. A late canvas task must not describe a previous book or range.
    var readingVisibilityContextID: String {
        [libraryRootURL.path, bookID ?? "", book?.sourceHash ?? "", String(currentBookRevision),
         componentDataScopeID?.uuidString ?? "", selectedUnitID ?? "", String(readingScopeCurrent), route].joined(separator: "\u{1f}")
    }
    func makeReadingWorkspaceSnapshot() -> ReadingWorkspaceSnapshot? {
        guard let book else { return nil }
        var visible = renderedWorkspaceVisibility.flatMap {
            $0.rendererID == route && $0.contextID == readingVisibilityContextID ? $0 : nil
        }
        let composition = route == "reading.composition" || book.views.first { $0.id == route }?.rendererID == "reading.composition"
        let rendered = composition ? renderedCompositionState.flatMap { $0.contextID == readingVisibilityContextID ? $0 : nil } : nil
        let observationStatus: ReadingWorkspaceObservationStatus? = composition ? rendered?.observationStatus
            ?? (visible != nil ? .ready : book.views.first { $0.id == route }?.composition?.parts.contains { $0.primitive == .map } == true ? .pending : .unsupported) : nil
        if let rendered, !rendered.maps.isEmpty || observationStatus == .empty {
            visible = ReadingVisibleObjectsSnapshot(rendererID: route, objectIDs: Array(Set(rendered.maps.flatMap(\.objectIDs))).sorted(), partial: true,
                description: "组合地图停稳后的可见标记，已扣除悬浮卡片；不代表工作台全部资料。", contextID: readingVisibilityContextID)
        }
        if composition, observationStatus?.permitsVisibility == false { visible = nil }
        let clock = rendered?.clocks.count == 1 ? rendered?.clocks.first : nil
        let standaloneTimeline = !composition && !hasWorkspaceAuxiliary && renderedMapWorkbench?.contextID == readingVisibilityContextID
            ? renderedMapWorkbench?.contents.parts.first { $0.primitive == .timeline && $0.timelineFocus?.axis == temporalAxis }
            : nil
        let standaloneClock = standaloneTimeline.map {
            ReadingViewTimeWindow(groupID: $0.id, axis: temporalAxis, from: timeFrom, to: timeTo, current: timeCursor)
        }
        let selectedAxes = Set(rendered?.readingPosition?.clocks.values.compactMap(\.axis) ?? [])
        let displayedAxis = clock?.axis ?? (selectedAxes.count == 1 ? selectedAxes.first : nil)
        var context = queryReadingContext
        if composition {
            // Composition clocks and selection live in their renderer. A
            // standalone view's old global clock is not their actual state.
            // Only the renderer-owned clock may replace it.
            context.timeFrom = clock?.from; context.timeTo = clock?.to; context.startYear = nil; context.endYear = nil
        }
        return ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: route,
            selectedObjectIDs: composition ? rendered?.selectedIDs ?? [] : selectedObjectID.map { [$0] } ?? [], context: context,
            visibleObjects: visible, selectedNodeIDs: visible == nil ? [] : renderedSelectedNodeIDs, timeAxis: composition ? displayedAxis : temporalAxis,
            timeFrom: composition ? clock?.from : timeFrom, timeTo: composition ? clock?.to : timeTo, currentTime: composition ? clock?.current : timeCursor,
            mapViewports: observationStatus?.permitsVisibility == false ? nil : rendered?.maps,
            timeWindows: rendered?.clocks ?? standaloneClock.map { [$0] },
            sourceScopeTitle: composition || standaloneTimeline != nil ? componentSourceControlTitle : nil, observationStatus: observationStatus,
            presentation: observationStatus?.permitsVisibility == true ? rendered?.presentation : nil)
    }
    func readingViewToolAccess(bookID expectedBookID: String, sourceHash: String, runID: UUID? = nil,
                               grant: ControlledWriteGrant? = nil, snapshot: ReadingQuerySnapshot? = nil,
                               context: ReadingContext? = nil, initialWorkbenchContents: ReadingWorkbenchContents? = nil,
                               progressID: UUID? = nil, backgroundOrganization: Bool = false) -> ReadingHostToolAccess {
        let owner = ReadingQueryHostOwner(root: libraryRootURL, bookID: expectedBookID, sourceHash: sourceHash, runID: runID)
        let session = ReadingComponentToolSession(grant: grant, snapshot: snapshot, context: context, progressID: progressID,
                                                  currentView: enabledViews.first(where: { $0.id == route }))
        if backgroundOrganization {
            return ReadingHostToolAccess(viewActions: ["components_list", "component_show"], performViewAction: { [weak self] name, data in
                guard let self, await owner.matches(self) else { throw CancellationError() }
                return try await self.performReadingComponentAction(name, data: data, owner: owner, session: session, background: true)
            }, savesWorkbenchInBackground: true, allowsWorkbenchStart: grant != nil)
        }
        return ReadingHostToolAccess(viewActions: ["components_list", "component_show", "view_select", "view_focus", "view_set_time_window", "view_show_event", "map_fit_objects", "graph_focus", "panel_present"], performViewAction: { @MainActor [weak self] name, data in
            guard let self, owner.matches(self) else { throw CancellationError() }
            if ["components_list", "component_show"].contains(name) {
                return try await self.performReadingComponentAction(name, data: data, owner: owner, session: session, preferSavingOnReader: true)
            }
            return try await self.withLocalToolProgress(progressID, phase: .presenting) {
                try await self.performReadingViewAction(name, data: data, expectedBookID: expectedBookID, sourceHash: sourceHash,
                    owner: owner, querySnapshot: snapshot, queryContext: context)
            }
        }, readWorkspace: { [weak self] in
            guard let self, await owner.matches(self) else { throw CancellationError() }
            return await self.makeReadingWorkspaceSnapshot()
        }, readWorkspaceAfterOpening: { @MainActor [weak self] route in
            guard let self, owner.matches(self) else { throw CancellationError() }
            return try await self.withLocalToolProgress(progressID, phase: .presenting) {
                try await self.readSettledWorkspaceAfterOpening(route, owner: owner)
            }
        }, readWorkbenchContents: { [weak self] in
            guard let self, await owner.matches(self) else { throw CancellationError() }
            return try await self.readCurrentWorkbenchContents(owner: owner)
        }, initialWorkbenchContents: initialWorkbenchContents, readWorkspaceWithWorkbench: { @MainActor [weak self] in
            guard let self, owner.matches(self) else { throw CancellationError() }
            return (self.makeReadingWorkspaceSnapshot(), self.currentReadingWorkbenchContents())
        })
    }
    func currentReadingWorkbenchContents() -> ReadingWorkbenchContents? {
        guard !hasWorkspaceAuxiliary else { return nil }
        let current = readingVisibilityContextID
        if let state = renderedCompositionState, state.contextID == current, let read = state.readContents { return read() }
        if let state = renderedMapWorkbench, state.contextID == current { return state.contents }
        return nil
    }
    /// Freeze the projection the reader was waiting for before displaying
    /// request progress or publishing the new chat message. Neither a later
    /// filter nor a remounted workbench can supply the question's first view.
    func settleQuestionWorkspace(_ initial: ReadingWorkspaceSnapshot?, contents: ReadingWorkbenchContents?,
                                 contextID: String, projectionID: UUID?) async throws -> (ReadingWorkspaceSnapshot?, ReadingWorkbenchContents?) {
        guard initial?.observationStatus == .pending else { return (initial, contents) }
        guard let projectionID else { return (initial, nil) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while true {
            try Task.checkCancellation()
            guard !hasWorkspaceAuxiliary, readingVisibilityContextID == contextID,
                  let state = renderedCompositionState, state.contextID == contextID, state.projectionID == projectionID else {
                return (initial, nil)
            }
            if state.observationStatus != .pending {
                return (makeReadingWorkspaceSnapshot(), currentReadingWorkbenchContents())
            }
            if ContinuousClock.now >= deadline { return (initial, nil) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    private func readCurrentWorkbenchContents(owner: ReadingQueryHostOwner) async throws -> ReadingWorkbenchContents? {
        let expectedRoute = route
        if let current = currentReadingWorkbenchContents() { return current }
        guard enabledViews.contains(where: { $0.id == expectedRoute && ($0.composition != nil || $0.kind == .map || $0.kind == .timeline) }) else { return nil }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !hasWorkspaceAuxiliary, expectedRoute == route {
            try Task.checkCancellation()
            guard owner.matches(self) else { throw CancellationError() }
            if let current = currentReadingWorkbenchContents() { return current }
            if ContinuousClock.now >= deadline { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
    /// Poll only a tiny renderer-owned readiness flag, not book projections or
    /// source text. This local wait adds no HTTP request or extra model turn.
    func readSettledWorkspaceAfterOpening(_ expectedRoute: String, owner: ReadingQueryHostOwner) async throws -> ReadingWorkspaceSnapshot? {
        let contextID = readingVisibilityContextID
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while true {
            try Task.checkCancellation()
            guard owner.matches(self) else { throw CancellationError() }
            guard route == expectedRoute, readingVisibilityContextID == contextID,
                  renderedComponentPresentation?.matches(self, route: expectedRoute) == true else { return nil }
            let composedMap = book?.views.first { $0.id == expectedRoute }?.composition?.parts.contains { $0.primitive == .map } == true
            let state = renderedCompositionState.flatMap { $0.contextID == contextID ? $0 : nil }
            if !composedMap || state?.observationStatus != nil && state?.observationStatus != .pending || ContinuousClock.now >= deadline {
                return makeReadingWorkspaceSnapshot()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    func viewToolResult(_ status: String, _ message: String, extra: [String: Any] = [:]) throws -> Data {
        var result = extra; result["status"] = status; result["message"] = message; result["ok"] = status == "success"
        return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    }
    func acknowledgeViewCommand(_ command: WorkspaceAICommand, status: String = "success", message: String, extra: [String: Any] = [:]) {
        workspaceAIResponses[command.id] = try? viewToolResult(status, message, extra: extra)
    }
    func performReadingViewAction(_ name: String, data: Data, expectedBookID: String, sourceHash: String, owner: ReadingQueryHostOwner? = nil, querySnapshot: ReadingQuerySnapshot? = nil, queryContext: ReadingContext? = nil,
                                  mapTimeGroup: String? = nil) async throws -> Data {
        guard owner?.matches(self) ?? !Task.isCancelled else { throw CancellationError() }
        guard let book, book.id == expectedBookID, book.sourceHash == sourceHash else { return try viewToolResult("conflict", "当前书籍已改变。") }
        if name != "view_select" {
            guard NSEvent.pressedMouseButtons == 0, !isSavingDocument, !isCommittingLocalWrite else { return try viewToolResult("busy", "读者正在操作，未抢占界面。") }
        }
        guard let args = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ReadingError.invalid("视图操作参数无效。") }
        if name == "panel_present" {
            _ = try CompositionPanelTarget.request(args)
            guard enabledViews.first(where: { $0.id == route })?.composition != nil, !hasWorkspaceAuxiliary else {
                return try viewToolResult("unsupported", "请先打开已有组合工作台，再用panel_present展示其中的元件或页签；没有打开新组件。")
            }
        }
        if name == "view_show_event" {
            return try await presentReadingEvent(args, data: data, book: book, owner: owner, snapshot: querySnapshot, queryContext: queryContext)
        }
        if name == "view_select" {
            guard Set(args.keys).isSubset(of: ["rendererID"]) else {
                return try viewToolResult("invalid_arguments", "view_select只打开组件，只接收rendererID；没有选择事件或应用筛选。对象定位用view_focus，阶段时间范围用view_set_time_window。")
            }
            guard !editorDirty else { return try viewToolResult("needs_confirmation", "当前笔记有未保存修改，请读者先保存或放弃。") }
            guard let renderer = args["rendererID"] as? String else { throw ReadingError.invalid("缺少组件ID。") }
            let route: String?
            if ["reader", "query", "editor", "workflow", "library"].contains(renderer) { route = renderer }
            else { route = enabledViews.first { $0.id == renderer || $0.rendererID == renderer || $0.kind.rawValue == renderer }?.id }
            guard let route else { return try viewToolResult("unsupported", "该组件未安装或未启用；没有自动添加组件。") }
            if let querySnapshot, let view = enabledViews.first(where: { $0.id == route }),
               let descriptor = WorkspaceComponentRegistry.shared.component(for: view), descriptor.id != "book.scheme" {
                // The legacy opening alias must carry the same frozen question
                // scope and wait for the same mounted renderer as component_show.
                let hostOwner = owner ?? ReadingQueryHostOwner(root: libraryRootURL, bookID: expectedBookID, sourceHash: sourceHash, runID: nil)
                let opened = try await performReadingComponentAction("component_show",
                    data: JSONSerialization.data(withJSONObject: ["viewID": view.id]), owner: hostOwner,
                    session: ReadingComponentToolSession(snapshot: querySnapshot, context: queryContext))
                var result = try JSONSerialization.jsonObject(with: opened) as? [String: Any] ?? [:]
                if result["ok"] as? Bool == true { result["rendererID"] = route }
                return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            }
            guard NSEvent.pressedMouseButtons == 0, !isSavingDocument, !isCommittingLocalWrite else { return try viewToolResult("busy", "读者正在操作，未抢占界面。") }
            requestedWorkspaceRoute = route
            for _ in 0..<50 {
                try Task.checkCancellation()
                guard owner?.matches(self) ?? true else { throw CancellationError() }
                let presented = route == "editor" ? isNotesForeground : (self.route == route && !hasWorkspaceAuxiliary)
                if presented && requestedWorkspaceRoute == nil { return try viewToolResult("success", "已打开组件。", extra: ["rendererID": route]) }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            return try viewToolResult("busy", "导航尚未完成，未宣称打开成功。")
        }
        if name == "view_focus" {
            guard !editorDirty else { return try viewToolResult("needs_confirmation", "请先处理未保存笔记。") }
            let ids = ["objectID", "anchorID", "documentID"].filter { args[$0] != nil }
            guard ids.count == 1, Set(args.keys).isSubset(of: Set(ids + ["partID"])),
                  args["partID"] == nil || ids == ["objectID"] && (args["partID"] as? String)?.isEmpty == false else {
                return try viewToolResult("invalid_arguments", "请只选一种定位ID；partID仅用于组合内的对象选择。")
            }
            if let id = args["documentID"] as? String, let document = book.activeDocuments.first(where: { $0.id == id }) {
                await openDocument(document); return try viewToolResult(selectedDocumentID == id && isNotesForeground ? "success" : "conflict", "文档聚焦结果。")
            }
            if let id = args["anchorID"] as? String {
                let anchors = (book.readingExperience?.anchors ?? []) + (book.temporalKnowledge?.anchors ?? [])
                guard let anchor = anchors.first(where: { $0.id == id }) else { return try viewToolResult("unsupported", "原文锚点不存在。") }
                follow(Evidence(unitID: anchor.unitID, quote: anchor.quote)); return try viewToolResult("success", "已回到原文出处。")
            }
            guard let id = args["objectID"] as? String, book.entities.contains(where: { $0.id == id }) || book.events.contains(where: { $0.id == id }) else { return try viewToolResult("unsupported", "对象不存在。") }
            if enabledViews.first(where: { $0.id == route })?.composition != nil {
                guard !hasWorkspaceAuxiliary else { return try viewToolResult("unsupported", "请先回到组合工作台再选择对象；没有在笔记窗口后面假定点选成功。") }
                let currentRoute = route
                let command = WorkspaceAICommand(name: name, arguments: data)
                let response = try await sendWorkspaceCommand(command, expectedBookID: expectedBookID, owner: owner)
                var result = try JSONSerialization.jsonObject(with: response) as? [String: Any] ?? [:]
                if result["ok"] as? Bool == true { result["objectID"] = id; result["rendererID"] = currentRoute }
                return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            }
            guard args["partID"] == nil else { return try viewToolResult("unsupported", "partID只用于组合工作台；当前组件没有执行此元件选择。") }
            focus(id); return try viewToolResult("success", "已选中共享对象。", extra: ["objectID": id])
        }
        var resolvedWindow: TemporalViewWindow?
        if name == "view_set_time_window" {
            let axes: [String]
            if let querySnapshot {
                let extents = temporalAxisExtents(in: book, boundary: KnowledgeReadBoundary(allowedUnitIDs: Set(querySnapshot.unitIDs)),
                                                  admitsAnchor: try querySnapshot.anchorAdmitter(in: book))
                axes = TemporalAxis.available(extents)
            } else { axes = availableTemporalAxes }
            let window = try TemporalViewWindow(arguments: data, availableAxes: axes)
            if enabledViews.first(where: { $0.id == route })?.composition != nil {
                resolvedWindow = window
            } else {
                guard enabledViews.contains(where: { $0.id == route && ($0.kind == .map || $0.kind == .timeline) }), !hasWorkspaceAuxiliary else {
                    return try viewToolResult("unsupported", "请先打开地图、时间轴或组合工作台，再设置其时间范围。")
                }
                temporalAxis = window.axis; timeFrom = window.from; timeTo = window.to; timeCursor = window.cursor
                return try viewToolResult("success", "时间窗已同步。", extra: ["axis": window.axis, "from": window.from, "to": window.to, "current": window.cursor])
            }
        }

        let command = WorkspaceAICommand(name: name, arguments: data, timeWindow: resolvedWindow, timeGroup: mapTimeGroup)
        return try await sendWorkspaceCommand(command, expectedBookID: expectedBookID, owner: owner)
    }
    func sendWorkspaceCommand(_ command: WorkspaceAICommand, expectedBookID: String, owner: ReadingQueryHostOwner?) async throws -> Data {
        let contextID = readingVisibilityContextID
        workspaceAICommand = command
        defer { workspaceAIResponses[command.id] = nil; if workspaceAICommand?.id == command.id { workspaceAICommand = nil } }
        // Camera settlement may outlast a projection update, especially for a
        // repeated fit while MapKit remounts. Wait locally for its real ACK.
        for _ in 0..<((command.revealRoute != nil) ? 150
            : (command.name == "map_fit_objects" || command.revealLayoutCard || command.revealRelationID != nil) ? 100 : 50) {
            try Task.checkCancellation()
            guard owner?.matches(self) ?? true else { throw CancellationError() }
            if let response = workspaceAIResponses[command.id] { return response }
            guard bookID == expectedBookID, readingVisibilityContextID == contextID else {
                return try viewToolResult("conflict", "书籍、范围或界面已改变，未沿用旧的操作结果。")
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        if command.name == "view_focus" { return try viewToolResult("busy", "当前组合尚未确认这次选择，未宣称点选成功；没有扩大范围或改写资料。") }
        if command.name == "map_fit_objects" { return try viewToolResult("busy", "地图相机尚未确认这次定位；已保留资料，没有宣称定位成功或扩大查看范围。") }
        if command.name == "panel_present" { return try viewToolResult("busy", "当前组合尚未确认面板显示状态；资料与选择保留，未宣称页签已打开。") }
        return try viewToolResult("unsupported", "当前界面未连接此操作；没有改变保存内容。")
    }
}
