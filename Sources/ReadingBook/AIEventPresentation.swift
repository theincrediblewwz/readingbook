import Foundation
import ReadingCore

@MainActor extension AppStore {
    func openPendingAnswerWorkbench(_ url: URL, bookID: String, viewID: String) {
        guard let book, book.id == bookID,
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, query.count == 1,
              query.first?.name == "answer", let answerID = query.first?.value,
              let target = book.chats.first(where: { $0.id == answerID && $0.role == "assistant" })?.pendingWorkbench,
              target.rendererID == viewID, target.source.bookID == bookID, target.source.sourceHash == book.sourceHash,
              enabledViews.contains(where: { $0.id == viewID }) else {
            errorMessage = "这条答复对应的工作台已变化，请从侧栏查看。"; return
        }
        guard !isQueryBusy else { activity = "等当前对话完成后，再打开工作台。"; return }
        guard !editorDirty, positionNoteRequest == nil, positionNoteBinding == nil else {
            errorMessage = "请先完成当前笔记编辑或位置选择，再打开工作台。"; return
        }
        answerEventNavigationTask?.cancel()
        do { try showAnswerWorkbench(target, in: book) }
        catch { errorMessage = error.localizedDescription }
    }

    func showAnswerWorkbench(_ target: ReadingAnswerWorkbenchNavigation, in book: BookProject) throws {
        let viewID = target.rendererID
        let snapshot = try target.source.restore(in: book)
        if let visit = workbenchEvidenceReturn, visit.rendererID == viewID,
           visit.source?.sourceFingerprint == target.source.sourceFingerprint, returnToEvidenceWorkbench() { return }
        if route != viewID || activeComponentView?.issue != nil || activeComponentView?.snapshot?.scopeFingerprint != snapshot.scopeFingerprint {
            try installComponentView(route: viewID, snapshot: snapshot, context: target.source.context)
        }
        if route != viewID || hasWorkspaceAuxiliary { commitWorkspaceRoute(viewID) }
    }

    func openAnswerRelation(_ url: URL, bookID: String, relationID: String) async {
        guard let book, book.id == bookID,
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, query.count == 1,
              query.first?.name == "answer", let answerID = query.first?.value,
              let target = book.chats.first(where: { $0.id == answerID && $0.role == "assistant" })?.relationNavigation,
              let partID = target.graphParts[relationID], target.source.bookID == bookID, target.source.sourceHash == book.sourceHash,
              book.relations.contains(where: { $0.id == relationID }),
              let composition = enabledViews.first(where: { $0.id == target.rendererID })?.composition,
              composition.parts.contains(where: { $0.id == partID && $0.primitive == .relations }),
              (try? CompositionPanelTarget.resolve(partID, in: composition)) != nil else {
            errorMessage = "这条答复对应的关系、原文版本或关系图已变化。"; return
        }
        guard !isQueryBusy else { activity = "等当前对话完成后，再定位关系。"; return }
        guard !editorDirty, positionNoteRequest == nil, positionNoteBinding == nil else {
            errorMessage = "请先完成当前笔记编辑或位置选择，再打开关系。"; return
        }
        answerEventNavigationTask?.cancel()
        let owner = ReadingQueryHostOwner(root: libraryRootURL, bookID: bookID, sourceHash: book.sourceHash, runID: nil)
        let task = Task { [weak self] in
            guard let self, owner.matches(self), !Task.isCancelled else { return }
            do {
                let snapshot = try target.source.restore(in: book)
                let renderer = target.rendererID
                if route != renderer || activeComponentView?.issue != nil {
                    if workbenchEvidenceReturn?.rendererID != renderer || !returnToEvidenceWorkbench() {
                        try installComponentView(route: renderer, snapshot: snapshot, context: target.source.context)
                    }
                }
                if route != renderer || hasWorkspaceAuxiliary { commitWorkspaceRoute(renderer) }
                let data = try JSONSerialization.data(withJSONObject: ["panelID": partID, "state": "open"])
                let result = try await sendWorkspaceCommand(.init(name: "panel_present", arguments: data, revealRelationID: relationID),
                    expectedBookID: bookID, owner: owner)
                let reply = try JSONSerialization.jsonObject(with: result) as? [String: Any]
                guard reply?["ok"] as? Bool == true else {
                    throw ReadingError.invalid(reply?["message"] as? String ?? "当前工作台未能定位这条关系。")
                }
            } catch is CancellationError { }
            catch { if owner.matches(self), !Task.isCancelled { errorMessage = error.localizedDescription } }
        }
        answerEventNavigationTask = task
        await task.value
    }

