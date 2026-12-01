import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ReadingCore

/// Explicit title-menu navigation shares the library card's reader intent.
/// Ordinary AppStore selection still restores a book's saved workspace route.
@MainActor enum WorkspaceBookPickerNavigation {
    static func action(for book: BookProject, store: AppStore) -> () -> Void {
        let root = store.libraryRootURL, bookID = book.id, sourceHash = book.sourceHash
        return {
            Task { @MainActor in
                guard store.libraryRootURL == root, store.canOpenBookForReading(bookID), !store.editorDirty,
                      store.books.contains(where: { $0.id == bookID && $0.sourceHash == sourceHash }) else { return }
                await store.selectBook(bookID, preferredRoute: "reader")
            }
        }
    }
}

struct WorkspaceView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.readingReduceMotion) private var reduceMotion
    @Namespace private var navigationSelection
    @State private var compactInspector = false
    @State private var showsInspector = false
    @State private var detailWidth: CGFloat = 0
    @State private var servicePopover = false
    @State private var bookPopover = false
    @State private var editingPDFPage = false
    @State private var columns: NavigationSplitViewVisibility = .detailOnly
    @StateObject private var pdfController = PDFReaderController()
    @StateObject private var floatingDock: WorkspaceDockCoordinator
    @StateObject private var pluginDefinitionDrafts = PluginDefinitionDraftStore()
    @StateObject private var bookSchemeDrafts = BookSchemeViewDraftStore()
    @State private var workspaceHeight: CGFloat = 600
    @State private var progressSize = CGSize(width: 260, height: 52)
    @State private var progressInitialCenter: CGPoint?
    @State private var progressInitialFallback = false
    @AppStorage("reading.progressLauncher.positionX.v1") private var progressLauncherX = -1.0
    @AppStorage("reading.progressLauncher.positionY.v1") private var progressLauncherY = -1.0
    @State private var progressLauncherDragOrigin: CGPoint?
    @State private var progressLauncherMovingCenter: CGPoint?
    @State private var progressLauncherDragEpoch = 0
    @State private var progressLauncherDraggingFallback = false
    @State private var readerShowsPDF = true
    @State private var readerOutline = false
    @State private var readerBookmarks = false
    @State private var positionNotes = ReaderWorkspaceView.NotePresentation()
    @State private var readerPopover: ReaderToolPopover?
    @State private var activeSheet: WorkspaceSheet?
    @State private var lastSheet: WorkspaceSheet?
    @State private var sheetClosing = false
    @State private var navigationExpanded = false
    @State private var componentPickerOwner: WorkspacePickerOwner?
    @State private var transferPickerOwner: WorkspacePickerOwner?
    @State private var pendingTransferOwner: WorkspacePickerOwner?
    @State private var pendingRoute: WorkspaceNavigationIntent?
    @State private var pendingNotesOwner: WorkspaceAuxiliaryPresentation?
    @State private var pendingSearchResultOwner: WorkspaceAuxiliaryPresentation?
    @State private var pendingSearchResultAction: (() -> Void)?
    @State private var opensCompanionAfterNavigation = false
    @State private var pendingModelRoute: String?
    @State private var showsRouteConfirmation = false
    @State private var showsModelRouteConfirmation = false
    @State private var resolvingNavigation = false
    @State private var chromeBounds: [String: CGRect] = [:]
    @State private var managementRoute: String?
    @State private var componentPresentationMountID = UUID()
    @State private var companionOpened = false
    @State private var showsCompanionDuringEvidenceVisit = false
    @AppStorage("reading.showProgress") private var showReadingPosition = true
    @State private var readingPageCount = 0
    private var hasWorkspaceOverlay: Bool { managementRoute != nil || store.hasWorkspaceAuxiliary }
    init(dock: WorkspaceDockCoordinator? = nil) {
        _floatingDock = StateObject(wrappedValue: dock ?? WorkspaceDockCoordinator())
    }
    private var edgeDockExclusions: [CGRect] {
        ["window-controls", "book", "workbench-return", "component-scope", "primary", "object-inspector",
         "reader-inline", "reader-position-notes", "composition-nearby-reading"].compactMap { chromeBounds[$0] }
    }
    private func concealsCompanionForEvidence(width: CGFloat) -> Bool {
        width > 0 && width < 900 && store.canReturnToEvidenceWorkbench && !showsCompanionDuringEvidenceVisit
    }
    private var workspaceContent: some View {
        GeometryReader { geometry in
            let evidenceConcealsCompanion = concealsCompanionForEvidence(width: geometry.size.width)
            ZStack(alignment: .topLeading) {
                Palette.canvas.ignoresSafeArea()
                ReaderEditUndoBridge().frame(width: 0, height: 0).accessibilityHidden(true)
                content
                    .allowsHitTesting(!hasWorkspaceOverlay)
                    .environment(\.workspaceCanvasBlocked, canvasInteractionBlocked)
                    .environment(\.workspaceCanvasExclusionRects, canvasExclusionRects)
                    .environment(\.workspaceCanvasExclusionsWithoutReadingPanels, canvasExclusionsWithoutReadingPanels)
                    .environment(\.workspaceProgressBounds, chromeBounds["smart-progress"] ?? .zero)
                    .environment(\.workspaceCompanionBounds, evidenceConcealsCompanion ? .zero : chromeBounds["panel.reader.companion"] ?? .zero)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(hasWorkspaceOverlay)
                    .overlay {
                        if store.route == "reader", store.selectedUnit != nil, !hasWorkspaceOverlay, store.positionNoteRequest == nil {
                            FloatingReadingDock(id: "reader-tools", viewport: geometry.size, allowsDragging: !editingPDFPage,
                                                autoHides: true, keepsExpanded: readerPopover != nil || editingPDFPage) { readerControls }
                        }
                    }
                    .clipped()
                if store.isBusy && !store.isSmartReadingRunning && !viewingWorkflow && !viewingGraph && !viewingSpatial && store.route != "reader" {
                    footer.frame(maxWidth: 310).readingGlass(radius: 16)
                        .padding(.trailing, 24).padding(.bottom, 86).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
                topIslands(width: geometry.size.width).padding(.top, ReadingLayout.workspaceToolbarTopInset).padding(.leading, 16).padding(.trailing, 24)
                    .allowsHitTesting(!hasWorkspaceOverlay && store.positionNoteRequest == nil)
                    .opacity(hasWorkspaceOverlay ? 0 : 1).accessibilityHidden(hasWorkspaceOverlay)
                if store.book != nil, store.route != "library", store.route != "query", store.route != "knowledgeLibrary",
                   store.route == "reader" || store.readingCompanionVisible || companionOpened || floatingDock.attachments["panel.reader.companion"] != nil {
                    readingCompanion(in: geometry).zIndex(4)
                }
                if (store.book?.smartReading != nil || store.hasBackgroundReadingProgress || store.hasPendingWorkbenchLayout || (store.aiProgress.isRunning && store.aiProgress.bookID == store.bookID && store.aiProgress.libraryRoot == store.libraryRootURL) || (store.isCompanionGenerating && store.companionProgress.bookID == store.bookID && store.companionProgress.libraryRoot == store.libraryRootURL) || (store.isQueryBusy && store.queryProgressState.value.bookID == store.bookID && store.queryProgressState.value.libraryRoot == store.libraryRootURL) || (store.isSummaryRequestRunning && store.summaryProgressState.value.bookID == store.bookID && store.summaryProgressState.value.libraryRoot == store.libraryRootURL)) && !store.storageState.working && !hasWorkspaceOverlay && !navigationExpanded && store.route != "library" {
                    floatingProgress(in: geometry).zIndex(6)
                }
                if !hasWorkspaceOverlay {
                    readingPosition(in: geometry).zIndex(6.5)
                }
                if store.book != nil && store.route != "library" && !hasWorkspaceOverlay && !navigationExpanded
                    && !store.isBusy && store.positionNoteRequest == nil {
                    readerMemoryNotice(in: geometry).zIndex(5)
                }
                if let notes = store.notesPresentation, notes.matches(store) {
                    auxiliaryOverlay(notes, viewport: geometry.size).id(notes.id)
                        .opacity(store.auxiliaryPresentation == nil && managementRoute == nil ? 1 : 0)
                        .allowsHitTesting(store.auxiliaryPresentation == nil && managementRoute == nil)
                        .accessibilityHidden(store.auxiliaryPresentation != nil || managementRoute != nil)
                        .zIndex(7)
                }
                if let auxiliary = store.auxiliaryPresentation, auxiliary.matches(store) {
                    auxiliaryOverlay(auxiliary, viewport: geometry.size).id(auxiliary.id)
                        .opacity(managementRoute == nil ? 1 : 0)
                        .allowsHitTesting(managementRoute == nil)
                        .accessibilityHidden(managementRoute != nil)
                        .zIndex(8)
                }
                if let managementRoute {
                    managementOverlay(managementRoute)
                        .transition(.opacity.combined(with: .scale(scale: 0.985))).zIndex(9)
                }
                if navigationExpanded {
                    sidebar.frame(width: min(286, geometry.size.width - 96), height: min(navigationContentHeight, max(100, geometry.size.height - 126)))
                        .readingGlass(radius: 24).padding(.leading, 16).padding(.top, 88)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading))).zIndex(10)
                }

            }
            .workspaceFloatingLayer(active: !hasWorkspaceOverlay && !navigationExpanded && store.positionNoteRequest == nil,
                 dock: floatingDock, avoiding: edgeDockExclusions, suppressing: evidenceConcealsCompanion ? ["panel.reader.companion"] : [])
            .onPreferenceChange(WorkspaceChromeBoundsPreference.self) { value in
                if chromeBounds != value { chromeBounds = value }
            }
            .onAppear { detailWidth = geometry.size.width; workspaceHeight = geometry.size.height }
            .onChange(of: geometry.size.height) { _, height in workspaceHeight = height }
            .onChange(of: geometry.size.width) { _, width in
                detailWidth = width
                if width < 920 { showsInspector = false }
            }
            .onChange(of: store.readingCompanionVisible) { _, visible in if visible { companionOpened = true } }
            .onChange(of: store.canReturnToEvidenceWorkbench) { _, visiting in if !visiting { showsCompanionDuringEvidenceVisit = false } }
            .onChange(of: store.pdfNavigationToken) { _, _ in
                if store.canReturnToEvidenceWorkbench { showsCompanionDuringEvidenceVisit = false }
                if store.focusedPDFScanRegion != nil { readerShowsPDF = true }
            }
            .onChange(of: store.readingCompanionRevealRequest) { _, request in
                guard request != nil, store.route == "reader", !hasWorkspaceOverlay else { return }
                if store.canReturnToEvidenceWorkbench { showsCompanionDuringEvidenceVisit = true }
                bringReadingCompanionForward()
            }
            .onChange(of: store.bookID) { _, _ in companionOpened = false }
            .onChange(of: store.libraryRootURL) { _, _ in companionOpened = false }
        }
        .ignoresSafeArea(.container, edges: .top)
        .buttonStyle(ReadingQuietButtonStyle())
        .environmentObject(pdfController)
        .environment(\.bookSchemeDraftStore, bookSchemeDrafts)
        .serviceProfileChangeConfirmation(store: store)
        .tint(Palette.accent)
        .focusedSceneValue(\.readerFindAction, readerFindAction)
        .task(id: store.libraryRootURL) { await store.refreshReaderMemory() }
    }

    /// Keep the live conversation above both canvases. Opening a source page
    /// must not rebuild the chat scroll view and its already measured answers.
    private func readingCompanion(in geometry: GeometryProxy) -> some View {
        let evidenceConcealsCompanion = concealsCompanionForEvidence(width: geometry.size.width)
        let hidden = hasWorkspaceOverlay || store.positionNoteRequest != nil
        let origin = geometry.frame(in: .global).origin
        let obstacles = ["pdf-search", "pdf-thumbnails", "panel.reader.outline"].compactMap { chromeBounds[$0] }
            .map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
        return ReaderFloatingPanel(title: "伴读与对话", icon: "sparkles",
            width: max(376, ReadingCompanionToolbarMetrics.minimumPanelWidth), height: 620,
            minimumWidth: ReadingCompanionToolbarMetrics.minimumPanelWidth, isPresented: $store.readingCompanionVisible,
            viewport: geometry.size, avoidRects: obstacles, elevated: true, showsRestoreButton: false,
            unifiedDismiss: true, resizable: true, showsCompanionTabs: true) { ReaderAIPanel() }
            .allowsHitTesting(!hidden).opacity(hidden ? 0 : 1).accessibilityHidden(hidden)
            .transformPreference(WorkspaceChromeBoundsPreference.self) {
                if evidenceConcealsCompanion { $0.removeValue(forKey: "panel.reader.companion") }
            }
            .environment(\.workspaceCanvasBlocked, store.route == "reader" ? canvasInteractionBlocked : hidden)
    }

    private var deletionPresented: Binding<Bool> {
        Binding(get: { store.deletionRequest != nil }, set: { visible in if !visible { store.deletionRequest = nil } })
    }
    private var navigationConfirmedWorkspace: some View {
        workspaceContent
        .onOpenURL { url in Task { await store.openInternalURL(url) } }
        .confirmationDialog("要保存笔记的修改吗？", isPresented: $showsRouteConfirmation, presenting: pendingRoute) { destination in
            Button("保存并继续") { saveDocumentAndNavigate(to: destination) }.disabled(store.isBusy)
            Button("放弃修改并继续", role: .destructive) {
                guard pendingNotesOwner?.id == store.notesPresentation?.id, pendingNotesOwner?.matches(store) == true else { clearPendingSearchResult(); pendingRoute = nil; pendingNotesOwner = nil; return }
                pendingRoute = nil; pendingNotesOwner = nil; showsRouteConfirmation = false
                store.discardDraftForWorkspaceNavigation(); finishConfirmedNavigation(to: destination)
            }.disabled(store.isBusy)
            Button("继续编辑", role: .cancel) { clearPendingSearchResult(); pendingRoute = nil; pendingNotesOwner = nil; opensCompanionAfterNavigation = false; showsRouteConfirmation = false }
        } message: { _ in Text("保存后继续本次操作，也可以放弃本次未保存修改；已保存的笔记会保留。") }
        .confirmationDialog("当前模型配置尚未保存", isPresented: $showsModelRouteConfirmation, presenting: pendingModelRoute) { destination in
            Button("保存并继续") { resolveModelNavigation(to: destination, save: true) }.disabled(!store.canEditAISettings)
            Button("放弃更改并继续", role: .destructive) { resolveModelNavigation(to: destination, save: false) }.disabled(!store.canEditAISettings)
            Button("继续编辑", role: .cancel) { pendingModelRoute = nil; opensCompanionAfterNavigation = false; showsModelRouteConfirmation = false }
        } message: { _ in Text("保存到本机配置；取消可继续编辑。") }
        .onChange(of: showsRouteConfirmation) { _, visible in
            if !visible && !resolvingNavigation { clearPendingSearchResult(); pendingRoute = nil; pendingNotesOwner = nil; opensCompanionAfterNavigation = false }
        }
        .onChange(of: showsModelRouteConfirmation) { _, visible in
            if !visible && !resolvingNavigation { pendingModelRoute = nil; opensCompanionAfterNavigation = false }
        }
    }
    private var presentedWorkspace: some View {
        navigationConfirmedWorkspace
        .sheet(item: sheetBinding, onDismiss: finishSheetDismissal) { sheet in
            switch sheet {
            case .settings: ProviderSettingsView(onClose: { closeSheet(.settings) }).environmentObject(store).frame(width: min(860, max(300, detailWidth - 40)), height: min(660, max(300, workspaceHeight - 40)))
            case .ocr: PDFOCRPanel().environmentObject(store).frame(width: 560, height: 460)
            case .plugins: PluginLibraryView(onClose: { closeSheet(.plugins) }, draftStore: pluginDefinitionDrafts).environmentObject(store).frame(width: min(900, max(300, detailWidth - 40)), height: min(680, max(300, workspaceHeight - 40)))
            case .password(let request): PDFPasswordSheet(request: request).environmentObject(store)
            case .cover(let request): BookCoverCropView(request: request, close: { closeSheet(.cover(request)) },
                previewWidth: min(320, max(180, min(detailWidth - 88, (workspaceHeight - 180) * 0.78)))).environmentObject(store)
            case .workbenchPack(let request): WorkbenchPackSheet(request: request, close: { closeSheet(.workbenchPack(request)) }).environmentObject(store)
            case .scanReview(let request):
                PDFScanReviewSheet(request: request, availableWidth: max(350, detailWidth),
                                   maximumPreviewHeight: min(610, max(230, workspaceHeight - 205)),
                                   activity: store.pdfReviewActivity).environmentObject(store)
            }
        }
        .onChange(of: modalSignature) { _, _ in reconcileSheet() }
        .onChange(of: managementRoute) { _, route in
            if route != nil { dismissNavigationPickers(); readerPopover = nil; navigationExpanded = false; bookPopover = false; servicePopover = false; store.queryAllowsOrganizing = false }
        }
        .onChange(of: store.notesPresentation?.id) { _, id in
            if let pendingNotesOwner, pendingNotesOwner.id != id {
                clearPendingSearchResult(); pendingRoute = nil; self.pendingNotesOwner = nil; showsRouteConfirmation = false
            }
        }
        .onChange(of: store.activeAuxiliaryPresentation?.id) { _, id in
            if let pendingSearchResultOwner, pendingSearchResultOwner.id != id { clearPendingSearchResult() }
            if id != nil {
                dismissNavigationPickers(); readerPopover = nil; navigationExpanded = false; bookPopover = false; servicePopover = false
                if store.activeAuxiliaryPresentation?.kind != .readerMemoryOptions { store.queryAllowsOrganizing = false }
            }
        }
        .onChange(of: store.isSavingDocument) { _, saving in if !saving { reconcileSheet() } }
        .onChange(of: resolvingNavigation) { _, resolving in if !resolving { reconcileSheet() } }
        .onChange(of: activeSheet?.id) { _, id in
            if id != nil { dismissNavigationPickers(); readerPopover = nil; navigationExpanded = false; bookPopover = false; servicePopover = false }
        }
        .onChange(of: viewingPDF) { _, visible in
            if !visible, readerPopover != .navigation { readerPopover = nil }
        }
        .onChange(of: bookPopover) { _, visible in if !visible { servicePopover = false } }
    }
    private var persistedWorkspace: some View {
        presentedWorkspace
        .onAppear { repairLegacyManagementRoute(); reconcileSheet(); restoreReaderMemory(); refreshReadingPageCount() }
        .onChange(of: store.book?.units.count) { _, _ in refreshReadingPageCount() }
        .onChange(of: store.workspaceMemoryRevision) { _, _ in restoreReaderMemory() }
        .onChange(of: readerShowsPDF) { _, value in store.updateWorkspaceMemory { $0.readerShowsPDF = value } }
        .onChange(of: readerOutline) { _, value in store.updateWorkspaceMemory { $0.readerOutline = value } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in captureAndFlushWorkspace() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in captureAndFlushWorkspace() }
        .onChange(of: store.requestedWorkspaceInternalURL) { _, url in
            guard let url else { return }
            let owner = store.requestedWorkspaceInternalURLOwner
            store.requestedWorkspaceInternalURL = nil; store.requestedWorkspaceInternalURLOwner = nil
            guard owner?.id == store.notesPresentation?.id, owner?.matches(store) == true else { return }
            requestNavigation(.internalURL(url))
        }
        .onChange(of: store.requestedWorkspaceRoute, initial: true) { _, route in
            guard let route else { return }; store.requestedWorkspaceRoute = nil; navigate(route)
        }
    }
    private var guardedWorkspace: some View {
        persistedWorkspace
        .confirmationDialog(Text(store.deletionRequest?.confirmationTitle ?? "移入回收站？"), isPresented: deletionPresented, presenting: store.deletionRequest) { request in
            Button(request.actionTitle, role: request.kind == .book ? nil : .destructive) { store.confirmDeletion(request) }
            Button("取消", role: .cancel) { store.deletionRequest = nil }
        } message: { request in Text("“\(request.title)”\n" + request.detail) }
        .confirmationDialog("这本书已有阅读方案，重新预读？", isPresented: Binding(
            get: { store.pendingPlanRegeneration != nil },
            set: { if !$0 { store.cancelPlanRegeneration() } }), presenting: store.pendingPlanRegeneration) { _ in
            Button("重新预读") { store.confirmPlanRegeneration() }
            Button("保留原方案", role: .cancel) { store.cancelPlanRegeneration() }
        } message: { review in
            Text("《\(review.bookTitle)》的新方案准备成功后更新；原书、笔记和已有分析保留。此操作会再次请求AI。")
        }
        .alert("需要处理", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.dismissErrorAfterViewUpdate() } })) {
            Button("知道了", role: .cancel) { store.dismissErrorAfterViewUpdate() }
        } message: { Text(store.errorMessage ?? "") }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            guard !store.isBusy, let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, _ in
                if let data = value as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { Task { @MainActor in store.importBook(url) } }
            }
            return true
        }
    }
    var body: some View {
        guardedWorkspace
        .onChange(of: componentPresentation, initial: true) { _, value in store.renderedComponentPresentation = value }
        .onDisappear {
            if store.renderedComponentPresentation?.mountID == componentPresentationMountID { store.renderedComponentPresentation = nil }
        }
        .onChange(of: store.bookID) { _, _ in
            dismissNavigationPickers(); showsInspector = false; compactInspector = false; readerPopover = nil; readerBookmarks = false
            positionNotes = .init(); progressSize = CGSize(width: 260, height: 52); refreshReadingPageCount()
            if let request = store.workbenchPackRequest, !request.owner.matches(store) { store.workbenchPackRequest = nil }
        }
        .onChange(of: store.libraryRootURL) { _, _ in
            clearPendingSearchResult(); dismissNavigationPickers(); positionNotes = .init()
            if let request = store.workbenchPackRequest, !request.owner.matches(store) { store.workbenchPackRequest = nil }
        }
        .onChange(of: navigationExpanded) { _, visible in if !visible { dismissNavigationPickers() } }
        .onChange(of: store.route) { old, next in
            readerPopover = nil
            if next != "reader" { positionNotes.fan = nil }
            if ["models", "plugins", "book.scheme", "preferences"].contains(next) {
                store.route = ["models", "plugins", "book.scheme", "preferences"].contains(old) ? (store.book == nil ? "library" : "reader") : old
                presentManagement(next)
            } else if viewingGraph || viewingSpatial { showsInspector = false; compactInspector = false }
        }
    }
    private var componentPresentation: ReadingComponentPresentation {
        ReadingComponentPresentation(mountID: componentPresentationMountID, root: store.libraryRootURL,
            bookID: store.bookID, sourceHash: store.book?.sourceHash, route: store.isNotesForeground ? "editor" : store.route,
            unobscured: !workspaceInteractionBlocked && !servicePopover && (store.isNotesForeground || !store.hasWorkspaceAuxiliary))
    }
    private func refreshReadingPageCount() { readingPageCount = store.book?.units.compactMap(\.page).max() ?? 0 }
    private var positionPercent: Int {
        if viewingPDF, pdfController.isReady, pdfController.pageCount > 0 { return min(100, max(0, Int((Double(pdfController.page) / Double(pdfController.pageCount) * 100).rounded()))) }
        if let page = store.selectedUnit?.page, readingPageCount > 0 { return min(100, max(0, Int((Double(page) / Double(readingPageCount) * 100).rounded()))) }
        guard let unit = store.selectedUnit, let count = store.book?.units.count, count > 0 else { return 0 }
        return min(100, max(0, Int((Double(unit.order + 1) / Double(count) * 100).rounded())))
    }
    private func readingPosition(in geometry: GeometryProxy) -> some View {
        let global = geometry.frame(in: .global)
        let obstacles = chromeBounds.filter { $0.key != "reading-position" && $0.key != "window-drag" }.values.map { $0.offsetBy(dx: -global.minX, dy: -global.minY) }
        let isReading = store.route == "reader" && store.book != nil
        let quoteReviewTitle: String?
        if viewingPDF, pdfController.isReady, let target = store.currentFocusedPDFQuoteReview,
           pdfController.page == target.page, let book = store.book {
            quoteReviewTitle = PDFQuoteReview.record(for: target, in: book) == nil ? "复核原句" : "查看复核"
        } else { quoteReviewTitle = nil }
        return WorkspaceReadingStatus(activity: store.pdfReviewActivity, preparation: store.readingPreparationState,
            viewport: geometry.size, obstacles: obstacles, isReading: isReading,
            percentage: isReading && showReadingPosition ? positionPercent : nil,
            quoteReviewTitle: quoteReviewTitle, openQuoteReview: store.openFocusedPDFQuoteReview)
    }
    @ViewBuilder private func readerMemoryNotice(in geometry: GeometryProxy) -> some View {
        let global = geometry.frame(in: .global)
        let obstacles = chromeBounds.filter { $0.key != "reader-memory" }.values.map { $0.offsetBy(dx: -global.minX, dy: -global.minY) }
        let area = CGRect(x: 16, y: 88, width: max(0, geometry.size.width - 32), height: max(0, geometry.size.height - 104))
        if let frame = FloatingChromeGeometry.place(size: CGSize(width: 126, height: 36),
            preferredOrigin: CGPoint(x: 22, y: geometry.size.height - 97), within: area, avoiding: obstacles) {
            ReaderMemoryNotice(session: store.readingMemory) { navigate("readerMemory") }
                .workspaceChromeBounds("reader-memory").position(x: frame.midX, y: frame.midY)
        }
    }
    private func floatingProgress(in geometry: GeometryProxy) -> some View {
        let global = geometry.frame(in: .global)
        let available = CGRect(x: 20, y: 88, width: max(0, geometry.size.width - 40), height: max(0, geometry.size.height - 112))
        // A transient sentence card yields to settled panels. Including it
        // here makes merely hovering a sentence hide an expanded progress
        // panel, then makes the card move again when that panel disappears.
        let obstacles = chromeBounds.filter { $0.key != "smart-progress" && $0.key != "window-drag" && $0.key != "reading-position" && $0.key != "reader-inline" }.map {
            $0.value.offsetBy(dx: -global.minX, dy: -global.minY)
        }
        let preferred = CGPoint(x: geometry.size.width < 700 ? 68 : 80, y: geometry.size.height - 104 - progressSize.height)
        let placement = FloatingChromeGeometry.place(size: progressSize, preferredOrigin: preferred, within: available, avoiding: obstacles)
        let circle = CGSize(width: 52, height: 52)
        let saved = WorkspacePoint(x: progressLauncherX, y: progressLauncherY)
        let manualPanelCenter = progressLauncherMovingCenter.map { FloatingLauncherGeometry.clampedCenter($0, viewport: geometry.size, control: progressSize) }
            ?? FloatingLauncherGeometry.restoredCenter(saved, viewport: geometry.size, control: progressSize)
        let usesFallback = (manualPanelCenter == nil && (progressInitialCenter == nil ? placement == nil : progressInitialFallback)) || (progressLauncherDragOrigin != nil && progressLauncherDraggingFallback)
        let compact = usesFallback ? FloatingChromeGeometry.place(size: circle, preferredOrigin: preferred, within: available, avoiding: obstacles) : nil
        let retainedCenter = progressInitialCenter.map { FloatingLauncherGeometry.clampedCenter($0, viewport: geometry.size, control: progressSize) }
        let backgroundResult = store.savedBackgroundWorkbench
        let openedResultDock = progressSize.width <= 56 && backgroundResult?.viewID == store.route
        let frame = (manualPanelCenter ?? (openedResultDock ? nil : retainedCenter)).map {
            CGRect(x: $0.x - progressSize.width / 2, y: $0.y - progressSize.height / 2, width: progressSize.width, height: progressSize.height)
        }
            ?? placement ?? CGRect(origin: preferred, size: progressSize)
        let compactCenter = progressLauncherMovingCenter.map { FloatingLauncherGeometry.clampedCenter($0, viewport: geometry.size, control: circle) }
            ?? FloatingLauncherGeometry.restoredCenter(saved, viewport: geometry.size, control: circle)
            ?? progressInitialCenter.map { FloatingLauncherGeometry.clampedCenter($0, viewport: geometry.size, control: circle) }
            ?? FloatingLauncherGeometry.clampedCenter(compact.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: preferred.x + 26, y: preferred.y + 26), viewport: geometry.size, control: circle)
        let hasBackgroundResult = backgroundResult != nil
        let layoutNeedsAttention = store.hasPendingWorkbenchLayout && !store.isQueryBusy
        func cancelDrag() {
            progressLauncherDragOrigin = nil; progressLauncherMovingCenter = nil; progressLauncherDraggingFallback = false
        }
        func resetPosition() {
            progressLauncherDragEpoch += 1; cancelDrag(); progressLauncherX = -1; progressLauncherY = -1
            progressInitialFallback = placement == nil
            progressInitialCenter = placement.map { CGPoint(x: $0.midX, y: $0.midY) } ?? compactCenter
        }
        func interaction(at center: CGPoint, fallback: Bool) -> FloatingLauncherInteraction {
            FloatingLauncherInteraction(epoch: progressLauncherDragEpoch, begin: {
                let id = fallback ? "workspace.progress.compact" : "workspace.progress"
                let settled = floatingDock.frame(for: id)
                progressLauncherDragOrigin = settled.map { CGPoint(x: $0.midX, y: $0.midY) } ?? center
                progressLauncherDraggingFallback = fallback
            }, move: { delta, finished in
                guard let start = progressLauncherDragOrigin else { return }
                let point = FloatingLauncherGeometry.clampedCenter(CGPoint(x: start.x + delta.width, y: start.y + delta.height), viewport: geometry.size, control: circle)
                if finished {
                    if let normalized = FloatingLauncherGeometry.normalizedPosition(point, viewport: geometry.size, control: circle) {
                        progressLauncherX = normalized.x; progressLauncherY = normalized.y
                    }
                    cancelDrag()
                } else { progressLauncherMovingCenter = point }
            }, cancel: cancelDrag)
        }
        return ZStack(alignment: .topLeading) {
          SmartReadingProgressPanel(activityState: store.aiProgressState, companionState: store.companionProgressState, queryState: store.queryProgressState, summaryState: store.summaryProgressState,
              maximumExpandedHeight: max(100, min(430, geometry.size.height - 220)),
              compactInteraction: interaction(at: CGPoint(x: frame.midX, y: frame.midY), fallback: false), resetCompactPosition: resetPosition).environmentObject(store)
            .background {
                GeometryReader { panel in Color.clear.preference(key: WorkspaceProgressSizePreference.self, value: panel.size) }
            }
            .onPreferenceChange(WorkspaceProgressSizePreference.self) { value in
                guard value.width.isFinite, value.height.isFinite, value.width > 0, value.height > 0,
                      abs(value.width - progressSize.width) > 0.5 || abs(value.height - progressSize.height) > 0.5 else { return }
                progressSize = value
            }
            .workspaceChromeBounds("smart-progress")
            .transformPreference(WorkspaceChromeBoundsPreference.self) { if usesFallback || floatingDock.attachments["workspace.progress"] != nil { $0.removeValue(forKey: "smart-progress") } }
            .opacity(usesFallback ? 0 : 1).allowsHitTesting(!usesFallback).accessibilityHidden(usesFallback)
            .workspaceFloatingWindow("workspace.progress", size: progressSize, visible: !usesFallback, title: "AI任务进度", icon: "sparkles",
                avoidsOtherPanels: openedResultDock && manualPanelCenter == nil)
            .position(x: frame.midX, y: frame.midY)
          if usesFallback {
            Button { openActiveProgress() } label: {
                Image(systemName: layoutNeedsAttention ? "clock.badge.exclamationmark" : hasBackgroundResult ? "checkmark.circle.fill" :
                    store.isSmartReadingRunning || store.isCompanionGenerating || store.isQueryBusy || store.isManagingQueryMemory ? "sparkles" : "book.pages")
                    .font(.system(size: 20, weight: .medium)).foregroundStyle(Palette.accent)
                    .frame(width: 52, height: 52).contentShape(Circle())
            }.buttonStyle(ReadingQuietButtonStyle()).readingGlass(radius: 26, interactive: true)
                .overlay { FloatingLauncherPointerInput(interaction: interaction(at: compactCenter, fallback: true), activate: openActiveProgress) }
                .help(store.pendingBackgroundWorkbenchReply != nil && !store.isQueryBusy
                    ? "工作台已保存，右键可续写回答"
                    : "点击查看当前AI任务进度与结果；拖动调整位置")
                .accessibilityLabel(layoutNeedsAttention ? "查看工作台待保存的调整" : hasBackgroundResult ? "打开后台整理成果" : "查看AI任务进度")
                .contextMenu {
                    if store.hasBackgroundReadingProgress { Button("查看整理过程") { store.showAIRequestHistory(store.queryProgressState) } }
                    if store.canContinueBackgroundWorkbenchReply {
                        Button("续写回答", action: store.continueBackgroundWorkbenchReply)
                    }
                    if store.isCompanionGenerating { Button("停止本次伴读，其他任务继续") { store.cancelAIActivity(store.companionProgress.runID) } }
                    if store.isQueryBusy { Button("停止本次对话，其他任务继续") { store.cancelAIActivity(store.queryProgressState.value.runID) } }
                    if store.isManagingQueryMemory { Button("停止整理摘要，其他任务继续") { store.cancelAIActivity(store.summaryProgressState.value.runID) } }
                    if store.isSmartReadingRunning { Button("暂停分析，保留已读内容") { store.pauseReading() } }
                    Button("还原浮钮位置", action: resetPosition)
                }
                .workspaceChromeBounds("smart-progress")
                .workspaceFloatingWindow("workspace.progress.compact", size: circle, avoidsOtherPanels: openedResultDock && manualPanelCenter == nil)
                .position(compactCenter)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear {
                if progressInitialCenter == nil {
                    progressInitialFallback = placement == nil
                    progressInitialCenter = usesFallback ? compactCenter : CGPoint(x: frame.midX, y: frame.midY)
                }
            }
            .onChange(of: geometry.size) { _, _ in progressLauncherDragEpoch += 1; cancelDrag() }
            .onChange(of: store.bookID) { _, _ in progressLauncherDragEpoch += 1; cancelDrag() }
    }
    private func openActiveProgress() {
        if store.hasPendingWorkbenchLayout && !store.isQueryBusy {
            store.readingCompanionVisible = true; store.readingCompanionTab = "chat"
        } else if store.hasBackgroundReadingProgress {
            if store.savedBackgroundWorkbench != nil { store.openBackgroundWorkbench() }
            else { store.showAIRequestHistory(store.queryProgressState) }
        } else if store.isCompanionGenerating {
            store.readingCompanionVisible = true; store.readingCompanionTab = "companion"
        } else if store.isQueryBusy {
            store.readingCompanionVisible = true; store.readingCompanionTab = "chat"
        } else if store.isManagingQueryMemory {
            store.readingCompanionVisible = true; store.readingCompanionTab = "chat"; store.queryMemoryRequested = true
        } else { navigate("workflow") }
    }
    private func restoreReaderMemory() {
        readerShowsPDF = store.workspaceMemory.readerShowsPDF
        readerOutline = store.workspaceMemory.readerOutline
    }
    private func captureAndFlushWorkspace() {
        NotificationCenter.default.post(name: Notification.Name("ReadingBookCaptureWorkspaceMemory"), object: nil)
        store.flushWorkspaceMemory(); store.flushDocumentDraft(); store.flushKnowledgeFollowUpDraft()
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                BrandGlyph(name: "mark").frame(width: 25, height: 25).foregroundStyle(Palette.accent)
                Text("阅读工作台").font(.system(size: 17, weight: .semibold))
                Spacer(minLength: 0)
                Button { withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { navigationExpanded = false } } label: { Image(systemName: "xmark") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("收起导航")
            }.padding(.leading, 18).padding(.trailing, 8).padding(.vertical, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    routeButton("书库", icon: "books.vertical", route: "library")
                    routeButton("跨书知识库", icon: KnowledgeWorkspaceView.icon, route: "knowledgeLibrary")
                    routeButton("阅读记忆", icon: "brain", route: "readerMemory")
                        .accessibilityIdentifier("workspace-open-reader-memory")
                    if store.book != nil {
                        Divider().padding(.vertical, 8)
                        routeButton("原文阅读", icon: "book.pages", route: "reader")
                        routeButton("智能阅读", icon: "sparkles", route: "workflow")
                        routeButton("与书对话", icon: "bubble.left.and.bubble.right", route: "query")
                        routeButton("我的笔记", icon: "square.and.pencil", route: "editor")
                        Divider().padding(.vertical, 8)
                        Text("本书组件").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 5)
                        ForEach(componentViews) { view in
                            routeButton(view.title, icon: WorkspaceComponentRegistry.shared.component(for: view)?.icon ?? "puzzlepiece.extension", route: view.id)
                                .contextMenu {
                                    if WorkbenchPack.canExport(view) {
                                        Button { store.prepareWorkbenchExport(view.id) } label: { Label("导出为读法…", systemImage: "square.and.arrow.up") }
                                            .disabled(store.isBusy)
                                    }
                                    let count = WorkspaceComponentRegistry.shared.removalIDs(for: view, in: store.book?.views ?? []).count
                                    Button(count > 1 ? "将组件及 \(count - 1) 个重复入口移入回收站" : "将组件移入回收站", role: .destructive) {
                                        let sourceBookID = store.bookID
                                        Task { guard store.bookID == sourceBookID else { return }; await store.removeView(view.id) }
                                    }.disabled(store.isBusy || store.editorDirty)
                                }
                        }
                        componentPickerButton.padding(.horizontal, 4).padding(.top, 6)
                    }
                    Divider().padding(.vertical, 8)
                    routeButton("插件与组件", icon: "puzzlepiece.extension", route: "plugins")
                    routeButton("设置", icon: "gearshape", route: "preferences")
                    routeButton("搜索", icon: "magnifyingglass", route: "librarySearch").help("搜索本书与书库")
                    routeButton("回收站", icon: "trash", route: "trash")
                    transferPickerButton.padding(.horizontal, 4).padding(.top, 6)
                }.padding(.horizontal, 10).padding(.bottom, 14)
            }
        }.onDisappear { dismissNavigationPickers() }
    }
    private var navigationPickerWidth: CGFloat { min(340, max(240, detailWidth - 48)) }
    private var navigationPickerHeight: CGFloat { max(160, workspaceHeight - 120) }
    private var navigationPickerEnabled: Bool { !store.isBusy && !store.editorDirty && !store.isSavingDocument && !resolvingNavigation }
    private var componentPickerButton: some View {
        Button {
            guard navigationPickerEnabled, store.book != nil, !addableComponents.isEmpty else { return }
            transferPickerOwner = nil; pendingTransferOwner = nil
            componentPickerOwner = WorkspacePickerOwner(store: store)
        } label: { WorkspacePickerEntryLabel(title: "添加组件", icon: "plus.square.on.square", expanded: componentPickerOwner != nil) }
            .buttonStyle(ReadingQuietButtonStyle()).disabled(!navigationPickerEnabled || addableComponents.isEmpty)
            .help(store.editorDirty ? "先保存当前笔记草稿，再添加组件。" : addableComponents.isEmpty ? "本书可添加的组件均已保存；可从导航或插件与组件中管理。" : "选择要加入本书导航的组件")
            .popover(item: $componentPickerOwner, arrowEdge: .trailing) { owner in
                WorkspaceComponentPicker(components: addableComponents, width: navigationPickerWidth, maximumHeight: navigationPickerHeight,
                    enabled: navigationPickerEnabled, close: { closeComponentPicker(owner) }, select: { selectComponent($0, owner: owner) })
            }
    }
    private var transferPickerButton: some View {
        Button {
            guard navigationPickerEnabled else { return }
            componentPickerOwner = nil; pendingTransferOwner = nil
            transferPickerOwner = WorkspacePickerOwner(store: store)
        } label: { WorkspacePickerEntryLabel(title: "导入与导出", icon: "square.and.arrow.up", expanded: transferPickerOwner != nil) }
            .buttonStyle(ReadingQuietButtonStyle()).disabled(!navigationPickerEnabled)
            .help(store.editorDirty ? "先保存当前笔记草稿，再导入或导出。" : "导入书籍或转移单册书项目。跨书知识库可从设置导出完整备份。")
            .popover(item: $transferPickerOwner, arrowEdge: .trailing) { owner in
                WorkspaceTransferPicker(width: navigationPickerWidth, maximumHeight: navigationPickerHeight, enabled: navigationPickerEnabled,
                    hasBook: store.book != nil, close: { closeTransferPicker(owner) }, select: { selectTransfer($0, owner: owner) })
            }
    }
    private func dismissNavigationPickers() {
        componentPickerOwner = nil; transferPickerOwner = nil; pendingTransferOwner = nil
    }
    private func closeComponentPicker(_ owner: WorkspacePickerOwner) {
        if componentPickerOwner?.id == owner.id { componentPickerOwner = nil }
    }
    private func closeTransferPicker(_ owner: WorkspacePickerOwner) {
        if transferPickerOwner?.id == owner.id { transferPickerOwner = nil }
        if pendingTransferOwner?.id == owner.id { pendingTransferOwner = nil }
    }
    private func pickerOwnerIsCurrent(_ owner: WorkspacePickerOwner) -> Bool {
        owner.matches(store) && navigationExpanded && !hasWorkspaceOverlay && activeSheet == nil && !sheetClosing && navigationPickerEnabled
    }
    private func selectComponent(_ descriptor: WorkspaceComponentDescriptor, owner: WorkspacePickerOwner) {
        guard componentPickerOwner?.id == owner.id else { return }
        guard pickerOwnerIsCurrent(owner), let current = addableComponents.first(where: { $0.id == descriptor.id }) else {
            componentPickerOwner = nil; return
        }
        componentPickerOwner = nil; navigationExpanded = false
        store.activate(current)
    }
    private func selectTransfer(_ action: WorkspaceTransferAction, owner: WorkspacePickerOwner) {
        guard transferPickerOwner?.id == owner.id else { return }
        guard pickerOwnerIsCurrent(owner), action != .exportProject || store.book != nil else { transferPickerOwner = nil; return }
        transferPickerOwner = nil; pendingTransferOwner = owner
        // Let the popover close before entering a native file panel's modal
        // loop. Revalidate ownership and navigation after that event boundary.
        DispatchQueue.main.async {
            guard pendingTransferOwner?.id == owner.id else { return }
            pendingTransferOwner = nil
            guard pickerOwnerIsCurrent(owner) else { return }
            navigationExpanded = false
            switch action {
            case .importBook: store.chooseBook()
            case .importProject: store.importProject()
            case .exportProject: store.exportProject()
            }
        }
    }
    private var componentViews: [ViewDefinition] { WorkspaceComponentRegistry.shared.navigationViews(store.enabledViews) }
    private var navigationContentHeight: CGFloat {
        let rows = store.book == nil ? 7 : 11
        let components = store.book == nil ? 0 : CGFloat(componentViews.count) * 53 + 42
        let add = store.book != nil ? CGFloat(53) : 0
        return 56 + CGFloat(rows) * 53 + (store.book == nil ? 26 : 52) + components + add
    }
    private var addableComponents: [WorkspaceComponentDescriptor] {
        guard store.book != nil else { return [] }
        let registry = WorkspaceComponentRegistry.shared
        return registry.components.filter { component in
            !component.permanent && !component.requiresDefinition && store.savedComponent(for: component) == nil
        }
    }
    private func routeButton(_ title: String, icon: String, route: String) -> some View {
        Button { navigate(route) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(width: 22, height: 22)
                Text(title).font(.system(size: 15, weight: store.route == route ? .semibold : .regular))
                Spacer(minLength: 0)
            }.padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: ReadingLayout.navigationRowHeight, alignment: .leading)
                .modifier(WorkspaceNavigationRowHover(reduceMotion: reduceMotion))
                .background {
                    if store.route == route {
                        RoundedRectangle(cornerRadius: 12).fill(Palette.accent.opacity(0.12))
                            .matchedGeometryEffect(id: "workspace-selection", in: navigationSelection)
                    }
                }
                .contentShape(Rectangle())
                .overlay(alignment: .leading) { if store.route == route { Capsule().fill(Palette.accent).frame(width: 2, height: 15).padding(.leading, 3) } }
        }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(store.route == route ? Palette.accent : .primary)
            .animation(ReadingMotion.animation(reduce: reduceMotion), value: store.route)
    }
    private var viewingPDF: Bool { store.route == "reader" && store.readingSourceMode == "original" && readerShowsPDF && store.sourceFileURL?.pathExtension.lowercased() == "pdf" }
    private var viewingWorkflow: Bool { store.route == "workflow" || store.book?.views.first(where: { $0.id == store.route })?.kind == .workflow }
    private var viewingGraph: Bool {
        let kind = store.book?.views.first(where: { $0.id == store.route })?.kind ?? ComponentKind(rawValue: store.route)
        return kind == .mindmap || kind == .relations
    }
    private var viewingSpatial: Bool {
        let kind = store.book?.views.first(where: { $0.id == store.route })?.kind ?? ComponentKind(rawValue: store.route)
        return kind == .map || kind == .timeline
    }
    /// Exclusion rectangles stay in SwiftUI global coordinates. GraphSurface
    /// converts them once into its own canvas coordinates.
    private var workspaceInteractionBlocked: Bool {
        navigationExpanded || bookPopover || readerPopover != nil || compactInspector || activeSheet != nil || sheetClosing || managementRoute != nil
            || showsRouteConfirmation || showsModelRouteConfirmation || resolvingNavigation || store.deletionRequest != nil
            || store.errorMessage != nil || store.serviceProfileDraft.pendingChange != nil || store.positionNoteRequest != nil
    }
    private var canvasInteractionBlocked: Bool { workspaceInteractionBlocked || store.hasWorkspaceAuxiliary }
    private var canvasExclusionRects: [CGRect] { chromeBounds.keys.sorted().compactMap { chromeBounds[$0] } }
    private var canvasExclusionsWithoutReadingPanels: [CGRect] {
        let readingPanels: Set<String> = ["panel.reader.companion", "smart-progress"]
        return chromeBounds.keys.sorted().filter { !readingPanels.contains($0) }.compactMap { chromeBounds[$0] }
    }
    private var showsObjectInspector: Bool {
        guard let book = store.book, let id = store.selectedObjectID, !viewingGraph, !viewingSpatial else { return false }
        let kind = book.views.first { $0.id == store.route }?.kind ?? ComponentKind(rawValue: store.route)
        guard store.route == "reader" || kind == .cards || kind == .knowledge else { return false }
        let evidence = book.entities.first { $0.id == id }?.evidence
            ?? book.events.first { $0.id == id }?.evidence
            ?? book.activeDocuments.first { $0.id == id }?.evidence
        guard let evidence else { return false }
        if store.route == "reader" { return evidence.contains { $0.unitID == store.selectedUnitID } }
        return true
    }
    private func topIslands(width: CGFloat) -> some View {
        let limit: CGFloat = width < 900 ? 150 : 240
        let measured = store.route == "reader" ? 0 : (String(workspaceTitle.prefix(500)) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium)]).width.rounded(.up)
        return HStack(spacing: 10) {
            FrostWindowControls().fixedSize().workspaceChromeBounds("window-controls")
            HStack(spacing: 2) {
                DockIconButton(title: navigationExpanded ? "收起导航" : "展开导航", icon: "sidebar.left", isSelected: navigationExpanded) {
                    withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { navigationExpanded.toggle(); bookPopover = false; servicePopover = false; readerPopover = nil }
                }.padding(.leading, 4)
                if store.route == "reader", store.book != nil {
                    DockIconButton(title: "阅读导航：目录、缩略图与书签", icon: "book.pages", isSelected: readerPopover == .navigation || readerOutline || pdfController.thumbnailsVisible) {
                        if readerOutline || pdfController.thumbnailsVisible {
                            readerOutline = false; pdfController.command(.setThumbnails(false)); readerPopover = nil
                        } else { toggleReaderPopover(.navigation) }
                    }.popover(isPresented: readerPopoverBinding(.navigation), arrowEdge: .top) {
                        ReaderNavigationPanel(pdf: pdfController, showsPDF: $readerShowsPDF, viewingPDF: viewingPDF, maximumHeight: workspaceHeight - 128, openOutline: openReadingOutline, close: { readerPopover = nil }).environmentObject(store)
                    }
                }
                DockDivider()
                Button { bookPopover.toggle(); servicePopover = false; navigationExpanded = false; readerPopover = nil } label: {
                    HStack(spacing: 8) {
                        Image(systemName: store.route == "knowledgeLibrary" ? KnowledgeWorkspaceView.icon : "book.closed")
                            .font(.system(size: 19, weight: .semibold)).foregroundStyle(.primary).frame(width: 23)
                        if store.route != "reader" {
                            Text(workspaceTitle).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle).frame(width: min(limit, max(36, measured)), alignment: .leading)
                        }
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }.padding(.leading, 10).padding(.trailing, 15)
                }.buttonStyle(ReadingIslandEndButtonStyle(selected: bookPopover))
                    .help("图书与工作区 · " + workspaceTitle).accessibilityLabel("图书与工作区菜单").accessibilityValue(workspaceTitle)
                    .accessibilityIdentifier("workspace-book-menu")
                    .popover(isPresented: $bookPopover) {
                        if servicePopover {
                            ServiceSwitcherPanel(back: { servicePopover = false }, manage: { navigate("models") }, dismissForConfirmation: { servicePopover = false; bookPopover = false }).environmentObject(store)
                        } else { bookMenu }
                    }
            }.readingGlass(radius: 24, interactive: true).fixedSize().workspaceChromeBounds("book")
            if store.canReturnToEvidenceWorkbench {
                Button { store.returnToEvidenceWorkbench() } label: {
                    Label("返回工作台", systemImage: "chevron.left")
                        .font(.system(size: 13, weight: .medium)).padding(.horizontal, 12).frame(height: 44)
                }.buttonStyle(ReadingQuietButtonStyle()).readingGlass(radius: 22, interactive: true)
                    .fixedSize().accessibilityIdentifier("workbench-evidence-return").workspaceChromeBounds("workbench-return")
            } else if store.canReturnToKnowledge {
                HStack(spacing: 0) {
                    Button { store.returnToKnowledge() } label: {
                        Label("返回知识库", systemImage: "chevron.left")
                            .font(.system(size: 13, weight: .medium)).padding(.horizontal, 12).frame(height: 44)
                    }.accessibilityIdentifier("knowledge-evidence-return")
                    if let question = store.availableKnowledgeReaderQuestion {
                        Divider().frame(height: 16)
                        Button { store.startKnowledgeReaderQuestion() } label: {
                            Image(systemName: "text.bubble").frame(width: 40, height: 44)
                        }.help(question.focus.isScan ? "沿这处裁图继续聊" : "沿这句原文继续聊")
                            .accessibilityLabel("沿这句聊").accessibilityIdentifier("knowledge-reader-continue")
                            .disabled(!store.canStartQuery)
                    }
                }.buttonStyle(ReadingQuietButtonStyle()).readingGlass(radius: 22, interactive: true)
                    .fixedSize().workspaceChromeBounds("workbench-return")
            }
            FrostWindowDragRegion().frame(minWidth: 12, maxWidth: .infinity).frame(height: 44).workspaceChromeBounds("window-drag")
            if showsObjectInspector {
                DockIconButton(title: "所选对象详情", icon: "info.circle") { compactInspector.toggle() }.readingGlass(radius: 22)
                    .workspaceChromeBounds("object-inspector").popover(isPresented: $compactInspector) {
                        if let id = store.selectedObjectID { ObjectInspector(id: id, onClose: { compactInspector = false }).environmentObject(store).frame(width: 370).readingFittedHeight(minimum: 220, maximum: 520) }
                    }
            }
            if store.book != nil && store.route != "library" && store.route != "knowledgeLibrary" {
                if store.activeComponentView != nil || store.enabledViews.contains(where: { $0.id == store.route }) {
                    ReadingComponentScopeControl().workspaceChromeBounds("component-scope")
                }
                if store.route == "reader", !store.activeNotePlacements.isEmpty, positionNotes.fan == nil, store.positionNoteRequest == nil {
                    positionNotesButton(width: width)
                }
                ReaderCompanionLauncher(active: store.readingCompanionVisible && !concealsCompanionForEvidence(width: width), action: toggleReadingCompanion)
                    .workspaceChromeBounds("primary")
            } else if store.route != "knowledgeLibrary" {
                Button { store.chooseBook() } label: { Label("导入书籍", systemImage: "plus").frame(minHeight: 34) }.buttonStyle(.borderedProminent).controlSize(.large).clipShape(Capsule()).disabled(store.isBusy).fixedSize().workspaceChromeBounds("primary")
            }
        }.frame(maxWidth: .infinity).readingGlassGroup()
    }
    private func positionNotesButton(width: CGFloat) -> some View {
        let hasMargin = width >= ReaderWorkspaceView.NotePresentation.minimumMarginWidth
        let isOpen = hasMargin && !positionNotes.collapsed
        let title = isOpen ? "收起页边便签" : "展开页边便签"
        return Button {
            if !hasMargin {
                store.readingCompanionVisible = false
                let ids = store.activeNotePlacements.filter { $0.value.unitID == store.selectedUnitID }.keys.sorted()
                let frame = chromeBounds["reader-position-notes"]
                let origin = frame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: width - 105, y: 36)
                positionNotes.fan = .init(ids: ids, snippets: [:], origin: origin, owner: WorkspacePickerOwner(store: store))
            } else if viewingPDF, pdfController.fitMode == "width" {
                positionNotes.collapsed.toggle()
            } else {
                withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { positionNotes.collapsed.toggle() }
            }
        } label: {
            PositionNotesGlyph(expansion: isOpen ? 1 : 0)
                .stroke(.primary, style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))
                .frame(width: 22, height: 17)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isOpen)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .readingGlass(radius: 22, interactive: true)
        }.buttonStyle(.plain).fixedSize()
            .help(title).accessibilityLabel(title).accessibilityValue(isOpen ? "已展开" : "已收起")
            .accessibilityIdentifier("reader-position-notes-toggle").workspaceChromeBounds("reader-position-notes")
    }
    private var bookMenu: some View {
        VStack(spacing: 2) {
            if !store.books.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(store.books) { book in
                            let isReading = store.bookID == book.id && store.route == "reader" && managementRoute == nil
                            let continueReading = WorkspaceBookPickerNavigation.action(for: book, store: store)
                            DockMenuRow(title: book.title, icon: "book.closed", selected: isReading) {
                                bookPopover = false
                                continueReading()
                            }.disabled(!store.canOpenBookForReading(book.id) || store.editorDirty)
                                .help("打开《\(book.title)》的原文，继续阅读")
                                .accessibilityIdentifier("workspace-book-picker-" + book.id)
                                .accessibilityValue(isReading ? "阅读中" : "继续阅读")
                        }
                    }
                }.frame(height: min(188, CGFloat(store.books.count) * 46))
                Divider().padding(.horizontal, 10).padding(.vertical, 4)
            }
            DockMenuRow(title: "书库", icon: "books.vertical") { bookPopover = false; navigate("library") }
            DockMenuRow(title: "跨书知识库", icon: KnowledgeWorkspaceView.icon) { bookPopover = false; navigate("knowledgeLibrary") }
                .accessibilityIdentifier("workspace-open-knowledge")
            if store.route == "reader", let anchor = store.selectedSourceAnchor {
                DockMenuRow(title: "将所选原文加入知识库…", icon: "quote.bubble") {
                    bookPopover = false
                    store.selectKnowledgeSource(anchor)
                }.accessibilityIdentifier("workspace-knowledge-selected-source")
            }
            Divider().padding(.horizontal, 10).padding(.vertical, 4)
            DockMenuRow(title: "AI 服务", icon: "slider.horizontal.3", detail: store.serviceName.isEmpty ? "尚未配置" : store.serviceName) { servicePopover = true }
            if store.book != nil {
                DockMenuRow(title: store.isSmartReadingRunning ? "查看分析" : "智能阅读", icon: "sparkles") { bookPopover = false; navigate("workflow") }
                DockMenuRow(title: "本书方案", icon: "slider.horizontal.2.square") { bookPopover = false; presentManagement("book.scheme") }.disabled(store.isBusy || store.editorDirty)
                DockMenuRow(title: "插件与组件", icon: "puzzlepiece.extension") { bookPopover = false; navigate("plugins") }
                if let view = store.enabledViews.first(where: { $0.id == store.route }), WorkbenchPack.canExport(view) {
                    DockMenuRow(title: "导出为读法…", icon: "square.and.arrow.up") { bookPopover = false; store.prepareWorkbenchExport(view.id) }
                        .disabled(store.isBusy).accessibilityIdentifier("workspace-export-workbench")
                }
                DockMenuRow(title: "重置布局", icon: "arrow.counterclockwise") { bookPopover = false; store.resetWorkspaceLayout() }
            }
        }.padding(8).frame(width: 284)
    }
    private var workspaceTitle: String {
        switch store.route {
        case "library": return "书库"
        case "knowledgeLibrary": return "知识库"
        case "models": return "模型设置"
        case "plugins": return "插件与组件"
        case "trash": return "回收站"
        case "librarySearch": return "搜索本书与书库"
        default: return store.book?.title ?? "ReadingBook"
        }
    }
    private func toggleReadingCompanion() {
        if store.book != nil && store.route != "library" && store.route != "query" && !hasWorkspaceOverlay {
            let concealed = concealsCompanionForEvidence(width: detailWidth)
            if concealed { showsCompanionDuringEvidenceVisit = true }
            let opening = concealed || !store.readingCompanionVisible || floatingDock.attachments["panel.reader.companion"] != nil
            if opening { bringReadingCompanionForward() }
            else { closeCompanionMenuOverlays(); store.readingCompanionVisible = false }
        } else { navigate("reader", openingCompanion: true) }
    }
    private func bringReadingCompanionForward() {
        closeCompanionMenuOverlays()
        _ = floatingDock.restore("panel.reader.companion")
        if !store.readingCompanionVisible { store.readingCompanionVisible = true }
        floatingDock.activate("panel.reader.companion")
    }
    private func closeCompanionMenuOverlays() {
        navigationExpanded = false; servicePopover = false; bookPopover = false; readerPopover = nil
    }
    private func navigate(_ route: String, openingCompanion: Bool = false) {
        guard !store.isSavingDocument, !resolvingNavigation else { return }
        opensCompanionAfterNavigation = openingCompanion
        navigationExpanded = false; servicePopover = false; bookPopover = false; readerPopover = nil
        if store.serviceProfileDraft.isDirty(in: store) && managementRoute == "models" && route != "models" {
            pendingModelRoute = route; showsModelRouteConfirmation = true
        } else { requestNavigation(.route(route)) }
    }
    private func requestNavigation(_ intent: WorkspaceNavigationIntent) {
        guard !resolvingNavigation else { return }
        clearPendingSearchResult()
        switch WorkspaceAuxiliaryNavigation.admission(for: intent, store: store) {
        case .requiresNotesDecision(let owner):
            pendingRoute = intent; pendingNotesOwner = owner; showsRouteConfirmation = true
        case .allowed: completeNavigation(to: intent)
        case .ignored: break
        }
    }
    private func clearPendingSearchResult() {
        pendingSearchResultAction = nil; pendingSearchResultOwner = nil
        if let pendingRoute, case .searchResult = pendingRoute {
            self.pendingRoute = nil; pendingNotesOwner = nil; showsRouteConfirmation = false
        }
    }
    private func prepareSearchResult(owner: WorkspaceAuxiliaryPresentation, action: @escaping () -> Void) {
        guard !resolvingNavigation, store.auxiliaryPresentation?.id == owner.id, owner.matches(store) else { return }
        clearPendingSearchResult()
        let intent = WorkspaceNavigationIntent.searchResult(owner.id)
        switch WorkspaceAuxiliaryNavigation.admission(for: intent, store: store) {
        case .allowed: action()
        case .requiresNotesDecision(let notes):
            pendingSearchResultOwner = owner; pendingSearchResultAction = action
            pendingRoute = intent; pendingNotesOwner = notes; showsRouteConfirmation = true
        case .ignored: break
        }
    }
    private func finishConfirmedNavigation(to intent: WorkspaceNavigationIntent) {
        if let action = pendingSearchResultAction, let owner = pendingSearchResultOwner {
            pendingSearchResultAction = nil; pendingSearchResultOwner = nil
            guard case .searchResult(let id) = intent, id == owner.id,
                  store.auxiliaryPresentation?.id == owner.id, owner.matches(store),
                  WorkspaceAuxiliaryNavigation.admission(for: intent, store: store) == .allowed else { return }
            // Start the retained Search view's validated navigation only now.
            // It commits reader after exact match/admission succeeds, not here.
            action()
        } else { completeNavigation(to: intent) }
    }
    private func completeNavigation(to route: String) { completeNavigation(to: .route(route)) }
    private func completeNavigation(to intent: WorkspaceNavigationIntent) {
        if case .route(let route) = intent, ["models", "plugins", "book.scheme", "preferences"].contains(route) {
            presentManagement(route)
        } else {
            guard WorkspaceAuxiliaryNavigation.commit(intent, store: store) else { return }
            if case .route = intent { closeManagement() }
        }
        if case .route("reader") = intent, opensCompanionAfterNavigation { store.readingCompanionVisible = true }
        opensCompanionAfterNavigation = false
    }
    @ViewBuilder private func auxiliaryOverlay(_ owner: WorkspaceAuxiliaryPresentation, viewport: CGSize) -> some View {
        WorkspaceAuxiliaryShell(kind: owner.kind, viewport: viewport, dismiss: { requestNavigation(.dismissAuxiliary(owner.id)) }) {
            if owner.kind == .search {
                LibrarySearchView(embedded: true, initialQuery: store.libraryAISearchQuery ?? "", initialAIRead: store.libraryAISearchQuery != nil,
                    onClose: { requestNavigation(.dismissAuxiliary(owner.id)) },
                    onPrepareResultNavigation: { action in prepareSearchResult(owner: owner, action: action) },
                    onNavigateToResult: { requestNavigation(.searchResult(owner.id)) })
            } else if owner.kind == .trash {
                LibraryTrashView(embedded: true, onClose: { requestNavigation(.dismissAuxiliary(owner.id)) })
            } else if owner.kind == .readerMemory {
                ReaderMemoryPanel(session: store.readingMemory, onClose: { requestNavigation(.dismissAuxiliary(owner.id)) })
            } else if owner.kind == .readerMemoryOptions {
                ChatReaderMemoryOptions(memory: store.readingMemory, listHeightLimit: min(300, max(90, viewport.height - 220)),
                    onClose: { requestNavigation(.dismissAuxiliary(owner.id)) },
                    openOrigin: { source in
                        guard WorkspaceAuxiliaryNavigation.commit(.dismissAuxiliary(owner.id), store: store) else { return }
                        Task { @MainActor in
                            await Task.yield()
                            guard owner.matches(store), !store.hasWorkspaceAuxiliary else { return }
                            await store.openReaderMemorySource(source)
                        }
                    })
            } else {
                DocumentEditorView(embedded: true, active: store.auxiliaryPresentation == nil && managementRoute == nil, onClose: { requestNavigation(.dismissAuxiliary(owner.id)) })
            }
        }
    }
    private func presentManagement(_ route: String) {
        store.queryAllowsOrganizing = false
        navigationExpanded = false; servicePopover = false; bookPopover = false; readerPopover = nil
        store.showingSettings = route == "models"; store.showingPlugins = route == "plugins"
        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { managementRoute = route }
    }
    private func closeManagement() {
        store.showingSettings = false; store.showingPlugins = false
        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { managementRoute = nil }
    }
    private func repairLegacyManagementRoute() {
        guard ["models", "plugins", "book.scheme", "preferences"].contains(store.route) else { return }
        let route = store.route; store.route = store.book == nil ? "library" : "reader"; presentManagement(route)
    }
    @ViewBuilder private func managementOverlay(_ route: String) -> some View {
        ZStack {
            Color.black.opacity(0.025).contentShape(Rectangle()).onTapGesture { }
            if route == "models" { ProviderSettingsView(embedded: true, onClose: closeManagement).environmentObject(store) }
            else if route == "preferences" { AppSettingsView(embedded: true, onClose: closeManagement).environmentObject(store) }
            else if route == "plugins" { PluginLibraryView(embedded: true, onClose: closeManagement, draftStore: pluginDefinitionDrafts).environmentObject(store) }
            else { BookSchemeWorkspaceView(onClose: closeManagement).environmentObject(store) }
        }.accessibilityAddTraits(.isModal)
    }
    private func saveDocumentAndNavigate(to destination: WorkspaceNavigationIntent) {
        guard !resolvingNavigation, let owner = pendingNotesOwner, owner.id == store.notesPresentation?.id, owner.matches(store) else { return }
        pendingRoute = destination; resolvingNavigation = true; showsRouteConfirmation = false
        Task {
            await store.saveCurrentDocument()
            resolvingNavigation = false
            guard pendingRoute == destination, owner.id == store.notesPresentation?.id, owner.matches(store) else { return }
            if !store.editorDirty { pendingRoute = nil; pendingNotesOwner = nil; finishConfirmedNavigation(to: destination) }
            else { showsRouteConfirmation = true }
        }
    }
    private func resolveModelNavigation(to destination: String, save: Bool) {
        guard !resolvingNavigation else { return }
        pendingModelRoute = destination; resolvingNavigation = true; showsModelRouteConfirmation = false
        let succeeded: Bool
        if save { store.saveServiceProfileForUI(); succeeded = !store.serviceProfileDraft.isDirty(in: store) }
        else { succeeded = store.discardServiceDraftForNavigation() }
        if succeeded { pendingModelRoute = nil; completeNavigation(to: destination); resolvingNavigation = false }
        else {
            // Re-present on the next turn, after the native dialog has dismissed.
            // Keep its destination and every draft field available for retry.
            DispatchQueue.main.async {
                resolvingNavigation = false
                if pendingModelRoute == destination { showsModelRouteConfirmation = true }
            }
        }
    }
    private var readerFindAction: (() -> Void)? {
        guard viewingPDF, pdfController.isReady, !canvasInteractionBlocked else { return nil }
        return { pdfController.command(.showSearch) }
    }
    private func readerPopoverBinding(_ value: ReaderToolPopover) -> Binding<Bool> {
        Binding(get: { readerPopover == value }, set: { visible in
            if visible { readerPopover = value } else if readerPopover == value { readerPopover = nil }
        })
    }
    private func toggleReaderPopover(_ value: ReaderToolPopover) {
        navigationExpanded = false; bookPopover = false; servicePopover = false
        readerPopover = readerPopover == value ? nil : value
    }
    private func openReadingOutline(_ bookmarks: Bool) {
        readerBookmarks = bookmarks; readerOutline = true; readerPopover = nil
        pdfController.command(.setThumbnails(false))
    }
    private var readerControls: some View {
        HStack(spacing: 4) {
            if viewingPDF { PDFPageNavigation(onEditingChange: { editingPDFPage = $0 }).environmentObject(pdfController) }
            else {
                DockIconButton(title: "上一原文单元", icon: "chevron.left") { moveSource(-1) }.disabled(store.selectedUnit?.order == 0)
                Text(store.selectedUnit?.page.map { "第 \($0) 页" } ?? "原文").font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 110)
                DockIconButton(title: "下一原文单元", icon: "chevron.right") { moveSource(1) }.disabled(store.selectedUnit?.order == (store.book?.units.count ?? 0) - 1)
            }
            if viewingPDF {
                DockDivider()
                DockIconButton(title: "阅读标记", icon: "highlighter", isSelected: readerPopover == .annotations) { toggleReaderPopover(.annotations) }
                    .disabled(!pdfController.isReady || store.isBusy)
                    .popover(isPresented: readerPopoverBinding(.annotations), arrowEdge: .bottom) { annotationTools }
                Button { toggleReaderPopover(.zoom) } label: {
                    HStack(spacing: 5) {
                        Text("\(pdfController.zoomPercent)%").font(.system(size: 13, weight: .medium).monospacedDigit())
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                }.buttonStyle(ReadingToolbarButtonStyle(selected: readerPopover == .zoom)).help("缩放与适合页面").accessibilityLabel("缩放 \(pdfController.zoomPercent)%")
                    .popover(isPresented: readerPopoverBinding(.zoom), arrowEdge: .bottom) { ReaderZoomPanel(pdf: pdfController) }
            }
            DockDivider()
            DockIconButton(title: "阅读纸张与外观", icon: "paintpalette", isSelected: readerPopover == .appearance) { toggleReaderPopover(.appearance) }
                .popover(isPresented: readerPopoverBinding(.appearance), arrowEdge: .bottom) { ReaderPaperPanel() }
            DockIconButton(title: "更多阅读操作", icon: "ellipsis", isSelected: readerPopover == .more) { toggleReaderPopover(.more) }
                .popover(isPresented: readerPopoverBinding(.more), arrowEdge: .bottom) { readerMoreTools }
        }.font(.system(size: 14)).fixedSize()
    }
    private var annotationTools: some View {
        VStack(spacing: 2) {
            DockMenuRow(title: "荧光标记选中文字", icon: "highlighter") { readerPopover = nil; pdfController.command(.createHighlight) }.disabled(!pdfController.hasSelection)
            DockMenuRow(title: "标记记录", icon: "list.bullet.rectangle") { readerPopover = nil; pdfController.command(.showAnnotations) }
        }.padding(8).frame(width: 262).background(Palette.surface)
    }
    private var readerMoreTools: some View {
        VStack(spacing: 2) {
            if let unit = store.selectedUnit {
                let bookmarked = store.book?.bookmarks.contains(unit.id) == true
                DockMenuRow(title: bookmarked ? "移除书签" : "添加书签", icon: bookmarked ? "bookmark.slash" : "bookmark", selected: bookmarked) { readerPopover = nil; Task { await store.toggleBookmark(unit.id) } }.disabled(store.isBusy)
                DockMenuRow(title: "在原文贴便签…", icon: "note.text.badge.plus") {
                    readerPopover = nil
                    if store.sourceFileURL?.pathExtension.lowercased() == "pdf" { pdfController.command(.placeNote) }
                    else { store.beginPositionNote() }
                }.disabled(store.isSavingDocument || store.isRecognizingPDF).help("点击原书中的具体位置，写下自己的笔记；不会改动原书或遮住字。")
                DockMenuRow(title: "记一篇笔记", icon: "square.and.pencil") { readerPopover = nil; store.newNote(for: unit) }.disabled(store.isRecognizingPDF)
            }
            if store.sourceReadingSelection != nil || store.selectedSourceAnchor != nil {
                Divider().padding(.horizontal, 10)
                DockMenuRow(title: "问所选内容", icon: "bubble.left") { readerPopover = nil; store.askAboutReadingContext() }
                DockMenuRow(title: "把选段写成笔记", icon: "text.badge.plus") { readerPopover = nil; store.noteSelectedSource() }.disabled(store.isBusy)
                if let anchor = store.selectedSourceAnchor {
                    DockMenuRow(title: "将选段加入知识库…", icon: "quote.bubble") {
                        readerPopover = nil
                        store.selectKnowledgeSource(anchor)
                    }
                }
            }
            if store.sourceFileURL?.pathExtension.lowercased() == "pdf" {
                if viewingPDF, pdfController.isReady {
                    DockMenuRow(title: "框选扫描原文…", icon: "viewfinder") {
                        readerPopover = nil
                        store.beginPDFScanReview(page: pdfController.page)
                    }.accessibilityIdentifier("pdf-scan-review-menu")
                }
                DockMenuRow(title: "识别页面…", icon: "viewfinder") { readerPopover = nil; store.showingOCR = true }.disabled(store.isBusy)
            }
            Divider().padding(.horizontal, 10)
            DockMenuRow(title: "模型设置", icon: "slider.horizontal.3") { navigate("models") }
        }.padding(8).frame(width: 272).background(Palette.surface)
    }
    private func moveSource(_ offset: Int) {
        guard let units = store.book?.units, let id = store.selectedUnitID, let index = units.firstIndex(where: { $0.id == id }), units.indices.contains(index + offset) else { return }
        store.navigateToUnit(units[index + offset].id)
    }
    private var modalSignature: String {
        "\(store.showingSettings)|\(store.showingOCR)|\(store.showingTrash)|\(store.showingPlugins)|\(store.showingLibrarySearch)|\(store.pdfPasswordRequest?.id.uuidString ?? "")|\(store.pdfPasswordRequest?.message ?? "")|\(store.bookCoverCropRequest?.id.uuidString ?? "")"
            + "|\(store.workbenchPackRequest?.id.uuidString ?? "")|\(store.pdfScanReviewRequest?.id.uuidString ?? "")"
    }
    private var sheetBinding: Binding<WorkspaceSheet?> {
        Binding(get: { activeSheet }, set: { value in
            if value == nil {
                sheetClosing = true
                if let activeSheet { clearSheetRequest(activeSheet) }
            }
            activeSheet = value
        })
    }
    private func closeSheet(_ sheet: WorkspaceSheet) {
        guard activeSheet?.id == sheet.id else { return }
        sheetClosing = true
        clearSheetRequest(sheet)
        activeSheet = nil
    }
    private func clearSheetRequest(_ sheet: WorkspaceSheet) {
        switch sheet {
        case .settings: store.showingSettings = false
        case .ocr: store.showingOCR = false
        case .plugins: store.showingPlugins = false
        case .password(let request):
            if store.pdfPasswordRequest?.id == request.id { store.cancelPDFPasswordRequest(request.id) }
        case .cover(let request):
            if store.bookCoverCropRequest?.id == request.id { store.bookCoverCropRequest = nil }
        case .workbenchPack(let request):
            if store.workbenchPackRequest?.id == request.id { store.workbenchPackRequest = nil }
        case .scanReview(let request):
            if store.pdfScanReviewRequest?.id == request.id { store.pdfScanReviewRequest = nil }
        }
    }
    private func reconcileSheet() {
        guard !sheetClosing else { return }
        if let request = store.bookCoverCropRequest, !request.owner.matches(store) { store.bookCoverCropRequest = nil }
        if let request = store.pdfScanReviewRequest, !request.owner.matches(store) { store.pdfScanReviewRequest = nil }
        if ["models", "plugins"].contains(managementRoute ?? "") && !store.showingSettings && !store.showingPlugins { managementRoute = nil }
        if let activeSheet {
            let supersededByPassword: Bool
            if case .password = activeSheet { supersededByPassword = false }
            else { supersededByPassword = store.pdfPasswordRequest != nil }
            if !activeSheet.isRequested(in: store) || supersededByPassword {
                sheetClosing = true; self.activeSheet = nil
            } else if case .password = activeSheet, let request = store.pdfPasswordRequest {
                self.activeSheet = .password(request)
            }
            return
        }
        let next: WorkspaceSheet?
        if let request = store.pdfPasswordRequest { next = .password(request) }
        else if let request = store.bookCoverCropRequest { next = .cover(request) }
        else if let request = store.workbenchPackRequest, request.owner.matches(store) { next = .workbenchPack(request) }
        else if let request = store.pdfScanReviewRequest { next = .scanReview(request) }
        else if store.showingSettings { guard store.finishWorkspaceNotesEditing() else { store.showingSettings = false; return }; managementRoute = "models"; return }
        else if store.showingOCR { next = .ocr }
        else if store.showingTrash {
            guard !store.isSavingDocument, !resolvingNavigation else { return }
            store.showingTrash = false; navigate("trash"); return
        }
        else if store.showingPlugins { guard store.finishWorkspaceNotesEditing() else { store.showingPlugins = false; return }; managementRoute = "plugins"; return }
        else if store.showingLibrarySearch {
            guard !store.isSavingDocument, !resolvingNavigation else { return }
            store.showingLibrarySearch = false; navigate("librarySearch"); return
        }
        else { next = nil }
        lastSheet = next; activeSheet = next
    }
    private func finishSheetDismissal() {
        if let lastSheet { clearSheetRequest(lastSheet) }
        lastSheet = nil; activeSheet = nil; sheetClosing = false
        // onDismiss runs after the old sheet has actually left its window.
        // Requests accumulated during dismissal are presented on the next turn.
        DispatchQueue.main.async { reconcileSheet() }
    }
    @ViewBuilder private var content: some View {
        if store.route == "library" { FrostLibraryView() }
        else if store.route == "knowledgeLibrary" { KnowledgeWorkspaceView().id(store.libraryRootURL) }
        else if store.book == nil { WelcomeView().padding(.top, 88) }
        else if store.route == "reader" { ReaderWorkspaceView(showPDF: $readerShowsPDF, showOutline: $readerOutline, bookmarksOnly: $readerBookmarks, positionNotes: $positionNotes).id(store.bookID) }
        else if let component = WorkspaceComponentRegistry.shared.render(id: store.route) { component }
        else {
            let kind = store.book?.views.first { $0.id == store.route }?.kind ?? ComponentKind(rawValue: store.route) ?? .workflow
            if let component = WorkspaceComponentRegistry.shared.render(store.book?.views.first { $0.id == store.route }, kind: kind) { component }
            else { EmptyState(title: "组件暂不可用", detail: "原书、已保存对象和笔记仍保留，请从侧栏选择可用组件。", icon: "puzzlepiece.extension") }
        }
    }
    private var footer: some View {
        HStack(spacing: 8) {
            if store.isBusy { ProgressView().controlSize(.mini) } else { Circle().fill(Palette.accent.opacity(0.55)).frame(width: 5, height: 5) }
            Text(store.activity).lineLimit(1).font(.caption2).foregroundStyle(.secondary)
            Spacer()
            if store.requestsUsed > 0 { Text("本轮 \(store.requestsUsed) 次请求").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary) }
            Text("本地书库").font(.caption2).foregroundStyle(.tertiary)
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }
}

