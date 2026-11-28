import SwiftUI
import AppKit
import ReadingCore

private struct WorkspaceFloatingLayerEnabled: EnvironmentKey { static let defaultValue = false }
private struct WorkspaceSuppressedFloatingWindows: EnvironmentKey { static let defaultValue: Set<String> = [] }
extension EnvironmentValues {
    fileprivate var workspaceFloatingLayerEnabled: Bool {
        get { self[WorkspaceFloatingLayerEnabled.self] }
        set { self[WorkspaceFloatingLayerEnabled.self] = newValue }
    }
    var workspaceSuppressedFloatingWindows: Set<String> {
        get { self[WorkspaceSuppressedFloatingWindows.self] }
        set { self[WorkspaceSuppressedFloatingWindows.self] = newValue }
    }
}

private struct WorkspaceFloatingSurface: Identifiable {
    let id: String
    let bounds: Anchor<CGRect>
    let visible: Bool
    let avoidsOtherPanels: Bool
    let dockInfo: WorkspaceDockCoordinator.WindowInfo?
    let content: AnyView
}
private struct WorkspaceFloatingSurfaces: PreferenceKey {
    static var defaultValue: [WorkspaceFloatingSurface] = []
    static func reduce(value: inout [WorkspaceFloatingSurface], nextValue: () -> [WorkspaceFloatingSurface]) {
        value.append(contentsOf: nextValue())
    }
}

/// Retain the owner's typography, source context and other environment values,
/// while forwarding the two transient backdrop inputs from the floating layer.
/// An unconditional environment snapshot would otherwise hide a live fusion.
private struct WorkspaceCapturedSurface<Content: View>: View {
    let content: Content
    let captured: EnvironmentValues
    let dock: WorkspaceWindowDockContext?
    @Environment(\.workspaceGlassFusion) private var fusion
    @Environment(\.workspaceSuppressOuterGlass) private var suppressed
    var body: some View {
        content.environment(\.workspaceGlassFusion, fusion)
            .environment(\.workspaceSuppressOuterGlass, suppressed)
            .environment(\.workspaceWindowDock, dock)
            .environment(\.self, captured)
    }
}

/// Publish only the surface, retaining its state owner at the original scope.
/// All panels are rendered once as siblings, so a nested timeline can rise
/// above a companion/progress panel without raising the opaque map below it.
private struct WorkspaceFloatingSurfaceView<Content: View>: View {
    let content: Content
    @Environment(\.self) private var environment
    let id: String
    let size: CGSize
    let visible: Bool
    let avoidsOtherPanels: Bool
    let title: String?
    let icon: String
    @ViewBuilder var body: some View {
        if environment.workspaceFloatingLayerEnabled {
            Color.clear.frame(width: size.width, height: size.height).allowsHitTesting(false).accessibilityHidden(true)
                .anchorPreference(key: WorkspaceFloatingSurfaces.self, value: .bounds) { bounds in
                    let dock = title.flatMap { _ in environment.workspaceDockCoordinator.map { WorkspaceWindowDockContext(id: id, coordinator: $0) } }
                    return [WorkspaceFloatingSurface(id: id, bounds: bounds, visible: visible,
                        avoidsOtherPanels: avoidsOtherPanels,
                        dockInfo: title.map { .init(title: $0, icon: icon) },
                        content: AnyView(WorkspaceCapturedSurface(content: content, captured: environment, dock: dock)))]
                }
        } else { content }
    }
}

extension View {
    func workspaceFloatingWindow(_ id: String, size: CGSize, visible: Bool = true, title: String? = nil, icon: String = "rectangle",
                                 avoidsOtherPanels: Bool = false) -> some View {
        WorkspaceFloatingSurfaceView(content: self, id: id, size: size, visible: visible, avoidsOtherPanels: avoidsOtherPanels,
            title: title, icon: icon)
    }
    func workspaceFloatingLayer(active: Bool = true, dock: WorkspaceDockCoordinator, avoiding chrome: [CGRect] = [],
                                suppressing windows: Set<String> = []) -> some View {
        environment(\.workspaceFloatingLayerEnabled, true)
            .environment(\.workspaceSuppressedFloatingWindows, windows)
            .environment(\.workspaceDockCoordinator, dock)
            .environment(\.workspaceDockedWindowIDs, Set(dock.attachments.keys))
            .overlayPreferenceValue(WorkspaceFloatingSurfaces.self) { surfaces in
                WorkspaceFloatingLayer(surfaces: surfaces, active: active, dock: dock, chrome: chrome, suppressedWindows: windows)
            }
    }
}

