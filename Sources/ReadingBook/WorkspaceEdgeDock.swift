import SwiftUI
import AppKit
import ReadingCore

private struct WorkspaceDockCoordinatorKey: EnvironmentKey { static let defaultValue: WorkspaceDockCoordinator? = nil }
private struct WorkspaceDockContextKey: EnvironmentKey { static let defaultValue: WorkspaceWindowDockContext? = nil }
private struct WorkspaceDockedIDsKey: EnvironmentKey { static let defaultValue: Set<String> = [] }
extension EnvironmentValues {
    var workspaceDockCoordinator: WorkspaceDockCoordinator? {
        get { self[WorkspaceDockCoordinatorKey.self] }
        set { self[WorkspaceDockCoordinatorKey.self] = newValue }
    }
    var workspaceWindowDock: WorkspaceWindowDockContext? {
        get { self[WorkspaceDockContextKey.self] }
        set { self[WorkspaceDockContextKey.self] = newValue }
    }
    var workspaceDockedWindowIDs: Set<String> {
        get { self[WorkspaceDockedIDsKey.self] }
        set { self[WorkspaceDockedIDsKey.self] = newValue }
    }
}

struct WorkspaceWindowDockContext {
    let id: String
    let coordinator: WorkspaceDockCoordinator
    @MainActor func activate() { coordinator.activate(id) }
    @MainActor func minimize() -> Bool { coordinator.minimize(id) }
    @MainActor func beginDrag() { coordinator.beginDrag(id) }
    @MainActor func drag(_ delta: CGSize, ended: Bool) { coordinator.drag(id, delta: delta, ended: ended) }
    @MainActor func cancelDrag() { coordinator.cancelDrag(id) }
}

/// One coordinator per workspace. It saves only edge preferences on completed
/// interactions; a docked surface stays mounted and never cancels a model task.
@MainActor final class WorkspaceDockCoordinator: ObservableObject {
    struct Activation: Equatable { let id = UUID(); let windowID: String }
    @Published private(set) var activation: Activation?
    struct WindowInfo: Equatable { let title: String; let icon: String }
    struct Preview: Equatable { let id: String; let contact: FloatingEdgeDock.Contact; let frame: CGRect }
    @Published private(set) var attachments: [String: FloatingEdgeAttachment] = [:]
    @Published private(set) var preview: Preview?
    private var loaded = Set<String>()
    private var frames: [String: CGRect] = [:]
    private var infos: [String: WindowInfo] = [:]
    private var viewport: CGSize = .zero
    private var start: (id: String, frame: CGRect)?
    private var scope: String?
    private weak var store: AppStore?
    weak var window: NSWindow?
    var active = true

    func bind(_ store: AppStore, reload: Bool = false) {
        self.store = store
        guard reload || scope != store.workspaceMemoryKey else { return }
        scope = store.workspaceMemoryKey; loaded = []; start = nil; preview = nil; attachments = [:]
        loadNewWindows()
    }
    func register(frames: [String: CGRect], infos: [String: WindowInfo], viewport: CGSize) {
        self.frames = frames; self.infos = infos; self.viewport = viewport
        loadNewWindows()
    }
    func frame(for id: String) -> CGRect? { frames[id] }
    private func loadNewWindows() {
        guard let store else { return }
        var next = attachments
        // The companion can be conditionally mounted. Its saved edge preference
        // must be available before the parent decides whether to mount it.
        for id in Set(infos.keys).union(["panel.reader.companion"]) where !loaded.contains(id) {
            loaded.insert(id)
            if let value = FloatingEdgeDockMemory.attachment(id, in: store.workspaceMemory) { next[id] = value }
        }
        if next != attachments { attachments = next }
    }
    private func persist(_ id: String) {
        guard let store, let scope else { return }
        let value = attachments[id]
        store.updateWorkspaceMemory({ FloatingEdgeDockMemory.save(value, windowID: id, in: &$0) }, expectedKey: scope)
    }
    @discardableResult func minimize(_ id: String) -> Bool {
        guard active, infos[id] != nil, let frame = frames[id],
              let value = FloatingEdgeDock.nearest(frame: frame, viewport: viewport) else { return false }
        start = nil; preview = nil; window?.makeFirstResponder(nil)
        attachments[id] = value; persist(id); return true
    }
    @discardableResult func restore(_ id: String) -> Bool {
        guard attachments[id] != nil else { return false }
        attachments[id] = nil; persist(id); return true
    }
    func activate(_ id: String) { guard active else { return }; activation = Activation(windowID: id) }
    func hide(_ ids: [String]) {
        for id in ids where attachments[id] != nil { _ = restore(id) }
    }
    func beginDrag(_ id: String) {
        guard active, infos[id] != nil, attachments[id] == nil, let frame = frames[id] else { return }
        start = (id, frame); preview = nil
    }
    func drag(_ id: String, delta: CGSize, ended: Bool) {
        guard active, let start, start.id == id else { return }
        let proposed = start.frame.offsetBy(dx: delta.width, dy: delta.height)
        let contact = FloatingEdgeDock.contact(frame: proposed, viewport: viewport,
            previous: preview?.id == id ? preview?.contact.attachment.edge : nil)
        if ended {
            self.start = nil; preview = nil
            if let contact { attachments[id] = contact.attachment; window?.makeFirstResponder(nil); persist(id) }
        } else {
            let next = contact.map { Preview(id: id, contact: $0, frame: proposed) }
            if preview != next { preview = next }
        }
    }
    func cancelDrag(_ id: String? = nil) {
        guard id == nil || start?.id == id else { return }
        start = nil; preview = nil
    }
}