/// Pointer feedback belongs to its row, not the full reading workspace.
private struct WorkspaceNavigationRowHover: ViewModifier {
    let reduceMotion: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background(hovered ? Palette.accent.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: 12))
            .onHover { if hovered != $0 { hovered = $0 } }
            .animation(ReadingMotion.animation(reduce: reduceMotion), value: hovered)
    }
}

/// Layout-only measurements. They are collected after compact chrome has been
/// sized, so invisible maximum-width frames never block the canvas underneath.
struct WorkspaceChromeBoundsPreference: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
private struct WorkspaceProgressSizePreference: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 0 && next.height > 0 { value = next }
    }
}
extension View {
    func workspaceChromeBounds(_ id: String) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: WorkspaceChromeBoundsPreference.self, value: [id: geometry.frame(in: .global)])
            }.allowsHitTesting(false)
        }
    }
}

private enum WorkspaceSheet: Identifiable {
    case settings, ocr, plugins, password(PDFPasswordRequest), cover(BookCoverCropRequest), workbenchPack(WorkbenchPackRequest)
    case scanReview(WorkspacePDFScanReview)
    var id: String {
        switch self {
        case .settings: return "settings"
        case .ocr: return "ocr"
        case .plugins: return "plugins"
        case .password(let request): return "password-\(request.id)"
        case .cover(let request): return "cover-\(request.id)"
        case .workbenchPack(let request): return "workbench-pack-\(request.id)"
        case .scanReview(let request): return "scan-review-\(request.id)"
        }
    }
    @MainActor func isRequested(in store: AppStore) -> Bool {
        switch self {
        case .settings: return store.showingSettings
        case .ocr: return store.showingOCR
        case .plugins: return store.showingPlugins
        case .password(let request): return store.pdfPasswordRequest?.id == request.id
        case .cover(let request): return store.bookCoverCropRequest?.id == request.id && request.owner.matches(store)
        case .workbenchPack(let request): return store.workbenchPackRequest?.id == request.id && request.owner.matches(store)
        case .scanReview(let request): return store.pdfScanReviewRequest?.id == request.id && request.owner.matches(store)
        }
    }
}

