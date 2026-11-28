import AppKit
import Combine
import Darwin
import Foundation
import SwiftUI
@testable import ReadingBook
@testable import ReadingCore

/// Exercises the production chat engine, repository, registry, navigation and
/// real workspace with an in-memory model transport. No network or real books.
private actor ComponentTransport {
    var mode = "organize"
    var expectedQuestion = ""
    var calls: [[String: Any]] = []
    func configure(_ value: String) { mode = value }
    func question(_ text: String) { expectedQuestion = text }
    func perform(_ request: ProviderClient.Prepared) throws -> ProviderClient.Result {
        guard request.request.url?.host == "127.0.0.1", request.request.value(forHTTPHeaderField: "Authorization") == nil,
              let body = request.request.httpBody, let payload = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw ReadingError.invalid("探针不允许真实网络或密钥。")
        }
        let messages = payload["messages"] as? [[String: Any]] ?? []
        let user = messages.lastIndex { $0["role"] as? String == "user" } ?? -1
        let results = Array(messages.dropFirst(user + 1).filter { $0["role"] as? String == "tool" })
        let names = (payload["tools"] as? [[String: Any]] ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        guard messages.contains(where: { $0["role"] as? String == "user" && $0["content"] as? String == expectedQuestion }) else { throw ReadingError.invalid("问题未原样进入模型请求。") }
        calls.append(["mode": mode, "question": expectedQuestion, "toolNames": names,
            "results": results.map { $0["content"] as? String ?? "" }, "requestBytes": body.count])
        if payload["tool_choice"] as? String == "none" {
            return answer(mode == "organize" ? "已把人物关系加入图谱：刘备与关羽同行，依据是“刘备与关羽同行”。[unit:u1]" : "已打开已有组件，使用保存的资料。")
        }
        let name: String, arguments: [String: Any]
        if mode == "organize" {
            switch results.count {
            case 0: name = "components_list"; arguments = [:]
            case 1: name = "component_show"; arguments = ["componentID": "relations"]
            case 2: name = "source_read"; arguments = ["id": "u1"]
            case 3:
                guard names.contains("knowledge_changes_propose") else { throw ReadingError.invalid("整理权限未接通。") }
                name = "knowledge_changes_propose"
                let proof: [[String: Any]] = [["unitID": "u1", "quote": "刘备与关羽同行。"]]
                arguments = ["newEntityIDs": ["liu", "guan"], "newRelationIDs": ["together"],
                    "entities": ["liu": "刘备", "guan": "关羽"].sorted { $0.key < $1.key }.map { id, title in
                        ["id": id, "typeID": "person", "name": title, "summary": "", "properties": [:], "aliases": [], "evidence": proof] as [String: Any]
                    }, "relations": [["id": "together", "fromID": "liu", "toID": "guan", "label": "同行", "evidence": proof]]]
            case 4: name = "component_show"; arguments = ["componentID": "relations"]
            default: return answer("已把人物关系加入图谱：刘备与关羽同行，依据是“刘备与关羽同行”。[unit:u1]")
            }
        } else if mode == "composition" {
            if results.isEmpty { name = "components_list"; arguments = [:] }
            else if results.count == 1 {
                name = "component_show"
                arguments = ["componentID": "reading.composition", "title": "人物与原文对照", "composition": [
                    "sources": [["id": "people", "collection": "objects", "scope": "book", "selectionGroup": "people", "timeGroup": "story"]],
                    "parts": [["id": "list", "primitive": "object.list", "sourceID": "people", "selectionGroup": "people", "timeGroup": "story"],
                              ["id": "quote", "primitive": "source.excerpt", "sourceID": "people", "selectionGroup": "people", "timeGroup": "story"]],
                    "layout": [["id": "root", "kind": "row", "children": ["left", "right"]], ["id": "left", "kind": "part", "partID": "list"], ["id": "right", "kind": "part", "partID": "quote"]], "rootID": "root"]]
            } else { return answer("已打开人物与原文对照视图，使用已有资料。") }
        } else if mode == "dsml" && results.isEmpty {
            return answer("<｜DSML｜ calls><｜DSML｜ invoke name=\"component_show\"><｜DSML｜ parameter name=\"componentID\" string=\"true\">relations</｜DSML｜ parameter></｜DSML｜ invoke></｜DSML｜ calls>")
        } else {
            if results.isEmpty { name = "component_show"; arguments = ["componentID": "relations"] }
            else { return answer("已打开已有关系图谱，没有重复创建。") }
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]), as: UTF8.self)
        return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: UUID().uuidString,
            type: "function", function: .init(name: name, arguments: json))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 40)
    }
    private func answer(_ text: String) -> ProviderClient.Result {
        .init(message: .init(role: "assistant", content: text, refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 40)
    }
    func records() -> [[String: Any]] { calls }
}
private extension Array { subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil } }

