import SwiftUI
import ReadingCore

struct GraphBrowserControls {
    var isPresented: Bool
    var toggle: () -> Void
}
private struct GraphBrowserControlsKey: EnvironmentKey {
    static let defaultValue: GraphBrowserControls? = nil
}
private struct GraphBrowserSettledFrameKey: EnvironmentKey {
    static let defaultValue: CGRect? = nil
}
extension EnvironmentValues {
    var graphBrowserControls: GraphBrowserControls? {
        get { self[GraphBrowserControlsKey.self] }
        set { self[GraphBrowserControlsKey.self] = newValue }
    }
    /// Placement uses the released panel position; pointer exclusion stays live.
    var graphBrowserSettledFrame: CGRect? {
        get { self[GraphBrowserSettledFrameKey.self] }
        set { self[GraphBrowserSettledFrameKey.self] = newValue }
    }
}

/// The browser is an overlay over the same world canvas, never a layout column.
/// Its native handle measures a single window-space drag origin so previewing a
/// node or saving its position cannot move the panel underneath the pointer.
struct FloatingGraphWorkspace<Surface: View>: View {
    @EnvironmentObject private var store: AppStore
    var items: [GraphItem]
    var memoryID: String
    var selectedNodeID: String?
    var select: (GraphItem) -> Void
    var open: (GraphItem) -> Void
    var surface: (CGRect, CGFloat, CGFloat) -> Surface
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var shown = true
    @State private var collapsed = false
    @State private var viewport = CGSize.zero
    @State private var savedOrigin: CGPoint?
    @State private var preferredSize: CGSize?
    @State private var naturalHeight: CGFloat?
    @State private var resizeStart: CGRect?
    @State private var resizeFrame: CGRect?
    @State private var dragOrigin: CGPoint?
    @State private var dragPosition: CGPoint?
    @State private var pointerEpoch = 0
    @State private var initialized = false
    @State private var memoryScope: String?
    private let margin: CGFloat = 24
    private let topReserve: CGFloat = 96

    init(items: [GraphItem], memoryID: String = "graph.browser", selectedNodeID: String?, select: @escaping (GraphItem) -> Void,
         open: @escaping (GraphItem) -> Void, @ViewBuilder surface: @escaping (CGRect, CGFloat, CGFloat) -> Surface) {
        self.items = items; self.memoryID = memoryID; self.selectedNodeID = selectedNodeID
        self.select = select; self.open = open; self.surface = surface
    }

