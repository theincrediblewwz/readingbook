import SwiftUI
import AppKit
import MapKit
import Combine
import ReadingCore

private struct CompositionReplyReveal: Equatable {
    let id: UUID
    let target: CompositionPanelTarget
    let objectID: String
}

private struct ReadingGraphHeightLimit: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

private extension EnvironmentValues {
    var readingGraphHeightLimit: CGFloat? {
        get { self[ReadingGraphHeightLimit.self] }
        set { self[ReadingGraphHeightLimit.self] = newValue }
    }
}

private extension View {
    func scrollToReplyRow(_ reveal: CompositionReplyReveal?, in scroll: ScrollViewProxy, reduceMotion: Bool) -> some View {
        task(id: reveal?.id) {
            guard let reveal else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(ReadingMotion.animation(reduce: reduceMotion)) {
                scroll.scrollTo(reveal.objectID, anchor: .center)
            }
        }
    }
}

/// Declarative compositions use small native parts, rather than embedding the
/// existing full-page workspaces. All data comes from the scoped Core projection.
struct CompositionWorkspaceView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.readingReduceMotion) private var reduceMotion
    @Environment(\.workspaceDockedWindowIDs) private var dockedWindows
    @Environment(\.workspaceDockCoordinator) private var dockCoordinator
    var definition: ViewDefinition?
    var embedded = false
    var contextOverride: ReadingContext? = nil
    var currentScope: CompositionCurrentScope = .automatic
    @State private var projections: [String: CompositionProjection] = [:]
    @State private var expandedTimelines: Set<String> = []
    @State private var timelineContentHeights: [String: CGFloat] = [:]
    @State private var timelineShelves: [String: CompositionCanvasLayout.TimelineShelf] = [:]
    @State private var timelineIntervals: [String: TimelineIntervalInspection] = [:]
    @State private var timelineEventLists: [String: TimelineEventListInspection] = [:]
    @State private var timelineDateFocus: [String: String] = [:]
    @State private var tablesShowingSelection: Set<String> = []
    @State private var tablesShowingEmptyColumns: Set<String> = []
    @State private var listSearches: [String: String] = [:]
    @State private var diagnosticsPartID: String?
    @State private var baseline: [String: CompositionProjection] = [:]
    @State private var baselineSelection: CompositionSelectionState?
    @State private var baselineOwner: RefreshOwner?
    @State private var preparedInput: CompositionRuntime.PreparedCompositionInput?
    @State private var preparedOwner: RefreshOwner?
    @State private var displayedOwner: RefreshOwner?
    @State private var selectionState = CompositionSelectionState()
    @State private var nearbyReadingOrigin: String?
    @State private var openedReadingPanels = Set<String>()
    @State private var readingPanelToReveal: String?
    @State private var pageScroll = ReadingScrollMemory()
    @State private var layoutCardFocus: CompositionPanelTarget?
    @State private var inspectedGraphEdges: [String: String] = [:]
    @State private var mostRecentArrow: ReadingWorkbenchContents.OpenArrow?
    @State private var graphRelationFocus: GraphRelationFocus?
    @State private var relationLayouts: [String: CompositionRelationLayout] = [:]
    @State private var compactReadingPage = false
    private var selections: [String: Set<String>] {
        get { selectionState.focus }
        nonmutating set { selectionState.focus = newValue }
    }
    @State private var clocks: [String: CompositionClock] = [:]
    @State private var timelineRevealedBounds: [String: [String: ClosedRange<Double>]] = [:]
    @State private var timelineBrowsing = TimelineBrowsingMemory()
    @State private var canvasCardPositions: [String: CGPoint] = [:]
    @State private var automaticCanvas = AutomaticCanvasPositions()
    @State private var canvasCardSizes: [String: CGSize] = [:]
    @State private var partContentHeights: [String: CGFloat] = [:]
    @State private var fallbackDetailHeights: [String: CGFloat] = [:]
    @State private var cardResize: CanvasCardResize?
    @State private var resizeEpoch = 0
    @State private var canvasMemoryScope: String?
    @State private var cardDrag: CanvasCardDrag?
    @State private var hoveredCardTitle: String?
    @State private var collapsed = Set<String>()
    @State private var tabs: [String: String] = [:]
    @State private var closedPanels = Set<String>()
    @State private var filteredPartRecords: [String: [ReadingWorkbenchContents.Record]] = [:]
    private struct PanelCommand {
        let command: WorkspaceAICommand
        let target: CompositionPanelTarget
        let state: CompositionPanelTarget.State
    }
    @State private var pendingPanelCommand: PanelCommand?
    @State private var replyReveal: CompositionReplyReveal?
    private struct AutomaticCanvasPositions {
        var size: CGSize = .zero
        var origins: [String: CGPoint] = [:]
    }
    @State private var canvasAnchors: [String: CGPoint] = [:]
    @State private var inspectedRoutes: [String: String] = [:]
    @State private var mapDetailIntents: [String: CompositionMapDetailIntent] = [:]
    @State private var inspectedAreas: [String: String] = [:]
    @State private var issue: String?
    @State private var validatedComposition: CompositionDefinition?
    @State private var validatedBookID: String?
    @State private var refreshTask: Task<Void, Never>?
    @State private var requestedProjection: ProjectionRequest?
    @State private var refreshGeneration: UInt64 = 0
    @State private var isActive = false
    @State private var pendingTimeCommand: WorkspaceAICommand?
    @State private var pendingFocusCommand: WorkspaceAICommand?
    @State private var pendingFocusGroup: String?
    @State private var pendingMapCommand: WorkspaceAICommand?
    @State private var pendingMapParts = Set<String>()
    @StateObject private var mapFitCommands = CompositionMapFitCommands()
    @State private var mapViewports: [String: ReadingMapViewport] = [:]
    // Camera intent belongs to this workspace/scope, not to a disposable map
    // child. Saving a chat republishes the book but must not reset its view.
    @State private var mapCameras: [String: MapCameraPosition] = [:]
    @State private var mapFraming: [String: CompositionMapFramingState] = [:]
    @State private var viewportGeneration: UInt64 = 0
    @State private var stagePresentationTask: Task<Void, Never>?
    @State private var canvasSize = CGSize.zero

    private struct RefreshOwner: Equatable, Sendable {
        let libraryRoot: String
        let bookID: String
        let sourceHash: String
        let publicationStamp: LibraryPublicationStamp?
        let revision: Int
        let definition: CompositionDefinition
        let context: ReadingContext
        let boundary: KnowledgeReadBoundary
        let currentScope: CompositionCurrentScope
        let boundaryUnitID: String?
        let avoidsSpoilers: Bool
        let componentScopeID: UUID?
    }
    private struct ProjectionResult: Sendable {
        let prepared: CompositionRuntime.PreparedCompositionInput
        let baseline: [String: CompositionProjection]
        let projections: [String: CompositionProjection]
    }
    private struct ProjectionRequest {
        let id = UUID()
        let owner: RefreshOwner
        let selection: CompositionSelectionState
        let times: [String: TemporalQueryPoint]
        let windows: [String: TemporalQueryWindow]
        let mapModes: [String: CompositionMapTimeMode]
    }
    private struct CanvasCardDrag {
        let ownerID: String
        let origin: CGPoint
        let previous: CGPoint?
    }

    private struct CanvasCardResize {
        let ownerID: String
        let frame: CGRect
        let previousPosition: CGPoint?
        let previousSize: CGSize?
    }

    private var composition: CompositionDefinition? { definition?.composition }
    private var rangeExcerptPanels: [CompositionLayoutNode] { embedded ? [] : composition?.canvasRangeExcerptPanels ?? [] }
    private var selectionReadingPanels: [CompositionLayoutNode] { embedded ? [] : composition?.selectionReadingPanels ?? [] }
    private var rangeExcerptPartIDs: Set<String> { Set(rangeExcerptPanels.compactMap(\.partID)) }
    private var points: [String: TemporalQueryPoint] { clocks.compactMapValues(\.point) }
    private var windows: [String: TemporalQueryWindow] { clocks.compactMapValues(\.window) }
    private var mapModes: [String: CompositionMapTimeMode] { clocks.mapValues(\.mapMode) }
    private var readingContext: ReadingContext { contextOverride ?? (embedded ? store.currentReadingContext : store.componentReadingContext) }

    private var workspaceContent: some View {
        GeometryReader { geometry in
            Group {
                if let issue { fallback(issue) }
                else if store.book == nil { fallback("请先从书库打开一本书，再查看这个组合。") }
                else if let composition, validatedComposition == composition, validatedBookID == store.bookID,
                        let displayedOwner, matches(displayedOwner, store: store) {
                    let relation = embedded || inspectedGraphEdges.isEmpty ? nil : openParts(in: composition).lazy.compactMap(graphInspection).first
                    if !embedded, composition.canvasMapPart != nil {
                        canvas(composition, size: CGSize(width: geometry.size.width, height: max(1, geometry.size.height)))
                            .overlay(alignment: .bottomLeading) { if let relation { relationShelf(relation) } }
                            .animation(ReadingMotion.animation(reduce: reduceMotion), value: relation?.edge.id)
                    } else {
                        let nearby = nearbyReading(in: composition)
                        let omitting = pageOmissions(in: composition, nearby: nearby)
                        let compactHeader = !selectionReadingPanels.isEmpty
                        let toolbarClearance = embedded ? 0 : ReadingLayout.workspaceToolbarClearance
                        let initialTop: CGFloat = embedded ? 8 : compactHeader ? 78 : 92
                        let primary = openParts(in: composition, omitting: omitting).filter {
                            $0.primitive != .objectDetail && $0.primitive != .sourceExcerpt
                        }
                        // Account for the workbench header, tab strip, card title and
                        // canvas insets. The zoom controls belong to the first screen.
                        let graphHeight = !embedded && primary.first?.primitive == .relations
                            ? max(236, geometry.size.height - 292) : nil
                        ScrollViewReader { scroll in
                            ScrollView {
                                VStack(alignment: .leading, spacing: compactHeader ? 12 : 18) {
                                    if !embedded { workspaceHeader(compact: compactHeader) }
                                    layout(composition.rootID, in: composition, width: max(240, geometry.size.width - (embedded ? 32 : 56)),
                                        omitting: omitting)
                                }.padding(.leading, embedded ? 8 : 20).padding(.trailing, embedded ? 24 : 36)
                                    .padding(.top, initialTop - toolbarClearance).padding(.bottom, embedded ? 8 : 28)
                            }.modifier(ReadingScrollRestoration(scroll: embedded ? nil : pageScroll))
                            .task(id: replyReveal?.id) {
                                guard let reveal = replyReveal else { return }
                                await Task.yield()
                                guard !Task.isCancelled else { return }
                                withAnimation(ReadingMotion.animation(reduce: reduceMotion)) {
                                    scroll.scrollTo(reveal.target.layoutID, anchor: .center)
                                }
                            }
                            .task(id: readingPanelToReveal) {
                                guard let panel = readingPanelToReveal else { return }
                                await Task.yield()
                                guard !Task.isCancelled else { return }
                                withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { scroll.scrollTo(panel, anchor: .top) }
                                readingPanelToReveal = nil
                            }
                            .safeAreaInset(edge: .bottom, spacing: 8) { readingShelf(relation: relation, nearby: nearby) }
                        }.scrollIndicators(.visible)
                            // Programmatic .top anchors refer to this actual
                            // viewport. The toolbar stays outside its clip.
                            .clipped().padding(.top, toolbarClearance)
                            .environment(\.workspacePageScroll, true)
                            .environment(\.readingGraphHeightLimit, graphHeight)
                            .onGeometryChange(for: Bool.self) { geometry in
                                let size = geometry.size
                                return size.width > 0 && size.height >= 400 && (CompositionCanvasLayout.isNarrow(size.width) || size.height < 610)
                            } action: { compactReadingPage = $0 }
                            .animation(ReadingMotion.animation(reduce: reduceMotion), value: nearby != nil)
                            .animation(ReadingMotion.animation(reduce: reduceMotion), value: relation?.edge.id)
                    }
                } else if composition != nil { ProgressView("正在准备组件…") }
                else { fallback("这个组件尚未提供可显示的布局。原书、笔记和已保存配置都保留。") }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    @ViewBuilder private func readingShelf(relation: GraphInspection?, nearby: NearbyReading?) -> some View {
        if let relation { relationShelf(relation) }
        else if let nearby {
            CompositionNearbyReadingCard(item: nearby.item, proof: nearby.proof, additionalEvidence: nearby.additionalEvidence,
                                         preparing: nearby.preparing, showDetails: {
                guard let panel = nearby.detail ?? nearby.excerpt else { return }
                nearbyReadingOrigin = nil
                if selectionReadingPanels.contains(where: { $0.id == panel.layoutID }) { openedReadingPanels.insert(panel.layoutID) }
                readingPanelToReveal = panel.layoutID
            }, close: { nearbyReadingOrigin = nil })
                .workspaceChromeBounds("composition-nearby-reading")
                .padding(.leading, 20).padding(.trailing, 36).padding(.bottom, 16)
                .transition(.opacity)
        }
    }
    private func relationShelf(_ relation: GraphInspection) -> some View {
        CompositionRelationDetails(edge: relation.edge, endpoints: relation.endpoints, close: { inspectGraphEdge(nil, partID: relation.partID) })
            .id(relation.edge.id).frame(maxWidth: 540)
            .workspaceChromeBounds("composition-nearby-reading")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 20).padding(.trailing, 36).padding(.bottom, 16)
            .transition(.opacity)
    }

    private struct GraphInspection {
        let partID: String
        let edge: CompositionEdge
        let endpoints: [String]
    }
    private func graphInspection(_ part: CompositionPart) -> GraphInspection? {
        guard part.primitive == .relations, let edgeID = inspectedGraphEdges[part.id], let data = projections[part.sourceID],
              let edge = data.edges.first(where: { $0.id == edgeID }) else { return nil }
        return .init(partID: part.id, edge: edge, endpoints: [edge.fromID, edge.toID].map { id in
            data.items.first { $0.id == id }?.title ?? "当前对象"
        })
    }
    private func inspectGraphEdge(_ id: String?, partID: String) {
        if let id {
            let focus = ReadingWorkbenchContents.OpenArrow.relation(partID: partID, edgeID: id)
            guard inspectedGraphEdges[partID] != id || mostRecentArrow != focus else { return }
            mostRecentArrow = focus
            nearbyReadingOrigin = nil
        } else {
            guard inspectedGraphEdges[partID] != nil else { return }
            if case .relation = mostRecentArrow { mostRecentArrow = nil }
        }
        inspectedGraphEdges = id.map { [partID: $0] } ?? [:]
        publishPresentationChange()
    }

    private func inspectMapRoute(_ route: SpatialRoute?, partID: String) {
        inspectedRoutes[partID] = route?.id
        if let route { mostRecentArrow = .mapRoute(partID: partID, versionID: route.id) }
        else if case .mapRoute(let activePart, _) = mostRecentArrow, activePart == partID { mostRecentArrow = nil }
        publishPresentationChange()
    }
    private var sourceObservedContent: some View {
        workspaceContent.background(embedded ? Color.clear : Palette.canvas).readingTextContext(.knowledge)
            .task {
                isActive = true
                if !embedded, let id = definition?.id, let position = store.takeWorkbenchEvidencePosition(id) {
                    selectionState = position.selection; clocks = position.clocks
                    nearbyReadingOrigin = position.nearbyReadingOrigin
                    openedReadingPanels = position.openedReadingPanels
                    mapCameras = position.cameras; mapFraming = position.framing
                    tabs = position.tabs; closedPanels = position.closed; collapsed = position.collapsed
                    expandedTimelines = position.expandedTimelines; timelineRevealedBounds = position.timelineBounds
                    timelineBrowsing = position.timelineBrowsing
                    timelineIntervals = position.timelineIntervals
                    timelineEventLists = position.timelineEventLists
                    pageScroll = position.pageScroll
                    inspectedRoutes = position.inspectedRoutes; inspectedAreas = position.inspectedAreas
                    inspectedGraphEdges = position.inspectedGraphEdges
                    mostRecentArrow = position.mostRecentArrow
                    relationLayouts = position.relationLayouts
                    mapDetailIntents = position.mapDetailIntents; canvasAnchors = position.canvasAnchors
                } else {
                    collapsed.formUnion(rangeExcerptPartIDs)
                }
                restoreCanvasPositions()
                refresh()
            }
            .onDisappear { cancelCanvasResize(); if !embedded, store.renderedCompositionState?.contextID == store.readingVisibilityContextID { store.renderedCompositionState = nil }; isActive = false; stagePresentationTask?.cancel(); cancelRefresh(); clearPrepared(); pendingTimeCommand = nil; pendingFocusCommand = nil; pendingFocusGroup = nil; pendingPanelCommand = nil; graphRelationFocus = nil; clearMapCommand() }
            .task(id: store.workspaceAICommand?.id) { await deliverViewCommand() }
            .task(id: pendingPanelCommand?.command.id) {
                // The range-original card collapses into a toolbar control.
                // Complete its receipt from the surviving workspace as for close.
                if let pending = pendingPanelCommand,
                   pending.state == .close || (pending.state == .collapse && isRangeExcerptPanel(pending.target.ownerID)) {
                    await Task.yield()
                    finishPanelCommand(layoutID: pending.state == .close ? pending.target.ownerID : pending.target.layoutID)
                }
            }
            .onChange(of: store.currentBookRevision) { _, _ in refresh() }
            .onChange(of: store.book?.publicationStamp) { _, _ in refresh() }
            .onChange(of: store.book?.sourceHash) { _, _ in
                mapCameras = [:]; mapFraming = [:]; timelineBrowsing = .init(); relationLayouts = [:]
                refresh()
            }
            .onChange(of: store.selectedUnitID) { _, _ in mapCameras = [:]; mapFraming = [:]; refresh() }
            .onChange(of: store.book?.temporalKnowledge?.profile?.avoidsSpoilers) { _, _ in refresh() }
            .onChange(of: store.currentReadingContext) { _, _ in refresh() }
    }
    private var observingNearbyReading: some View {
        sourceObservedContent
            .onChange(of: nearbyReadingOrigin) { _, _ in publishPresentationChange() }
            .onChange(of: openedReadingPanels) { _, _ in publishPresentationChange() }
            .onChange(of: compactReadingPage) { _, _ in publishPresentationChange() }
    }
    var body: some View {
        observingNearbyReading
            .onChange(of: store.componentDataScopeID) { _, _ in
                mapCameras = [:]; mapFraming = [:]; timelineRevealedBounds = [:]
                timelineBrowsing = .init(); relationLayouts = [:]
                refresh()
            }
            .onChange(of: contextOverride) { _, _ in reset() }
            .onChange(of: currentScope) { _, _ in reset() }
            .onChange(of: store.libraryRootURL) { _, _ in reset() }
            .onChange(of: store.bookID) { _, _ in reset() }
            .onChange(of: definition) { _, _ in reset() }
            .onChange(of: store.workspaceMemoryRevision) { _, _ in restoreCanvasPositions() }
            .onChange(of: selectionState) { _, _ in refresh(retainingContent: true) }
            .onChange(of: collapsed) { old, new in
                if let focus = layoutCardFocus, !focus.partIDs.isDisjoint(with: new.subtracting(old)) { layoutCardFocus = nil }
                dismissMapDetails(forParts: new.subtracting(old))
                publishPresentationChange()
            }
            .onChange(of: dockedWindows) { old, new in
                if let focus = layoutCardFocus, new.contains(canvasWindowID(focus.ownerID)) { layoutCardFocus = nil }
                if let composition {
                    let parts = composition.layout.filter { new.subtracting(old).contains(canvasWindowID($0.id)) }
                        .flatMap { composition.parts(inLayout: $0.id).map(\.id) }
                    dismissMapDetails(forParts: Set(parts))
                }
                publishPresentationChange()
            }
            .onChange(of: tabs) { _, _ in publishPresentationChange() }
            .onChange(of: closedPanels) { _, _ in publishPresentationChange() }
            .onChange(of: inspectedRoutes) { _, _ in publishPresentationChange() }
            .onChange(of: mapDetailIntents) { _, _ in publishPresentationChange() }
            .onChange(of: inspectedAreas) { _, _ in publishPresentationChange() }
            .onChange(of: clocks) { _, _ in refresh(includeBaseline: false, retainingContent: true) }
    }

    private func workspaceHeader(compact: Bool) -> some View {
        let title = definition?.title ?? "组合阅读"
        let buttonHeight: CGFloat = compact ? 38 : 48
        let heading = HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "square.grid.2x2").foregroundStyle(Palette.accent).accessibilityHidden(true)
            Text(title).font(.system(size: compact ? 18 : 21, weight: .semibold, design: .serif))
                .help(title).accessibilityAddTraits(.isHeader).accessibilityIdentifier("composition-workbench-title")
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                heading.lineLimit(1).fixedSize()
                Spacer(minLength: 8)
                workspaceHeaderActions(height: buttonHeight).fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                heading.lineLimit(3).fixedSize(horizontal: false, vertical: true)
                workspaceHeaderActions(height: buttonHeight).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 4).readingGlass(radius: 22)
    }

    private func workspaceHeaderActions(height: CGFloat) -> some View {
        HStack(spacing: 10) {
            if ReadingWorkbench.isWorkbench(definition), let definition {
                Button { store.prepareWorkbenchContinuation(definition) } label: { Label("继续整理", systemImage: "sparkles").frame(minHeight: height) }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("准备一条读到这里的补充请求；先检查已有资料和缺口，保留你的修正，查看后发送。")
                    .disabled(store.isQueryBusy || store.editorDirty)
            }
            if !selections.values.allSatisfy(\.isEmpty) || !selectionState.contexts.values.allSatisfy(\.isEmpty) || !clocks.isEmpty {
                Button {
                    clearRouteInspections(groups: Set(clocks.keys), timeGroups: true)
                    selectionState = CompositionSelectionState(); clocks = [:]
                } label: { Label("全部内容", systemImage: "arrow.counterclockwise").frame(minHeight: height) }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("清除本页选择和时间筛选")
            }
            Button { store.route = "reader" } label: { Label("原文", systemImage: "book").frame(minHeight: height) }
                .buttonStyle(ReadingToolbarButtonStyle()).help("返回原文阅读")
                .accessibilityIdentifier("composition-header-original")
        }
    }

    @ViewBuilder private func fallback(_ message: String) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "square.stack.3d.up.slash").font(.system(size: 36)).foregroundStyle(Palette.accent)
            Text("暂时无法显示这个组合").font(.title2.weight(.medium))
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: 560)
            Button { store.route = "reader" } label: { Label("回到原文", systemImage: "arrow.uturn.backward").frame(minWidth: 160, minHeight: 48) }
                .buttonStyle(ReadingToolbarButtonStyle(selected: true))
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reset() {
        pendingFocusCommand = nil; pendingFocusGroup = nil; pendingPanelCommand = nil; closedPanels = []; inspectedAreas = [:]
        nearbyReadingOrigin = nil; openedReadingPanels = []; readingPanelToReveal = nil; layoutCardFocus = nil; inspectedGraphEdges = [:]; mostRecentArrow = nil
        relationLayouts = [:]
        stagePresentationTask?.cancel(); stagePresentationTask = nil
        filteredPartRecords = [:]; automaticCanvas = .init()
        timelineShelves = [:]; timelineIntervals = [:]; timelineEventLists = [:]; timelineBrowsing = .init()
        timelineDateFocus.removeAll()
        tablesShowingSelection.removeAll(); tablesShowingEmptyColumns.removeAll(); listSearches.removeAll()
        clearPrepared(); clearMapCommand(); mapViewports = [:]; mapCameras = [:]; mapFraming = [:]; selectionState = CompositionSelectionState(); clocks = [:]; timelineRevealedBounds = [:]; canvasCardPositions = [:]; canvasCardSizes = [:]; partContentHeights = [:]; fallbackDetailHeights = [:]; timelineContentHeights = [:]; cardDrag = nil; cardResize = nil; resizeEpoch &+= 1; collapsed = rangeExcerptPartIDs; tabs = [:]; canvasAnchors = [:]; inspectedRoutes = [:]; mapDetailIntents = [:]; restoreCanvasPositions(); refresh()
    }
    private func clearPrepared() { preparedInput = nil; preparedOwner = nil; requestedProjection = nil }
    private func cancelRefresh() {
        refreshTask?.cancel(); refreshTask = nil; requestedProjection = nil; refreshGeneration &+= 1
    }
    private func deliverViewCommand() async {
        // Projection preparation and SwiftUI mounting may coalesce the first
        // observation of a command. Re-offer locally until accepted, without
        // repeating a camera/selection operation that is already in flight.
        if store.workspaceAICommand == nil { receiveViewCommand(nil); return }
        for _ in 0..<100 {
            guard !Task.isCancelled, let command = store.workspaceAICommand,
                  store.workspaceAIResponses[command.id] == nil else { return }
            receiveViewCommand(command)
            if store.workspaceAIResponses[command.id] != nil { return }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        }
    }
    private func receiveViewCommand(_ command: WorkspaceAICommand?) {
        guard command?.id == store.workspaceAICommand?.id else { return }
        if let command, pendingMapCommand?.id == command.id || pendingFocusCommand?.id == command.id || pendingTimeCommand?.id == command.id || pendingPanelCommand?.command.id == command.id { return }
        if command?.id != pendingMapCommand?.id { clearMapCommand() }
        if command?.id != pendingFocusCommand?.id { pendingFocusCommand = nil; pendingFocusGroup = nil }
        if command?.id != pendingPanelCommand?.command.id { pendingPanelCommand = nil }
        if command?.id != graphRelationFocus?.id { graphRelationFocus = nil }
        guard let command,
              isActive, !embedded, definition?.id == store.route, !store.hasWorkspaceAuxiliary,
              let composition, let owner = displayedOwner, matches(owner, store: store) else { return }
        if command.name == "panel_present" {
            guard refreshTask == nil else { return }
            do {
                let args = try JSONSerialization.jsonObject(with: command.arguments) as? [String: Any] ?? [:]
                let (id, state) = try CompositionPanelTarget.request(args)
                let target = try CompositionPanelTarget.resolve(id, in: composition)
                let base = composition.layout.first { $0.id == composition.rootID }?.children.first
                guard target.layoutID != composition.rootID || command.revealRelationID != nil || command.revealRoute != nil,
                      !(composition.canvasMapPart != nil && target.ownerID == base && state != .open) else {
                    store.acknowledgeViewCommand(command, status: "unsupported", message: "底层画布和工作台根不能作为浮卡隐藏或收起；请指定已有面板或页签的partID/layoutID。")
                    return
                }
                let nextTabs = state == .close ? tabs : tabs.merging(target.tabSelections) { _, new in new }
                if let edgeID = command.revealRelationID,
                   state != .open || !containsGraphRelation(edgeID, partID: id, in: composition) {
                    store.acknowledgeViewCommand(command, status: "unsupported", message: "当前原文范围或筛选里没有这条关系。可调整工作台范围后再点链接。")
                    return
                }
                if let arrow = command.revealRoute,
                   state != .open || arrow.partID != id || mapProjectionRoute(arrow, in: composition) == nil {
                    store.acknowledgeViewCommand(command, status: "unsupported", message: "当前原文范围或时间筛选里没有这条路线，可以点答复里的出处。")
                    return
                }
                if !command.revealLayoutCard, state != .close, !isRangeExcerptPanel(target.ownerID), let node = composition.layout.first(where: { $0.id == target.ownerID }),
                   !CompositionContextualVisibility.isVisible(node, in: composition, projections: projections,
                        selections: selections, selectedTabs: nextTabs) {
                    store.acknowledgeViewCommand(command, status: "needs_selection", message: "这个情境面板当前没有选中对象对应的资料。先用view_focus在清单、地图或时间轴选择所需对象，再用panel_present打开；没有替你猜对象或扩大范围。")
                    return
                }
                pendingPanelCommand = PanelCommand(command: command, target: target, state: state)
                let readingNodes = Set(selectionReadingPanels.filter { $0.partID.map(target.partIDs.contains) == true }.map(\.id))
                if state == .close {
                    if layoutCardFocus?.ownerID == target.ownerID { layoutCardFocus = nil }
                    openedReadingPanels.subtract(readingNodes)
                    let alreadyHidden = closedPanels.contains(target.ownerID) || composition.layout.first(where: { $0.id == target.ownerID }).map {
                        !canvasCardIsVisible($0, in: composition)
                    } == true
                    closedPanels.insert(target.ownerID)
                    if alreadyHidden { finishPanelCommand(layoutID: target.ownerID) }
                }
                else {
                    tabs = nextTabs
                    closedPanels.subtract(target.path)
                    openedReadingPanels.formUnion(readingNodes)
                    let shown = composition.visibleParts(inLayout: target.ownerID, selectedTabs: nextTabs)
                    for part in shown where isSelectionDetail(part, nodeID: target.ownerID, in: composition) {
                        closeAreaInspectors(in: part.selectionGroup)
                    }
                    _ = dockCoordinator?.restore(canvasWindowID(target.ownerID))
                    let parts = Set(composition.visibleParts(inLayout: target.layoutID, selectedTabs: nextTabs).map(\.id))
                    if state == .open {
                        if command.revealLayoutCard { layoutCardFocus = target }
                        collapsed.subtract(parts)
                        if command.revealRelationID != nil || command.revealRoute != nil, composition.canvasMapPart == nil {
                            readingPanelToReveal = target.layoutID
                        }
                        if !readingNodes.isEmpty || nearbyReading(in: composition)?.layoutIDs.contains(target.layoutID) == true {
                            nearbyReadingOrigin = nil
                            if command.revealPanelObjectID == nil { readingPanelToReveal = target.layoutID }
                        }
                    } else { collapsed.formUnion(parts) }
                }
            } catch {
                store.acknowledgeViewCommand(command, status: "invalid_arguments", message: error.localizedDescription)
            }
            return
        }
        if command.name == "view_focus" {
            guard refreshTask == nil,
                  let args = try? JSONSerialization.jsonObject(with: command.arguments) as? [String: Any],
                  let id = args["objectID"] as? String else { return }
            do {
                let part = try CompositionFocusTarget.resolve(objectID: id, partID: args["partID"] as? String,
                    definition: composition, projections: projections, contextSources: selectionState.contextSources)
                pendingFocusCommand = command; pendingFocusGroup = part.selectionGroup
                select(id, from: part, extending: false)
                refresh(retainingContent: true)
            } catch {
                store.acknowledgeViewCommand(command, status: "unsupported", message: error.localizedDescription)
            }
            return
        }
        if command.name == "map_fit_objects" {
            // Filtering can acknowledge its data projection before MapKit has
            // published the new viewport. Keep this command for that handoff.
            guard refreshTask == nil else { return }
            guard let args = try? JSONSerialization.jsonObject(with: command.arguments) as? [String: Any] else { return }
            let ids = Set(args["objectIDs"] as? [String] ?? [])
            // An event need not have a marching route. Its already-projected
            // explicit place references can locate it on a place-only map.
            // Never consult withheld book records or infer an actor's location.
            let linkedPlaces = Set(projections.values.flatMap(\.items).filter {
                $0.kind == "event" && ids.contains($0.objectID ?? $0.id)
            }.flatMap { $0.references["places"] ?? [] })
            var targets: [String: Set<String>] = [:]
            let parts = composition.parts.filter { part in
                guard part.primitive == .map, command.timeGroup == nil || part.timeGroup == command.timeGroup,
                      mapViewports[part.id] != nil, let projection = projections[part.sourceID] else { return false }
                let routes = part.mapRouteProjection(in: projections)?.mapRoutes ?? projection.mapRoutes
                let direct = projection.mapPoints.contains { ids.contains($0.targetID) } || routes.contains { $0.eventID.map(ids.contains) == true }
                    || projection.mapAreas.contains { ids.contains($0.eventID) }
                let focus = direct ? ids : ids.union(linkedPlaces)
                guard direct || projection.mapPoints.contains(where: { focus.contains($0.targetID) }) else { return false }
                targets[part.id] = focus; return true
            }
            guard !parts.isEmpty else {
                if store.renderedCompositionState?.observationStatus == .pending { return }
                store.acknowledgeViewCommand(command, status: "unsupported", message: "当前地图和时间窗内没有这些对象的有据位置，镜头未动。若要定位一件已有事件，使用view_show_event；它会同步事件自己的时间和取景。相同画面和目标无需重复取景。",
                    extra: ["rendererID": store.route, "reason": "no_matching_position_in_current_projection", "cameraChanged": false])
                return
            }
            pendingMapCommand = command; pendingMapParts = Set(parts.map(\.id))
            mapFitCommands.requests = Dictionary(uniqueKeysWithValues: parts.map { ($0.id, .init(id: command.id, objectIDs: targets[$0.id] ?? ids, generation: viewportGeneration)) })
            return
        }
        guard ["view_set_time_window", "view_show_event"].contains(command.name), let window = command.timeWindow else { return }
        var resolvedCommand = command
        let groups: Set<String>
        if command.name == "view_show_event", let eventID = command.eventID {
            // Resolve the target against the unfiltered projection. A prior
            // clock must not make a valid saved stage disappear from selection.
            let mapTimeGroups = Set(composition.parts.filter { $0.primitive == .map }.map(\.timeGroup))
            let timelines = composition.parts.filter { part in
                part.primitive == .timeline && (command.timelineOnly || mapTimeGroups.contains(part.timeGroup)) && baseline[part.sourceID]?.items.contains(where: {
                    guard ($0.objectID ?? $0.id) == eventID else { return false }
                    let resolved = command.focusDate ? ReadingEventPresentationPlan.dateWindow($0.extent, source: $0.sourceExtent, preferredAxis: window.axis)
                        : ReadingEventPresentationPlan.presentationWindow(recorded: $0.extent, source: $0.sourceExtent, preferredAxis: window.axis)
                    return resolved == window
                }) == true
            }
            let openIDs = Set(openParts(in: composition).map(\.id))
            guard let timeline = ReadingEventPresentationPlan.targetTimeline(timelines, requestedID: command.timelinePartID, openIDs: openIDs) else {
                if timelines.isEmpty {
                    let message = command.timelineOnly ? "这条事件不在当前时间轴的可用资料里。"
                        : "当前组合没有可联动此事件的地图与时间轴。"
                    store.acknowledgeViewCommand(command, status: "unsupported", message: message)
                } else {
                    let titles = timelines.map { title($0) }
                    let message = "请选择时间轴（" + titles.prefix(4).joined(separator: "、") + "）。可从对应时间轴的事件清单定位。"
                    let choices = timelines.prefix(8).map { ["timelinePartID": $0.id, "title": title($0), "isOpen": openIDs.contains($0.id)] as [String: Any] }
                    store.acknowledgeViewCommand(command, status: "choose_timeline", message: message, extra: ["timelineChoices": choices])
                }
                return
            }
            resolvedCommand.timelinePartID = timeline.id
            resolvedCommand.timeGroup = timeline.timeGroup
            groups = [timeline.timeGroup]
            selectionState.select(eventID, group: timeline.selectionGroup, sourceID: timeline.sourceID)
            if command.revealEventPanels, let target = try? CompositionPanelTarget.resolve(timeline.id, in: composition) {
                tabs.merge(target.tabSelections) { _, next in next }
                closedPanels.subtract(target.path)
                collapsed.remove(timeline.id)
                _ = dockCoordinator?.restore(canvasWindowID(target.ownerID))
            }
        } else {
            groups = Set(composition.sources.compactMap { source -> String? in
                let extents = baseline[source.id]?.items.flatMap { [$0.extent, $0.sourceExtent].compactMap { $0 } } ?? []
                return TemporalAxis.available(extents).contains(window.axis) ? source.timeGroup : nil
            })
        }
        guard !groups.isEmpty else {
            store.acknowledgeViewCommand(command, status: "unsupported", message: "当前组合没有本次时间体系的数据；未改变筛选。")
            return
        }
        clearRouteInspections(groups: groups, timeGroups: true)
        pendingTimeCommand = resolvedCommand
        for group in groups {
            clocks[group] = CompositionClock(axis: window.axis, lower: window.from, upper: window.to,
                cursor: window.cursor, mapMode: clocks[group]?.mapMode ?? .instant)
        }
        refresh(includeBaseline: false, retainingContent: true)
    }
    private func clearMapCommand() { pendingMapCommand = nil; pendingMapParts = []; mapFitCommands.requests = [:] }
    private func containsGraphRelation(_ id: String, partID: String, in composition: CompositionDefinition) -> Bool {
        guard let part = composition.parts.first(where: { $0.id == partID && $0.primitive == .relations }),
              let graph = projections[part.sourceID], let edge = graph.edges.first(where: { $0.id == id }) else { return false }
        return graph.items.contains { $0.id == edge.fromID } && graph.items.contains { $0.id == edge.toID }
    }

    private func mapProjectionRoute(_ arrow: ReadingAnswerRouteNavigation.Target, in composition: CompositionDefinition) -> SpatialRoute? {
        guard let part = composition.parts.first(where: { $0.id == arrow.partID && $0.primitive == .map }) else { return nil }
        return part.mapRouteProjection(in: projections)?.mapRoutes.first {
            $0.id == arrow.versionID && $0.relationID == arrow.relationID
        }
    }

    private func finishPanelCommand(layoutID: String) {
        guard let pending = pendingPanelCommand, store.workspaceAICommand?.id == pending.command.id,
              isActive, !embedded, definition?.id == store.route, !store.hasWorkspaceAuxiliary,
              refreshTask == nil, let composition, let owner = displayedOwner, matches(owner, store: store),
              layoutID == (pending.state == .close ? pending.target.ownerID : pending.target.layoutID) else { return }
        let target = pending.target
        let parts = composition.visibleParts(inLayout: target.layoutID, selectedTabs: tabs).map(\.id)
        if pending.state == .close {
            guard closedPanels.contains(target.ownerID) else { return }
        } else {
            guard closedPanels.isDisjoint(with: target.path), target.isSelected(in: tabs, definition: composition),
                  !dockedWindows.contains(canvasWindowID(target.ownerID)), !parts.isEmpty,
                  parts.allSatisfy({ collapsed.contains($0) == (pending.state == .collapse) }) else { return }
            // Raise the one restored card, without repacking its peers.
            dockCoordinator?.activate(canvasWindowID(target.ownerID))
            if pending.state == .open, pending.command.revealLayoutCard || pending.command.revealPanelObjectID != nil || pending.command.revealRelationID != nil {
                if let id = pending.command.revealPanelObjectID {
                    replyReveal = .init(id: pending.command.id, target: target, objectID: id)
                } else if composition.canvasMapPart == nil { readingPanelToReveal = target.layoutID }
                if store.readingCompanionVisible {
                    let panel = dockCoordinator?.frame(for: canvasWindowID(target.ownerID))
                    let companion = dockCoordinator?.frame(for: "panel.reader.companion")
                    if composition.canvasMapPart == nil || panel == nil || companion == nil
                        || panel?.intersects(companion ?? .zero) == true {
                        store.readingCompanionVisible = false
                    }
                }
            }
        }
        if let edgeID = pending.command.revealRelationID {
            guard graphRelationFocus?.id != pending.command.id else { return }
            guard containsGraphRelation(edgeID, partID: target.requestedID, in: composition) else {
                store.acknowledgeViewCommand(pending.command, status: "conflict", message: "定位期间关系图的筛选已改变。")
                pendingPanelCommand = nil
                return
            }
            inspectGraphEdge(edgeID, partID: target.requestedID)
            graphRelationFocus = .init(id: pending.command.id, partID: target.requestedID, edgeID: edgeID)
            return
        }
        if let arrow = pending.command.revealRoute {
            pendingPanelCommand = nil
            guard parts.contains(arrow.partID), let route = mapProjectionRoute(arrow, in: composition) else {
                store.acknowledgeViewCommand(pending.command, status: "conflict", message: "定位期间地图筛选已改变。")
                return
            }
            inspectedAreas[arrow.partID] = nil
            mapFraming[arrow.partID]?.groupSeedID = nil
            mapDetailIntents[arrow.partID] = .requested
            let detail = canvasWindowID("map-details-" + arrow.partID)
            _ = dockCoordinator?.restore(detail)
            inspectMapRoute(route, partID: arrow.partID)
            pendingMapCommand = pending.command
            pendingMapParts = [arrow.partID]
            mapFitCommands.requests = [arrow.partID: .init(id: pending.command.id, objectIDs: [], generation: viewportGeneration, routeVersionID: route.id)]
            return
        }
        publishPresentationChange()
        store.acknowledgeViewCommand(pending.command, message: "已按实际渲染状态\(pending.state == .open ? "展示目标页签或面板" : pending.state == .collapse ? "收起目标内容" : "关闭所属面板")；选择、原文范围、时间与已保存资料保留。",
            extra: ["rendererID": store.route, "panelID": target.requestedID, "state": pending.state.rawValue,
                "panelPresentation": ["confirmedByRenderer": true, "layoutID": target.layoutID, "ownerPanelID": target.ownerID,
                    "state": pending.state.rawValue, "visiblePartIDs": pending.state == .close ? [] : Array(parts.prefix(12)),
                    "partsPartial": parts.count > 12, "contentRead": false]])
        pendingPanelCommand = nil
    }
    private func finishGraphRelationFocus(_ focus: GraphRelationFocus) {
        guard graphRelationFocus == focus, let pending = pendingPanelCommand,
              pending.command.id == focus.id, store.workspaceAICommand?.id == focus.id,
              let owner = displayedOwner, ownsProjection(owner), inspectedGraphEdges[focus.partID] == focus.edgeID else { return }
        publishPresentationChange()
        store.acknowledgeViewCommand(pending.command, message: "已定位这条关系和它的原文依据。",
            extra: ["rendererID": store.route, "panelID": focus.partID, "relationID": focus.edgeID])
        pendingPanelCommand = nil
        graphRelationFocus = nil
    }
    private func finishMapCommand(_ id: UUID, partID: String, error: String?) {
        guard let command = pendingMapCommand, command.id == id, store.workspaceAICommand?.id == id,
              pendingMapParts.contains(partID), let request = mapFitCommands.requests[partID],
              isActive, !embedded, definition?.id == store.route,
              let owner = displayedOwner, matches(owner, store: store) else { return }
        if let error = error ?? (request.generation == viewportGeneration ? nil : "地图范围已经变化。") {
            store.acknowledgeViewCommand(command, status: "conflict", message: "地图调整未完成：" + error)
            clearMapCommand(); return
        }
        pendingMapParts.remove(partID)
        if pendingMapParts.isEmpty {
            if let arrow = command.revealRoute {
                if inspectedRoutes[partID] == arrow.versionID {
                    store.acknowledgeViewCommand(command, message: "已定位这条地图路线和它的原文依据。",
                        extra: ["panelID": partID, "routeVersionID": arrow.versionID])
                } else {
                    store.acknowledgeViewCommand(command, status: "conflict", message: "定位期间地图选择已改变。")
                }
            } else {
                store.acknowledgeViewCommand(command, message: "组合地图已按当前投影中有依据的位置完成调整；没有改写资料或扩大时间与原文范围。")
            }
            clearMapCommand()
        }
    }
    private func finishTimeCommand(error: String? = nil) {
        guard let command = pendingTimeCommand else { return }
        pendingTimeCommand = nil
        guard store.workspaceAICommand?.id == command.id, isActive, !embedded, definition?.id == store.route else { return }
        if let error { store.acknowledgeViewCommand(command, status: "conflict", message: "组合时间筛选未完成：" + error) }
        else if let window = command.timeWindow {
            var receipt: [String: Any] = [:]
            if let id = command.eventID, let partID = command.timelinePartID {
                guard let part = composition?.parts.first(where: { $0.id == partID }),
                      let clock = clocks[part.timeGroup], clock.axis == window.axis, clock.lower == window.from,
                      clock.upper == window.to, selections[part.selectionGroup]?.contains(id) == true else {
                    store.acknowledgeViewCommand(command, status: "conflict", message: "所选时间轴的事件或时间范围已经变化。")
                    return
                }
                for sibling in composition?.parts ?? [] where sibling.timeGroup == part.timeGroup { timelineDateFocus[sibling.id] = nil }
                if command.focusDate, baseline[part.sourceID]?.items.contains(where: {
                    ($0.objectID ?? $0.id) == id && $0.extent?.isInferredDate == true
                }) == true { timelineDateFocus[partID] = id }
                if command.revealEventPanels, let composition, let target = try? CompositionPanelTarget.resolve(partID, in: composition) {
                    replyReveal = .init(id: command.id, target: target, objectID: id)
                    dockCoordinator?.activate(canvasWindowID(target.ownerID))
                }
                if command.raiseEventDetail { raiseDetail(for: id, selectionGroup: part.selectionGroup) }
                receipt = ["timelinePartID": partID, "timelineTimeGroup": part.timeGroup, "timelineAxis": window.axis]
            } else {
                timelineDateFocus.removeAll()
            }
            store.temporalAxis = window.axis; store.timeFrom = window.from; store.timeTo = window.to; store.timeCursor = window.cursor
            let message = command.timelineOnly ? "时间轴已选中事件并应用对应时间范围。"
                : "组合内同一时间基准的地图与时间轴已完成筛选；原始资料未改写。"
            store.acknowledgeViewCommand(command, message: message, extra: receipt)
        }
    }
    private func raiseDetail(for eventID: String, selectionGroup: String) {
        guard let composition, composition.canvasMapPart != nil,
              let root = composition.layout.first(where: { $0.id == composition.rootID }) else { return }
        guard selections[selectionGroup]?.contains(eventID) == true else { return }
        for id in root.children.dropFirst() where !dockedWindows.contains(canvasWindowID(id)) {
            guard let node = composition.layout.first(where: { $0.id == id }), canvasCardIsVisible(node, in: composition),
                  composition.visibleParts(inLayout: id, selectedTabs: tabs).contains(where: { part in
                      selectionGroup == part.selectionGroup && !collapsed.contains(part.id) && isSelectionDetail(part, nodeID: id, in: composition)
                  }) else { continue }
            dockCoordinator?.activate(canvasWindowID(id))
            break
        }
    }
    private func finishFocusCommand(error: String? = nil) {
        guard let command = pendingFocusCommand else { return }
        defer { pendingFocusCommand = nil; pendingFocusGroup = nil }
        guard store.workspaceAICommand?.id == command.id, isActive, !embedded, definition?.id == store.route else { return }
        if let error { store.acknowledgeViewCommand(command, status: "conflict", message: "组合选择未完成：" + error); return }
        guard let args = try? JSONSerialization.jsonObject(with: command.arguments) as? [String: Any],
              let id = args["objectID"] as? String, let group = pendingFocusGroup, selections[group]?.contains(id) == true else {
            store.acknowledgeViewCommand(command, status: "conflict", message: "组合未保留本次目标选择，没有宣称点选成功。")
            return
        }
        store.acknowledgeViewCommand(command, message: "已在当前组合中选中共享对象，关联元件已更新；保存资料与时间范围未改写。")
    }
    private func matches(_ owner: RefreshOwner, store: AppStore) -> Bool {
        guard let book = store.book, store.libraryRootURL.path == owner.libraryRoot,
              book.id == owner.bookID, book.sourceHash == owner.sourceHash,
              store.currentBookRevision == owner.revision, composition == owner.definition,
              readingContext == owner.context, (embedded ? nil : store.componentDataScopeID) == owner.componentScopeID,
              store.selectedUnitID == owner.boundaryUnitID,
              (book.temporalKnowledge?.profile?.avoidsSpoilers ?? true) == owner.avoidsSpoilers,
              currentScope == owner.currentScope else { return false }
        // temporalBoundary is a function of this publication, selected unit and
        // spoiler policy. Compare those inputs without rebuilding its full-book
        // unit whitelist for every body evaluation or cursor frame. The exact
        // frozen boundary remains part of owner/prepared input.
        // A non-nil stamp identifies the captured publication. Nil never proves
        // snapshot equality: the caller also requires the active generation and
        // revision/context/boundary event gates above before publishing.
        if let stamp = owner.publicationStamp { return book.publicationStamp == stamp }
        return book.publicationStamp == nil
    }
    private func ownsProjection(_ owner: RefreshOwner?) -> Bool {
        guard isActive, let owner, displayedOwner == owner, embedded || definition?.id == store.route else { return false }
        return matches(owner, store: store)
    }
    private func refresh(includeBaseline: Bool = true, retainingContent: Bool = false) {
        guard isActive else { cancelRefresh(); return }
        guard let book = store.book, let composition else {
            cancelRefresh()
            clearPrepared(); displayedOwner = nil
            projections = [:]; baseline = [:]; baselineSelection = nil; baselineOwner = nil; validatedComposition = nil; validatedBookID = nil; issue = nil; return
        }
        if embedded, selections.isEmpty, let id = readingContext.objectID {
            for source in composition.sources { selections[source.selectionGroup] = [id] }
        }
        let selection = selectionState, times = points, ranges = windows, modes = mapModes
        // Explicit commands and SwiftUI's selection/clock observers can ask
        // for the same projection. Do not cancel/re-publish it after its time
        // command has already acknowledged, invalidating a following map fit.
        if let requested = requestedProjection, matches(requested.owner, store: store),
           requested.selection == selection, requested.times == times,
           requested.windows == ranges, requested.mapModes == modes {
            // A repeated command still needs its own acknowledgment. When a
            // worker is running it will acknowledge after commit; otherwise
            // the identical projection has already committed.
            if refreshTask == nil { finishTimeCommand(); finishFocusCommand() }
            return
        }
        cancelRefresh()
        let owner: RefreshOwner
        let retainedPrepared: CompositionRuntime.PreparedCompositionInput?
        if let prior = preparedOwner, matches(prior, store: store) { owner = prior; retainedPrepared = preparedInput }
        else {
            clearPrepared()
            retainedPrepared = nil
            owner = RefreshOwner(libraryRoot: store.libraryRootURL.path, bookID: book.id, sourceHash: book.sourceHash,
                publicationStamp: book.publicationStamp, revision: store.currentBookRevision, definition: composition,
                context: readingContext, boundary: store.temporalBoundary, currentScope: currentScope,
                boundaryUnitID: store.selectedUnitID, avoidsSpoilers: book.temporalKnowledge?.profile?.avoidsSpoilers ?? true,
                componentScopeID: embedded ? nil : store.componentDataScopeID)
        }
        let generation = refreshGeneration
        requestedProjection = ProjectionRequest(owner: owner, selection: selection, times: times, windows: ranges, mapModes: modes)
        if !embedded { publishPreparation(.pending) }
        let sourceSnapshot = embedded ? nil : store.activeComponentView?.snapshot
        let baselineMatches = baselineOwner.map { matches($0, store: store) } ?? false
        let retainedBaseline = !includeBaseline && baselineSelection == selection && baselineMatches ? baseline : nil
        if !retainingContent {
            mapCameras = settledMapCameras
            displayedOwner = nil
            projections = [:]; baseline = [:]; baselineSelection = nil; baselineOwner = nil; validatedComposition = nil; validatedBookID = nil
        }
        issue = nil
        refreshTask = Task { [weak store] in
            let worker = Task.detached(priority: .userInitiated) {
                let prepared = try retainedPrepared ?? CompositionRuntime.prepare(composition, in: book, context: owner.context,
                    currentScope: owner.currentScope, boundary: owner.boundary, sourceSnapshot: sourceSnapshot)
                let baseline = try retainedBaseline ?? CompositionRuntime.project(prepared, selections: selection.focus, selectionContexts: selection.contexts)
                try Task.checkCancellation()
                let projections: [String: CompositionProjection]
                if times.isEmpty && ranges.isEmpty { projections = baseline }
                else { projections = try CompositionRuntime.project(prepared, selections: selection.focus, selectionContexts: selection.contexts, times: times, windows: ranges, mapModes: modes) }
                try Task.checkCancellation()
                return ProjectionResult(prepared: prepared, baseline: baseline, projections: projections)
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, isActive, refreshGeneration == generation, selectionState == selection, points == times, windows == ranges, mapModes == modes,
                      let store, matches(owner, store: store) else { return }
                preparedInput = result.prepared; preparedOwner = owner; displayedOwner = owner
                baseline = result.baseline; baselineSelection = selection; baselineOwner = owner; projections = result.projections
                updateRelationLayouts(in: composition, projections: result.projections)
                for part in composition.parts where part.primitive == .map {
                    if inspectedRoutes[part.id] != nil, inspectedRoute(for: part) == nil { inspectedRoutes[part.id] = nil }
                    if inspectedAreas[part.id] != nil, inspectedArea(for: part) == nil { inspectedAreas[part.id] = nil }
                }
                validatedComposition = composition; validatedBookID = book.id; issue = nil; refreshTask = nil
                mapViewports = [:]; viewportGeneration &+= 1
                // The prior generation may have reported ready while these
                // projections were preparing. Acknowledge the new time data
                // only with its map observation pending, so an immediate fit
                // waits for this generation instead of rejecting empty maps.
                if !embedded {
                    let waitsForMap = composition.parts.contains { $0.primitive == .map }
                    publishCurrentMapState(waitsForMap ? .pending : .ready)
                }
                finishTimeCommand()
                finishFocusCommand()
            } catch is CancellationError {
                if refreshGeneration == generation { refreshTask = nil; requestedProjection = nil }
            } catch {
                guard !Task.isCancelled, isActive, refreshGeneration == generation, selectionState == selection, points == times, windows == ranges, mapModes == modes,
                      let store, matches(owner, store: store) else { return }
                displayedOwner = nil
                projections = [:]; baseline = [:]; baselineSelection = nil; baselineOwner = nil; validatedComposition = nil; validatedBookID = nil
                issue = error.localizedDescription; refreshTask = nil; requestedProjection = nil
                publishPreparation(.failed)
                finishTimeCommand(error: error.localizedDescription)
                finishFocusCommand(error: error.localizedDescription)
            }
        }
    }
    private func publishPreparation(_ status: ReadingWorkspaceObservationStatus) {
        guard !embedded, isActive, definition?.id == store.route else { return }
        guard composition?.parts.contains(where: { $0.primitive == .map }) == true else { store.renderedCompositionState = nil; return }
        store.renderedCompositionState = .init(contextID: store.readingVisibilityContextID, projectionID: requestedProjection?.id,
            selectedIDs: [], maps: [], clocks: [], observationStatus: status)
    }
    private func publishMap(_ value: ReadingMapViewport?, status: ReadingWorkspaceObservationStatus, partID: String, generation: UInt64) {
        guard !embedded, isActive, definition?.id == store.route, refreshTask == nil, generation == viewportGeneration,
              let owner = displayedOwner, matches(owner, store: store) else {
            store.mapObservationProbe?(partID, "parent.reject", "status=\(status.rawValue),active=\(isActive),refresh=\(refreshTask != nil),generation=\(generation)/\(viewportGeneration),owner=\(displayedOwner != nil)")
            return
        }
        store.mapObservationProbe?(partID, "parent.accept", "status=\(status.rawValue),generation=\(generation)")
        if let value { mapViewports[partID] = value } else { mapViewports[partID] = nil }
        // No stale observation while a camera is moving. Other parts cannot
        // turn the missing observation into an assertion that the map is empty.
        publishCurrentMapState(status)
        if status == .ready || status == .empty, pendingMapCommand == nil, pendingFocusCommand == nil,
           let command = store.workspaceAICommand, ["map_fit_objects", "view_focus"].contains(command.name),
           store.workspaceAIResponses[command.id] == nil {
            receiveViewCommand(command)
        }
    }
    private func publishCurrentMapState(_ status: ReadingWorkspaceObservationStatus) {
        // The projection's clock and selection are committed even while its
        // new map awaits a camera observation. Keep that renderer-owned state
        // so a following action does not silently choose a different axis.
        let windows = clocks.keys.sorted().compactMap { key -> ReadingViewTimeWindow? in
            guard let clock = clocks[key], let axis = clock.axis, let from = clock.lower, let to = clock.upper, let current = clock.cursor else { return nil }
            return ReadingViewTimeWindow(groupID: key, axis: axis, from: from, to: to, current: current)
        }
        store.renderedCompositionState = RenderedCompositionState(contextID: store.readingVisibilityContextID, projectionID: requestedProjection?.id,
            selectedIDs: Array(Set(selections.values.flatMap { $0 } + selectionState.contexts.values.flatMap { $0 })).sorted(),
            maps: mapViewports.keys.sorted().compactMap { mapViewports[$0] }, clocks: windows,
            observationStatus: status == .empty && !mapViewports.isEmpty ? .ready : status,
            presentation: currentPresentation(), readContents: currentWorkbenchReader(),
            readingPosition: .init(selection: selectionState, clocks: clocks, cameras: settledMapCameras, framing: mapFraming, tabs: tabs,
                closed: closedPanels, collapsed: collapsed, expandedTimelines: expandedTimelines, timelineBounds: timelineRevealedBounds,
                timelineBrowsing: timelineBrowsing, timelineIntervals: timelineIntervals, timelineEventLists: timelineEventLists,
                inspectedRoutes: inspectedRoutes, inspectedAreas: inspectedAreas, inspectedGraphEdges: inspectedGraphEdges,
                mostRecentArrow: mostRecentArrow,
                relationLayouts: relationLayouts,
                mapDetailIntents: mapDetailIntents, canvasAnchors: canvasAnchors,
                nearbyReadingOrigin: nearbyReadingOrigin, openedReadingPanels: openedReadingPanels, pageScroll: pageScroll))
    }
    private var settledMapCameras: [String: MapCameraPosition] {
        var restored = mapCameras
        for (id, camera) in mapCameras {
            if let settled = mapFraming[id]?.settledCamera, settled.request == camera {
                restored[id] = settled.position
            }
        }
        return restored
    }
    private func openParts(in composition: CompositionDefinition, omitting: Set<String> = []) -> [CompositionPart] {
        func openParts(_ layoutID: String) -> [CompositionPart] {
            guard !closedPanels.contains(layoutID), !dockedWindows.contains(canvasWindowID(layoutID)),
                  !omitting.contains(layoutID), let node = composition.layout.first(where: { $0.id == layoutID }) else { return [] }
            switch node.kind {
            case .part:
                return composition.parts.filter { $0.id == node.partID && !collapsed.contains($0.id) }
            case .tabs:
                let selectedTab = tabs[layoutID].flatMap { node.children.contains($0) ? $0 : nil } ?? node.children.first
                return selectedTab.map(openParts) ?? []
            case .overlay:
                return node.children.filter { child in
                    composition.layout.first(where: { $0.id == child }).map { canvasCardIsVisible($0, in: composition) } ?? false
                }.flatMap(openParts)
            case .row, .column:
                return node.children.flatMap(openParts)
            }
        }
        return openParts(composition.rootID)
    }

    private func pageOmissions(in composition: CompositionDefinition, nearby: NearbyReading?) -> Set<String> {
        guard !embedded, composition.canvasMapPart == nil else { return [] }
        let hidden = selectionReadingPanels.compactMap { node -> String? in
            guard !openedReadingPanels.contains(node.id),
                  let part = composition.parts.first(where: { $0.id == node.partID }),
                  (selections[part.selectionGroup]?.count ?? 0) <= 1 else { return nil }
            return node.id
        }
        return composition.layoutOmissions(hiding: Set(hidden).union(closedPanels).union(nearby?.layoutIDs ?? []))
    }

    private func currentWorkbenchReader() -> (() -> ReadingWorkbenchContents)? {
        guard !embedded, isActive, let composition, let book = store.book, let id = definition?.id, id == store.route,
              let owner = displayedOwner, matches(owner, store: store) else { return nil }
        let nearby = nearbyReading(in: composition)
        let parts = openParts(in: composition, omitting: pageOmissions(in: composition, nearby: nearby))
        let titles = Dictionary(uniqueKeysWithValues: parts.map { ($0.id, title($0)) })
        let rangeParts = rangeExcerptPartIDs
        let sourceExcerptTitles = Dictionary(uniqueKeysWithValues: composition.parts.filter { $0.primitive == .sourceExcerpt }.map { ($0.id, title($0)) })
        let projected = projections, timeline = baseline, selected = selections, filtered = filteredPartRecords, activeClocks = clocks
        let expandedLists = timelineEventLists.mapValues(\.panel)
        let inspectedIntervals = timelineIntervals
        let showsInlineTimelineDetails = composition.canvasMapPart == nil
        let units = book.units
        let regionalLayers = mapViewports.compactMapValues(\.crossRegionRouteIDs)
        let mapObservations = mapViewports
        let integratedRoutes = Dictionary(uniqueKeysWithValues: parts.compactMap { part in routeInCard(part).map { (part.id, $0) } })
        let selectedArrow = mostRecentArrow
        let graphDetails = parts.compactMap { part -> ReadingWorkbenchContents.Part? in
            guard let inspected = graphInspection(part) else { return nil }
            let proofs = CompositionEvidencePreview(inspected.edge.evidence, in: book.units)
            let sources = [proofs.primary].compactMap { $0 } + proofs.remaining
            return .init(id: "relation-details-" + part.id, title: "所选关系与原文", primitive: .objectDetail,
                         records: [.connection(inspected.edge)] + sources.prefix(7).map(ReadingWorkbenchContents.Record.source),
                         partial: sources.count > 7)
        }
        let mapDetails = parts.compactMap { map -> ReadingWorkbenchContents.Part? in
            guard map.primitive == .map, !dockedWindows.contains(canvasWindowID("map-details-" + map.id)) else { return nil }
            let detailID = "map-details-" + map.id
            if let area = inspectedArea(for: map) {
                return .init(id: detailID, title: "范围和出处", primitive: .objectDetail,
                    records: [.area(area.eventID, area.timeMatch)] + area.evidence.map { .source($0) },
                    openMapCard: .area(eventID: area.eventID))
            } else if let route = fallbackRoute(map) {
                return .init(id: detailID, title: "行动与原文依据", primitive: .objectDetail,
                    records: [.route(route.relationID, route.timeMatch, versionID: route.id)] + route.evidence.map { .source($0) },
                    openMapCard: .route(relationID: route.relationID, versionID: route.id))
            } else if map.id == composition.canvasMapPart?.id, let point = fallbackPoint(map, in: composition) {
                let event = event(for: point, map: map)
                let sources = event?.eventCardSources(in: book) ?? point.evidence.map(ReadingEvidenceDestination.quotation)
                return .init(id: detailID, title: point.title, primitive: .objectDetail,
                    records: [.object(point.targetID)] + sources.map { .source($0.evidence) },
                    openEventCard: event.map { .init(eventID: $0.id, sources: sources) })
            }
            return nil
        }
        let bookID = book.id, sourceHash = book.sourceHash
        return {
            var panels = parts.compactMap { part -> ReadingWorkbenchContents.Part? in
                guard let data = (rangeParts.contains(part.id) ? timeline : projected)[part.sourceID] else { return nil }
                var records: [ReadingWorkbenchContents.Record]; var partial = data.partial
                var timelineFocus: ReadingWorkbenchContents.TimelineFocus?
                var openEvent: ReadingWorkbenchContents.OpenEventCard?
                switch part.primitive {
                case .map:
                    let routeData = part.mapRouteProjection(in: projected)
                    let routes = routeData?.mapRoutes ?? data.mapRoutes
                    records = data.mapPoints.map { .object($0.targetID) } + routes.map { .route($0.relationID, $0.timeMatch, versionID: $0.id) }
                        + data.mapAreas.map { .area($0.eventID, $0.timeMatch) }
                    if routeData?.partial == true { partial = true }
                case .timeline:
                    let sources = [part.sourceID] + (part.timelineTracks ?? []).map(\.sourceID)
                    let items = sources.flatMap { timeline[$0]?.items ?? [] }
                    let extents = items.map { [$0.extent, $0.sourceExtent].compactMap { $0 } }
                    let axes = TemporalAxis.available(extents.flatMap { $0 })
                    let axis = activeClocks[part.timeGroup]?.axis.flatMap { axes.contains($0) ? $0 : nil }
                        ?? TemporalAxis.preferred(for: extents) ?? ""
                    let temporal = TemporalAxis(axis), groups = part.progressGroups ?? []
                    let ordered = CompositionTimelineOrder.ordered(items, on: temporal, groups: groups)
                    records = ordered.compactMap(\.workbenchReference)
                    let main = sources.count == 1 ? ordered
                        : CompositionTimelineOrder.ordered(timeline[part.sourceID]?.items ?? [], on: temporal, groups: groups)
                    let eventIDs = main.filter { $0.kind == "event" }.compactMap(\.objectID)
                    let selection = selected[part.selectionGroup] ?? []
                    let openList = expandedLists[part.id].flatMap {
                        $0.readback(sections: CompositionTimelineOrder.sections(main, on: temporal, groups: groups),
                                    allEventIDs: eventIDs, label: { temporal.label($0, units: units) })
                    }
                    let intervals = inspectedIntervals[part.id].flatMap { inspection in
                        let tracks = (part.timelineTracks ?? []).map {
                            TimelineTrackInput(track: $0, items: timeline[$0.sourceID]?.items ?? [])
                        }
                        let annotations = TimelineTrackInput.annotations(main, tracks: tracks, axis: temporal, groups: groups)
                        return inspection.readback(annotations.visible + (inspection.showsAdditionalMilestones ? annotations.repeated : []))
                    }
                    timelineFocus = .init(axis: axis.isEmpty ? nil : axis, selectedEventIDs: eventIDs.filter(selection.contains),
                                          openList: openList, openIntervals: intervals)
                    if showsInlineTimelineDetails, !axis.isEmpty,
                       let item = timeline[part.sourceID]?.items.first(where: { selection.contains($0.objectID ?? $0.id) }),
                       item.kind == "event", let eventID = item.objectID {
                        openEvent = .init(eventID: eventID, sources: item.eventCardSources(in: book))
                    }
                    partial = sources.contains { timeline[$0]?.partial == true }
                case .objectDetail:
                    let selection = selected[part.selectionGroup] ?? []
                    let item = data.items.first { selection.contains($0.objectID ?? $0.documentID ?? $0.id) }
                        ?? (data.items.count == 1 ? data.items.first : nil)
                    records = (item?.workbenchReference.map { [$0] } ?? []) + (item?.evidence.map { .source($0) } ?? [])
                    if let route = integratedRoutes[part.id] {
                        records.append(.route(route.relationID, route.timeMatch, versionID: route.id))
                        records.append(contentsOf: route.evidence.map { .source($0) })
                    } else if let item, item.kind == "event", let eventID = item.objectID {
                        openEvent = .init(eventID: eventID, sources: item.eventCardSources(in: book))
                    }
                case .sourceExcerpt:
                    records = data.items.flatMap(\.evidence).map { .source($0) }
                case .relations, .documentGraph:
                    records = data.items.compactMap(\.workbenchReference) + data.edges.map { .connection($0) }
                case .objectList, .table:
                    let all = data.items.compactMap(\.workbenchReference)
                    if let filtered = filtered[part.id] {
                        let available = Set(all)
                        records = filtered.filter(available.contains)
                    } else { records = all }
                case .markdown:
                    records = data.items.compactMap(\.workbenchReference)
                }
                let outlineIDs = mapObservations[part.id].flatMap { observed in
                    observed.plottedAreaEventIDs == data.mapAreas.map(\.eventID) ? observed.visibleAreaOutlineEventIDs : nil
                }
                return .init(id: part.id, title: titles[part.id] ?? part.primitive.rawValue, primitive: part.primitive,
                    records: records, partial: partial, crossRegionRouteIDs: regionalLayers[part.id].map { Set($0) },
                    visibleAreaOutlineEventIDs: outlineIDs.map { Set($0) }, timeGroup: part.timeGroup,
                    openMapCard: integratedRoutes[part.id].map { .route(relationID: $0.relationID, versionID: $0.id) },
                    timelineFocus: timelineFocus, openEventCard: openEvent)
            }
            panels.append(contentsOf: mapDetails)
            panels.append(contentsOf: graphDetails)
            if let part = nearby?.renderedPart { panels.append(part) }
            let mapGroups = Set(composition.parts.filter { $0.primitive == .map }.map(\.timeGroup))
            var timeGroups: [String: Set<String>] = [:]
            for part in composition.parts where part.primitive == .timeline {
                for item in timeline[part.sourceID]?.items ?? [] where item.kind == "event" {
                    if let id = item.objectID { timeGroups[id, default: []].insert(part.timeGroup) }
                }
            }
            let navigable = timeGroups.compactMap { id, groups in
                groups.count == 1 && groups.isSubset(of: mapGroups) ? id : nil
            }.sorted()
            let timelineDates = timeGroups.compactMap { id, groups in groups.count == 1 ? id : nil }.sorted()
            let observesFocus = composition.parts.contains { $0.primitive == .timeline || $0.primitive == .objectDetail }
                || mapDetails.contains { $0.openEventCard != nil }
            let openArrow = selectedArrow.flatMap { arrow -> ReadingWorkbenchContents.OpenArrow? in
                switch arrow {
                case .relation(let partID, let edgeID):
                    return graphDetails.contains { part in
                        part.id == "relation-details-" + partID && part.records.contains {
                            if case .connection(let edge) = $0 { return edge.id == edgeID }; return false
                        }
                    } ? arrow : nil
                case .mapRoute(let partID, let versionID):
                    guard panels.contains(where: { $0.id == partID }) else { return nil }
                    return panels.contains { part in
                        guard case .route(_, let shownVersion) = part.openMapCard else { return false }
                        return shownVersion == versionID
                    } ? arrow : nil
                }
            }
            return ReadingWorkbenchContents(bookID: bookID, sourceHash: sourceHash, rendererID: id, parts: panels,
                                            navigableEventIDs: navigable, timelineDateEventIDs: timelineDates, observesReadingFocus: observesFocus,
                                            rangeSourcePanelIDs: rangeParts.sorted(), sourceExcerptTitles: sourceExcerptTitles, mostRecentArrow: openArrow)
        }
    }
    private struct NearbyReading {
        struct Pane {
            let part: CompositionPart
            let layoutID: String
            let title: String
        }
        let item: CompositionItem
        let proof: Evidence?
        let additionalEvidence: [Evidence]
        let detail: Pane?
        let excerpt: Pane?
        let preparing: Bool
        var layoutIDs: Set<String> { Set([detail?.layoutID, excerpt?.layoutID].compactMap { $0 }) }
        var renderedPart: ReadingWorkbenchContents.Part? {
            guard !preparing, let pane = detail ?? excerpt else { return nil }
            let sources = proof.map { [ReadingWorkbenchContents.Record.source($0)] } ?? []
            let records = (detail == nil ? [] : item.workbenchReference.map { [$0] } ?? []) + sources
            let event = detail != nil && item.kind == "event" ? item.objectID.map {
                ReadingWorkbenchContents.OpenEventCard(eventID: $0, evidence: (proof.map { [$0] } ?? []) + additionalEvidence)
            } : nil
            return .init(id: pane.part.id, title: pane.title, primitive: pane.part.primitive,
                         records: records, partial: true, timeGroup: pane.part.timeGroup, openEventCard: event)
        }
    }

    private func nearbyReading(in composition: CompositionDefinition) -> NearbyReading? {
        guard !embedded, composition.canvasMapPart == nil,
              let origin = composition.parts.first(where: { $0.id == nearbyReadingOrigin }),
              let focused = selections[origin.selectionGroup], focused.count == 1, let selected = focused.first else { return nil }
        let mounted = openParts(in: composition)
        guard mounted.contains(where: { $0.id == origin.id }) else { return nil }
        func focusedItem(_ part: CompositionPart) -> CompositionItem? {
            projections[part.sourceID]?.items.first { ($0.objectID ?? $0.documentID ?? $0.id) == selected }
        }
        let preparing = baselineSelection != selectionState || refreshTask != nil
        let following = Set(selectionReadingPanels.map(\.id))
        var detail: NearbyReading.Pane?, excerpt: NearbyReading.Pane?
        var subject: CompositionItem?, evidence: [Evidence] = []
        for part in mounted where part.id != origin.id && part.selectionGroup == origin.selectionGroup && part.timeGroup == origin.timeGroup {
            let selectsDetail = part.primitive == .objectDetail && detail == nil
            let selectsExcerpt = part.primitive == .sourceExcerpt && excerpt == nil
                && composition.sources.first(where: { $0.id == part.sourceID })?.relation == .selected
            guard selectsDetail || selectsExcerpt,
                  let node = composition.layout.first(where: { $0.kind == .part && $0.partID == part.id }),
                  following.contains(node.id) || compactReadingPage else { continue }
            if openedReadingPanels.contains(node.id) { return nil }
            let item = preparing ? nil : focusedItem(part)
            guard preparing || item != nil else { continue }
            let pane = NearbyReading.Pane(part: part, layoutID: node.id, title: title(part))
            if selectsDetail { detail = pane; subject = item }
            else { excerpt = pane; evidence = item?.evidence ?? [] }
        }
        guard detail != nil || excerpt != nil, let item = subject ?? focusedItem(origin) else { return nil }
        let proofs = CompositionEvidencePreview((subject?.evidence ?? []) + evidence, in: store.book?.units ?? [])
        // The pending card can keep its place during async projection, but the
        // previous selection never supplies the next selection's source link.
        return .init(item: item, proof: proofs.primary, additionalEvidence: proofs.remaining, detail: detail, excerpt: excerpt, preparing: preparing)
    }

    private func reportFilteredRecords(_ records: [ReadingWorkbenchContents.Record]?, from partID: String) {
        guard !embedded, filteredPartRecords[partID] != records else { return }
        filteredPartRecords[partID] = records
        publishPresentationChange()
    }
    private func currentPresentation() -> ReadingPresentationLayout? {
        guard !embedded, let composition, let map = composition.canvasMapPart,
              validatedComposition == composition, let owner = displayedOwner, matches(owner, store: store),
              let root = composition.layout.first(where: { $0.id == composition.rootID }) else { return nil }
        let visible = Set(root.children.dropFirst().filter { id in !dockedWindows.contains(canvasWindowID(id)) && (composition.layout.first(where: { $0.id == id }).map { canvasCardIsVisible($0, in: composition) } ?? false) })
        let frames = canvasFrames(composition, in: canvasSize, visible: visible)
        guard var layout = ReadingPresentationLayout.canvas(composition, viewport: canvasSize, frames: frames,
                 collapsed: collapsed, selectedTabs: tabs) else { return nil }
        let detailID = "map-details-" + map.id
        let area = inspectedArea(for: map) != nil
        let context: ReadingPresentationLayout.MapDetails? = area ? .area : fallbackRoute(map) != nil ? .route
            : fallbackPoint(map, in: composition) != nil ? .point : nil
        if let context, !dockedWindows.contains(canvasWindowID(detailID)), !layout.parts.contains(where: { $0.partID == detailID }) {
            let frame = mapDetailFrame(for: map, id: detailID, isArea: area, in: canvasSize, avoiding: Array(frames.values),
                                       timelineSpace: canvasTimelineSpace(in: composition, frames: frames, size: canvasSize))
            if let panel = ReadingPresentationLayout.floatingPart(id: detailID, primitive: .objectDetail,
                     frame: frame, viewport: canvasSize, mapDetails: context) {
                if layout.parts.count == 12 { layout.parts.removeLast(); layout.partial = true }
                layout.parts.append(panel)
            }
        }
        return layout
    }
    private func publishPresentationChange() {
        guard !embedded, isActive, definition?.id == store.route, refreshTask == nil,
              let status = store.renderedCompositionState?.observationStatus else { return }
        publishCurrentMapState(status)
    }
    private func select(_ id: String, from part: CompositionPart, extending: Bool? = nil) {
        let group = part.selectionGroup
        guard let source = composition?.sources.first(where: { $0.id == part.sourceID }) else { return }
        // Derived lists browse details, rather than replacing their own filter
        // seed. Mixed map/graph selectors also preserve that seed when the
        // clicked result belongs to a related projection, not the seed list.
        let contextSource = selectionState.contextSources[group]
        let seedContains = contextSource.flatMap { projections[$0] }?.items.contains { ($0.objectID ?? $0.id) == id } ?? false
        let relatedResult = composition?.sources.contains { candidate in
            candidate.selectionGroup == group && candidate.relation != .none && candidate.relation != .selected
                && projections[candidate.id]?.items.contains(where: { ($0.objectID ?? $0.id) == id }) == true
        } == true
        let preserve = source.relation != .none || (contextSource != nil && contextSource != source.id && !seedContains && relatedResult)
        clearRouteInspections(groups: [group])
        closeAreaInspectors(in: group, keeping: id)
        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) {
            inspectedGraphEdges.removeAll()
            if !embedded, composition?.canvasMapPart == nil {
                nearbyReadingOrigin = part.id
                readingPanelToReveal = nil
            }
            selectionState.select(id, group: group, sourceID: source.id, preservingContext: preserve,
                extending: extending ?? NSEvent.modifierFlags.contains(.command))
        }
    }
    private func clearRouteInspections(groups: Set<String>, timeGroups: Bool = false) {
        for part in composition?.parts ?? [] where part.primitive == .map && groups.contains(timeGroups ? part.timeGroup : part.selectionGroup) {
            inspectedRoutes[part.id] = nil
            mapDetailIntents[part.id] = nil
        }
    }
    private func setClock(_ clock: CompositionClock, for group: String) {
        guard clocks[group] != clock else { return }
        clearRouteInspections(groups: [group], timeGroups: true)
        for part in composition?.parts ?? [] where part.timeGroup == group { timelineDateFocus[part.id] = nil }
        clocks[group] = clock
    }
    private func dismissMapDetails(forParts ids: Set<String>) {
        let groups = Set((composition?.parts ?? []).filter { ids.contains($0.id) && $0.primitive == .objectDetail }.map(\.selectionGroup))
        for part in composition?.parts ?? [] where part.primitive == .map && groups.contains(part.selectionGroup) {
            mapDetailIntents[part.id] = .dismissed
        }
    }
    private func unavailableDetailParts(in definition: CompositionDefinition) -> Set<String> {
        let dockedParts = definition.layout.filter { dockedWindows.contains(canvasWindowID($0.id)) }
            .flatMap { definition.parts(inLayout: $0.id).map(\.id) }
        return collapsed.union(dockedParts)
    }
    private func routeDetailOwner(_ mapPart: CompositionPart) -> String? {
        guard !embedded, let composition, let route = inspectedRoute(for: mapPart) else { return nil }
        return CompositionRouteContext.detailPartID(eventID: route.eventID, mapPartID: mapPart.id, definition: composition,
            projections: projections, selectedIDs: selections[mapPart.selectionGroup] ?? [], collapsed: unavailableDetailParts(in: composition), selectedTabs: tabs)
    }
    private func fallbackRoute(_ mapPart: CompositionPart) -> SpatialRoute? {
        guard inspectedArea(for: mapPart) == nil, mapDetailIntents[mapPart.id] != .dismissed, routeDetailOwner(mapPart) == nil else { return nil }
        return inspectedRoute(for: mapPart)
    }
    private func fallbackPoint(_ part: CompositionPart, in composition: CompositionDefinition) -> CompositionMapPoint? {
        guard inspectedArea(for: part) == nil, inspectedRoute(for: part) == nil else { return nil }
        let ids = selections[part.selectionGroup] ?? []
        return projections[part.sourceID]?.mapPoints.first { point in
            ids.contains(point.targetID) && CompositionRouteContext.pointNeedsFallback(objectID: point.targetID,
                mapPartID: part.id, definition: composition, projections: projections, selectedIDs: ids,
                collapsed: unavailableDetailParts(in: composition), selectedTabs: tabs,
                explicitlyRequested: mapDetailIntents[part.id] == .requested, dismissed: mapDetailIntents[part.id] == .dismissed)
        }
    }
    private func event(for point: CompositionMapPoint, map: CompositionPart) -> CompositionItem? {
        guard point.kind == "eventLocation" else { return nil }
        return projections[map.sourceID]?.items.first { $0.kind == "event" && $0.objectID == point.targetID }
    }
    private func inspectedRoute(for part: CompositionPart) -> SpatialRoute? {
        guard let id = inspectedRoutes[part.id] else { return nil }
        return part.mapRouteProjection(in: projections)?.mapRoutes.first { $0.id == id }
    }
    private func inspectedArea(for part: CompositionPart) -> SpatialArea? {
        guard let event = inspectedAreas[part.id] else { return nil }
        return projections[part.sourceID]?.mapAreas.first { $0.id == event }
    }
    private func closeAreaInspectors(in group: String, keeping event: String? = nil) {
        for part in composition?.parts ?? [] where part.primitive == .map && part.selectionGroup == group {
            if let active = inspectedAreas[part.id], active != event { inspectedAreas[part.id] = nil }
        }
    }
    private func isSelectionDetail(_ part: CompositionPart, nodeID: String, in composition: CompositionDefinition) -> Bool {
        guard [.objectDetail, .sourceExcerpt].contains(part.primitive), !isRangeExcerptPanel(nodeID) else { return false }
        return composition.layout.first { $0.id == nodeID }?.presentation == .contextual
            || composition.sources.first { $0.id == part.sourceID }?.relation == .selected
    }
    private func routeInCard(_ part: CompositionPart) -> SpatialRoute? {
        for map in composition?.parts ?? [] where map.primitive == .map && routeDetailOwner(map) == part.id {
            return inspectedRoute(for: map)
        }
        return nil
    }
    private func presentStage(_ id: String, from part: CompositionPart, revealPanels: Bool = false) {
        guard !embedded, store.activeComponentView?.snapshot != nil else {
            if let item = baseline[part.sourceID]?.items.first(where: { ($0.objectID ?? $0.id) == id }),
               let window = ReadingEventPresentationPlan.presentationWindow(recorded: item.extent, source: item.sourceExtent,
                                                                            preferredAxis: clocks[part.timeGroup]?.axis) {
                setClock(CompositionClock(axis: window.axis, lower: window.from, upper: window.to,
                    cursor: window.cursor, mapMode: clocks[part.timeGroup]?.mapMode ?? .instant), for: part.timeGroup)
                select(id, from: part)
            }
            return
        }
        stagePresentationTask?.cancel()
        stagePresentationTask = Task { [weak store] in
            guard let store else { return }
            do { _ = try await store.presentUserReadingEvent(id, revealPanels: revealPanels, timelinePartID: part.id) }
            catch is CancellationError { }
            catch { if !Task.isCancelled { store.activity = "阶段切换未完成：" + error.localizedDescription } }
        }
    }

    private func canvasCardOwner(_ partID: String) -> String? {
        guard let composition, composition.canvasMapPart != nil,
              let root = composition.layout.first(where: { $0.id == composition.rootID }) else { return nil }
        return root.children.dropFirst().first { composition.parts(inLayout: $0).contains { $0.id == partID } }
    }
    private func moveCanvasCard(_ partID: String, delta: CGSize, ended: Bool) {
        guard let composition, let ownerID = canvasCardOwner(partID), canvasSize.width > 0, canvasSize.height > 0,
              let root = composition.layout.first(where: { $0.id == composition.rootID }) else { return }
        let visible = Set(root.children.dropFirst().filter { id in composition.layout.first(where: { $0.id == id }).map { canvasCardIsVisible($0, in: composition) } ?? false })
        let frames = canvasFrames(composition, in: canvasSize, visible: visible)
        guard let frame = frames[ownerID] else { return }
        // Freeze the peers too, before this card becomes a manual obstacle.
        // Otherwise the automatic packer pushes every other card on each drag.
        rememberCanvasFrames(frames, in: canvasSize)
        moveCanvasFloatingCard(ownerID, frame: frame, delta: delta, ended: ended)
    }
    private func moveCanvasFloatingCard(_ ownerID: String, frame: CGRect, delta: CGSize, ended: Bool) {
        if cardDrag?.ownerID != ownerID {
            cardDrag = CanvasCardDrag(ownerID: ownerID, origin: frame.origin, previous: canvasCardPositions[ownerID])
        }
        guard let drag = cardDrag else { return }
        let moved = CompositionCanvasLayout.positioned(size: frame.size,
            origin: CGPoint(x: drag.origin.x + delta.width, y: drag.origin.y + delta.height), in: canvasSize)
        canvasCardPositions[ownerID] = CGPoint(x: moved.minX / canvasSize.width, y: moved.minY / canvasSize.height)
        if ended { cardDrag = nil; saveCanvasPositions(); publishPresentationChange() }
    }
    private func cancelCanvasCardDrag() {
        guard let drag = cardDrag else { return }
        canvasCardPositions[drag.ownerID] = drag.previous
        cardDrag = nil; publishPresentationChange()
    }
    private func resetCanvasCard(_ partID: String) {
        guard let owner = canvasCardOwner(partID) else { return }
        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { resetCanvasPlacement(owner) }
        saveCanvasPositions()
        publishPresentationChange()
    }

    private func canvasResizeHandles(_ id: String, frame: CGRect, title: String) -> some View {
        FloatingPanelResizeHandles(title: title, epoch: resizeEpoch,
            begin: {
                cancelCanvasCardDrag()
                cardResize = CanvasCardResize(ownerID: id, frame: frame,
                    previousPosition: canvasCardPositions[id], previousSize: canvasCardSizes[id])
            }, resize: { delta, direction, ended in
                guard let start = cardResize, start.ownerID == id else { return }
                let resized = FloatingPanelResizeGeometry.resizedFrame(from: start.frame, delta: delta, direction: direction,
                    in: CompositionCanvasLayout.resizeBounds(in: canvasSize), minimum: CGSize(width: composition?.visibleParts(inLayout: id, selectedTabs: tabs).contains(where: { $0.primitive == .timeline }) == true ? 420 : 280, height: 180))
                var transaction = Transaction(); transaction.animation = nil
                withTransaction(transaction) {
                    canvasCardPositions[id] = CGPoint(x: resized.minX / max(1, canvasSize.width), y: resized.minY / max(1, canvasSize.height))
                    canvasCardSizes[id] = resized.size
                    if ended { cardResize = nil; saveCanvasPositions(); publishPresentationChange() }
                }
            }, cancel: cancelCanvasResize)
    }
    private func cancelCanvasResize() {
        if let start = cardResize {
            canvasCardPositions[start.ownerID] = start.previousPosition
            canvasCardSizes[start.ownerID] = start.previousSize
            cardResize = nil; publishPresentationChange()
        }
        resizeEpoch &+= 1
    }

    /// Resolve natural height through the actual selected branch. Horizontal
    /// siblings share a row; tabs and columns add their own visible chrome.
    private func naturalLayoutHeight(_ id: String, in value: CompositionDefinition, width: CGFloat, depth: Int = 0) -> CGFloat? {
        guard depth < 48, let node = value.layout.first(where: { $0.id == id }) else { return nil }
        if node.kind == .part {
            guard let part = value.parts.first(where: { $0.id == node.partID }) else { return nil }
            if collapsed.contains(part.id) { return TimelinePanelMetrics.headerHeight }
            if part.primitive == .timeline, let height = timelineContentHeights[part.id] {
                return height + TimelinePanelMetrics.headerHeight + 1
            }
            return partContentHeights[part.id]
        }
        if node.kind == .tabs {
            guard let selected = tabs[id].flatMap({ node.children.contains($0) ? $0 : nil }) ?? node.children.first,
                  let height = naturalLayoutHeight(selected, in: value, width: width, depth: depth + 1) else { return nil }
            return height + CompositionCanvasLayout.tabStripHeight(width: width) + CompositionCanvasLayout.tabStripGap(width: width)
        }
        let weights = node.children.map { child in value.layout.first { $0.id == child }?.fraction ?? 1 }
        let total = max(0.001, weights.reduce(0, +))
        let available = max(0, width - CGFloat(max(0, node.children.count - 1)) * 18)
        let horizontal = node.kind == .row && width >= 740 && weights.allSatisfy { available * CGFloat($0 / total) >= 260 }
        let heights = node.children.enumerated().compactMap { index, child in
            naturalLayoutHeight(child, in: value, width: horizontal ? available * CGFloat(weights[index] / total) : width, depth: depth + 1)
        }
        guard heights.count == node.children.count, !heights.isEmpty else { return nil }
        if node.kind == .overlay { return max(440, heights.max() ?? 0) }
        return horizontal ? heights.max() : heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * 18
    }
    /// Local presentation only; manual sizes remain in canvasCardSizes and win.
    private func canvasPresentation(_ original: CompositionDefinition) -> CompositionDefinition {
        var value = original
        for index in value.layout.indices {
            let node = value.layout[index]
            let width = canvasCardSizes[node.id]?.width ?? min(760, max(260, canvasSize.width * (node.fraction ?? 0.4)))
            guard let height = naturalLayoutHeight(node.id, in: original, width: width), height.isFinite else { continue }
            let timeline = original.visibleParts(inLayout: node.id, selectedTabs: tabs).first { $0.primitive == .timeline }
            let compact = timeline.map { !expandedTimelines.contains($0.id) && timelineShelves[$0.id] != .intervalDetails } ?? false
            let maximum: CGFloat = compact ? 360 : 640
            value.layout[index].preferredHeight = Double(PanelContentSizing.height(natural: height, fallback: 336, minimum: 60, maximum: maximum))
        }
        return value
    }
    private func contentHeightChanged(_ height: CGFloat, partID: String, timeline: Bool = false) {
        let old = timeline ? timelineContentHeights[partID] : partContentHeights[partID]
        guard PanelContentSizing.changed(from: old, to: height) else { return }
        withAnimation(cardDrag == nil && cardResize == nil ? ReadingPanelMotion.sizing(reduce: reduceMotion) : nil) {
            if timeline { timelineContentHeights[partID] = height } else { partContentHeights[partID] = height }
        }
    }
    private func canvasFrames(_ composition: CompositionDefinition, in size: CGSize, visible: Set<String>) -> [String: CGRect] {
        CompositionCanvasLayout.frames(in: canvasPresentation(composition), viewport: size, collapsed: collapsed,
            visible: visible, anchors: canvasAnchors, selectedTabs: tabs, positions: canvasCardPositions, sizes: canvasCardSizes,
            expandedTimelines: expandedTimelines, timelineShelves: timelineShelves,
            automaticPositions: automaticCanvas.size == size ? automaticCanvas.origins : [:])
    }
    private func canvas(_ composition: CompositionDefinition, size: CGSize) -> some View {
        let root = composition.layout.first { $0.id == composition.rootID }!
        let mapPart = composition.canvasMapPart!
        let cards = Array(root.children.dropFirst())
        let visible = Set(cards.filter { id in composition.layout.first(where: { $0.id == id }).map { canvasCardIsVisible($0, in: composition) } ?? false })
        let frames = canvasFrames(composition, in: size, visible: visible)
        let area = inspectedArea(for: mapPart)
        let fallbackRoute = fallbackRoute(mapPart)
        let fallbackPoint = fallbackPoint(mapPart, in: composition)
        let visibleFrames = frames.filter { !dockedWindows.contains(canvasWindowID($0.key)) }
        let occupied = cards.compactMap { visibleFrames[$0] }
        let timelineSpace = canvasTimelineSpace(in: composition, frames: visibleFrames, size: size)
        let detailID = "map-details-" + mapPart.id
        let routeFrame = fallbackRoute != nil || fallbackPoint != nil || area != nil
            ? mapDetailFrame(for: mapPart, id: detailID, isArea: area != nil, in: size, avoiding: occupied, timelineSpace: timelineSpace)
            : nil
        let settledFrames = frames.merging(routeFrame.map { [detailID: $0] } ?? [:]) { frame, _ in frame }
        return ZStack(alignment: .topLeading) {
            if let projection = projections[mapPart.sourceID] {
                compositionMap(mapPart, projection: projection, height: size.height, canvas: true,
                    occlusions: occupied + (dockedWindows.contains(canvasWindowID(detailID)) ? [] : [routeFrame].compactMap { $0 }),
                    groupHeightLimit: timelineSpace)
                    .accessibilityIdentifier("composition-map-canvas")
                    .readingSelectionGlint(selected: layoutCardFocus?.requestedID == mapPart.id, radius: 10)
                    .accessibilityValue(layoutCardFocus?.requestedID == mapPart.id ? "已定位" : "")
                    .task(id: pendingPanelCommand?.command.id) {
                        if let focus = layoutCardFocus, focus.requestedID == mapPart.id,
                           pendingPanelCommand?.command.revealLayoutCard == true { finishPanelCommand(layoutID: focus.layoutID) }
                        else if let id = composition.layout.first(where: { $0.id == composition.rootID })?.children.first { finishPanelCommand(layoutID: id) }
                    }
            }
            ForEach(cards, id: \.self) { id in
                if let node = composition.layout.first(where: { $0.id == id }), canvasCardIsVisible(node, in: composition) {
                    let frame = frames[id] ?? .zero
                    Group {
                        if node.kind == .part || node.kind == .tabs {
                            layout(id, in: composition, width: frame.width, height: frame.height, floating: true,
                                dismiss: node.presentation == .contextual && !isRangeExcerptPanel(id) ? { dismiss(node, in: composition) } : nil, pinnedHeader: true)
                        } else {
                            ScrollView {
                                layout(id, in: composition, width: frame.width, floating: true,
                                    dismiss: node.presentation == .contextual ? { dismiss(node, in: composition) } : nil)
                            }.scrollIndicators(.visible)
                        }
                    }.frame(width: frame.width, height: frame.height)
                        .background(Palette.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .readingGlass(radius: 24, prominent: true)
                        .overlay { if CompositionCanvasLayout.collapsedHeight(in: composition, layoutID: id, width: frame.width, collapsed: collapsed, selectedTabs: tabs) == nil {
                            canvasResizeHandles(id, frame: frame, title: layoutTitle(id, in: composition))
                        } }
                        .accessibilityIdentifier("composition-floating-" + id)
                        .workspaceFloatingWindow(canvasWindowID(id), size: frame.size, title: layoutTitle(id, in: composition))
                        .position(x: frame.midX, y: frame.midY)
                }
            }
            if let area, let frame = routeFrame {
                mapAreaCard(area, for: mapPart, id: detailID, frame: frame)
                    .transition(.opacity.combined(with: .scale(scale: 0.975, anchor: .top)))
            }
            if let route = fallbackRoute, let frame = routeFrame {
                VStack(spacing: 0) {
                    HStack {
                        canvasDetailTitle("行动与原文依据", id: detailID, frame: frame)
                        Button { mapDetailIntents[mapPart.id] = .dismissed; inspectMapRoute(nil, partID: mapPart.id) } label: { Image(systemName: "xmark").frame(width: 40, height: 40) }
                            .buttonStyle(ReadingQuietButtonStyle()).help("关闭路线详情").accessibilityLabel("关闭路线详情")
                    }.padding(.horizontal, 12).padding(.top, 4).readingPanelHeight("header")
                    ScrollView {
                        SpatialRouteDetails(route: route, embedded: true).padding(20).readingPanelHeight()
                    }.scrollBounceBehavior(.basedOnSize)
                }.frame(width: frame.width, height: frame.height)
                    .readingPanelSizing(sizingScopeID("fallback." + detailID)) { height in
                        guard PanelContentSizing.changed(from: fallbackDetailHeights[detailID], to: height) else { return }
                        withAnimation(cardDrag == nil && cardResize == nil ? ReadingPanelMotion.sizing(reduce: reduceMotion) : nil) { fallbackDetailHeights[detailID] = height }
                    }
                    .background(Palette.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .readingGlass(radius: 22)
                    .overlay { canvasResizeHandles(detailID, frame: frame, title: "行动与原文依据") }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("composition-route-details")
                    .workspaceFloatingWindow(canvasWindowID(detailID), size: frame.size, title: "行动与原文依据", icon: "arrow.triangle.turn.up.right.diamond")
                    .position(x: frame.midX, y: frame.midY).zIndex(1)
            }
            if let point = fallbackPoint, let frame = routeFrame {
                VStack(spacing: 0) {
                    HStack {
                        canvasDetailTitle(point.title, id: detailID, frame: frame)
                        Button { mapDetailIntents[mapPart.id] = .dismissed } label: {
                            Image(systemName: "xmark").frame(width: 40, height: 40)
                        }.buttonStyle(ReadingQuietButtonStyle()).help("关闭地图记录详情").accessibilityLabel("关闭地图记录详情")
                    }.padding(.horizontal, 12).padding(.top, 4).readingPanelHeight("header")
                    Divider().opacity(0.4)
                    if let item = event(for: point, map: mapPart) {
                        CompositionObjectDetails(items: [item], selected: [item.id], compact: true, eventCaption: point.subtitle)
                            .id(point.id)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                if !point.subtitle.isEmpty { MarkdownText(markdown: point.subtitle) }
                                CompositionEvidenceList(evidence: point.evidence, sourceFirst: true)
                            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight()
                        }.scrollBounceBehavior(.basedOnSize).id(point.id)
                    }
                }.frame(width: frame.width, height: frame.height)
                    .readingPanelSizing(sizingScopeID("fallback." + detailID)) { height in
                        guard PanelContentSizing.changed(from: fallbackDetailHeights[detailID], to: height) else { return }
                        withAnimation(cardDrag == nil && cardResize == nil ? ReadingPanelMotion.sizing(reduce: reduceMotion) : nil) { fallbackDetailHeights[detailID] = height }
                    }
                    .background(Palette.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .readingGlass(radius: 22)
                    .overlay { canvasResizeHandles(detailID, frame: frame, title: point.title) }
                    .accessibilityIdentifier("composition-map-point-details")
                    .workspaceFloatingWindow(canvasWindowID(detailID), size: frame.size, title: point.title, icon: "doc.text")
                    .position(x: frame.midX, y: frame.midY).zIndex(1)
            }
        }.frame(width: size.width, height: size.height).clipped()
            .environment(\.workspacePageScroll, false)
            .onChange(of: size, initial: true) { _, value in cancelCanvasResize(); canvasSize = value; publishPresentationChange() }
            .onChange(of: settledFrames, initial: true) { _, value in
                // Keep the temporary frame out of the placement memory until
                // the actual detail, including any loaded quotation, is sized.
                let deferred = routeFrame != nil && fallbackDetailHeights[detailID] == nil ? detailID : nil
                rememberCanvasFrames(value, in: size, deferring: deferred)
                // Content-driven sizing is a real presentation change too.
                // Do not leave AI review holding the pre-measurement frame.
                if cardDrag == nil && cardResize == nil { publishPresentationChange() }
            }
    }

    private func canvasTimelineSpace(in composition: CompositionDefinition, frames: [String: CGRect], size: CGSize) -> CGFloat? {
        guard CompositionCanvasLayout.isNarrow(size.width) else { return nil }
        let timelines = frames.compactMap { key, frame in
            composition.visibleParts(inLayout: key, selectedTabs: tabs).contains(where: {
                $0.primitive == .timeline && !collapsed.contains($0.id) && !expandedTimelines.contains($0.id)
            }) ? frame : nil
        }
        return CompositionCanvasLayout.spaceAboveTimeline(timelines, in: size)
    }

    private func mapDetailFrame(for map: CompositionPart, id: String, isArea: Bool, in viewport: CGSize, avoiding: [CGRect], timelineSpace: CGFloat?) -> CGRect {
        let manual = canvasCardSizes[id]
        let availableHeight = max(0, viewport.height - 96)
        let preferredHeight = isArea ? min(460, max(366, viewport.height * 0.54)) : availableHeight
        let avoidTimeline = manual == nil && canvasCardPositions[id] == nil
        let maximumHeight = avoidTimeline ? min(preferredHeight, timelineSpace ?? availableHeight, availableHeight) : availableHeight
        let size = CGSize(width: manual?.width ?? (isArea ? 360 : 380),
            height: PanelContentSizing.height(natural: fallbackDetailHeights[id], manual: manual?.height,
                fallback: 240, minimum: 100, maximum: maximumHeight))
        if let point = canvasPositions(in: viewport)[id] {
            return CompositionCanvasLayout.positioned(size: size, origin: CGPoint(x: point.x * viewport.width, y: point.y * viewport.height), in: viewport)
        }
        return CompositionCanvasLayout.contextual(size: size, near: canvasAnchors[map.selectionGroup], in: viewport, avoiding: avoiding)
    }

    private func mapAreaCard(_ area: SpatialArea, for map: CompositionPart, id: String, frame: CGRect) -> some View {
        VStack(spacing: 0) {
            HStack {
                canvasDetailTitle("范围和出处", id: id, frame: frame)
                Button {
                    withAnimation(ReadingMotion.animation(reduce: reduceMotion)) {
                        inspectedAreas[map.id] = nil
                        selectionState.clear(map.selectionGroup)
                    }
                } label: { Image(systemName: "xmark").frame(width: 40, height: 40) }
                    .buttonStyle(ReadingQuietButtonStyle()).accessibilityLabel("关闭范围详情")
            }.padding(.horizontal, 12).padding(.top, 4).readingPanelHeight("header")
            SpatialAreaDetails(area: area, pinsFirstSource: CompositionCanvasLayout.isCompact(canvasSize) && frame.height < 310,
                               follow: { store.followReadingEvidence($0, from: .area(area.id)) })
        }.frame(width: frame.width, height: frame.height)
            .readingPanelSizing(sizingScopeID("fallback." + id)) { height in
                guard PanelContentSizing.changed(from: fallbackDetailHeights[id], to: height) else { return }
                withAnimation(cardDrag == nil && cardResize == nil ? ReadingPanelMotion.sizing(reduce: reduceMotion) : nil) { fallbackDetailHeights[id] = height }
            }
            .background(Palette.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .readingGlass(radius: 22)
            .overlay { canvasResizeHandles(id, frame: frame, title: "范围和出处") }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composition-area-details")
            .workspaceFloatingWindow(canvasWindowID(id), size: frame.size, title: "范围和出处", icon: "square.dashed")
            .position(x: frame.midX, y: frame.midY).zIndex(1)
    }

    private func sizingScopeID(_ id: String) -> String { (store.workspaceMemoryKey ?? "unbound") + "|composition." + id }
    private func canvasWindowID(_ id: String) -> String { "composition." + (definition?.id ?? "embedded") + "." + id }
    private var canvasMemoryNodeIDs: Set<String> {
        guard let composition, let map = composition.canvasMapPart,
              let root = composition.layout.first(where: { $0.id == composition.rootID }) else { return [] }
        return Set(root.children.dropFirst()).union(["map-details-" + map.id])
    }
    private func restoreCanvasPositions() {
        let scope = store.workspaceMemoryKey
        if canvasMemoryScope != scope { automaticCanvas = .init() }
        canvasMemoryScope = scope
        guard !embedded, let id = definition?.id else { canvasCardPositions = [:]; canvasCardSizes = [:]; return }
        cancelCanvasResize(); cardDrag = nil
        canvasCardPositions = CompositionPanelMemory.positions(in: store.workspaceMemory, viewID: id, nodeIDs: canvasMemoryNodeIDs)
        canvasCardSizes = CompositionPanelMemory.sizes(in: store.workspaceMemory, viewID: id, nodeIDs: canvasMemoryNodeIDs)
    }
    private func canvasPositions(in size: CGSize) -> [String: CGPoint] {
        guard automaticCanvas.size == size else { return canvasCardPositions }
        return automaticCanvas.origins.merging(canvasCardPositions) { _, manual in manual }
    }
    private func rememberCanvasFrames(_ frames: [String: CGRect], in size: CGSize, deferring id: String? = nil) {
        let found = frames.filter { $0.key != id && canvasCardPositions[$0.key] == nil }
        let old = automaticCanvas.size == size ? automaticCanvas.origins : [:]
        let origins = CompositionCanvasLayout.retainingPositions(old, frames: found, viewport: size)
        if automaticCanvas.size != size || origins != automaticCanvas.origins {
            automaticCanvas = .init(size: size, origins: origins)
        }
    }
    private func resetCanvasPlacement(_ id: String) {
        canvasCardPositions[id] = nil; canvasCardSizes[id] = nil; automaticCanvas.origins[id] = nil
    }
    private func saveCanvasPositions() {
        guard !embedded, let id = definition?.id, let scope = canvasMemoryScope else { return }
        let positions = canvasCardPositions, sizes = canvasCardSizes, nodes = canvasMemoryNodeIDs
        store.updateWorkspaceMemory({ CompositionPanelMemory.save(positions, sizes: sizes, viewID: id, nodeIDs: nodes, in: &$0) }, expectedKey: scope)
    }

    private func canvasDetailTitle(_ text: String, id: String, frame: CGRect) -> some View {
        Text(text).font(.system(size: 16, weight: .semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).layoutPriority(1)
            .contentShape(Rectangle()).overlay {
                GraphPointerBridge(enabled: true, movable: true, docksWindow: true,
                    click: { double in if double { resetCanvasPlacement(id); saveCanvasPositions() } },
                    drag: { delta, ended in moveCanvasFloatingCard(id, frame: frame, delta: delta, ended: ended) },
                    cancel: cancelCanvasCardDrag)
            }.help(text + "\n拖动标题移动卡片；双击恢复初始位置。")
    }
    private func canvasCardIsVisible(_ node: CompositionLayoutNode, in composition: CompositionDefinition) -> Bool {
        guard !closedPanels.contains(node.id) else { return false }
        if isRangeExcerptPanel(node.id), let partID = node.partID { return !collapsed.contains(partID) }
        if let focus = layoutCardFocus, focus.ownerID == node.id, focus.isSelected(in: tabs, definition: composition) { return true }
        if node.kind == .part, let map = composition.canvasMapPart, inspectedArea(for: map) != nil,
           let part = composition.parts.first(where: { $0.id == node.partID && $0.selectionGroup == map.selectionGroup }),
           isSelectionDetail(part, nodeID: node.id, in: composition) { return false }
        return CompositionContextualVisibility.isVisible(node, in: composition, projections: projections,
            selections: selections, selectedTabs: tabs)
    }
    private func isRangeExcerptPanel(_ layoutID: String) -> Bool { rangeExcerptPanels.contains { $0.id == layoutID } }

    private func mapRangeExcerptControls(_ map: CompositionPart) -> [CompositionRangeExcerptAction] {
        guard let composition, map.id == composition.canvasMapPart?.id else { return [] }
        return rangeExcerptPanels.compactMap { node in
            guard let partID = node.partID else { return nil }
            let id = node.id, window = canvasWindowID(id)
            let isOpen = !closedPanels.contains(id) && !collapsed.contains(partID) && !dockedWindows.contains(window)
            return .init(id: id, title: layoutTitle(id, in: composition), isOpen: isOpen) {
                withAnimation(ReadingMotion.animation(reduce: reduceMotion)) {
                    if isOpen { collapsed.insert(partID) }
                    else {
                        closedPanels.remove(id)
                        collapsed.remove(partID)
                        _ = dockCoordinator?.restore(window)
                        dockCoordinator?.activate(window)
                    }
                }
            }
        }
    }
    private func dismiss(_ node: CompositionLayoutNode, in composition: CompositionDefinition) {
        if layoutCardFocus?.ownerID == node.id { layoutCardFocus = nil }
        for part in composition.parts(inLayout: node.id) { clearRouteInspections(groups: [part.selectionGroup]); selectionState.clear(part.selectionGroup); canvasAnchors[part.selectionGroup] = nil }
    }
    private func layout(_ id: String, in composition: CompositionDefinition, width: CGFloat, height: CGFloat? = nil, floating: Bool = false, dismiss: (() -> Void)? = nil, pinnedHeader: Bool = false, omitting: Set<String> = []) -> AnyView {
        guard !closedPanels.contains(id), !omitting.contains(id) else { return AnyView(EmptyView()) }
        return AnyView(layoutContent(id, in: composition, width: width, height: height, floating: floating, dismiss: dismiss, pinnedHeader: pinnedHeader, omitting: omitting)
            .id(id)
            .task(id: pendingPanelCommand?.command.id) { finishPanelCommand(layoutID: id) }
            .onDisappear {
                if pendingPanelCommand?.state == .close { finishPanelCommand(layoutID: id) }
            })
    }
    private func layoutContent(_ id: String, in composition: CompositionDefinition, width: CGFloat, height: CGFloat? = nil, floating: Bool = false, dismiss: (() -> Void)? = nil, pinnedHeader: Bool = false, omitting: Set<String>) -> AnyView {
        guard let node = composition.layout.first(where: { $0.id == id }) else { return AnyView(EmptyView()) }
        let children = node.kind == .tabs ? node.children : node.children.filter { !omitting.contains($0) }
        switch node.kind {
        case .part:
            guard let part = composition.parts.first(where: { $0.id == node.partID }) else { return AnyView(EmptyView()) }
            let close: (() -> Void)? = openedReadingPanels.contains(id) ? {
                withAnimation(ReadingMotion.animation(reduce: reduceMotion)) {
                    openedReadingPanels.remove(id)
                    nearbyReadingOrigin = nil
                }
            } : dismiss
            return AnyView(partCard(part, width: width, height: height, floating: floating, dismiss: close, pinnedHeader: pinnedHeader))
        case .column:
            return AnyView(VStack(alignment: .leading, spacing: 18) {
                ForEach(children, id: \.self) { layout($0, in: composition, width: width, floating: floating, dismiss: dismiss, omitting: omitting) }
            })
        case .row:
            let available = max(1, width - CGFloat(max(0, children.count - 1)) * 18)
            let weights = children.map { child in composition.layout.first { $0.id == child }?.fraction ?? 1 }
            let total = max(0.001, weights.reduce(0, +))
            if width < 740 || weights.contains(where: { available * CGFloat($0 / total) < 260 }) {
                return AnyView(VStack(alignment: .leading, spacing: 18) {
                    ForEach(children, id: \.self) { layout($0, in: composition, width: width, floating: floating, dismiss: dismiss, omitting: omitting) }
                })
            }
            return AnyView(HStack(alignment: .top, spacing: 18) {
                ForEach(Array(children.enumerated()), id: \.element) { index, child in
                    let childWidth = available * CGFloat(weights[index] / total)
                    layout(child, in: composition, width: childWidth, floating: floating, dismiss: dismiss, omitting: omitting).frame(width: childWidth)
                }
            })
        case .tabs:
            if children.count == 1, let only = children.first {
                return layout(only, in: composition, width: width, height: height, floating: floating, dismiss: dismiss,
                              pinnedHeader: pinnedHeader, omitting: omitting)
            }
            let selected = tabs[id].flatMap { children.contains($0) ? $0 : nil } ?? children.first
            let compact = !floating && !selectionReadingPanels.isEmpty
            let shortDetail = floating && node.presentation == .contextual && (height ?? .infinity) < 202
            let stripHeight: CGFloat = shortDetail ? 36 : compact ? 42 : CompositionCanvasLayout.tabStripHeight(width: width)
            let gap: CGFloat = shortDetail ? 2 : compact ? 6 : CompositionCanvasLayout.tabStripGap(width: width)
            return AnyView(VStack(alignment: .leading, spacing: gap) {
                if let selected {
                    layoutTabPicker(id, children: children, selected: selected, in: composition, height: stripHeight)
                    let selectedKind = composition.layout.first { $0.id == selected }?.kind
                    if pinnedHeader && selectedKind != .part && selectedKind != .tabs {
                        ScrollView { layout(selected, in: composition, width: width, floating: floating, dismiss: dismiss, omitting: omitting) }.scrollIndicators(.visible)
                    } else {
                        layout(selected, in: composition, width: width, height: height.map { max(0, $0 - stripHeight - gap) },
                            floating: floating, dismiss: dismiss, pinnedHeader: pinnedHeader, omitting: omitting)
                    }
                }
            })
        case .overlay:
            // The first child owns the canvas. Later children float over it;
            // a compact window stacks them rather than hiding the canvas.
            if width < 740 {
                return AnyView(VStack(spacing: 18) { ForEach(children, id: \.self) { child in
                    if let node = composition.layout.first(where: { $0.id == child }), canvasCardIsVisible(node, in: composition) {
                        layout(child, in: composition, width: width, omitting: omitting)
                    }
                } })
            }
            return AnyView(ZStack {
                if let first = children.first { layout(first, in: composition, width: width, omitting: omitting) }
                ForEach(Array(children.dropFirst()), id: \.self) { child in
                    if let node = composition.layout.first(where: { $0.id == child }), canvasCardIsVisible(node, in: composition) {
                    let dock = composition.layout.first { $0.id == child }?.dock ?? .bottomTrailing
                    layout(child, in: composition, width: min(350, width * 0.4), omitting: omitting)
                        .frame(width: min(350, width * 0.4)).padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(dock))
                        .zIndex(replyReveal?.target.path.contains(child) == true ? 1 : 0)
                    }
                }
            }.frame(minHeight: 440))
        }
    }
    private func layoutTabPicker(_ id: String, children: [String], selected: String, in composition: CompositionDefinition, height: CGFloat) -> some View {
        func selectTab(_ child: String) {
            guard selected != child else { return }
            dismissMapDetails(forParts: Set(composition.parts(inLayout: id).map(\.id)))
            withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { tabs[id] = child }
        }
        let currentTitle = layoutTitle(selected, in: composition)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                ForEach(children, id: \.self) { child in
                    Button { selectTab(child) } label: {
                        Text(layoutTitle(child, in: composition)).frame(minWidth: 72, minHeight: height - 10)
                    }.buttonStyle(ReadingToolbarButtonStyle(selected: selected == child))
                        .accessibilityAddTraits(selected == child ? .isSelected : [])
                }
            }.padding(5).fixedSize(horizontal: true, vertical: false)
            Menu {
                ForEach(children, id: \.self) { child in
                    Button { selectTab(child) } label: {
                        if selected == child { Label(layoutTitle(child, in: composition), systemImage: "checkmark") }
                        else { Text(layoutTitle(child, in: composition)) }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(currentTitle).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                }.padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: height - 10)
                    .foregroundStyle(Palette.accent)
                    .background(Palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).padding(5)
                .help("切换页签 · " + currentTitle).accessibilityLabel("切换页签 · " + currentTitle)
                .accessibilityIdentifier("composition-tab-picker-" + id)
        }.frame(maxWidth: .infinity, alignment: .leading).frame(height: height).readingGlass(radius: 20)
    }
    private func layoutTitle(_ id: String, in composition: CompositionDefinition) -> String {
        guard let node = composition.layout.first(where: { $0.id == id }) else { return "内容" }
        if let part = composition.parts.first(where: { $0.id == node.partID }) { return title(part) }
        return node.children.first.map { layoutTitle($0, in: composition) } ?? "内容"
    }
    private func alignment(_ dock: FloatingPanelDock) -> Alignment {
        switch dock {
        case .topLeading: return .topLeading
        case .topTrailing: return .topTrailing
        case .bottomLeading: return .bottomLeading
        case .bottomTrailing: return .bottomTrailing
        case .bottomCenter: return .bottom
        }
    }

    private func title(_ part: CompositionPart) -> String {
        guard let composition else { return "内容" }
        let types = store.readingComponentView?.projection?.types ?? store.book?.types ?? []
        return CompositionLabels.title(for: part, in: composition, types: types)
    }
    private func icon(_ part: CompositionPart) -> String {
        switch part.primitive {
        case .objectList: return "rectangle.stack"
        case .objectDetail: return "text.rectangle"
        case .sourceExcerpt: return "quote.opening"
        case .markdown: return "doc.text"
        case .timeline: return "clock"
        case .map: return "map"
        case .relations: return "point.3.filled.connected.trianglepath.dotted"
        case .documentGraph: return "point.3.connected.trianglepath.dotted"
        case .table: return "tablecells"
        }
    }
    @ViewBuilder private func partCard(_ part: CompositionPart, width: CGFloat, height: CGFloat? = nil, floating: Bool = false,
                                      dismiss: (() -> Void)? = nil, pinnedHeader: Bool = false) -> some View {
        let projection = (rangeExcerptPartIDs.contains(part.id) ? baseline : projections)[part.sourceID]
        let shortDetail = pinnedHeader && part.primitive == .objectDetail && (height ?? .infinity) < 166
        let headerHeight: CGFloat = shortDetail ? 46 : TimelinePanelMetrics.headerHeight
        let bodyHeight = pinnedHeader ? height.map { max(0, $0 - headerHeight - 1) } : nil
        let heading = cardTitle(part, projection: projection, floating: floating)
        let compact = compactCardControls(part.primitive, title: heading, width: width, floating: floating)
        if part.primitive == .timeline, let projection {
            timelineCard(part, projection: baseline[part.sourceID] ?? projection,
                         floating: floating, compactHeader: compact, panelHeight: bodyHeight) { controls, timeline in
                cardFrame(part, projection: projection, width: width, floating: floating, dismiss: dismiss,
                          pinnedHeader: pinnedHeader, heading: heading, compact: compact, controls: controls) {
                    cardDetails(projection, part: part, floating: floating) { timeline }
                }
            }
        } else {
            cardFrame(part, projection: projection, width: width, floating: floating, dismiss: dismiss,
                      pinnedHeader: pinnedHeader, heading: heading, compact: compact, headerHeight: headerHeight,
                      controls: nonTimelineControls(part, compact: compact, projection: projection)) {
                cardDetails(projection, part: part, floating: floating) {
                    if let projection {
                        primitive(part, projection: projection, width: width, floating: floating, panelHeight: bodyHeight)
                    }
                }
            }
        }
    }

    private func cardDetails<Content: View>(_ projection: CompositionProjection?, part: CompositionPart, floating: Bool,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let projection {
                content()
                if projection.partial, projection.items.count < projection.total {
                    Text("当前显示 \(projection.items.count) 项，共 \(projection.total) 项。")
                        .font(.caption).foregroundStyle(.secondary).padding(14).readingPanelHeight("projection.notice")
                }
                if !projection.diagnostics.isEmpty && !floating {
                    Text(projection.diagnostics.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).padding(14)
                }
            } else { CompositionEmptyState(text: "正在准备内容…", icon: icon(part)) }
        }
    }

    private func cardFrame<Controls: View, Details: View>(_ part: CompositionPart, projection: CompositionProjection?,
            width: CGFloat, floating: Bool, dismiss: (() -> Void)?, pinnedHeader: Bool, heading: String, compact: Bool,
            headerHeight: CGFloat = TimelinePanelMetrics.headerHeight, controls: Controls,
            @ViewBuilder details: () -> Details) -> some View {
        let isCollapsed = collapsed.contains(part.id)
        let located = layoutCardFocus?.requestedID == part.id
        let shortHeader = headerHeight < TimelinePanelMetrics.headerHeight
        let content = VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: compact || width < 465 ? 6 : 10) {
                Group {
                    if part.primitive == .timeline {
                        TimelinePanelTitle(title: heading, maximumTitleLines: floating ? 2 : 3)
                    } else {
                        HStack(spacing: 8) {
                            if floating && width >= 330 { Image(systemName: "circle.grid.2x3.fill").font(.system(size: 10)).foregroundStyle(.tertiary).accessibilityHidden(true) }
                            Image(systemName: icon(part)).foregroundStyle(Palette.accent)
                            Text(heading).font(.system(size: 16, weight: .semibold))
                                .lineLimit(!floating || (part.primitive == .objectDetail && !shortHeader) ? 3 : 2)
                                .fixedSize(horizontal: false, vertical: true).padding(.vertical, shortHeader ? 3 : 6).layoutPriority(1)
                        }
                    }
                }.frame(maxWidth: .infinity, minHeight: min(48, headerHeight), alignment: .leading).contentShape(Rectangle())
                    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("composition-part-title-" + part.id)
                    .background(hoveredCardTitle == part.id && floating ? Palette.accent.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 12))
                    .onHover { over in if floating { hoveredCardTitle = over ? part.id : nil } }
                    .overlay {
                        if floating, canvasCardOwner(part.id) != nil {
                            GraphPointerBridge(enabled: true, movable: true, docksWindow: true,
                                click: { double in if double { resetCanvasCard(part.id) } },
                                drag: { delta, ended in moveCanvasCard(part.id, delta: delta, ended: ended) },
                                cancel: cancelCanvasCardDrag)
                        }
                    }
                    .contextMenu {
                        if floating, let owner = canvasCardOwner(part.id) { Button("按内容调整大小") {
                            cancelCanvasResize(); canvasCardSizes[owner] = nil; saveCanvasPositions(); publishPresentationChange()
                        } }
                    }
                    .help(heading + (floating ? "\n拖动标题移动卡片；双击恢复自动排列。" : ""))
                if floating, projection?.diagnostics.isEmpty == false {
                    Button { diagnosticsPartID = part.id } label: { Image(systemName: "info.circle").frame(width: 36, height: 40) }
                        .buttonStyle(ReadingQuietButtonStyle()).help("查看本卡片的范围和时间说明")
                        .popover(isPresented: Binding(get: { diagnosticsPartID == part.id }, set: { if !$0 { diagnosticsPartID = nil } })) {
                            Text(projection?.diagnostics.joined(separator: "\n\n") ?? "").font(.callout).padding(20).frame(width: 320)
                        }
                }
                if !isCollapsed { controls }
                if floating, part.primitive == .timeline, !isCollapsed {
                    Button {
                        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) {
                            if expandedTimelines.contains(part.id) { expandedTimelines.remove(part.id) } else { expandedTimelines.insert(part.id) }
                            if let owner = canvasCardOwner(part.id), let size = canvasCardSizes[owner] {
                                let height = min(expandedTimelines.contains(part.id) ? 640 : 360, max(248, (timelineContentHeights[part.id] ?? 300) + TimelinePanelMetrics.headerHeight + 1))
                                canvasCardSizes[owner] = CGSize(width: size.width, height: height)
                                saveCanvasPositions()
                            }
                        }
                        publishPresentationChange()
                    } label: {
                        Label(expandedTimelines.contains(part.id) ? "紧凑" : "展开",
                              systemImage: expandedTimelines.contains(part.id) ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .labelStyle(CompositionCardLabelStyle(iconOnly: compact)).font(.system(size: 13)).frame(minHeight: 40)
                    }
                        .buttonStyle(ReadingQuietButtonStyle()).help(expandedTimelines.contains(part.id) ? "恢复紧凑时间轴" : "延展时间轴，为区间和附加信息留出空间；不改变筛选")
                        .accessibilityLabel(expandedTimelines.contains(part.id) ? "恢复紧凑时间轴" : "延展时间轴")
                }
                if floating, dismiss == nil, !collapsed.contains(part.id), !rangeExcerptPartIDs.contains(part.id) {
                    WorkspaceWindowMinimizeButton(title: title(part)) { collapsed.insert(part.id) }
                } else {
                Button {
                    if let dismiss { dismiss(); return }
                    withAnimation(ReadingMotion.animation(reduce: reduceMotion)) {
                        if collapsed.contains(part.id) { collapsed.remove(part.id) } else { collapsed.insert(part.id) }
                    }
                } label: { Image(systemName: dismiss != nil ? "xmark" : collapsed.contains(part.id) ? "plus" : "minus")
                    .frame(width: shortHeader ? 32 : 48, height: min(48, headerHeight)) }
                    .buttonStyle(ReadingQuietButtonStyle()).contentShape(Rectangle()).help(dismiss != nil ? "关闭详情" : collapsed.contains(part.id) ? "展开\(title(part))" : "收起\(title(part))")
                    .accessibilityLabel(dismiss != nil ? "关闭\(title(part))" : collapsed.contains(part.id) ? "展开\(title(part))" : "收起\(title(part))")
                }
            }.padding(.leading, TimelinePanelMetrics.leading).padding(.trailing, TimelinePanelMetrics.trailing)
                .frame(minHeight: headerHeight).readingPanelHeight("header", extra: 1)
                .readingSelectionGlint(selected: located, radius: 16)
            if !isCollapsed {
                Divider().opacity(0.4)
                if pinnedHeader && ![.objectDetail, .timeline, .objectList, .sourceExcerpt].contains(part.primitive) { ScrollView { details() }.scrollIndicators(.visible) }
                else { details() }
            }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
            .accessibilityElement(children: .contain).accessibilityIdentifier("composition-card-" + part.id)
            .accessibilityValue(located ? "已定位" : "")
        return Group {
            if floating { content.readingPanelSizing(sizingScopeID("part." + part.id), combine: { sections in
                // A new renderer may initially publish only its header. That
                // is not evidence that its interactive canvas is empty.
                guard sections.keys.contains(where: { $0 != "header" }) else { return .nan }
                return sections.values.reduce(0, +)
            }) { contentHeightChanged($0, partID: part.id) } }
            else { content.readingGlass(radius: 24) }
        }
    }

    private func cardTitle(_ part: CompositionPart, projection: CompositionProjection?, floating: Bool) -> String {
        if floating, part.primitive == .objectDetail, let item = projection?.items.first(where: { selections[part.selectionGroup]?.contains($0.objectID ?? $0.id) == true }), item.kind == "event" { return item.title }
        return title(part)
    }

    private func compactCardControls(_ primitive: CompositionPrimitive, title: String, width: CGFloat, floating: Bool) -> Bool {
        let fullControls: CGFloat
        switch primitive {
        case .timeline: fullControls = floating ? 425 : 345
        case .table: fullControls = 170
        case .objectList: fullControls = 380
        default: return false
        }
        let textWidth = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 16, weight: .semibold)]).width
        // Reserve two readable title lines before giving secondary controls text.
        let titleRoom = min(270, max(120, ceil(textWidth / 2) + 20))
        return width < fullControls + titleRoom
    }
    private func tableFilter(_ partID: String) -> Binding<Bool> {
        Binding(get: { tablesShowingSelection.contains(partID) }, set: {
            if $0 { tablesShowingSelection.insert(partID) } else { tablesShowingSelection.remove(partID) }
        })
    }

    private func listSearch(_ partID: String) -> Binding<String> {
        Binding(get: { listSearches[partID] ?? "" }, set: { listSearches[partID] = $0.isEmpty ? nil : $0 })
    }

    @ViewBuilder private func nonTimelineControls(_ part: CompositionPart, compact: Bool, projection: CompositionProjection?) -> some View {
        if part.primitive == .table, let projection {
            let showsEmpty = tablesShowingEmptyColumns.contains(part.id)
            let hasEmpty = !CompositionRuntime.emptyTableFields(part.columns ?? [], items: projection.items, partial: projection.partial).isEmpty
            if hasEmpty || showsEmpty {
                let label = showsEmpty ? "收起空列" : "显示空列"
                Button {
                    if showsEmpty { tablesShowingEmptyColumns.remove(part.id) }
                    else { tablesShowingEmptyColumns.insert(part.id) }
                } label: {
                    Image(systemName: "tablecells").foregroundStyle(showsEmpty ? Palette.accent : Palette.ink)
                        .frame(width: 34, height: 38)
                }.buttonStyle(ReadingQuietButtonStyle()).help(label)
                    .accessibilityLabel(label).accessibilityIdentifier("composition-table-empty-columns-" + part.id)
            }
            let selection = tableFilter(part.id)
            Group {
                if !compact {
                    Toggle("仅看所选", isOn: selection).toggleStyle(.checkbox).font(.system(size: 14)).fixedSize()
                } else {
                    Button { selection.wrappedValue.toggle() } label: {
                        Image(systemName: selection.wrappedValue ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                            .foregroundStyle(selection.wrappedValue ? Palette.accent : Palette.ink).frame(width: 36, height: 38)
                    }.buttonStyle(ReadingQuietButtonStyle()).accessibilityLabel("仅看所选")
                        .accessibilityValue(selection.wrappedValue ? "已开启" : "已关闭")
                }
            }.help("仅显示同组已选要素，按住 ⌘ 可多选")
                .accessibilityIdentifier("composition-table-filter-" + part.id)
        } else if projection != nil, part.primitive == .objectList {
            CompositionListSearch(partID: part.id, search: listSearch(part.id), compact: compact)
        }
    }

    @ViewBuilder private func primitive(_ part: CompositionPart, projection: CompositionProjection, width: CGFloat, floating: Bool = false, panelHeight: CGFloat? = nil) -> some View {
        let selected = selections[part.selectionGroup] ?? []
        let reveal = replyReveal.flatMap { $0.target.requestedID == part.id ? $0 : nil }
        switch part.primitive {
        case .objectList:
            CompositionObjectList(items: projection.items, selected: selected.union(selectionState.contexts[part.selectionGroup] ?? []), panelHeight: panelHeight,
                reveal: reveal, search: listSearch(part.id),
                reportRecords: { reportFilteredRecords($0, from: part.id) }) { select($0, from: part) }
        case .objectDetail:
            CompositionObjectDetails(items: projection.items, selected: selected, route: routeInCard(part), compact: floating,
                                     panelHeight: panelHeight)
        case .table:
            let declared = part.columns ?? []
            let hidden = tablesShowingEmptyColumns.contains(part.id) ? []
                : CompositionRuntime.emptyTableFields(declared, items: projection.items, partial: projection.partial)
            CompositionObjectTable(items: projection.items, columns: declared.filter { !hidden.contains($0.field) },
                selected: selected.union(selectionState.contexts[part.selectionGroup] ?? []), initialWidth: width,
                reveal: reveal, onlySelected: tableFilter(part.id),
                reportRecords: { reportFilteredRecords($0, from: part.id) }) { select($0, from: part) }
        case .sourceExcerpt:
            let source = composition?.sources.first { $0.id == part.sourceID }
            CompositionExcerpts(items: projection.items, continuesOriginal: source?.collection == .evidence && source?.relation == CompositionSelectionRelation.none)
        case .markdown:
            CompositionMarkdown(items: projection.items, selected: selected)
        case .map:
            compositionMap(part, projection: projection, height: embedded ? 220 : 420).readingPanelHeight()
        case .timeline:
            EmptyView() // The timeline supplies its own header controls through timelineCard.
        case .relations, .documentGraph:
            let owner = displayedOwner
            CompositionGraph(partID: part.id, viewID: definition?.id ?? "composition", projection: projection,
                selected: selected, documents: part.primitive == .documentGraph, embedded: embedded, width: width,
                relationLayout: relationLayouts[part.id],
                relationFocus: graphRelationFocus.flatMap { $0.partID == part.id ? $0 : nil },
                didFocusRelation: finishGraphRelationFocus,
                inspectedEdge: Binding(get: { inspectedGraphEdges[part.id] }, set: { value in
                    guard let owner, ownsProjection(owner) else { return }
                    inspectGraphEdge(value, partID: part.id)
                }),
                select: { select($0, from: part) }, deselect: { selectionState.clear(part.selectionGroup) },
                moveRelationNode: { id, point in
                    guard ownsProjection(owner), relationLayouts[part.id]?.moveNode(id, to: point) == true else { return false }
                    publishPresentationChange()
                    return true
                }).readingPanelHeight()
        }
    }

    private func updateRelationLayouts(in composition: CompositionDefinition, projections: [String: CompositionProjection]) {
        let relations = composition.parts.compactMap { part -> (String, CompositionRelationLayout)? in
            guard part.primitive == .relations, let data = projections[part.sourceID] else { return nil }
            let layout = CompositionRelationLayout(nodeIDs: data.items.map(\.id), edges: data.edges,
                nodeSize: GraphSurface.nodeSize, extending: relationLayouts[part.id])
            return (part.id, layout)
        }
        relationLayouts = Dictionary(uniqueKeysWithValues: relations)
    }

    private func timelineCard<Card: View>(_ part: CompositionPart, projection: CompositionProjection,
            floating: Bool, compactHeader: Bool, panelHeight: CGFloat?, card: @escaping (AnyView, AnyView) -> Card) -> some View {
        // A departing popover writes "closed" when AppKit unmounts it.
        // Only the attached projection may change the reading position.
        let owner = displayedOwner
        return CompositionTimeline(items: projection.items,
                tracks: (part.timelineTracks ?? []).map { TimelineTrackInput(track: $0, items: baseline[$0.sourceID]?.items ?? []) },
                progressGroups: part.progressGroups ?? [], selected: selections[part.selectionGroup] ?? [],
                clock: Binding(get: { clocks[part.timeGroup] ?? CompositionClock() }, set: { setClock($0, for: part.timeGroup) }),
                revealedBounds: Binding(get: { timelineRevealedBounds[part.id] ?? [:] }, set: { timelineRevealedBounds[part.id] = $0 }),
                browsing: timelineBrowsing, partID: part.id, compact: floating,
                compactHeader: compactHeader, panelHeight: panelHeight,
                naturalHeightChanged: { height in
                    contentHeightChanged(height, partID: part.id, timeline: true)
                },
                annotationShelfChanged: { shelf in
                    guard timelineShelves[part.id] != shelf else { return }
                    withAnimation(cardDrag == nil && cardResize == nil ? ReadingPanelMotion.sizing(reduce: reduceMotion) : nil) {
                        timelineShelves[part.id] = shelf
                    }
                },
                intervalInspection: Binding(get: { timelineIntervals[part.id] }, set: {
                    guard ownsProjection(owner) else { return }
                    timelineIntervals[part.id] = $0
                    publishPresentationChange()
                }),
                eventListInspection: Binding(get: { timelineEventLists[part.id] }, set: {
                    guard ownsProjection(owner) else { return }
                    timelineEventLists[part.id] = $0
                    publishPresentationChange()
                }), dateFocus: Binding(get: { timelineDateFocus[part.id] }, set: {
                    guard ownsProjection(owner) else { return }
                    timelineDateFocus[part.id] = $0
                }),
                select: { select($0, from: part) },
                selectStage: !embedded && composition?.parts.contains(where: { $0.primitive == .map && $0.timeGroup == part.timeGroup }) == true ? { presentStage($0, from: part) } : nil,
                card: card)
    }
    private func personMode(_ group: String) -> Binding<CompositionMapTimeMode> {
        Binding(get: { clocks[group]?.mapMode ?? .instant }, set: { mode in
            var clock = clocks[group] ?? CompositionClock()
            clock.mapMode = mode
            setClock(clock, for: group)
        })
    }

    private func mapDisplayOptions(for part: CompositionPart, canvas: Bool) -> ModernMapLabelControl.Options {
        var options = ModernMapLabelControl.Options(personMode: personMode(part.timeGroup), hasTimeWindow: clocks[part.timeGroup]?.window != nil)
        if canvas, clocks.values.contains(where: { $0.window != nil }) || selections.values.contains(where: { !$0.isEmpty })
            || !inspectedRoutes.isEmpty || !inspectedAreas.isEmpty {
            options.reset = {
                withAnimation(ReadingMotion.animation(reduce: reduceMotion)) {
                    inspectedRoutes = [:]
                    inspectedAreas = [:]
                    mapDetailIntents = [:]
                    selectionState = CompositionSelectionState()
                    canvasAnchors = [:]
                    clocks = [:]
                }
            }
        }
        if canvas, let view = definition, view.previousLayout != nil {
            options.restoreLayout = { Task { await store.restoreReadingComponentLayout(view.id) } }
        }
        return options
    }

    private func compositionMap(_ part: CompositionPart, projection: CompositionProjection, height: CGFloat, canvas: Bool = false, occlusions: [CGRect] = [],
                                groupHeightLimit: CGFloat? = nil) -> some View {
            VStack(alignment: .leading, spacing: canvas ? 0 : 8) {
                if !canvas, embedded, clocks[part.timeGroup]?.window != nil {
                    Picker("人物位置", selection: personMode(part.timeGroup)) {
                        Text("此刻位置").tag(CompositionMapTimeMode.instant)
                        Text("这段时间的已知足迹").tag(CompositionMapTimeMode.windowFootprints)
                    }.pickerStyle(.menu).padding(.horizontal, 16).frame(minHeight: 48)
                }
                let routes = part.mapRouteProjection(in: projections)?.mapRoutes ?? projection.mapRoutes
                let allRoutes = part.mapRouteProjection(in: baseline)?.mapRoutes ?? routes
                let regionalRoutes = SpatialRouteOverview.crossRegionIDs(in: allRoutes)
                let timelines = composition?.parts.filter { candidate in
                    candidate.primitive == .timeline && candidate.timeGroup == part.timeGroup && candidate.selectionGroup == part.selectionGroup
                } ?? []
                let openIDs = composition.map { Set(openParts(in: $0).map(\.id)) } ?? []
                let timeline = ReadingEventPresentationPlan.targetTimeline(timelines, requestedID: nil, openIDs: openIDs)
                let timelineItems = timeline.flatMap { projections[$0.sourceID]?.items } ?? []
                let base = baseline[part.sourceID] ?? projection
                let showsFraming = !embedded && (base.mapPoints.count + allRoutes.count > 1 || !base.mapAreas.isEmpty)
                let owner = displayedOwner
                let map = CompositionMap(camera: Binding(get: { mapCameras[part.id] ?? .automatic }, set: { mapCameras[part.id] = $0 }),
                    framingState: Binding(get: { mapFraming[part.id] ?? .init() }, set: { value in
                        if mapFraming[part.id] != value { mapFraming[part.id] = value }
                    }),
                    inspectedRoute: Binding(get: { inspectedRoute(for: part) }, set: {
                        guard ownsProjection(owner) else { return }
                        inspectMapRoute($0, partID: part.id)
                    }),
                    inspectedArea: Binding(get: { inspectedAreas[part.id] }, set: { value in
                        guard ownsProjection(owner), inspectedAreas[part.id] != value else { return }
                        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { inspectedAreas[part.id] = value }
                        if value != nil, canvas { _ = dockCoordinator?.restore(canvasWindowID("map-details-" + part.id)) }
                    }),
                    partID: part.id, visibilityGeneration: viewportGeneration, occlusions: occlusions, groupHeightLimit: groupHeightLimit,
                    reportViewport: { value, status, generation in publishMap(value, status: status, partID: part.id, generation: generation) },
                    observationTrace: store.mapObservationProbe,
                    fitCommands: mapFitCommands, finishFit: { id, error in finishMapCommand(id, partID: part.id, error: error) },
                    points: projection.mapPoints, routes: routes, areas: projection.mapAreas, regionalRoutes: regionalRoutes, timelineItems: timelineItems,
                    markerAssets: part.markerAssets, markerOverrides: part.markerOverrides, selected: selections[part.selectionGroup] ?? [], height: height, canvas: canvas,
                    showsFraming: showsFraming,
                    showsLabelControl: !embedded,
                    displayOptions: !embedded ? mapDisplayOptions(for: part, canvas: canvas) : nil,
                    rangeExcerptActions: canvas ? mapRangeExcerptControls(part) : [],
                    routeDetailInCard: canvas || routeDetailOwner(part) != nil,
                    select: { select($0, from: part); mapDetailIntents[part.id] = .requested },
                    selectRoute: { route in
                        guard ownsProjection(owner) else { return }
                        if let id = route.eventID { select(id, from: part) }
                        else { clearRouteInspections(groups: [part.selectionGroup]); selectionState.clear(part.selectionGroup) }
                        mapDetailIntents[part.id] = .requested
                        inspectMapRoute(route, partID: part.id)
                    },
                    selectGroupEvent: { id in if let timeline { presentStage(id, from: timeline, revealPanels: true) } },
                    selectArea: { id, anchor in
                        if canvas { canvasAnchors[part.selectionGroup] = anchor }
                        select(id, from: part)
                        if let timeline, let item = baseline[timeline.sourceID]?.items.first(where: { $0.objectID == id }) {
                            let current = clocks[part.timeGroup]
                            if let window = ReadingEventPresentationPlan.presentationWindow(recorded: item.extent,
                                source: item.sourceExtent, preferredAxis: current?.axis) {
                                setClock(CompositionClock(axis: window.axis, lower: window.from, upper: window.to,
                                    cursor: window.cursor, mapMode: current?.mapMode ?? .instant), for: part.timeGroup)
                            }
                        }
                    },
                    followEvidence: { source, areaID in store.followReadingEvidence(source, from: .area(areaID)) },
                    deselect: { clearRouteInspections(groups: [part.selectionGroup]); selectionState.clear(part.selectionGroup); canvasAnchors[part.selectionGroup] = nil },
                    selectedLocation: { if canvasAnchors[part.selectionGroup] != $0 { canvasAnchors[part.selectionGroup] = $0 } })
                map
                if !canvas {
                Text(clocks[part.timeGroup]?.mapMode == .windowFootprints && clocks[part.timeGroup]?.window != nil
                     ? "人物仅显示所选区间内时间明确、有独立原文出处的足迹；时间待考的记录不作确定位置。"
                     : clocks[part.timeGroup]?.point != nil
                         ? "人物仅显示光标时刻有独立出处的位置；固定地点的坐标不代表人物曾经到访。"
                         : "全时段显示有独立出处的人物出现记录；固定地点的坐标不代表人物曾经到访。")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 12)
                }
            }

    }
}