    func openAnswerRoute(_ url: URL, bookID: String, linkID: String) async {
        guard let book, book.id == bookID,
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, query.count == 1,
              query.first?.name == "answer", let answerID = query.first?.value,
              let target = book.chats.first(where: { $0.id == answerID && $0.role == "assistant" })?.routeNavigation,
              let arrow = target.routes[linkID], target.source.bookID == bookID, target.source.sourceHash == book.sourceHash,
              book.temporalKnowledge?.relationMetadata.contains(where: {
                  $0.id == arrow.versionID && $0.relationID == arrow.relationID && $0.spatial != nil
              }) == true,
              let view = enabledViews.first(where: { $0.id == target.rendererID }) else {
            errorMessage = "这条答复对应的路线、原文版本或地图已变化。可以点答复里的出处。"; return
        }
        if let composition = view.composition {
            guard composition.parts.contains(where: { $0.id == arrow.partID && $0.primitive == .map }),
                  (try? CompositionPanelTarget.resolve(arrow.partID, in: composition)) != nil else {
                errorMessage = "这条答复对应的地图已变化。"; return
            }
        } else if arrow.partID != "map" || ![ComponentKind.map, .timeline].contains(view.kind) {
            errorMessage = "这条答复对应的地图已变化。"; return
        }
        guard !isQueryBusy else { activity = "等当前对话完成后，再定位路线。"; return }
        guard !editorDirty, positionNoteRequest == nil, positionNoteBinding == nil else {
            errorMessage = "请先完成当前笔记编辑或位置选择，再打开路线。"; return
        }
        answerEventNavigationTask?.cancel()
        let owner = ReadingQueryHostOwner(root: libraryRootURL, bookID: bookID, sourceHash: book.sourceHash, runID: nil)
        let task = Task { [weak self] in
            guard let self, owner.matches(self), !Task.isCancelled else { return }
            do {
                let snapshot = try target.source.restore(in: book)
                if route != view.id || activeComponentView?.issue != nil {
                    if workbenchEvidenceReturn?.rendererID != view.id || !returnToEvidenceWorkbench() {
                        try installComponentView(route: view.id, snapshot: snapshot, context: target.source.context)
                    }
                }
                if route != view.id || hasWorkspaceAuxiliary { commitWorkspaceRoute(view.id) }
                let data = try JSONSerialization.data(withJSONObject: ["panelID": arrow.partID, "state": "open"])
                let response = try await sendWorkspaceCommand(.init(name: "panel_present", arguments: data, revealRoute: arrow),
                    expectedBookID: bookID, owner: owner)
                let receipt = try JSONSerialization.jsonObject(with: response) as? [String: Any]
                guard receipt?["ok"] as? Bool == true, receipt?["routeVersionID"] as? String == arrow.versionID else {
                    throw ReadingError.invalid(receipt?["message"] as? String ?? "当前地图未能定位这条路线。")
                }
            } catch is CancellationError { }
            catch { if owner.matches(self), !Task.isCancelled { errorMessage = error.localizedDescription } }
        }
        answerEventNavigationTask = task
        await task.value
    }