struct WelcomeView: View {
    @EnvironmentObject var store: AppStore
    @State private var showsGuide = false
    var body: some View {
        ScrollView {
        VStack(spacing: 20) {
            BrandGlyph(name: "mark").frame(width: 52, height: 52).foregroundStyle(Palette.accent)
            VStack(spacing: 12) {
                Text("读一本书，\n留下自己的理解。").font(.system(size: 28, weight: .regular, design: .serif)).multilineTextAlignment(.center).lineSpacing(6)
                Text("原文、人物与概念、时间与空间，以及你写下的理解。\n让自己的 AI 把它们连接起来。").font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(6)
            }
            Button { store.chooseBook() } label: { Label("导入一本书", systemImage: "plus").padding(.horizontal, 18).padding(.vertical, 5) }.buttonStyle(.borderedProminent).controlSize(.large)
            Button { store.openExistingLibrary() } label: { Label("打开已有书库", systemImage: "folder").frame(minHeight: 40) }
                .buttonStyle(ReadingQuietButtonStyle()).help("选择已有的 ReadingBook 书库，继续阅读和笔记")
            Text("PDF · EPUB · Markdown · TXT   /   也可以拖入窗口").font(.caption).foregroundStyle(.tertiary)
            HStack(spacing: 18) {
                Button("连接自己的 AI") { store.showingSettings = true }.help("可稍后配置；没有模型也能阅读和记笔记")
                Button("使用指南") { showsGuide = true }.help("查看导入、阅读、笔记和 AI 的简单说明")
                    .popover(isPresented: $showsGuide) {
                        VStack(alignment: .leading, spacing: 18) {
                            Text("从阅读开始").font(.headline)
                            feature("导入或打开书库", "book", "支持 PDF、EPUB、Markdown 和 TXT。")
                            feature("留下自己的理解", "square.and.pencil", "选中文字可以划线、写便签，也可以保存普通笔记。")
                            feature("需要时再连接 AI", "sparkles", "打开右上角的伴读与对话，围绕当前原文提问，或让 AI 组织组件。")
                            Button("开始阅读") { showsGuide = false }.buttonStyle(ReadingToolbarButtonStyle())
                        }.padding(24).frame(width: 330).foregroundStyle(Palette.ink)
                    }
            }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent).padding(.top, 8)
        }.frame(maxWidth: .infinity).padding(30)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func feature(_ title: String, _ icon: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).frame(width: 22).foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 5) { Text(title).font(.subheadline.weight(.medium)); Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct EmptyState: View {
    var title: String
    var detail: String
    var icon: String = "sparkles"
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 28, weight: .light)).foregroundStyle(Palette.accent.opacity(0.7))
            Text(title).font(.title3.weight(.medium)); Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440).lineSpacing(5)
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(.borderedProminent).padding(.top, 8) }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct EvidenceList: View {
    var evidence: [Evidence]
    var showsHeading = true
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHeading && !evidence.isEmpty { Text("原文依据").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            ForEach(Array(evidence.enumerated()), id: \.offset) { _, reference in
                EvidenceReferenceRow(reference: reference).id(reference.unitID + "\n" + reference.quote)
            }
        }
    }
}