private struct CompositionEmptyState: View {
    var text: String
    var icon: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Palette.accent.opacity(0.65)).frame(width: 24)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 380, alignment: .leading)
        }.padding(16).frame(maxWidth: .infinity, minHeight: 68).readingPanelHeight()
    }
}

private struct CompositionCardLabelStyle: LabelStyle {
    let iconOnly: Bool
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if iconOnly { configuration.icon.frame(minWidth: 30) }
        else { HStack(spacing: 5) { configuration.icon; configuration.title } }
    }
}

private struct CompositionListSearch: View {
    let partID: String
    @Binding var search: String
    var compact: Bool
    @State private var presented = false
    @FocusState private var focused: Bool

    var body: some View {
        if compact {
            Button { presented = true } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(search.isEmpty ? Palette.ink : Palette.accent).frame(width: 36, height: 38)
            }.buttonStyle(ReadingQuietButtonStyle()).help(search.isEmpty ? "查找要素" : "查找要素 · \(search)")
                .accessibilityLabel("查找要素").accessibilityIdentifier("composition-list-search-button-" + partID)
                .popover(isPresented: $presented, arrowEdge: .bottom) {
                    field.frame(width: 230).padding(12).task {
                        await Task.yield()
                        focused = true
                    }
                }
        } else {
            field.frame(width: 206)
        }
    }

    private var field: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").readingSearchIcon()
            TextField("查找要素", text: $search).readingSearchInput()
                .focused($focused).accessibilityIdentifier("composition-list-search-" + partID)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 28, height: 30)
                }.buttonStyle(ReadingQuietButtonStyle()).accessibilityLabel("清空搜索")
            }
        }.padding(.horizontal, 10).frame(minHeight: 38)
            .background(Palette.paper.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct CompositionObjectTable: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.readingReduceMotion) private var reduceMotion
    @EnvironmentObject private var typography: ReadingTypographySettings
    let items: [CompositionItem]
    let columns: [CompositionTableColumn]
    let selected: Set<String>
    let initialWidth: CGFloat
    var reveal: CompositionReplyReveal? = nil
    @Binding var onlySelected: Bool
    var reportRecords: ([ReadingWorkbenchContents.Record]?) -> Void
    var select: (String) -> Void
    @State private var detailID: String?
    @State private var evidenceID: String?
    @State private var viewportWidth: CGFloat = 0
    @State private var numericSort: NumericSort?
    private struct NumericSort { let field: String; let ascending: Bool }
    private var rowInset: CGFloat { compactColumns ? 10 : 12 }
    private var columnGap: CGFloat { compactColumns ? 10 : 14 }
    private var visible: [CompositionItem] {
        let rows = onlySelected ? items.filter { selected.contains($0.id) } : items
        guard let numericSort, valueColumns.contains(where: { $0.field == numericSort.field }) else { return rows }
        return rows.enumerated().map { offset, item in
            let number = displayValue(numericSort.field, item: item).flatMap { Double($0) }
            return (offset: offset, item: item, value: number.flatMap { $0.isFinite ? $0 : nil })
        }.sorted { left, right in
            switch (left.value, right.value) {
            case let (l?, r?) where l != r: return numericSort.ascending ? l < r : l > r
            case (nil, _?): return false
            case (_?, nil): return true
            default: return left.offset < right.offset
            }
        }.map(\.item)
    }
    private var valueColumns: [CompositionTableColumn] { columns.filter { $0.field != "name" } }
    private var nameTitle: String { columns.first { $0.field == "name" }?.title ?? "对象" }
    private var availableWidth: CGFloat { viewportWidth > 0 ? viewportWidth : max(0, initialWidth - 24) }
    private var compactColumns: Bool { availableWidth < 640 }
    private var typeScale: Double { compactColumns ? 0.94 : 1 }

    private func columnLayout(_ fields: [CompositionTableColumn]) -> (widths: [CGFloat], numericFields: Set<String>, inlineEvidence: Bool) {
        var numericFields: Set<String> = []
        let descriptions: [(minimum: CGFloat, share: CGFloat)] = fields.map { column in
            if column.field == "summary" { return (compactColumns ? 158 : 180, 3) }
            let samples = items.prefix(32).compactMap { displayValue(column.field, item: $0) }
            if !samples.isEmpty && samples.allSatisfy({ $0.count <= 10 && Double($0)?.isFinite == true }) {
                numericFields.insert(column.field)
                return (62, 0)
            }
            return samples.contains(where: { $0.count > 30 })
                ? (compactColumns ? 128 : 156, 2)
                : (compactColumns ? 86 : 104, 1)
        }
        let name: (minimum: CGFloat, share: CGFloat) = (compactColumns ? 120 : 152, 1)
        let evidenceWidth: CGFloat = compactColumns ? 96 : 116
        var measures = [name] + descriptions
        let widthWithEvidence = measures.reduce(rowInset * 2 + evidenceWidth + columnGap * CGFloat(measures.count)) {
            $0 + $1.minimum
        }
        let inlineEvidence = widthWithEvidence > availableWidth
        if !inlineEvidence { measures.append((evidenceWidth, 0)) }
        let minimum = measures.reduce(rowInset * 2 + columnGap * CGFloat(measures.count - 1)) { $0 + $1.minimum }
        let space = max(0, availableWidth - minimum)
        let shares = measures.reduce(0) { $0 + $1.share }
        return (measures.map { $0.minimum + space * $0.share / shares }, numericFields, inlineEvidence)
    }

    var body: some View {
        let fields = valueColumns
        let layout = columnLayout(fields)
        let widths = layout.widths
        let rows = visible
        VStack(alignment: .leading, spacing: 4) {
            if rows.isEmpty {
                CompositionEmptyState(text: onlySelected ? "先从同组列表、图或表中选择要比较的对象。" : "当前范围还没有这个类型的对象。", icon: "tablecells")
            } else {
                tableContents(rows, fields: fields, widths: widths, numericFields: layout.numericFields, inlineEvidence: layout.inlineEvidence)
                .frame(height: min(480, max(84, CGFloat(rows.count) * 82 + 34)))
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
                .readingPanelHeight("table.rows", extra: 18)
            }
        }.padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 12).onChange(of: items.map(\.id)) { _, ids in
            if let detailID, !ids.contains(detailID) { self.detailID = nil }
            if let evidenceID, !ids.contains(evidenceID) { self.evidenceID = nil }
        }
        .onChange(of: rows.compactMap(\.workbenchReference), initial: true) { _, records in reportRecords(records) }
        .onDisappear { reportRecords(nil) }
    }
    private func tableContents(_ rows: [CompositionItem], fields: [CompositionTableColumn],
                               widths: [CGFloat], numericFields: Set<String>, inlineEvidence: Bool) -> some View {
        ScrollViewReader { scroll in
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 3, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(rows) { item in
                            tableRow(item, fields: fields, widths: widths, inlineEvidence: inlineEvidence).id(item.objectID ?? item.id)
                        }
                    } header: {
                        tableHeader(fields: fields, widths: widths, numericFields: numericFields, inlineEvidence: inlineEvidence)
                    }
                }
            }
            .scrollToReplyRow(reveal, in: scroll, reduceMotion: reduceMotion)
        }
    }
    private func tableHeader(fields: [CompositionTableColumn], widths: [CGFloat], numericFields: Set<String>, inlineEvidence: Bool) -> some View {
        HStack(alignment: .top, spacing: columnGap) {
            Text(nameTitle).frame(width: widths[0], alignment: .leading)
            ForEach(Array(fields.enumerated()), id: \.element.field) { index, column in
                columnHeading(column, numeric: numericFields.contains(column.field))
                    .frame(width: widths[index + 1], alignment: .leading)
            }
            if !inlineEvidence {
                Text("原文依据").frame(width: widths[fields.count + 1], alignment: .leading)
                    .help("出处按对象保存。表中的空值表示未记录。")
            }
        }.font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, rowInset).padding(.vertical, 9)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 10))
    }
    @ViewBuilder private func columnHeading(_ column: CompositionTableColumn, numeric: Bool) -> some View {
        let title = columnTitle(column)
        if numeric {
            let active = numericSort?.field == column.field
            let ascending = numericSort?.ascending != false
            Button {
                numericSort = NumericSort(field: column.field, ascending: !active || !ascending)
            } label: {
                Label(title, systemImage: active ? (ascending ? "chevron.up" : "chevron.down") : "arrow.up.arrow.down")
                    .lineLimit(1).foregroundStyle(active ? Palette.accent : Color.secondary)
            }.buttonStyle(.plain).help("按\(title)排序")
                .accessibilityIdentifier("composition-table-sort-" + column.field)
        } else {
            Text(title)
        }
    }
    private func columnTitle(_ column: CompositionTableColumn) -> String {
        CompositionLabels.title(for: column, type: store.book?.types.first { $0.id == items.first?.typeID })
    }
    private func tableRow(_ item: CompositionItem, fields: [CompositionTableColumn], widths: [CGFloat], inlineEvidence: Bool) -> some View {
        let isSelected = selected.contains(item.id)
        let showsTimeStatus = fields.contains { $0.field == "properties.dateText" }
        return HStack(alignment: .top, spacing: columnGap) {
            VStack(alignment: .leading, spacing: 3) {
                Button { select(item.id) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if isSelected { Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(Palette.accent) }
                        Text(item.title).font(typography.font(for: .knowledge, weight: .medium, scale: typeScale))
                            .multilineTextAlignment(.leading).lineLimit(3)
                    }.frame(maxWidth: .infinity, minHeight: 24, alignment: .topLeading).contentShape(Rectangle())
                }.buttonStyle(ReadingQuietButtonStyle())
                Button("完整内容") { detailID = item.id }.font(.system(size: 13)).foregroundStyle(.secondary)
                    .buttonStyle(ReadingQuietButtonStyle()).frame(minHeight: 22)
                    .popover(isPresented: Binding(get: { detailID == item.id }, set: { if !$0 { detailID = nil } })) {
                        CompositionObjectDetails(items: items.filter { $0.id == item.id }, selected: [item.id]).frame(width: 480).readingFittedHeight(maximum: 480)
                    }
                if inlineEvidence { rowEvidence(item, inline: true, showsTimeStatus: showsTimeStatus) }
            }.frame(width: widths[0], alignment: .leading)
            ForEach(Array(fields.enumerated()), id: \.element.field) { index, column in
                let value = displayValue(column.field, item: item)
                Text(value.map { String($0.prefix(600)) } ?? "未记录").font(typography.font(for: .knowledge, scale: typeScale))
                    .foregroundStyle(value == nil ? Color.secondary : Palette.ink).lineLimit(5).textSelection(.enabled)
                    .frame(width: widths[index + 1], alignment: .topLeading)
            }
            if !inlineEvidence {
                rowEvidence(item, inline: false, showsTimeStatus: showsTimeStatus)
                    .frame(width: widths[fields.count + 1], alignment: .leading)
            }
        }.padding(.horizontal, rowInset).padding(.vertical, 9)
            .background(isSelected ? Palette.accent.opacity(0.09) : Palette.paper.opacity(0.35),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    @ViewBuilder private func rowEvidence(_ item: CompositionItem, inline: Bool, showsTimeStatus: Bool) -> some View {
        if !item.evidence.isEmpty || !inline || showsTimeStatus && ["unknown", "possible"].contains(item.fields["temporalMatch"] ?? "") {
            VStack(alignment: .leading, spacing: 3) {
                if item.evidence.isEmpty {
                    if !inline { Text("暂无原文依据").font(.system(size: 13)).foregroundStyle(.secondary) }
                } else if item.evidence.count == 1, let evidence = item.evidence.first {
                    let unit = store.book?.units.first { $0.id == evidence.unitID }
                    let locators = unit.map { ReadingEvidenceDestination.quotation(evidence).locators(in: $0) }
                    Button { store.follow(evidence) } label: {
                        Label(locators?.compact ?? "查看原文", systemImage: "book")
                    }.font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.accent)
                        .buttonStyle(ReadingQuietButtonStyle()).frame(minHeight: 24)
                        .help(locators?.full ?? "按出处回到原文")
                        .accessibilityIdentifier("composition-table-evidence-" + item.id)
                } else {
                    let count = "\(item.evidence.count) 处依据"
                    Button { evidenceID = item.id } label: {
                        if inline { Label(count, systemImage: "book").foregroundStyle(Palette.accent) }
                        else { Text("查看 " + count) }
                    }.font(.system(size: 13, weight: inline ? .medium : .regular))
                        .buttonStyle(ReadingQuietButtonStyle()).frame(minHeight: 24)
                        .accessibilityLabel("查看 " + count)
                        .accessibilityIdentifier("composition-table-evidence-" + item.id)
                        .popover(isPresented: Binding(get: { evidenceID == item.id }, set: { if !$0 { evidenceID = nil } })) {
                            ScrollView {
                                CompositionEvidenceList(evidence: items.first { $0.id == item.id }?.evidence ?? [], sourceFirst: true)
                                    .padding(16).readingPanelHeight()
                            }.frame(width: min(460, max(280, availableWidth - 32))).readingFittedHeight(maximum: 400)
                        }
                }
                if showsTimeStatus, let match = item.fields["temporalMatch"], ["unknown", "possible"].contains(match) {
                    Text(match == "unknown" ? "时间未明" : "时间待考").font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
        }
    }
    private func displayValue(_ field: String, item: CompositionItem) -> String? {
        let name = field == "typeID" ? store.book?.types.first { $0.id == item.typeID }?.name : nil
        return CompositionRuntime.tableDisplayValue(field, in: item, typeName: name)
    }
}

private struct CompositionObjectList: View {
    @Environment(\.readingReduceMotion) private var reduceMotion
    let items: [CompositionItem]
    let selected: Set<String>
    var panelHeight: CGFloat? = nil
    var reveal: CompositionReplyReveal? = nil
    @Binding var search: String
    var reportRecords: ([ReadingWorkbenchContents.Record]?) -> Void
    var select: (String) -> Void
    private var compact: Bool { (panelHeight ?? .infinity) < 128 }
    private var filtered: [CompositionItem] { items.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.summary.localizedCaseInsensitiveContains(search) } }
    var body: some View {
        let filtered = filtered
        let visibleReveal = reveal.flatMap { target in
            filtered.contains { ($0.objectID ?? $0.id) == target.objectID } ? target : nil
        }
        VStack(spacing: 4) {
            if filtered.isEmpty { CompositionEmptyState(text: search.isEmpty ? "当前范围还没有这类要素。" : "没有匹配的要素。", icon: "rectangle.stack") }
            else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(filtered) { listRow($0) }
                        }.padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 12).readingPanelHeight()
                    }
                    .scrollToReplyRow(visibleReveal, in: scroll, reduceMotion: reduceMotion)
                }
                .frame(maxHeight: panelHeight == nil ? 420 : .infinity)
            }
        }
        .onChange(of: reveal, initial: true) { _, target in
            if target != nil && visibleReveal == nil && !search.isEmpty { search = "" }
        }
        .onChange(of: filtered.compactMap(\.workbenchReference), initial: true) { _, records in reportRecords(records) }
        .onDisappear { reportRecords(nil) }
    }

    private func listRow(_ item: CompositionItem) -> some View {
        let id = item.objectID ?? item.documentID ?? item.id
        return Button { select(id) } label: {
            HStack(alignment: compact ? .center : .top, spacing: compact ? 8 : 12) {
                if item.kind == "event" {
                    SpatialMarkerGlyph(assetID: SpatialMarkerAssets.resolve(kind: item.fields["kind"] ?? "event", title: item.title).id)
                        .frame(width: compact ? 24 : 36, height: compact ? 24 : 40)
                } else {
                    Image(systemName: item.documentID != nil ? "doc.text" : "square.stack")
                        .foregroundStyle(Palette.accent).frame(width: compact ? 24 : 36, height: compact ? 24 : 40)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.system(size: compact ? 13 : 16, weight: .medium))
                        .foregroundStyle(Palette.ink).lineLimit(2)
                    if !compact, !item.summary.isEmpty {
                        Text(item.summary).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if selected.contains(id) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.accent) }
            }.padding(compact ? 6 : 12).frame(maxWidth: .infinity, minHeight: compact ? 38 : 64, alignment: .leading)
                .background(Palette.accent.opacity(selected.contains(id) ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 15)).contentShape(Rectangle())
                .readingSelectionGlint(selected: selected.contains(id), radius: 15)
        }.buttonStyle(ReadingQuietButtonStyle()).id(id)
    }
}

