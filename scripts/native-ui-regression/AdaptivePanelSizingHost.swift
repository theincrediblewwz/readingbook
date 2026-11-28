import AppKit
import Foundation
import SwiftUI
@testable import ReadingBook
@testable import ReadingCore

private actor DenyTransport {
    private var attempts = 0
    func count() -> Int { attempts }
    func perform(_ prepared: ProviderClient.Prepared) throws -> ProviderClient.Result { attempts += 1; throw ReadingError.invalid("No model in sizing regression") }
}
@MainActor private final class Harness: ObservableObject {
    @Published var lines = 1
    @Published var open = true
    @Published var scene = "reader"
    @Published var reduceMotion = false
    @Published var graphItems: [GraphItem] = []
    @Published var graphSelected: String? = "short"
    let dock = WorkspaceDockCoordinator()
    var frames: [String: CGRect] = [:]
    var measured: [String: [String: CGFloat]] = [:]
    var samples: [(Double, CGFloat)] = []
}
private struct PanelHarnessRoot: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var state: Harness
    var body: some View {
        Group {
            if state.scene == "workspace" { WorkspaceView() }
            else { panels.workspaceFloatingLayer(dock: state.dock) }
        }.onPreferenceChange(ReadingPanelHeights.self) { state.measured = $0 }
            .onPreferenceChange(WorkspaceChromeBoundsPreference.self) { values in
                if let frame = values["graph-browser.sizing.graph"] { state.frames["graph"] = frame }
            }
            .environment(\.readingReduceMotion, state.reduceMotion)
    }
    private var panels: some View {
        GeometryReader { geometry in
            Group {
                if state.scene == "reader" {
                    ReaderFloatingPanel(title: "内容尺寸 · 测试卡", icon: "doc.text", width: 400, height: 520,
                        isPresented: $state.open, viewport: geometry.size, memoryIDOverride: "sizing.fixture", bottomReserve: 24,
                        resizable: true, onFrameChange: { frame in
                            state.frames["reader"] = frame
                            state.samples.append((ProcessInfo.processInfo.systemUptime, frame.height))
                        }) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(0..<state.lines, id: \.self) { index in
                                    Text("第\(index + 1)条观测：核对当前内容和它的原文出处，保留独立移动和缩放。")
                                        .font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
                                }
                            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight()
                        }
                    }
                } else if state.scene == "companion" {
                    ReaderFloatingPanel(title: "伴读与对话", icon: "sparkles", width: 520, height: 620,
                        minimumWidth: ReadingCompanionToolbarMetrics.minimumPanelWidth,
                        isPresented: $state.open, viewport: geometry.size, memoryIDOverride: "sizing.companion", bottomReserve: 24,
                        resizable: true, showsCompanionTabs: true,
                        onFrameChange: { state.frames["companion"] = $0 }) { ReaderAIPanel() }
                } else if state.scene == "outline" {
                    ReaderFloatingPanel(title: "目录与书签", icon: "list.bullet", width: 330, height: 560, trailing: false,
                        isPresented: $state.open, viewport: geometry.size, memoryIDOverride: "sizing.outline", bottomReserve: 24,
                        onFrameChange: { state.frames["outline"] = $0 }) { ReaderOutlinePanel(bookmarksOnly: .constant(true)) }
                } else if state.scene == "graph" {
                    FloatingGraphWorkspace(items: state.graphItems, memoryID: "sizing.graph", selectedNodeID: state.graphSelected,
                        select: { state.graphSelected = $0.id }, open: { _ in }) { _, _, _ in Color.white }
                } else if state.scene == "inspector" {
                    ObjectInspector(id: state.graphSelected ?? "short").frame(width: 440).readingFittedHeight(minimum: 220, maximum: 580)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { state.frames["inspector"] = CGRect(origin: .zero, size: $0) }
                } else { Color.clear }
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }
    }
}