    func openAnswerEvent(_ url: URL, bookID: String, eventID: String, dateLink: Bool = false) async {
        guard let book, book.id == bookID,
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, query.count == 1,
              query.first?.name == "answer", let answerID = query.first?.value,
              let target = book.chats.first(where: { $0.id == answerID && $0.role == "assistant" })?.eventNavigation,
              target.source.bookID == bookID, target.source.sourceHash == book.sourceHash,
              dateLink ? target.dateLabels?[eventID] != nil : target.eventIDs.contains(eventID),
              book.events.contains(where: { $0.id == eventID }),
              let view = enabledViews.first(where: { $0.id == target.rendererID }) else {
            errorMessage = "这条链接对应的事件、原文版本或工作台已变化。"; return
        }
        let list = dateLink ? nil : target.eventPanels?[eventID]
        let timeline = target.eventTimelineParts?[eventID]
        answerEventNavigationTask?.cancel()
        let timelineOnly = eventUsesTimelineOnly(dateLink || target.timelineEventIDs?.contains(eventID) == true, in: view, partID: timeline)
        if let list {
            guard view.composition?.parts.contains(where: { $0.id == list && [.objectList, .table].contains($0.primitive) }) == true else {
                errorMessage = "这个事件原来所在的清单已变化，请从工作台查看。"; return
            }
        } else if let timeline {
            guard let composition = view.composition,
                  composition.parts.contains(where: { $0.id == timeline && $0.primitive == .timeline }),
                  (try? CompositionPanelTarget.resolve(timeline, in: composition)) != nil else {
                errorMessage = "这条答复引用的时间轴已移除或更换。可以点答复里的页码查看原文。"; return
            }
        } else if !supportsEventNavigation(view, timelineOnly: timelineOnly) {
            errorMessage = "这条链接所用的时间轴已变化，请从工作台查看。"; return
        }
        guard !isQueryBusy else { activity = "等当前对话完成后，再点阶段定位。"; return }
        let owner = ReadingQueryHostOwner(root: libraryRootURL, bookID: bookID, sourceHash: book.sourceHash, runID: nil)
        let task = Task { [weak self] in
            guard let self, owner.matches(self), !Task.isCancelled else { return }
            do {
                let snapshot = try target.source.restore(in: book)
                if dateLink {
                    let plan = try ReadingEventPresentationPlan.resolve(eventID: eventID, in: book, snapshot: snapshot,
                        preferredAxis: preferredEventAxis(in: view, timelinePartID: timeline),
                        allowsFullIdentity: snapshot.scope == .book, timelineOnly: true, focusDate: true)
                    guard plan.acceptsSavedDateLabel(target.dateLabels?[eventID]) else {
                        throw ReadingError.invalid("这条日期在保存该回答后已更新，请从工作台查看现在的日期。")
                    }
                }
                if route != target.rendererID || activeComponentView?.issue != nil || activeComponentView?.snapshot?.scopeFingerprint != snapshot.scopeFingerprint {
                    try installComponentView(route: target.rendererID, snapshot: snapshot, context: target.source.context)
                }
                if route != target.rendererID || hasWorkspaceAuxiliary { commitWorkspaceRoute(target.rendererID) }
                if let list {
                    try await openAnswerListEvent(eventID, in: list, renderer: view.id, book: book, owner: owner, snapshot: snapshot)
                } else {
                    _ = try await presentUserReadingEvent(eventID, revealPanels: true,
                        timelineOnly: timelineOnly,
                        focusDate: dateLink, timelinePartID: timeline)
                }
            } catch is CancellationError { }
            catch { if owner.matches(self), !Task.isCancelled { errorMessage = error.localizedDescription } }
        }
        answerEventNavigationTask = task
        await task.value
    }

    private func openAnswerListEvent(_ id: String, in part: String, renderer: String, book: BookProject,
                                     owner: ReadingQueryHostOwner, snapshot: ReadingQuerySnapshot) async throws {
        _ = try await readSettledWorkspaceAfterOpening(renderer, owner: owner)
        let focus = try await performReadingViewAction("view_focus", data: JSONSerialization.data(withJSONObject: ["objectID": id, "partID": part]),
            expectedBookID: book.id, sourceHash: book.sourceHash, owner: owner, querySnapshot: snapshot)
        guard (try JSONSerialization.jsonObject(with: focus) as? [String: Any])?["ok"] as? Bool == true else {
            throw ReadingError.invalid("这条事件已不在清单当前的筛选结果里，可点答复里的页码查看出处。")
        }
        let arguments = try JSONSerialization.data(withJSONObject: ["panelID": part, "state": "open"])
        let command = WorkspaceAICommand(name: "panel_present", arguments: arguments, revealPanelObjectID: id)
        let presented = try await sendWorkspaceCommand(command, expectedBookID: book.id, owner: owner)
        guard (try JSONSerialization.jsonObject(with: presented) as? [String: Any])?["ok"] as? Bool == true else {
            throw ReadingError.invalid("已选中事件，清单尚未打开。可从工作台展开该卡。")
        }
    }

    private func supportsEventNavigation(_ view: ViewDefinition, timelineOnly: Bool = false) -> Bool {
        if let composition = view.composition {
            let mapGroups = Set(composition.parts.filter { $0.primitive == .map }.map(\.timeGroup))
            return composition.parts.contains { $0.primitive == .timeline && (timelineOnly || mapGroups.contains($0.timeGroup)) }
        }
        return view.kind == .map || view.kind == .timeline
    }

    private func preferredEventAxis(in view: ViewDefinition?, timelinePartID: String?) -> String? {
        guard let timelinePartID else { return makeReadingWorkspaceSnapshot()?.timeAxis }
        guard view?.id == route, let rendered = renderedCompositionState, rendered.contextID == readingVisibilityContextID,
              let part = view?.composition?.parts.first(where: { $0.id == timelinePartID && $0.primitive == .timeline }) else { return nil }
        return rendered.readingPosition?.clocks[part.timeGroup]?.axis
    }