private extension CompositionItem {
    var eventDestinations: [ReadingEvidenceDestination] {
        sourceDestinations.isEmpty ? evidence.map { .quotation($0) } : sourceDestinations
    }

    func compactExcerpt(in book: BookProject?) -> Evidence? {
        let date = extent?.sourceText
        return ReadingEvidenceExcerpt.short(eventDestinations.map(\.evidence), near: date?.isEmpty == false ? date : fields["dateText"]) { id in
            book?.units.first { $0.id == id }?.text
        }
    }

    func eventCardSources(in book: BookProject, preferred: Evidence? = nil) -> [ReadingEvidenceDestination] {
        ReadingEvidenceExcerpt.eventCardSources(eventDestinations, matching: title,
                                               preferred: preferred ?? compactExcerpt(in: book), in: book)
    }
}

private struct CompositionObjectDetails: View {
    @EnvironmentObject private var store: AppStore
    let items: [CompositionItem]
    let selected: Set<String>
    var route: SpatialRoute? = nil
    var compact = false
    var eventCaption: String? = nil
    var panelHeight: CGFloat? = nil
    @State private var showsInspector = false
    @State private var showsRelatedEvent = false
    @State private var showsFields = false
    @State private var inspectedPersonID: String?
    private struct ScrollIdentity: Hashable { let itemID: String; let relationID: String? }
    private var item: CompositionItem? { items.first { selected.contains($0.objectID ?? $0.documentID ?? $0.id) } ?? (items.count == 1 ? items.first : nil) }
    var body: some View {
        if let item {
            if compact, item.kind == "event", route == nil { compactEvent(item) }
            else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let route {
                        SpatialRouteDetails(route: route, embedded: true)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("composition-integrated-route-details")
                        Button { withAnimation { showsRelatedEvent.toggle() } } label: {
                            HStack {
                                Text("关联事件 · " + item.title).lineLimit(2)
                                Spacer(minLength: 6)
                                Image(systemName: showsRelatedEvent ? "chevron.up" : "chevron.down").font(.caption)
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }.buttonStyle(ReadingQuietButtonStyle()).help("展开或收起同一份共享事件资料；不会另开一张卡片")
                    }
                    if route == nil || showsRelatedEvent {
                    Text(item.title).font(.system(size: 23, weight: .semibold, design: .serif)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    inferredDateBadge(item)
                    if item.kind == "event", !(item.references["participants"] ?? []).isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                Image(systemName: "person.2").foregroundStyle(.secondary)
                                ForEach(item.references["participants"] ?? [], id: \.self) { id in
                                    Button { inspectedPersonID = id } label: {
                                        Text(store.objectTitle(id)).font(.system(size: 13, weight: .medium)).padding(.horizontal, 10).frame(minHeight: 34)
                                            .background(Palette.accent.opacity(0.065), in: Capsule())
                                    }.buttonStyle(ReadingQuietButtonStyle()).help("查看“" + store.objectTitle(id) + "”的共享资料与出处")
                                }
                            }
                        }.scrollIndicators(.hidden)
                    }
                    if let objectID = item.objectID, item.kind == "entity" || item.kind == "event" {
                        HStack {
                            KnowledgeOwnershipBadge(id: objectID, kind: item.kind == "event" ? .event : .entity)
                            Spacer()
                            Button { showsInspector = true } label: { Label("核对与修正", systemImage: "square.and.pencil").frame(minHeight: 40) }
                                .buttonStyle(ReadingQuietButtonStyle()).help("打开共享资料；修正后这里和其他组件同步更新。")
                                .popover(isPresented: $showsInspector) { ObjectInspector(id: objectID, onClose: { showsInspector = false }).frame(width: 470).readingFittedHeight(minimum: 220, maximum: 580) }
                        }
                    }
                    if !item.summary.isEmpty { MarkdownText(markdown: item.summary) }
                    if let match = item.fields["temporalMatch"], ["possible", "unknown"].contains(match) {
                        Label(match == "possible" ? "可能在这一时期" : "时间尚未确定", systemImage: "clock.badge.questionmark").font(.caption).foregroundStyle(.secondary)
                    }
                    if !item.fields.keys.filter({ $0 != "temporalMatch" }).isEmpty {
                        Button { showsFields.toggle() } label: {
                            HStack { Text("详细资料"); Spacer(); Image(systemName: showsFields ? "chevron.up" : "chevron.down") }
                                .font(.system(size: 13)).frame(minHeight: 36).contentShape(Rectangle())
                        }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(.secondary).help("展开或收起已保存的字段；不重新请求 AI")
                    }
                    if showsFields {
                    ForEach(item.fields.keys.filter { $0 != "temporalMatch" }.sorted(), id: \.self) { key in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(fieldLabel(key, item: item)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            if key == "dateText", item.kind == "event", let extent = item.extent {
                                Text(TemporalDatePresentation.summary(extent)).help(TemporalDatePresentation.readerExplanation(extent) ?? "沿用原书的历法与时间精度。")
                            } else { MarkdownText(markdown: fieldValue(key, value: item.fields[key] ?? "")) }
                        }
                    }
                    }
                    if let extent = item.extent, !extent.sourceText.isEmpty { Label(extent.sourceText, systemImage: "clock").font(.callout).foregroundStyle(.secondary) }
                    CompositionEvidenceList(evidence: item.evidence)
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight()
            }.frame(maxHeight: compact ? .infinity : 460)
                .id(ScrollIdentity(itemID: item.id, relationID: route?.relationID))
                .onChange(of: route?.relationID) { _, _ in showsRelatedEvent = false; showsInspector = false }
                .onChange(of: item.id) { _, _ in showsRelatedEvent = false; showsInspector = false }
                .onChange(of: item.id) { _, _ in showsFields = false; inspectedPersonID = nil }
                .popover(isPresented: Binding(get: { inspectedPersonID != nil }, set: { if !$0 { inspectedPersonID = nil } })) {
                    if let id = inspectedPersonID { ObjectInspector(id: id, onClose: { inspectedPersonID = nil }).frame(width: 380).readingFittedHeight(minimum: 220, maximum: 500) }
                }
            }
        } else { CompositionEmptyState(text: "选择一个要素，查看它的内容和原文依据。", icon: "text.rectangle") }
    }
    private func compactEvent(_ item: CompositionItem) -> some View {
        let preferred = item.compactExcerpt(in: store.book)
        let destinations = store.book.map { item.eventCardSources(in: $0, preferred: preferred) } ?? item.eventDestinations
        let excerpt = destinations.first(where: { $0.evidence == preferred })?.evidence
            ?? destinations.first(where: { $0.evidence.quote.count <= 180 })?.evidence
        let proof = showsFields ? item.evidence.first ?? destinations.first?.evidence : excerpt
        let startsWithQuote = (panelHeight ?? .infinity) < 126
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if startsWithQuote, let proof { eventQuote(proof) }
                    if !(item.references["participants"] ?? []).isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                Image(systemName: "person.2").foregroundStyle(.secondary)
                                ForEach(item.references["participants"] ?? [], id: \.self) { id in
                                    Button { inspectedPersonID = id } label: {
                                        Text(store.objectTitle(id)).font(.system(size: 13, weight: .medium)).padding(.horizontal, 10).frame(minHeight: 34)
                                            .background(Palette.accent.opacity(0.065), in: Capsule())
                                    }.buttonStyle(ReadingQuietButtonStyle()).help("查看“" + store.objectTitle(id) + "”的共享资料与出处")
                                }
                            }
                        }.scrollIndicators(.hidden)
                    }
                    inferredDateBadge(item)
                    if let eventCaption, !eventCaption.isEmpty {
                        Label(eventCaption, systemImage: "mappin").font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if let extent = item.extent, !extent.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Label(extent.sourceText, systemImage: "clock").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            .help(TemporalDatePresentation.summary(extent))
                    }
                    if !startsWithQuote, let proof { eventQuote(proof) }
                    if !item.summary.isEmpty, showsFields || excerpt == nil {
                        MarkdownText(markdown: item.summary).readingTextContext(.knowledge)
                    }
                    if showsFields || item.evidence.isEmpty {
                        if let extent = item.extent { Text(TemporalDatePresentation.summary(extent)).font(.caption).foregroundStyle(.secondary) }
                        if item.objectID != nil {
                            Button { showsInspector = true } label: { Label("核对与修正", systemImage: "square.and.pencil").frame(minHeight: 40) }
                                .buttonStyle(ReadingQuietButtonStyle()).help("修正同一份共享事件资料，其他组件同步更新")
                        }
                        if item.evidence.count > 1 { CompositionEvidenceList(evidence: Array(item.evidence.dropFirst())) }
                    }
                }.padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight()
            }.scrollBounceBehavior(.basedOnSize)
            if !destinations.isEmpty {
                compactSourceFooter(destinations, preferred: showsFields ? nil : excerpt, item: item)
                    .padding(.horizontal, 16).padding(.bottom, 8).readingPanelHeight("event.footer")
            }
        }.frame(maxHeight: .infinity)
            .id(item.id)
            .onChange(of: item.id) { _, _ in showsFields = false; inspectedPersonID = nil; showsInspector = false }
            .popover(isPresented: Binding(get: { inspectedPersonID != nil || showsInspector }, set: { if !$0 { inspectedPersonID = nil; showsInspector = false } })) {
                if let id = inspectedPersonID ?? item.objectID { ObjectInspector(id: id, onClose: { inspectedPersonID = nil; showsInspector = false }).frame(width: 380).readingFittedHeight(minimum: 220, maximum: 500) }
            }
    }
    private func eventQuote(_ proof: Evidence) -> some View {
        let quote = showsFields ? proof.quote : proof.quote.split(whereSeparator: \.isNewline).joined(separator: " ")
        return Text(quote).font(.system(size: 17, design: .serif)).lineSpacing(5)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 12).overlay(alignment: .leading) { Capsule().fill(Palette.accent.opacity(0.25)).frame(width: 2) }
            .accessibilityIdentifier("composition-event-evidence")
    }
    @ViewBuilder private func inferredDateBadge(_ item: CompositionItem) -> some View {
        if let date = TimelineDateEvidence(item) {
            TimelineDateBadge(date: date, sourceUnit: { id in store.componentDataBook?.units.first { $0.id == id } },
                openSource: { store.followReadingEvidence($0) })
        }
    }
    private func compactSourceFooter(_ destinations: [ReadingEvidenceDestination], preferred: Evidence?, item: CompositionItem) -> some View {
        HStack(spacing: 8) {
            TimelineEvidenceLinks(destinations: destinations, sourceUnit: { id in store.book?.units.first { $0.id == id } },
                identifier: destinations.count > 1 ? "composition-event-sources-" + item.id : "composition-event-source",
                preferredQuote: preferred, showsPageLocator: true, open: { store.followReadingEvidence($0) })
            Spacer(minLength: 0)
            if ["possible", "unknown"].contains(item.fields["temporalMatch"] ?? "") {
                Image(systemName: "clock.badge.questionmark").foregroundStyle(Palette.copper).help("时间待考，可展开核对出处")
            }
            Button { showsFields.toggle() } label: { Image(systemName: showsFields ? "chevron.up" : "ellipsis").frame(width: 36, height: 38) }
                .buttonStyle(ReadingQuietButtonStyle()).help(showsFields ? "收起详细资料" : "展开说明、完整引文和核对入口")
                .accessibilityLabel(showsFields ? "收起详细资料" : "展开详细资料")
        }
    }
    private func fieldLabel(_ key: String, item: CompositionItem) -> String {
        store.book?.types.first { $0.id == item.typeID }?.fields.first { $0.key == key }?.label
            ?? ["dateText": "原书时间", "kind": "类别", "phaseOrder": "阶段", "origin": "笔记来源"][key] ?? key
    }
    private func fieldValue(_ key: String, value: String) -> String {
        key == "origin" ? (["user": "我的笔记", "ai": "保存的 AI 回答", "import": "导入笔记"][value] ?? value) : value
    }
}