@MainActor private final class Host: NSObject, NSApplicationDelegate {
    var window: NSWindow!, store: AppStore!, output: URL!
    var host: NSHostingView<AnyView>!
    let state = Harness()
    var checks: [String: Bool] = [:]
    var observations: [String: Any] = [:]
    var requests = 0
    let transport = DenyTransport()
    func applicationDidFinishLaunching(_ notification: Notification) { Task { @MainActor in
        do { try await run(); requests = await transport.count(); try write("passed") }
        catch { requests = await transport.count(); try? write("failed", error.localizedDescription) }
        if CommandLine.arguments.contains("--inspect") || CommandLine.arguments.contains("--manual-only") {
            var last = ""
            while !FileManager.default.fileExists(atPath: output.appendingPathComponent("finish").path) {
                let data = (try? JSONEncoder().encode(store.renderedCompositionState?.presentation)) ?? Data()
                let current = String(decoding: data, as: UTF8.self)
                if current != last { try? data.write(to: output.appendingPathComponent("inspection-layout.json"), options: .atomic); last = current }
                let command = output.appendingPathComponent("inspection-command.json")
                if let bytes = try? Data(contentsOf: command), let values = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
                    try? FileManager.default.removeItem(at: command)
                    if let scene = values["scene"] as? String { state.scene = scene }
                    if let lines = values["lines"] as? Int { state.lines = lines }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? JSONSerialization.data(withJSONObject: ["frames": state.frames.mapValues(NSStringFromRect), "memory": String(describing: store.workspaceMemory.panels)], options: .prettyPrinted).write(to: output.appendingPathComponent("inspection-final.json"))
        }
        window?.contentView = nil; window?.close(); NSApp.terminate(nil)
    } }
    func write(_ status: String, _ error: String = "") throws {
        observations["lastMeasured"] = state.measured
        if let controller = store?.requestHistoryWindow {
            observations["requestController"] = Dictionary(uniqueKeysWithValues: Mirror(reflecting: controller).children.compactMap { field in field.label.map { ($0, String(describing: field.value)) } })
            observations["requestWindows"] = NSApp.windows.filter { $0.title == "请求记录与详情" }.map { NSStringFromRect($0.frame) }
        }
        observations["graphSelection"] = state.graphSelected ?? "none"
        observations["selectedUnit"] = store?.selectedUnitID ?? "none"
        observations["entityLengths"] = store?.book?.entities.map { ["id": $0.id, "characters": $0.summary.count] } ?? []
        observations["lastFrames"] = state.frames.mapValues(NSStringFromRect)
        if let layout = store?.renderedCompositionState?.presentation { observations["lastLayout"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(layout)) }
        if let selected = store?.renderedCompositionState?.selectedIDs { observations["lastSelected"] = selected }
        try JSONSerialization.data(withJSONObject: ["status": status, "checks": checks, "observations": observations,
            "error": error, "realNetworkRequests": 0, "modelAttempts": requests, "originalLibraryUsed": false], options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("result.json"), options: .atomic)
    }
    func check(_ name: String, _ value: @autoclosure () -> Bool) throws {
        checks[name] = value(); guard checks[name] == true else { throw ReadingError.invalid(name) }
    }
    func settle(_ condition: @escaping () -> Bool = { true }, seconds: Double = 10) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            try await Task.sleep(for: .milliseconds(80))
            if condition() { try await Task.sleep(for: .milliseconds(300)); return }
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw ReadingError.invalid("Layout did not settle")
    }
    func scene(_ value: String) async throws { state.open = true; state.scene = value; try await settle() }
    func dimension(_ key: String) -> CGFloat { state.frames[key]?.height ?? 0 }
    func act(_ name: String, _ args: [String: Any]) async throws {
        _ = try await store.performReadingViewAction(name, data: JSONSerialization.data(withJSONObject: args), expectedBookID: store.bookID!, sourceHash: store.book!.sourceHash)
        try await settle()
    }
    func panelHeight(_ id: String) -> Double {
        (store.renderedCompositionState?.presentation?.parts.first { $0.partID == id }?.panelHeightFraction ?? 0) * Double(window.contentView!.bounds.height)
    }
    func run() async throws {
        output = URL(fileURLWithPath: CommandLine.arguments[1]); let library = output.appendingPathComponent("library")
        guard Bundle.main.bundleIdentifier != "org.readingbook.app" else { throw ReadingError.invalid("Isolated host required") }
        UserDefaults.standard.setVolatileDomain(["library.root.path.v1": library.path, "service-profiles": Data("[]".utf8), "query-memory-enabled": false,
            "reading.hoverTranslation": false], forName: UserDefaults.argumentDomain)
        let long = (1...40).map { "第\($0)项详细观测，说明时间、地点、参与者与原文依据；这是隔离排版数据，不写入真实书库。" }.joined(separator: "\n\n")
        let units = [SourceUnit(id: "u1", order: 0, chapter: "一", page: 1, text: "阿岚在河湾完成初次观测。"),
                     SourceUnit(id: "u2", order: 1, chapter: "二", page: 2, text: "柏舟的详细观测如下。\n\n" + long)]
        var book = BookProject(title: "通用面板尺寸 · 隔离样例", originalName: "panels.txt", sourceHash: "fixture", units: units)
        PluginEngine.seed(&book)
        book.entities = [.init(id: "short", typeID: "person", name: "阿岚", summary: "一行说明。", evidence: [.init(unitID: "u1", quote: units[0].text)]),
            .init(id: "long", typeID: "person", name: "柏舟", summary: long, evidence: [.init(unitID: "u2", quote: units[1].text)]),
            .init(id: "place", typeID: "place", name: "河湾", latitude: 31, longitude: 112, evidence: [.init(unitID: "u1", quote: units[0].text)])]
        book.events = [.init(id: "event", name: "初次观测", placeIDs: ["place"], participantIDs: ["short"], evidence: [.init(unitID: "u1", quote: units[0].text)])]
        book.relations = [.init(id: "relation", fromID: "short", toID: "place", label: "观测于", evidence: [.init(unitID: "u1", quote: units[0].text)])]
        let definition = CompositionDefinition(sources: [.init(id: "entities", collection: .objects, scope: .book),
            .init(id: "selected", collection: .objects, scope: .book, relation: .selected),
            .init(id: "events", collection: .events, scope: .book), .init(id: "notes", collection: .documents, scope: .book), .init(id: "links", collection: .relations, scope: .book)],
            parts: [.init(id: "map", primitive: .map, sourceID: "events"), .init(id: "list", primitive: .objectList, sourceID: "entities"),
                    .init(id: "axis", primitive: .timeline, sourceID: "events"), .init(id: "detail", primitive: .objectDetail, sourceID: "selected"),
                    .init(id: "source", primitive: .sourceExcerpt, sourceID: "selected"), .init(id: "note", primitive: .markdown, sourceID: "notes"),
                    .init(id: "graph", primitive: .relations, sourceID: "links"), .init(id: "secondary-map", primitive: .map, sourceID: "events")],
            layout: [.init(id: "root", kind: .overlay, children: ["base", "left", "bottom", "right"]),
                     .init(id: "base", kind: .part, partID: "map"), .init(id: "left", kind: .part, partID: "list"),
                     .init(id: "bottom", kind: .part, partID: "axis"), .init(id: "right", kind: .tabs, children: ["detail-card", "source-card", "note-card", "graph-card", "map-card"]),
                     .init(id: "detail-card", kind: .part, partID: "detail"), .init(id: "source-card", kind: .part, partID: "source"),
                     .init(id: "note-card", kind: .part, partID: "note"), .init(id: "graph-card", kind: .part, partID: "graph"),
                     .init(id: "map-card", kind: .part, partID: "secondary-map")], rootID: "root")
        try CompositionRuntime.validate(definition, in: book)
        var view = ViewDefinition(id: "adaptive-fixture", title: "观测读法", kind: .knowledge); view.rendererID = "reading.composition"; view.composition = definition
        book.views = [view]
        let source = output.appendingPathComponent("panels.txt"), bytes = Data(units.map(\.text).joined(separator: "\n").utf8)
        try bytes.write(to: source); book.sourceHash = try BookImporter.sha256(bytes)
        let repository = LibraryRepository(rootURL: library); book = try await repository.create(book, sourceURL: source)
        let noteEvidence = [Evidence(unitID: "u1", quote: units[0].text)]
        book = try await repository.saveDocument(project: book, document: .init(id: "note-1-short", title: "短笔记", evidence: noteEvidence), markdown: "一句已保存的笔记。")
        book = try await repository.saveDocument(project: book, document: .init(id: "note-2-long", title: "长笔记", evidence: noteEvidence), markdown: long)
        let transport = transport
        store = AppStore(sharedAIRequests: AIRequestCoordinator(transport: { try await transport.perform($0) }))
        store.libraryRootURL = library; store.repository = repository; store.books = [book]; store.publish(book); store.bookID = book.id; store.selectedUnitID = "u2"
        store.workspaceMemory = .init(bookID: book.id, sourceHash: book.sourceHash); store.workspaceMemoryRevision += 1
        window = NSWindow(contentRect: .init(x: 80, y: 60, width: 1240, height: 820), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "ReadingBook 通用内容尺寸 · 隔离验收"; window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(PanelHarnessRoot(state: state).environmentObject(store).environmentObject(ReadingTypographySettings())))
        window.contentView = host; window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        if CommandLine.arguments.contains("--manual-only") {
            store.route = view.id; try await scene("workspace")
            try await settle { self.store.renderedCompositionState?.presentation?.parts.contains { $0.partID == "list" } == true }
            try await act("view_focus", ["objectID": "short", "partID": "list"])
            return
        }
        try await settle { self.dimension("reader") > 0 && self.dimension("reader") < 220 }
        let short = dimension("reader"); try check("readerShortContentTight", short < 220)
        let shortOrigin = state.frames["reader"]!.origin
        state.lines = 40; try await settle { self.dimension("reader") > short + 200 }
        try check("readerLongContentBounded", dimension("reader") <= 708)
        try check("readerLongKeepsReleasedHorizontalPosition", abs(state.frames["reader"]!.minX - shortOrigin.x) < 1)
        state.lines = 0; try await settle { self.dimension("reader") < 160 }
        try check("readerEmptyContentTight", dimension("reader") <= short)
        state.lines = 1; try await settle { abs(self.dimension("reader") - short) < 2 }
        try check("readerReturnsToOriginalContentHeight", abs(dimension("reader") - short) < 2)
        store.updateWorkspaceMemory({ $0.panels["sizing.fixture"] = .init(origin: .init(x: 100, y: 120), size: .init(width: 460, height: 340)) }, expectedKey: store.workspaceMemoryKey)
        store.workspaceMemoryRevision += 1; try await settle { abs(self.dimension("reader") - 340) < 1 }
        try check("readerManualSizeRestored", dimension("reader") == 340)
        state.lines = 40; try await settle(); try check("readerManualSizeWinsOnLongContent", dimension("reader") == 340)
        state.lines = 0; try await settle(); try check("readerManualSizeWinsOnEmptyContent", dimension("reader") == 340)
        try check("readerManualOriginPreserved", state.frames["reader"]!.origin == CGPoint(x: 100, y: 120))
        store.updateWorkspaceMemory({ $0.panels["sizing.fixture"]?.size = nil }, expectedKey: store.workspaceMemoryKey)
        store.workspaceMemoryRevision += 1; try await settle { self.dimension("reader") < 160 }
        try check("readerCanReturnToAutomaticSize", dimension("reader") < 160)
        state.reduceMotion = true; state.lines = 30; try await settle { self.dimension("reader") > 500 }
        try check("readerReduceMotionRetainsAdaptiveLayout", dimension("reader") > 500)
        state.lines = 1; try await settle { self.dimension("reader") < 220 }; state.reduceMotion = false
        observations["readerSamples"] = state.samples.map { ["time": $0.0, "height": $0.1] }
        let originalOwner = store.book!
        var otherOwner = originalOwner; otherOwner.id = "another-sizing-book"
        store.publish(otherOwner); store.bookID = otherOwner.id
        store.workspaceMemory = .init(bookID: otherOwner.id, sourceHash: otherOwner.sourceHash); store.workspaceMemoryRevision += 1
        try await settle { self.dimension("reader") > 0 && self.dimension("reader") < 220 }
        try check("sameHeightNewBookStillMeasuresAutomatically", dimension("reader") < 220)
        store.publish(originalOwner); store.bookID = originalOwner.id; store.selectedUnitID = "u2"
        store.workspaceMemory = .init(bookID: originalOwner.id, sourceHash: originalOwner.sourceHash); store.workspaceMemoryRevision += 1
        try await settle { self.dimension("reader") > 0 && self.dimension("reader") < 220 }
        try check("returningBookRetainsAutomaticSize", dimension("reader") < 220)
        try await scene("outline"); try await settle { self.dimension("outline") > 0 && self.dimension("outline") < 360 }
        try check("emptyBookmarkPanelTight", dimension("outline") < 360)
        observations["outlineHeight"] = dimension("outline")
        store.readingCompanionVisible = true; store.readingCompanionTab = "chat"
        try await scene("companion"); try await settle { self.dimension("companion") > 0 && self.dimension("companion") < 600 }
        let chatEmpty = dimension("companion"); try check("emptyChatKeepsUsefulComposerWithoutFullHeight", chatEmpty < 600 && chatEmpty > 240)
        store.queryComposerDraft.text = "不要丢失的草稿"
        var changed = store.book!; changed.chats = [.init(role: "user", content: "请解释这段"), .init(role: "assistant", content: long)]
        for index in changed.chats.indices {
            changed.chats[index].conversationMode = store.queryInteractionMode
            changed.chats[index].answerStyle = store.queryAnswerStyle
        }
        store.publish(changed); try await settle { self.dimension("companion") > chatEmpty }
        try check("longChatGrowsWithinViewport", dimension("companion") <= 708)
        changed.chats = []; store.publish(changed); try await settle { self.dimension("companion") < 600 }
        try check("chatDraftRetainedAfterHeightChanges", store.queryComposerDraft.text == "不要丢失的草稿")
        store.readingCompanionVisible = false
        store.queryAnswerStyle = .research
        state.graphItems = [.init(id: "short", targetID: "note-1-short", title: "短笔记", subtitle: "已保存正文", x: 0, y: 0)]
        state.graphSelected = "short"; try await scene("graph")
        try await settle { self.dimension("graph") > 0 && self.dimension("graph") < 480 }
        try await Task.sleep(for: .seconds(1))
        let shortGraph = dimension("graph"); try check("shortGraphBrowserTight", shortGraph < 480)
        state.graphItems = [.init(id: "long", targetID: "note-2-long", title: "长笔记", subtitle: "已保存正文", x: 0, y: 0)]
        state.graphSelected = "long"; try await settle { self.dimension("graph") > shortGraph + 40 }
        try check("longGraphBrowserGrows", dimension("graph") > shortGraph + 40)
        try check("graphBrowserHeightBounded", dimension("graph") <= 688)
        state.graphItems = [.init(id: "short", targetID: "note-1-short", title: "短笔记", subtitle: "已保存正文", x: 0, y: 0)]
        state.graphSelected = "short"; try await settle { abs(self.dimension("graph") - shortGraph) < 3 }
        try check("graphBrowserShrinksAgain", abs(dimension("graph") - shortGraph) < 3)
        observations["shortGraphHeight"] = shortGraph
        state.graphSelected = "u1"; try await scene("inspector"); try await settle { self.dimension("inspector") > 0 && self.dimension("inspector") < 580 }
        try await Task.sleep(for: .seconds(1))
        let shortInspector = dimension("inspector"); try check("readOnlyInspectorTight", shortInspector < 580)
        state.graphSelected = "u2"; try await settle { self.dimension("inspector") > shortInspector + 20 }
        try check("readOnlyInspectorGrowsAndStaysBounded", dimension("inspector") <= 580)
        state.graphSelected = "u1"; try await settle { abs(self.dimension("inspector") - shortInspector) < 3 }
        try check("readOnlyInspectorShrinksAgain", abs(dimension("inspector") - shortInspector) < 3)
        observations["shortInspectorHeight"] = shortInspector
        var trace = AIProgressPresentationState()
        trace.bookID = book.id; trace.libraryRoot = library; trace.status = .completed
        trace.requests = [.init(id: UUID(), number: 1, finishedAt: Date(), output: 12)]
        store.queryProgressState.value = trace
        let mainFrame = window.frame
        store.showAIRequestHistory(store.queryProgressState)
        try await settle { NSApp.windows.first { $0.title == "请求记录与详情" }?.frame.height ?? 900 < 500 }
        guard let historyWindow = NSApp.windows.first(where: { $0.title == "请求记录与详情" }) else { throw ReadingError.invalid("History window missing") }
        let shortHistory = historyWindow.frame.height
        observations["shortHistoryWindowHeight"] = shortHistory
        try check("shortRequestWindowTight", shortHistory < 500)
        trace.requests = (1...15).map { .init(id: UUID(), number: $0, finishedAt: Date(), output: 12) }
        store.queryProgressState.value = trace
        var animationSamples: [[String: Double]] = []
        let sampleStart = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - sampleStart < 0.4 {
            animationSamples.append(["time": ProcessInfo.processInfo.systemUptime, "height": historyWindow.frame.height])
            try await Task.sleep(for: .milliseconds(16))
        }
        let gaps = zip(animationSamples.dropFirst(), animationSamples).map { ($0["time"]! - $1["time"]!) * 1000 }
        observations["nativeWindowAnimationSamples"] = animationSamples
        observations["nativeWindowMaximumSchedulingGapMilliseconds"] = gaps.max() ?? 0
        try check("nativeAutoResizeKeepsMainQueueResponsive", (gaps.max() ?? 0) < 120)
        try await settle { historyWindow.frame.height > shortHistory + 80 }
        try check("requestWindowGrowsForActualHistory", historyWindow.frame.height > shortHistory + 80)
        try check("automaticRequestResizeDoesNotBecomeManual", Mirror(reflecting: store.requestHistoryWindow!).children.first { $0.label == "manualSize" }?.value as? Bool == false)
        try check("requestWindowRemainsInsideVisibleScreen", (historyWindow.screen?.visibleFrame.insetBy(dx: -1, dy: -1).contains(historyWindow.frame) ?? true))
        trace.requests = Array(trace.requests.prefix(1)); store.queryProgressState.value = trace
        try await settle { abs(historyWindow.frame.height - shortHistory) < 3 }
        try check("requestWindowShrinksAgain", abs(historyWindow.frame.height - shortHistory) < 3)
        store.requestHistoryWindow?.windowWillStartLiveResize(.init(name: NSWindow.willStartLiveResizeNotification, object: historyWindow))
        var manual = historyWindow.frame; manual.size.height = 380; historyWindow.setFrame(manual, display: true)
        trace.requests = (1...15).map { .init(id: UUID(), number: $0, finishedAt: Date(), output: 12) }
        store.queryProgressState.value = trace; try await settle()
        try check("requestWindowManualResizePolicyWins", abs(historyWindow.frame.height - 380) < 1)
        try check("requestWindowNeverResizesMainWorkspace", window.frame == mainFrame)
        observations["shortHistoryWindowHeight"] = shortHistory
        store.requestHistoryWindow?.close()
        window.makeKeyAndOrderFront(nil)
        store.route = view.id; try await scene("workspace")
        try await settle { self.store.renderedCompositionState?.presentation?.parts.contains { $0.partID == "list" } == true }
        try await act("view_focus", ["objectID": "short", "partID": "list"])
        try await act("panel_present", ["panelID": "detail", "state": "open"])
        try await settle { self.panelHeight("detail") > 0 && self.panelHeight("detail") < 460 }
        let shortDetail = panelHeight("detail"), listHeight = panelHeight("list")
        try check("compositionDetailUsesShortContent", shortDetail < 460)
        try check("compositionListUsesOwnContent", listHeight > 100 && listHeight < 500)
        try await act("view_focus", ["objectID": "long", "partID": "list"])
        try await settle { self.panelHeight("detail") > shortDetail + 80 }
        try check("compositionLongDetailGrows", panelHeight("detail") > shortDetail + 80)
        try check("compositionLongDetailBounded", panelHeight("detail") <= 640)
        try check("growingDetailKeepsListSize", abs(panelHeight("list") - listHeight) < 2)
        try await act("view_focus", ["objectID": "short", "partID": "list"])
        try await settle { abs(self.panelHeight("detail") - shortDetail) < 3 }
        try check("compositionDetailShrinksAgain", abs(panelHeight("detail") - shortDetail) < 3)
        try await act("panel_present", ["panelID": "source", "state": "open"])
        try await settle { self.panelHeight("source") > 0 && self.panelHeight("source") < 400 }
        let shortSource = panelHeight("source"); try check("sourcePanelTight", shortSource < 400)
        try await act("view_focus", ["objectID": "long", "partID": "list"])
        try await settle { self.panelHeight("source") > shortSource + 80 }
        try check("sourcePanelGrowsWithActualQuote", panelHeight("source") > shortSource + 80)
        try await act("panel_present", ["panelID": "graph", "state": "open"])
        try await settle { self.panelHeight("graph") > 340 }
        try check("composedGraphKeepsUsableCanvas", panelHeight("graph") > 340)
        try await act("panel_present", ["panelID": "secondary-map", "state": "open"])
        try await settle { self.panelHeight("secondary-map") > 280 }
        try check("composedSecondaryMapKeepsUsableCanvas", panelHeight("secondary-map") > 280)
        try check("primaryMapStillUsesWholeWorkspace", store.renderedCompositionState?.presentation?.parts.first { $0.partID == "map" }?.panelHeightFraction == 1)
        try await act("panel_present", ["panelID": "note", "state": "open"])
        try await settle { self.panelHeight("note") > 0 && self.panelHeight("note") < 450 }
        try await Task.sleep(for: .seconds(1))
        let shortNote = panelHeight("note"); try check("markdownNotePanelTight", shortNote < 450)
        observations["compositionHeights"] = ["shortDetail": shortDetail, "shortSource": shortSource, "shortNote": shortNote, "list": listHeight]
        try check("noSourceOrDocumentWasRewritten", store.book!.units == book.units && store.book!.documents == book.documents)
        try check("noDuplicateWorkbenchCreated", store.book!.views == book.views)
        requests = await transport.count(); try check("noModelRequested", requests == 0)
        if CommandLine.arguments.contains("--inspect") {
            try await act("view_focus", ["objectID": "short", "partID": "list"])
            try await act("panel_present", ["panelID": "detail", "state": "open"])
        }
    }
}
@main struct Main { static func main() { let app = NSApplication.shared; let host = Host(); app.delegate = host; app.setActivationPolicy(.regular); app.run(); withExtendedLifetime(host) {} } }