private struct WorkspaceFloatingLayer: View {
    let surfaces: [WorkspaceFloatingSurface]
    let active: Bool
    @ObservedObject var dock: WorkspaceDockCoordinator
    let chrome: [CGRect]
    let suppressedWindows: Set<String>
    @EnvironmentObject private var store: AppStore
    @State private var order = FloatingWindowOrder()
    private var unique: [WorkspaceFloatingSurface] {
        var seen = Set<String>()
        return surfaces.filter { seen.insert($0.id).inserted }
    }
    private func resolvedFrames(_ surfaces: [WorkspaceFloatingSurface], in geometry: GeometryProxy, chrome: [CGRect]) -> [String: CGRect] {
        let initial = Dictionary(uniqueKeysWithValues: surfaces.map { ($0.id, geometry[$0.bounds]) })
        let avoiders = surfaces.filter { $0.avoidsOtherPanels && $0.visible && dock.attachments[$0.id] == nil && !suppressedWindows.contains($0.id) }
        guard !avoiders.isEmpty else { return initial }
        let panels = surfaces.filter { !$0.avoidsOtherPanels && $0.visible && dock.attachments[$0.id] == nil && !suppressedWindows.contains($0.id) }
        let area = CGRect(origin: .zero, size: geometry.size).insetBy(dx: 20, dy: 18)
        let obstacles = chrome + panels.compactMap { initial[$0.id] }
        var resolved = initial
        for surface in avoiders {
            guard let frame = initial[surface.id] else { continue }
            resolved[surface.id] = FloatingChromeGeometry.place(size: frame.size, preferredOrigin: frame.origin,
                within: area, avoiding: obstacles) ?? frame
        }
        return resolved
    }
    var body: some View {
        GeometryReader { geometry in
            let values = unique
            let presented = values.filter { $0.visible || dock.attachments[$0.id] != nil }
            let origin = geometry.frame(in: .global).origin
            let obstacles = chrome.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
            let frames = resolvedFrames(presented, in: geometry, chrome: obstacles)
            let infos = Dictionary(uniqueKeysWithValues: presented.compactMap { surface in surface.dockInfo.map { (surface.id, $0) } })
            let attachments = dock.attachments.filter { frames[$0.key] != nil && infos[$0.key] != nil }
            let strips = FloatingEdgeDock.frames(attachments, viewport: geometry.size, avoiding: obstacles)
            let hitFrames = frames.merging(strips.mapValues { $0.insetBy(dx: -10, dy: -10) }) { _, handle in handle }
                .filter { !suppressedWindows.contains($0.key) }
            ZStack(alignment: .topLeading) {
                ForEach(values) { surface in
                    let suppressed = suppressedWindows.contains(surface.id)
                    let frame = frames[surface.id] ?? geometry[surface.bounds]
                    let preview = dock.preview.flatMap { $0.id == surface.id ? $0 : nil }
                    let previewStrip = preview.flatMap { FloatingEdgeDock.frames([$0.id: $0.contact.attachment], viewport: geometry.size, avoiding: obstacles)[$0.id] }
                    let fusion = preview.flatMap { preview in previewStrip.map {
                        WorkspaceGlassFusion(surface: frame, strip: $0, viewport: geometry.size, edge: preview.contact.attachment.edge, strength: preview.contact.strength)
                    } }
                    ZStack(alignment: .topLeading) {
                        WorkspaceDockedSurface(content: surface.content, frame: frame, target: strips[surface.id], viewport: geometry.size, visible: surface.visible && !suppressed, active: active && !suppressed, fusion: fusion)
                        if !suppressed, let strip = strips[surface.id], let attachment = attachments[surface.id], let info = surface.dockInfo {
                            WorkspaceEdgeHandle(id: surface.id, info: info, edge: attachment.edge) {
                                _ = dock.restore(surface.id); order.activate(surface.id)
                            }.frame(width: strip.width + 20, height: strip.height + 20)
                                .position(x: strip.midX, y: strip.midY).transition(.opacity)
                        }
                    }.zIndex(Double(order.rank(surface.id)))
                }
            }.frame(width: geometry.size.width, height: geometry.size.height)
                .background {
                    WorkspaceFloatingActivation(frames: hitFrames, order: order, active: active, dock: dock) { id in
                        order.activate(id)
                    }.allowsHitTesting(false).accessibilityHidden(true)
                }
                .opacity(active ? 1 : 0).allowsHitTesting(active)
                .onChange(of: values.filter(\.visible).map(\.id), initial: true) { _, ids in order.reconcile(ids) }
                .onChange(of: dock.activation) { _, request in
                    guard active, let request else { return }
                    order.reconcile(values.filter(\.visible).map(\.id))
                    order.activate(request.windowID)
                }
                .onAppear { dock.active = active; dock.bind(store); dock.register(frames: frames, infos: infos, viewport: geometry.size) }
                .onChange(of: frames) { _, value in dock.register(frames: value, infos: infos, viewport: geometry.size) }
                .onChange(of: infos) { _, value in dock.register(frames: frames, infos: value, viewport: geometry.size) }
                .onChange(of: geometry.size) { _, value in dock.cancelDrag(); dock.register(frames: frames, infos: infos, viewport: value) }
                .onChange(of: Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0.visible) })) { old, next in
                    // Initial mounting can briefly be hidden while its owner
                    // restores presentation memory. Only an actual open-to-
                    // closed transition is a request to discard a saved dock.
                    dock.hide(old.filter { $0.value && next[$0.key] == false }.map(\.key))
                }
                .onChange(of: active) { _, value in dock.active = value; if !value { dock.cancelDrag() } }
                .onChange(of: store.workspaceMemoryKey) { _, _ in dock.bind(store) }
                .onChange(of: store.workspaceMemoryRevision) { _, _ in dock.bind(store, reload: true) }
        }
    }
}

