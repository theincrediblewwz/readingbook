import Foundation
import XCTest
@testable import ReadingCore

final class ReadingEventPresentationTests: XCTestCase {
    private func fixture() throws -> BookProject {
        let names = ["火攻", "登岸", "追击", "伏兵", "截击", "义释", "南郡", "结局"]
        let units = names.enumerated().map { SourceUnit(id: "u\($0.offset)", order: 50 + $0.offset, chapter: "战役", page: 51 + $0.offset,
            text: "战役\($0.element)，甲地乙地。") }
        var b = BookProject(title: "完整阶段", originalName: "fixture.txt", sourceHash: "saved-source", units: units)
        PluginEngine.seed(&b)
        let proofs = units.map { Evidence(unitID: $0.id, quote: $0.text) }
        b.entities = [.init(id: "a", typeID: "place", name: "甲地", latitude: 30, longitude: 110, evidence: [proofs[0]]),
                      .init(id: "b", typeID: "place", name: "乙地", latitude: 31, longitude: 111, evidence: [proofs[0]])]
        b.events = [.init(id: "parent", name: "战役", evidence: [proofs[7]])] + (1...7).map { phase -> KnowledgeEvent in
            .init(id: "phase\(phase)", name: names[phase-1], placeIDs: ["a"], evidence: phase == 1 ? Array(proofs.prefix(2)) : [proofs[phase-1]])
        }
        b.relations = [.init(id: "action", fromID: "a", toID: "b", label: "登岸", evidence: [proofs[1]])]
        let anchors = try units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: b.sourceHash, unitID: $0.id, quote: $0.text, in: b) }
        let metadata = (1...7).map { (phase: Int) -> EventTemporalMetadata in
            .init(eventID: "phase\(phase)", kind: phase == 1 ? "fire" : "event", parentEventID: "parent", phaseOrder: phase,
                  sourceAnchorIDs: phase == 1 ? Array(anchors.prefix(2).map(\.id)) : [anchors[phase-1].id], assertion: .explicit)
        }
        b.temporalKnowledge = .init(anchors: anchors, eventMetadata: metadata, relationMetadata: [
            .init(id: "action-meta", relationID: "action", validity: .init(), sourceAnchorIDs: [anchors[1].id],
                  assertion: .explicit, spatial: .init(kind: "march", eventID: "phase1"))])
        return b
    }
    private func json(_ s: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(s.utf8)) as! [String: Any] }
    private func session(_ b: BookProject, host: ReadingHostToolAccess? = nil) throws -> ReadingQuerySession {
        .init(snapshot: try .freeze(scope: .book, in: b), history: [], loader: nil, providedDocuments: [:], project: b, hostTools: host)
    }
    private func workspace(_ b: BookProject, complete: Bool = true, state: ReadingWorkspaceObservationStatus = .ready) -> ReadingWorkspaceSnapshot {
        .init(bookID: b.id, sourceHash: b.sourceHash, rendererID: "saved-map", selectedObjectIDs: ["phase1"],
              visibleObjects: .init(rendererID: "saved-map", objectIDs: ["phase1"]),
              mapViewports: [.init(partID: "map", latitude: 30, longitude: 110, latitudeDelta: 3, longitudeDelta: 3,
                                   objectIDs: ["phase1"], visibleRouteIDs: complete ? ["action"] : [], projectedRouteIDs: complete ? ["action"] : [])],
              timeWindows: [.init(groupID: "story", axis: "narrative-domain:source-order", from: 50, to: complete ? 51 : 50, current: 50)], observationStatus: state)
    }
    private func host(_ feed: EventPresentationFeed) -> ReadingHostToolAccess {
        .init(viewActions: ["view_show_event"], performViewAction: { name, data in try await feed.apply(name, data) },
              readWorkspace: { await feed.read() }, readWorkspaceAfterOpening: { _ in await feed.read() })
    }

    func testWorkspaceRequestSeparatesReferenceQuestionsFromCommands() {
        let explanations = [
            "请只依据当前工作台和本次原文范围，解释事件先后，给我一处能点回去的原句。",
            "时间轴上哪个事件发生在前？",
            "在地图上能看到哪些已经展示的人物路线？",
            "怎样在时间轴上定位原文？",
            "请在时间轴上不要打开详情，只解释两段。",
            "解释原书里「请打开地图，然后定位」的含义。",
            "Explain what happened before this step. Leave the view unchanged."
        ]
        for question in explanations {
            XCTAssertEqual(ReadingWorkspaceQuestion.interpret(question, isInWorkspace: true), .keepOpen, question)
        }
        let timelineRequests = [
            "把「起航」定位到当前工作台的时间轴上。",
            "请先解释这一段，再在时间轴上标出它。",
            "請再次定位到時間軸上的第一條記錄。",
            "Please locate this event on the timeline and explain its source."
        ]
        for question in timelineRequests {
            XCTAssertEqual(ReadingWorkspaceQuestion.interpret(question, isInWorkspace: true), .locateInTimeline, question)
        }
        for question in ["在地图与时间轴上展示这一事件。", "給我一個時間軸，解釋事件先後。",
                         "把两种论证放进现有工作台，再加一张对照卡。", "解释这一段并保存为本书笔记。"] {
            XCTAssertEqual(ReadingWorkspaceQuestion.interpret(question, isInWorkspace: true), .automatic, question)
        }
    }

    func testFunctionalExplanationCannotStartAnEventPresentationAndKeepsReadTools() async throws {
        var book = try fixture()
        let combined = ViewDefinition(id: "saved-map", title: "已打开的读法", kind: .knowledge, rendererID: "reading.composition",
            composition: .init(sources: [.init(id: "records", collection: .events)],
                parts: [.init(id: "clock", primitive: .timeline, sourceID: "records")],
                layout: [.init(id: "root", kind: .part, partID: "clock")], rootID: "root"))
        let builtIn = ViewDefinition(id: "manual-map", title: "时间与地图", kind: .map)
        book.views += [combined, builtIn]
        for view in [combined, builtIn] { try await checkExplanation(in: book, viewID: view.id) }
    }

    private func checkExplanation(in book: BookProject, viewID: String) async throws {
        var mounted = workspace(book)
        mounted.rendererID = viewID
        mounted.visibleObjects?.rendererID = viewID
        let screen = mounted, feed = EventPresentationFeed(screen)
        let access = ReadingHostToolAccess(viewActions: ["components_list", "component_show", "view_show_event", "map_fit_objects"],
            performViewAction: { name, data in try await feed.apply(name, data) }, readWorkspace: { screen })
        var context = ReadingContext(unitID: "u0", page: 51)
        context.queryRange = .init(pageStart: 51, pageEnd: 52)
        var round = 0
        let result = try await ReadingAnswerEngine.run(question: "请根据这个工作台和原文解释前后顺序，给一个出处。",
            project: book, settings: .init(model: "fixture", maxOutputTokens: 6000), documents: [:], context: context,
            scope: .range, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 200_000, remainingRequests: 4, workspace: screen, hostTools: access,
            preferences: .init(interaction: .functional, style: .mentor)) { messages, tools, _, _ in
            round += 1
            let names = Set(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
            XCTAssertTrue(names.isSuperset(of: ["components_list", "workspace_context_get", "source_read"]))
            XCTAssertTrue(names.isDisjoint(with: ["component_show", "view_show_event", "map_fit_objects"]))
            if round == 1 {
                XCTAssertTrue(messages.contains { ($0["content"] as? String)?.contains("战役登岸，甲地乙地。") == true })
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
                    .init(id: "wrong-presentation", type: "function", function: .init(name: "view_show_event", arguments: #"{"eventID":"phase1"}"#))
                ], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            let receipt = messages.last { $0["role"] as? String == "tool" }?["content"] as? String
            XCTAssertTrue(receipt?.contains("本轮在当前画面解读") == true)
            return .init(message: .init(role: "assistant", content: "先发生火攻[unit:u0]，随后登岸[unit:u1]。",
                refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
        }
        XCTAssertEqual(round, 2)
        XCTAssertEqual(Set(result.message.evidence.map(\.unitID)), ["u0", "u1"])
        let calls = await feed.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testExplicitTimelineUsesCurrentRendererWithoutOpeningItAgain() async throws {
        let book = try fixture()
        var observed = workspace(book)
        observed.mapViewports = nil
        let screen = observed
        let feed = EventPresentationFeed(screen)
        let access = ReadingHostToolAccess(viewActions: ["component_show", "view_show_event"],
            performViewAction: { name, data in
                XCTAssertEqual(name, "view_show_event")
                return try await feed.apply(name, data)
            }, readWorkspace: { screen }, readWorkspaceAfterOpening: { _ in screen })
        var current = try session(book, host: access)
        current.workspace = screen
        current.workspaceRequest = .locateInTimeline
        let answer = try json(await current.execute(name: "view_show_event", arguments: ["eventID": "phase1", "viewID": "saved-map"], maximumBytes: 12_000))
        XCTAssertEqual((answer["goal"] as? [String: Any])?["target"] as? String, "timeline")
        XCTAssertEqual(answer["complete"] as? Bool, true)
        let calls = await feed.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try json(String(decoding: XCTUnwrap(calls.first), as: UTF8.self))["target"] as? String, "timeline")
        XCTAssertNil(try current.presentationRepairFeedback())
    }

    func testTimelineTargetUsesTheClickedPartOrOneOpenClock() {
        let main = CompositionPart(id: "main-axis", primitive: .timeline, sourceID: "all", timeGroup: "main")
        let dates = CompositionPart(id: "date-axis", primitive: .timeline, sourceID: "dates", timeGroup: "review")
        let peer = CompositionPart(id: "main-peer", primitive: .timeline, sourceID: "part", timeGroup: "main")
        let choices = [main, dates, peer]
        XCTAssertEqual(ReadingEventPresentationPlan.targetTimeline(choices, requestedID: dates.id, openIDs: [main.id])?.id, dates.id)
        XCTAssertEqual(ReadingEventPresentationPlan.targetTimeline(choices, requestedID: nil, openIDs: [dates.id])?.id, dates.id)
        XCTAssertEqual(ReadingEventPresentationPlan.targetTimeline(choices, requestedID: nil, openIDs: [peer.id])?.id, peer.id)
        XCTAssertNil(ReadingEventPresentationPlan.targetTimeline(choices, requestedID: nil, openIDs: [main.id, dates.id]))
        XCTAssertNil(ReadingEventPresentationPlan.targetTimeline(choices, requestedID: "removed", openIDs: [main.id]))
    }

    func testAnswerLinkRecordsTheConfirmedTimelineAndChecksItsOwnWindow() async throws {
        let book = try fixture()
        var other = workspace(book)
        other.mapViewports = nil
        var current = other
        current.timeWindows?.append(.init(groupID: "review", axis: "narrative-domain:source-order", from: 50, to: 51, current: 50))
        other.timeWindows?.append(.init(groupID: "review", axis: "narrative-domain:source-order", from: 54, to: 54, current: 54))
        let arguments = ["eventID": "phase1", "timelinePartID": "dates"]
        for (screen, complete) in [(other, false), (current, true)] {
            let access = ReadingHostToolAccess(viewActions: ["view_show_event"], performViewAction: { name, data in
                XCTAssertEqual(name, "view_show_event")
                let supplied = try JSONSerialization.jsonObject(with: data) as? [String: String]
                XCTAssertEqual(supplied?["timelinePartID"], "dates")
                XCTAssertNil(supplied?["target"])
                return Data(#"{"ok":true,"status":"success","rendererID":"saved-map","timelineOnly":true,"timelinePartID":"dates","timelineTimeGroup":"review","timelineAxis":"narrative-domain:source-order"}"#.utf8)
            }, readWorkspace: { screen })
            var s = try session(book, host: access)
            let receipt = try json(try await s.execute(name: "view_show_event", arguments: arguments, maximumBytes: 14_000))
            XCTAssertEqual(receipt["complete"] as? Bool, complete)
            XCTAssertEqual((receipt["goal"] as? [String: Any])?["target"] as? String, "timeline")
            if complete {
                var message = ChatMessage(role: "assistant", content: "定位火攻。")
                let confirmed = try XCTUnwrap(s.confirmedAnswerEvent)
                ReadingWorkbenchAnswerContext.bindLinks(in: &message, snapshot: s.snapshot, context: nil, observed: nil, confirmed: confirmed)
                let saved = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
                XCTAssertEqual(saved.eventNavigation?.eventTimelineParts, ["phase1": "dates"])
                XCTAssertEqual(saved.eventNavigation?.timelineEventIDs, ["phase1"])
            } else {
                XCTAssertNil(s.confirmedAnswerEvent)
                XCTAssertEqual(receipt["missing"] as? [String], ["complete_source_window"])
            }
        }
    }

    func testConfirmedEventTitleAndDateBothLinkToTheirVerifiedTimeline() throws {
        let book = try fixture()
        let snapshot = try session(book).snapshot
        let confirmed = ReadingConfirmedEventLink(rendererID: "workbench", id: "phase1", title: "卸货完毕", timelineOnly: true,
                                                  dateLabel: "原文月日 · June 2", timelinePartID: "dates")
        var answer = ChatMessage(role: "assistant", content: "已定位卸货完毕，日期见[六月二日](date:phase1)。")
        ReadingWorkbenchAnswerContext.bindLinks(in: &answer, snapshot: snapshot, context: nil, observed: nil, confirmed: confirmed)
        XCTAssertTrue(answer.content.contains("[卸货完毕](readingbook://book/\(book.id)/event/phase1?answer=\(answer.id))"))
        XCTAssertTrue(answer.content.contains("/date/phase1?answer=\(answer.id)"))
        XCTAssertEqual(answer.eventNavigation?.eventIDs, ["phase1"])
        XCTAssertEqual(answer.eventNavigation?.dateLabels, ["phase1": "原文月日 · June 2"])
        XCTAssertEqual(answer.eventNavigation?.eventTimelineParts, ["phase1": "dates"])

        var dateOnly = ChatMessage(role: "assistant", content: "日期见[六月二日](date:phase1)。")
        ReadingWorkbenchAnswerContext.bindLinks(in: &dateOnly, snapshot: snapshot, context: nil, observed: nil, confirmed: confirmed)
        XCTAssertFalse(dateOnly.content.contains("/event/phase1?answer="))
        XCTAssertEqual(dateOnly.eventNavigation?.eventTimelineParts, ["phase1": "dates"])
    }

    func testParentLookupReturnsOnlyOrderedChildrenAndNoSourcePermissions() async throws {
        let b = try fixture(); var s = try session(b)
        let result = try json(try await s.execute(name: "events_query", arguments: ["parentEventID": "parent", "limit": 20], maximumBytes: 20_000))
        let rows = try XCTUnwrap(result["items"] as? [[String: Any]])
        XCTAssertEqual(rows.compactMap { ($0["object"] as? [String: Any])?["id"] as? String }, (1...7).map { "phase\($0)" })
        XCTAssertEqual(rows.count, 7); XCTAssertFalse(result["nextOffset"] is Int)
        XCTAssertEqual(s.sourceReferences.count, 0); XCTAssertTrue(s.sourceExcerpts.isEmpty)
        let empty = try json(try await s.execute(name: "events_query", arguments: ["parentEventID": "absent"], maximumBytes: 8000))
        XCTAssertEqual((empty["items"] as? [[String: Any]])?.count, 0)
    }
    func testHiddenParentCannotBeRecoveredByChildQuery() async throws {
        let b = try fixture(), snap = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u0", page: 51))
        var s = ReadingQuerySession(snapshot: snap, history: [], loader: nil, providedDocuments: [:], project: b)
        let result = try await s.execute(name: "events_query", arguments: ["parentEventID": "parent"], maximumBytes: 8000)
        XCTAssertEqual((try json(result)["items"] as? [[String: Any]])?.count, 0)
        XCTAssertFalse(result.contains("parent")); XCTAssertEqual(s.sourceReferences.count, 0)
        for bad: Any in [true, 1, " "] {
            do { _ = try await s.execute(name: "events_query", arguments: ["parentEventID": bad], maximumBytes: 8000); XCTFail("invalid parent") } catch {}
        }
    }
    func testPlanUsesCompleteOwnProofAndSharedActionWithoutChangingKnowledge() throws {
        let b = try fixture(), snap = try ReadingQuerySnapshot.freeze(scope: .book, in: b)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(b), plan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: snap)
        XCTAssertEqual(plan.window.from, 50); XCTAssertEqual(plan.window.to, 51); XCTAssertEqual(plan.window.cursor, 50)
        XCTAssertEqual(plan.knownRouteIDs, ["action"]); XCTAssertEqual(plan.sourceUnitIDs, ["u0", "u1"])
        XCTAssertEqual(try encoder.encode(b), before)
        XCTAssertEqual(ReadingEventPresentationPlan.sourceWindow(.init(narrativeStart: 50, narrativeEnd: 51, narrativeDomain: "source-order")), plan.window)
        XCTAssertNil(ReadingEventPresentationPlan.sourceWindow(.init(start: .init(year: 208))))
    }
    func testStoredPointCannotHideTheSecondSavedActionOfAMultiPageEvent() throws {
        var b = try fixture()
        b.temporalKnowledge?.eventMetadata[0].extent = .init(precision: .narrative, uncertainty: .exact,
            narrativeStart: 50, assertion: .explicit, narrativeDomain: "source-order")
        b.relations.append(.init(id: "first-action", fromID: "a", toID: "b", label: "出发", evidence: [b.events[1].evidence[0]]))
        let anchorID = b.temporalKnowledge!.anchors[0].id
        b.temporalKnowledge?.relationMetadata.append(.init(id: "first-action-meta", relationID: "first-action",
            validity: .init(precision: .narrative, uncertainty: .exact, narrativeStart: 50, assertion: .explicit, narrativeDomain: "source-order"),
            sourceAnchorIDs: [anchorID], assertion: .explicit, spatial: .init(kind: "march", eventID: "phase1")))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(b), plan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: .freeze(scope: .book, in: b))
        XCTAssertEqual(plan.window.from, 50); XCTAssertEqual(plan.window.to, 51)
        XCTAssertEqual(plan.knownRouteIDs, ["action", "first-action"])
        var state = workspace(b); state.mapViewports?[0].visibleRouteIDs = ["first-action"]
        state.mapViewports?[0].projectedRouteIDs = ["first-action"]
        XCTAssertTrue(plan.missing(in: state).contains("known_actions_projected"))
        XCTAssertTrue(plan.missing(in: state).contains("known_actions_visible"))
        XCTAssertEqual(try encoder.encode(b), before)
    }
    func testCompleteSourcePlanAccountsForAdmittedMetadataAnchors() throws {
        var b = try fixture()
        b.events[1].evidence = [b.events[1].evidence[1]]
        let anchorID = b.temporalKnowledge!.anchors[0].id
        b.temporalKnowledge?.eventMetadata[0].sourceAnchorIDs = [anchorID]
        b.temporalKnowledge?.eventMetadata[0].extent = .init(precision: .narrative, uncertainty: .exact,
            narrativeStart: 50, assertion: .explicit, narrativeDomain: "source-order")
        let plan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: .freeze(scope: .book, in: b))
        XCTAssertEqual(plan.window.from, 50); XCTAssertEqual(plan.window.to, 51)
        XCTAssertEqual(plan.sourceUnitIDs, ["u0", "u1"])
        XCTAssertEqual(plan.knownRouteIDs, ["action"])
        let page = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u1", page: 52))
        let partial = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: page)
        XCTAssertEqual(partial.sourceUnitIDs, ["u1"], "An unshared metadata anchor must not become a source permission")
        XCTAssertEqual(partial.window.from, 51); XCTAssertEqual(partial.window.to, 51)
    }
    func testReadingEngineCanActuallyShowAnExistingEventAndObserveCompletion() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b))
        var round = 0
        _ = try await ReadingAnswerEngine.run(question: "把火攻展示在地图与时间轴上", project: b,
            settings: .init(model: "fixture", maxOutputTokens: 6000), documents: [:], context: .init(unitID: "u0", page: 51),
            scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 200_000, remainingRequests: 3, hostTools: host(feed)) { messages, tools, _, _ in
            round += 1
            let names = Set(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
            XCTAssertTrue(names.contains("view_show_event")); XCTAssertTrue(names.contains("workspace_context_get"))
            XCTAssertFalse(names.contains("knowledge_apply")); XCTAssertFalse(names.contains("graph_apply"))
            if round == 1 {
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
                    .init(id: "event", type: "function", function: .init(name: "view_show_event", arguments: #"{"eventName":"火攻"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            let raw = try XCTUnwrap(messages.last(where: { $0["role"] as? String == "tool" })?["content"] as? String)
            let receipt = try self.json(raw)
            XCTAssertEqual(receipt["complete"] as? Bool, true)
            XCTAssertEqual(receipt["observed"] as? Bool, true)
            XCTAssertEqual((receipt["goal"] as? [String: Any])?["to"] as? Int, 51)
            return .init(message: .init(role: "assistant", content: "已展示已有阶段。", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
        }
        XCTAssertEqual(round, 2); let calls = await feed.calls; XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try json(String(decoding: calls[0], as: UTF8.self))["eventID"] as? String, "phase1")
    }
    func testMeasuredScreenCanBePublishedWithSourceExplanationWithoutAnExtraRequest() async throws {
        let book = try fixture()
        var live = workspace(book)
        live.visibleObjects?.contextID = "current-render"
        live.mapViewports?[0].measuredRouteIDs = ["action"]
        live.mapViewports?[0].fullyVisibleRouteIDs = []
        let screen = live
        let feed = EventPresentationFeed(screen)
        let access = host(feed)
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "定位火攻并说说原文是什么顺序", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 6_000), documents: [:], context: nil, scope: .book,
            history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil, operationLimit: 200_000,
            remainingRequests: 6, hostTools: access, preferences: .init(interaction: .functional, style: .mentor)) { messages, _, _, _ in
                requests += 1
                if requests == 1 {
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
                        .init(id: "event", type: "function", function: .init(name: "view_show_event", arguments: #"{"eventID":"phase1","answerMode":"source_explanation"}"#))], reasoning_content: nil),
                        finishReason: "tool_calls", tokenCost: 20)
                }
                let returned = try XCTUnwrap(messages.last(where: { $0["role"] as? String == "tool" })?["content"] as? String)
                let modelReceipt = try self.json(returned)
                XCTAssertNil(modelReceipt["actualView"])
                XCTAssertNotNil(modelReceipt["eventContext"])
                XCTAssertTrue(returned.contains("请只提交解读小说的正文"))
                return .init(message: .init(role: "assistant", content: "原文先叙火攻，再叙登岸。[unit:u0][unit:u1]",
                    refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 2)
        XCTAssertTrue(result.message.content.contains("第51页") || result.message.content.contains("第 51 页"))
        XCTAssertTrue(result.message.content.contains("甲地 → 乙地"))
        XCTAssertTrue(result.message.content.contains("只露出一段"))
        XCTAssertFalse(result.message.content.contains(ReadingEventCloseout.marker))
        XCTAssertEqual(result.message.evidence.map(\.unitID), ["u0", "u1"])
    }

    func testSourceOnlyReviewCannotDropTheVerifiedDisplayParagraph() async throws {
        let book = try fixture()
        var live = workspace(book)
        live.visibleObjects?.contextID = "current-render"
        live.mapViewports?[0].measuredRouteIDs = ["action"]
        live.mapViewports?[0].fullyVisibleRouteIDs = []
        let access = host(EventPresentationFeed(live))
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "定位火攻，软件说明画面，AI解释原文", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 6_000), documents: [:], context: nil, scope: .book,
            history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil, operationLimit: 200_000,
            remainingRequests: 6, hostTools: access, preferences: .init(interaction: .functional, style: .mentor)) { messages, _, _, _ in
                requests += 1
                if requests == 1 {
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
                        .init(id: "event", type: "function", function: .init(name: "view_show_event",
                            arguments: #"{"eventID":"phase1","answerMode":"source_explanation"}"#))], reasoning_content: nil),
                        finishReason: "tool_calls", tokenCost: 20)
                }
                let reply: String
                if requests == 2 {
                    reply = "时间轴已经就位。原文先叙登岸。[unit:u0]"
                } else {
                    let instructions = messages.last?["content"] as? String ?? ""
                    XCTAssertTrue(instructions.contains("你只审核原文解读"))
                    XCTAssertTrue(instructions.contains("\"requiredChecks\":[]"))
                    reply = #"{"answer":"原文先叙火攻，再叙登岸。[unit:u0][unit:u1]","checks":{},"issues":[]}"#
                }
                return .init(message: .init(role: "assistant", content: reply, refusal: nil, tool_calls: nil, reasoning_content: nil),
                    finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 3)
        XCTAssertTrue(result.message.content.contains("甲地 → 乙地"))
        XCTAssertTrue(result.message.content.contains("原文先叙火攻"))
        XCTAssertFalse(result.message.content.contains("时间轴已经就位"))
    }

    func testFocusedComparisonPreservesOtherParagraphsAndTheirEvidence() async throws {
        let book = try fixture()
        var screen = workspace(book)
        screen.visibleObjects?.contextID = "current-render"
        screen.mapViewports?[0].measuredRouteIDs = ["action"]
        screen.mapViewports?[0].fullyVisibleRouteIDs = []
        let untouched = "原文还写了之后的事，正文保留这句。[unit:u2]"
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "定位火攻，比较实际路线与原文。", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 6_000), documents: [:], context: nil, scope: .book,
            history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil, operationLimit: 200_000,
            remainingRequests: 6, hostTools: host(EventPresentationFeed(screen)), preferences: .init(interaction: .functional, style: .mentor)) { messages, tools, _, _ in
                requests += 1
                if requests == 1 {
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
                        .init(id: "event", type: "function", function: .init(name: "view_show_event", arguments: #"{"eventID":"phase1"}"#)),
                        .init(id: "preserved-source", type: "function", function: .init(name: "source_read", arguments: #"{"id":"u2"}"#))],
                        reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
                }
                let reply: String
                if requests == 2 {
                    reply = "[workbench:current]\n地图已经定位。\n\n" + untouched + "\n\n**地图与原文**\n地图中某一段的说法待核对。[unit:u0]"
                } else {
                    let sent = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                    XCTAssertTrue(tools.isEmpty)
                    XCTAssertFalse(sent.contains(untouched))
                    XCTAssertFalse(sent.contains("requiredChecks"))
                    XCTAssertFalse(sent.contains("[unit:u2]"))
                    XCTAssertTrue(sent.contains("甲地 → 乙地"))
                    XCTAssertTrue(sent.contains("**地图与原文**"))
                    if requests == 3 {
                        reply = #"{"edits":{"1":"","3":"地图上这条路线只绘出一段。[unit:u0]"}}"#
                    } else {
                        XCTAssertTrue(sent.contains("route_coverage_in_comparison"))
                        reply = #"{"edits":{"1":"","3":"另有原文所记行动，画面仅核实已列出的路线。[unit:u0]"}}"#
                    }
                }
                return .init(message: .init(role: "assistant", content: reply, refusal: nil, tool_calls: nil, reasoning_content: nil),
                    finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 4)
        XCTAssertTrue(result.message.content.contains(untouched))
        XCTAssertTrue(result.message.content.contains("甲地 → 乙地"))
        XCTAssertTrue(result.message.content.contains("另有原文所记行动"))
        XCTAssertFalse(result.message.content.contains("地图已经定位"))
        XCTAssertFalse(result.message.content.contains("这条路线只绘出一段"))
        XCTAssertEqual(Set(result.message.evidence.map(\.unitID)), ["u0", "u2"])
    }

    func testCloseoutDeclinesStaleScreenExtraScreenClaimsAndUnmeasuredRoutes() async throws {
        let book = try fixture()
        var live = workspace(book)
        live.visibleObjects?.contextID = "current-render"
        live.mapViewports?[0].measuredRouteIDs = ["action"]
        live.mapViewports?[0].fullyVisibleRouteIDs = []
        let screen = live
        let plan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: book, snapshot: .freeze(scope: .book, in: book))
        let scope = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var replacement = screen
        replacement.visibleObjects?.contextID = "another-render"
        for latest in [screen, replacement] {
            let access = ReadingHostToolAccess(viewActions: ["view_show_event"], performViewAction: { _, _ in Data() }, readWorkspace: { latest })
            var session = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: book,
                hostTools: access, answerPreferences: .init(interaction: .functional, style: .mentor))
            let offer = try XCTUnwrap(ReadingEventCloseout(plan: plan, workspace: screen, session: session, eventName: "火攻"))
            XCTAssertNil(try ReadingEventCloseout(plan: plan, workspace: workspace(book), session: session, eventName: "火攻"))
            try session.recordHostReceipt("{}", tool: "view_show_event")
            session.recordSourceExcerpt("u0", text: book.units[0].text)
            switch try await offer.close("地图里有两条全程可见的路线。[unit:u0]", session: session) {
            case .needsComparisonReview: XCTAssertEqual(latest, screen)
            case .changed: XCTAssertNotEqual(latest, screen)
            case .needsReview, .needsSourceReview: XCTFail("The current proof should select comparison review")
            case .verified: XCTFail("Additional claims and stale frames cannot use the verified lane")
            }
        }
    }
    func testNamedEventRejectsAmbiguityAndDoesNotRevealOutOfScopeMatches() async throws {
        var b = try fixture()
        b.events[2].name = "火攻"
        b.events[2].evidence = [b.events[1].evidence[0]]
        let anchor = try XCTUnwrap(b.temporalKnowledge?.anchors.first?.id)
        b.temporalKnowledge?.eventMetadata[1].sourceAnchorIDs = [anchor]
        let feed = EventPresentationFeed(workspace(b))
        var query = try session(b, host: host(feed))
        let ambiguous = try await query.execute(name: "view_show_event", arguments: ["eventName": "火攻"], maximumBytes: 12_000)
        XCTAssertEqual(try json(ambiguous)["status"] as? String, "ambiguous_event_name", ambiguous)
        let candidates = try XCTUnwrap(json(ambiguous)["candidates"] as? [[String: String]])
        XCTAssertEqual(Set(candidates.compactMap { $0["eventID"] }), ["phase1", "phase2"])

        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u4", page: 55))
        var restricted = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: b, hostTools: host(feed))
        let absent = try await restricted.execute(name: "view_show_event", arguments: ["eventName": "火攻"], maximumBytes: 12_000)
        XCTAssertEqual(try json(absent)["status"] as? String, "event_not_found")
        XCTAssertFalse(absent.contains("phase1")); XCTAssertFalse(absent.contains("phase2"))
        let calls = await feed.calls
        XCTAssertTrue(calls.isEmpty)
    }
    func testReadingDisplayAccessStillRejectsAnUnsharedEventBeforeCallingTheHost() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b)); var round = 0
        _ = try await ReadingAnswerEngine.run(question: "展示刚才提到的阶段", project: b,
            settings: .init(model: "fixture", maxOutputTokens: 6000), documents: [:], context: .init(unitID: "u0", page: 51),
            scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 200_000, remainingRequests: 3, hostTools: host(feed)) { messages, tools, _, _ in
            round += 1
            XCTAssertTrue(tools.contains { ($0["function"] as? [String: Any])?["name"] as? String == "view_show_event" })
            if round == 1 {
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
                    .init(id: "event", type: "function", function: .init(name: "view_show_event", arguments: #"{"eventID":"phase1"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            let raw = try XCTUnwrap(messages.last(where: { $0["role"] as? String == "tool" })?["content"] as? String)
            XCTAssertNotEqual(try self.json(raw)["complete"] as? Bool, true)
            XCTAssertFalse(raw.contains(b.units[1].text))
            return .init(message: .init(role: "assistant", content: "需要先选择该阶段的完整原文范围。", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
        }
        XCTAssertEqual(round, 2); let calls = await feed.calls; XCTAssertTrue(calls.isEmpty)
    }
    func testTimelineOnlyReceiptsRequireTheClockAndSelectionWithoutWaitingForMap() async throws {
        let b = try fixture(), saved = workspace(b)
        let pendingMap = ReadingWorkspaceSnapshot(bookID: b.id, sourceHash: b.sourceHash, rendererID: saved.rendererID,
            selectedObjectIDs: saved.selectedObjectIDs, timeWindows: saved.timeWindows, observationStatus: .pending)
        let feed = EventPresentationFeed(pendingMap)
        var reading = try session(b, host: host(feed))
        let arguments = ["eventID": "phase1", "target": "timeline"]
        let result = try json(await reading.execute(name: "view_show_event", arguments: arguments, maximumBytes: 16_000))
        XCTAssertEqual(result["complete"] as? Bool, true)
        XCTAssertEqual(result["observed"] as? Bool, true)
        let actual = try XCTUnwrap(result["actualView"] as? [String: Any])
        XCTAssertEqual(actual["mapVisibilityIncluded"] as? Bool, false)
        XCTAssertNil(actual["mapViewports"])
        XCTAssertNil(try reading.presentationRepairFeedback())
        let applied = await feed.calls
        XCTAssertEqual(applied.count, 1)
        XCTAssertEqual(try json(String(decoding: applied[0], as: UTF8.self))["target"] as? String, "timeline")
        let plan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: reading.snapshot, timelineOnly: true)
        let unrelated = ReadingWorkspaceSnapshot(bookID: b.id, sourceHash: b.sourceHash, rendererID: saved.rendererID,
            selectedObjectIDs: ["phase2"], observationStatus: .pending)
        XCTAssertEqual(plan.missing(in: unrelated), ["complete_source_window", "event_selection"])
        var builtIn = pendingMap
        builtIn.rendererID = "manual-map"
        builtIn.observationStatus = nil
        XCTAssertEqual(plan.missing(in: builtIn), [])
        let needsMap = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: reading.snapshot)
        XCTAssertTrue(needsMap.missing(in: builtIn).contains("map_observation"))
        builtIn.timeWindows = nil
        XCTAssertTrue(plan.missing(in: builtIn).contains("renderer_observation"))
    }
    func testEventWithoutMovementCanUseItsActuallyVisibleExplicitPlace() throws {
        var b=try fixture(); b.relations=[]; b.temporalKnowledge?.relationMetadata=[]
        let plan=try ReadingEventPresentationPlan.resolve(eventID:"phase2",in:b,snapshot:.freeze(scope:.book,in:b))
        XCTAssertEqual(plan.knownPlaceIDs,["a"]); XCTAssertTrue(plan.knownRouteIDs.isEmpty)
        var state=workspace(b);state.selectedObjectIDs=["phase2"]
        state.timeWindows=[.init(groupID:"story",axis:"narrative-domain:source-order",from:51,to:51,current:51)]
        state.mapViewports=[.init(partID:"map",latitude:30,longitude:110,latitudeDelta:1,longitudeDelta:1,objectIDs:["a"],visibleRouteIDs:[],projectedRouteIDs:[])]
        XCTAssertEqual(plan.missing(in:state),[])
        state.mapViewports?[0].objectIDs=[]
        XCTAssertTrue(plan.missing(in:state).contains("event_visible"))
        state.mapViewports?[0].objectIDs=["b"]
        XCTAssertTrue(plan.missing(in:state).contains("event_visible"),"Unrelated or projected-but-hidden places do not prove event visibility")
    }
    func testVisiblePlaceCannotReplaceMissingKnownActionOrBorrowUnrelatedPlace() throws {
        let b=try fixture(),plan=try ReadingEventPresentationPlan.resolve(eventID:"phase1",in:b,snapshot:.freeze(scope:.book,in:b))
        var state=workspace(b);state.mapViewports?[0].objectIDs=["a"];state.mapViewports?[0].visibleRouteIDs=[]
        XCTAssertTrue(plan.missing(in:state).contains("event_visible"));XCTAssertTrue(plan.missing(in:state).contains("known_actions_visible"))
        var noPlace=b;noPlace.events[2].placeIDs=[];noPlace.relations=[];noPlace.temporalKnowledge?.relationMetadata=[]
        let empty=try ReadingEventPresentationPlan.resolve(eventID:"phase2",in:noPlace,snapshot:.freeze(scope:.book,in:noPlace))
        XCTAssertTrue(empty.knownPlaceIDs.isEmpty)
    }
    func testPlanCannotExpandScopeOrReuseChangedPublication() throws {
        let b = try fixture(), page = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u0", page: 51))
        XCTAssertThrowsError(try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: page))
        let snap = try ReadingQuerySnapshot.freeze(scope: .book, in: b)
        var changed = b; changed.sourceHash = "new-source"
        XCTAssertThrowsError(try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: changed, snapshot: snap))
        XCTAssertThrowsError(try ReadingEventPresentationPlan.resolve(eventID: "a", in: b, snapshot: snap))
        changed = b; changed.temporalKnowledge?.eventMetadata[0].extent = .init(precision: .narrative, narrativeStart: 50, narrativeEnd: 99, narrativeDomain: "source-order")
        XCTAssertThrowsError(try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: changed, snapshot: snap))
    }
    func testSettledActualReceiptConfirmsAllGoalPartsWithoutAnotherRead() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b)); var s = try session(b, host: host(feed))
        let result = try json(try await s.execute(name: "view_show_event", arguments: ["eventID": "phase1"], maximumBytes: 12_000))
        XCTAssertEqual(result["complete"] as? Bool, true); XCTAssertEqual(result["observed"] as? Bool, true)
        XCTAssertEqual((result["actualView"] as? [String: Any])?["status"] as? String, "success")
        XCTAssertEqual((result["missing"] as? [String])?.count, 0)
        XCTAssertEqual((result["goal"] as? [String: Any])?["to"] as? Int, 51)
        let calls = await feed.calls; XCTAssertEqual(calls.count, 1)
        let args = try JSONSerialization.jsonObject(with: calls[0]) as! [String: Any]
        XCTAssertEqual(Set(args.keys), ["eventID", "expectedVersion"])
        XCTAssertEqual(args["expectedVersion"] as? String, try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: s.snapshot).version)
        XCTAssertEqual(Set(s.sourceExcerpts.map { $0.0 }), ["u0", "u1"]); XCTAssertTrue(s.sourceReferences.isEmpty)
        XCTAssertNil(try s.presentationRepairFeedback())
    }
    func testValidPointFilterIsPartialAndCarriesTargetedRepair() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b, complete: false)); var s = try session(b, host: host(feed))
        let result = try json(try await s.execute(name: "view_show_event", arguments: ["eventID": "phase1"], maximumBytes: 12_000))
        XCTAssertEqual(result["ok"] as? Bool, false); XCTAssertEqual(result["applied"] as? Bool, true)
        XCTAssertEqual(result["complete"] as? Bool, false); XCTAssertEqual(result["status"] as? String, "partial")
        let missing = try XCTUnwrap(result["missing"] as? [String])
        XCTAssertTrue(missing.contains("complete_source_window")); XCTAssertTrue(missing.contains("known_actions_visible"))
        XCTAssertEqual((result["repair"] as? [String: Any])?["attemptsRemaining"] as? Int, 2)
        XCTAssertTrue(try s.presentationRepairFeedback()?.contains("只修正缺口") == true)
        let closing = s.closingHostReceiptSummaries()
        XCTAssertEqual(closing.last?["complete"] as? Bool, false); XCTAssertNotNil(closing.last?["goal"])
    }
    func testPendingObscuredAndWrongBookCannotClaimCompletion() async throws {
        let b = try fixture()
        for state in [ReadingWorkspaceObservationStatus.pending, .obscured, .failed, .unsupported] {
            let feed = EventPresentationFeed(workspace(b, state: state)); var s = try session(b, host: host(feed))
            let result = try json(try await s.execute(name: "view_show_event", arguments: ["eventID": "phase1"], maximumBytes: 12_000))
            XCTAssertEqual(result["complete"] as? Bool, false); XCTAssertEqual(result["observed"] as? Bool, false)
        }
        var wrong = workspace(b); wrong.bookID = "other-book"
        let feed = EventPresentationFeed(wrong); var s = try session(b, host: host(feed))
        let result = try json(try await s.execute(name: "view_show_event", arguments: ["eventID": "phase1"], maximumBytes: 12_000))
        XCTAssertEqual(result["complete"] as? Bool, false); XCTAssertNil(s.workspace)
    }
    func testRetryLimitBudgetAndArgumentValidationNeverCauseExtraHostActions() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b, complete: false)); var s = try session(b, host: host(feed))
        let low = try json(try await s.execute(name: "view_show_event", arguments: ["eventID": "phase1"], maximumBytes: 4000))
        XCTAssertEqual(low["budgetLimited"] as? Bool, true)
        for args: [String: Any] in [["eventID": "phase1", "from": 50], ["eventID": "phase1", "expectedVersion": "model-value"], ["eventID": ""]] {
            do { _ = try await s.execute(name: "view_show_event", arguments: args, maximumBytes: 12_000); XCTFail("model cannot set host version/window") } catch {}
        }
        for _ in 0..<3 { _ = try await s.execute(name: "view_show_event", arguments: ["eventID": "phase1"], maximumBytes: 12_000) }
        let stopped = try json(try await s.execute(name: "view_show_event", arguments: ["eventID": "phase1"], maximumBytes: 12_000))
        XCTAssertEqual(stopped["status"] as? String, "retry_limit")
        let count = await feed.calls.count; XCTAssertEqual(count, 3); XCTAssertNil(try s.presentationRepairFeedback())
        XCTAssertNotNil(s.presentationIncompleteNotice()); XCTAssertEqual(s.hostReceipts.count, 4)
    }
    func testSelectionAndMatchingRenderedEventRepresentationsAreVerified() throws {
        let b = try fixture(), plan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: .freeze(scope: .book, in: b))
        var value = workspace(b); value.selectedObjectIDs = []
        XCTAssertEqual(plan.missing(in: value), ["event_selection"])
        value = workspace(b); value.mapViewports?[0].visibleRouteIDs = []
        XCTAssertEqual(plan.missing(in: value), ["known_actions_visible"])
        value = workspace(b); value.mapViewports?[0].objectIDs = []
        XCTAssertEqual(plan.missing(in: value), [], "实际可见的该事件行动线可以表达事件，不必重复画点")
        value.mapViewports?[0].visibleRouteIDs = ["unrelated"]
        value.mapViewports?[0].projectedRouteIDs = ["unrelated"]
        XCTAssertEqual(plan.missing(in: value), ["event_visible", "known_actions_projected", "known_actions_visible"])
        var noActions = b; noActions.temporalKnowledge?.relationMetadata = []
        let noActionPlan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: noActions, snapshot: .freeze(scope: .book, in: noActions))
        XCTAssertEqual(noActionPlan.missing(in: value), ["event_visible"])
        value.mapViewports?[0].plottedAreaEventIDs = ["phase1", "phase2"]
        value.mapViewports?[0].visibleAreaOutlineEventIDs = ["phase2"]
        XCTAssertEqual(noActionPlan.missing(in: value), ["event_visible"])
        value.mapViewports?[0].visibleAreaOutlineEventIDs = ["phase1"]
        XCTAssertEqual(noActionPlan.missing(in: value), [])
        XCTAssertEqual(plan.missing(in: value), ["known_actions_projected", "known_actions_visible"])
    }
    func testReviewInvalidatesOldGoalRetryStateAndObservation() async throws {
        let b = try fixture(), snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: b)
        var fresh = b; fresh.events[1].summary = "读者修正的说明"
        let updated = fresh
        let access = ReadingProposalToolAccess(proposalTools: [], prepare: { _, _ in Data() }, currentProject: { updated })
        var s = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: b, proposalAccess: access)
        s.pendingEventPresentation = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: snapshot)
        s.eventPresentationFailures["phase1"] = 2; s.workspace = workspace(b)
        try await s.refreshReviewedProject()
        XCTAssertNil(s.pendingEventPresentation); XCTAssertTrue(s.eventPresentationFailures.isEmpty); XCTAssertNil(s.workspace)
        XCTAssertEqual(s.project?.events[1].summary, "读者修正的说明")
        XCTAssertNil(try s.presentationRepairFeedback()); XCTAssertTrue(s.sourceReferences.isEmpty)
    }
    func testReadingProfileCannotInvokeAnUndeclaredPresentationAction() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b)); var requests = 0
        let unavailable = ReadingHostToolAccess(viewActions: [], performViewAction: { name, data in try await feed.apply(name, data) })
        _ = try await ReadingAnswerEngine.run(question: "查看火攻", project: b,
            settings: .init(model: "offline", maxOutputTokens: 1024, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u0", page: 51), scope: .book,
            history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 4, hostTools: unavailable) { _, tools, _, _ in
                requests += 1
                XCTAssertFalse(tools.contains { ($0["function"] as? [String: Any])?["name"] as? String == "view_show_event" })
                if requests == 1 { return self.toolCall() }
                return .init(message: .init(role: "assistant", content: "当前没有界面操作权限。", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 30)
            }
        let count = await feed.calls.count; XCTAssertEqual(count, 0); XCTAssertEqual(requests, 2)
    }
    func testEngineFeedsIncompleteGoalBackAndKeepsCorrectedAnswer() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b, complete: false), corrected: workspace(b))
        var requests = 0, sawFeedback = false
        let result = try await ReadingAnswerEngine.run(question: "展示火攻并核实路线", project: b,
            settings: .init(model: "offline", maxOutputTokens: 1024, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u0", page: 51), scope: .book,
            history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 6, hostTools: host(feed), preferences: .init(interaction: .functional)) { messages, _, _, _ in
                requests += 1
                if requests == 3 { sawFeedback = messages.contains { ($0["content"] as? String)?.contains("宿主呈现核验") == true } }
                if requests == 1 || requests == 3 { return self.toolCall() }
                return .init(message: .init(role: "assistant", content: "火攻阶段展示结果以画面回执为准。", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 30)
            }
        XCTAssertTrue(sawFeedback); XCTAssertEqual(requests, 4)
        XCTAssertFalse(result.message.content.contains("显示核验尚未确认"))
        let count = await feed.calls.count; XCTAssertEqual(count, 2)
    }
    func testEngineDoesNotLoopForeverWhenPresentationCannotFinish() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b, complete: false)); var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "展示火攻并核实路线", project: b,
            settings: .init(model: "offline", maxOutputTokens: 1024, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u0", page: 51), scope: .book,
            history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 8, hostTools: host(feed), preferences: .init(interaction: .functional)) { _, _, _, _ in
                requests += 1
                if requests == 1 { return self.toolCall() }
                return .init(message: .init(role: "assistant", content: "当前有未完成部分。", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 30)
            }
        XCTAssertEqual(requests, 6, "两次呈现反馈后，格式不合格的回答复核也只允许连续两次无进展；不重做界面操作")
        XCTAssertTrue(result.message.content.contains("显示核验尚未确认"))
        let count = await feed.calls.count; XCTAssertEqual(count, 1)
    }
    func testUnreadDirectoryCitationGetsOneChanceToReadWithinFrozenScope() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b)); var requests = 0, sawFeedback = false
        let result = try await ReadingAnswerEngine.run(question: "展示火攻并引用原文", project: b,
            settings: .init(model: "offline", maxOutputTokens: 1024, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u0", page: 51), scope: .book,
            history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 6,
            hostTools: host(feed), preferences: .init(interaction: .functional)) { messages, _, _, _ in
                requests += 1
                if requests == 1 { return self.toolCall() }
                if requests == 3 {
                    sawFeedback = messages.contains { ($0["content"] as? String)?.contains("正文尚未实际读取") == true }
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
                        .init(id: "read", type: "function", function: .init(name: "source_read", arguments: #"{"id":"u2"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 30)
                }
                return .init(message: .init(role: "assistant", content: "后面另有追击的原文。[unit:u2]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 30)
            }
        XCTAssertTrue(sawFeedback); XCTAssertEqual(requests, 4); XCTAssertTrue(result.message.content.contains("后面另有追击的原文"))
        let count = await feed.calls.count; XCTAssertEqual(count, 1)
    }
    func testUnreadCitationFeedbackIsBoundedAndDoesNotGrantAnySource() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b)); var requests = 0
        do {
            _ = try await ReadingAnswerEngine.run(question: "展示火攻并引用原文", project: b,
                settings: .init(model: "offline", maxOutputTokens: 1024, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u0", page: 51), scope: .book,
                history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 6,
                hostTools: host(feed), preferences: .init(interaction: .functional)) { _, _, _, _ in
                    requests += 1
                    if requests == 1 { return self.toolCall() }
                    return .init(message: .init(role: "assistant", content: "未读取的原文。[unit:outside]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 30)
                }
            XCTFail("Unprovided source must still be rejected after one correction")
        } catch { XCTAssertTrue(error.localizedDescription.contains("引用")) }
        XCTAssertEqual(requests, 3)
        let count = await feed.calls.count; XCTAssertEqual(count, 1)
    }
    private func toolCall() -> ProviderClient.Result {
        .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
            .init(id: UUID().uuidString, type: "function", function: .init(name: "view_show_event", arguments: #"{"eventID":"phase1"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 30)
    }
}

private actor EventPresentationFeed {
    let initial: ReadingWorkspaceSnapshot
    let corrected: ReadingWorkspaceSnapshot?
    var calls: [Data] = []
    init(_ initial: ReadingWorkspaceSnapshot, corrected: ReadingWorkspaceSnapshot? = nil) { self.initial = initial; self.corrected = corrected }
    func apply(_ name: String, _ data: Data) throws -> Data {
        calls.append(data)
        return Data(#"{"ok":true,"status":"success","rendererID":"saved-map"}"#.utf8)
    }
    func read() -> ReadingWorkspaceSnapshot { calls.count > 1 ? corrected ?? initial : initial }
}

extension ReadingEventPresentationTests {
    func testPrecedingSourceLocationsHonorTheFrozenReadingScope() throws {
        let book = try fixture()
        let full = try session(book)
        let plan = try ReadingEventPresentationPlan.resolve(eventID: "phase5", in: book, snapshot: full.snapshot)
        let context = try XCTUnwrap(full.eventReceiptContext(plan, maximumBytes: 5000))
        let preceding = try XCTUnwrap(context["previousSourceLocations"] as? [[String: Any]])
        XCTAssertEqual(preceding.compactMap { $0["unitID"] as? String }, ["u3", "u2"])
        XCTAssertEqual(context["bodyProvided"] as? Bool, false)
        XCTAssertTrue(full.sourceExcerpts.isEmpty)

        let page = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "u4", page: 55))
        let scoped = ReadingQuerySession(snapshot: page, history: [], loader: nil, providedDocuments: [:], project: book)
        let scopedPlan = try ReadingEventPresentationPlan.resolve(eventID: "phase5", in: book, snapshot: page)
        let scopedContext = try XCTUnwrap(scoped.eventReceiptContext(scopedPlan, maximumBytes: 5000))
        XCTAssertNil(scopedContext["previousSourceLocations"])
    }

    func testBusinessReceiptProvidesAdmittedPassagesAndReusesThemOnLaterActions() async throws {
        let b = try fixture(), feed = EventPresentationFeed(workspace(b)); var s = try session(b, host: host(feed))
        let raw = try await s.execute(name: "view_show_event", arguments: ["eventID": "phase1"], maximumBytes: 12000)
        let result = try json(raw), context = try XCTUnwrap(result["eventContext"] as? [String: Any])
        let actions = try XCTUnwrap(context["actions"] as? [[String: Any]])
        XCTAssertEqual(result["complete"] as? Bool, true); XCTAssertEqual(context["bodyProvided"] as? Bool, true)
        XCTAssertEqual(context["visibleRelationCount"] as? Int, 1); XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(actions[0]["relationLineVisible"] as? Bool, true)
        XCTAssertEqual(actions[0]["label"] as? String, "登岸")
        XCTAssertEqual((actions[0]["from"] as? [String: String])?["name"], "甲地")
        XCTAssertEqual((actions[0]["to"] as? [String: String])?["name"], "乙地")
        XCTAssertEqual((context["sourceLocations"] as? [[String: Any]])?.compactMap { $0["page"] as? Int }, [51, 52])
        let passages = try XCTUnwrap(context["sourcePassages"] as? [[String: Any]])
        XCTAssertEqual(passages.compactMap { $0["quote"] as? String }, Array(b.units.prefix(2).map(\.text)))
        let marker = try XCTUnwrap(passages.first?["answerQuote"] as? String)
        let quoteID = try XCTUnwrap(MarkdownReferenceLinks.answerQuoteSpans(marker).first?.id)
        XCTAssertEqual(s.admittedAnswerQuote(quoteID), Evidence(unitID: b.units[0].id, quote: b.units[0].text))
        XCTAssertEqual(Set(s.sourceExcerpts.map { $0.0 }), ["u0", "u1"])
        XCTAssertFalse(raw.contains(b.units[7].text)); XCTAssertLessThanOrEqual(raw.utf8.count, 12000)
        let target = try XCTUnwrap(s.confirmedAnswerEvent)
        var revised = ChatMessage(role: "assistant", content: "已经显示。")
        ReadingWorkbenchAnswerContext.bindLinks(in: &revised, snapshot: s.snapshot, context: nil, observed: nil, confirmed: target)
        XCTAssertEqual(revised.eventNavigation?.rendererID, "saved-map")
        XCTAssertEqual(revised.eventNavigation?.eventIDs, ["phase1"])
        XCTAssertTrue(revised.content.contains("/event/phase1?answer=" + revised.id))
        let again = try json(try await s.execute(name: "view_show_event", arguments: ["eventID": "phase1"], maximumBytes: 12000))
        let reused = try XCTUnwrap(again["eventContext"] as? [String: Any])
        let rows = try XCTUnwrap(reused["sourcePassages"] as? [[String: Any]])
        XCTAssertEqual(reused["bodyProvided"] as? Bool, false)
        XCTAssertTrue(rows.allSatisfy { $0["alreadyProvided"] as? Bool == true && $0["quote"] == nil })
    }

    func testCitationRepairKeepsTheVerifiedTimelineRange() async throws {
        var book = try fixture()
        book.views.append(.init(id: "saved-map", title: "时间与地图", kind: .map))
        var rendered = workspace(book)
        rendered.mapViewports = nil
        rendered.observationStatus = nil
        let after = rendered
        rendered.selectedObjectIDs = ["phase2"]
        rendered.timeWindows = [.init(groupID: "story", axis: "narrative-domain:source-order", from: 51, to: 54, current: 51)]
        let before = rendered
        let feed = EventPresentationFeed(after)
        let access = ReadingHostToolAccess(viewActions: ["view_show_event"],
            performViewAction: { name, data in try await feed.apply(name, data) },
            readWorkspace: { await feed.calls.isEmpty ? before : after }, readWorkspaceAfterOpening: { _ in after })
        var calls = 0, answerMarker = ""
        let result = try await ReadingAnswerEngine.run(question: "在时间轴上定位火攻，给我一条能点回原句的出处。",
            project: book, settings: .init(model: "fixture", maxOutputTokens: 6000), documents: [:], context: .init(unitID: "u0", page: 51),
            scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 200_000, remainingRequests: 5, workspace: before, hostTools: access,
            preferences: .init(interaction: .functional, style: .research)) { messages, tools, _, _ in
            calls += 1
            if calls == 1 { return self.toolCall() }
            if calls == 2 {
                let message = try XCTUnwrap(messages.last { $0["role"] as? String == "tool" }?["content"] as? String)
                let receipt = try self.json(message)
                XCTAssertEqual(receipt["timelineRangeLabel"] as? String, "第51页 — 第52页")
                let context = try XCTUnwrap(receipt["eventContext"] as? [String: Any])
                let passages = try XCTUnwrap(context["sourcePassages"] as? [[String: Any]])
                answerMarker = try XCTUnwrap(passages.first?["answerQuote"] as? String)
                return .init(message: .init(role: "assistant", content: "时间轴已选中火攻，筛选为第51页 — 第52页。\n\n「伪造的原句不能通过核对。」 [unit:u0]", refusal: nil,
                    tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 30)
            }
            XCTAssertEqual(calls, 3)
            XCTAssertTrue(tools.isEmpty)
            XCTAssertTrue(messages.contains { row in
                let text = row["content"] as? String ?? ""
                return text.contains("timelineRangeAfterAction") && text.contains("第51页 — 第52页")
            })
            return .init(message: .init(role: "assistant", content: "时间轴已选中火攻，筛选为第51页 — 第52页。\n\n原句是\(answerMarker)", refusal: nil,
                tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 30)
        }
        XCTAssertEqual(calls, 3)
        XCTAssertTrue(result.message.content.contains("筛选为第51页 — 第52页"))
        XCTAssertTrue(result.message.content.contains("?quote="))
        let hostCalls = await feed.calls.count
        XCTAssertEqual(hostCalls, 1)
    }

    func testBusinessReceiptSeparatesTemporalVariantsOfOneRelationAndActualVisibility() throws {
        var b = try fixture()
        let laterAnchor = b.temporalKnowledge!.anchors[7].id
        b.temporalKnowledge?.relationMetadata.append(.init(id: "later-record", relationID: "action",
            validity: .init(precision: .narrative, narrativeStart: 57, narrativeDomain: "source-order"),
            sourceAnchorIDs: [laterAnchor], assertion: .explicit,
            spatial: .init(kind: "deployment", eventID: "phase1")))
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: b)
        let plan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: snapshot)
        var s = try session(b); s.workspace = workspace(b)
        let value = try XCTUnwrap(s.eventReceiptContext(plan, maximumBytes: 6000)), actions = try XCTUnwrap(value["actions"] as? [[String: Any]])
        XCTAssertEqual(value["actionRecordCount"] as? Int, 2); XCTAssertEqual(value["recordsInWindow"] as? Int, 1)
        XCTAssertEqual(value["recordsOutsideWindow"] as? Int, 1); XCTAssertEqual(value["visibleRelationCount"] as? Int, 1)
        XCTAssertEqual(Set(actions.compactMap { $0["recordID"] as? String }), ["action-meta", "later-record"])
        let later = try XCTUnwrap(actions.first { $0["recordID"] as? String == "later-record" })
        XCTAssertEqual(later["windowMatch"] as? String, "outside_window"); XCTAssertEqual(later["relationLineVisible"] as? Bool, false)
        s.workspace?.observationStatus = .pending
        let pending = try XCTUnwrap(s.eventReceiptContext(plan, maximumBytes: 6000))
        XCTAssertEqual(pending["visibleRelationCount"] as? Int, 0)
        s.workspace = workspace(b);s.workspace?.timeWindows?[0].from = 57
        let otherWindow = try XCTUnwrap(s.eventReceiptContext(plan, maximumBytes: 6000))
        XCTAssertEqual(otherWindow["visibleRelationCount"] as? Int, 0)
    }
    func testBusinessReceiptNeverRevealsFutureActorNamesAndSmallBudgetIsHonest() async throws {
        var b = try fixture()
        b.entities.append(.init(id: "future-actor", typeID: "person", name: "未读秘密人物", evidence: [.init(unitID: "u7", quote: b.units[7].text)]))
        b.temporalKnowledge?.relationMetadata[0].spatial?.actorIDs = ["future-actor"]
        var context = ReadingContext(unitID: "u0", page: 51);context.queryRange = .init(pageStart: 51, pageEnd: 52)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .range, in: b, context: context)
        let plan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: snapshot)
        var s = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: b)
        s.workspace = workspace(b)
        let value = try XCTUnwrap(s.eventReceiptContext(plan, maximumBytes: 3000))
        let data = try JSONSerialization.data(withJSONObject: value)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("未读秘密人物"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("future-actor"))
        XCTAssertNil(try s.eventReceiptContext(plan, maximumBytes: 1)); XCTAssertTrue(s.sourceReferences.isEmpty)
    }
    func testSuccessfulDifferentComponentSupersedesOldEventGoalWithoutClaimingCompletion() async throws {
        let b = try fixture(), plan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: .freeze(scope: .book, in: b))
        let opened = try JSONSerialization.data(withJSONObject: ["ok": true, "status": "success", "opened": true, "viewID": "new-graph"])
        let actual = ReadingWorkspaceSnapshot(bookID: b.id, sourceHash: b.sourceHash, rendererID: "new-graph", observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in opened }, readWorkspace: { actual })
        var s = try session(b, host: host); s.pendingEventPresentation = plan; s.pendingEventPresentationRendererID = "old-map"
        s.eventPresentationFailures[plan.eventID] = 2
        try s.recordHostReceipt(try s.json(["ok": false, "complete": false, "goal": plan.goal(), "missing": ["event_visible"]]), tool: "view_show_event")
        let result = try json(try await s.execute(name: "component_show", arguments: ["componentID": "relations"], maximumBytes: 16_000))
        XCTAssertNil(s.pendingEventPresentation); XCTAssertNil(s.pendingEventPresentationRendererID)
        XCTAssertNil(try s.presentationRepairFeedback()); XCTAssertNil(s.presentationIncompleteNotice())
        XCTAssertEqual((result["supersededPresentationGoal"] as? [String: String])?["status"], "superseded_by_new_view")
        XCTAssertNil(result["complete"], "Replacing a goal is not proof that the old goal succeeded")
        XCTAssertEqual(s.eventPresentationFailures[plan.eventID], 2, "Navigation must not bypass the same-event retry bound")
        let compacted = s.closingHostReceiptSummaries()
        XCTAssertEqual(compacted.first?["goalStatus"] as? String, "superseded_by_later_view")
        XCTAssertEqual(compacted.first?["complete"] as? Bool, false)
        XCTAssertTrue(s.sourceReferences.isEmpty)
    }
    func testSameOrFailedNavigationKeepsEventRepairAndDoesNotGrantSourceAccess() async throws {
        let b = try fixture(), plan = try ReadingEventPresentationPlan.resolve(eventID: "phase1", in: b, snapshot: .freeze(scope: .book, in: b))
        for status in ["busy", "needs_confirmation", "unsupported", "success"] {
            let route = status == "success" ? "old-map" : "new-graph"
            let returned = try JSONSerialization.data(withJSONObject: ["ok": status == "success", "status": status, "opened": status == "success", "viewID": route])
            let actual = ReadingWorkspaceSnapshot(bookID: b.id, sourceHash: b.sourceHash, rendererID: route)
            let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in returned }, readWorkspace: { actual })
            var s = try session(b, host: host); s.pendingEventPresentation = plan; s.pendingEventPresentationRendererID = "old-map"
            let result = try json(try await s.execute(name: "component_show", arguments: ["componentID": "relations"], maximumBytes: 16_000))
            XCTAssertEqual(s.pendingEventPresentation, plan); XCTAssertEqual(s.pendingEventPresentationRendererID, "old-map")
            XCTAssertNotNil(try s.presentationRepairFeedback()); XCTAssertNil(result["supersededPresentationGoal"])
            XCTAssertTrue(s.sourceReferences.isEmpty)
        }
    }


}
