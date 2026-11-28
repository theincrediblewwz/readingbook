import AppKit
import Foundation
import SwiftUI
import MapKit
@testable import ReadingBook
@testable import ReadingCore

private func approvedKnowledgeReceipt(in messages: [[String: Any]], proposalID: String? = nil) -> [String: Any]? {
    let prefix = "本次最新保存回执：\n"
    for message in messages.reversed() {
        guard let role = message["role"] as? String, let content = message["content"] as? String else { continue }
        let receipt: String
        if role == "tool" { receipt = content }
        else if role == "user", content.hasPrefix(prefix) {
            receipt = String(content.dropFirst(prefix.count).prefix { !$0.isNewline })
        }
        else { continue }
        guard let result = try? JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
              result["applied"] as? Bool == true,
              result["scope"] as? String == "data_changes_only" || result["tool"] as? String == "knowledge_changes_propose",
              let id = result["proposalID"] as? String, proposalID == nil || id == proposalID else { continue }
        return result
    }
    return nil
}

private actor WorkbenchTransport {
    var continuing = false
    var records: [[String: Any]] = []
    func configure(_ value: Bool) { continuing = value }
    func count() -> Int { records.count }
    func allRecords() -> [[String: Any]] { records }
    func perform(_ request: ProviderClient.Prepared) throws -> ProviderClient.Result {
        guard request.request.url?.host == "127.0.0.1", request.request.value(forHTTPHeaderField: "Authorization") == nil,
              let body = request.request.httpBody, let payload = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw ReadingError.invalid("只允许离线替身。") }
        let messages = payload["messages"] as? [[String: Any]] ?? []
        let user = messages.lastIndex { $0["role"] as? String == "user" } ?? -1
        let results = Array(messages.dropFirst(user + 1).filter { $0["role"] as? String == "tool" })
        records.append(["continuing": continuing, "messages": messages, "tools": payload["tools"] ?? []])
        if messages.first?["content"] as? String == nil { throw ReadingError.invalid("离线请求缺少系统说明。") }
        if (messages.first?["content"] as? String)?.hasPrefix("你独立核对阅读工作台任务") == true {
            return .init(message: .init(role: "assistant", content: #"{"complete":true,"gaps":[]}"#,
                refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
        }
        let approved = approvedKnowledgeReceipt(in: messages) != nil
        func answer() -> ProviderClient.Result {
            let content = approved ? "已保存补充资料。刘备与关羽重逢，张飞来到这里。[unit:u2]"
                : continuing ? "补充提案已经准备，待你审阅。刘备与关羽重逢，张飞来到这里。[unit:u2]"
                : "已打开联动工作台，使用已有资料。"
            return .init(message: .init(role: "assistant", content: content, refusal: nil, tool_calls: nil, reasoning_content: nil),
                finishReason: "stop", tokenCost: 20)
        }
        if payload["tool_choice"] as? String == "none" { return answer() }
        let name: String, args: [String: Any]
        if approved {
            guard results.isEmpty else { return answer() }
            name = "component_show"; args = ["componentID": "reading.composition", "templateID": ReadingWorkbench.templateID]
        } else if !continuing {
            switch results.count {
            case 0: name = "components_list"; args = [:]
            case 1: name = "component_show"; args = ["componentID": "reading.composition", "templateID": ReadingWorkbench.templateID]
            default: return answer()
            }
        } else {
            switch results.count {
            case 0: name = "components_list"; args = [:]
            case 1: name = "component_show"; args = ["componentID": "reading.composition", "templateID": ReadingWorkbench.templateID, "title": "模型新起的标题"]
            case 2: name = "reading_coverage_get"; args = [:]
            case 3: name = "object_get"; args = ["id": "liu"]
            case 4: name = "source_read"; args = ["id": "u2"]
            case 5:
                name = "knowledge_changes_propose"
                let proof: [[String: Any]] = [["unitID": "u2", "quote": "刘备与关羽重逢，张飞来到这里。"]]
                args = ["newEntityIDs": ["zhang"], "newEventIDs": ["reunion"],
                    "entities": [
                        ["id": "liu", "typeID": "person", "name": "刘备", "summary": "不应改掉用户的概述", "properties": [:], "aliases": [], "evidence": proof],
                        ["id": "zhang", "typeID": "person", "name": "张飞", "summary": "本页到来的人", "properties": [:], "aliases": [], "evidence": proof]],
                    "events": [["id": "reunion", "name": "重逢", "summary": "二人重逢，张飞到来", "dateText": "时间待考", "placeIDs": [], "participantIDs": ["liu", "zhang"], "evidence": proof]]]
            case 6: name = "component_show"; args = ["componentID": "reading.composition", "templateID": ReadingWorkbench.templateID]
            default: return answer()
            }
        }
        let arguments = String(decoding: try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]), as: UTF8.self)
        return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: UUID().uuidString, type: "function", function: .init(name: name, arguments: arguments))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
    }
}

