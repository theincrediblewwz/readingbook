import SwiftUI
import ReadingCore

private struct ReaderPanelActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Hiding a mounted panel preserves its editors and scopes, but must not
    /// authorize source preparation or an automatic background request.
    var isReaderPanelActive: Bool {
        get { self[ReaderPanelActiveKey.self] }
        set { self[ReaderPanelActiveKey.self] = newValue }
    }
}

/// Only the title handle drags. The original PDF keeps its own scroll and selection.
struct ReaderFloatingPanel<Content: View>: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.readingReduceMotion) private var reduceMotion
    @Environment(\.workspaceDockedWindowIDs) private var dockedWindows
    @Environment(\.workspaceSuppressedFloatingWindows) private var suppressedWindows
    @Environment(\.workspaceDockCoordinator) private var dockCoordinator
    let title: String
    let icon: String
    var width: CGFloat = 410
    var height: CGFloat = 520
    var minimumWidth: CGFloat = 240
    var trailing = true
    @Binding var isPresented: Bool
    var viewport: CGSize
    var memoryIDOverride: String? = nil
    var bottomReserve: CGFloat = 88
    var avoidRects: [CGRect] = []
    var restoreNearTop = false
    var elevated = false
    var showsRestoreButton = true
    var unifiedDismiss = false
    var resizable = false
    var showsCompanionTabs = false
    var onExpansionChange: (Bool) -> Void = { _ in }
    var onFrameChange: (CGRect) -> Void = { _ in }
    @ViewBuilder var content: () -> Content
    @State private var collapsed = false
    @State private var hasOpened = false
    @State private var savedOrigin: CGPoint?
    @State private var initialOrigin: CGPoint?
    @State private var dragStart: CGPoint?
    @State private var dragOrigin: CGPoint?
    @State private var dragHeight: CGFloat?
    @State private var epoch = 0
    @State private var memoryScope: String?
    @State private var initialPresented: Bool?
    @State private var transientPresentation: PanelPresentation?
    @State private var lastReportedFrame: CGRect?
    @State private var preferredSize: CGSize?
    @State private var resizeStart: CGRect?
    @State private var resizeFrame: CGRect?
    @State private var resizePreferredStart: CGSize?
    @State private var expandedReading = false
    @State private var beforeExpansionSize: CGSize?
    @State private var beforeExpansionOrigin: CGPoint?
    @State private var intrinsicContentWidth: CGFloat = 0
    @State private var naturalContentHeight: CGFloat?
    private struct PanelPresentation: Equatable { var presented: Bool; var collapsed: Bool }
    private var memoryID: String { memoryIDOverride ?? (trailing ? "reader.companion" : "reader.outline") }

    private var effectiveMinimumWidth: CGFloat {
        max(max(resizable ? 320 : 240, minimumWidth), intrinsicContentWidth)
    }
    private var panelWidth: CGFloat {
        min(max(resizeFrame?.width ?? preferredSize?.width ?? width, effectiveMinimumWidth), max(0, viewport.width - 48))
    }
    private var headerHeight: CGFloat { ReadingLayout.panelHeaderHeight }
    private var wantedHeight: CGFloat {
        PanelContentSizing.height(natural: collapsed ? headerHeight : naturalContentHeight.map { $0 + headerHeight },
            manual: collapsed ? nil : preferredSize?.height, fallback: collapsed ? headerHeight : height,
            minimum: headerHeight, maximum: max(0, viewport.height - 88 - bottomReserve))
    }
    private var panelHeight: CGFloat { presentationPlacement().height }
    private var origin: CGPoint { presentationPlacement().origin }
    private struct PanelPlacement { var origin: CGPoint; var height: CGFloat }
    private func clamp(_ point: CGPoint, height: CGFloat) -> CGPoint {
        CGPoint(x: min(max(24, point.x), max(24, viewport.width - panelWidth - 24)),
                y: min(max(88, point.y), max(88, viewport.height - height - bottomReserve)))
    }
    /// Avoid other surfaces only when this panel first appears. A remembered
    /// or manually chosen position is independent of every other window.
    private func presentationPlacement() -> PanelPlacement {
        if let resizeFrame { return PanelPlacement(origin: resizeFrame.origin, height: resizeFrame.height) }
        if let dragOrigin { return PanelPlacement(origin: dragOrigin, height: dragHeight ?? wantedHeight) }
        if let retained = savedOrigin ?? initialOrigin {
            return PanelPlacement(origin: clamp(retained, height: wantedHeight), height: wantedHeight)
        }
        let proposed = savedOrigin ?? CGPoint(x: trailing ? viewport.width - panelWidth - 24 : 24, y: 100)
        let start = clamp(proposed, height: wantedHeight)
        let obstacles = avoidRects.filter {
            !$0.isEmpty && !$0.isNull && $0.minX.isFinite && $0.maxX.isFinite && $0.minY.isFinite && $0.maxY.isFinite
        }.map { $0.insetBy(dx: -8, dy: -8) }
        func overlap(_ placement: PanelPlacement) -> CGFloat {
            let frame = CGRect(origin: placement.origin, size: CGSize(width: panelWidth, height: placement.height))
            return obstacles.reduce(0) { total, obstacle in
                let intersection = frame.intersection(obstacle)
                return total + (intersection.isNull ? 0 : intersection.width * intersection.height)
            }
        }
        func distance(_ point: CGPoint) -> CGFloat { let dx = point.x - start.x, dy = point.y - start.y; return dx * dx + dy * dy }
        let initial = PanelPlacement(origin: start, height: wantedHeight)
        guard overlap(initial) > 0 else { return initial }
        var candidates = [start, CGPoint(x: 24, y: 88), CGPoint(x: viewport.width - panelWidth - 24, y: 88),
                          CGPoint(x: 24, y: viewport.height - wantedHeight - bottomReserve),
                          CGPoint(x: viewport.width - panelWidth - 24, y: viewport.height - wantedHeight - bottomReserve)]
        for obstacle in obstacles {
            candidates += [CGPoint(x: obstacle.minX - panelWidth, y: start.y), CGPoint(x: obstacle.maxX, y: start.y),
                           CGPoint(x: start.x, y: obstacle.minY - wantedHeight), CGPoint(x: start.x, y: obstacle.maxY)]
        }
        let full = candidates.map { PanelPlacement(origin: clamp($0, height: wantedHeight), height: wantedHeight) }
        if let clear = full.filter({ overlap($0) == 0 }).min(by: { distance($0.origin) < distance($1.origin) }) { return clear }

        // Overlapping windows are preferable to silently shrinking an editor
        // because another window opened. Keep the title reachable and movable.
        return full.min { lhs, rhs in
            let a = overlap(lhs), b = overlap(rhs)
            return a == b ? distance(lhs.origin) < distance(rhs.origin) : a < b
        } ?? PanelPlacement(origin: start, height: headerHeight)
    }
    private var restoreButtonPosition: CGPoint {
        let preferred = CGPoint(x: trailing ? viewport.width - 90 : 90,
                                y: trailing && !restoreNearTop ? viewport.height - bottomReserve - 26 : 128)
        func fit(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(max(114, point.x), max(114, viewport.width - 114)),
                    y: min(max(110, point.y), max(110, viewport.height - bottomReserve - 22)))
        }
        let points = [preferred, CGPoint(x: 114, y: 110), CGPoint(x: viewport.width - 114, y: 110),
                      CGPoint(x: 114, y: viewport.height - bottomReserve - 22),
                      CGPoint(x: viewport.width - 114, y: viewport.height - bottomReserve - 22)].map(fit)
        func overlap(_ point: CGPoint) -> CGFloat {
            let frame = CGRect(x: point.x - 90, y: point.y - 22, width: 180, height: 44)
            return avoidRects.filter { !$0.isEmpty && !$0.isNull }.reduce(0) { total, obstacle in
                let intersection = frame.intersection(obstacle.insetBy(dx: -8, dy: -8))
                return total + (intersection.isNull ? 0 : intersection.width * intersection.height)
            }
        }
        func distance(_ point: CGPoint) -> CGFloat { let dx = point.x - preferred.x, dy = point.y - preferred.y; return dx * dx + dy * dy }
        return points.min { lhs, rhs in
            let a = overlap(lhs), b = overlap(rhs)
            return a == b ? distance(lhs) < distance(rhs) : a < b
        } ?? fit(preferred)
    }
    /// The host can establish one-way avoidance priorities. Publish only the
    /// settled frame, never the pointer's intermediate positions.
    private func reportStableFrame() {
        guard dragOrigin == nil && dragStart == nil && resizeStart == nil else { return }
        let frame: CGRect
        if dockedWindows.contains("panel." + memoryID) { frame = .zero }
        else if isPresented {
            let placement = presentationPlacement()
            if savedOrigin == nil && initialOrigin == nil { initialOrigin = placement.origin }
            frame = CGRect(origin: placement.origin, size: CGSize(width: panelWidth, height: placement.height))
        } else if hasOpened && showsRestoreButton {
            let center = restoreButtonPosition
            frame = CGRect(x: center.x - 90, y: center.y - 22, width: 180, height: 44)
        } else { frame = .zero }
        guard lastReportedFrame != frame else { return }
        lastReportedFrame = frame; onFrameChange(frame)
    }
    private var sizingScopeID: String { (store.workspaceMemoryKey ?? "unbound") + "|reader." + memoryID }
    private func measureContentHeight(_ value: CGFloat) {
        guard PanelContentSizing.changed(from: naturalContentHeight, to: value) else { return }
        withAnimation(dragStart == nil && resizeStart == nil ? ReadingPanelMotion.sizing(reduce: reduceMotion) : nil) {
            naturalContentHeight = value
        }
        reportStableFrame()
    }
    private var panelHeader: some View {
        HStack(spacing: 8) {
            Label(title, systemImage: icon).font(.system(size: ReadingLayout.panelTitleSize, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                .overlay {
                    FloatingPanelPointerInput(epoch: epoch, docksWindow: true, begin: {
                        transientPresentation = nil
                        let placement = presentationPlacement(); dragStart = placement.origin; dragOrigin = placement.origin; dragHeight = placement.height
                    }, drag: { delta, finished in
                        let start = dragStart ?? origin
                        dragOrigin = clamp(CGPoint(x: start.x + delta.width, y: start.y + delta.height), height: dragHeight ?? wantedHeight)
                        if finished { savedOrigin = dragOrigin; dragStart = nil; dragOrigin = nil; dragHeight = nil; reportStableFrame() }
                    }, cancel: { dragStart = nil; dragOrigin = nil; dragHeight = nil; reportStableFrame() }).accessibilityHidden(true)
                }
                .contextMenu {
                    if resizable { Button("按内容调整大小") {
                        cancelPointerInteraction(); preferredSize = nil; expandedReading = false
                        saveMemory(); reportStableFrame()
                    } }
                }
                .help("拖动标题移动\(title)面板").accessibilityLabel(title).accessibilityHint("拖动标题可移动面板；右侧可收起或关闭")
            if showsCompanionTabs {
                ReaderAIPanelTabs().fixedSize(horizontal: true, vertical: false)
                Button { NotificationCenter.default.post(name: Notification.Name("ReadingBookExpandCompanion"), object: nil) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 12)).frame(width: ReadingCompanionToolbarMetrics.compactHeaderControlWidth, height: 32)
                }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(.secondary)
                    .help("放大或还原伴读与对话窗口").accessibilityLabel("放大或还原伴读与对话窗口")
            }
            if unifiedDismiss {
                WorkspaceWindowMinimizeButton(title: title) {
                    transientPresentation = nil
                    if collapsed { collapsed = false } else { isPresented = false }
                }
            } else {
                if collapsed {
                    Button { transientPresentation = nil; collapsed = false } label: { Image(systemName: "plus") }
                        .buttonStyle(ReadingToolbarButtonStyle()).help("展开\(title)")
                } else {
                    WorkspaceWindowMinimizeButton(title: title) { transientPresentation = nil; collapsed = true }
                }
                Button { transientPresentation = nil; isPresented = false } label: { Image(systemName: "xmark") }.buttonStyle(ReadingToolbarButtonStyle()).help("关闭\(title)")
            }
        }.padding(.leading, 16).padding(.trailing, resizable ? 16 : 8).frame(height: headerHeight).layoutPriority(1)
    }
    var body: some View {
        ZStack(alignment: .topLeading) {
                // Keep the panel's contents mounted while collapsed or closed.
                // Frozen input scopes and unsaved adjustment fields survive a
                // temporary hide; hidden surfaces never receive pointer input.
                VStack(spacing: 0) {
                    panelHeader
                    content()
                        // Native text layout uses its settled proposal. Local
                        // controls may still opt into their own animations.
                        .transaction { $0.animation = nil }
                        .environment(\.isReaderPanelActive, isPresented && !collapsed && !dockedWindows.contains("panel." + memoryID)
                            && !suppressedWindows.contains("panel." + memoryID))
                        .frame(maxWidth: .infinity).frame(minHeight: 0, maxHeight: collapsed ? 0 : .infinity)
                        .opacity(collapsed ? 0 : 1).clipped().allowsHitTesting(!collapsed).disabled(collapsed || !isPresented).accessibilityHidden(collapsed || panelHeight <= headerHeight)
                }.frame(width: panelWidth, height: panelHeight)
                    .readingPanelSizing(sizingScopeID, changed: measureContentHeight)
                    .readingGlass(radius: 24, prominent: true, highlighted: elevated)
                    .overlay {
                        if resizable && !collapsed { resizeHandles }
                    }
                    .onPreferenceChange(ReaderPanelIntrinsicWidthPreference.self, perform: measureIntrinsicWidth)
                    .workspaceFloatingWindow("panel." + memoryID, size: CGSize(width: panelWidth, height: panelHeight), visible: isPresented, title: title, icon: icon)
                    .position(x: origin.x + panelWidth / 2, y: origin.y + panelHeight / 2)
                    .animation(ReadingMotion.animation(reduce: reduceMotion)) { surface in
                        surface.opacity(isPresented ? 1 : 0)
                            .scaleEffect(isPresented || reduceMotion ? 1 : 0.97, anchor: trailing ? .topTrailing : .topLeading)
                    }
                    .allowsHitTesting(isPresented).accessibilityHidden(!isPresented)
            if !isPresented && hasOpened && showsRestoreButton {
                Button { transientPresentation = nil; collapsed = false; isPresented = true } label: { Label(title, systemImage: icon).lineLimit(1).frame(maxWidth: 140) }
                    .buttonStyle(ReadingToolbarButtonStyle()).readingGlass(radius: 18)
                    .position(restoreButtonPosition)
                    .transition(.opacity)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                GeometryReader { geometry in
                    let offset = geometry.frame(in: .global).origin
                    let frame = lastReportedFrame ?? .zero
                    Color.clear.preference(key: WorkspaceChromeBoundsPreference.self,
                        value: frame.isEmpty ? [:] : ["panel." + memoryID: frame.offsetBy(dx: offset.x, dy: offset.y)])
                }.allowsHitTesting(false)
            }
            // These keys animate opening only. Pointer-driven origins never acquire an animation.
            .animation(ReadingMotion.animation(reduce: reduceMotion), value: collapsed)
            .onAppear {
                let requestedOpen = isPresented
                initialPresented = requestedOpen; restoreMemory(preferringOpen: requestedOpen)
                if viewport.width < 1050 && trailing && !requestedOpen && !dockedWindows.contains("panel." + memoryID) { isPresented = false }
                receivePanelCommand(store.workspaceAICommand); reportStableFrame()
            }
            .onChange(of: store.workspaceAICommand) { _, command in receivePanelCommand(command) }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ReadingBookExpandCompanion"))) { _ in
                guard memoryID == "reader.companion" else { return }
                cancelPointerInteraction()
                transientPresentation = nil; collapsed = false; isPresented = true
                if expandedReading {
                    preferredSize = beforeExpansionSize; savedOrigin = beforeExpansionOrigin
                } else {
                    beforeExpansionSize = preferredSize; beforeExpansionOrigin = savedOrigin
                    preferredSize = CGSize(width: min(760, viewport.width - 48), height: max(260, viewport.height - 88 - bottomReserve))
                    savedOrigin = CGPoint(x: max(24, (viewport.width - (preferredSize?.width ?? width)) / 2), y: 88)
                }
                expandedReading.toggle(); saveMemory(); reportStableFrame()
            }
            .onChange(of: store.workspaceMemoryRevision) { _, _ in restoreMemory(); reportStableFrame() }
            .onChange(of: collapsed) { _, value in
                if value { cancelPointerInteraction() }
                onExpansionChange(!value && isPresented); saveMemory(); reportStableFrame()
            }
            .onChange(of: isPresented) { _, value in
                if value { hasOpened = true } else { cancelPointerInteraction() }
                onExpansionChange(value && !collapsed); saveMemory(); reportStableFrame()
            }
            .onChange(of: savedOrigin) { _, _ in saveMemory(); reportStableFrame() }
            .onChange(of: dockedWindows.contains("panel." + memoryID)) { _, _ in reportStableFrame() }
            .onChange(of: avoidRects) { _, _ in reportStableFrame() }
            .onDisappear { cancelResize(); saveMemory(); lastReportedFrame = nil; onFrameChange(.zero) }
            .onChange(of: viewport) { old, value in
                cancelPointerInteraction()
                if old.width >= 1050, value.width < 1050, trailing { isPresented = false }
                reportStableFrame()
            }
    }
    private func measureIntrinsicWidth(_ groups: [String: CGFloat]) {
        let required = groups.values.filter { $0.isFinite && $0 > 0 }.reduce(0, +)
        guard abs(required - intrinsicContentWidth) > 0.5 else { return }
        intrinsicContentWidth = required
        if resizeStart != nil { cancelPointerInteraction() }
        reportStableFrame()
    }
    private var resizeBounds: CGRect {
        CGRect(x: 24, y: 88, width: max(0, viewport.width - 48), height: max(0, viewport.height - 88 - bottomReserve))
    }
    private var resizeHandles: some View {
        FloatingPanelResizeHandles(title: title, epoch: epoch, begin: beginResize,
            resize: { delta, direction, ended in resize(by: delta, direction: direction, ended: ended) }, cancel: cancelResize)
    }
    private func beginResize() {
        transientPresentation = nil
        resizePreferredStart = preferredSize
        let placement = presentationPlacement()
        let frame = CGRect(origin: placement.origin, size: CGSize(width: panelWidth, height: placement.height))
        resizeStart = frame; resizeFrame = frame
    }
    private func resize(by delta: CGSize, direction: FloatingPanelResizeDirection, ended: Bool) {
        guard let start = resizeStart else { return }
        let frame = FloatingPanelResizeGeometry.resizedFrame(from: start, delta: delta, direction: direction, in: resizeBounds,
            minimum: CGSize(width: effectiveMinimumWidth, height: 260))
        if ended {
            preferredSize = frame.size; savedOrigin = frame.origin
            resizeStart = nil; resizeFrame = nil; resizePreferredStart = nil
            saveMemory(); reportStableFrame()
        } else { resizeFrame = frame }
    }
    private func cancelResize() {
        if resizeStart != nil { preferredSize = resizePreferredStart }
        resizeStart = nil; resizeFrame = nil; resizePreferredStart = nil
        reportStableFrame()
    }
    private func cancelPointerInteraction() {
        epoch &+= 1; dragStart = nil; dragOrigin = nil; dragHeight = nil; cancelResize()
    }
    private func restoreMemory(preferringOpen: Bool = false) {
        epoch &+= 1; dragStart = nil; dragOrigin = nil; dragHeight = nil
        resizeStart = nil; resizeFrame = nil; resizePreferredStart = nil
        transientPresentation = nil
        if memoryScope != store.workspaceMemoryKey { lastReportedFrame = nil; initialOrigin = nil; naturalContentHeight = nil }
        memoryScope = store.workspaceMemoryKey
        let saved = store.workspaceMemory.panels[memoryID]
        collapsed = unifiedDismiss ? false : (saved?.collapsed ?? false)
        savedOrigin = saved?.origin.map { CGPoint(x: $0.x, y: $0.y) }
        preferredSize = resizable ? saved?.size.map { CGSize(width: $0.width, height: $0.height) } : nil
        let docked = FloatingEdgeDockMemory.attachment("panel." + memoryID, in: store.workspaceMemory) != nil
        isPresented = preferringOpen || docked || (saved?.isPresented ?? initialPresented ?? false)
        if isPresented || saved != nil { hasOpened = true }
        onExpansionChange(isPresented && !collapsed)
    }
    private func saveMemory() {
        guard let memoryScope else { return }
        if transientPresentation == PanelPresentation(presented: isPresented, collapsed: collapsed) { return }
        transientPresentation = nil
        let memory = WorkspacePanelMemory(origin: savedOrigin.map { WorkspacePoint(x: $0.x, y: $0.y) }, isPresented: isPresented, collapsed: collapsed,
            size: preferredSize.map { WorkspaceSize(width: $0.width, height: $0.height) })
        store.updateWorkspaceMemory({ $0.panels[memoryID] = memory }, expectedKey: memoryScope)
    }
    private func receivePanelCommand(_ command: WorkspaceAICommand?) {
        guard let command, command.name == "panel_present",
              let args = try? JSONSerialization.jsonObject(with: command.arguments) as? [String: Any],
              args["panelID"] as? String == memoryID else { return }
        guard let state = args["state"] as? String, ["open", "collapse", "close"].contains(state) else {
            store.acknowledgeViewCommand(command, status: "unsupported", message: "面板状态必须为 open、collapse 或 close。")
            return
        }
        let requested = PanelPresentation(presented: state != "close", collapsed: state == "collapse")
        transientPresentation = requested
        isPresented = requested.presented
        guard isPresented == requested.presented else {
            transientPresentation = nil
            store.acknowledgeViewCommand(command, status: "needs_confirmation", message: "面板有尚未保存的调整，等待读者保存或放弃；没有关闭。")
            return
        }
        if state != "close" { collapsed = requested.collapsed }
        if state == "open" { _ = dockCoordinator?.restore("panel." + memoryID) }
        // Closing retains the previous collapse preference, so compare that
        // actual state when suppressing this temporary AI change's persistence.
        transientPresentation = PanelPresentation(presented: isPresented, collapsed: collapsed)
        store.acknowledgeViewCommand(command, message: state == "close" ? "面板已关闭，可从恢复入口重新打开。" : state == "collapse" ? "面板已收起。" : "面板已展开。")
    }
}