@MainActor private final class ComponentHost: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var store: AppStore!
    var checks: [String: Bool] = [:]
    var output: URL!
    var transport: ComponentTransport!
    var questionIndex = 0
    var navigationIntentCount = 0
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do { try await run(); try await finish(error: nil) }
            catch { try? await finish(error: error) }
            NSApp.terminate(nil)
        }
    }
    private func check(_ name: String, _ condition: @autoclosure () -> Bool) throws {
        checks[name] = condition(); if checks[name] != true { throw ReadingError.invalid("原生检查失败：" + name) }
    }
    private func wait(_ condition: @escaping @MainActor () -> Bool, seconds: Double = 15) async throws {
        let until = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            if ProcessInfo.processInfo.systemUptime > until { throw ReadingError.invalid("等待条件超时。") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await Task.sleep(nanoseconds: 120_000_000)
    }
    private func ask(_ text: String, organizing: Bool = false) async throws {
        questionIndex += 1
        await transport.question(text)
        store.ask(text, allowsOrganizing: organizing)
        try check("query\(questionIndex)Started", store.isQueryBusy)
        try await wait { !self.store.isQueryBusy }
        try check("query\(questionIndex)Completed", store.queryRetryQuestion == nil && store.errorMessage == nil)
    }
    private func run() async throws {
        output = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        guard output.path.hasPrefix(FileManager.default.currentDirectoryPath + "/logs/"), Bundle.main.bundleIdentifier != "org.readingbook.app" else { throw ReadingError.invalid("仅允许工作目录隔离宿主。") }
        let library = output.appendingPathComponent("library")
        UserDefaults.standard.setVolatileDomain(["library.root.path.v1": library.path, "service-profiles": Data("[]".utf8),
            "reading.hoverTranslation": false, "query-memory-enabled": false], forName: UserDefaults.argumentDomain)
        let text = "刘备与关羽同行。\n张飞来到这里。\n后文尚未分享。"
        let source = output.appendingPathComponent("book.txt"); try Data(text.utf8).write(to: source)
        var fixture = BookProject(title: "中途调用组件 · 隔离合成书", originalName: "book.txt", sourceHash: try BookImporter.sha256(Data(text.utf8)), units: [
            .init(id: "u1", order: 0, chapter: "开头", page: 1, text: "刘备与关羽同行。"),
            .init(id: "u2", order: 1, chapter: "相逢", page: 2, text: "张飞来到这里。"),
            .init(id: "u3", order: 2, chapter: "后文", page: 3, text: "后文尚未分享。")])
        PluginEngine.seed(&fixture); fixture.views = []; fixture.lastUnitID = "u2"
        let repository = LibraryRepository(rootURL: library)
        fixture = try await repository.create(fixture, sourceURL: source)
        let note = DocumentRecord(id: "reader-note", title: "保留的读者笔记"), noteBody = "保留 e\u{301} 🙂 $x^2$。"
        fixture = try await repository.saveDocument(project: fixture, document: note, markdown: noteBody)
        transport = ComponentTransport(); let transport = transport!
        store = AppStore(sharedAIRequests: AIRequestCoordinator(transport: { try await transport.perform($0) }))
        store.libraryRootURL = library; store.repository = repository; store.books = [fixture]; store.bookID = fixture.id
        store.selectedUnitID = "u2"; store.route = "reader"; store.queryScope = .readSoFar
        store.settings = .init(baseURL: "http://127.0.0.1:1/disabled", model: "offline-fixture", maxRequestsPerRun: 16,
            maxOutputTokens: 1_000, contextWindowTokens: 128_000)
        store.apiKey = ""; store.queryMemoryEnabled = false; store.readingScopeCurrent = false
        window = NSWindow(contentRect: .init(x: 80, y: 70, width: 1120, height: 760), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "ReadingBook 中途组件 · 隔离回归"; window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WorkspaceView().environmentObject(store).environmentObject(ReadingTypographySettings()))
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        try await wait { self.window.isVisible }
        store.queryInteractionMode = .functional
        let explicit = "给我弄个关系图谱组件，帮我理一理读到这里的人物关系。"
        try await ask(explicit, organizing: true)
        let organized = store.book!
        try check("newRelationsViewOpened", store.route == organized.views.first { $0.kind == .relations }?.id)
        try check("evidencedAnalysisSavedAfterViewAppend", organized.entities.count == 2 && organized.relations.count == 1)
        try check("noFutureEvidence", organized.entities.flatMap(\.evidence).allSatisfy { $0.unitID == "u1" } && organized.relations.allSatisfy { $0.evidence.allSatisfy { $0.unitID == "u1" } })
        try check("oneViewDespiteRepeatedShow", organized.views.count == 1)
        try check("originalQuestionExact", organized.chats.first { $0.role == "user" }?.content == explicit)
        await transport.configure("dsml"); store.queryInteractionMode = .reading
        store.settings.model = "deepseek-v4.1-fixture"
        try await ask("我记不太清了，帮我理一理这些人物剧情的关系。")
        try check("implicitRequestPipelineReusesExisting", store.book?.views.count == 1 && store.route == organized.views[0].id)
        try check("readingModeDidNotChangeAnalysis", store.book?.entities == organized.entities && store.book?.relations == organized.relations)
        let dsmlCalls = await transport.records().filter { $0["mode"] as? String == "dsml" }
        try check("nativeDSMLCompatibilityUsesOneToolRound", dsmlCalls.count == 2 && store.route == organized.views[0].id)
        await transport.configure("composition")
        try await ask("把人物列表和原文放在一起看吧。")
        try check("customCompositionCreatedAndOpened", store.book?.views.count == 2 && store.book?.views.last?.rendererID == "reading.composition" && store.route == store.book?.views.last?.id)
        let priorSelected = store.selectedObjectID
        store.selectedObjectID = "stale-reader-selection"
        let compositionState = store.makeReadingWorkspaceSnapshot()
        store.selectedObjectID = priorSelected
        try check("compositionDoesNotReportAnotherViewsClock", compositionState?.timeAxis == nil && compositionState?.timeFrom == nil && compositionState?.timeTo == nil && compositionState?.currentTime == nil && compositionState?.context?.timeFrom == nil && compositionState?.context?.timeTo == nil)
        try check("compositionDoesNotReportAnotherViewsSelection", compositionState?.selectedObjectIDs.isEmpty == true)
        try await ask("再打开刚才的人物原文对照。")
        try check("identicalCompositionReused", store.book?.views.count == 2)
        let before = store.book!, access = store.readingViewToolAccess(bookID: fixture.id, sourceHash: fixture.sourceHash)
        _ = try await access.performViewAction("component_show", Data(#"{"componentID":"relations"}"#.utf8))
        try await Task.sleep(nanoseconds: 250_000_000)
        let navigationObserver = store.$requestedWorkspaceRoute.dropFirst().sink { [weak self] route in
            if route != nil { self?.navigationIntentCount += 1 }
        }
        defer { navigationObserver.cancel() }
        let navigationBefore = navigationIntentCount
        var usageBefore = rusage(), usageAfter = rusage()
        getrusage(RUSAGE_SELF, &usageBefore)
        let epochBefore = store.currentBookRevision, start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<8 {
            let receipt = try await access.performViewAction("component_show", Data(#"{"componentID":"relations"}"#.utf8))
            guard String(decoding: receipt, as: UTF8.self).contains("\"opened\":true") else {
                throw ReadingError.invalid("重复打开未得到真实回执：" + String(decoding: receipt, as: UTF8.self) +
                    "; editing=\(store.editorDirty), settingsEditable=\(store.canEditAISettings), storage=\(store.storageState.working), saving=\(store.isSavingDocument), committing=\(store.isCommittingLocalWrite), mouse=\(NSEvent.pressedMouseButtons)")
            }
        }
        getrusage(RUSAGE_SELF, &usageAfter)
        func milliseconds(_ usage: rusage) -> Double {
            Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)*1000 + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)/1000
        }
        let measured: [String: Any] = ["operations": 8, "currentBookPublications": store.currentBookRevision-epochBefore,
            "navigationIntents": navigationIntentCount-navigationBefore,
            "cpuMs": milliseconds(usageAfter)-milliseconds(usageBefore), "elapsedMs": (ProcessInfo.processInfo.systemUptime-start)*1000,
            "sameViewReused": store.book?.views == before.views, "realNetworkRequests": 0]
        try JSONSerialization.data(withJSONObject: measured, options: [.prettyPrinted,.sortedKeys]).write(to: output.appendingPathComponent("repeat-show-cost.json"))
        try check("repeatedShowDoesNotRepublishBook", store.currentBookRevision == epochBefore && store.book?.views == before.views)
        try check("repeatedShowDoesNotRenavigate", navigationIntentCount == navigationBefore)
        let relationRoute = store.route
        let componentOwner = ReadingQueryHostOwner(root: library, bookID: fixture.id, sourceHash: fixture.sourceHash, runID: nil)
        store.requestedWorkspaceRoute = relationRoute
        let duplicate = try await store.performReadingComponentAction("component_show", data: Data(#"{"componentID":"relations"}"#.utf8), owner: componentOwner, session: ReadingComponentToolSession())
        try check("samePendingPresentationCleared", String(decoding: duplicate, as: UTF8.self).contains("\"opened\":true") && store.requestedWorkspaceRoute == nil && store.route == relationRoute)
        let viewOnly = try await store.performReadingComponentAction("component_show", data: JSONSerialization.data(withJSONObject: ["viewID": relationRoute]), owner: componentOwner, session: ReadingComponentToolSession())
        try check("savedViewIDAloneOpensOwnedRenderer", String(decoding: viewOnly, as: UTF8.self).contains("\"opened\":true") && store.route == relationRoute)
        let mismatched = try await store.performReadingComponentAction("component_show", data: JSONSerialization.data(withJSONObject: ["componentID": "cards", "viewID": relationRoute]), owner: componentOwner, session: ReadingComponentToolSession())
        try check("savedViewExplicitRendererMismatchRejected", String(decoding: mismatched, as: UTF8.self).contains("\"status\":\"unsupported\"") && store.route == relationRoute)
        let absent = try await store.performReadingComponentAction("component_show", data: Data(#"{"viewID":"not-a-saved-view"}"#.utf8), owner: componentOwner, session: ReadingComponentToolSession())
        try check("absentSavedViewNeverCreatesAnotherComponent", String(decoding: absent, as: UTF8.self).contains("\"status\":\"unsupported\"") && store.route == relationRoute && store.book?.views == before.views)
        store.requestedWorkspaceRoute = "reader"
        let pending = try await store.performReadingComponentAction("component_show", data: Data(#"{"componentID":"relations"}"#.utf8), owner: componentOwner, session: ReadingComponentToolSession())
        try check("differentPendingNavigationPreserved", String(decoding: pending, as: UTF8.self).contains("\"status\":\"busy\"") && store.requestedWorkspaceRoute == "reader")
        try await wait { self.store.route == "reader" && self.store.requestedWorkspaceRoute == nil }
        store.route = relationRoute
        try await wait { self.store.renderedComponentPresentation?.matches(self.store, route: relationRoute) == true }
        store.showingPlugins = true
        try await wait { self.store.showingPlugins && self.store.renderedComponentPresentation?.unobscured == false }
        let beforeObscured = navigationIntentCount
        let uncovered = try await access.performViewAction("component_show", Data(#"{"componentID":"relations"}"#.utf8))
        try check("managementOverlayReallyClosedBeforeSuccess", String(decoding: uncovered, as: UTF8.self).contains("\"opened\":true") && !store.showingPlugins && navigationIntentCount == beforeObscured+1 && store.renderedComponentPresentation?.matches(store, route: relationRoute) == true)
        let editorStarted = ProcessInfo.processInfo.systemUptime
        let editorInitial = try await access.performViewAction("component_show", Data(#"{"componentID":"editor"}"#.utf8))
        let initiallyOpened = String(decoding: editorInitial, as: UTF8.self).contains("\"opened\":true")
        let initiallyMounted = store.isNotesForeground && store.renderedComponentPresentation?.matches(store, route: "editor") == true
        try check("notesFirstReceiptNeverInventsOpened", initiallyOpened ? initiallyMounted :
            String(decoding: editorInitial, as: UTF8.self).contains("\"status\":\"busy\"") && (store.requestedWorkspaceRoute == "editor" || initiallyMounted))
        // component_show intentionally returns bounded busy while a native
        // presentation is pending. Observe that intent settling without
        // resubmitting it before asking for a ready acknowledgement.
        let editor = editorInitial
        let editorState: [String: Any] = ["receipt": String(decoding: editor, as: UTF8.self), "route": store.route,
            "requestedRoute": store.requestedWorkspaceRoute as Any? ?? NSNull(), "notesForeground": store.isNotesForeground,
            "notesPresented": store.isNotesPresented, "hasAuxiliary": store.hasWorkspaceAuxiliary,
            "presentationMatchesEditor": store.renderedComponentPresentation?.matches(store, route: "editor") == true,
            "presentationRoute": store.renderedComponentPresentation?.route as Any? ?? NSNull(),
            "presentationUnobscured": store.renderedComponentPresentation?.unobscured as Any? ?? NSNull(),
            "canEditAISettings": store.canEditAISettings, "saving": store.isSavingDocument, "pressedMouseButtons": NSEvent.pressedMouseButtons,
            "windowKey": window.isKeyWindow, "attachedSheet": window.attachedSheet != nil, "modalWindow": NSApp.modalWindow != nil]
        try JSONSerialization.data(withJSONObject: editorState, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("editor-transition.json"))
        try await wait { self.store.isNotesForeground && self.store.requestedWorkspaceRoute == nil && self.store.renderedComponentPresentation?.matches(self.store, route: "editor") == true }
        try check("notesIntentSettlesBeforeReadyReceipt", store.isNotesForeground && store.requestedWorkspaceRoute == nil)
        let notesOwner = store.notesPresentation?.id, beforeReadyNavigation = navigationIntentCount, beforeReadyViews = store.book?.views
        let editorReady = initiallyOpened ? editorInitial : try await access.performViewAction("component_show", Data(#"{"componentID":"editor"}"#.utf8))
        try check("notesReadyRetryKeepsPresentationAndViews", store.notesPresentation?.id == notesOwner && navigationIntentCount == beforeReadyNavigation && store.book?.views == beforeReadyViews)
        try check("notesForegroundReallyPresented", String(decoding: editorReady, as: UTF8.self).contains("\"opened\":true") && store.isNotesForeground && store.renderedComponentPresentation?.matches(store, route: "editor") == true)
        try JSONSerialization.data(withJSONObject: ["initialReceipt": String(decoding: editorInitial, as: UTF8.self), "readyReceipt": String(decoding: editorReady, as: UTF8.self),
            "settledMilliseconds": (ProcessInfo.processInfo.systemUptime - editorStarted) * 1000], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("editor-transition-settled.json"))
        if let owner = store.notesPresentation { store.dismissWorkspaceAuxiliary(owner.id) }
        store.route = relationRoute
        try await wait { self.store.renderedComponentPresentation?.matches(self.store, route: relationRoute) == true }
        let oldMount = store.renderedComponentPresentation?.mountID
        window.contentView = NSView()
        try await wait { self.store.renderedComponentPresentation == nil }
        window.contentView = NSHostingView(rootView: WorkspaceView().environmentObject(store).environmentObject(ReadingTypographySettings()))
        try await wait { self.store.renderedComponentPresentation?.matches(self.store, route: relationRoute) == true }
        try check("removedWorkspacePresentationNotReused", oldMount != nil && store.renderedComponentPresentation?.mountID != oldMount)
        // An intent can be queued while no workspace is mounted, including
        // replacement of its presentation subtree after a sheet closes.
        window.contentView = NSView()
        try await wait { self.store.renderedComponentPresentation == nil }
        let unmountedEditor = try await access.performViewAction("component_show", Data(#"{"componentID":"editor"}"#.utf8))
        try check("unmountedNotesNeverClaimsOpened", String(decoding: unmountedEditor, as: UTF8.self).contains("\"status\":\"busy\"") &&
            String(decoding: unmountedEditor, as: UTF8.self).contains("\"opened\":false") && store.requestedWorkspaceRoute == "editor" && store.renderedComponentPresentation == nil)
        window.contentView = NSHostingView(rootView: WorkspaceView().environmentObject(store).environmentObject(ReadingTypographySettings()))
        try await wait { self.store.isNotesForeground && self.store.requestedWorkspaceRoute == nil && self.store.renderedComponentPresentation?.matches(self.store, route: "editor") == true }
        let pendingEditor = try await access.performViewAction("component_show", Data(#"{"componentID":"editor"}"#.utf8))
        try check("pendingIntentSurvivesWorkspaceRemount", String(decoding: pendingEditor,as:UTF8.self).contains("\"opened\":true") && store.requestedWorkspaceRoute == nil && store.isNotesForeground && store.renderedComponentPresentation?.matches(store,route:"editor") == true)
        if let owner = store.notesPresentation { store.dismissWorkspaceAuxiliary(owner.id) }
        store.route = relationRoute
        try await wait { self.store.renderedComponentPresentation?.matches(self.store,route:relationRoute) == true }


        store.route = "reader"
        let noteRequest = PositionNoteRequest(owner: WorkspacePickerOwner(store: store), text: "未保存的便签 e\u{301} 🙂")
        store.positionNoteRequest = noteRequest
        try await wait { self.store.route == "reader" }
        let noteReceipt = try await access.performViewAction("component_show", Data(#"{"componentID":"relations"}"#.utf8))
        try JSONSerialization.data(withJSONObject: ["receipt": String(decoding: noteReceipt, as: UTF8.self), "route": store.route,
            "draftText": store.positionNoteRequest?.text ?? "", "draftIDPreserved": store.positionNoteRequest?.id == noteRequest.id], options: [.prettyPrinted,.sortedKeys])
            .write(to: output.appendingPathComponent("active-note-navigation.json"))
        try check("activePositionNoteDraftNotNavigatedOrDiscarded", String(decoding: noteReceipt, as: UTF8.self).contains("needs_confirmation") && store.route == "reader" && store.positionNoteRequest?.id == noteRequest.id && store.positionNoteRequest?.text == noteRequest.text && store.book?.views == before.views)
        store.positionNoteRequest = nil; store.positionNoteDraftBuffer = nil
        let binding = PositionNoteBindingRequest(owner: WorkspacePickerOwner(store: store), documentID: note.id)
        store.positionNoteBinding = binding
        // The text fixture normally binds immediately on the next UI update.
        // Exercise admission synchronously before that automatic text binding;
        // the production action is the same one reached through the bridge.
        let bindingReceipt = try await store.performReadingComponentAction("component_show", data: Data(#"{"componentID":"relations"}"#.utf8),
            owner: ReadingQueryHostOwner(root: library, bookID: fixture.id, sourceHash: fixture.sourceHash, runID: nil), session: ReadingComponentToolSession())
        try check("activePositionBindingNotNavigated", String(decoding: bindingReceipt, as: UTF8.self).contains("needs_confirmation") && store.route == "reader" && store.positionNoteBinding?.id == binding.id && store.book?.views == before.views)
        store.positionNoteBinding = nil
        store.editorDirty = true
        let dirty = try await access.performViewAction("component_show", Data(#"{"componentID":"cards"}"#.utf8))
        try check("dirtyDraftNotNavigatedOrDiscarded", String(decoding: dirty, as: UTF8.self).contains("needs_confirmation") && store.book?.views == before.views && store.editorDirty)
        store.editorDirty = false
        let unknown = try await access.performViewAction("component_show", Data(#"{"componentID":"not.installed"}"#.utf8))
        try check("unknownRendererRejected", String(decoding: unknown, as: UTF8.self).contains("unsupported") && store.book?.views == before.views)
        let runID = UUID(); store.queryRunID = runID
        let runAccess = store.readingViewToolAccess(bookID: fixture.id, sourceHash: fixture.sourceHash, runID: runID)
        store.queryRunID = UUID()
        do { _ = try await runAccess.performViewAction("component_show", Data(#"{"componentID":"cards"}"#.utf8)); throw ReadingError.invalid("旧请求不应执行。") }
        catch is CancellationError { checks["staleRunRejected"] = true }
        store.queryRunID = nil
        store.libraryRootURL = output.appendingPathComponent("other-library")
        do { _ = try await access.performViewAction("component_show", Data(#"{"componentID":"cards"}"#.utf8)); throw ReadingError.invalid("旧书库操作不应执行。") }
        catch is CancellationError { checks["sameBookAcrossRootsRejected"] = true }
        store.libraryRootURL = library
        let reloaded = try await repository.loadAll().first!
        try check("configurationAndAnalysisSurviveReload", reloaded.views == before.views && reloaded.entities == before.entities && reloaded.relations == before.relations)
        let savedNote = try await repository.readDocument(bookID: fixture.id, document: note)
        try check("noteBytesAndSourceUnitsPreserved", savedNote == noteBody && reloaded.units == fixture.units && reloaded.sourceHash == fixture.sourceHash)
        let previousBooks = store.books, previousBookID = store.bookID
        var other = before; other.id = "queued-navigation-other-book"
        store.books.append(other); store.requestedWorkspaceRoute = "editor"; store.bookID = other.id
        try check("bookChangeClearsQueuedComponentIntent", store.requestedWorkspaceRoute == nil && store.notesPresentation == nil)
        store.bookID = previousBookID; store.books = previousBooks
        let records = await transport.records()
        try check("pureReadingHasComponentsButNoWrites", records.filter { $0["mode"] as? String != "organize" }.allSatisfy {
            let names = Set($0["toolNames"] as? [String] ?? [])
            return names.isSuperset(of: ["component_show", "view_select", "view_show_event", "view_set_time_window", "workspace_context_get"])
                && names.isDisjoint(with: ReadingQueryToolCatalog.proposalNames)
        })
        try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("model-transport.json"))
        try JSONEncoder().encode(reloaded).write(to: output.appendingPathComponent("final-fixture.json"))
        store.libraryRootURL = library
        store.route = organized.views[0].id
        try await wait { self.store.makeReadingWorkspaceSnapshot()?.visibleObjects != nil }
        try check("rendererPublishesOwnedActualVisibility", store.renderedWorkspaceVisibility?.contextID == store.readingVisibilityContextID)
        let visible = store.renderedWorkspaceVisibility!
        store.renderedWorkspaceVisibility?.contextID = nil
        try check("legacyUnownedVisibilityNotReused", store.makeReadingWorkspaceSnapshot()?.visibleObjects == nil)
        store.renderedWorkspaceVisibility = visible
        let frozen = try ReadingQuerySnapshot.freeze(scope: .page, in: store.book!, context: .init(unitID: "u1", page: 1))
        try store.installComponentView(route: store.route, snapshot: frozen, context: .init(unitID: "u1", page: 1))
        try check("changedRangeRejectsPriorVisibility", store.makeReadingWorkspaceSnapshot()?.visibleObjects == nil)
        var current = visible; current.contextID = store.readingVisibilityContextID
        store.renderedWorkspaceVisibility = current
        try check("matchingRangeAcceptsCurrentVisibility", store.makeReadingWorkspaceSnapshot()?.visibleObjects != nil)
        let sameRoute = store.route
        store.route = "reader"
        try check("otherRouteRejectsPriorVisibility", store.makeReadingWorkspaceSnapshot()?.visibleObjects == nil)
        store.route = sameRoute
        store.libraryRootURL = output.appendingPathComponent("another-root")
        try check("otherRootRejectsPriorVisibility", store.makeReadingWorkspaceSnapshot()?.visibleObjects == nil)
        store.libraryRootURL = library
        store.bookID = nil; store.bookID = fixture.id
        try check("reopenedBookRejectsPriorVisibility", store.makeReadingWorkspaceSnapshot()?.visibleObjects == nil)
        try await verifyWorkbenchReuse(repository: repository, library: library)
        if CommandLine.arguments.contains("--inspect") {
            store.route = "reader"
            try Data("ready".utf8).write(to: output.appendingPathComponent("inspection-ready"))
            while !FileManager.default.fileExists(atPath: output.appendingPathComponent("end-inspection").path) {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        window.close()
    }
    private func verifyWorkbenchReuse(repository: LibraryRepository, library: URL) async throws {
        let initial = store.book!, saved = initial.views.first { $0.rendererID == "reading.composition" }!
        let owner = ReadingQueryHostOwner(root: library, bookID: initial.id, sourceHash: initial.sourceHash, runID: nil)
        let session = ReadingComponentToolSession()
        func action(_ name: String, _ fields: [String: Any]) async throws -> [String: Any] {
            let result = try await store.performReadingComponentAction(name, data: JSONSerialization.data(withJSONObject: fields), owner: owner, session: session)
            return try JSONSerialization.jsonObject(with: result) as! [String: Any]
        }
        let routeBefore = store.route, epochBefore = store.currentBookRevision
        let declaration = try await action("components_list", ["viewID": saved.id])
        let initialRevision = try ReadingComponentLayout.revision(saved)
        try check("workbenchReadReturnsLatestDefinitionWithoutNavigation", declaration["ok"] as? Bool == true && declaration["composition"] != nil && declaration["layoutRevision"] as? String == initialRevision && store.route == routeBefore && store.currentBookRevision == epochBefore)
        var definition = saved.composition!
        definition.parts.append(.init(id: "selected-detail", primitive: .objectDetail, sourceID: definition.sources[0].id, title: "所选内容",
            selectionGroup: definition.sources[0].selectionGroup, timeGroup: definition.sources[0].timeGroup))
        let oldRoot = definition.rootID
        definition.layout.append(.init(id: "extended-root", kind: .column, children: [oldRoot, "selected-detail-row"]))
        definition.layout.append(.init(id: "selected-detail-row", kind: .part, partID: "selected-detail"))
        definition.rootID = "extended-root"
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(definition))
        let gate = try await action("component_show", ["componentID":"reading.composition", "title":"同一读法的新组件", "composition":encoded])
        try check("existingWorkbenchPreventsAccidentalCopy", gate["status"] as? String == "reuse_required" && gate["ok"] as? Bool == false && store.book!.views == initial.views)
        let stale = try await action("components_list", ["viewID":saved.id])
        let updated = try await action("component_show", ["viewID":saved.id, "layoutRevision":stale["layoutRevision"]!, "composition":encoded, "title":"通用内容研读"])
        try check("workbenchDefinitionUpdatesSameNavigationIdentity", updated["opened"] as? Bool == true && updated["created"] as? Bool == false && updated["definitionUpdated"] as? Bool == true && store.book!.views.count == initial.views.count && store.route == saved.id)
        try check("workbenchNewPartsActuallySaved", store.book!.views.first { $0.id == saved.id }?.composition == definition && store.book!.views.first { $0.id == saved.id }?.title == "通用内容研读")
        let latest = try await action("components_list", ["viewID":saved.id])
        try check("workbenchOnDemandReadFollowsCurrentHostNotOldChat", latest["layoutRevision"] as? String == updated["layoutRevision"] as? String && latest["layoutRevision"] as? String != declaration["layoutRevision"] as? String && (latest["composition"] as? [String:Any])?["rootID"] as? String == "extended-root")
        let beforeNoOp = store.currentBookRevision
        let repeated = try await action("component_show", ["viewID":saved.id,"layoutRevision":latest["layoutRevision"]!,"composition":encoded])
        try check("workbenchIdenticalUpdateDoesNotRepublishOrCopy", repeated["opened"] as? Bool == true && repeated["definitionUpdated"] as? Bool == false && store.currentBookRevision == beforeNoOp && store.book!.views.count == initial.views.count)
        let bytes = try Data(contentsOf: library.appendingPathComponent("books/\(initial.id)/project.json"))
        do { _ = try await action("component_show", ["viewID":saved.id,"layoutRevision":declaration["layoutRevision"]!,"composition":encoded]); throw ReadingError.invalid("不应覆盖过期定义。") }
        catch let error as ReadingError { try check("workbenchStaleDefinitionRejected", error.localizedDescription.contains("已变化")) }
        let afterStale = try Data(contentsOf:library.appendingPathComponent("books/\(initial.id)/project.json"))
        try check("workbenchStaleUpdateKeepsCanonicalBytes", afterStale == bytes)
        let restored = try await action("component_show", ["viewID":saved.id,"layoutRevision":updated["layoutRevision"]!,"restoreLayout":true])
        try check("workbenchRestoreKeepsIDAndOriginalParts", restored["opened"] as? Bool == true && store.book!.views.first { $0.id == saved.id }?.composition == saved.composition && store.book!.views.first { $0.id == saved.id }?.title == saved.title && store.book!.views.count == initial.views.count)
        let separated = try await action("component_show", ["componentID":"reading.composition","createNew":true,"title":"明确另存的独立读法","composition":encoded])
        try check("explicitSeparateWorkbenchStillCreatesAndOpens", separated["created"] as? Bool == true && separated["opened"] as? Bool == true && store.book!.views.count == initial.views.count + 1 && separated["viewID"] as? String != saved.id)
        let reloaded = try await repository.loadAll().first!
        try check("workbenchEditsKeepSharedFactsAndNotes", reloaded.entities == initial.entities && reloaded.events == initial.events && reloaded.relations == initial.relations && reloaded.documents == initial.documents && reloaded.units == initial.units)
    }
    private func finish(error: Error?) async throws {
        if let transport { try JSONSerialization.data(withJSONObject: await transport.records(), options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("model-transport-at-exit.json")) }
        let result: [String: Any] = ["status": error == nil ? "passed" : "failed", "error": error?.localizedDescription ?? "", "checks": checks,
            "realNetworkRequests": 0, "originalLibraryUsed": false, "mountedProductionWorkspace": true,
            "storeError": store?.errorMessage ?? "", "retryQuestion": store?.queryRetryQuestion ?? "", "disclosure": store?.queryDisclosure ?? ""]
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("result.json"))
        print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
    }
}
@main private enum DynamicComponentMain {
    static func main() { let app = NSApplication.shared; let delegate = ComponentHost(); app.delegate = delegate; app.setActivationPolicy(.regular); app.run(); withExtendedLifetime(delegate) {} }
}