@MainActor private final class WorkbenchHost: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var store: AppStore!
    var output: URL!
    let transport = WorkbenchTransport()
    var checks: [String: Bool] = [:]
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do { try await run(); try await finish(nil) } catch { try? await finish(error) }
            NSApp.terminate(nil)
        }
    }
    func check(_ name: String, _ value: @autoclosure () throws -> Bool) throws { checks[name] = try value(); if checks[name] != true { throw ReadingError.invalid("共享资料检查失败：" + name) } }
    func wait(_ condition: @escaping @MainActor () -> Bool) async throws {
        let end = ProcessInfo.processInfo.systemUptime + 20
        while !condition() { guard ProcessInfo.processInfo.systemUptime < end else { throw ReadingError.invalid("共享资料原生等待超时。") }; try await Task.sleep(nanoseconds: 20_000_000) }
        try await Task.sleep(nanoseconds: 120_000_000)
    }
    func project(_ selected: Set<String> = ["liu"]) throws -> [String: CompositionProjection] {
        let book = store.book!, snapshot = store.activeComponentView!.snapshot!
        return try CompositionRuntime.project(CompositionRuntime.prepare(ReadingWorkbench.definition(), in: book, sourceSnapshot: snapshot), selections: ["main": selected])
    }
    func run() async throws {
        output = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        guard output.path.hasPrefix(FileManager.default.currentDirectoryPath + "/logs/"), Bundle.main.bundleIdentifier != "org.readingbook.app" else { throw ReadingError.invalid("必须隔离测试。") }
        let library = output.appendingPathComponent("library")
        UserDefaults.standard.setVolatileDomain(["library.root.path.v1": library.path, "service-profiles": Data("[]".utf8), "query-memory-enabled": false], forName: UserDefaults.argumentDomain)
        var fixture = BookProject(title: "共享资料与工作台 · 隔离合成书", originalName: "book.txt", sourceHash: "fixture", units: [
            .init(id: "u1", order: 0, chapter: "开头", page: 1, text: "刘备与关羽同行，二人相识。"),
            .init(id: "u2", order: 1, chapter: "重逢", page: 2, text: "刘备与关羽重逢，张飞来到这里。"),
            .init(id: "u3", order: 2, chapter: "未读", page: 3, text: "曹操还在后文。")])
        PluginEngine.seed(&fixture); fixture.views = []; fixture.lastUnitID = "u1"
        let proof = [Evidence(unitID: "u1", quote: fixture.units[0].text)]
        fixture.entities = [.init(id: "liu", typeID: "person", name: "刘备", summary: "旧 AI 概述", evidence: proof), .init(id: "guan", typeID: "person", name: "关羽", evidence: proof), .init(id: "cao", typeID: "person", name: "曹操", evidence: [.init(unitID: "u3", quote: fixture.units[2].text)])]
        fixture.events = [.init(id: "meeting", name: "二人相识", summary: "旧事件介绍", participantIDs: ["liu", "guan"], evidence: proof)]
        fixture.relations = [.init(id: "friends", fromID: "liu", toID: "guan", label: "相识", evidence: proof)]
        let source = output.appendingPathComponent("book.txt"), bytes = Data(fixture.units.map(\.text).joined(separator: "\n").utf8)
        fixture.sourceHash = try BookImporter.sha256(bytes); try bytes.write(to: source)
        let repository = LibraryRepository(rootURL: library)
        fixture = try await repository.create(fixture, sourceURL: source)
        let note = DocumentRecord(id: "note", title: "我的刘备笔记", linkedIDs: ["liu"], evidence: proof), noteText = "私有笔记不能默默发送给模型 e\u{301} 🙂。"
        fixture = try await repository.saveDocument(project: fixture, document: note, markdown: noteText)
        let transport = transport
        store = AppStore(sharedAIRequests: AIRequestCoordinator(transport: { try await transport.perform($0) }))
        store.libraryRootURL = library; store.repository = repository; store.books = [fixture]; store.bookID = fixture.id; store.selectedUnitID = "u1"; store.route = "reader"
        store.settings = .init(baseURL: "http://127.0.0.1:1/offline", model: "fixture", maxRequestsPerRun: 24, maxOutputTokens: 3000, contextWindowTokens: 128_000)
        store.apiKey = ""; store.queryMemoryEnabled = false; store.queryScope = .readSoFar
        window = NSWindow(contentRect: .init(x: 90, y: 80, width: 1240, height: 820), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "ReadingBook 共享资料与工作台 · 隔离检查"; window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WorkspaceView().environmentObject(store).environmentObject(ReadingTypographySettings()))
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        store.ask("把读到这里的人物关系、相关事件和我的笔记放在一起。")
        try check("initialQueryStarted", store.isQueryBusy)
        try await wait { !self.store.isQueryBusy }
        try check("initialQueryCompleted", store.queryRetryQuestion == nil && store.errorMessage == nil)
        let view = try store.book!.views.first ?? { throw ReadingError.invalid("没有工作台。") }()
        try check("templateAutoSaved", ReadingWorkbench.isWorkbench(view) && store.book!.views.count == 1)
        try check("productionWorkspaceActuallyMounted", store.renderedComponentPresentation?.matches(store, route: view.id) == true)
        try check("initialRangeFrozenAtFirstPage", store.activeComponentView?.snapshot?.unitIDs == ["u1"])
        try check("futureObjectsExcluded", try project()["objects"]?.items.contains { $0.id == "cao" } == false)
        try check("notesLinkedLocally", try project()["notes"]?.items.map(\.id) == ["note"])
        let callsBeforeEdit = await transport.count()
        var entity = store.book!.entities[0]; entity.summary = "我的理解，后续请保留 e\u{301} 🙂。"
        let entitySaved = await store.saveEntity(entity, inBook: fixture.id, basis: .interpretation, expected: store.book!.entities[0])
        try check("manualEntityCorrectionSaved", entitySaved && store.book!.entities[0].summary == entity.summary)
        var event = store.book!.events[0]; event.name = "相识的开端"; event.summary = "我的事件理解"
        store.publish(try await repository.saveKnowledgeEdit(bookID: fixture.id, sourceHash: fixture.sourceHash, expected: .event(store.book!.events[0]), replacement: .event(event), basis: .inference))
        var relation = store.book!.relations[0]; relation.label = "初识的伙伴"
        store.publish(try await repository.saveKnowledgeEdit(bookID: fixture.id, sourceHash: fixture.sourceHash, expected: .relation(store.book!.relations[0]), replacement: .relation(relation), basis: .interpretation))
        try check("eventCorrectionSaved", store.book!.events[0] == event)
        try check("relationCorrectionSaved", store.book!.relations[0] == relation)
        let corrected = try project()
        try check("workbenchUsesSharedEntityCorrection", corrected["details"]?.items.first?.summary == entity.summary)
        try check("workbenchUsesSharedEventCorrection", corrected["events"]?.items.first?.title == event.name)
        try check("workbenchUsesSharedRelationCorrection", corrected["relations"]?.edges.first?.label == relation.label)
        try check("allCorrectionsKeepOriginalEvidence", store.book!.entities[0].evidence == proof && store.book!.events[0].evidence == proof && store.book!.relations[0].evidence == proof)
        let callsAfterEdit = await transport.count(); try check("manualEditsMakeNoModelRequests", callsAfterEdit == callsBeforeEdit)
        store.queryComposerDraft.text = "不能覆盖这个未发出的草稿"
        store.prepareWorkbenchContinuation(view)
        try check("continuationKeepsUnsentDraft", store.queryComposerDraft.text == "不能覆盖这个未发出的草稿")
        store.queryComposerDraft.text = ""; store.selectedUnitID = "u2"
        store.prepareWorkbenchContinuation(view)
        try check("continuationPreparesFunctionalPermission", store.queryInteractionMode == .functional && store.queryAllowsOrganizing)
        try check("continuationUsesReadSoFarAndExistingView", store.queryScope == .readSoFar && store.queryComposerDraft.text.contains(view.id))
        let callsAfterPreparation = await transport.count(); try check("preparationDoesNotSendAutomatically", callsAfterPreparation == callsBeforeEdit)
        await transport.configure(true)
        let question = store.queryComposerDraft.text; store.queryComposerDraft.text = ""
        store.ask(question, allowsOrganizing: true)
        try check("continuationQueryStarted", store.isQueryBusy)
        try await wait { self.store.queryAwaitingReview && !self.store.pendingCurrentBookChanges.isEmpty }
        let pausedRequestCount = await transport.count()
        try check("continuationQueryCompleted", store.queryAwaitingReview && store.isQueryBusy && store.queryRetryQuestion == nil && store.errorMessage == nil && pausedRequestCount == callsBeforeEdit + 6)
        try check("existingRecordSupplementWaitsForReview", store.pendingCurrentBookChanges.count == 1 && !store.book!.entities.contains { $0.name == "张飞" })
        guard let pending = store.pendingCurrentBookChanges.first else { throw ReadingError.invalid("缺少新增证据的审阅提案。") }
        try await Task.sleep(for: .milliseconds(200))
        let stillPaused = await transport.count()
        try check("reviewPauseSendsNoFurtherRequests", stillPaused == pausedRequestCount && store.isQueryBusy)
        let originalRun = store.queryRunID
        let reviewed = await store.applyAIChange(pending)
        try check("reviewedSupplementActuallyCommits", reviewed && store.pendingCurrentBookChanges.isEmpty)
        let afterReview = await transport.count()
        try check("reviewApplyDoesNotAutomaticallySend", afterReview == pausedRequestCount && store.canContinueReviewedQuery)
        store.continueReviewedQuery()
        try check("reviewContinueKeepsOriginalTask", store.queryRunID == originalRun && store.isQueryBusy)
        try await wait { !self.store.isQueryBusy }
        try check("reviewContinueFinishesOriginalTask", store.queryRetryQuestion == nil && !store.queryAwaitingReview && store.errorMessage == nil)
        let continuedRecords = await transport.allRecords()
        try JSONSerialization.data(withJSONObject: continuedRecords, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("review-continue-requests.json"))
        // Independent review follows execution in a separate context. Inspect
        // the continued executor's actual approved receipt, not whichever
        // network request happened to be last (review or compact closing).
        let lastMessages = continuedRecords.reversed().compactMap { $0["messages"] as? [[String: Any]] }.first {
            approvedKnowledgeReceipt(in: $0, proposalID: pending.id) != nil
        } ?? []
        try check("reviewContinueKeepsOriginalQuestion", lastMessages.filter { $0["content"] as? String == question }.count == 1)
        let actualReceipt = approvedKnowledgeReceipt(in: lastMessages, proposalID: pending.id)
        try check("reviewContinueRetainsActualHostReceipt", actualReceipt != nil)
        let actualCounts = actualReceipt?["actualChanges"] as? [String: [String: Int]]
        try check("receiptDistinguishesNewAndUpdatedFacts", actualCounts?["entities"] == ["created": 1, "updated": 1] && actualCounts?["events"] == ["created": 1])
        let lastOpened = actualReceipt?["lastOpenedWorkbench"] as? [String: Any]
        try check("dataReceiptDoesNotClaimComponentOpened", actualReceipt?["newlyApplied"] as? Bool == true
            && actualReceipt?["opened"] as? Bool != true
            && (lastOpened == nil || lastOpened?["basis"] as? String == "last_successfully_opened_definition"))
        try check("continuationActuallyAddedKnowledge", store.book!.entities.contains { $0.name == "张飞" } && store.book!.events.contains { $0.name == "重逢" })
        try check("continuationKeepsSameWorkbench", store.book!.views.count == 1 && store.route == view.id)
        try check("continuedRangeStopsBeforeFuturePage", store.activeComponentView?.snapshot?.unitIDs == ["u1", "u2"] && store.componentDataBook?.entities.contains { $0.id == "cao" } == false)
        try check("continuedAnalysisKeepsCorrection", store.book!.entities.first { $0.id == "liu" }?.summary == entity.summary)
        try check("continuedAnalysisAddsEvidenceToSameID", store.book!.entities.filter { $0.id == "liu" }.count == 1 && store.book!.entities.first { $0.id == "liu" }?.evidence.count == 2)
        let loaded = try await repository.loadAll().first!
        try check("workbenchAndCorrectionsSurviveReload", loaded.views == store.book!.views && loaded.knowledgeUserEdits == store.book!.knowledgeUserEdits && loaded.entities == store.book!.entities)
        let savedNote = try await repository.readDocument(bookID: fixture.id, document: note)
        try check("originalNoteAndSourceBytesPreserved", savedNote == noteText && (try Data(contentsOf: source)) == bytes && loaded.units == fixture.units)
        let records = await transport.allRecords(), serialized = try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys])
        try check("localNoteWasNeverSharedWithModel", !String(decoding: serialized, as: UTF8.self).contains(noteText))
        try check("modelReceivesCorrectionBasis", String(decoding: serialized, as: UTF8.self).contains("readerCorrection") && String(decoding: serialized, as: UTF8.self).contains("我的理解"))
        try serialized.write(to: output.appendingPathComponent("offline-model-requests.json"))
        try JSONEncoder().encode(loaded).write(to: output.appendingPathComponent("final-fixture.json"))
        try await timeWindowBridgeChecks(repository: repository)
        try await eventPresentationChecks(repository: repository)
        try await panelPresentationChecks(repository: repository)
        if CommandLine.arguments.contains("--inspect") {
            store.readingCompanionVisible = false
            try Data("ready".utf8).write(to: output.appendingPathComponent("inspection-ready"))
            while !FileManager.default.fileExists(atPath: output.appendingPathComponent("end-inspection").path) { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        window.close()
    }
    /// Semantic intent must cross the mounted production renderer, not merely
    /// return a mathematically correct interval in an offline tool stub.
    func eventPresentationChecks(repository: LibraryRepository) async throws {
        store.mapObservationProbe = { [weak self] part, event, detail in
            self?.mapObservationEvents.append(["partID": part, "event": event, "detail": detail, "at": String(ProcessInfo.processInfo.systemUptime)])
        }
        let texts = ["合成火攻从甲地开始。", "合成火攻向乙地进攻。", "后续撤退。"]
        var book = BookProject(title: "完整事件展示 · 隔离合成书", originalName: "presentation.txt", sourceHash: "fixture",
            units: texts.enumerated().map { .init(id: "p\($0.offset)", order: $0.offset, chapter: "合成段落", page: $0.offset + 1, text: $0.element) })
        PluginEngine.seed(&book)
        let bytes = Data(texts.joined(separator: "\n").utf8), source = output.appendingPathComponent("presentation.txt")
        book.sourceHash = try BookImporter.sha256(bytes); try bytes.write(to: source)
        let proofs = book.units.map { Evidence(unitID: $0.id, quote: $0.text) }
        book.entities = [.init(id: "p-a", typeID: "place", name: "甲地", latitude: 30, longitude: 110, evidence: [proofs[0]]),
                         .init(id: "p-b", typeID: "place", name: "乙地", latitude: 30.1, longitude: 110.1, evidence: [proofs[1]])]
        book.events = [.init(id: "p-fire", name: "合成火攻", placeIDs: ["p-a", "p-b"], evidence: Array(proofs.prefix(2))),
                       .init(id: "p-later", name: "后续撤退", evidence: [proofs[2]])]
        book.relations = [.init(id: "p-action", fromID: "p-a", toID: "p-b", label: "进攻", evidence: [proofs[1]])]
        let anchors = try book.units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: $0.id, quote: $0.text, in: book) }
        book.temporalKnowledge = .init(anchors: anchors,
            eventMetadata: [.init(eventID: "p-fire", kind: "fire", sourceAnchorIDs: Array(anchors.prefix(2).map(\.id)), assertion: .explicit)],
            relationMetadata: [.init(id: "p-meta", relationID: "p-action", validity: .init(), sourceAnchorIDs: [anchors[1].id], assertion: .explicit, spatial: .init(kind: "attack", eventID: "p-fire"))])
        let definition = CompositionDefinition(sources: [.init(id: "events", collection: .events, scope: .book)],
            parts: [.init(id: "map", primitive: .map, sourceID: "events"), .init(id: "axis", primitive: .timeline, sourceID: "events")],
            layout: [.init(id: "m", kind: .part, partID: "map"), .init(id: "t", kind: .part, partID: "axis"), .init(id: "root", kind: .column, children: ["m", "t"])], rootID: "root")
        var view = ViewDefinition(id: "presentation-bridge", title: "完整事件", kind: .knowledge)
        view.rendererID = "reading.composition"; view.composition = definition; book.views = [view]
        book = try await repository.create(book, sourceURL: source)
        store.publish(book); store.bookID = book.id; store.selectedUnitID = "p2"; store.route = view.id
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        try store.installComponentView(route: view.id, snapshot: snapshot, context: nil)
        try await wait { self.store.renderedComponentPresentation?.matches(self.store, route: view.id) == true && self.store.renderedCompositionState?.observationStatus == .ready }
        let before = store.book!, callsBefore = await transport.count()
        let plan = try ReadingEventPresentationPlan.resolve(eventID: "p-fire", in: book, snapshot: snapshot)
        let stale = try await store.performReadingViewAction("view_show_event", data: JSONSerialization.data(withJSONObject: ["eventID": "p-fire", "expectedVersion": "old"]), expectedBookID: book.id, sourceHash: book.sourceHash, querySnapshot: snapshot)
        try check("eventPresentationRejectsStaleVersion", (try JSONSerialization.jsonObject(with: stale) as? [String: Any])?["status"] as? String == "conflict")
        let narrow = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "p0", page: 1))
        let scopeRejected: Bool
        do {
            let mismatch = try await store.performReadingViewAction("view_show_event", data: JSONSerialization.data(withJSONObject: ["eventID": "p-fire", "expectedVersion": plan.version]), expectedBookID: book.id, sourceHash: book.sourceHash, querySnapshot: narrow)
            scopeRejected = (try JSONSerialization.jsonObject(with: mismatch) as? [String: Any])?["status"] as? String == "unsupported"
        } catch ReadingError.invalid(let reason) {
            scopeRejected = reason.contains("当前范围不足以展示完整事件")
        }
        try check("eventPresentationRejectsDifferentScope", scopeRejected)
        let host = store.readingViewToolAccess(bookID: book.id, sourceHash: book.sourceHash, snapshot: snapshot)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        var response = try await session.execute(name: "view_show_event", arguments: ["eventID": "p-fire"], maximumBytes: 16_000)
        try Data(response.utf8).write(to: output.appendingPathComponent("event-presentation-first.json"))
        // The host may legitimately refuse camera movement during a local
        // write. Preserve that receipt and retry only that explicit busy case;
        // a visible route alone must not satisfy the camera comparison below.
        if let first = try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any], first["cameraStatus"] as? String == "busy" {
            try await wait { !self.store.isCommittingLocalWrite && !self.store.isSavingDocument && NSEvent.pressedMouseButtons == 0 }
            response = try await session.execute(name: "view_show_event", arguments: ["eventID": "p-fire"], maximumBytes: 16_000)
        }
        try Data(response.utf8).write(to: output.appendingPathComponent("event-presentation.json"))
        let value = try JSONSerialization.jsonObject(with: Data(response.utf8)) as! [String: Any]
        try check("eventPresentationActualRendererComplete", value["complete"] as? Bool == true && value["observed"] as? Bool == true && value["cameraStatus"] as? String == "success")
        try check("eventPresentationUsesFullSourceInterval", store.timeFrom == 0 && store.timeTo == 1 && store.temporalAxis == "narrative-domain:source-order")
        let actual = store.makeReadingWorkspaceSnapshot()
        try check("eventPresentationSelectsRendererEvent", actual?.selectedObjectIDs == ["p-fire"])
        try check("eventPresentationProjectsSavedAction", actual?.mapViewports?.first?.projectedRouteIDs == ["p-action"])
        try check("eventPresentationShowsSavedAction", actual?.mapViewports?.first?.visibleRouteIDs == ["p-action"])
        let referencedUnits = Set(session.sourceReferences.values.map(\.unitID)).union(session.sourceExcerpts.map(\.0))
        try check("eventPresentationNoSourceGrant", referencedUnits.isSubset(of: ["p0", "p1"]))
        try check("eventPresentationKeepsSharedData", store.book?.entities == before.entities && store.book?.events == before.events && store.book?.relations == before.relations && store.book?.temporalKnowledge == before.temporalKnowledge && store.book?.views == before.views)
        try check("eventPresentationKeepsSourceBytes", (try Data(contentsOf: source)) == bytes)
        guard let fitted = store.makeReadingWorkspaceSnapshot()?.mapViewports?.first else { throw ReadingError.invalid("缺少取景后快照") }
        var withChat = store.book!
        withChat.chats.append(.init(role: "assistant", content: "合成已保存回答，不修改知识。"))
        store.publish(withChat)
        try await wait { self.store.renderedCompositionState?.contextID == self.store.readingVisibilityContextID && self.store.renderedCompositionState?.observationStatus == .ready }
        let afterChat = store.makeReadingWorkspaceSnapshot(), cameraAfter = afterChat?.mapViewports?.first
        try check("eventPresentationSurvivesChatPublication", afterChat?.selectedObjectIDs == ["p-fire"] && afterChat?.timeFrom == 0 && afterChat?.timeTo == 1)
        try check("eventPresentationMarkersSurviveChatPublication", cameraAfter?.objectIDs.contains("p-fire") == true && cameraAfter?.visibleRouteIDs == ["p-action"])
        try check("eventPresentationCameraSurvivesChatPublication", cameraAfter.map { abs($0.latitude - fitted.latitude) < 0.00001 && abs($0.longitude - fitted.longitude) < 0.00001 && abs($0.latitudeDelta - fitted.latitudeDelta) < 0.00001 && abs($0.longitudeDelta - fitted.longitudeDelta) < 0.00001 } == true)
        try JSONEncoder().encode(afterChat).write(to: output.appendingPathComponent("after-chat-publication.json"))
        var receipts: [[String: Any]] = []
        let observer = Task { @MainActor in
            var seen: Set<UUID> = []
            while !Task.isCancelled {
                if let command = store.workspaceAICommand, let data = store.workspaceAIResponses[command.id],
                   seen.insert(command.id).inserted, let receipt = try? JSONSerialization.jsonObject(with: data) {
                    receipts.append(["name": command.name, "receipt": receipt, "at": ProcessInfo.processInfo.systemUptime])
                }
                do { try await Task.sleep(for: .milliseconds(2)) } catch { break }
            }
        }
        defer { observer.cancel() }
        let started = ProcessInfo.processInfo.systemUptime
        let missingLocation = try await store.presentUserReadingEvent("p-later")
        try check("manualStageReportsMissingLocation", !missingLocation && store.makeReadingWorkspaceSnapshot()?.timeFrom == 2)
        let switching = ProcessInfo.processInfo.systemUptime
        let manual = try await store.presentUserReadingEvent("p-fire")
        observer.cancel()
        let manualActual = store.makeReadingWorkspaceSnapshot(), manualCamera = manualActual?.mapViewports?.first
        try JSONSerialization.data(withJSONObject: ["started": started, "switching": switching, "finished": ProcessInfo.processInfo.systemUptime,
            "successful": manual, "missing": plan.missing(in: manualActual), "activity": store.activity, "receipts": receipts], options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("manual-stage-receipts.json"))
        try check("manualStageUsesVerifiedEventGoal", manual && plan.missing(in: manualActual).isEmpty)
        try JSONEncoder().encode([fitted, manualCamera].compactMap { $0 }).write(to: output.appendingPathComponent("model-and-manual-camera.json"))
        try check("manualStageFitsSameUsableArea", manualCamera.map { abs($0.latitude - fitted.latitude) < 0.00001 && abs($0.longitude - fitted.longitude) < 0.00001 && abs($0.latitudeDelta - fitted.latitudeDelta) < 0.00001 && abs($0.longitudeDelta - fitted.longitudeDelta) < 0.00001 } == true)
        do { _ = try await store.presentUserReadingEvent("not-in-scope"); throw ReadingError.invalid("未知阶段不应成功") }
        catch { try check("manualStageRejectsUnknownWithoutChangingView", store.makeReadingWorkspaceSnapshot()?.timeFrom == 0 && store.makeReadingWorkspaceSnapshot()?.selectedObjectIDs == ["p-fire"]) }
        try check("manualStageKeepsSourceAndKnowledge", store.book?.events == before.events && store.book?.entities == before.entities && store.book?.temporalKnowledge == before.temporalKnowledge && (try Data(contentsOf: source)) == bytes)
        let callsAfter = await transport.count()
        try check("eventPresentationNoModelRequest", callsBefore == callsAfter)
    }
    /// Cross the real AppStore -> mounted composition -> background projection
    /// -> acknowledgement bridge; Core-only date arithmetic cannot prove this.
    func timeWindowBridgeChecks(repository: LibraryRepository) async throws {
        let texts = ["建安十二年十一月二十日，甲军从合成地点0出发。", "建安十二年十一月二十一日，乙军到达合成地点1。"]
        var book = BookProject(title: "时间窗桥接 · 隔离合成书", originalName: "time.txt", sourceHash: "fixture", units: texts.enumerated().map {
            .init(id: "t\($0.offset)", order: $0.offset, chapter: "合成段落", page: $0.offset + 1, text: $0.element)
        })
        PluginEngine.seed(&book)
        let source = output.appendingPathComponent("time.txt"), bytes = Data(texts.joined(separator: "\n").utf8)
        book.sourceHash = try BookImporter.sha256(bytes); try bytes.write(to: source)
        let anchors = try book.units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: $0.id, quote: $0.text, in: book) }
        book.entities = book.units.enumerated().map { index, unit in
            .init(id: "place\(index)", typeID: "place", name: "合成地点\(index)", latitude: 30 + Double(index), longitude: 110 + Double(index),
                  evidence: [.init(unitID: unit.id, quote: unit.text)])
        }
        book.events = book.units.enumerated().map { index, unit in
            .init(id: "event\(index)", name: index == 0 ? "合成出发" : "合成到达", placeIDs: ["place\(index)"], evidence: [.init(unitID: unit.id, quote: unit.text)])
        }
        let dates = (20...21).map { day in TemporalExtent(sourceText: texts[day - 20], calendar: "建安", start: .init(year: 12, month: 11, day: day), precision: .day, uncertainty: .exact) }
        book.temporalKnowledge = .init(anchors: anchors, eventMetadata: [
            .init(eventID: "event0", extent: dates[0], sourceAnchorIDs: [anchors[0].id], assertion: .explicit),
            .init(eventID: "event1", extent: dates[1], sourceAnchorIDs: [anchors[1].id], assertion: .explicit)])
        let sourceDefinition = CompositionDataSource(id: "events", collection: .events, scope: .book, sort: .time)
        let definition = CompositionDefinition(sources: [sourceDefinition], parts: [.init(id: "map", primitive: .map, sourceID: "events"), .init(id: "axis", primitive: .timeline, sourceID: "events")],
            layout: [.init(id: "m", kind: .part, partID: "map"), .init(id: "t", kind: .part, partID: "axis"), .init(id: "root", kind: .column, children: ["m", "t"])], rootID: "root")
        var view = ViewDefinition(id: "time-bridge", title: "合成时间联动", kind: .knowledge)
        view.rendererID = "reading.composition"; view.composition = definition; book.views = [view]
        book = try await repository.create(book, sourceURL: source)
        store.readingCompanionVisible = false; store.publish(book); store.bookID = book.id; store.selectedUnitID = "t1"; store.route = view.id
        try await wait { self.store.renderedComponentPresentation?.matches(self.store, route: view.id) == true }
        try check("timeBridgeCompositionMounted", store.enabledViews.first(where: { $0.id == store.route })?.composition == definition)
        let beforeInvalidSelection = store.makeReadingWorkspaceSnapshot()
        let selectOne = try await store.performReadingViewAction("view_select", data: JSONSerialization.data(withJSONObject: ["rendererID": view.id, "objectID": "event0"]), expectedBookID: book.id, sourceHash: book.sourceHash)
        let selectMany = try await store.performReadingViewAction("view_select", data: JSONSerialization.data(withJSONObject: ["rendererID": view.id, "objectIDs": ["event0"], "state": "open"]), expectedBookID: book.id, sourceHash: book.sourceHash)
        try check("viewSelectRejectsIgnoredSingleObject", (try JSONSerialization.jsonObject(with: selectOne) as? [String: Any])?["status"] as? String == "invalid_arguments")
        try check("viewSelectRejectsIgnoredObjectList", (try JSONSerialization.jsonObject(with: selectMany) as? [String: Any])?["status"] as? String == "invalid_arguments")
        try check("viewSelectInvalidInputDoesNotNavigateOrSelect", store.route == view.id && store.requestedWorkspaceRoute == nil && store.makeReadingWorkspaceSnapshot()?.selectedObjectIDs == beforeInvalidSelection?.selectedObjectIDs)
        try JSONSerialization.data(withJSONObject: ["single": try JSONSerialization.jsonObject(with: selectOne), "list": try JSONSerialization.jsonObject(with: selectMany)], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("view-select-invalid-input.json"))
        let requestsBefore = await transport.count()
        let arguments: [String: Any] = ["at": ["calendar": "建安", "year": 12, "month": 11, "day": 20], "fromDate": ["year": 12, "month": 11, "day": 20], "toDate": ["year": 12, "month": 11, "day": 20]]
        let data = try JSONSerialization.data(withJSONObject: arguments)
        let response = try await store.performReadingViewAction("view_set_time_window", data: data, expectedBookID: book.id, sourceHash: book.sourceHash)
        let receipt = try JSONSerialization.jsonObject(with: response) as? [String: Any]
        try check("timeBridgeActualProjectionAcknowledged", receipt?["status"] as? String == "success" && (receipt?["message"] as? String)?.contains("已完成筛选") == true)
        let axis = TemporalAxis("calendar-day:建安"), expected = axis.value(dates[0])!
        try check("timeBridgeDateCoordinatesPublishedAfterAck", store.temporalAxis == "calendar-day:建安" && store.timeFrom == expected && store.timeTo == expected && store.timeCursor == expected)
        let window = axis.window(from: store.timeFrom, to: store.timeTo)!
        let filtered = try CompositionRuntime.project(definition, in: book, windows: [sourceDefinition.timeGroup: window])
        try check("timeBridgeWindowSelectsOneSharedEvent", filtered["events"]?.items.map(\.id) == ["event0"])
        try JSONSerialization.data(withJSONObject: ["projectedPointTargets": filtered["events"]?.mapPoints.map(\.targetID) ?? [], "projectedEventIDs": filtered["events"]?.items.map(\.id) ?? []], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("map-bridge-before-wait.json"))
        // No readiness wait here: a model may ask to fit immediately after the
        // time filter returns. The renderer must complete that handoff itself.
        let immediateFit = try await store.performReadingViewAction("map_fit_objects", data: JSONSerialization.data(withJSONObject: ["objectIDs": ["event0"]]), expectedBookID: book.id, sourceHash: book.sourceHash)
        try Data(immediateFit).write(to: output.appendingPathComponent("map-fit-immediately-after-filter.json"))
        try check("mapBridgeImmediateFitAfterTimeFilter", (try JSONSerialization.jsonObject(with: immediateFit) as? [String: Any])?["status"] as? String == "success")
        try await wait { self.store.renderedCompositionState?.maps.first?.objectIDs == ["event0"] }
        try check("mapBridgeFilteredMapReady", store.renderedCompositionState?.maps.first?.projectedRouteIDs.isEmpty == true)
        let clockBeforeFit = [store.temporalAxis, String(store.timeFrom), String(store.timeTo), String(store.timeCursor)]
        let fit = try JSONSerialization.data(withJSONObject: ["objectIDs": ["event0"]])
        let fitResponse = try await store.performReadingViewAction("map_fit_objects", data: fit, expectedBookID: book.id, sourceHash: book.sourceHash)
        try check("mapBridgeFitAcknowledgedAfterCamera", (try JSONSerialization.jsonObject(with: fitResponse) as? [String: Any])?["status"] as? String == "success")
        func nativeMaps(_ view: NSView) -> [MKMapView] { (view as? MKMapView).map { [$0] } ?? view.subviews.flatMap(nativeMaps) }
        guard let native = self.window.contentView.flatMap({ nativeMaps($0).first }) else { throw ReadingError.invalid("原生组合地图未挂载。") }
        let fitted = native.region
        try check("mapBridgeNativeCameraFitsActualEvent", store.renderedCompositionState?.maps.first?.objectIDs.contains("event0") == true && fitted.span.latitudeDelta < 1)
        // Back-to-back requests can arrive while SwiftUI remounts the native
        // map with an existing fit request. Each must get its own renderer ACK.
        var repeatResponses: [[String: Any]] = []
        var repeatedFit = Data()
        for _ in 0..<4 {
            let start = Date()
            repeatedFit = try await store.performReadingViewAction("map_fit_objects", data: fit, expectedBookID: book.id, sourceHash: book.sourceHash)
            var recorded = try JSONSerialization.jsonObject(with: repeatedFit) as? [String: Any] ?? [:]
            recorded["hostElapsedSeconds"] = Date().timeIntervalSince(start)
            repeatResponses.append(recorded)
        }
        try JSONSerialization.data(withJSONObject: repeatResponses, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("map-fit-sequential-responses.json"))
        try repeatedFit.write(to: output.appendingPathComponent("map-fit-repeat-response.json"))
        try check("mapBridgeRepeatedSameCameraAcknowledged", repeatResponses.allSatisfy { $0["status"] as? String == "success" })
        let hiddenFit = try await store.performReadingViewAction("map_fit_objects", data: JSONSerialization.data(withJSONObject: ["objectIDs": ["event1"]]), expectedBookID: book.id, sourceHash: book.sourceHash)
        try check("mapBridgeFilteredOutEventRejected", (try JSONSerialization.jsonObject(with: hiddenFit) as? [String: Any])?["status"] as? String == "unsupported")
        let afterHiddenFit = native.region
        try check("mapBridgeRejectedFitKeepsNativeCamera", afterHiddenFit.center.latitude == fitted.center.latitude && afterHiddenFit.center.longitude == fitted.center.longitude && afterHiddenFit.span.latitudeDelta == fitted.span.latitudeDelta)
        try check("mapBridgeFitKeepsTimeWindow", clockBeforeFit == [store.temporalAxis, String(store.timeFrom), String(store.timeTo), String(store.timeCursor)])
        try check("mapBridgeFitKeepsFilteredProjection", store.renderedCompositionState?.maps.first?.objectIDs == ["event0"])
        try JSONSerialization.data(withJSONObject: ["response": try JSONSerialization.jsonObject(with: fitResponse), "repeat": try JSONSerialization.jsonObject(with: repeatedFit), "hidden": try JSONSerialization.jsonObject(with: hiddenFit), "nativeCamera": ["latitude": fitted.center.latitude, "longitude": fitted.center.longitude, "latitudeDelta": fitted.span.latitudeDelta, "longitudeDelta": fitted.span.longitudeDelta]], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("map-fit-bridge.json"))
        let conflict = try await store.performReadingViewAction("view_set_time_window", data: data, expectedBookID: "other-book", sourceHash: book.sourceHash)
        try check("timeBridgeRejectsStaleBook", (try JSONSerialization.jsonObject(with: conflict) as? [String: Any])?["status"] as? String == "conflict")
        do {
            let bad = try JSONSerialization.data(withJSONObject: ["at": ["narrativeOrder": 0, "narrativeDomain": "chapter"], "from": 0, "to": 1])
            _ = try await store.performReadingViewAction("view_set_time_window", data: bad, expectedBookID: book.id, sourceHash: book.sourceHash)
            try check("timeBridgeRejectsUnavailableDomain", false)
        } catch { try check("timeBridgeRejectsUnavailableDomain", error.localizedDescription.contains("尚无可用数据")) }
        try check("timeBridgeRejectedCommandsKeepClock", store.temporalAxis == axis.id && store.timeFrom == expected && store.timeTo == expected)
        try check("timeBridgeSharedDataAndSourcePreserved", store.book?.events == book.events && store.book?.temporalKnowledge == book.temporalKnowledge && (try Data(contentsOf: source)) == bytes)
        let requestsAfter = await transport.count()
        try check("timeBridgeDoesNotRequestModel", requestsBefore == requestsAfter)
        try JSONSerialization.data(withJSONObject: ["response": receipt ?? [:], "axis": store.temporalAxis, "from": store.timeFrom, "to": store.timeTo, "current": store.timeCursor, "filteredEventIDs": filtered["events"]?.items.map(\.id) ?? []], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("time-bridge.json"))
    }
    var mapObservationEvents: [[String: String]] = []
    func panelPresentationChecks(repository: LibraryRepository) async throws {
        store.mapObservationProbe = { [weak self] part, event, detail in
            guard let self, self.mapObservationEvents.count < 4000 else { return }
            self.mapObservationEvents.append(["partID": part, "event": event, "detail": detail, "at": String(ProcessInfo.processInfo.systemUptime)])
        }
        let units = [SourceUnit(id: "panel-u1", order: 0, chapter: "初期", page: 1, text: "阿岚在河湾完成初次观测。"),
                     SourceUnit(id: "panel-u2", order: 1, chapter: "后期", page: 2, text: "柏舟在山口记录新的观测。")]
        var book = BookProject(title: "页签桥接 · 隔离合成书", originalName: "panels.txt", sourceHash: "fixture", units: units)
        PluginEngine.seed(&book)
        let proof = [Evidence(unitID: units[0].id, quote: units[0].text)]
        book.entities = [.init(id: "panel-person", typeID: "person", name: "阿岚", evidence: proof),
            .init(id: "panel-place", typeID: "place", name: "河湾", latitude: 31, longitude: 112, evidence: proof)]
        book.events = [.init(id: "panel-event", name: "初次观测", placeIDs: ["panel-place"], participantIDs: ["panel-person"], evidence: proof)]
        let definition = CompositionDefinition(sources: [
            .init(id: "events", collection: .events, scope: .book), .init(id: "selected", collection: .events, scope: .book, relation: .selected),
            .init(id: "notes", collection: .documents, scope: .book)], parts: [
            .init(id: "map", primitive: .map, sourceID: "events"), .init(id: "list", primitive: .objectList, sourceID: "events"),
            .init(id: "axis", primitive: .timeline, sourceID: "events"), .init(id: "details", primitive: .objectDetail, sourceID: "selected"),
            .init(id: "excerpt", primitive: .sourceExcerpt, sourceID: "selected"), .init(id: "note", primitive: .markdown, sourceID: "notes"),
            .init(id: "context-detail", primitive: .objectDetail, sourceID: "selected")], layout: [
            .init(id: "root", kind: .overlay, children: ["base", "list-panel", "axis-panel", "right", "context-card"]),
            .init(id: "base", kind: .part, partID: "map"), .init(id: "list-panel", kind: .part, partID: "list"), .init(id: "axis-panel", kind: .part, partID: "axis"),
            .init(id: "right", kind: .tabs, children: ["intro", "nested"]),
            .init(id: "context-card", kind: .part, partID: "context-detail", presentation: .contextual),
            .init(id: "intro", kind: .part, partID: "details"), .init(id: "nested", kind: .tabs, children: ["original", "notebook"]),
            .init(id: "original", kind: .part, partID: "excerpt"), .init(id: "notebook", kind: .part, partID: "note")], rootID: "root")
        var view = ViewDefinition(id: "panel-bridge", title: "观测工作台", kind: .knowledge)
        view.rendererID = "reading.composition"; view.composition = definition; book.views = [view]
        let source = output.appendingPathComponent("panels.txt"), bytes = Data(units.map(\.text).joined(separator: "\n").utf8)
        book.sourceHash = try BookImporter.sha256(bytes); try bytes.write(to: source)
        let anchors = try units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: $0.id, quote: $0.text, in: book) }
        book.temporalKnowledge = .init(anchors: anchors, eventMetadata: [.init(eventID: "panel-event", sourceAnchorIDs: [anchors[0].id], assertion: .explicit)])
        book = try await repository.create(book, sourceURL: source)
        let document = DocumentRecord(id: "panel-note", title: "观测读法"), markdown = "# 观测读法\n\n先选一条记录，再核对原文。"
        book = try await repository.saveDocument(project: book, document: document, markdown: markdown)
        store.readingCompanionVisible = false; store.publish(book); store.bookID = book.id; store.selectedUnitID = units[0].id; store.route = view.id
        store.loadWorkspaceMemory(); store.workspaceMemoryRevision += 1
        try await wait { self.store.renderedComponentPresentation?.matches(self.store, route: view.id) == true && self.store.renderedCompositionState?.observationStatus == .ready }
        func nativeMaps(_ view: NSView) -> [MKMapView] { (view as? MKMapView).map { [$0] } ?? view.subviews.flatMap(nativeMaps) }
        guard let content = window.contentView, let native = nativeMaps(content).first else { throw ReadingError.invalid("原生地图未挂载") }
        let mapFrame = native.convert(native.bounds, to: content)
        try check("canvasMapUsesWholeWorkspace", mapFrame.width >= content.bounds.width * 0.95 && mapFrame.height >= content.bounds.height * 0.9)
        try JSONSerialization.data(withJSONObject: ["mapFrame": NSStringFromRect(mapFrame), "workspaceBounds": NSStringFromRect(content.bounds), "mapAreaFraction": mapFrame.width * mapFrame.height / (content.bounds.width * content.bounds.height), "layout": "map canvas with floating cards"], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("canvas-space.json"))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let saved = try encoder.encode(store.book!), requests = await transport.count()
        var results = [[String: Any]]()
        func act(_ name: String = "panel_present", _ arguments: [String: Any], expectedBookID: String? = nil) async throws -> [String: Any] {
            let response = try await store.performReadingViewAction(name, data: JSONSerialization.data(withJSONObject: arguments), expectedBookID: expectedBookID ?? book.id, sourceHash: book.sourceHash)
            let row = try JSONSerialization.jsonObject(with: response) as! [String: Any]; results.append(row)
            try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("panel-presentation-results.json"), options: .atomic)
            if row["ok"] as? Bool == true && name != "panel_present" {
                // Data-selection/time tests wait for their map separately.
                // A panel's mounted ACK never pretends its camera is settled.
                try await wait { self.store.renderedCompositionState?.observationStatus.permitsVisibility == true }
            }
            return row
        }
        func shown(_ id: String, collapsed: Bool = false) -> Bool {
            guard let state = store.renderedCompositionState, state.contextID == store.readingVisibilityContextID else { return false }
            return state.presentation?.parts.contains { $0.partID == id && $0.collapsed == collapsed } == true
        }
        let missing = try await act("panel_present", ["panelID": "context-detail", "state": "open"])
        try check("panelBridgeContextRequiresARealSelection", missing["status"] as? String == "needs_selection" && !shown("excerpt"))
        let selected = try await act("view_focus", ["objectID": "panel-event", "partID": "list"])
        try check("panelBridgeSelectsEventBeforeDisplay", selected["ok"] as? Bool == true && store.makeReadingWorkspaceSnapshot()?.selectedObjectIDs == ["panel-event"])
        _ = try await act("view_set_time_window", ["at": ["narrativeOrder": 0, "narrativeDomain": "source-order"], "from": 0, "to": 1])
        let clock = store.makeReadingWorkspaceSnapshot()?.timeWindows
        try check("panelBridgeStartsWithConfirmedClock", clock?.first?.axis == "narrative-domain:source-order" && clock?.first?.from == 0 && clock?.first?.to == 1)
        let nonSelector = try await act("view_focus", ["objectID": "panel-event", "partID": "excerpt"])
        try check("panelBridgeDisplayTargetFeedbackNamesCorrectAction", nonSelector["ok"] as? Bool == false && (nonSelector["message"] as? String)?.contains("panel_present") == true)
        let opened = try await act("panel_present", ["panelID": "original", "state": "open"])
        try check("panelBridgeOpensNestedSourceTab", opened["ok"] as? Bool == true && shown("excerpt") && !shown("details"))
        try check("panelBridgeSourceHasMountedConfirmation", (opened["panelPresentation"] as? [String: Any])?["confirmedByRenderer"] as? Bool == true)
        try check("panelBridgeReportsOwningCard", (opened["panelPresentation"] as? [String: Any])?["ownerPanelID"] as? String == "right")
        let note = try await act("panel_present", ["panelID": "note", "state": "open"])
        try check("panelBridgeOpensMarkdownTabByPart", note["ok"] as? Bool == true && shown("note") && !shown("excerpt"))
        let repeated = try await act("panel_present", ["panelID": "note", "state": "open"])
        try check("panelBridgeRepeatedAlreadyOpenTabAcknowledged", repeated["ok"] as? Bool == true && shown("note"))
        _ = try await act("panel_present", ["panelID": "excerpt", "state": "open"])
        let collapsed = try await act("panel_present", ["panelID": "excerpt", "state": "collapse"])
        try check("panelBridgeCollapseKeepsHeaderAndReportsState", collapsed["ok"] as? Bool == true && shown("excerpt", collapsed: true) && collapsed["state"] as? String == "collapse")
        try await wait { self.store.renderedCompositionState?.observationStatus.permitsVisibility == true }
        try check("panelBridgeMapSettlesAfterCollapse", store.makeReadingWorkspaceSnapshot()?.mapViewports?.isEmpty == false)
        let fitAfterCollapse = try await act("map_fit_objects", ["partID": "map", "objectIDs": ["panel-event"]])
        try check("panelBridgeMapFitAfterCollapse", fitAfterCollapse["ok"] as? Bool == true)
        let expanded = try await act("panel_present", ["panelID": "excerpt", "state": "open"])
        try check("panelBridgeReopensCollapsedContent", expanded["ok"] as? Bool == true && shown("excerpt"))
        let closed = try await act("panel_present", ["panelID": "excerpt", "state": "close"])
        try check("panelBridgeCloseHidesOwningCard", closed["ok"] as? Bool == true && !shown("excerpt") && !shown("details") && !shown("note"))
        let restored = try await act("panel_present", ["panelID": "note", "state": "open"])
        try check("panelBridgeRestoresClosedCardWithRequestedTab", restored["ok"] as? Bool == true && shown("note"))
        let unknown = try await act("panel_present", ["panelID": "does-not-exist", "state": "open"])
        try check("panelBridgeUnknownTargetKeepsCurrentTab", unknown["ok"] as? Bool == false && shown("note"))
        let base = try await act("panel_present", ["panelID": "base", "state": "close"])
        try check("panelBridgeCannotHideBackgroundCanvas", base["status"] as? String == "unsupported" && shown("map"))
        let stale = try await act("panel_present", ["panelID": "excerpt", "state": "open"], expectedBookID: "wrong-book")
        try check("panelBridgeStaleBookCannotSwitchTab", stale["status"] as? String == "conflict" && shown("note"))
        let windowID = "composition." + view.id + ".right"
        store.updateWorkspaceMemory({ FloatingEdgeDockMemory.save(.init(edge: .right, fraction: 0.5), windowID: windowID, in: &$0) })
        store.workspaceMemoryRevision += 1
        try await wait { FloatingEdgeDockMemory.attachment(windowID, in: self.store.workspaceMemory) != nil }
        let undocked = try await act("panel_present", ["panelID": "excerpt", "state": "open"])
        try check("panelBridgeRestoresEdgeDockedCard", undocked["ok"] as? Bool == true && FloatingEdgeDockMemory.attachment(windowID, in: store.workspaceMemory) == nil)
        try check("panelBridgeRestoredEdgeCardShowsRequestedTab", shown("excerpt"))
        _ = try await act("panel_present", ["panelID": "excerpt", "state": "open"])
        try check("panelBridgeDisplayKeepsClockAndSelection", store.makeReadingWorkspaceSnapshot()?.timeWindows == clock && store.makeReadingWorkspaceSnapshot()?.selectedObjectIDs == ["panel-event"])
        try check("panelBridgeKeepsSavedFactsAndWorkbench", try encoder.encode(store.book!) == saved)
        let read = try await repository.readDocument(bookID: book.id, document: store.book!.activeDocuments.first!)
        try check("panelBridgeKeepsSourceAndNoteBytes", read == markdown && (try Data(contentsOf: source)) == bytes)
        let afterRequests = await transport.count()
        try check("panelBridgeDoesNotCallModel", requests == afterRequests)
        try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("panel-presentation-results.json"))
    }
    func finish(_ error: Error?) async throws {
        if !mapObservationEvents.isEmpty {
            try JSONSerialization.data(withJSONObject: mapObservationEvents, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("map-observation-events.json"))
        }
        if error != nil, let store {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let snapshot = store.makeReadingWorkspaceSnapshot() { try encoder.encode(snapshot).write(to: output.appendingPathComponent("failure-workspace.json")) }
            if let book = store.book { try encoder.encode(book).write(to: output.appendingPathComponent("failure-project.json")) }
            if let view = window?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) { try png.write(to: output.appendingPathComponent("failure-window.png")) }
            }
        }
        let records = await transport.allRecords()
        try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("model-transport-at-exit.json"))
        let result: [String: Any] = ["status": error == nil ? "passed" : "failed", "error": error?.localizedDescription ?? "", "checks": checks, "realNetworkRequests": 0, "originalLibraryUsed": false, "mountedProductionWorkspace": true,
            "storeError": store?.errorMessage ?? "", "retryQuestion": store?.queryRetryQuestion ?? "", "disclosure": store?.queryDisclosure ?? ""]
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("result.json"))
        print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
    }
}
@main private enum Main { static func main() { let app = NSApplication.shared; let delegate = WorkbenchHost(); app.delegate = delegate; app.setActivationPolicy(.regular); app.run(); withExtendedLifetime(delegate) {} } }