private struct CompositionEvidenceList: View {
    @EnvironmentObject private var store: AppStore
    var evidence: [Evidence]
    var sourceFirst = false
    var continuesOriginal = false
    @State private var shown = 4

    private var passages: [[Evidence]] {
        let visible = Array(evidence.prefix(shown))
        guard continuesOriginal, visible.count > 1, let book = store.book else { return visible.map { [$0] } }
        let ids = Set(visible.map(\.unitID))
        let units = Dictionary(book.units.filter { ids.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let format = URL(fileURLWithPath: book.originalName).pathExtension.lowercased()
        var result: [[Evidence]] = []
        for entry in visible {
            if let previous = result.last?.last, let first = units[previous.unitID], let second = units[entry.unitID],
               ReadingSourceContinuity.between(previous, in: first, and: entry, in: second, format: format) == .sameLine {
                result[result.count - 1].append(entry)
            } else { result.append([entry]) }
        }
        return result
    }

    var body: some View {
        if !evidence.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(passages.enumerated()), id: \.offset) { _, passage in
                    VStack(alignment: .leading, spacing: 8) {
                        if sourceFirst { sourceLinks(passage) }
                        MarkdownText(markdown: passage.map(\.quote).joined()).readingTextContext(.source)
                        if !sourceFirst { sourceLinks(passage) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if shown < evidence.count {
                    Button { shown += 4 } label: {
                        Label(continuesOriginal ? "继续读原文" : "再显示 \(min(4, evidence.count - shown)) 处依据（共 \(evidence.count) 处）",
                              systemImage: "chevron.down").frame(minHeight: 48)
                    }.buttonStyle(ReadingToolbarButtonStyle())
                }
            }.onChange(of: evidence) { _, _ in shown = 4 }
        }
    }
    private func sourceLinks(_ passage: [Evidence]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(passage, id: \.unitID) { sourceLink($0) }
        }
    }
    private func sourceLink(_ evidence: Evidence) -> some View {
        let unit = store.book?.units.first { $0.id == evidence.unitID }
        let locators = unit.map { ReadingEvidenceDestination.quotation(evidence).locators(in: $0) }
        return Button { store.follow(evidence) } label: {
            Label((unit?.page == nil ? locators?.compact : locators?.full) ?? "查看原文", systemImage: "arrow.uturn.backward")
                .frame(minHeight: sourceFirst ? 30 : 48)
        }.buttonStyle(ReadingToolbarButtonStyle()).foregroundStyle(Palette.accent)
            .help(locators?.full ?? "按出处回到原文")
    }
}

private struct CompositionNearbyReadingCard: View {
    @EnvironmentObject private var store: AppStore
    let item: CompositionItem
    let proof: Evidence?
    let additionalEvidence: [Evidence]
    let preparing: Bool
    let showDetails: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "text.rectangle").foregroundStyle(Palette.accent).accessibilityHidden(true)
                Text(item.title).font(.system(size: 16, weight: .semibold)).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 6)
                Button(action: showDetails) {
                    Label("完整详情", systemImage: "arrow.down.right").font(.system(size: 13, weight: .medium)).frame(minHeight: 34)
                }.buttonStyle(ReadingQuietButtonStyle()).accessibilityIdentifier("composition-nearby-details")
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 34, height: 34)
                }.buttonStyle(ReadingQuietButtonStyle()).accessibilityLabel("收起所选详情").accessibilityIdentifier("composition-nearby-close")
            }
            if preparing {
                Text("正在读取所选内容…").font(.callout).foregroundStyle(.secondary)
            } else {
                if !item.summary.isEmpty {
                    Text(item.summary).font(.system(size: 14)).lineLimit(2).foregroundStyle(.secondary)
                }
                if let proof {
                    HStack(alignment: .center, spacing: 10) {
                        Text(proof.quote.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 15, design: .serif))
                            .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        Button { store.followReadingEvidence(proof) } label: {
                            Label("回到原文", systemImage: "book").font(.system(size: 13, weight: .medium)).frame(minHeight: 38)
                        }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
                            .accessibilityIdentifier("composition-nearby-source")
                            .help(store.book?.units.first { $0.id == proof.unitID }.map { ReadingEvidenceDestination.quotation(proof).locators(in: $0).full } ?? "打开这处原文")
                        if !additionalEvidence.isEmpty {
                            TimelineEvidenceLinks(destinations: additionalEvidence.map(ReadingEvidenceDestination.quotation),
                                sourceUnit: { id in store.book?.units.first { $0.id == id } }, identifier: "composition-nearby-other-source",
                                showsPageLocator: true, open: { store.followReadingEvidence($0) })
                        }
                    }.padding(.horizontal, 10).padding(.vertical, 2)
                        .background(Palette.accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }.padding(.horizontal, 14).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .readingGlass(radius: 22, prominent: true)
            .accessibilityElement(children: .contain).accessibilityIdentifier("composition-nearby-reading")
    }
}