/// Observe the native mouse-down without consuming it. New controls receive
/// their normal event first. If activation only hit another panel's blank area,
/// stop editing the old, now covered input instead of typing behind that panel.
/// Only one monitor exists per workspace, not one per panel.
private struct WorkspaceFloatingActivation: NSViewRepresentable {
    let frames: [String: CGRect]
    let order: FloatingWindowOrder
    let active: Bool
    let dock: WorkspaceDockCoordinator
    var activate: (String) -> Void
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.frames = frames; view.order = order; view.active = active; view.activate = activate
        view.dock = dock; dock.window = view.window
    }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stop() }
    final class Surface: NSView {
        var frames: [String: CGRect] = [:]
        var order = FloatingWindowOrder()
        var active = false
        weak var dock: WorkspaceDockCoordinator?
        var activate: ((String) -> Void)?
        private var monitor: Any?
        private var activationRevision: UInt64 = 0
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); stop()
            dock?.window = window
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, self.active, let window = self.window, event.window === window,
                      window.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor,
                      let id = self.order.frontmost(at: self.convert(event.locationInWindow, from: nil), frames: self.frames) else { return event }
                self.activationRevision &+= 1
                let revision = self.activationRevision
                let changesPanel = self.order.ids.last != id
                let oldResponder = window.firstResponder
                let oldDelegate = (oldResponder as? NSTextView)?.delegate
                self.activate?(id)
                if changesPanel, let oldResponder, oldResponder !== window.contentView {
                    DispatchQueue.main.async { [weak self, weak window, weak oldResponder, weak oldDelegate] in
                        guard let self, self.active, self.activationRevision == revision,
                              let window, window.isKeyWindow, window.attachedSheet == nil,
                              let oldResponder, window.firstResponder === oldResponder else { return }
                        if let editor = oldResponder as? NSTextView, editor.delegate !== oldDelegate { return }
                        // AppKit can reuse one field editor for a newly clicked
                        // text field; its changed delegate must keep that focus.
                        // A SwiftUI hosting view may refuse first-responder
                        // status. AppKit's nil target safely resigns editing.
                        window.makeFirstResponder(nil)
                    }
                }
                return event
            }
        }
        func stop() { activationRevision &+= 1; if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