/// Inspect a quote in place; leaving for the source is a separate action.
private struct EvidenceReferenceRow: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject private var typography: ReadingTypographySettings
    let reference: Evidence
    @State private var expanded = false
    private var unit: SourceUnit? { store.book?.units.first { $0.id == reference.unitID } }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text(unit?.locator ?? reference.unitID).font(.caption.weight(.medium))
                        Spacer(minLength: 0)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                    }.foregroundStyle(Palette.accent)
                    if !expanded { Text(reference.quote).font(typography.font(for: .source)).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading) }
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.vertical, 10).contentShape(Rectangle())
            }.buttonStyle(ReadingQuietButtonStyle()).accessibilityLabel(expanded ? "收起原文依据" : "展开原文依据")
            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    if let unit, !unit.chapter.isEmpty { Text(unit.chapter).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    Text(reference.quote).font(typography.font(for: .source)).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Button { store.follow(reference) } label: { Label("回到原文", systemImage: "arrow.uturn.backward") }
                        .buttonStyle(ReadingToolbarButtonStyle()).disabled(unit == nil)
                    if unit == nil { Text("来源片段已不存在，引句仍保留。").font(.caption).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 12)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EvidenceDisclosure: View {
    var evidence: [Evidence]
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 10) {
                    Label("原文依据 · \(evidence.count) 处", systemImage: "text.quote")
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }.font(.system(size: 14)).foregroundStyle(Palette.accent).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(ReadingQuietButtonStyle())
            if expanded { EvidenceList(evidence: evidence, showsHeading: false).padding(.top, 8) }
        }
    }
}