private struct CompositionExcerpts: View {
    var items: [CompositionItem]
    var continuesOriginal: Bool
    private var evidence: [Evidence] {
        var seen = Set<Evidence>()
        return items.flatMap(\.evidence).filter { seen.insert($0).inserted }
    }
    var body: some View {
        if evidence.isEmpty { CompositionEmptyState(text: "当前选择没有可定位的原文依据。", icon: "quote.opening") }
        else {
            ScrollView {
                CompositionEvidenceList(evidence: evidence, sourceFirst: true, continuesOriginal: continuesOriginal)
                    .padding(16).readingPanelHeight()
            }
                .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 440)
        }
    }
}

private struct CompositionMarkdown: View {
    @EnvironmentObject private var store: AppStore
    let items: [CompositionItem]
    let selected: Set<String>
    @State private var chosen: String?
    @State private var markdown: String?
    @State private var issue: String?
    @State private var loadedRequest: DocumentRequest?
    private struct DocumentRequest: Hashable {
        let libraryRoot: URL
        let bookID: String
        let sourceHash: String
        let documentID: String
        let relativePath: String
        let updatedAt: Date
    }
    private var ids: [String] {
        var seen = Set<String>()
        return items.compactMap(\.documentID).filter { seen.insert($0).inserted }
    }
    private var documentID: String? { chosen.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first(where: selected.contains) ?? ids.first }
    private var document: DocumentRecord? { store.book?.activeDocuments.first { $0.id == documentID } }
    private var loadRequest: DocumentRequest? {
        guard let book = store.book, let document else { return nil }
        return DocumentRequest(libraryRoot: store.libraryRootURL, bookID: book.id, sourceHash: book.sourceHash,
            documentID: document.id, relativePath: document.relativePath, updatedAt: document.updatedAt)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if ids.count > 1 {
                Picker("笔记", selection: Binding(get: { documentID ?? "" }, set: { chosen = $0 })) {
                    ForEach(ids, id: \.self) { id in Text(items.first { $0.documentID == id }?.title ?? "笔记").tag(id) }
                }.labelsHidden().pickerStyle(.menu).frame(minHeight: 48).padding(.horizontal, 16).readingPanelHeight("markdown.picker")
            }
            if let document {
                HStack {
                    Text(document.title).font(.system(size: 18, weight: .medium, design: .serif)).lineLimit(2)
                    Spacer()
                    Button { Task { await store.openDocument(document) } } label: { Image(systemName: "arrow.up.right").frame(width: 48, height: 48) }
                        .buttonStyle(ReadingQuietButtonStyle()).help("打开这篇笔记").accessibilityLabel("打开这篇笔记")
                }.padding(.horizontal, 18).readingPanelHeight("markdown.title")
                if loadedRequest == loadRequest, let issue { Text(issue).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).padding(20).readingPanelHeight() }
                else if loadedRequest == loadRequest, let markdown { ScrollView { MarkdownText(markdown: markdown).readingTextContext(.notes).padding(20).readingPanelHeight() }.frame(maxHeight: 460) }
                else { ProgressView().frame(maxWidth: .infinity, minHeight: 72).readingPanelHeight() }
            } else { CompositionEmptyState(text: "这里显示已关联、主动保存的 Markdown 笔记。", icon: "doc.text") }
        }.task(id: loadRequest) { await load() }.onChange(of: selected) { _, _ in chosen = nil }
    }
    private func load() async {
        markdown = nil; issue = nil; loadedRequest = nil
        guard let request = loadRequest, let document, ids.contains(document.id) else { return }
        let repository = store.repository
        do {
            let value = try await repository.readDocument(bookID: request.bookID, document: document)
            try Task.checkCancellation()
            guard loadRequest == request else { return }
            markdown = value; loadedRequest = request
        } catch is CancellationError {} catch {
            if !Task.isCancelled, loadRequest == request { issue = error.localizedDescription; loadedRequest = request }
        }
    }
}

