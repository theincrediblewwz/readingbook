import SwiftUI
import Combine
import Foundation
import AppKit
import ReadingCore

struct GraphItem: Identifiable, Equatable {
    var id: String
    var targetID: String
    var title: String
    var subtitle: String
    var x: Double
    var y: Double
    var documentIDs: [String] = []
}
struct GraphLine: Identifiable, Equatable { var id: String; var from: String; var to: String; var label: String }

struct GraphRelationFocus: Equatable {
    let id: UUID
    let partID: String
    let edgeID: String
}

/// Camera movement reuses data indices and edge lanes. These caches are only
/// presentation data and never publish a model change during a render.
private final class GraphRenderCache {
    private struct Lane { var offset: CGFloat = 0; var port: CGFloat = 0 }
    private var items: [GraphItem] = []
    private var lines: [GraphLine] = []
    private var readingLayout = false
    var byID: [String: GraphItem] = [:]
    var identities = GraphIdentityIndex(nodes: [])
    private var lanes: [String: Lane] = [:]
    var incident: [String: [GraphLine]] = [:]
    var renderedEdges: [RenderedGraphLine] = []
    var motionPhase: Double?
    var motionEdges: [RenderedGraphLine] = []
    var previewOwner: GraphDocumentPreviewOwner?
    var previewDocuments: [String: DocumentRecord] = [:]
    func updatePreviewOwner(book: BookProject?, revision: Int, repository: UUID, scope: UUID?) {
        let next = book.map { GraphDocumentPreviewOwner(repository: repository, bookID: $0.id, sourceHash: $0.sourceHash, revision: revision, scope: scope) }
        guard next != previewOwner else { return }
        previewOwner = next
        previewDocuments = Dictionary((book?.activeDocuments ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    private var memorySave: Task<Void, Never>?
    func cancelMemorySave() { memorySave?.cancel(); memorySave = nil }
    func queueCameraMemory(store: AppStore, scope: String, id: String, camera: GraphCamera) {
        cancelMemorySave()
        let value = WorkspaceGraphCamera(center: WorkspacePoint(x: camera.center.x, y: camera.center.y), scale: camera.scale)
        memorySave = Task { @MainActor [weak store] in
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            store?.updateWorkspaceMemory({ $0.graphs[id] = value }, expectedKey: scope)
        }
    }
    deinit { memorySave?.cancel() }
    func update(items: [GraphItem], lines: [GraphLine], nodeSize: CGSize, readingLayout: Bool) {
        let itemsChanged = self.items != items, linesChanged = self.lines != lines
        let geometryChanged = itemsChanged || linesChanged || self.readingLayout != readingLayout
        self.readingLayout = readingLayout
        if itemsChanged {
            self.items = items
            byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            identities = GraphIdentityIndex(nodes: items.map { (nodeID: $0.id, targetID: $0.targetID) })
        }
        if linesChanged {
            self.lines = lines; lanes = [:]; incident = [:]
            for line in lines { incident[line.from, default: []].append(line); if line.to != line.from { incident[line.to, default: []].append(line) } }
            for group in Dictionary(grouping: lines, by: { [$0.from, $0.to].sorted().joined(separator: "|") }).values {
                for (offset, line) in group.sorted(by: { $0.id < $1.id }).enumerated() {
                    let half = CGFloat(group.count - 1) / 2
                    let lane = (CGFloat(offset) - half) * (line.from < line.to ? 1 : -1)
                    lanes[line.id] = Lane(offset: lane * 32, port: lane / max(1, half))
                }
            }
        }
        if geometryChanged {
            motionPhase = nil; motionEdges = []
            renderedEdges = lines.compactMap { line in
                guard let from = byID[line.from], let to = byID[line.to] else { return nil }
                let aRect = CGRect(x: from.x, y: from.y, width: nodeSize.width, height: nodeSize.height)
                let bRect = CGRect(x: to.x, y: to.y, width: nodeSize.width, height: nodeSize.height)
                return RenderedGraphLine(line: line, curve: curve(for: line, from: aRect, to: bRect))
            }
        }
    }
    func curve(for line: GraphLine, from: CGRect, to: CGRect) -> GraphCurve {
        let dx = to.midX - from.midX, dy = to.midY - from.midY
        let lane = lanes[line.id] ?? Lane()
        let horizontal = readingLayout && abs(dx) > (from.width + to.width) / 2 + 60
        var a = graphAnchor(from, towards: CGPoint(x: to.midX, y: to.midY), horizontal: horizontal)
        var b = graphAnchor(to, towards: CGPoint(x: from.midX, y: from.midY), horizontal: horizontal)
        if readingLayout {
            if line.from == line.to {
                a = GraphAnchor(point: CGPoint(x: from.maxX, y: from.midY - 18), normal: CGVector(dx: 1, dy: 0))
                b = GraphAnchor(point: CGPoint(x: to.maxX, y: to.midY + 18), normal: CGVector(dx: 1, dy: 0))
            } else if abs(dx) < 10, abs(dy) > from.height + 65 {
                // A long same-column connection goes around the cards in between.
                a = graphAnchor(from, towards: CGPoint(x: from.maxX + 1, y: from.midY), horizontal: true)
                b = graphAnchor(to, towards: CGPoint(x: to.maxX + 1, y: to.midY), horizontal: true)
            }
            a.separatePort(lane.port, dx: dx, dy: dy, in: from)
            b.separatePort(lane.port, dx: dx, dy: dy, in: to)
        }
        return GraphCurve(start: a.point, end: b.point, startNormal: a.normal, endNormal: b.normal,
                          lane: readingLayout ? lane.port * 12 : lane.offset, arrowLength: readingLayout ? 12 : 8)
    }
}

/// Canvas identity is the node ID; opening content uses the separate target ID.
/// Body dragging moves a card. Its edge ports own a separate connection gesture.
struct GraphSurface: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage("frost-navigation-dock-v1") private var navigationDock = NavigationOrbDock.topLeading.rawValue
    var items: [GraphItem]
    var lines: [GraphLine]
    var selectedID: String?
    var select: (String) -> Void
    var open: ((String) -> Void)? = nil
    var move: ((String, Double, Double) async -> Bool)? = nil
    var remove: ((String) -> Void)? = nil
    var connect: ((String, String) async -> Bool)? = nil
    var renameLine: ((String, String) async -> Bool)? = nil
    var removeLine: ((String) async -> Bool)? = nil
    var deselect: (() -> Void)? = nil
    var inspect: ((String) -> Void)? = nil
    var createDocument: (() -> Void)? = nil
    var title: String? = nil
    var isEnabled = true
    var errorText: (() -> String?)? = nil
    /// Focus requests use the physical node ID, which may differ from its document.
    var focusNodeID: String? = nil
    var focusRequestToken: UUID? = nil
    var selectedNodeIDChanged: ((String?) -> Void)? = nil
    var interactionExclusion: CGRect? = nil
    var obscuredLeadingWidth: CGFloat = 0
    var obscuredTrailingWidth: CGFloat = 0
    var scopeTitle: String? = nil
    var toggleScope: (() -> Void)? = nil
    var ambientMotion = false
    /// The first related group in an automatically arranged reading graph.
    var readingGraphFocus: [String]? = nil
    var selectedLineID: String? = nil
    var inspectLine: ((String?) -> Void)? = nil
    var relationFocus: GraphRelationFocus? = nil
    var didFocusRelation: ((GraphRelationFocus) -> Void)? = nil
    var openPhysicalNode: ((String) -> Void)? = nil
    @Environment(\.readingReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var canvasHovered = false
    @Environment(\.workspaceCanvasBlocked) private var workspaceCanvasBlocked
    @Environment(\.workspacePageScroll) private var workspacePageScroll
    @Environment(\.workspaceCanvasExclusionRects) private var workspaceCanvasExclusionRects
    @Environment(\.graphBrowserSettledFrame) private var browserSettledFrame
    @Environment(\.graphBrowserControls) private var browserControls

    private struct NodeDrag {
        var id: String
        var origin: CGPoint
        var position: CGPoint
        var scale: CGFloat
    }
    @State private var nodeDragState: NodeDrag?
    @State private var camera = GraphCamera()
    @State private var viewportSize = CGSize.zero
    @State private var controlsRect = CGRect.zero
    @State private var controlsDock: FloatingPanelDock = .bottomCenter
    @State private var chromeSizes: [String: CGSize] = [:]
    @State private var cameraInitialized = false
    @State private var memoryScope: String?
    @State private var rendererIdentity = ""
    @State private var renderCache = GraphRenderCache()
    @State private var panOrigin: GraphCamera?
    @State private var connectionDragScale: CGFloat?
    @State private var gestureEpoch = 0
    @State private var selectedNodeID: String?
    @State private var connectionFromID: String?
    @State private var connectionSide: PortSide = .trailing
    @State private var connectionPoint: CGPoint?
    @State private var connectionTargetID: String?
    @State private var draggingConnection = false
    @State private var savingConnection = false
    @State private var savingPosition = false
    @State private var editingLineID: String?
    @State private var nodeActions = PassthroughSubject<NodeIntent, Never>()
    private enum NodeIntent {
        case activate(String, Bool), drag(String, CGSize, Bool), cancelNode
        case port(String, PortSide), portDrag(String, PortSide, CGSize, Bool), cancelConnection
        case inspect(String), remove(String), startConnection(String), connect(String)
    }
    @State private var lineDraft = ""
    @State private var lineActions = PassthroughSubject<LineIntent, Never>()
    private enum LineIntent { case rename(GraphLine), remove(String) }
    @State private var savingLine = false
    @State private var message = ""
    @State private var canvasInputID = UUID()
    @State private var documentPreviews = GraphDocumentPreviewSnapshot()
    @FocusState private var focus: FocusTarget?
    private enum FocusTarget: Hashable { case node(String), port(String, PortSide), line(String) }
    private enum PortSide: Hashable { case leading, trailing }
    private enum ControlsMode: String, CaseIterable { case full, compact, menu }
    private struct ChromeLayout {
        var mode = ControlsMode.full
        var controls: CGRect?
        var status: CGRect?
        var mergesStatus = false
    }
    static let nodeSize = CGSize(width: 232, height: 100)
    private var nodeSize: CGSize { Self.nodeSize }
    private var cameraMemoryID: String {
        let id = title ?? store.route
        // Previous reading-graph coordinates were on a spiral.
        return readingGraphFocus == nil ? id : id + ".related-layout"
    }
    private var acceptsCanvasInput: Bool { isEnabled && !workspaceCanvasBlocked }
    private var edgeCaptionWidth: CGFloat { inspectLine == nil ? 180 : 116 }
    private var canNavigate: Bool {
        acceptsCanvasInput && nodeDragState == nil && !draggingConnection && !savingPosition && !savingConnection && !savingLine && editingLineID == nil
    }
    private func point(_ item: GraphItem, phase: Double? = nil) -> CGPoint {
        let location = nodeDragState?.id == item.id ? nodeDragState!.position : CGPoint(x: item.x, y: item.y)
        let drift: CGPoint
        if let phase {
            let seed = Double(item.id.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 997 }) / 73
            drift = CGPoint(x: sin(phase + seed) * 4, y: cos(phase * 0.73 + seed * 1.7) * 3)
        } else { drift = .zero }
        return CGPoint(x: location.x + nodeSize.width / 2 + drift.x, y: location.y + nodeSize.height / 2 + drift.y)
    }
    private func rect(_ item: GraphItem, phase: Double? = nil) -> CGRect {
        let center = point(item, phase: phase)
        return CGRect(x: center.x - nodeSize.width / 2, y: center.y - nodeSize.height / 2, width: nodeSize.width, height: nodeSize.height)
    }
    private var selectedPhysicalID: String? {
        renderCache.identities.selectedNode(targetID: selectedID, preferredNodeID: selectedNodeID)
    }
    private func renderedLines(phase: Double? = nil) -> [RenderedGraphLine] {
        // Static curves and their paths survive camera movement. Only the
        // incident edges of a held node need new geometry during its drag.
        if nodeDragState == nil {
            if phase == nil { return renderCache.renderedEdges }
            if renderCache.motionPhase == phase { return renderCache.motionEdges }
        }
        let incidentIDs = nodeDragState.map { Set((renderCache.incident[$0.id] ?? []).map(\.id)) }
        let rendered = renderCache.renderedEdges.compactMap { cached -> RenderedGraphLine? in
            let line = cached.line
            if phase == nil, incidentIDs?.contains(line.id) != true { return cached }
            guard let from = renderCache.byID[line.from], let to = renderCache.byID[line.to] else { return nil }
            return RenderedGraphLine(line: line, curve: renderCache.curve(for: line, from: rect(from, phase: phase), to: rect(to, phase: phase)))
        }
        if nodeDragState == nil, let phase { renderCache.motionPhase = phase; renderCache.motionEdges = rendered }
        return rendered
    }
    var body: some View {
        let _ = renderCache.update(items: items, lines: lines, nodeSize: nodeSize, readingLayout: readingGraphFocus != nil)
        let _ = renderCache.updatePreviewOwner(book: store.componentDataBook, revision: store.currentBookRevision,
                                               repository: store.repository.publicationOwner, scope: store.componentDataScopeID)
        GeometryReader { geometry in
            let globalFrame = geometry.frame(in: .global)
            let workspaceExclusions = workspaceCanvasExclusionRects.filter { !$0.isNull && !$0.isInfinite && !$0.isEmpty }
                .map { $0.offsetBy(dx: -globalFrame.minX, dy: -globalFrame.minY) }
                // The published browser frame is deliberately settled. Only its
                // live frame excludes input while dragging, never a stale hole.
                .filter { frame in browserSettledFrame.map { frame != $0 } ?? true }
            let chrome = chromeLayout(in: geometry.size)
            let localChrome = [chrome.controls, chrome.status].compactMap { $0 }
            let visibleNodes = visibleItems(in: geometry.size)
            let previewRequest = documentPreviewRequest(for: visibleNodes)
            let visibility = visibilitySnapshot(in: geometry.size, candidates: visibleNodes, exclusions: workspaceExclusions + [interactionExclusion].compactMap { $0 } + localChrome)
            ZStack(alignment: .topLeading) {
                Palette.canvas
                grid(in: geometry.size)
                GraphViewportInput(enabled: canNavigate, canvasID: canvasInputID,
                                   exclusions: workspaceExclusions + [interactionExclusion].compactMap { $0 } + localChrome,
                                   prefersPageScroll: workspacePageScroll,
                                   scroll: { panViewport(by: $0) }, zoom: { zoomViewport(by: $0, at: $1) })
                GraphAmbientLayer(active: ambientMotion && !reduceMotion && scenePhase == .active && canNavigate
                                  && !canvasHovered && selectedID == nil && selectedLineID == nil && focus == nil && items.count <= 80) { phase in
                let motion = ambientMotion && !reduceMotion && items.count <= 80 ? phase : nil
                let viewport = worldViewport(in: geometry.size).insetBy(dx: -12 / camera.scale, dy: -12 / camera.scale)
                let edges = renderedLines(phase: motion)
                let rendered = edges.filter { $0.curve.bounds.intersects(viewport) }
                let labels = visibleLabels(edges, nodes: visibleNodes, in: geometry.size, phase: motion)

                ZStack(alignment: .topLeading) {
                canvasPointer(in: geometry.size, exclusions: workspaceExclusions + localChrome, edges: rendered)
                Canvas { context, _ in
                    context.translateBy(x: geometry.size.width / 2 - camera.center.x * camera.scale,
                                        y: geometry.size.height / 2 - camera.center.y * camera.scale)
                    context.scaleBy(x: camera.scale, y: camera.scale)
                    for edge in rendered {
                        let selected = edge.id == selectedLineID
                        let reading = readingGraphFocus != nil
                        context.stroke(edge.curve.path, with: .color(Palette.accent.opacity(selected ? 1 : reading ? 0.72 : 0.55)),
                                       lineWidth: selected ? max(2.2, 2.8 / camera.scale) : reading ? 1.85 : 1.5)
                        context.fill(edge.curve.arrow, with: .color(Palette.accent.opacity(selected ? 1 : reading ? 0.86 : 0.65)))
                    }
                    if let curve = previewCurve {
                        context.stroke(curve.path, with: .color(Palette.copper), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                        context.fill(curve.arrow, with: .color(Palette.copper))
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
                ForEach(labels) { label in
                    edgeLabel(label.edge).scaleEffect(camera.scale)
                        .position(label.center)
                }
                ForEach(visibleNodes) { item in
                    ReusedNode(key: nodeReuseKey(item)) { nodeShell(item) }.equatable().scaleEffect(camera.scale)
                        .position(camera.screen(point(item, phase: motion), in: geometry.size)).zIndex(item.id == selectedPhysicalID ? 2 : 1)
                }
                }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading).clipped()
            .transaction { $0.animation = nil }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    chromeMeasurements(in: geometry.size)
                    if let frame = chrome.status {
                        statusOverlay.lineLimit(2).multilineTextAlignment(.leading)
                            .frame(width: frame.width, height: frame.height, alignment: .leading)
                            .readingGlass(radius: 16)
                            .position(x: frame.midX, y: frame.midY).allowsHitTesting(false)
                    }
                    if let frame = chrome.controls {
                        cameraControls(mode: chrome.mode, mergingStatus: chrome.mergesStatus)
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                    }
                }.frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
            .preference(key: WorkspaceChromeBoundsPreference.self, value: chromeBounds(chrome, globalFrame: globalFrame))
            .onPreferenceChange(GraphChromeSizesKey.self) { if chromeSizes != $0 { chromeSizes = $0 } }
            .onChange(of: chrome.controls, initial: true) { _, frame in controlsRect = frame ?? .zero }
            .task(id: visibility) {
                guard !Task.isCancelled, visibility.contextID == store.readingVisibilityContextID else { return }
                if store.renderedWorkspaceVisibility != visibility { store.renderedWorkspaceVisibility = visibility }
            }
            .task(id: previewRequest) {
                guard let request = previewRequest else { documentPreviews = GraphDocumentPreviewSnapshot(); return }
                let repository = store.repository
                do {
                    let texts = try await repository.readFoldedDocumentPreviews(bookID: request.owner.bookID,
                        sourceHash: request.owner.sourceHash, documents: request.documents)
                    guard !Task.isCancelled, renderCache.previewOwner == request.owner,
                          store.repository.publicationOwner == request.owner.repository else { return }
                    documentPreviews = GraphDocumentPreviewSnapshot(owner: request.owner, texts: texts)
                } catch {
                    guard !Task.isCancelled, renderCache.previewOwner == request.owner else { return }
                    documentPreviews = GraphDocumentPreviewSnapshot(owner: request.owner)
                }
            }
            .onContinuousHover { phase in
                if case .active = phase { canvasHovered = true } else { canvasHovered = false }
                guard acceptsCanvasInput, connectionFromID != nil, !draggingConnection, !savingConnection else { return }
                switch phase {
                case .active(let location):
                    if interactionExclusion?.contains(location) == true || controlsRect.contains(location) || workspaceExclusions.contains(where: { $0.contains(location) }) { connectionPoint = nil; connectionTargetID = nil }
                    else { updateConnection(at: camera.world(location, in: geometry.size)) }
                case .ended: connectionPoint = nil; connectionTargetID = nil
                }
            }
            .onAppear {
                rendererIdentity = store.route
                viewportSize = geometry.size
                if !cameraInitialized {
                    restoreCameraMemory()
                    // Widely separated saved nodes remain untouched. Show a
                    // readable starting area; “show all” remains explicit.
                    if readingGraphFocus == nil, store.workspaceMemory.graphs[cameraMemoryID] == nil, camera.scale < 0.72,
                       let first = items.first(where: { $0.targetID == selectedID }) ?? items.first {
                        camera.scale = 0.9
                        camera.focus(point(first), in: viewportSize, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
                    }
                    cameraInitialized = true; focusRequestedNode()
                }
            }
            .onChange(of: geometry.size) { _, size in
                cancelTransientInteractions(); viewportSize = size
                // Center remains a world point when the window resizes. Never
                // refit automatically and move a user's carefully arranged view.
            }
            .task(id: relationFocus?.id) {
                guard let relationFocus else { return }
                await Task.yield()
                guard !Task.isCancelled, store.workspaceAICommand?.id == relationFocus.id, selectedLineID == relationFocus.edgeID,
                      let line = renderedLines().first(where: { $0.id == relationFocus.edgeID }),
                      let first = renderCache.byID[line.line.from], let last = renderCache.byID[line.line.to] else { return }
                let bounds = rect(first).union(rect(last)).union(line.curve.bounds)
                let frame = readingFrameRegion(in: geometry.size)
                guard geometry.size.width > 0, geometry.size.height > 0 else { return }
                let topLeft = camera.world(frame.origin, in: geometry.size)
                let bottomRight = camera.world(CGPoint(x: frame.maxX, y: frame.maxY), in: geometry.size)
                let visible = CGRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
                if !visible.contains(bounds) { camera.fit(bounds, in: geometry.size, within: frame) }
                didFocusRelation?(relationFocus)
            }
        }
        .onExitCommand {
            guard !savingLine, !savingConnection else { return }
            if editingLineID != nil { editingLineID = nil; focus = nil; message = "" }
            else { cancelTransientInteractions() }
        }
        .onChange(of: isEnabled) { _, enabled in if !enabled { cancelTransientInteractions() } }
        .onChange(of: camera) { _, _ in
            guard cameraInitialized, let memoryScope else { return }
            // Keep high-frequency camera changes local to this surface; the
            // whole AppStore need not republish on every wheel/pinch frame.
            renderCache.queueCameraMemory(store: store, scope: memoryScope, id: cameraMemoryID, camera: camera)
        }
        .onChange(of: store.workspaceMemoryRevision) { _, _ in cancelTransientInteractions(); restoreCameraMemory() }
        .onChange(of: workspaceCanvasBlocked) { _, blocked in if blocked { cancelTransientInteractions() } }
        .onChange(of: obscuredLeadingWidth) { old, _ in reframeCamera(previousLeadingWidth: old, previousTrailingWidth: obscuredTrailingWidth) }
        .onChange(of: obscuredTrailingWidth) { old, _ in reframeCamera(previousLeadingWidth: obscuredLeadingWidth, previousTrailingWidth: old) }
        .onChange(of: focusNodeID) { _, _ in focusRequestedNode() }
        .onChange(of: focusRequestToken) { _, _ in focusRequestedNode() }
        .onChange(of: store.workspaceAICommand) { _, command in
            guard let command, command.name == "graph_focus", let data = try? JSONSerialization.jsonObject(with: command.arguments) as? [String: Any] else { return }
            guard !workspaceCanvasBlocked, nodeDragState == nil, panOrigin == nil, !savingPosition, !savingConnection, !savingLine else {
                store.acknowledgeViewCommand(command, status: "busy", message: "画布正在操作，未改变相机。"); return
            }
            let ids = (data["nodeIDs"] as? [String]) ?? (data["nodeID"] as? String).map { [$0] } ?? []
            let targets = items.filter { ids.contains($0.id) }
            guard !targets.isEmpty, Set(targets.map(\.id)) == Set(ids) else { store.acknowledgeViewCommand(command, status: "unsupported", message: "物理节点不存在于当前画布。"); return }
            let bounds = targets.map { rect($0) }.reduce(CGRect.null) { $0.union($1) }
            camera.fit(bounds, in: viewportSize, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
            if let first = targets.first { setPhysicalSelection(first.id); select(first.targetID) }
            store.acknowledgeViewCommand(command, message: "已聚焦真实节点；保存坐标未改变。")
        }
        .onChange(of: items.map(\.id)) { _, ids in
            if let id = connectionFromID, !ids.contains(id) { cancelConnection() }
            if let id = selectedNodeID, !ids.contains(id) { setPhysicalSelection(nil) }
            if let drag = nodeDragState, !ids.contains(drag.id) { nodeDragState = nil; gestureEpoch += 1 }
        }
        .onChange(of: lines.map(\.id)) { _, ids in if let id = editingLineID, !ids.contains(id) { editingLineID = nil } }
        .onReceive(nodeActions) { action in
            switch action {
            case .activate(let id, let opening): if let item = renderCache.byID[id] { activate(item, opening: opening) }
            case .drag(let id, let delta, let ended): if let item = renderCache.byID[id] { updateNodeDrag(item, delta: delta, ended: ended) }
            case .cancelNode: if !savingPosition { nodeDragState = nil }
            case .port(let id, let side): if let item = renderCache.byID[id] { portActivated(item, side: side) }
            case .portDrag(let id, let side, let delta, let ended): if let item = renderCache.byID[id] { updatePortDrag(item, side: side, delta: delta, ended: ended) }
            case .cancelConnection: cancelConnection()
            case .inspect(let id): inspect?(id)
            case .remove(let id): remove?(id)
            case .startConnection(let id): if let item = renderCache.byID[id] { beginConnection(item, side: .trailing) }
            case .connect(let id): if let source = connectionFromID { commitConnection(from: source, to: id) }
            }
        }
        .onReceive(lineActions) { action in
            switch action {
            case .rename(let line): beginRename(line)
            case .remove(let id): deleteLine(id)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ReadingBookCaptureWorkspaceMemory"))) { _ in saveCameraMemory() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in cancelTransientInteractions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in cancelTransientInteractions() }
        .onDisappear {
            saveCameraMemory(); cancelTransientInteractions(); editingLineID = nil
            if !rendererIdentity.isEmpty, store.renderedWorkspaceVisibility?.rendererID == rendererIdentity { store.renderedWorkspaceVisibility = nil; store.renderedSelectedNodeIDs = [] }
        }
    }
    private func canvasPointer(in size: CGSize, exclusions: [CGRect], edges: [RenderedGraphLine]) -> some View {
        GraphPointerBridge(enabled: canNavigate, movable: true, resetID: gestureEpoch, exclusion: interactionExclusion,
            additionalExclusions: exclusions, canvasID: canvasInputID,
            clickAt: inspectLine.map { inspect in { location in
                guard CGRect(origin: .zero, size: size).contains(location),
                      interactionExclusion?.contains(location) != true, !exclusions.contains(where: { $0.contains(location) }),
                      let edge = edge(at: location, in: size, among: edges) else { return false }
                inspect(edge.id)
                return true
            } }, click: { _ in backgroundTapped() }, drag: { updatePan(delta: $0, ended: $1) }, cancel: { cancelPan() })
            .contextMenu { if let createDocument { Button("新建笔记") { createDocument() } } }
    }
    private func edge(at location: CGPoint, in size: CGSize, among edges: [RenderedGraphLine]) -> RenderedGraphLine? {
        let point = camera.world(location, in: size), radius = 8 / camera.scale
        var nearest: RenderedGraphLine?
        var distance = radius * radius
        for edge in edges where edge.curve.bounds.insetBy(dx: -radius, dy: -radius).contains(point) {
            let squared = edge.curve.distanceSquared(to: point)
            if squared < distance { nearest = edge; distance = squared }
        }
        return nearest
    }
    private func restoreCameraMemory() {
        renderCache.cancelMemorySave()
        memoryScope = store.workspaceMemoryKey
        let savedDock = store.workspaceMemory.panels["dock.graph.tools." + (title ?? store.route)]?.dock.flatMap(FloatingPanelDock.init(rawValue:))
        controlsDock = [.bottomLeading, .bottomCenter, .bottomTrailing].contains(savedDock ?? .bottomCenter) ? (savedDock ?? .bottomCenter) : .bottomCenter
        if let saved = store.workspaceMemory.graphs[cameraMemoryID], saved.isValid {
            camera = GraphCamera(center: CGPoint(x: saved.center.x, y: saved.center.y), scale: saved.scale)
        } else if let group = readingGraphFocus {
            frameReadingGraph(group)
        } else {
            let bounds = items.map { rect($0) }.reduce(CGRect.null) { $0.union($1) }
            camera.fit(bounds.isNull ? CGRect(origin: .zero, size: nodeSize) : bounds, in: viewportSize, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
        }
    }
    private func readingFrame(for nodes: [GraphItem]) -> GraphCamera {
        let bounds = nodes.reduce(CGRect.null) { $0.union(rect($1)) }
        var frame = GraphCamera()
        frame.fit(bounds, in: viewportSize, within: readingFrameRegion(in: viewportSize))
        return frame
    }
    private func readingFrameRegion(in size: CGSize) -> CGRect {
        let usable = GraphCamera.usableRect(in: size, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
        return CGRect(x: usable.minX + 16, y: 12, width: max(1, usable.width - 32), height: max(1, usable.height - 84))
    }
    private func frameReadingGraph(_ group: [String]) {
        let readableScale: CGFloat = 0.64
        camera = readingFrame(for: items)
        guard camera.scale < readableScale,
              let primary = items.first(where: { $0.targetID == selectedID })
                ?? group.first.flatMap({ renderCache.byID[$0] }) else { return }
        let adjacent = (renderCache.incident[primary.id] ?? []).compactMap { edge in
            let id = edge.from == primary.id ? edge.to : edge.from
            return id == primary.id ? nil : renderCache.byID[id]
        }
        let cluster = selectedID == nil ? group.compactMap { renderCache.byID[$0] } : [primary] + adjacent
        let overview = readingFrame(for: cluster)
        if overview.scale >= readableScale || cluster.count <= 2 {
            camera = overview
        } else {
            let neighbor = adjacent.min {
                hypot($0.x - primary.x, $0.y - primary.y) < hypot($1.x - primary.x, $1.y - primary.y)
            }
            camera = readingFrame(for: [primary] + (neighbor.map { [$0] } ?? []))
        }
    }
    private func saveCameraMemory() {
        renderCache.cancelMemorySave()
        guard cameraInitialized, let memoryScope else { return }
        let saved = WorkspaceGraphCamera(center: WorkspacePoint(x: camera.center.x, y: camera.center.y), scale: camera.scale)
        store.updateWorkspaceMemory({ $0.graphs[cameraMemoryID] = saved }, expectedKey: memoryScope)
    }
    private func visibleItems(in size: CGSize) -> [GraphItem] {
        let viewport = CGRect(origin: .zero, size: size).insetBy(dx: -max(240, nodeSize.width / 2 * camera.scale + 24), dy: -max(100, nodeSize.height / 2 * camera.scale + 24))
        return items.filter { item in
            if nodeDragState?.id == item.id { return true } // Keep the native drag receiver alive offscreen.
            let position = camera.screen(point(item), in: size)
            return viewport.contains(position)
        }
    }
    private func documentPreviewRequest(for visible: [GraphItem]) -> GraphDocumentPreviewRequest? {
        // Far zoom is spatial overview: tiny unreadable cards must not trigger
        // hundreds of file reads. No request key contains camera coordinates.
        guard camera.scale >= 0.45, let owner = renderCache.previewOwner else { return nil }
        let ids = Set(visible.flatMap(\.documentIDs)).sorted().prefix(256)
        let documents = ids.compactMap { renderCache.previewDocuments[$0] }
        return documents.isEmpty ? nil : GraphDocumentPreviewRequest(owner: owner, documents: documents)
    }
    private func visibilitySnapshot(in size: CGSize, candidates: [GraphItem], exclusions: [CGRect]) -> ReadingVisibleObjectsSnapshot {
        let viewport = CGRect(origin: .zero, size: size)
        var partial = false
        let visible = candidates.filter { item in
            let itemRect = rect(item)
            let origin = camera.screen(itemRect.origin, in: size)
            let bounds = CGRect(origin: origin, size: CGSize(width: nodeSize.width * camera.scale, height: nodeSize.height * camera.scale))
            let clipped = bounds.intersection(viewport)
            guard !clipped.isNull, !clipped.isEmpty, !exclusions.contains(where: { $0.contains(clipped) }) else { return false }
            if !viewport.contains(bounds) || exclusions.contains(where: { $0.intersects(clipped) }) { partial = true }
            return true
        }
        let world = worldViewport(in: size).insetBy(dx: -12 / camera.scale, dy: -12 / camera.scale)
        let connections = renderedLines().lazy.filter { $0.curve.bounds.intersects(world) }.prefix(128).compactMap { edge -> ReadingVisibleConnection? in
            guard let from = renderCache.byID[edge.line.from], let to = renderCache.byID[edge.line.to] else { return nil }
            return .init(fromID: from.targetID, toID: to.targetID, label: edge.line.label)
        }
        return ReadingVisibleObjectsSnapshot(rendererID: rendererIdentity.isEmpty ? store.route : rendererIdentity, objectIDs: Array(Set(visible.map(\.targetID))).sorted(),
            partial: partial || ambientMotion || connections.count == 128, description: "当前图形画布的可见节点，排除浮窗完全遮挡；这不是整个工作台的全部资料，可见不代表正文已读。", nodeIDs: visible.map(\.id), contextID: store.readingVisibilityContextID, connections: Array(connections))
    }
    private func worldViewport(in size: CGSize) -> CGRect {
        let origin = camera.world(.zero, in: size)
        return CGRect(origin: origin, size: CGSize(width: size.width / camera.scale, height: size.height / camera.scale))
    }
    private func labelVisible(_ edge: RenderedGraphLine, in size: CGSize) -> Bool {
        if editingLineID == edge.id { return true }
        let viewport = CGRect(origin: .zero, size: size).insetBy(dx: -max(180, 90 * camera.scale), dy: -max(60, 25 * camera.scale))
        return viewport.contains(camera.screen(edge.curve.middle, in: size))
    }
    private struct EdgeLabelPosition: Identifiable {
        let edge: RenderedGraphLine
        let center: CGPoint
        var id: String { edge.id }
    }

    private func visibleLabels(_ edges: [RenderedGraphLine], nodes: [GraphItem], in size: CGSize, phase: Double?) -> [EdgeLabelPosition] {
        func center(_ edge: RenderedGraphLine, at t: CGFloat = 0.5) -> CGPoint {
            let point = edge.curve.point(at: t)
            return camera.screen(CGPoint(x: point.x, y: point.y - 11), in: size)
        }
        guard readingGraphFocus != nil else {
            return edges.filter { labelVisible($0, in: size) }.map { .init(edge: $0, center: center($0)) }
        }
        let focused = selectedPhysicalID
        guard camera.scale >= 0.32 || focused != nil || editingLineID != nil || selectedLineID != nil else { return [] }
        let candidates = edges.filter { edge in
            editingLineID == edge.id || selectedLineID == edge.id ||
                labelVisible(edge, in: size) && (camera.scale >= 0.32 || focused != nil) &&
                (focused == nil || edge.line.from == focused || edge.line.to == focused)
        }.sorted { lhs, rhs in
            let active = editingLineID ?? selectedLineID
            if (lhs.id == active) != (rhs.id == active) { return lhs.id == active }
            return lhs.id < rhs.id
        }
        let nodeRects = nodes.map { item -> CGRect in
            let centre = camera.screen(point(item, phase: phase), in: size)
            return CGRect(x: centre.x - nodeSize.width * camera.scale / 2, y: centre.y - nodeSize.height * camera.scale / 2,
                          width: nodeSize.width * camera.scale, height: nodeSize.height * camera.scale)
                .insetBy(dx: -3 * camera.scale, dy: -3 * camera.scale)
        }
        let viewport = CGRect(origin: .zero, size: size)
        var occupied = nodeRects, result: [EdgeLabelPosition] = []
        for edge in candidates.prefix(128) {
            let width = (min(edgeCaptionWidth, max(22, CGFloat(edge.line.label.count) * 11)) + 14) * camera.scale
            let height = 25 * camera.scale
            // A selected arrow can share both endpoints with its neighbor.
            // Find room along that same curve before laying out other captions.
            let trials: [CGFloat] = edge.id == selectedLineID ? [0.5, 0.4, 0.6, 0.3, 0.7] : [0.5]
            for position in trials {
                let point = center(edge, at: position)
                let rect = CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
                    .insetBy(dx: -2 * camera.scale, dy: -2 * camera.scale)
                if edge.id != editingLineID, (!viewport.contains(rect) || occupied.contains(where: { $0.intersects(rect) })) { continue }
                occupied.append(rect); result.append(.init(edge: edge, center: point))
                break
            }
            if edge.id == selectedLineID, result.last?.id != edge.id,
               viewport.width > width + 20, viewport.height > height + 16,
               edge.curve.bounds.intersects(worldViewport(in: size)) {
                // Dense intersections can cover every position on the curve.
                // Keep its label visible in the graph's top margin.
                let point = CGPoint(x: viewport.midX, y: 10 + height / 2)
                occupied.append(CGRect(x: point.x - width / 2, y: 8, width: width, height: height + 4))
                result.append(.init(edge: edge, center: point))
            }
            if result.count >= (focused == nil ? 6 : 12) { break }
        }
        return result
    }
    private func grid(in size: CGSize) -> some View {
        // One small cached image repeats only across the viewport. Its phase
        // follows the camera, with adaptive spacing at distant zoom levels.
        let scaled = 24 * camera.scale
        let period = scaled * pow(2, ceil(log2(18 / max(0.000001, scaled))))
        let origin = camera.screen(.zero, in: size)
        let x = origin.x.truncatingRemainder(dividingBy: period), y = origin.y.truncatingRemainder(dividingBy: period)
        return Rectangle().fill(ImagePaint(image: Image(nsImage: GraphGridTile.image), scale: period / 24))
            .frame(width: size.width + period * 4, height: size.height + period * 4)
            .offset(x: x - period * 2, y: y - period * 2)
            .frame(width: size.width, height: size.height, alignment: .topLeading).clipped().opacity(0.18)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
    private func cameraControls(mode: ControlsMode, mergingStatus: Bool = false) -> some View {
        VStack(spacing: 4) {
            if mergingStatus {
                Text(statusText).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                    .frame(height: 18).padding(.horizontal, 8).help(statusText)
            }
            ReadingDockSurface {
                if mode != .menu { zoomControls }
                if mode == .full { expandedCameraActions }
                else { cameraActionsMenu(includeZoom: mode == .menu) }
            }.contextMenu {
                Button("工具栏停靠左侧") { settleControls(.bottomLeading) }
                Button("工具栏停靠中央") { settleControls(.bottomCenter) }
                Button("工具栏停靠右侧") { settleControls(.bottomTrailing) }
            }
        }
        .disabled(!canNavigate).help("拖动空白或双指平移 · 捏合或 ⌘ 滚轮缩放")
    }
    @ViewBuilder private var zoomControls: some View {
        DockIconButton(title: "缩小画布", icon: "minus") { zoomViewport(by: 1 / 1.25, at: usableCenter) }
        Button { zoomViewport(by: 1 / camera.scale, at: usableCenter) } label: {
            Text(Double(camera.scale).formatted(.percent.precision(.fractionLength(camera.scale < 0.01 ? 2 : 0))))
                .monospacedDigit().font(.system(size: 14, weight: .medium)).frame(minWidth: 54, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(ReadingToolbarButtonStyle()).help("恢复 100% 缩放")
        DockIconButton(title: "放大画布", icon: "plus") { zoomViewport(by: 1.25, at: usableCenter) }
    }
    @ViewBuilder private var expandedCameraActions: some View {
        DockDivider()
        DockIconButton(title: "显示全部节点", icon: "arrow.up.left.and.arrow.down.right",
                       explanation: "调整缩放和位置，让全部节点进入画面；不会移动节点或修改布局。") { fitAll() }
        DockIconButton(title: "定位选中节点", icon: "scope",
                       explanation: "把选中的节点移到画面中央，保持当前缩放。先选择一个节点后可用。") { centerSelection() }.disabled(selectedPhysicalID == nil)
        if let browserControls {
            DockDivider()
            DockIconButton(title: "节点列表", icon: "sidebar.right", isSelected: browserControls.isPresented, action: browserControls.toggle)
        }
        if let scopeTitle, let toggleScope {
            DockIconButton(title: scopeTitle, icon: "line.3.horizontal.decrease", isSelected: scopeTitle == "当前原文", action: toggleScope)
        }
        if let createDocument {
            DockDivider()
            DockIconButton(title: "新建节点", icon: "plus.square", action: createDocument)
        }
    }
    private func cameraActionsMenu(includeZoom: Bool) -> some View {
        Menu {
            Text("\(items.count) 个节点 · \(lines.count) 条连线")
            if !statusText.isEmpty { Text(statusText) }
            Divider()
            if includeZoom {
                Button { zoomViewport(by: 1 / 1.25, at: usableCenter) } label: { Label("缩小画布", systemImage: "minus") }
                Button { zoomViewport(by: 1 / camera.scale, at: usableCenter) } label: { Label("恢复 100%", systemImage: "arrow.counterclockwise") }
                Button { zoomViewport(by: 1.25, at: usableCenter) } label: { Label("放大画布", systemImage: "plus") }
                Divider()
            }
            Button { fitAll() } label: { Label("显示全部节点", systemImage: "arrow.up.left.and.arrow.down.right") }
                .help("调整视野，让全部节点进入画面；不修改节点位置。")
            Button { centerSelection() } label: { Label("定位选中节点", systemImage: "scope") }
                .help("把选中节点移到画面中央，保持当前缩放。")
                .disabled(selectedPhysicalID == nil)
            if let browserControls { Button(action: browserControls.toggle) { Label(browserControls.isPresented ? "收起节点列表" : "显示节点列表", systemImage: "sidebar.right") } }
            if let scopeTitle, let toggleScope { Button(action: toggleScope) { Label(scopeTitle, systemImage: "line.3.horizontal.decrease") } }
            if let createDocument { Button(action: createDocument) { Label("新建节点", systemImage: "plus") } }
        } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
            .menuStyle(.borderlessButton).modifier(ReadingHoverSurface()).menuIndicator(.hidden).fixedSize().help("画布工具与状态").accessibilityLabel("更多画布工具与状态")
    }

    /// Measure intrinsic chrome once per content change. Hidden measurements
    /// have no pointer receivers, global bounds or model side effects.
    private func chromeMeasurements(in size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(ControlsMode.allCases, id: \.rawValue) { mode in
                cameraControls(mode: mode).fixedSize().background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: GraphChromeSizesKey.self, value: [mode.rawValue: proxy.size])
                    }
                }
            }
            if !statusText.isEmpty {
                statusOverlay.lineLimit(2).multilineTextAlignment(.leading)
                    .frame(width: min(300, max(0, size.width - 48)), alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: GraphChromeSizesKey.self, value: ["status": proxy.size])
                        }
                    }
            }
        }.hidden().allowsHitTesting(false).accessibilityHidden(true)
    }
    private func chromeLayout(in size: CGSize) -> ChromeLayout {
        let bounds = CGRect(x: 24, y: 88, width: max(0, size.width - 48), height: max(0, size.height - 112))
        var obstacles = [browserSettledFrame].compactMap { $0 }.filter { !$0.isEmpty && !$0.isNull }
        if navigationDock == NavigationOrbDock.bottomLeading.rawValue {
            obstacles.append(CGRect(x: 14, y: max(14, size.height - 72), width: 58, height: 58))
        }
        var result = ChromeLayout()
        for mode in ControlsMode.allCases {
            guard let measured = chromeSizes[mode.rawValue], measured.width > 0, measured.height > 0 else { continue }
            let preferredX: CGFloat = controlsDock == .bottomLeading ? bounds.minX : controlsDock == .bottomTrailing ? bounds.maxX - measured.width : bounds.midX - measured.width / 2
            let preferred = CGPoint(x: preferredX, y: bounds.maxY - measured.height)
            if let frame = FloatingChromeGeometry.place(size: measured, preferredOrigin: preferred, within: bounds, avoiding: obstacles) {
                result.mode = mode; result.controls = frame; break
            }
        }
        guard !statusText.isEmpty, let measured = chromeSizes["status"], measured.height > 0 else { return result }
        let preferred = CGPoint(x: navigationDock == NavigationOrbDock.bottomLeading.rawValue ? 80 : bounds.minX,
                                y: bounds.maxY - measured.height)
        result.status = FloatingChromeGeometry.place(size: measured, preferredOrigin: preferred, within: bounds,
            avoiding: obstacles + [result.controls].compactMap { $0 })
        if result.status == nil, let controls = result.controls {
            // Keep a short, visible state when no separate status card fits.
            for mode in ControlsMode.allCases.drop(while: { $0 != result.mode }) {
                guard let base = chromeSizes[mode.rawValue] else { continue }
                let combined = CGSize(width: base.width, height: base.height + 22)
                if let frame = FloatingChromeGeometry.place(size: combined,
                    preferredOrigin: CGPoint(x: controls.midX - combined.width / 2, y: controls.maxY - combined.height), within: bounds, avoiding: obstacles) {
                    result.mode = mode; result.controls = frame; result.mergesStatus = true; break
                }
            }
        }
        return result
    }
    private func settleControls(_ dock: FloatingPanelDock) {
        guard canNavigate else { return }
        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { controlsDock = dock }
        guard let memoryScope else { return }
        store.updateWorkspaceMemory({ $0.panels["dock.graph.tools." + (title ?? store.route)] = WorkspacePanelMemory(dock: dock.rawValue) }, expectedKey: memoryScope)
    }
    private func chromeBounds(_ layout: ChromeLayout, globalFrame: CGRect) -> [String: CGRect] {
        let identity = title ?? store.route
        var frames: [String: CGRect] = [:]
        if let controls = layout.controls { frames["graph-controls.\(identity)"] = controls.offsetBy(dx: globalFrame.minX, dy: globalFrame.minY) }
        if let status = layout.status { frames["graph-status.\(identity)"] = status.offsetBy(dx: globalFrame.minX, dy: globalFrame.minY) }
        return frames
    }
    private var usableCenter: CGPoint {
        let usable = GraphCamera.usableRect(in: viewportSize, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
        return CGPoint(x: usable.midX, y: usable.midY)
    }
    private func reframeCamera(previousLeadingWidth: CGFloat, previousTrailingWidth: CGFloat) {
        guard cameraInitialized, viewportSize.width > 0 else { return }
        cancelTransientInteractions()
        let previous = GraphCamera.usableRect(in: viewportSize, obscuredLeadingWidth: previousLeadingWidth, obscuredTrailingWidth: previousTrailingWidth)
        let visibleCenter = camera.world(CGPoint(x: previous.midX, y: previous.midY), in: viewportSize)
        // Opening or closing the browser keeps the same world point in the
        // usable center and retains the user's zoom, rather than refitting.
        camera.focus(visibleCenter, in: viewportSize, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
    }
    private func fitAll() {
        guard canNavigate, viewportSize.width > 0 else { return }
        if readingGraphFocus != nil { camera = readingFrame(for: items) }
        else {
            let bounds = items.map { rect($0) }.reduce(CGRect.null) { $0.union($1) }
            camera.fit(bounds.isNull ? CGRect(origin: .zero, size: nodeSize) : bounds, in: viewportSize, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
        }
        connectionPoint = nil; connectionTargetID = nil
    }
    private func centerSelection() {
        guard canNavigate, let selectedPhysicalID, let item = renderCache.byID[selectedPhysicalID] else { return }
        camera.focus(point(item), in: viewportSize, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
    }
    private func focusRequestedNode() {
        guard let id = focusNodeID, let item = renderCache.byID[id], !savingPosition, !savingConnection, !savingLine else { return }
        cancelTransientInteractions(); setPhysicalSelection(id)
        camera.focus(point(item), in: viewportSize, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
    }
    private func updatePan(delta: CGSize, ended: Bool) {
        guard canNavigate else { return }
        if panOrigin == nil { panOrigin = camera; cancelConnection() }
        guard var next = panOrigin else { return }
        next.pan(by: delta); camera = next
        if ended { panOrigin = nil }
    }
    private func cancelPan() { if let panOrigin { camera = panOrigin }; panOrigin = nil }
    private func panViewport(by delta: CGSize) {
        guard canNavigate, panOrigin == nil else { return }
        camera.pan(by: delta); connectionPoint = nil; connectionTargetID = nil
    }
    private func zoomViewport(by factor: CGFloat, at point: CGPoint) {
        guard canNavigate, panOrigin == nil else { return }
        camera.zoom(by: factor, at: point, in: viewportSize); connectionPoint = nil; connectionTargetID = nil
    }
    private func cancelTransientInteractions() {
        gestureEpoch += 1; cancelPan()
        if !savingPosition { nodeDragState = nil }
        if !savingConnection { cancelConnection() }
    }
    private func setPhysicalSelection(_ id: String?) {
        selectedNodeID = id; selectedNodeIDChanged?(id)
        let selection = id.map { [$0] } ?? []
        if store.renderedSelectedNodeIDs != selection { store.renderedSelectedNodeIDs = selection }
    }
    private var statusText: String {
        if savingConnection || savingLine { return "正在保存连线…" }
        if let id = connectionFromID, let source = renderCache.byID[id] {
            return message.isEmpty ? "从「\(source.title)」连线 · 点击目标节点，Esc 或点空白取消" : message
        }
        if editingLineID != nil { return message.isEmpty ? "关系名称：回车保存，Esc 取消" : message }
        if !message.isEmpty { return message }
        return ""
    }
    private var statusOverlay: some View {
        Text(statusText).font(.system(size: 13)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
    }
    private struct NodeReuseKey: Equatable {
        let item: GraphItem
        let preview: String
        let ordinal: Int
        let selected: Bool
        let sourceID: String?
        let targetID: String?
        let flags: [Bool]
        let epoch: Int
        let canvasID: UUID
        let root: URL
        let scope: String?
        let menuText: [String]
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.preview.utf8.elementsEqual(rhs.preview.utf8) && lhs.item == rhs.item && lhs.item.id.utf8.elementsEqual(rhs.item.id.utf8)
                && lhs.item.targetID.utf8.elementsEqual(rhs.item.targetID.utf8)
                && lhs.item.title.utf8.elementsEqual(rhs.item.title.utf8)
                && lhs.item.subtitle.utf8.elementsEqual(rhs.item.subtitle.utf8)
                && lhs.item.documentIDs.count == rhs.item.documentIDs.count
                && zip(lhs.item.documentIDs, rhs.item.documentIDs).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
                && lhs.ordinal == rhs.ordinal && lhs.selected == rhs.selected
                && lhs.sourceID == rhs.sourceID && lhs.targetID == rhs.targetID && lhs.flags == rhs.flags
                && lhs.epoch == rhs.epoch && lhs.canvasID == rhs.canvasID && lhs.root == rhs.root && lhs.scope == rhs.scope
                && lhs.menuText.count == rhs.menuText.count
                && zip(lhs.menuText, rhs.menuText).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
        }
    }
    private func nodeReuseKey(_ item: GraphItem) -> NodeReuseKey {
        let menuText = (renderCache.incident[item.id] ?? []).flatMap { line -> [String] in
            let other = renderCache.byID[line.from == item.id ? line.to : line.from]
            return [line.id, line.from, line.to, line.label, other?.title ?? "节点", String(other.map(nodeNumber) ?? 0)]
        }
        return NodeReuseKey(item: item, preview: documentPreviews.text(for: item, owner: renderCache.previewOwner), ordinal: nodeNumber(item), selected: selectedPhysicalID == item.id,
                            sourceID: connectionFromID, targetID: connectionTargetID,
                            flags: [acceptsCanvasInput, savingPosition, savingConnection, savingLine, editingLineID != nil,
                                    move != nil, connect != nil, open != nil, inspect != nil, remove != nil,
                                    renameLine != nil, removeLine != nil],
                            epoch: gestureEpoch, canvasID: canvasInputID, root: store.libraryRootURL,
                            scope: store.workspaceMemoryKey, menuText: menuText)
    }
    /// Camera values stay outside this subtree. Every retained action sends an
    /// intent to the current parent; no caller save/open/remove closure is cached.
    /// The key covers content, identity, menu text, capabilities and input epoch.
    private struct ReusedNode<Content: View>: View, Equatable {
        let key: NodeReuseKey
        @ViewBuilder var content: () -> Content
        @Environment(\.colorScheme) private var colorScheme
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
        var body: some View { let _ = colorScheme; content() }
    }
    private func nodeShell(_ item: GraphItem) -> some View {
        ZStack {
            nodeBody(item).overlay {
                GraphPointerBridge(enabled: acceptsCanvasInput && !savingPosition && !savingConnection && !savingLine,
                                   movable: move != nil && connectionFromID == nil && editingLineID == nil,
                                   reservePorts: connect != nil, resetID: gestureEpoch, canvasID: canvasInputID,
                                   click: { nodeActions.send(.activate(item.id, $0)) },
                                   drag: { nodeActions.send(.drag(item.id, $0, $1)) },
                                   cancel: { nodeActions.send(.cancelNode) })
            }
            .focusable().focusEffectDisabled().focused($focus, equals: .node(item.id))
            .onKeyPress(.return) { nodeActions.send(.activate(item.id, true)); return .handled }
            .onKeyPress(.space) { nodeActions.send(.activate(item.id, false)); return .handled }
            .contextMenu { nodeMenu(item) }
            .accessibilityLabel("\(item.title)，\(documentPreviews.text(for: item, owner: renderCache.previewOwner))，节点 \(nodeNumber(item))")
            .accessibilityHint(connect == nil ? "单击选中，双击打开内容。" : "双击打开；拖动卡片移动，从边缘圆点拖到另一节点连线。")
            .accessibilityAction { nodeActions.send(.activate(item.id, true)) }
            if connect != nil {
                port(item, side: .leading).offset(x: -nodeSize.width / 2)
                port(item, side: .trailing).offset(x: nodeSize.width / 2)
            }
        }.frame(width: nodeSize.width, height: nodeSize.height)
    }
    private func nodeBody(_ item: GraphItem) -> some View {
        let selected = selectedPhysicalID == item.id
        let target = connectionTargetID == item.id && connectionFromID != item.id
        return HStack(spacing: 12) {
            Image(systemName: item.documentIDs.isEmpty ? "circle.hexagongrid" : "doc.text")
                .font(.system(size: 26, weight: .regular)).foregroundStyle(Palette.accent.opacity(0.8)).frame(width: 30)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.system(size: 16, weight: selected ? .semibold : .medium)).foregroundStyle(Palette.ink).lineLimit(item.documentIDs.isEmpty ? 2 : 1).frame(maxWidth: .infinity, alignment: .leading)
                Text(documentPreviews.text(for: item, owner: renderCache.previewOwner)).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
            }
        }.padding(16).frame(width: nodeSize.width, height: nodeSize.height)
            .background(Palette.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(target || connectionFromID == item.id ? Palette.copper : selected ? Palette.accent : Palette.line, lineWidth: target || selected || connectionFromID == item.id ? 2 : 1))
            .shadow(color: Palette.accent.opacity(selected ? 0.10 : 0.035), radius: 14, y: 5)
            .contentShape(RoundedRectangle(cornerRadius: 15)).help(item.title)
    }
    private func port(_ item: GraphItem, side: PortSide) -> some View {
        Circle().fill(Palette.accent.opacity(selectedPhysicalID == item.id || connectionFromID == item.id ? 1 : 0.55)).overlay(Circle().stroke(Palette.surface, lineWidth: 2))
            .frame(width: 12, height: 12).padding(6).contentShape(Circle())
            .overlay {
                GraphPointerBridge(enabled: acceptsCanvasInput && !savingPosition && !savingConnection && !savingLine && editingLineID == nil,
                                   movable: true, resetID: gestureEpoch, canvasID: canvasInputID, requiresUnobscuredDragEnd: true,
                                   click: { _ in nodeActions.send(.port(item.id, side)) },
                                   drag: { nodeActions.send(.portDrag(item.id, side, $0, $1)) }, cancel: { nodeActions.send(.cancelConnection) })
            }
            .focusable().focusEffectDisabled().focused($focus, equals: .port(item.id, side))
            .onKeyPress(.return) { nodeActions.send(.port(item.id, side)); return .handled }
            .onKeyPress(.space) { nodeActions.send(.port(item.id, side)); return .handled }
            .accessibilityLabel("\(item.title)，节点 \(nodeNumber(item))，\(side == .leading ? "左" : "右")连接点")
            .accessibilityHint("点击开始或完成连接，也可以按住拖向另一节点。")
            .accessibilityAction { nodeActions.send(.port(item.id, side)) }
            .help("从这里拖到另一节点连线；也可点击后选择目标")
    }
    @ViewBuilder private func nodeMenu(_ item: GraphItem) -> some View {
        if open != nil { Button(item.documentIDs.isEmpty ? "打开内容" : "打开文档") { nodeActions.send(.activate(item.id, true)) } }
        if inspect != nil { Button("查看来源与关联") { nodeActions.send(.inspect(item.targetID)) } }
        if connect != nil {
            if let source = connectionFromID, source != item.id {
                Button("连接到这里") { nodeActions.send(.connect(item.id)) }
            }
            Button("从这里连线") { nodeActions.send(.startConnection(item.id)) }
            if connectionFromID != nil { Button("取消连线") { nodeActions.send(.cancelConnection) } }
        }
        let incident = renderCache.incident[item.id] ?? []
        if !incident.isEmpty, renameLine != nil || removeLine != nil {
            Menu("已有连线") {
                ForEach(incident) { line in
                    let other = renderCache.byID[line.from == item.id ? line.to : line.from]
                    Menu("\(line.from == item.id ? "→" : "←") \(line.label) · \(other?.title ?? "节点") · \(other.map(nodeNumber) ?? 0)") {
                        if renameLine != nil { Button("修改关系名称") { lineActions.send(.rename(line)) } }
                        if removeLine != nil { Button("连线移入回收站", role: .destructive) { lineActions.send(.remove(line.id)) } }
                    }
                }
            }
        }
        if remove != nil { Divider(); Button("节点移入回收站，保留文档", role: .destructive) { nodeActions.send(.remove(item.id)) } }
    }
    private func updateNodeDrag(_ item: GraphItem, delta: CGSize, ended: Bool) {
        guard acceptsCanvasInput, !savingPosition, editingLineID == nil, connectionFromID == nil, let move else { return }
        if nodeDragState == nil {
            let origin = CGPoint(x: item.x, y: item.y)
            nodeDragState = NodeDrag(id: item.id, origin: origin, position: origin, scale: camera.scale)
            setPhysicalSelection(item.id); select(item.targetID); message = ""
        }
        guard var drag = nodeDragState, drag.id == item.id else { return }
        drag.position = CGPoint(x: min(10_000_000, max(-10_000_000, drag.origin.x + delta.width / drag.scale)),
                                y: min(10_000_000, max(-10_000_000, drag.origin.y + delta.height / drag.scale)))
        nodeDragState = drag
        guard ended else { return }
        savingPosition = true
        let destination = drag.position
        Task {
            let saved = await move(item.id, destination.x, destination.y)
            // Absolute display coordinates survive the model's save callback;
            // adding a translation to the newly saved position would jump twice.
            nodeDragState = nil; savingPosition = false
            if !saved { message = (errorText?() ?? "位置未保存。") + "节点保留原位置。" }
        }
    }
    private func updatePortDrag(_ item: GraphItem, side: PortSide, delta: CGSize, ended: Bool) {
        guard acceptsCanvasInput, !savingPosition, !savingConnection, !savingLine, editingLineID == nil else { return }
        if !draggingConnection {
            beginConnection(item, side: side)
            guard connectionFromID == item.id else { return }
            draggingConnection = true; connectionDragScale = camera.scale
        }
        let origin = rect(item), scale = connectionDragScale ?? camera.scale
        let cursor = CGPoint(x: (side == .leading ? origin.minX : origin.maxX) + delta.width / scale, y: origin.midY + delta.height / scale)
        updateConnection(at: cursor)
        guard ended else { return }
        draggingConnection = false
        if let source = connectionFromID, let target = hitItem(at: cursor, excluding: source) { commitConnection(from: source, to: target.id) }
        else { cancelConnection() }
    }
    private func activate(_ item: GraphItem, opening: Bool = false) {
        guard acceptsCanvasInput, nodeDragState == nil, !savingPosition, !savingConnection, !savingLine else { return }
        guard editingLineID == nil else { if let id = editingLineID { focus = .line(id) }; return }
        if let source = connectionFromID {
            if source != item.id { commitConnection(from: source, to: item.id) }
            return
        }
        setPhysicalSelection(item.id); select(item.targetID); focus = .node(item.id); message = ""
        if opening { if let openPhysicalNode { openPhysicalNode(item.id) } else { open?(item.targetID) } }
    }
    private func portActivated(_ item: GraphItem, side: PortSide) {
        guard acceptsCanvasInput, !savingPosition, !savingConnection, !savingLine else { return }
        if let source = connectionFromID {
            if source == item.id { cancelConnection() } else { commitConnection(from: source, to: item.id) }
        } else { beginConnection(item, side: side) }
    }
    private func beginConnection(_ item: GraphItem, side: PortSide) {
        guard acceptsCanvasInput, nodeDragState == nil, connect != nil, !savingPosition, !savingConnection, !savingLine else { return }
        guard editingLineID == nil else { if let id = editingLineID { focus = .line(id) }; return }
        setPhysicalSelection(item.id); select(item.targetID); connectionFromID = item.id; connectionSide = side
        connectionPoint = nil; connectionTargetID = nil; message = ""; focus = .node(item.id)
    }
    private func updateConnection(at point: CGPoint) {
        connectionPoint = point
        connectionTargetID = hitItem(at: point, excluding: connectionFromID)?.id
    }
    private func hitItem(at point: CGPoint, excluding source: String?) -> GraphItem? {
        let eligible = items.reversed().filter { $0.id != source && rect($0).insetBy(dx: -5, dy: -5).contains(point) }
        return eligible.first(where: { $0.id == selectedPhysicalID }) ?? eligible.first
    }
    private func commitConnection(from: String, to: String) {
        guard acceptsCanvasInput, !savingPosition, !savingConnection, !savingLine, from != to, renderCache.byID[from] != nil, renderCache.byID[to] != nil, let connect else { cancelConnection(); return }
        guard editingLineID == nil else { return }
        connectionFromID = from; connectionTargetID = to; connectionPoint = renderCache.byID[to].map { point($0) }
        savingConnection = true; message = ""
        Task {
            let saved = await connect(from, to)
            savingConnection = false; draggingConnection = false
            if saved { cancelConnection() }
            else { message = (errorText?() ?? "连线未保存。") + "起点已保留，点击目标重试，Esc 或点空白取消。" }
        }
    }
    private func cancelConnection() {
        connectionFromID = nil; connectionPoint = nil; connectionTargetID = nil; draggingConnection = false; connectionDragScale = nil
    }
    private func backgroundTapped() {
        guard acceptsCanvasInput, !savingConnection, !savingLine else { return }
        if selectedLineID != nil, let inspectLine { inspectLine(nil); return }
        cancelConnection(); message = ""
        if editingLineID == nil { setPhysicalSelection(nil); focus = nil; deselect?() }
    }
    private struct LineReuseKey: Equatable {
        let line: GraphLine
        let acceptsInput: Bool
        let savingPosition: Bool
        let savingConnection: Bool
        let savingLine: Bool
        let canRename: Bool
        let canRemove: Bool
        let epoch: Int
        let canvasID: UUID
        let root: URL
        let scope: String?
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.line == rhs.line && lhs.line.id.utf8.elementsEqual(rhs.line.id.utf8)
                && lhs.line.from.utf8.elementsEqual(rhs.line.from.utf8)
                && lhs.line.to.utf8.elementsEqual(rhs.line.to.utf8)
                && lhs.line.label.utf8.elementsEqual(rhs.line.label.utf8)
                && lhs.acceptsInput == rhs.acceptsInput && lhs.savingPosition == rhs.savingPosition
                && lhs.savingConnection == rhs.savingConnection && lhs.savingLine == rhs.savingLine
                && lhs.canRename == rhs.canRename && lhs.canRemove == rhs.canRemove
                && lhs.epoch == rhs.epoch && lhs.canvasID == rhs.canvasID
                && lhs.root == rhs.root && lhs.scope == rhs.scope
        }
    }
    private struct ReusedLineLabel<Content: View>: View, Equatable {
        let key: LineReuseKey
        @ViewBuilder var content: () -> Content
        @Environment(\.colorScheme) private var colorScheme
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
        var body: some View { let _ = colorScheme; content() }
    }
    private func lineReuseKey(_ line: GraphLine) -> LineReuseKey {
        LineReuseKey(line: line, acceptsInput: acceptsCanvasInput, savingPosition: savingPosition,
                     savingConnection: savingConnection, savingLine: savingLine,
                     canRename: renameLine != nil, canRemove: removeLine != nil,
                     epoch: gestureEpoch, canvasID: canvasInputID, root: store.libraryRootURL, scope: store.workspaceMemoryKey)
    }
    @ViewBuilder private func edgeLabel(_ edge: RenderedGraphLine) -> some View {
        if editingLineID == edge.id {
            TextField("关系名称", text: $lineDraft).textFieldStyle(.roundedBorder).font(.system(size: 12))
                .frame(width: 150).focused($focus, equals: .line(edge.id)).onSubmit { saveRename(edge.line) }.disabled(savingLine)
                .accessibilityLabel("关系名称，回车保存，Esc取消")
        } else if let inspectLine {
            Button { inspectLine(edge.id) } label: { lineCaption(edge.line, selected: edge.id == selectedLineID) }
                .buttonStyle(.plain).disabled(!acceptsCanvasInput).help(edge.line.label)
                .accessibilityLabel("查看关系出处，" + edge.line.label).accessibilityIdentifier("graph-relationship-" + edge.id)
        } else {
            ReusedLineLabel(key: lineReuseKey(edge.line)) { edgeLabelContent(edge.line) }.equatable()
        }
    }
    private func lineCaption(_ line: GraphLine, selected: Bool = false) -> some View {
        Text(line.label).font(.system(size: 11, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Palette.accent : Color.secondary).lineLimit(1)
            .frame(maxWidth: readingGraphFocus != nil ? edgeCaptionWidth : nil)
            .padding(.horizontal, 7).padding(.vertical, 4).background(Palette.canvas.opacity(0.96), in: Capsule()).contentShape(Capsule())
    }
    private func edgeLabelContent(_ line: GraphLine) -> some View {
        lineCaption(line).overlay {
                if renameLine != nil || removeLine != nil {
                    GraphPointerBridge(enabled: acceptsCanvasInput && !savingPosition && !savingConnection && !savingLine,
                                       movable: false, resetID: gestureEpoch, canvasID: canvasInputID,
                                       click: { twice in if twice { lineActions.send(.rename(line)) } }, drag: { _, _ in }, cancel: {})
                }
            }
            .help(renameLine == nil ? line.label : "双击修改关系名称；右键将连线移入回收站")
            .contextMenu {
                if renameLine != nil { Button("修改关系名称") { lineActions.send(.rename(line)) } }
                if removeLine != nil { Button("连线移入回收站", role: .destructive) { lineActions.send(.remove(line.id)) } }
            }
    }

    private func beginRename(_ line: GraphLine) {
        guard acceptsCanvasInput, nodeDragState == nil, renameLine != nil, !savingPosition, !savingLine, !savingConnection else { return }
        if let id = editingLineID { focus = .line(id); return }
        cancelConnection(); lineDraft = line.label; editingLineID = line.id; focus = .line(line.id); message = ""
    }
    private func saveRename(_ line: GraphLine) {
        guard acceptsCanvasInput, !savingLine, let renameLine else { return }
        let submittedLabel = lineDraft
        savingLine = true
        Task {
            let saved = await renameLine(line.id, submittedLabel)
            savingLine = false
            if saved { editingLineID = nil; focus = nil; message = "" }
            else { focus = .line(line.id); message = (errorText?() ?? "改名未保存。") + "已填写名称保留，回车重试或Esc取消。" }
        }
    }
    private func deleteLine(_ id: String) {
        guard acceptsCanvasInput, !savingLine, !savingConnection, let removeLine else { return }
        cancelConnection(); savingLine = true
        Task { let saved = await removeLine(id); savingLine = false; if saved && editingLineID == id { editingLineID = nil }; if !saved { message = errorText?() ?? "连线未能移入回收站，请重试。" } }
    }
    private func nodeNumber(_ item: GraphItem) -> Int { renderCache.identities.ordinalByNodeID[item.id] ?? 0 }
    private var previewCurve: GraphCurve? {
        guard let sourceID = connectionFromID, let source = renderCache.byID[sourceID], let cursor = connectionPoint else { return nil }
        let sourceRect = rect(source)
        let a = CGPoint(x: connectionSide == .leading ? sourceRect.minX : sourceRect.maxX, y: sourceRect.midY)
        let target = connectionTargetID.flatMap { renderCache.byID[$0] }
        let end = target.map { anchor(rect($0), towards: a) } ?? GraphAnchor(point: cursor, normal: CGVector(dx: -1, dy: 0))
        return GraphCurve(start: a, end: end.point, startNormal: CGVector(dx: connectionSide == .leading ? -1 : 1, dy: 0), endNormal: end.normal)
    }
    private func anchor(_ rect: CGRect, towards point: CGPoint) -> GraphAnchor { graphAnchor(rect, towards: point) }

}

/// Render-only drift: the cached layout, saved coordinates and hit identities
/// stay unchanged. Pointer presence or selection pauses at the current phase.
private struct GraphAmbientLayer<Content: View>: View {
    let active: Bool
    @ViewBuilder var content: (Double) -> Content
    @State private var phase = 0.0
    var body: some View {
        content(phase)
            .task(id: active) {
                guard active else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 66_666_667) } catch { return }
                    guard !Task.isCancelled else { return }
                    phase += 0.018
                }
            }
    }
}

private struct GraphChromeSizesKey: PreferenceKey {
    static var defaultValue: [String: CGSize] = [:]
    static func reduce(value: inout [String: CGSize], nextValue: () -> [String: CGSize]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private enum GraphGridTile {
    static let image = NSImage(size: NSSize(width: 24, height: 24), flipped: true) { _ in
        NSColor.gray.setFill(); NSBezierPath(ovalIn: CGRect(x: 11.25, y: 11.25, width: 1.5, height: 1.5)).fill(); return true
    }
}

private struct GraphAnchor {
    var point: CGPoint
    let normal: CGVector
    mutating func separatePort(_ lane: CGFloat, dx: CGFloat, dy: CGFloat, in rect: CGRect) {
        if normal.dx != 0 { point.y += (dx < 0 ? -lane : lane) * rect.height * 0.34 }
        else { point.x += (dy < 0 ? lane : -lane) * rect.width * 0.28 }
    }
}
private func graphAnchor(_ rect: CGRect, towards point: CGPoint, horizontal: Bool = false) -> GraphAnchor {
    let dx = point.x - rect.midX, dy = point.y - rect.midY
    if horizontal || abs(dx) / rect.width >= abs(dy) / rect.height {
        return GraphAnchor(point: CGPoint(x: dx >= 0 ? rect.maxX : rect.minX, y: rect.midY), normal: CGVector(dx: dx >= 0 ? 1 : -1, dy: 0))
    }
    return GraphAnchor(point: CGPoint(x: rect.midX, y: dy >= 0 ? rect.maxY : rect.minY), normal: CGVector(dx: 0, dy: dy >= 0 ? 1 : -1))
}
private struct RenderedGraphLine: Identifiable { let line: GraphLine; let curve: GraphCurve; var id: String { line.id } }
private struct GraphCurve {
    let start: CGPoint
    let end: CGPoint
    let first: CGPoint
    let second: CGPoint
    let path: Path
    let arrow: Path
    /// A cubic stays in its control-point hull. This conservative rectangle
    /// retains crossing curves even when both endpoint cards are offscreen.
    let bounds: CGRect
    init(start: CGPoint, end: CGPoint, startNormal: CGVector, endNormal: CGVector, lane: CGFloat = 0, arrowLength: CGFloat = 8) {
        self.start = start; self.end = end
        let dx = end.x - start.x, dy = end.y - start.y
        let length = max(1, hypot(dx, dy)), distance = min(180, max(40, length * 0.4))
        let offset = CGSize(width: -dy / length * lane, height: dx / length * lane)
        let first = CGPoint(x: start.x + startNormal.dx * distance + offset.width, y: start.y + startNormal.dy * distance + offset.height)
        let second = CGPoint(x: end.x + endNormal.dx * distance + offset.width, y: end.y + endNormal.dy * distance + offset.height)
        self.first = first; self.second = second
        var path = Path(); path.move(to: start); path.addCurve(to: end, control1: first, control2: second); self.path = path
        let ex = end.x - second.x, ey = end.y - second.y, tail = max(1, hypot(ex, ey))
        let ux = ex / tail, uy = ey / tail
        var arrow = Path(); arrow.move(to: end)
        let halfWidth = arrowLength * (3.5 / 8)
        arrow.addLine(to: CGPoint(x: end.x - ux * arrowLength - uy * halfWidth, y: end.y - uy * arrowLength + ux * halfWidth))
        arrow.addLine(to: CGPoint(x: end.x - ux * arrowLength + uy * halfWidth, y: end.y - uy * arrowLength - ux * halfWidth)); arrow.closeSubpath(); self.arrow = arrow
        let xs = [start.x, first.x, second.x, end.x], ys = [start.y, first.y, second.y, end.y]
        bounds = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!).insetBy(dx: -10, dy: -10)
    }
    var middle: CGPoint { point(at: 0.5) }
    func point(at t: CGFloat) -> CGPoint {
        let s = 1 - t, a = s * s * s, b = 3 * s * s * t, c = 3 * s * t * t, d = t * t * t
        return CGPoint(x: start.x * a + first.x * b + second.x * c + end.x * d,
                       y: start.y * a + first.y * b + second.y * c + end.y * d)
    }
    func distanceSquared(to point: CGPoint) -> CGFloat {
        // Only called for curves near a click. Approximate each cubic by short
        // segments and choose the closest stroke when parallel lanes overlap.
        var previous = start
        var best = CGFloat.infinity
        for step in 1...24 {
            let t = CGFloat(step) / 24, u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            let next = CGPoint(x: start.x * a + first.x * b + second.x * c + end.x * d,
                               y: start.y * a + first.y * b + second.y * c + end.y * d)
            let dx = next.x - previous.x, dy = next.y - previous.y
            let widthSquared = dx * dx + dy * dy
            let projection = widthSquared > 0
                ? max(0, min(1, ((point.x - previous.x) * dx + (point.y - previous.y) * dy) / widthSquared)) : 0
            let x = point.x - previous.x - projection * dx, y = point.y - previous.y - projection * dy
            best = min(best, x * x + y * y)
            previous = next
        }
        return best
    }
}