struct WorkspaceWindowMinimizeButton: View {
    let title: String
    var fallback: () -> Void
    @Environment(\.workspaceWindowDock) private var dock
    var body: some View {
        Button { if dock?.minimize() != true { fallback() } } label: {
            Image(systemName: "minus").frame(width: 36, height: 36).contentShape(Rectangle())
        }.buttonStyle(ReadingQuietButtonStyle())
            .help("将\(title)收进边缘玻璃条；点击玻璃条恢复，内容和草稿保留")
            .accessibilityLabel("收起\(title)到边缘").accessibilityIdentifier("workspace-minimize")
    }
}

/// A thin visible edge with a larger transparent click target. Hover never
/// opens it; motion is confined to this small material, not the map canvas.
struct WorkspaceEdgeHandle: View {
    let id: String
    let info: WorkspaceDockCoordinator.WindowInfo
    let edge: FloatingWindowEdge
    var restore: () -> Void
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var hovered = false
    private var shape: UnevenRoundedRectangle {
        .init(topLeadingRadius: edge == .left || edge == .top ? 0 : 5,
              bottomLeadingRadius: edge == .left || edge == .bottom ? 0 : 5,
              bottomTrailingRadius: edge == .right || edge == .bottom ? 0 : 5,
              topTrailingRadius: edge == .right || edge == .top ? 0 : 5, style: .continuous)
    }
    var body: some View {
        Button(action: restore) {
            // The morph owns the material even after it has settled. This
            // control adds only hover feedback, so the strip cannot darken at
            // the handoff from animation to its clickable resting state.
            Color.clear
                .overlay(shape.strokeBorder(Palette.accent.opacity(hovered ? 0.5 : 0), lineWidth: 1))
                .padding(10)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
            .help("\(info.title) · 点击恢复窗口；拖动窗口标题可换到另一边")
            .accessibilityLabel("恢复\(info.title)").accessibilityIdentifier("workspace-edge-" + id)
    }
}

/// One silhouette and one glass sampling region. The union removes internal
/// borders at both joins; no independently colored material covers the panel.
struct WorkspaceGlassFusion {
    let surface: CGRect
    let strip: CGRect
    let viewport: CGSize
    let edge: FloatingWindowEdge
    let strength: Double
    var edgeExpansion: CGFloat? = nil
    static func expansion(for surface: CGRect, edge: FloatingWindowEdge) -> CGFloat {
        min(28, max(12, (edge.isVertical ? surface.height : surface.width) * 0.06))
    }
    func contour(radius: CGFloat) -> (bounds: CGRect, path: Path) {
        // The workspace edge receives the entire side, with a slightly wider
        // lip, rather than a narrow rod attached to the middle of the card.
        var neck = FloatingEdgeFusion.neck(surface: surface, strip: strip, edge: edge, viewport: viewport, strength: strength, approachGap: 0)
        if var value = neck {
            let overhang = max(0, edgeExpansion ?? Self.expansion(for: surface, edge: edge))
            if edge.isVertical {
                value.edgeStart.y = max(0, value.edgeStart.y - overhang)
                value.edgeEnd.y = min(viewport.height, value.edgeEnd.y + overhang)
                value.control1 = CGPoint(x: value.edgeStart.x, y: value.edgeStart.y + max(0, value.joinStart.y - value.edgeStart.y) * 0.85)
                value.control2 = CGPoint(x: value.edgeStart.x + (value.joinStart.x - value.edgeStart.x) * 0.35, y: value.joinStart.y)
                value.control3 = CGPoint(x: value.edgeEnd.x + (value.joinEnd.x - value.edgeEnd.x) * 0.35, y: value.joinEnd.y)
                value.control4 = CGPoint(x: value.edgeEnd.x, y: value.edgeEnd.y - max(0, value.edgeEnd.y - value.joinEnd.y) * 0.85)
            } else {
                value.edgeStart.x = max(0, value.edgeStart.x - overhang)
                value.edgeEnd.x = min(viewport.width, value.edgeEnd.x + overhang)
                value.control1 = CGPoint(x: value.edgeStart.x + max(0, value.joinStart.x - value.edgeStart.x) * 0.85, y: value.edgeStart.y)
                value.control2 = CGPoint(x: value.joinStart.x, y: value.edgeStart.y + (value.joinStart.y - value.edgeStart.y) * 0.35)
                value.control3 = CGPoint(x: value.joinEnd.x, y: value.edgeEnd.y + (value.joinEnd.y - value.edgeEnd.y) * 0.35)
                value.control4 = CGPoint(x: value.edgeEnd.x - max(0, value.edgeEnd.x - value.joinEnd.x) * 0.85, y: value.edgeEnd.y)
            }
            neck = value
        }
        // The resting handle is a destination, not a second visible patch.
        // During approach only the actual contact span touches the edge; it
        // grows to the whole side, then shortens with the collapsing surface.
        let contactStrip = neck.map { value in
            edge.isVertical
                ? CGRect(x: strip.minX, y: min(value.edgeStart.y, value.edgeEnd.y), width: strip.width,
                         height: abs(value.edgeEnd.y - value.edgeStart.y))
                : CGRect(x: min(value.edgeStart.x, value.edgeEnd.x), y: strip.minY,
                         width: abs(value.edgeEnd.x - value.edgeStart.x), height: strip.height)
        } ?? strip
        let bounds = surface.union(neck?.bounds ?? surface).union(contactStrip)
        func p(_ point: CGPoint) -> CGPoint { .init(x: point.x - bounds.minX, y: point.y - bounds.minY) }
        var shape = RoundedRectangle(cornerRadius: min(radius, min(surface.width, surface.height) / 2), style: .continuous)
            .path(in: surface.offsetBy(dx: -bounds.minX, dy: -bounds.minY))
        if let neck {
            let bridge = Path { path in
                path.move(to: p(neck.edgeStart))
                path.addCurve(to: p(neck.joinStart), control1: p(neck.control1), control2: p(neck.control2))
                path.addLine(to: p(neck.joinEnd))
                path.addCurve(to: p(neck.edgeEnd), control1: p(neck.control3), control2: p(neck.control4))
                path.closeSubpath()
            }
            shape = shape.union(bridge)
        }
        shape = shape.union(Path(roundedRect: contactStrip.offsetBy(dx: -bounds.minX, dy: -bounds.minY), cornerRadius: 4))
        return (bounds, shape)
    }
}

/// Animate geometry only. The content remains mounted at its original size,
/// and its native controls never inherit the surface animation.
private struct WorkspaceDockMorph: AnimatableModifier {
    var progress: Double
    let source: CGRect
    let target: CGRect
    let viewport: CGSize
    let visible: Bool
    let active: Bool
    let fusion: WorkspaceGlassFusion?
    var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let t = min(1, max(0, progress))
        let edge = FloatingEdgeDock.nearest(frame: target, viewport: viewport)?.edge ?? .right
        let rect = FloatingEdgeDockMotion.frame(source: source, target: target, edge: edge, viewport: viewport, progress: t)
        let transitioning = t > 0.0001
        let shortening = min(1, max(0, (t - 0.66) / 0.34))
        let movingFusion = FloatingEdgeDockMotion.gap(rect, edge: edge, viewport: viewport) <= 40
            ? WorkspaceGlassFusion(surface: rect, strip: target, viewport: viewport, edge: edge, strength: t,
                                   edgeExpansion: WorkspaceGlassFusion.expansion(for: source, edge: edge) * (1 - shortening)) : nil
        ZStack(alignment: .topLeading) {
            if transitioning {
                Color.clear.frame(width: rect.width, height: rect.height)
                    .readingGlass(radius: 24, prominent: true)
                    .environment(\.workspaceGlassFusion, movingFusion)
                    .position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            content.frame(width: source.width, height: source.height)
                .environment(\.workspaceGlassFusion, transitioning ? nil : fusion)
                .environment(\.workspaceSuppressOuterGlass, transitioning)
                .transaction { $0.animation = nil }
                .scaleEffect(x: source.width > 0 ? rect.width / source.width : 1,
                             y: source.height > 0 ? rect.height / source.height : 1)
                .opacity(max(0, 1 - t / 0.55))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(progress == 0 && visible && active)
                .accessibilityHidden(progress != 0 || !visible || !active)
        }.frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
            .opacity(visible ? 1 : 0)
    }
}
struct WorkspaceDockedSurface: View {
    let content: AnyView
    let frame: CGRect
    let target: CGRect?
    let viewport: CGSize
    let visible: Bool
    let active: Bool
    var fusion: WorkspaceGlassFusion? = nil
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var progress: Double = 0
    @State private var lastTarget: CGRect?
    var body: some View {
        content.modifier(WorkspaceDockMorph(progress: progress, source: frame, target: target ?? lastTarget ?? frame,
                                           viewport: viewport, visible: visible, active: active, fusion: fusion))
            .onAppear { lastTarget = target; progress = target == nil ? 0 : 1 }
            .onChange(of: target) { old, next in
                if let next { lastTarget = next } else if let old { lastTarget = old }
                withAnimation(reduceMotion ? .easeOut(duration: 0.1) : .spring(duration: 0.46, bounce: 0.025)) {
                    progress = next == nil ? 0 : 1
                }
            }
    }
}