private struct CompositionMapFitRequest: Equatable {
    let id: UUID
    let objectIDs: Set<String>
    let generation: UInt64
    var routeVersionID: String? = nil
}

/// A retained handoff independent of SwiftUI coalescing intermediate View
/// values. A new native map subscribes to the outstanding request too.
@MainActor private final class CompositionMapFitCommands: ObservableObject {
    @Published var requests: [String: CompositionMapFitRequest] = [:]
}

struct CompositionMapFramingState: Equatable {
    struct SettledCamera: Equatable {
        let request: MapCameraPosition
        let position: MapCameraPosition
    }
    struct Overview: Equatable {
        let camera: MKMapRect
        let viewport: CGSize
        let coordinates: [SpatialCoordinate]
        let exclusions: [CGRect]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.camera.origin.x == rhs.camera.origin.x && lhs.camera.origin.y == rhs.camera.origin.y
                && lhs.camera.size.width == rhs.camera.size.width && lhs.camera.size.height == rhs.camera.size.height
                && lhs.viewport == rhs.viewport && lhs.coordinates == rhs.coordinates && lhs.exclusions == rhs.exclusions
        }
    }
    var mode: ReadingMapFraming = .overview
    var overviewWidth: Double?
    var overview: Overview?
    var groupSeedID: String?
    var settledCamera: SettledCamera?
    var lastCompletedFit: SettledCamera?
}

private struct CompositionRangeExcerptAction: Identifiable {
    let id: String
    let title: String
    let isOpen: Bool
    let perform: () -> Void

    var accessibilityTitle: String { (isOpen ? "收起" : "打开") + "范围原文" }
}

private struct MapRangeExcerptControl: View {
    let actions: [CompositionRangeExcerptAction]

    var body: some View {
        if let action = actions.first {
            if actions.count == 1 {
                Button(action: action.perform) {
                    label.foregroundStyle(action.isOpen ? Palette.accent : .primary)
                }.buttonStyle(ReadingQuietButtonStyle()).padding(4)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .help(action.accessibilityTitle).accessibilityLabel(action.accessibilityTitle)
                    .accessibilityIdentifier("composition-range-source." + action.id)
            } else {
                Menu {
                    ForEach(actions) { action in
                        Button((action.isOpen ? "收起" : "打开") + " " + action.title, action: action.perform)
                    }
                } label: { label }
                    .accessibilityLabel("范围原文").accessibilityIdentifier("composition-range-sources")
            }
        }
    }

    private var label: some View {
        Label("范围原文", systemImage: "quote.opening")
            .font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).frame(height: 32)
    }
}