    private func eventUsesTimelineOnly(_ requested: Bool, in view: ViewDefinition?, partID: String?) -> Bool {
        if requested { return true }
        guard let partID, let parts = view?.composition?.parts,
              let timeline = parts.first(where: { $0.id == partID && $0.primitive == .timeline }) else { return false }
        return !parts.contains { $0.primitive == .map && $0.timeGroup == timeline.timeGroup }
    }

    /// A reader's explicit stage click uses the same goal, projection and fit
    /// as the model action. It sends no model request and grants no new data.
    func presentUserReadingEvent(_ id: String, revealPanels: Bool = false, timelineOnly requestedTimelineOnly: Bool = false, focusDate: Bool = false,
                                 timelinePartID: String? = nil) async throws -> Bool {
        guard let book, let active = activeComponentView, active.issue == nil, let snapshot = active.snapshot else {
            throw ReadingError.invalid("当前组件的原文范围尚未准备好。")
        }
        let owner = ReadingQueryHostOwner(root: libraryRootURL, bookID: book.id, sourceHash: book.sourceHash, runID: nil)
        let view = enabledViews.first { $0.id == route }
        let timelineOnly = eventUsesTimelineOnly(requestedTimelineOnly, in: view, partID: timelinePartID)
        let plan = try ReadingEventPresentationPlan.resolve(eventID: id, in: book, snapshot: snapshot,
            preferredAxis: preferredEventAxis(in: view, timelinePartID: timelinePartID),
            allowsFullIdentity: snapshot.scope == .book, timelineOnly: timelineOnly, focusDate: focusDate)
        var args = ["eventID": id, "expectedVersion": plan.version]
        if timelineOnly { args["target"] = "timeline" }
        if let timelinePartID { args["timelinePartID"] = timelinePartID }
        let data = try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])
        let returned = try await presentReadingEvent(args, data: data, book: book, owner: owner, snapshot: snapshot,
            revealPanels: revealPanels, raiseDetail: !focusDate, focusDate: focusDate)
        let result = try JSONSerialization.jsonObject(with: returned) as! [String: Any]
        try Task.checkCancellation()
        guard result["ok"] as? Bool == true else {
            throw ReadingError.invalid(result["message"] as? String ?? "阶段尚未切换，已有资料保留。")
        }
        if result["standaloneTimeline"] as? Bool == true {
            if focusDate { activity = "已定位时间轴上的日期。"; return true }
            if timelineOnly { activity = "已定位时间轴上的事件。"; return true }
            let located = result["cameraStatus"] as? String == "success"
            activity = located ? "已选中阶段并定位地图位置。" : "已选中阶段；地图缺少可靠位置。"
            return located
        }
        let actual = try await readSettledWorkspaceAfterOpening(route, owner: owner)
        try Task.checkCancellation()
        let complete = plan.missing(in: actual, timeGroup: result["timelineTimeGroup"] as? String).isEmpty
            && (timelineOnly || result["cameraStatus"] as? String == "success")
        if timelineOnly { activity = complete ? "已定位时间轴上的事件。" : "时间轴上的事件定位尚未确认。" }
        else { activity = complete ? "已显示这一阶段的完整出处和已有行动。" : "已切换阶段；地图仍有未显示的内容，可收起浮层或调整取景。" }
        return complete
    }

    /// An event identity is the model's intent. Source span, linked clocks and
    /// camera work are deterministic host operations, using the saved facts.
    func presentReadingEvent(_ args: [String: Any], data: Data, book: BookProject,
                             owner: ReadingQueryHostOwner?, snapshot: ReadingQuerySnapshot?, queryContext: ReadingContext? = nil,
                             revealPanels: Bool = false, raiseDetail: Bool = false, focusDate: Bool = false) async throws -> Data {
        let timelinePartID = args["timelinePartID"] as? String
        guard Set(args.keys).isSubset(of: ["eventID", "expectedVersion", "target", "timelinePartID"]), let id = args["eventID"] as? String,
              let version = args["expectedVersion"] as? String, let snapshot,
              args["timelinePartID"] == nil || timelinePartID.map({ !$0.isEmpty && $0.utf8.count <= 128 }) == true,
              args["target"] == nil || args["target"] as? String == "timeline" else {
            return try viewToolResult("invalid_arguments", "缺少本轮事件身份或版本，未改变界面。")
        }
        guard !editorDirty else { return try viewToolResult("needs_confirmation", "请先处理未保存笔记。") }
        let view = hasWorkspaceAuxiliary ? nil : enabledViews.first(where: { $0.id == route })
        let timelineOnly = eventUsesTimelineOnly(args["target"] as? String == "timeline", in: view, partID: timelinePartID)
        guard let view, supportsEventNavigation(view, timelineOnly: timelineOnly), view.composition != nil || revealPanels || timelineOnly else {
            return try viewToolResult("unsupported", timelineOnly ? "请打开包含时间轴的已有工作台。" : "请打开地图与时间轴联动的已有工作台。")
        }
        if timelinePartID != nil, view.composition == nil {
            return try viewToolResult("unsupported", "当前工作台只有内置时间轴，可直接定位事件。")
        }
        let revision = currentBookRevision, renderer = route
        let plan = try ReadingEventPresentationPlan.resolve(eventID: id, in: book, snapshot: snapshot,
            preferredAxis: preferredEventAxis(in: view, timelinePartID: timelinePartID),
            allowsFullIdentity: snapshot.scope == .book, timelineOnly: timelineOnly, focusDate: focusDate)
        guard version == plan.version else { return try viewToolResult("conflict", "已有事件已被修改，请重新取得资料；未沿用旧版本。") }
        func currentScopeMatches() -> Bool {
            guard let state = activeComponentView, state.route == renderer, state.issue == nil,
                  let mounted = state.snapshot else { return false }
            return view.composition == nil && timelineOnly
                ? mounted.sharesReadingScope(with: snapshot) : mounted.scopeFingerprint == snapshot.scopeFingerprint
        }
        if !currentScopeMatches() {
            let host = owner ?? ReadingQueryHostOwner(root: libraryRootURL, bookID: book.id, sourceHash: book.sourceHash, runID: nil)
            let opening = try JSONSerialization.data(withJSONObject: ["viewID": renderer, "confirmationOnly": true])
            let opened = try await performReadingComponentAction("component_show", data: opening, owner: host,
                session: .init(snapshot: snapshot, context: queryContext))
            guard host.matches(self), route == renderer, currentBookRevision == revision else { throw CancellationError() }
            let receipt = try JSONSerialization.jsonObject(with: opened) as! [String: Any]
            guard receipt["opened"] as? Bool == true else { return opened }
        }
        guard currentScopeMatches() else {
            return try viewToolResult("conflict", "当前工作台的本轮原文范围尚未就绪，未选择旧范围内的事件。")
        }
        let contextID = readingVisibilityContextID
        let command = WorkspaceAICommand(name: "view_show_event", arguments: data, timeWindow: plan.window, eventID: id, timelinePartID: timelinePartID,
            revealEventPanels: revealPanels || timelineOnly, raiseEventDetail: raiseDetail, timelineOnly: timelineOnly, focusDate: focusDate)
        let response = try await sendWorkspaceCommand(command, expectedBookID: book.id, owner: owner)
        var receipt = try JSONSerialization.jsonObject(with: response) as! [String: Any]
        guard receipt["ok"] as? Bool == true else { return response }
        guard owner?.matches(self) ?? !Task.isCancelled, readingVisibilityContextID == contextID,
              currentBookRevision == revision else { throw CancellationError() }
        if view.composition == nil { return response }
        receipt["rendererID"] = renderer
        if timelineOnly {
            receipt["timelineOnly"] = true
            receipt["cameraStatus"] = "not_requested"
            return try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
        }
        // Fitting reuses the production map operation, after its filtered data
        // projection has settled. It does not consume another model request.
        let fitArgs = try JSONSerialization.data(withJSONObject: ["objectIDs": [id]])
        let fitResponse = try await performReadingViewAction("map_fit_objects", data: fitArgs, expectedBookID: book.id,
            sourceHash: book.sourceHash, owner: owner, querySnapshot: snapshot, mapTimeGroup: receipt["timelineTimeGroup"] as? String)
        guard owner?.matches(self) ?? !Task.isCancelled, readingVisibilityContextID == contextID,
              currentBookRevision == revision else { throw CancellationError() }
        let fit = try JSONSerialization.jsonObject(with: fitResponse) as! [String: Any]
        receipt["cameraStatus"] = fit["status"]
        receipt["message"] = "已按事件的已存时间或原文先后选择并筛选；地图和行动是否可见以随后实际画面回执为准。"
        return try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
    }
}