    private var sizingScopeID: String { (store.workspaceMemoryKey ?? "unbound") + "|graph-browser." + memoryID }
    private var panelWidth: CGFloat { min(resizeFrame?.width ?? preferredSize?.width ?? ReadingLayout.nodeBrowserWidth, max(220, viewport.width - margin * 2)) }
    private var fullHeight: CGFloat {
        PanelContentSizing.height(natural: naturalHeight, manual: resizeFrame?.height ?? preferredSize?.height,
            fallback: min(770, viewport.height - topReserve - 104), minimum: 120,
            maximum: max(0, viewport.height - topReserve - 36))
    }
    private var panelHeight: CGFloat { collapsed ? 56 : fullHeight }
    private var panelFrame: CGRect {
        if let resizeFrame { return resizeFrame }
        let origin = clamp(dragPosition ?? savedOrigin ?? CGPoint(x: viewport.width - panelWidth - margin, y: topReserve + 12))
        return CGRect(x: origin.x, y: origin.y, width: panelWidth, height: panelHeight)
    }
    private var exclusion: CGRect { shown ? panelFrame : .zero }
    private var settledFrame: CGRect {
        CGRect(origin: clamp(savedOrigin ?? CGPoint(x: viewport.width - panelWidth - margin, y: topReserve + 12)), size: CGSize(width: panelWidth, height: panelHeight))
    }
    private var settledExclusion: CGRect { shown ? settledFrame : .zero }
    private var leadingCover: CGFloat {
        shown && !collapsed && settledFrame.midX < viewport.width / 2 ? min(settledFrame.maxX + margin, viewport.width - 120) : 0
    }
    private var trailingCover: CGFloat {
        shown && !collapsed && settledFrame.midX >= viewport.width / 2 ? min(viewport.width - settledFrame.minX + margin, viewport.width - 120) : 0
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Palette.canvas
                Color.clear.preference(key: WorkspaceChromeBoundsPreference.self,
                    value: viewport.width > 0 && viewport.height > 0 ? ["graph-browser.\(memoryID)": settledExclusion.offsetBy(dx: geometry.frame(in: .global).minX, dy: geometry.frame(in: .global).minY)] : [:])
                    .allowsHitTesting(false)
                if viewport.width > 0, viewport.height > 0 {
                    surface(exclusion, leadingCover, trailingCover)
                        .environment(\.graphBrowserSettledFrame, shown ? settledExclusion : nil)
                        .environment(\.graphBrowserControls, GraphBrowserControls(isPresented: shown, toggle: {
                            cancelDrag(); animate { shown.toggle(); if shown { collapsed = false } }
                        }))
                        .overlay(alignment: .topLeading) { browserOverlay }.readingGlassGroup()
                }
            }.onAppear {
                viewport = geometry.size
                if !initialized { restoreMemory(defaultShown: geometry.size.width >= 1050); initialized = true }
            }
            .onChange(of: geometry.size) { old, next in
                cancelDrag(); viewport = next
                if let savedOrigin { self.savedOrigin = clamp(savedOrigin) }
                if old.width >= 1050, next.width < 1050 { animate { shown = false } }
            }
        }.onDisappear { saveMemory(); cancelDrag() }.onExitCommand { cancelDrag() }
            .onChange(of: store.workspaceMemoryRevision) { _, _ in restoreMemory(defaultShown: viewport.width >= 1050) }
            .onChange(of: shown) { _, _ in saveMemory() }
            .onChange(of: collapsed) { _, _ in saveMemory() }
            .onChange(of: savedOrigin) { _, _ in saveMemory() }
            .onChange(of: store.workspaceAICommand) { _, command in
                guard let command, command.name == "panel_present",
                      let args = try? JSONSerialization.jsonObject(with: command.arguments) as? [String: Any], args["panelID"] as? String == memoryID else { return }
                guard dragOrigin == nil, resizeStart == nil else { store.acknowledgeViewCommand(command, status: "busy", message: "节点面板正在拖动。"); return }
                switch args["state"] as? String {
                case "open": animate { shown = true; collapsed = false }
                case "collapse": animate { shown = true; collapsed = true }
                case "close": animate { shown = false }
                default: store.acknowledgeViewCommand(command, status: "unsupported", message: "面板状态无效。"); return
                }
                store.acknowledgeViewCommand(command, message: "节点面板状态已更新。")
            }
    }
    @ViewBuilder private var browserOverlay: some View {
        if shown {
            GraphNodeBrowser(items: items, selectedNodeID: selectedNodeID, height: fullHeight, select: select, open: open,
                             close: { animate { shown = false }; cancelDrag() }, collapsed: collapsed,
                             toggleCollapsed: { cancelDrag(); animate { collapsed.toggle() } }, width: panelWidth,
                             dragEpoch: pointerEpoch, beginDrag: beginDrag, drag: updateDrag, cancelDrag: cancelDrag,
                             resetSize: { preferredSize = nil; saveMemory() })
                .readingPanelSizing(sizingScopeID, combine: { values in
                    values.reduce(0) { $0 + ($1.key == "graph.list" ? min(320, $1.value) : $1.value) }
                }) { value in
                    withAnimation(dragOrigin == nil && resizeStart == nil ? ReadingPanelMotion.sizing(reduce: reduceMotion) : nil) { naturalHeight = value }
                }
                .overlay { if !collapsed {
                    FloatingPanelResizeHandles(title: "节点清单", epoch: pointerEpoch,
                        begin: { resizeStart = panelFrame }, resize: resize, cancel: cancelDrag)
                } }
                // Capture the sizing receiver and resize perimeter together
                // with the glass surface. Preferences from a reparented body
                // cannot reach modifiers left on its original placeholder.
                .workspaceFloatingWindow("graph.node-browser", size: CGSize(width: panelWidth, height: panelHeight), title: "节点清单", icon: "point.3.connected.trianglepath.dotted")
                .position(x: panelFrame.midX, y: panelFrame.midY).transition(.opacity)
        }
    }
    private func resize(_ delta: CGSize, _ direction: FloatingPanelResizeDirection, _ ended: Bool) {
        guard let start = resizeStart else { return }
        let bounds = CGRect(x: margin, y: topReserve + 12,
            width: max(0, viewport.width - margin * 2), height: max(0, viewport.height - topReserve - 12 - margin))
        let frame = FloatingPanelResizeGeometry.resizedFrame(from: start, delta: delta, direction: direction,
            in: bounds, minimum: CGSize(width: 280, height: 180))
        var transaction = Transaction(); transaction.animation = nil
        withTransaction(transaction) {
            if ended {
                preferredSize = frame.size; savedOrigin = frame.origin; resizeStart = nil; resizeFrame = nil
                saveMemory()
            } else { resizeFrame = frame }
        }
    }
    private func clamp(_ origin: CGPoint) -> CGPoint {
        CGPoint(x: min(max(margin, origin.x), max(margin, viewport.width - panelWidth - margin)),
                y: min(max(topReserve + 12, origin.y), max(topReserve + 12, viewport.height - panelHeight - margin)))
    }
    private func beginDrag() { dragOrigin = panelFrame.origin; dragPosition = nil }
    private func updateDrag(_ delta: CGSize, _ ended: Bool) {
        guard let dragOrigin else { return }
        let next = clamp(CGPoint(x: dragOrigin.x + delta.width, y: dragOrigin.y + delta.height))
        var transaction = Transaction(); transaction.animation = nil
        withTransaction(transaction) {
            if ended { savedOrigin = next; self.dragOrigin = nil; dragPosition = nil }
            else { dragPosition = next }
        }
    }
    private func cancelDrag() {
        var transaction = Transaction(); transaction.animation = nil
        withTransaction(transaction) { dragOrigin = nil; dragPosition = nil; resizeStart = nil; resizeFrame = nil; pointerEpoch &+= 1 }
    }
    private func animate(_ action: () -> Void) { withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { action() } }
    private func restoreMemory(defaultShown: Bool) {
        memoryScope = store.workspaceMemoryKey
        cancelDrag()
        let saved = store.workspaceMemory.panels[memoryID]
        preferredSize = saved?.size.flatMap { $0.isValid ? CGSize(width: $0.width, height: $0.height) : nil }
        shown = saved?.isPresented ?? defaultShown; collapsed = saved?.collapsed ?? false
        savedOrigin = saved?.origin.map { clamp(CGPoint(x: $0.x, y: $0.y)) }
    }
    private func saveMemory() {
        guard let memoryScope else { return }
        let saved = WorkspacePanelMemory(origin: savedOrigin.map { WorkspacePoint(x: $0.x, y: $0.y) }, isPresented: shown, collapsed: collapsed, size: preferredSize.map { WorkspaceSize(width: $0.width, height: $0.height) })
        store.updateWorkspaceMemory({ $0.panels[memoryID] = saved }, expectedKey: memoryScope)
    }
}