private struct CompositionMap: View {
    @Environment(\.workspaceCanvasBlocked) private var workspaceBlocked
    @Environment(\.readingReduceMotion) private var reduceMotion
    @Environment(\.workspaceCanvasExclusionRects) private var workspaceExclusions
    @Environment(\.workspaceCanvasExclusionsWithoutReadingPanels) private var workspaceWithoutReadingPanels
    @AppStorage(ModernMapBasemap.preferenceKey) private var mapBasemap = ModernMapBasemap.street
    @AppStorage(ModernMapLabelDetail.preferenceKey) private var mapLabelDetail = ModernMapLabelDetail.standard
    @Binding var camera: MapCameraPosition
    @Binding var framingState: CompositionMapFramingState
    @Binding var inspectedRoute: SpatialRoute?
    @Binding var inspectedArea: String?
    let partID: String
    let visibilityGeneration: UInt64
    let occlusions: [CGRect]
    var groupHeightLimit: CGFloat? = nil
    var reportViewport: (ReadingMapViewport?, ReadingWorkspaceObservationStatus, UInt64) -> Void
    var observationTrace: ((String, String, String) -> Void)?
    let fitCommands: CompositionMapFitCommands
    var finishFit: (UUID, String?) -> Void
    let points: [CompositionMapPoint]
    let routes: [SpatialRoute]
    let areas: [SpatialArea]
    let regionalRoutes: Set<String>
    let timelineItems: [CompositionItem]
    let markerAssets: [String: String]?
    let markerOverrides: SpatialMarkerOverrides?
    let selected: Set<String>
    var height: CGFloat = 420
    var canvas = false
    var showsFraming = false
    var showsLabelControl = true
    var displayOptions: ModernMapLabelControl.Options?
    var rangeExcerptActions: [CompositionRangeExcerptAction] = []
    var routeDetailInCard = false
    var select: (String) -> Void
    var selectRoute: (SpatialRoute) -> Void
    var selectGroupEvent: (String) -> Void
    var selectArea: (String, CGPoint?) -> Void
    var followEvidence: (ReadingEvidenceDestination, String) -> Void
    var deselect: () -> Void = {}
    var selectedLocation: (CGPoint?) -> Void = { _ in }
    @State private var cameraRegion: MKCoordinateRegion?
    @State private var cameraRect: MKMapRect?
    @StateObject private var routeLayer = SpatialRouteLayer()
    @State private var moving = false
    @State private var markerNodes: [SpatialMarkerNode] = []
    @State private var markerSeeds: [SpatialMarkerSeed] = []
    @State private var markerMotion: SpatialMarkerMotion?
    @StateObject private var mapGeometry = SpatialNativeMapGeometry()
    @StateObject private var markerRefresh = SpatialMapProjectionRefresh()
    @State private var modernPlaces: [ModernMapLabelPlacement] = []
    @State private var mapToolsSize: CGSize = .zero
    @State private var markerGroupHeight: CGFloat?
    @State private var markerEpoch: UInt64 = 0
    @State private var selectedMarker: SpatialMarkerSeed?
    private struct PendingFit {
        let id: UUID
        let target: MapCameraPosition
    }
    @State private var pendingFit: PendingFit?
    @State private var observationInstance = UUID()
    @State private var automaticOverviewBaseline: MapCameraPosition?
    private var seeds: [SpatialMarkerSeed] { SpatialMarkerSeeds.make(points: points, routes: routes, mappings: markerAssets, overrides: markerOverrides) }
    private var nodes: [SpatialMarkerNode] { markerSeeds == seeds ? markerNodes : SpatialMarkerPacking.bootstrap(seeds, selectedObjectIDs: selected, selectedRouteID: inspectedRoute?.relationID) }
    private var shownRegionalRoutes: Set<String> { regionalRoutes.intersection(routes.map(\.relationID)) }
    private var routeSource: SpatialRouteLayer.Source { .init(routes: routes, crossRegion: shownRegionalRoutes) }
    private var framing: ReadingMapFraming {
        get { framingState.mode }
        nonmutating set { framingState.mode = newValue }
    }
    private var markerGroup: [SpatialMarkerSeed]? {
        guard let leader = framingState.groupSeedID, markerSeeds == seeds else { return nil }
        return markerNodes.first { $0.isGroup && $0.members.contains { $0.id == leader } }?.members
    }
    private let mapToolsInset: CGFloat = 12
    private var groupTopInset: CGFloat { canvas ? 70 : 8 }
    private var mapToolsTopInset: CGFloat { canvas ? ReadingLayout.workspaceToolbarClearance : mapToolsInset }
    private var groupEvents: [CompositionItem] {
        guard let markerGroup else { return [] }
        return SpatialMarkerSeeds.events(in: markerGroup, routes: routes, timeline: timelineItems)
    }
    var body: some View {
        if points.isEmpty && routes.isEmpty && areas.isEmpty { CompositionEmptyState(text: "当前范围和时间没有已确认的位置。人物仅显示有出处的出现地点。", icon: "map")
            .frame(height: canvas ? height : min(height, 180)).task(id: visibilityGeneration) { reportViewport(nil, .empty, visibilityGeneration) } }
        else {
            GeometryReader { geometry in MapReader { proxy in
            Map(position: $camera) {
                SpatialMapAreas(areas: areas, selection: selected, inspected: $inspectedArea, select: { id in
                    selectedMarker = nil; inspectedRoute = nil; framingState.groupSeedID = nil
                    let point = areas.first(where: { $0.id == id }).flatMap { proxy.convert($0.labelCoordinate.mapCoordinate, to: .local) }
                    selectArea(id, point)
                }, follow: followEvidence, showsPopover: !canvas)
                SpatialMapRoutes(lines: routeLayer.lines(for: routeSource), highlightedID: inspectedRoute?.id)
                SpatialMapAnnotations(nodes: nodes, overImagery: mapBasemap == .satellite,
                                      transitioningIDs: markerMotion?.arrivingIDs ?? []) { node in
                    inspectedArea = nil
                    if node.isGroup { inspectedRoute = nil; framingState.groupSeedID = node.members.first?.id }
                    else if let seed = node.members.first { activate(seed, using: proxy, offset: .init(x: node.offsetX, y: node.offsetY)) }
                }
            }
                .mapStyle(mapBasemap.mapStyle(labelDetail: mapLabelDetail))
                .background(CompositionPageScrollInput())
                .mapControls { MapZoomStepper(); MapCompass(); MapScaleView() }.frame(height: height).clipShape(RoundedRectangle(cornerRadius: canvas ? 0 : 18))
                    .help(canvas ? "拖动或双指平移地图，捏合缩放；点标记看详情，点空白收起。" : "双指滑动浏览整页；拖动平移地图，捏合缩放地图。")
                .overlay {
                    SpatialNativeMapGeometryReader(geometry: mapGeometry) { markerEpoch &+= 1 }
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .overlay {
                    if let markerMotion {
                        SpatialMarkerMotionLayer(motion: markerMotion, geometry: mapGeometry, overImagery: mapBasemap == .satellite) { id in
                            if self.markerMotion?.id == id {
                                self.markerMotion = nil
                                observationTrace?(partID, "markers.settled", "")
                                markerEpoch &+= 1
                            }
                        }
                    }
                }
                .overlay {
                    if mapLabelDetail == .majorPlaces && !moving { ModernMapPlaceLayer(labels: modernPlaces) }
                }
                .overlay(alignment: .topLeading) {
                    let frame = mapToolsFrame(in: geometry.size)
                    VStack(alignment: .leading, spacing: 4) {
                        if showsFraming { framingControls(in: geometry) }
                        HStack(spacing: 6) {
                            SpatialMarkerLegend(seeds: seeds)
                            if showsLabelControl { ModernMapLabelControl(basemap: $mapBasemap, detail: $mapLabelDetail, options: displayOptions) }
                            MapRangeExcerptControl(actions: rangeExcerptActions)
                        }
                        SpatialRouteTimeNotice(routes: routes)
                    }.background(GeometryReader { size in
                        Color.clear.preference(key: SpatialMapToolsSize.self, value: size.size)
                    }).padding(.leading, frame.minX).padding(.top, frame.minY)
                }
                .onPreferenceChange(SpatialMapToolsSize.self) { size in
                    guard mapToolsSize != size else { return }
                    mapToolsSize = size
                    markerEpoch &+= 1
                }
                .overlay(alignment: .topLeading) {
                    if let group = markerGroup {
                        let frame = markerGroupFrame(in: geometry.size, avoiding: mapToolsFrame(in: geometry.size))
                        SpatialMarkerGroupCard(members: group, windowID: "composition.marker-group." + partID,
                            events: groupEvents, selectEvent: { id in
                                framingState.groupSeedID = nil
                                selectGroupEvent(id)
                            }, width: frame.width, height: frame.height,
                            heightChanged: { height in
                                guard markerGroupHeight != height else { return }
                                markerGroupHeight = height
                                markerEpoch &+= 1
                            },
                            select: { activate($0, using: proxy) }, zoom: {
                            framingState.groupSeedID = nil
                            frameLocal(in: geometry, around: group)
                        }, close: { framingState.groupSeedID = nil })
                            .id(group.first?.id).padding(.leading, frame.minX).padding(.top, frame.minY)
                    }
                }
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    guard canvas, markerMotion == nil, !selected.isEmpty || markerGroup != nil || inspectedRoute != nil || inspectedArea != nil else { return }
                    guard !mapToolsFrame(in: geometry.size).contains(tap.location) else { return }
                    // Native annotation buttons keep their own click. Only a
                    // tap away from all annotation targets is canvas dismissal.
                    guard !nodes.contains(where: { node in
                        guard let p = proxy.convert(node.coordinate.mapCoordinate, to: .local) else { return false }
                        let x = p.x + node.offsetX, y = p.y + node.offsetY
                        return CGRect(x: x - (node.showsTitle ? 18 : 36), y: y - 24, width: node.showsTitle ? 172 : 72, height: 48).contains(tap.location)
                    }) else { return }
                    guard !areas.contains(where: { area in
                        guard let point = proxy.convert(area.labelCoordinate.mapCoordinate, to: .local) else { return false }
                        let width = SpatialMapAreas.labelWidth
                        return CGRect(x: point.x - width / 2, y: point.y - 18, width: width, height: 36).contains(tap.location)
                    }) else { return }
                    framingState.groupSeedID = nil; inspectedRoute = nil; inspectedArea = nil; selectedLocation(nil); deselect()
                })
                .onMapCameraChange(frequency: .continuous) { context in
                    observationTrace?(partID, "camera.continuous", "instance=\(observationInstance),generation=\(visibilityGeneration),moving=\(moving),hasCamera=\(cameraRegion != nil)")
                    routeLayer.update(context.rect, size: geometry.size)
                    if !moving {
                        moving = true
                        framingState.settledCamera = nil
                        reportViewport(nil, .pending, visibilityGeneration)
                    }
                    markerRefresh.refreshDuringZoom(width: context.rect.width) {
                        guard moving else { return true }
                        return rebuildMarkers(using: proxy, size: geometry.size, zoomSpan: context.region.span.longitudeDelta)
                    }
                }
                .onMapCameraChange(frequency: .onEnd) { context in
                    observationTrace?(partID, "camera.end", "instance=\(observationInstance),generation=\(visibilityGeneration),automatic=\(camera == .automatic)")
                    let actualPosition = MapCameraPosition.camera(context.camera)
                    let fit = pendingFit
                    let settledFit = fit.flatMap { item in
                        camera == item.target && item.id == fitCommands.requests[partID]?.id
                            ? CompositionMapFramingState.SettledCamera(request: item.target, position: actualPosition) : nil
                    }
                    cameraRegion = context.region; cameraRect = context.rect; moving = false
                    routeLayer.update(context.rect, size: geometry.size, settled: true)
                    markerRefresh.settleZoom(at: context.rect.width)
                    // Keep the actual camera while replacing annotations; an
                    // automatic fit must not zoom itself into a merged badge.
                    if camera.positionedByUser {
                        if let overviewWidth = framingState.overviewWidth {
                            framing = context.rect.width < overviewWidth * 0.72 ? .local : .overview
                        }
                        // A user-positioned binding is not a reusable camera
                        // when publishing a conversation remounts the map.
                        camera = actualPosition
                    } else if camera == .automatic {
                        camera = actualPosition
                        framing = .overview
                        framingState.overviewWidth = context.rect.width
                        if canvas, showsFraming, selected.isEmpty, fit == nil, fitCommands.requests[partID] == nil {
                            automaticOverviewBaseline = camera
                        }
                    }
                    // A rect or region is a fitting request. A new Map would
                    // run that fit again and add padding to the settled view.
                    framingState.settledCamera = .init(request: camera, position: actualPosition)
                    if let settledFit { framingState.lastCompletedFit = settledFit }
                    if framing == .overview, automaticOverviewBaseline == nil { rememberOverview(context.rect, geometry: geometry) }
                    if !rebuildMarkers(using: proxy, size: geometry.size, animate: true) || !publishViewport(using: proxy, geometry: geometry) {
                        markerEpoch &+= 1
                    }
                    if let fit { pendingFit = nil; finishFit(fit.id, nil) }
                }
                // The timeline can still be measuring its content when the
                // native map reports its first camera. Fit once its actual
                // floating frames have settled, and leave a chosen view alone.
                .task(id: automaticOverviewBaseline == nil ? [] : mapExclusions(geometry, includeReadingPanels: false)) {
                    guard let baseline = automaticOverviewBaseline else { return }
                    do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
                    defer { automaticOverviewBaseline = nil; markerEpoch &+= 1 }
                    guard camera == baseline, !moving, selected.isEmpty, framing == .overview,
                          pendingFit == nil, fitCommands.requests[partID] == nil, let current = cameraRect else { return }
                    _ = fitOverview(from: current, geometry: geometry)
                }
                .task(id: markerEpoch) {
                    guard markerEpoch > 0 else { return }
                    // MapProxy can briefly lose its screen transform while a
                    // floating card changes the rendered hierarchy. Retry the
                    // live conversion for this generation, never promote a
                    // timer or an old viewport to a visibility observation.
                    for _ in 0..<16 {
                        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                        guard !Task.isCancelled else { return }
                        if rebuildMarkers(using: proxy, size: geometry.size, animate: true), publishViewport(using: proxy, geometry: geometry) { return }
                    }
                }
                .onChange(of: mapLabelDetail) { _, _ in markerEpoch &+= 1; publishViewport(using: proxy, geometry: geometry) }
                .onChange(of: mapBasemap) { _, _ in publishViewport(using: proxy, geometry: geometry) }
                .onChange(of: reduceMotion) { _, reduced in
                    if reduced { markerMotion = nil; markerEpoch &+= 1 }
                }
                .onChange(of: workspaceBlocked) { _, _ in markerEpoch &+= 1; publishViewport(using: proxy, geometry: geometry) }
                .onChange(of: [workspaceExclusions, workspaceWithoutReadingPanels ?? workspaceExclusions]) { _, _ in
                    markerEpoch &+= 1
                    publishViewport(using: proxy, geometry: geometry)
                }
                .onChange(of: occlusions) { _, _ in
                    observationTrace?(partID, "occlusions", "instance=\(observationInstance),count=\(occlusions.count),moving=\(moving),hasCamera=\(cameraRegion != nil)")
                    markerEpoch &+= 1
                    publishViewport(using: proxy, geometry: geometry)
                }
                .onChange(of: visibilityGeneration) { _, _ in
                    // Switching calendar/source clocks can keep identical
                    // annotations and camera geometry. Still retry the new
                    // generation's screen transform; no camera-end or seed
                    // change is otherwise guaranteed to publish readiness.
                    rebuildMarkers(using: proxy, size: geometry.size); markerEpoch &+= 1
                    publishViewport(using: proxy, geometry: geometry)
                }
                .onReceive(fitCommands.$requests.receive(on: RunLoop.main)) { requests in
                    // @Published sends before storing. Deliver on the next
                    // main-loop turn, then ignore superseded/cancelled values.
                    let request = requests[partID]
                    guard request?.id == fitCommands.requests[partID]?.id else { return }
                    fit(request, geometry: geometry)
                }
                .onChange(of: geometry.size) { _, size in
                    routeLayer.resize(size)
                    rebuildMarkers(using: proxy, size: size); markerEpoch &+= 1
                    publishViewport(using: proxy, geometry: geometry)
                }
                .onChange(of: routeSource, initial: true) { _, value in routeLayer.setSource(value) }
                .onChange(of: seeds) { _, _ in rebuildMarkers(using: proxy, size: geometry.size); markerEpoch &+= 1; publishViewport(using: proxy, geometry: geometry) }
                .onChange(of: markerGroup) { _, group in
                    if group == nil { markerGroupHeight = nil }
                    markerEpoch &+= 1; publishViewport(using: proxy, geometry: geometry)
                }
                .onChange(of: inspectedRoute) { _, _ in rebuildMarkers(using: proxy, size: geometry.size); markerEpoch &+= 1; publishViewport(using: proxy, geometry: geometry) }
                .onChange(of: routeDetailInCard) { _, _ in markerEpoch &+= 1; publishViewport(using: proxy, geometry: geometry) }
                .onChange(of: areas) { _, values in
                    markerEpoch &+= 1
                    publishViewport(using: proxy, geometry: geometry)
                }
                .onChange(of: selected) { _, ids in
                    rebuildMarkers(using: proxy, size: geometry.size)
                    markerEpoch &+= 1
                    if inspectedArea != nil { return }
                    if canvas {
                        reportLocation(using: proxy)
                        if let point = screenPoint(ids, using: proxy), CGRect(origin: .zero, size: geometry.size).contains(point) {
                            // Selecting a visible marker keeps the map still.
                        } else if !ids.isEmpty, screenPoint(ids, using: proxy) != nil { locate(ids) }
                    } else { locate(ids) }
                }.onDisappear { markerRefresh.cancel() }
                .onChange(of: points) { _, _ in
                    publishViewport(using: proxy, geometry: geometry)
                    if inspectedArea == nil, !camera.positionedByUser, framing == .overview {
                        if selected.isEmpty { camera = .automatic } else { locate(selected) }
                    }
                }
            } }.frame(height: height).padding(canvas ? 0 : 8)
                .overlay(alignment: .topTrailing) {
                    if let route = inspectedRoute, !routeDetailInCard {
                        VStack(spacing: 0) {
                            HStack {
                                Text("行动与原文依据").font(.subheadline.weight(.medium))
                                Spacer()
                                Button { inspectedRoute = nil } label: { Image(systemName: "xmark").frame(width: 40, height: 40) }
                                    .buttonStyle(ReadingQuietButtonStyle()).help("关闭路线详情").accessibilityLabel("关闭路线详情")
                            }.padding(.horizontal, 12).padding(.top, 4)
                            SpatialRouteDetails(route: route)
                        }.frame(width: 380, height: min(520, max(220, height - (canvas ? 370 : 32))))
                            .readingGlass(radius: 22).shadow(color: .black.opacity(0.12), radius: 16, y: 5)
                            .padding(.top, canvas ? 70 : 8).padding(.trailing, 12)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("composition-route-details")
                    }
                }
        }
    }
    private func framingControls(in geometry: GeometryProxy) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 2) {
                framingButton("全览", icon: "arrow.up.left.and.arrow.down.right", mode: .overview) { frameOverview(in: geometry) }
                    .help("取景当前时间范围内的全部地图记录")
                framingButton("局部", icon: "scope", mode: .local) { frameLocal(in: geometry) }
                    .help("放大所选地点；未选中时取景本地路线或较密集的标记")
            }
            if !shownRegionalRoutes.isEmpty {
                HStack(spacing: 8) {
                    if routes.count > shownRegionalRoutes.count {
                        routeKey("本地路线", count: routes.count - shownRegionalRoutes.count, ink: Palette.ink.opacity(0.8), weight: 3)
                    }
                    routeKey("跨区路线", count: shownRegionalRoutes.count, ink: SpatialMapRoutes.crossRegionInk, weight: 2)
                }.padding(.horizontal, 5).padding(.bottom, 3)
                    .help("用线条宽度区分不同地理跨度，点路线可以核对行动与原文")
            }
        }.padding(4).readingGlass(radius: 15).fixedSize()
    }

    private func framingButton(_ title: String, icon: String, mode: ReadingMapFraming, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(mode == framing ? Palette.accent : Palette.ink)
                .padding(.horizontal, 9).frame(height: 30)
                .background(mode == framing ? Palette.accent.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(ReadingQuietButtonStyle())
            .accessibilityIdentifier("composition-map-framing-" + mode.rawValue)
            .accessibilityAddTraits(mode == framing ? [.isSelected] : [])
    }

    private func routeKey(_ title: String, count: Int, ink: Color, weight: CGFloat) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(ink).frame(width: 11, height: weight).accessibilityHidden(true)
            Text("\(title) \(count)").font(.system(size: 10, weight: .medium)).monospacedDigit()
        }
    }

    private var overviewCoordinates: [SpatialCoordinate] {
        points.map { SpatialCoordinate(latitude: $0.latitude, longitude: $0.longitude) } + routes.flatMap(\.coordinates) + areas.flatMap(\.coordinates)
    }

    private func rememberOverview(_ camera: MKMapRect, geometry: GeometryProxy) {
        framingState.overview = .init(camera: camera, viewport: geometry.size, coordinates: overviewCoordinates,
            exclusions: mapExclusions(geometry, includeReadingPanels: false))
    }

    private func frameOverview(in geometry: GeometryProxy) {
        framingState.groupSeedID = nil
        automaticOverviewBaseline = nil
        let coordinates = overviewCoordinates
        let exclusions = mapExclusions(geometry, includeReadingPanels: false)
        let target: MKMapRect
        if framing == .local, let overview = framingState.overview,
           overview.viewport == geometry.size, overview.coordinates == coordinates, overview.exclusions == exclusions {
            target = overview.camera
        } else {
            // Use the same unobstructed map area as the initial all-records fit.
            guard let fitted = fittedMapRect(for: coordinates.map(\.mapCoordinate), size: geometry.size,
                excluding: exclusions, minimumAreaAspectRatio: 0.75) else { return }
            target = fitted
        }
        framingState.overviewWidth = target.width
        framing = .overview
        camera = .rect(target)
        markerEpoch &+= 1
    }

    private func frameLocal(in geometry: GeometryProxy, around group: [SpatialMarkerSeed]? = nil) {
        let places = Set(timelineItems.filter { selected.contains($0.objectID ?? $0.id) }.flatMap { $0.references["places"] ?? [] })
        let focused = seeds.filter { seed in seed.objectID.map { selected.contains($0) || places.contains($0) } == true }
        let localRoutes = routes.filter { !shownRegionalRoutes.contains($0.relationID) }
        let matches: [CLLocationCoordinate2D]
        if let group, !group.isEmpty { matches = group.map { $0.coordinate.mapCoordinate } }
        else if let area = areas.first(where: { selected.contains($0.eventID) }) { matches = area.coordinates.map(\.mapCoordinate) }
        else if !focused.isEmpty { matches = focused.map { $0.coordinate.mapCoordinate } }
        else if !shownRegionalRoutes.isEmpty, !localRoutes.isEmpty { matches = localRoutes.flatMap { $0.coordinates.map(\.mapCoordinate) } }
        else if let cluster = nodes.max(by: { $0.members.count < $1.members.count }) { matches = cluster.members.map { $0.coordinate.mapCoordinate } }
        else { matches = overviewCoordinates.prefix(1).map(\.mapCoordinate) }
        framingState.groupSeedID = nil
        guard let target = fittedMapRect(for: matches, size: geometry.size,
            excluding: mapExclusions(geometry, includeReadingPanels: false), minimumSpan: 0.07) else { return }
        if framing == .overview, !moving, automaticOverviewBaseline == nil, let cameraRect { rememberOverview(cameraRect, geometry: geometry) }
        automaticOverviewBaseline = nil
        framing = .local
        camera = .rect(target)
        markerEpoch &+= 1
    }

    private func markerGroupFrame(in size: CGSize, avoiding toolbar: CGRect) -> CGRect {
        let width = min(330, max(160, size.width - 24))
        let height = min(groupHeightLimit ?? 350, 350, max(132, size.height - groupTopInset - 24))
        let corner = CGRect(x: size.width - width - 12, y: groupTopInset, width: width, height: height)
        let controls = toolbar.insetBy(dx: -8, dy: -8)
        let blockers = [controls] + occlusions.map { $0.insetBy(dx: -8, dy: -8) }
        guard blockers.contains(where: corner.intersects) else { return corner }
        func slot(in bounds: CGRect, avoiding panels: [CGRect]) -> CGRect? {
            SpatialViewportVisibility.availableRect(in: bounds, excluding: [controls] + panels, padding: 0, contentAspectRatio: 1.4)
        }
        // Keep the card in its corner where possible. Its content scrolls
        // inside the space left by the fixed toolbar and the timeline limit.
        let near = slot(in: corner, avoiding: Array(blockers.dropFirst()))
        if let near, near.width >= min(250, width), near.height >= min(144, height) { return near }
        let bounds = CGRect(x: 12, y: groupTopInset, width: size.width - 24, height: size.height - groupTopInset - 12)
        let alternative = slot(in: bounds, avoiding: Array(blockers.dropFirst()))
        let usable = alternative.flatMap { $0.width >= min(220, width) && $0.height >= min(132, height) ? $0 : nil }
        guard let clear = usable ?? slot(in: corner, avoiding: []) ?? slot(in: bounds, avoiding: []) else { return corner }
        let fittedWidth = min(width, clear.width)
        return CGRect(x: min(max(corner.minX, clear.minX), clear.maxX - fittedWidth), y: clear.minY,
                      width: fittedWidth, height: min(height, clear.height))
    }

    private func fit(_ request: CompositionMapFitRequest?, geometry: GeometryProxy) {
        pendingFit = nil
        guard let request else { return }
        guard !workspaceBlocked, request.generation == visibilityGeneration else {
            finishFit(request.id, "地图不可操作或内容已变化。"); return
        }
        let matches: [CLLocationCoordinate2D]
        if let version = request.routeVersionID {
            matches = routes.first(where: { $0.id == version })?.coordinates.map(\.mapCoordinate) ?? []
        } else {
            matches = points.filter { request.objectIDs.contains($0.targetID) }.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
                + routes.filter { $0.eventID.map(request.objectIDs.contains) == true }.flatMap { $0.coordinates.map(\.mapCoordinate) }
                + areas.filter { request.objectIDs.contains($0.eventID) }.flatMap { $0.coordinates.map(\.mapCoordinate) }
        }
        guard !matches.isEmpty else {
            finishFit(request.id, "这些对象不在当前地图投影内。"); return
        }
        guard let rect = fittedMapRect(for: matches, size: geometry.size, excluding: mapExclusions(geometry), minimumSpan: showsFraming ? 0.16 : 0.3) else {
            finishFit(request.id, "地图可见空间被悬浮卡片遮挡，请先收起卡片；未把遮挡当作可见。"); return
        }
        let target = MapCameraPosition.rect(rect)
        if showsFraming { framing = framingState.overviewWidth.map { rect.width < $0 * 0.72 ? .local : .overview } ?? .local }
        // A remounted native map restores its settled camera, not the rect
        // that originally produced it. An identical fit then has no new end
        // callback. Compare both the requested rect and the newly seen camera.
        let restoredFit = framingState.lastCompletedFit.map {
            $0.request == target && $0.position == framingState.settledCamera?.position
        } == true
        observationTrace?(partID, "fit.request", "generation=\(visibilityGeneration),moving=\(moving),currentRequest=\(camera == target),restoredFit=\(restoredFit),hasPriorFit=\(framingState.lastCompletedFit != nil)")
        if cameraRegion != nil, !moving, camera == target || restoredFit {
            if restoredFit, camera != target { observationTrace?(partID, "fit.restored", "generation=\(visibilityGeneration)") }
            finishFit(request.id, nil)
        } else {
            pendingFit = .init(id: request.id, target: target)
            if request.routeVersionID != nil { withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { camera = target } }
            else { camera = target }
        }
    }
    private func fitOverview(from current: MKMapRect, geometry: GeometryProxy) -> Bool {
        // The workbench cards are part of its usual reading layout. Temporary
        // companion and task panels can cover it while a question is running.
        // Leave horizontal room for the outline and labels of a tall route
        // network. Maximizing its scale alone can push it into a side strip.
        guard let target = fittedMapRect(for: overviewCoordinates.map(\.mapCoordinate), size: geometry.size,
                  excluding: mapExclusions(geometry, includeReadingPanels: false), minimumAreaAspectRatio: 0.75),
              target.size.width <= MKMapSize.world.width, target.size.height <= MKMapSize.world.height,
              current.size.width > 0, current.size.height > 0,
              abs(target.midX - current.midX) > current.size.width * 0.025 ||
                  abs(target.midY - current.midY) > current.size.height * 0.025 ||
                  abs(target.size.width - current.size.width) > current.size.width * 0.05 else { return false }
        framingState.overviewWidth = target.width
        camera = .rect(target)
        return true
    }
    private func fittedMapRect(for matches: [CLLocationCoordinate2D], size: CGSize,
                               excluding occlusions: [CGRect], minimumAreaAspectRatio: Double = 0, minimumSpan: Double = 0.3) -> MKMapRect? {
        guard let south = matches.map(\.latitude).min(), let north = matches.map(\.latitude).max(),
              let west = matches.map(\.longitude).min(), let east = matches.map(\.longitude).max() else { return nil }
        let northwest = MKMapPoint(CLLocationCoordinate2D(latitude: north, longitude: west))
        let southeast = MKMapPoint(CLLocationCoordinate2D(latitude: south, longitude: east))
        let minimum = MKMapSize.world.width * minimumSpan / 360
        let contentWidth = max(minimum, abs(southeast.x - northwest.x) * 1.3)
        let contentHeight = max(minimum, abs(southeast.y - northwest.y) * 1.3)
        guard let available = SpatialViewportVisibility.availableRect(in: CGRect(origin: .zero, size: size),
            excluding: occlusions, padding: 28, contentAspectRatio: max(minimumAreaAspectRatio, contentWidth / contentHeight)),
              available.width >= 60, available.height >= 60 else { return nil }
        let scale = max(contentWidth / available.width, contentHeight / available.height)
        let mapSize = MKMapSize(width: size.width * scale, height: size.height * scale)
        // Place the fitted content in usable space, not underneath a floating
        // inspector. Map points include Mercator projection and retain aspect.
        let center = MKMapPoint(x: (northwest.x + southeast.x) / 2 - (available.midX - size.width / 2) * scale,
                                y: (northwest.y + southeast.y) / 2 - (available.midY - size.height / 2) * scale)
        return MKMapRect(origin: MKMapPoint(x: center.x - mapSize.width / 2, y: center.y - mapSize.height / 2), size: mapSize)
    }
    @discardableResult private func rebuildMarkers(using proxy: MapProxy, size: CGSize, zoomSpan: Double? = nil, animate: Bool = false) -> Bool {
        guard !moving || zoomSpan != nil, let span = zoomSpan ?? cameraRegion?.span.longitudeDelta else { return false }
        let values = seeds
        let previous = markerSeeds == values ? markerNodes : []
        guard let layout = spatialMarkerLayout(seeds: values, size: size, selected: selected, routeID: inspectedRoute?.relationID,
            longitudeSpan: span, previousNodes: previous, project: { coordinate in
                mapGeometry.point(coordinate) ?? (moving ? nil : proxy.convert(coordinate, to: .local))
            }) else { return false }
        if markerNodes != layout {
            if !reduceMotion, (animate || zoomSpan != nil), let motion = SpatialMarkerMotion.make(from: previous, to: layout,
                     previous: markerMotion, geometry: mapGeometry, size: size) {
                markerMotion = motion
                observationTrace?(partID, "markers.morph", "sprites=\(motion.sprites.count),resumed=\(motion.resumedCount)")
            } else if previous.isEmpty || markerMotion?.arrivingIDs.isSubset(of: Set(layout.map(\.id))) == false {
                markerMotion = nil
            }
            markerNodes = layout
        }
        if markerSeeds != values { markerSeeds = values }
        if let leader = framingState.groupSeedID, !layout.contains(where: { $0.isGroup && $0.members.contains { $0.id == leader } }) {
            framingState.groupSeedID = nil
        }
        return true
    }
    private func activate(_ seed: SpatialMarkerSeed, using proxy: MapProxy, offset: CGPoint = .zero) {
        framingState.groupSeedID = nil
        selectedMarker = seed
        if seed.routeID != nil, let route = routes.first(where: { "route:" + $0.id == seed.id }) {
            selectRoute(route)
            selectedLocation(canvas ? proxy.convert(seed.coordinate.mapCoordinate, to: .local).map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) } : nil)
        } else if let id = seed.objectID {
            inspectedRoute = nil
            selectedLocation(canvas ? proxy.convert(seed.coordinate.mapCoordinate, to: .local).map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) } : nil)
            select(id)
        }
    }
    @discardableResult private func publishViewport(using proxy: MapProxy, geometry: GeometryProxy) -> Bool {
        guard !workspaceBlocked, (inspectedRoute == nil || routeDetailInCard) else { reportViewport(nil, .obscured, visibilityGeneration); return true }
        guard !moving, automaticOverviewBaseline == nil, let region = cameraRegion else {
            observationTrace?(partID, "viewport.pending", "instance=\(observationInstance),generation=\(visibilityGeneration),moving=\(moving),hasCamera=\(cameraRegion != nil)")
            reportViewport(nil, .pending, visibilityGeneration); return false
        }
        if markerMotion != nil { reportViewport(nil, .pending, visibilityGeneration); return true }
        func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint? {
            mapGeometry.point(coordinate) ?? proxy.convert(coordinate, to: .local)
        }
        let seeds = self.seeds
        guard seeds.isEmpty || seeds.contains(where: { project($0.coordinate.mapCoordinate) != nil }) else {
            observationTrace?(partID, "viewport.transformPending", "instance=\(observationInstance),generation=\(visibilityGeneration),moving=\(moving),seeds=\(seeds.count)")
            reportViewport(nil, .pending, visibilityGeneration); return false
        }
        observationTrace?(partID, "viewport.ready", "instance=\(observationInstance),generation=\(visibilityGeneration),seeds=\(seeds.count),occlusions=\(occlusions.count)")
        let viewport = CGRect(origin: .zero, size: geometry.size)
        let projectedNodes = nodes.compactMap { node -> (SpatialMarkerNode, CGPoint)? in
            guard let screen = project(node.coordinate.mapCoordinate) else { return nil }
            return (node, .init(x: screen.x + node.offsetX, y: screen.y + node.offsetY))
        }
        guard let centerlines = routeLayer.centerlines(for: routeSource) else {
            reportViewport(nil, .pending, visibilityGeneration); return false
        }
        let plottedRouteIDs = Set(centerlines.map(\.id))
        let projectedPaths = centerlines.compactMap { route -> (String, [CGPoint])? in
            let path = route.coordinates.compactMap { project($0.mapCoordinate) }
            // Missing projection points cannot prove a continuous visible path.
            return path.count == route.coordinates.count ? (route.id, path) : nil
        }
        func visibility(excluding exclusions: [CGRect]) -> ReadingMapVisibility {
            let visibleNodes = projectedNodes.filter { SpatialViewportVisibility.contains($0.1, in: viewport, excluding: exclusions) }.map(\.0)
            let objects = visibleNodes.filter { !$0.isGroup }.compactMap { $0.members.first?.objectID }
            let groups = visibleNodes.filter(\.isGroup).map { node in
                ReadingMapMarkerGroup(id: node.id, objectIDs: Array(Set(node.members.compactMap(\.objectID))).sorted(),
                                      routeIDs: Array(Set(node.members.compactMap(\.routeID))).sorted())
            }
            var visibleRoutes = Set<String>(), completeRoutes = Set<String>()
            for (id, path) in projectedPaths {
                if SpatialViewportVisibility.fullyContains(path, viewport: viewport, excluding: exclusions, clearance: 4) {
                    visibleRoutes.insert(id); completeRoutes.insert(id)
                } else if SpatialViewportVisibility.intersects(path, viewport: viewport, excluding: exclusions) {
                    visibleRoutes.insert(id)
                }
            }
            return ReadingMapVisibility(objectIDs: Set(objects).sorted(), visibleRouteIDs: visibleRoutes.sorted(),
                                        fullyVisibleRouteIDs: completeRoutes.sorted(), markerGroups: groups)
        }
        let exclusions = mapExclusions(geometry)
        let plottedAreaIDs = areas.map(\.eventID)
        let areaOutlines = areas.map { area in area.coordinates.compactMap { project($0.mapCoordinate) } }
        let visibleAreaOutlineIDs: [String]? = zip(areas, areaOutlines).allSatisfy { $0.coordinates.count == $1.count }
            ? zip(plottedAreaIDs, areaOutlines).compactMap { id, points in
                guard let first = points.first,
                      SpatialViewportVisibility.intersects(points + [first], viewport: viewport, excluding: exclusions) else { return nil }
                return id
            } : nil
        let modern = mapLabelDetail == .majorPlaces ? ModernMapReferences.visible(on: mapBasemap, in: region, size: geometry.size,
            avoiding: exclusions, markers: projectedNodes, project: project) : []
        if modernPlaces != modern { modernPlaces = modern }
        let visible = visibility(excluding: exclusions)
        let remainingExclusions = mapExclusions(geometry, includeReadingPanels: false)
        let unobscured = remainingExclusions == exclusions ? visible : visibility(excluding: remainingExclusions)
        let openGroup = markerGroup
        let openMarkers = openGroup?.compactMap { seed in
            (seed.routeID ?? seed.objectID).map { ReadingMapGroupMarker(targetID: $0, category: seed.category) }
        }
        reportViewport(ReadingMapViewport(partID: partID, latitude: region.center.latitude, longitude: region.center.longitude,
            latitudeDelta: region.span.latitudeDelta, longitudeDelta: region.span.longitudeDelta,
            objectIDs: visible.objectIDs, visibleRouteIDs: visible.visibleRouteIDs, projectedRouteIDs: plottedRouteIDs.sorted(),
            markerGroups: visible.markerGroups, fullyVisibleRouteIDs: visible.fullyVisibleRouteIDs,
            withoutReadingPanels: unobscured == visible ? nil : unobscured, framing: showsFraming ? framing : nil,
            crossRegionRouteIDs: showsFraming ? shownRegionalRoutes.intersection(plottedRouteIDs).sorted() : nil,
            openGroupEventIDs: openGroup == nil ? nil : groupEvents.map { $0.objectID ?? $0.id },
            basemap: mapBasemap, modernMapLabelDetail: mapLabelDetail, modernPlaceCount: mapLabelDetail == .standard ? nil : modern.count,
            plottedAreaEventIDs: plottedAreaIDs, visibleAreaOutlineEventIDs: visibleAreaOutlineIDs,
            measuredRouteIDs: Set(projectedPaths.map(\.0)).sorted(),
            openGroupMarkers: openMarkers?.count == openGroup?.count ? openMarkers : nil), .ready, visibilityGeneration)
        return true
    }
    private func mapExclusions(_ geometry: GeometryProxy, includeReadingPanels: Bool = true) -> [CGRect] {
        let origin = geometry.frame(in: .global).origin
        let workspace = includeReadingPanels ? workspaceExclusions : workspaceWithoutReadingPanels ?? workspaceExclusions
        return occlusions + workspace.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) } + mapToolsExclusions(in: geometry.size)
    }
    private func mapToolsExclusions(in size: CGSize) -> [CGRect] {
        let toolbar = mapToolsFrame(in: size)
        guard markerGroup != nil else { return [toolbar] }
        var group = markerGroupFrame(in: size, avoiding: toolbar)
        group.size.height = min(group.height, markerGroupHeight ?? group.height)
        return [toolbar, group]
    }
    private func mapToolsFrame(in canvasSize: CGSize) -> CGRect {
        let corner = CGPoint(x: mapToolsInset, y: mapToolsTopInset)
        let size = mapToolsSize == .zero ? CGSize(width: 180, height: 98) : mapToolsSize
        let original = CGRect(origin: corner, size: size)
        guard canvas, !occlusions.isEmpty else { return original }
        let blockers = occlusions.filter { !$0.isEmpty }.map { $0.insetBy(dx: -8, dy: -8) }
        let columns = ([corner.x] + blockers.map { $0.maxX + 1 }).sorted()
        let rows = ([corner.y] + blockers.map { $0.maxY + 1 }).sorted()
        for y in rows where y >= corner.y && y + size.height <= canvasSize.height - mapToolsInset {
            for x in columns where x >= corner.x && x + size.width <= canvasSize.width - mapToolsInset {
                let rect = CGRect(origin: .init(x: x, y: y), size: size)
                if !blockers.contains(where: rect.intersects) { return rect }
            }
        }
        return original
    }
    private func screenPoint(_ ids: Set<String>, using proxy: MapProxy) -> CGPoint? {
        // An event can be recorded at several places. Keep the exact marker
        // clicked by the reader, rather than jumping to that event's first place.
        if let marker = selectedMarker, seeds.contains(where: { $0.id == marker.id }),
           marker.objectID.map(ids.contains) == true || (inspectedRoute?.eventID.map(ids.contains) == true && marker.routeID == inspectedRoute?.relationID) {
            return proxy.convert(marker.coordinate.mapCoordinate, to: .local)
        }
        guard let point = points.first(where: { ids.contains($0.targetID) }) else { return nil }
        return proxy.convert(CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude), to: .local)
    }
    private func reportLocation(using proxy: MapProxy) { selectedLocation(screenPoint(selected, using: proxy)) }
    private func locate(_ ids: Set<String>) {
        if let point = points.first(where: { ids.contains($0.targetID) }) {
            camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude), span: MKCoordinateSpan(latitudeDelta: 3, longitudeDelta: 3)))
        }
    }
}

struct CompositionClock: Equatable {
    var axis: String?
    var lower: Double?
    var upper: Double?
    var cursor: Double?
    var mapMode: CompositionMapTimeMode = .instant

    init(axis: String? = nil, lower: Double? = nil, upper: Double? = nil, cursor: Double? = nil, mapMode: CompositionMapTimeMode = .instant) {
        self.axis = axis.map { TemporalAxis($0).id }
        self.lower = lower; self.upper = upper; self.cursor = cursor; self.mapMode = mapMode
    }

    var point: TemporalQueryPoint? {
        guard let axis, let cursor else { return nil }; return TemporalAxis(axis).point(cursor)
    }
    var window: TemporalQueryWindow? {
        guard let axis, let lower, let upper else { return nil }; return TemporalAxis(axis).window(from: lower, to: upper)
    }
}

private struct TimelineTrackInput {
    let track: CompositionTimelineTrack
    let items: [CompositionItem]

    static func annotations(_ items: [CompositionItem], tracks: [Self], axis: TemporalAxis,
                            groups: [TimelineProgressGroup]) -> (visible: [TimelineRangeAnnotation], repeated: [TimelineRangeAnnotation]) {
        func range(_ item: CompositionItem) -> ClosedRange<Double>? {
            guard let from = CompositionTimelineOrder.value(item, on: axis), let to = CompositionTimelineOrder.value(item, on: axis, end: true),
                  from.isFinite, to.isFinite, to >= from else { return nil }
            return from...to
        }
        let eventRanges = Dictionary(items.compactMap { item in range(item).map { (item.objectID ?? item.id, $0) } },
                                     uniquingKeysWith: { first, _ in first })
        var visible = [TimelineRangeAnnotation](), repeated = [TimelineRangeAnnotation]()
        for input in tracks {
            let ordered = CompositionTimelineOrder.ordered(input.items, on: axis, groups: groups)
            let records = ordered.compactMap { item -> TimelineRangeAnnotation? in
                guard let position = range(item) else { return nil }
                return .init(id: input.track.id + "." + item.id, objectID: item.objectID ?? item.id, title: item.title,
                    range: position, style: input.track.style, tint: input.track.tint, trackTitle: input.track.title,
                    sourceDestinations: item.kind == "event" ? item.sourceDestinations : item.evidence.map(ReadingEvidenceDestination.quotation))
            }
            if input.track.rangeMode == .envelope, let first = records.first,
               let lower = records.map(\.range.lowerBound).min(), let upper = records.map(\.range.upperBound).max() {
                let title = input.track.title ?? "已选记录的时间范围"
                let partial = records.count < input.items.count ? " · 部分记录时间未明"
                    : records.count == 1 && lower == upper ? " · 仅一条时间记录" : ""
                visible.append(.init(id: input.track.id, objectID: first.objectID, title: title + partial,
                    range: lower...upper, style: input.track.style, tint: input.track.tint, envelopeObjectIDs: ordered.map { $0.objectID ?? $0.id }))
            } else if input.track.style == .milestones, Set(records.map(\.objectID)) == Set(eventRanges.keys),
                      records.allSatisfy({ eventRanges[$0.objectID] == $0.range }) {
                // A full mirror of the axis remains available as an optional track.
                repeated.append(contentsOf: records)
            } else {
                visible.append(contentsOf: records)
            }
        }
        return (visible, repeated)
    }
}

private struct CompositionTimeline<Card: View>: View {
    @EnvironmentObject private var typography: ReadingTypographySettings
    @EnvironmentObject private var store: AppStore
    let items: [CompositionItem]
    let tracks: [TimelineTrackInput]
    let progressGroups: [TimelineProgressGroup]
    let selected: Set<String>
    @Binding var clock: CompositionClock
    @Binding var revealedBounds: [String: ClosedRange<Double>]
    let browsing: TimelineBrowsingMemory
    let partID: String
    var compact = false
    var compactHeader = false
    var panelHeight: CGFloat? = nil
    var naturalHeightChanged: (CGFloat) -> Void = { _ in }
    var annotationShelfChanged: (CompositionCanvasLayout.TimelineShelf?) -> Void = { _ in }
    var intervalInspection: Binding<TimelineIntervalInspection?>
    var eventListInspection: Binding<TimelineEventListInspection?>
    var dateFocus: Binding<String?>
    var select: (String) -> Void
    var selectStage: ((String) -> Void)? = nil
    let card: (AnyView, AnyView) -> Card
    private let allItems: [CompositionItem]
    private let extents: [[TemporalExtent]]
    private let axes: [String]
    private let preferredAxis: String
    init(items: [CompositionItem], tracks: [TimelineTrackInput], progressGroups: [TimelineProgressGroup], selected: Set<String>, clock: Binding<CompositionClock>,
         revealedBounds: Binding<[String: ClosedRange<Double>]>, browsing: TimelineBrowsingMemory, partID: String,
         compact: Bool = false, compactHeader: Bool = false, panelHeight: CGFloat? = nil, naturalHeightChanged: @escaping (CGFloat) -> Void = { _ in },
         annotationShelfChanged: @escaping (CompositionCanvasLayout.TimelineShelf?) -> Void,
         intervalInspection: Binding<TimelineIntervalInspection?>, eventListInspection: Binding<TimelineEventListInspection?>,
         dateFocus: Binding<String?>,
         select: @escaping (String) -> Void, selectStage: ((String) -> Void)? = nil, card: @escaping (AnyView, AnyView) -> Card) {
        self.items = items; self.tracks = tracks; self.progressGroups = progressGroups; self.selected = selected
        _clock = clock; _revealedBounds = revealedBounds
        self.browsing = browsing; self.partID = partID
        self.compact = compact; self.panelHeight = panelHeight; self.naturalHeightChanged = naturalHeightChanged; self.select = select; self.selectStage = selectStage
        self.compactHeader = compactHeader; self.card = card
        self.annotationShelfChanged = annotationShelfChanged
        self.intervalInspection = intervalInspection
        self.eventListInspection = eventListInspection
        self.dateFocus = dateFocus
        let all = items + tracks.flatMap(\.items)
        let records = all.map { [$0.extent, $0.sourceExtent].compactMap { $0 } }
        allItems = all; extents = records
        axes = TemporalAxis.available(records.flatMap { $0 })
        preferredAxis = TemporalAxis.preferred(for: records) ?? ""
    }
    // These depend only on this view's input records, not on every individual
    // range binding read. Recomputing preferred(for:) inside value() made a
    // range calculation repeatedly rescan the entire collection.
    private var axis: String { clock.axis.flatMap { axes.contains($0) ? $0 : nil } ?? preferredAxis }
    private var usesOriginalTextOrder: Bool { TemporalAxis(axis).narrativeDomain == "source-order" }
    private var showsEvents: Binding<Bool> {
        Binding(get: { eventListInspection.wrappedValue?.panel == .all }, set: { visible in
            if visible { eventListInspection.wrappedValue = .init(panel: .all) }
            else if eventListInspection.wrappedValue?.panel == .all { eventListInspection.wrappedValue = nil }
        })
    }
    private func sourceUnit(_ id: String) -> SourceUnit? { store.componentDataBook?.units.first { $0.id == id } }
    private func follow(_ source: ReadingEvidenceDestination) { store.followReadingEvidence(source) }
    private func value(_ item: CompositionItem, end: Bool = false) -> Double? {
        CompositionTimelineOrder.value(item, on: TemporalAxis(axis), end: end)
    }
    private func chooseStage(_ id: String) {
        if let selectStage { selectStage(id); return }
        if let item = items.first(where: { ($0.objectID ?? $0.id) == id }),
           let window = ReadingEventPresentationPlan.presentationWindow(recorded: item.extent, source: item.sourceExtent, preferredAxis: axis) {
            clock = CompositionClock(axis: window.axis, lower: window.from, upper: window.to, cursor: window.cursor, mapMode: clock.mapMode)
        }
        select(id)
    }
    private func recordedTime(_ id: String) -> String? {
        guard let extent = items.first(where: { ($0.objectID ?? $0.id) == id })?.extent,
              !extent.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return extent.sourceText
    }
    private func selectPoint(_ id: String) {
        if let item=items.first(where:{($0.objectID ?? $0.id)==id}),let position=value(item),position>=lower,position<=upper {update(cursor:position)}
        select(id)
    }
    private var bounds: ClosedRange<Double> {
        let temporal = TemporalAxis(axis)
        let values = allItems.flatMap { [value($0), value($0, end: true),
            $0.extent.flatMap { temporal.boundaryCoordinate(for: $0) }].compactMap { $0 } }
        let selection: ClosedRange<Double>?
        if clock.axis == axis, clock.window != nil, let lower = clock.lower, let upper = clock.upper {
            selection = lower...upper
        } else { selection = nil }
        return TimelineViewport.covering(values, selection: selection,
            previous: selection == nil ? nil : revealedBounds[axis])
    }
    private var lower: Double { min(bounds.upperBound, max(bounds.lowerBound, clock.lower ?? bounds.lowerBound)) }
    private var upper: Double { min(bounds.upperBound, max(lower, clock.upper ?? bounds.upperBound)) }
    private var cursor: Double { min(upper, max(lower, clock.cursor ?? lower)) }
    private func events(_ ordered: [CompositionItem]) -> [KnowledgeEvent] {
        ordered.compactMap { item in
            guard let start = value(item) else { return nil }
            return KnowledgeEvent(id: item.objectID ?? item.id, name: item.title, startYear: Int(start), endYear: value(item, end: true).map(Int.init))
        }
    }
    private var hierarchy: [TimelineHierarchy.Band] {
        TimelineHierarchy.bands(items.map { item in
            .init(id: item.objectID ?? item.id, title: item.title,
                parentID: item.references["parentEvent"]?.count == 1 ? item.references["parentEvent"]?.first : nil,
                start: value(item), end: value(item, end: true))
        })
    }
    private var annotations: (visible: [TimelineRangeAnnotation], repeated: [TimelineRangeAnnotation]) {
        TimelineTrackInput.annotations(items, tracks: tracks, axis: TemporalAxis(axis), groups: progressGroups)
    }
    private var dateEvidence: [String: TimelineDateEvidence] {
        Dictionary(items.compactMap { TimelineDateEvidence($0) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    var body: some View {
        card(AnyView(headerControls), AnyView(axisContent.fixedSize(horizontal: false, vertical: true)))
    }

    @ViewBuilder private var headerControls: some View {
        if !axes.isEmpty {
            let binding = Binding(get: { axis }, set: { clock = CompositionClock(axis: $0, mapMode: clock.mapMode) })
            Group {
                if compactHeader {
                    Menu {
                        ForEach(axes, id: \.self) { id in
                            Button { binding.wrappedValue = id } label: {
                                if id == axis { Label(TemporalAxis(id).title, systemImage: "checkmark") }
                                else { Text(TemporalAxis(id).title) }
                            }
                        }
                    } label: {
                        Image(systemName: usesOriginalTextOrder ? "text.alignleft" : "calendar").frame(width: 32, height: 38)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .accessibilityLabel("时间轴 · \(TemporalAxis(axis).title)")
                } else {
                    Picker("时间轴", selection: binding) {
                        ForEach(axes, id: \.self) { Text(TemporalAxis($0).title).tag($0) }
                    }.labelsHidden().pickerStyle(.menu).fixedSize(horizontal: true, vertical: false).frame(minHeight: 38)
                }
            }.accessibilityIdentifier("timeline-axis-mode")
                .help("切换时间轴 · \(TemporalAxis(axis).title)")
        }
        if !items.isEmpty {
            Button { showsEvents.wrappedValue = true } label: {
                Label(compactHeader ? "\(items.count)" : "\(items.count) 个事件", systemImage: "list.bullet")
                    .font(.system(size: 13, weight: .medium)).fixedSize().frame(minHeight: 38)
            }.buttonStyle(ReadingQuietButtonStyle()).help("查看完整事件名称和出处")
                .accessibilityLabel("查看全部\(items.count)个事件")
                .accessibilityIdentifier("composition-timeline-events-" + partID)
                .popover(isPresented: showsEvents, arrowEdge: .bottom) {
                    let ordered = orderedItems
                    eventList(ordered, dates: dateEvidence, evidencePages: pageLabels(ordered))
                }
        }
    }

    private var orderedItems: [CompositionItem] {
        CompositionTimelineOrder.ordered(items, on: TemporalAxis(axis), groups: progressGroups)
    }
    private func pageLabels(_ ordered: [CompositionItem]) -> [String: String] {
        timelineEvidencePageLabels(ordered.map { ($0.objectID ?? $0.id, $0.sourceExtent ?? $0.extent) },
            units: store.componentDataBook?.units ?? [], includesSinglePages: TemporalAxis(axis).calendar != nil)
    }
    @ViewBuilder private var axisContent: some View {
        if axes.isEmpty { TimelineNoRecords(hasEvents: !allItems.isEmpty).readingPanelHeight()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { naturalHeightChanged($0) } }
        else {
                let tracks = annotations
                let dates = dateEvidence
                let ordered = orderedItems
                let evidencePages = pageLabels(ordered)
                TimelineRangeControl(lower: Binding(get: { lower }, set: { update(lower: $0) }),
                    upper: Binding(get: { upper }, set: { update(upper: $0) }), storedViewport: browsing.binding(part: partID, axis: axis), bounds: bounds,
                    events: events(ordered), selectedID: items.first(where: { selected.contains($0.objectID ?? $0.id) })?.objectID,
                    select: selectPoint, cursor: Binding(get: { cursor }, set: { update(cursor: $0) }), label: label,
                    usesRecordedDateTicks: TemporalAxis(axis).hasMonthFields,
                    monthSpacing: TemporalAxis(axis).monthSpacing(for: extents.flatMap { $0 }, including: [lower, upper, cursor]),
                    preservesSourceOrder: usesOriginalTextOrder,
                    hierarchy: hierarchy, dateEvidence: TemporalAxis(axis).calendar == nil ? dates.filter { $0.value.yearUnrecorded } : dates,
                    annotations: tracks.visible, additionalMilestones: tracks.repeated,
                    summary: TemporalAxis(axis).rangeLabel(from: lower, to: upper, units: store.componentDataBook?.units ?? []),
                    resetSelection: clock.point == nil ? nil : { clock = CompositionClock(axis: axis, mapMode: clock.mapMode) },
                    annotationSourceUnit: sourceUnit, openAnnotationSource: follow,
                    panelHeight: panelHeight.map { max(0, $0 - (compact ? 24 : 36)) },
                    leadingContent: AnyView(VStack(alignment: .leading, spacing: 8) { timelineLeading(ordered, dates: dates, evidencePages: evidencePages) }),
                    trailingContent: compact ? nil : AnyView(VStack(alignment: .leading, spacing: 8) { timelineTrailing(dates) }),
                    naturalHeightChanged: { naturalHeightChanged($0 + (compact ? 24 : 36)) },
                    annotationShelfChanged: annotationShelfChanged, intervalInspection: intervalInspection).id(axis)
                .padding(compact ? 12 : 18)
                .onChange(of: bounds, initial: true) { _, next in
                    if !axis.isEmpty, revealedBounds[axis] != next { revealedBounds[axis] = next }
                }
        }
    }
    @ViewBuilder private func timelineLeading(_ ordered: [CompositionItem], dates: [String: TimelineDateEvidence], evidencePages: [String: String]) -> some View {

                let sections = CompositionTimelineOrder.sections(ordered, on: TemporalAxis(axis), groups: progressGroups)
                if !sections.isEmpty {
                    let evidence = Dictionary(ordered.map { ($0.objectID ?? $0.id, $0.sourceDestinations) }, uniquingKeysWith: { first, _ in first })
                    TimelineProgressOverview(sections: sections, selectedIDs: selected, label: label,
                        recordedTime: recordedTime, evidencePageLabels: evidencePages, usesCalendarStages: TemporalAxis(axis).calendar != nil,
                        evidence: evidence, dateEvidence: dates, sourceUnit: sourceUnit, openSource: follow,
                        eventListInspection: eventListInspection, select: chooseStage)
                }
                TimelineInferenceRanges(dates: items.compactMap { dates[$0.objectID ?? $0.id] },
                    axis: TemporalAxis(axis), sourceUnit: sourceUnit, openSource: follow, focusedDate: dateFocus)
    }
    @ViewBuilder private func timelineTrailing(_ dates: [String: TimelineDateEvidence]) -> some View {
        if !compact, let item = items.first(where: { selected.contains($0.objectID ?? $0.id) }) {
            VStack(alignment: .leading, spacing: 8) {
                Text(item.title).font(.system(size: 18, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                if let date = dates[item.objectID ?? item.id] {
                    TimelineDateBadge(date: date, sourceUnit: sourceUnit, openSource: follow)
                } else if let extent = item.extent {
                    Text(TemporalDatePresentation.summary(extent)).font(.caption).foregroundStyle(.secondary)
                }
                if !item.summary.isEmpty { Text(item.summary).font(typography.font(for: .knowledge)).lineLimit(4) }
                if item.kind == "event", let book = store.book {
                    let destinations = item.eventCardSources(in: book)
                    if let preview = destinations.lazy.map(\.evidence.quote).first(where: {
                        $0.count <= 180 && $0.last.map(".。！？!?；;".contains) == true
                    }) {
                        Text(preview.split(whereSeparator: \.isNewline).joined(separator: " "))
                            .font(.system(size: 15, design: .serif)).foregroundStyle(.secondary)
                            .lineLimit(2).textSelection(.enabled)
                    }
                    TimelineEvidenceLinks(destinations: destinations, sourceUnit: { id in book.units.first { $0.id == id } },
                        identifier: "timeline-inline-source-" + partID + "-" + item.id, showsPageLocator: true, open: follow)
                    if item.evidence.contains(where: { $0.quote.count > 180 }) {
                        DisclosureGroup("查看完整依据") { CompositionEvidenceList(evidence: item.evidence) }
                            .font(.caption)
                    }
                } else {
                    CompositionEvidenceList(evidence: item.evidence)
                }
            }.padding(.top, 10)
        }
    }
    private func eventList(_ ordered: [CompositionItem], dates: [String: TimelineDateEvidence], evidencePages: [String: String]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(ordered) { item in
                    HStack(spacing: 4) {
                        Button {
                            showsEvents.wrappedValue = false
                            chooseStage(item.objectID ?? item.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.title).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                                let position = usesOriginalTextOrder ? evidencePages[item.objectID ?? item.id] ?? value(item).map(label) : value(item).map(label)
                                let pages = usesOriginalTextOrder ? nil : evidencePages[item.objectID ?? item.id]
                                let detail = [position, pages].compactMap { $0 }.joined(separator: " · ")
                                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                                if !item.summary.isEmpty { Text(item.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(10)
                        }.buttonStyle(ReadingQuietButtonStyle())
                        if let date = dates[item.objectID ?? item.id] {
                            TimelineDateBadge(date: date, sourceUnit: sourceUnit, openSource: follow)
                        }
                        TimelineEvidenceLinks(destinations: item.sourceDestinations, sourceUnit: sourceUnit,
                            identifier: "timeline-events-source-" + item.id, open: follow)
                    }
                }
            }.scrollTargetLayout().padding(12)
        }.modifier(ReadingScrollRestoration(scroll: eventListInspection.wrappedValue?.scroll, rowIDs: ordered.map(\.id)))
            .frame(width: 380, height: min(480, CGFloat(items.count) * 80 + 24))
    }
    private func label(_ value: Double) -> String {
        TemporalAxis(axis).label(value, units: store.book?.units ?? [])
    }
    private func update(lower nextLower: Double? = nil, upper nextUpper: Double? = nil, cursor nextCursor: Double? = nil) {
        let temporal = TemporalAxis(axis), extents = self.extents.flatMap { $0 }
        let lo = min(upper, max(bounds.lowerBound, nextLower.map { temporal.snapped($0, among: extents) } ?? lower))
        let hi = max(lo, min(bounds.upperBound, nextUpper.map { temporal.snapped($0, among: extents) } ?? upper))
        let position = nextCursor.map { temporal.snapped($0, among: extents) } ?? cursor
        clock = CompositionClock(axis: axis, lower: lo, upper: hi, cursor: min(hi, max(lo, position)), mapMode: clock.mapMode)
    }
}

private struct CompositionGraph: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.readingGraphHeightLimit) private var graphHeightLimit
    let partID: String
    let viewID: String
    let projection: CompositionProjection
    let selected: Set<String>
    let documents: Bool
    let embedded: Bool
    let width: CGFloat
    let relationLayout: CompositionRelationLayout?
    let relationFocus: GraphRelationFocus?
    let didFocusRelation: (GraphRelationFocus) -> Void
    @Binding var inspectedEdge: String?
    var select: (String) -> Void
    var deselect: () -> Void
    var moveRelationNode: (String, CGPoint) -> Bool
    @State private var positions: [String: CGPoint] = [:]
    @State private var showsRelationEvidence = false
    @State private var shownRelations = 24
    private struct SourcePosition: Hashable { var x: Double; var y: Double }
    private func graphItems(initialPositions: [String: CGPoint]) -> [GraphItem] {
        let physicalNodes = store.book?.nodes ?? []
        let nodeIndex = documents ? GraphDocumentNodeIndex(nodes: physicalNodes) : nil
        let origins: [String: SourcePosition] = Dictionary(uniqueKeysWithValues: projection.items.compactMap { item -> (String, SourcePosition)? in
            guard let index = item.documentID.flatMap({ nodeIndex?.byDocumentID[$0] }) ?? (item.documentID == nil ? nodeIndex?.byNodeID[item.id] : nil) else { return nil }
            let physical = physicalNodes[index]
            return (item.id, SourcePosition(x: physical.x, y: physical.y))
        })
        let sharedOrigins = Dictionary(grouping: origins.keys, by: { origins[$0]! })
        return projection.items.enumerated().map { index, item in
            let angle = Double(index) * 2.399963229728653, radius = max(150, sqrt(Double(index + 1)) * 115)
            let sourcePoint = origins[item.id].map { origin -> CGPoint in
                let siblings = (sharedOrigins[origin] ?? []).sorted()
                let slot = siblings.firstIndex(of: item.id) ?? 0
                // One physical node may mount several Markdown documents. The
                // composed graph projects one card per document, so give cards
                // sharing that origin stable local slots; never rewrite nodes.
                return CGPoint(x: origin.x + Double(slot % 3) * 280, y: origin.y + Double(slot / 3) * 180)
            }
            let point = positions[item.id] ?? sourcePoint ?? initialPositions[item.id] ?? CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
            return GraphItem(id: item.id, targetID: item.objectID ?? item.documentID ?? item.id, title: item.title,
                subtitle: item.documentID == nil ? (item.kind == "event" ? "事件" : "书中要素") : "Markdown", x: point.x, y: point.y,
                documentIDs: item.documentID.map { [$0] } ?? [])
        }
    }
    var body: some View {
        let ids = projection.items.map(\.id)
        let items = graphItems(initialPositions: relationLayout?.positions ?? [:])
        let visibleIDs = Set(ids)
        let lines = projection.edges.filter { visibleIDs.contains($0.fromID) && visibleIDs.contains($0.toID) }.map { edge in
            GraphLine(id: edge.id, from: edge.fromID, to: edge.toID, label: edge.label)
        }
        if items.isEmpty { CompositionEmptyState(text: documents ? "当前范围没有已保存的文档节点。" : "当前选择和时间没有可显示的关系。", icon: "point.3.connected.trianglepath.dotted") }
        else {
            VStack(alignment: .leading, spacing: 8) {
            let edge = documents ? nil : projection.edges.first { $0.id == inspectedEdge }
            GraphSurface(items: items, lines: lines, selectedID: selected.sorted().first, select: { id in
                inspectedEdge = nil
                select(id)
            },
                open: { id in
                    inspectedEdge = nil
                    if let document = store.book?.activeDocuments.first(where: { $0.id == id }), projection.items.contains(where: { $0.documentID == id }) {
                        Task { await store.openDocument(document) }
                    } else { select(id) }
                }, move: { id, x, y in
                    let point = CGPoint(x: x, y: y)
                    if !documents { return moveRelationNode(id, point) }
                    positions[id] = point
                    return true
                },
                deselect: deselect, title: "composition.\(viewID).\(partID)", isEnabled: !store.isBusy, ambientMotion: !documents,
                readingGraphFocus: relationLayout?.primaryNodes, selectedLineID: edge?.id,
                inspectLine: documents ? nil : { inspectedEdge = $0 },
                relationFocus: relationFocus, didFocusRelation: didFocusRelation)
                .frame(height: min(graphHeightLimit ?? .infinity, max(340, min(520, width * 0.65))))
                .clipShape(RoundedRectangle(cornerRadius: 18)).padding(8)
                .overlay(alignment: .topLeading) {
                    if embedded, let edge {
                        let endpoints = [edge.fromID, edge.toID].map { id in projection.items.first { $0.id == id }?.title ?? "当前对象" }
                        CompositionRelationDetails(edge: edge, endpoints: endpoints, close: { inspectedEdge = nil })
                            .id(edge.id).frame(width: min(462, max(180, width - 36))).padding(16)
                    }
                }
                .onChange(of: store.bookID) { _, _ in positions = [:] }
            if !documents, !projection.edges.isEmpty {
                let uncertain = projection.edges.filter { $0.temporalMatch == .unknown || $0.temporalMatch == .possible }.count
                if uncertain > 0 {
                    Text("时间待考 · \(uncertain)").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
                        .help("这些关系的日期还不完整；原文出处和不确定性保留在关系依据中。")
                }
                DisclosureGroup("关系与依据 · \(projection.edges.count)", isExpanded: $showsRelationEvidence) {
                    if showsRelationEvidence {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(projection.edges.prefix(shownRelations))) { edge in
                                Button {
                                    inspectedEdge = inspectedEdge == edge.id ? nil : edge.id
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(relationTitle(edge)).font(.system(size: 14)).lineLimit(3)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                                    }.padding(.horizontal, 10).frame(minHeight: 38)
                                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(ReadingQuietButtonStyle())
                                    .readingSelectionGlint(selected: inspectedEdge == edge.id, radius: 11)
                                    .accessibilityIdentifier("composition-relation-row-" + edge.id)
                            }
                            if shownRelations < projection.edges.count {
                                Button("继续显示关系依据") { shownRelations += 24 }.buttonStyle(ReadingQuietButtonStyle()).frame(minHeight: 44)
                            }
                        }.padding(.top, 10)
                    }
                }.font(.caption).padding(.horizontal, 16).padding(.bottom, 12)
                    .accessibilityIdentifier("composition-relation-catalogue-" + partID)
            }
            }.onChange(of: projection.edges.map(\.id)) { _, ids in
                shownRelations = 24
                if let inspectedEdge, !ids.contains(inspectedEdge) { self.inspectedEdge = nil }
            }.onChange(of: selected) { _, _ in
                if inspectedEdge != nil { inspectedEdge = nil }
            }
        }
    }
    private func relationTitle(_ edge: CompositionEdge) -> String {
        let from = projection.items.first { $0.id == edge.fromID }?.title ?? "当前对象"
        let to = projection.items.first { $0.id == edge.toID }?.title ?? "当前对象"
        let uncertainty = edge.temporalMatch == .possible ? " · 时间待考" : edge.temporalMatch == .unknown ? " · 时间未明" : ""
        return from + " → " + to + " · " + edge.label + uncertainty
    }
}
