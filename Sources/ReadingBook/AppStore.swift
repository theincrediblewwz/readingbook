import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Security
import CryptoKit
import ReadingCore

@MainActor final class AppStore: ObservableObject {
    @Published var books: [BookProject] = []
    @Published var bookID: String? {
        didSet {
            if oldValue != bookID {
                currentBookRevision &+= 1
                queryKnowledgeMaterial = nil; knowledgePickerSelection = nil; queryKnowledgeSourceSelection = nil
                knowledgeEvidenceVisit = nil
                cancelPositionNoteForSourceChange()
                clearWorkspaceAuxiliaryForNewSource()
                // Pending navigation belongs to the book that requested it.
                if requestedWorkspaceRoute != nil { requestedWorkspaceRoute = nil }
                queryTask?.cancel(); companionTask?.cancel(); answerEventNavigationTask?.cancel()
                pendingPlanRegeneration = nil
                readingPreparationState.reset()
                readingComponentView = nil; lastReadingComponentSource = nil; rememberedReadingComponentSources = [:]; workbenchEvidenceReturn = nil
                renderedCompositionState = nil; renderedMapWorkbench = nil
                readerChapterAnchor = nil
                queryChapterRangeDraft = nil
                teacherBackground.cancelAll(); sentenceTranslation.cancelAll()
                queryDocumentIDs = nil; queryAttachedDocumentIDs = []; queryAuthorizedNodeIDs = []; queryReferencedAnswerIDs = []; queryComposerDraft.replace()
                companionReferencedAnswerIDs = []; positionNoteBinding = nil
                positionNoteOpenID = nil
                readerEditUndo.clear()
                questionSuggestions.reset()
                queryMemoryTask?.cancel(); queryMemoryStatus = ""; queryMemoryRequested = false
                queryDisclosure = ""; lastQuestionContext = ""; queryRetryQuestion = nil; queryAwaitingReview = false
                readerMemorySceneID = nil; readerMemorySkipNextQuestion = false; queryRetryReaderMemory = nil
                queryRetryAnswerFocus = nil
                queryAllowsOrganizing = false; renderedWorkspaceVisibility = nil; renderedSelectedNodeIDs = []
                smartReadingPlanReady = false
                queryInteractionMode = UserDefaults.standard.string(forKey: "chat-mode-" + (bookID ?? "")).flatMap(ReadingConversationMode.init(rawValue:)) ?? .reading
                queryAnswerStyle = UserDefaults.standard.string(forKey: "chat-style-" + (bookID ?? "")).flatMap(ReadingAnswerStyle.init(rawValue:)) ?? .mentor
                querySourceRange = nil
                if queryScope == .selection || queryScope == .range { queryScope = .page }
                queryUsesWorkbenchSource = true
            }
        }
    }
    @Published var baseWorkspaceRoute = "reader"
    @Published var auxiliaryPresentation: WorkspaceAuxiliaryPresentation?
    @Published var notesPresentation: WorkspaceAuxiliaryPresentation?
    let workspaceAuxiliaryFocus = WorkspaceAuxiliaryFocus()
    let workspaceCoveredNotesFocus = WorkspaceAuxiliaryFocus()
    var route: String {
        get { baseWorkspaceRoute }
        set {
            guard finishWorkspaceNotesEditing() else { return }
            if let kind = WorkspaceAuxiliaryKind(rawValue: newValue) {
                presentWorkspaceAuxiliary(kind)
            } else if ["models", "plugins", "book.scheme", "preferences"].contains(newValue) {
                requestedWorkspaceRoute = newValue
            } else if editorDirty && isNotesPresented && !restoringWorkspaceMemory {
                requestedWorkspaceRoute = newValue
            } else { commitWorkspaceRoute(newValue) }
        }
    }
    @Published var requestedWorkspaceRoute: String?
    @Published var requestedWorkspaceInternalURL: URL?
    var requestedWorkspaceInternalURLOwner: WorkspaceAuxiliaryPresentation?
    var answerEventNavigationTask: Task<Void, Never>?
    @Published var workbenchEvidenceReturn: WorkbenchEvidenceReturn?
    @Published var selectedKnowledgeEntryID: String? {
        didSet {
            if oldValue != selectedKnowledgeEntryID { knowledgeAnswerLocation = nil }
        }
    }
    @Published var knowledgeAnswerLocation: KnowledgeArticleAnswerLocation?
    @Published var queryKnowledgeMaterial: KnowledgeChatMaterial? {
        didSet { if oldValue != queryKnowledgeMaterial { scheduleWorkspaceMemorySave() } }
    }
    // Preserve a deliberate book selection while the knowledge browser is onscreen.
    var knowledgePickerSelection: ReadingContext?
    var queryKnowledgeSourceSelection: ReadingContext?
    @Published var knowledgeSearchQuery = "" {
        didSet {
            if oldValue.trimmingCharacters(in: .whitespacesAndNewlines) != knowledgeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines) {
                resetKnowledgeSearchPosition()
            }
        }
    }
    @Published var knowledgeSourceFilter = KnowledgeSourceFilter() {
        didSet { if oldValue != knowledgeSourceFilter { resetKnowledgeSearchPosition() } }
    }
    @Published var knowledgeExpandedSearchEntries: Set<String> = []
    var knowledgeListScroll = ReadingScrollMemory()
    @Published var knowledgeRevision = 0
    @Published var knowledgeSourceSelection: KnowledgeSourceSelection?
    @Published var knowledgeEvidenceVisit: KnowledgeEvidenceVisit? {
        didSet { endKnowledgeReaderQuestion() }
    }
    @Published var knowledgeReaderQuestion: KnowledgeReaderQuestion?
    let knowledgeReaderDraft = QueryComposerDraft()
    @Published var knowledgeSourceNotice: KnowledgeSourceNotice?
    var knowledgeSourceRequestID: UUID?
    @Published var knowledgeFollowUp: KnowledgeFollowUpState?
    var knowledgeFollowUpDraftPending = false
    var knowledgeFollowUpDraftTask: Task<Void, Never>?
    @Published var workspaceMemory = BookWorkspaceMemory()
    @Published var workspaceMemoryRevision = 0
    var restoringWorkspaceMemory = false
    var workspaceMemorySaveTask: Task<Void, Never>?
    var pdfWorkspaceMemoryLatestCaptureSequence: UInt64 = 0
    @Published var selectedObjectID: String?
    @Published var selectedUnitID: String? {
        didSet {
            if let bookID, let selectedUnitID { UserDefaults.standard.set(selectedUnitID, forKey: "position-\(bookID)") }
            if oldValue != selectedUnitID { readerChapterAnchor = nil; sourceReadingSelection = nil; focusedReadingAnchorID = nil; selectedObjectID = nil; readingContextDocumentID = nil; refreshReadingExperienceIndex() }
        }
    }
    @Published var sourceReadingSelection: SourceReadingSelection?
    @Published var focusedReadingAnchorID: String? {
        didSet { if oldValue != focusedReadingAnchorID && focusedPDFQuoteReview != nil { focusedPDFQuoteReview = nil } }
    }
    @Published var focusedPDFQuoteReview: PDFQuoteReviewTarget?
    @Published var focusedPDFScanRegion: PDFScanRegion?
    @Published var pdfScanReviewRequest: WorkspacePDFScanReview?
    let pdfReviewActivity = PDFReviewActivity()
    @Published var readerChapterAnchor: SourceAnchor?
    let queryComposerDraft = QueryComposerDraft()
    let questionSuggestions = ReadingQuestionSuggestionState()
    let teacherBackground = TeacherBackgroundState()
    let sentenceTranslation = SentenceTranslationState()
    let readingPreparationState = ReadingPreparationState()
    let readingMemory = ReaderMemorySession()
    @Published var readingCompanionTab = "companion"
    @Published var readingCompanionVisible = false
    @Published var readingCompanionRevealRequest: UUID?
    @Published var readingCompanionSection = "context"
    @Published var readingSourceMode = "original" { didSet { updateWorkspaceMemory { $0.readingSourceMode = readingSourceMode } } }
    private(set) var readingExperienceIndexRevision: UInt64 = 0
    @Published var readingExperienceIndex = ReadingExperienceState() {
        didSet { readingExperienceIndexRevision &+= 1 }
    }
    @Published var readingScopeCurrent = false
    @Published var lastQuestionContext = ""
    @Published var queryScope: ReadingQueryScope = .page {
        didSet {
            queryUsesWorkbenchSource = false
            if queryScope != .selection { queryKnowledgeSourceSelection = nil; knowledgePickerSelection = nil }
        }
    }
    @Published var queryUsesWorkbenchSource = true
    @Published var querySourceRange: ReadingQueryRange?
    var queryChapterRangeDraft: QueryChapterRangeDraft?
    @Published var queryChapterPreview: QueryChapterPreview?
    /// nil means all active notes; an empty set is an explicit empty selection.
    @Published var queryDocumentIDs: Set<String>?
    /// Added only by the reader's explicit attachment controls; never inferred from visibility.
    @Published var queryAttachedDocumentIDs: Set<String> = []
    @Published var queryAuthorizedNodeIDs: Set<String> = []
    @Published var queryReferencedAnswerIDs: Set<String> = []
    @Published var companionReferencedAnswerIDs: Set<String> = []
    @Published var positionNoteRequest: PositionNoteRequest?
    var positionNoteOpenID: UUID?
    var positionNoteDraftBuffer: PositionNoteDraftBuffer?
    let readerEditUndo = ReaderEditUndoState()
    @Published var positionNoteBinding: PositionNoteBindingRequest?
    @Published var isOrganizingCollections = false
    @Published var queryMemoryEnabled = UserDefaults.standard.object(forKey: "query-memory-enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(queryMemoryEnabled, forKey: "query-memory-enabled") }
    }
    @Published var queryDisclosure = ""
    @Published var queryMemoryRevision = 0
    @Published var isManagingQueryMemory = false
    @Published var isSummaryRequestRunning = false
    let summaryProgressState = AIProgressObservableState()
    @Published var queryMemoryRequested = false
    @Published var queryMemoryStatus = ""
    var queryMemoryStatusKey: QueryMemoryPreparationKey?
    var queryMemoryTask: Task<Void, Never>?
    @Published var pendingAIHistoryWrites = 0
    @Published var queryRetryQuestion: String?
    var queryRetryAnswerFocus: ReadingAnswerFocus?
    @Published var readerMemorySceneID: UUID?
    @Published var readerMemorySkipNextQuestion = false
    var queryRetryReaderMemory: ReaderMemorySelection?
    @Published var queryAwaitingReview = false
    var queryReviewContinuation: QueryReviewContinuation?
    var requestHistoryWindow: AIRequestHistoryWindow?
    var queryActiveGrantID: String?
    @Published var queryOpensWorkbenchImmediately = false
    @Published var queryAllowsOrganizing = false {
        didSet { if !queryAllowsOrganizing, queryOpensWorkbenchImmediately { queryOpensWorkbenchImmediately = false } }
    }
    @Published var queryInteractionMode: ReadingConversationMode = .reading {
        didSet { if let bookID { UserDefaults.standard.set(queryInteractionMode.rawValue, forKey: "chat-mode-" + bookID) } }
    }
    @Published var queryAnswerStyle: ReadingAnswerStyle = .mentor {
        didSet { if let bookID { UserDefaults.standard.set(queryAnswerStyle.rawValue, forKey: "chat-style-" + bookID) } }
    }
    @Published var isQueryBusy = false
    let queryProgressState = AIProgressObservableState()
    var queryTask: Task<Void, Never>?
    var queryRunID: UUID?
    @Published var isCompanionGenerating = false
    @Published var activeCompanionUnitID: String?
    let companionProgressState = AIProgressObservableState()
    var companionTask: Task<Void, Never>?
    var readingTask: Task<Void, Never>?
    var readingRunID: UUID?
    var bookSchemeWriteID: UUID?
    let sharedAIRequests: AIRequestCoordinator
    var canStartQuery: Bool { !isExclusiveBusy && !isQueryBusy && !isSavingDocument && !isRecognizingPDF && !storageState.working }
    var canStartReading: Bool { !isExclusiveBusy && !isSmartReadingRunning && !isSavingDocument && !storageState.working }
    var canStartCompanion: Bool { !isExclusiveBusy && !isCompanionGenerating && !isSavingDocument && !isRecognizingPDF && !storageState.working }
    // Each AI lane freezes its connection before its first suspension. Editing
    // the next request's configuration need not lock a running model response.
    var canEditAISettings: Bool { !isExclusiveBusy && !isRecognizingPDF && !storageState.working }
    @Published var isTestingConnection = false
    var connectionTestTask: Task<Void, Never>?
    let connectionProbe: @Sendable (ProviderSettings, String) async throws -> String
    var canTestAIConnection: Bool { canEditAISettings && !isTestingConnection }
    @Published var pendingAIChanges: [PendingAIChange] = []
    @Published var renderedWorkspaceVisibility: ReadingVisibleObjectsSnapshot?
    // Presentation acknowledgement is read by actions, not UI state. Updating
    // it must not itself trigger another workspace render or persist to disk.
    var renderedComponentPresentation: ReadingComponentPresentation?
    @Published var readingComponentView: ReadingComponentViewState?
    @Published var lastReadingComponentSource: ReadingComponentSourceChoice?
    @Published var rememberedReadingComponentSources: [String: ReadingComponentSourceChoice] = [:]
    var renderedCompositionState: RenderedCompositionState?
    var renderedMapWorkbench: RenderedMapWorkbench?
    @Published var renderedSelectedNodeIDs: [String] = []
    @Published var workspaceAICommand: WorkspaceAICommand?
    var workspaceAIResponses: [UUID: Data] = [:]
    // Optional native-test observer. No persistence or work when unattached.
    var mapObservationProbe: ((String, String, String) -> Void)?
    @Published var readingExperienceError: String?
    @Published var showingLibrarySearch = false
    @Published var libraryAISearchQuery: String?
    @Published var readingContextDocumentID: String?
    @Published var queryHistoryMessageID: String?
    var readingContextCacheKey: ReadingContext?
    var readingContextCache = ReadingContextItems()
    @Published var projectRevision = 0
    /// A different book's publication must not invalidate the displayed book's
    /// graph or composition. Include selection/root changes and every accepted
    /// current-book publication, even one carrying an equal or absent stamp.
    private(set) var currentBookRevision = 0
    @Published var pdfNavigationToken = 0
    @Published var activeReadingUnitID: String?
    @Published var isSmartReadingRunning = false
    @Published var smartReadingPlanReady = false
    @Published var pendingPlanRegeneration: SmartReadingPlanRegeneration?
    var smartReadingProgressCacheKey: String?
    var smartReadingProgressTask: Task<Void, Never>?
    var smartReadingProgressCache: SmartReadingProgress?
    var smartReadingUnitProgressCache = SmartReadingProgressCache()
    var readingContinuationProgressCacheKey: String?
    var readingContinuationProgressTask: Task<Void, Never>?
    var readingContinuationProgressCache: ReadingContinuationDisplayProgress?
    @Published var search = ""
    @Published var selectedDocumentID: String? { didSet { rememberWorkspaceNavigation() } }
    @Published var editorTitle = "" { didSet { if editorDirty { persistDraft() } } }
    @Published var editorMarkdown = "" { didSet { if editorDirty { persistDraft() } } }
    @Published var editorDirty = false { didSet { if editorDirty { persistDraft() } else { draftSaveTask?.cancel() } } }
    var documentBaseHash: String?
    private var draftSaveTask: Task<Void, Never>?
    @Published var libraryLoadIssues: [LibraryLoadIssue] = []
    @Published var documentError: String?
    @Published var draftEvidence: [Evidence] = []
    @Published var sourceFileURL: URL?
    // Display identity is independent of page-navigation tokens. A changed
    // source must rebuild the native document even if SwiftUI coalesces URL
    // clearing and reassignment into one update.
    @Published var pdfDisplayReloadID = UUID()
    @Published var pdfInteractionResetID = UUID()
    var pdfSourceAdmissionLeases: [String: PDFDisplaySourceLease] = [:]
    @Published var pdfPasswordRequest: PDFPasswordRequest?
    @Published var pdfSessionPasswords: [String: String] = [:]
    @Published var pdfUnlockedBookIDs: Set<String> = []
    @Published private var isExclusiveBusy = false
    /// Existing manual editing/import/delete surfaces keep their exclusivity.
    /// AI entry points use their own admission gates; this aggregate continues
    /// protecting whole-project manual writes, import, deletion and transfer.
    var isBusy: Bool {
        get { isExclusiveBusy || isSmartReadingRunning || isQueryBusy || isCompanionGenerating }
        set { isExclusiveBusy = newValue }
    }
    /// A suspended query is not writing while the reader reviews its proposal.
    /// Other AI lanes and manual transactions retain the existing exclusion.
    var canProcessAIReview: Bool {
        guard !isExclusiveBusy, !isSmartReadingRunning, !isCompanionGenerating else { return false }
        if !isQueryBusy { return true }
        guard queryAwaitingReview, let waiting = queryReviewContinuation, let run = queryRunID else { return false }
        return waiting.runID == run
    }
    @Published var isSavingDocument = false
    @Published var isExportingProject = false
    @Published var isImportingBookCommit = false
    @Published var isCommittingLocalWrite = false
    @Published var activity = "把一本书带进来，让理解慢慢长出来。"
    @Published var errorMessage: String? { didSet { errorMessageRevision &+= 1 } }
    private var errorMessageRevision: UInt64 = 0
    @Published var showingSettings = false
    @Published var showingPlugins = false
    @Published var workbenchPackRequest: WorkbenchPackRequest?
    @Published var showingOCR = false
    @Published var showingTrash = false
    @Published var isRecognizingPDF = false
    @Published var savedServices: [SavedAIService] = []
    @Published var selectedServiceID: String?
    @Published var serviceName = "我的 AI"
    @Published var ocrServiceID: String?
    @Published var connectionStatus = ""
    @Published var archivedBooks: [BookProject] = []
    @Published var removedBooks: [BookProject] = []
    let aiProgressState = AIProgressObservableState()
    var aiProgress: AIProgressPresentationState {
        get { aiProgressState.value }
        set {
            let old = aiProgressState.value
            if old.runID != newValue.runID || old.bookID != newValue.bookID || old.status != newValue.status || old.phase != newValue.phase || old.toolName != newValue.toolName { objectWillChange.send() }
            aiProgressState.value = newValue
        }
    }
    var companionProgress: AIProgressPresentationState {
        get { companionProgressState.value }
        set {
            let old = companionProgressState.value
            if old.runID != newValue.runID || old.bookID != newValue.bookID || old.status != newValue.status || old.phase != newValue.phase || old.toolName != newValue.toolName { objectWillChange.send() }
            companionProgressState.value = newValue
        }
    }
    @Published var catalogOperations = 0
    @Published var libraryRootURL: URL {
        willSet {
            if newValue != libraryRootURL {
                workbenchEvidenceReturn = nil
                knowledgeEvidenceVisit = nil; selectedKnowledgeEntryID = nil; knowledgeSourceSelection = nil
                queryKnowledgeMaterial = nil; knowledgePickerSelection = nil; queryKnowledgeSourceSelection = nil
                knowledgeSourceNotice = nil; knowledgeSourceRequestID = nil
                knowledgeSearchQuery = ""; knowledgeSourceFilter = .init(); resetKnowledgeSearchPosition()
                flushKnowledgeFollowUpDraft()
                knowledgeFollowUp = nil; knowledgeFollowUpDraftPending = false
                pdfReviewActivity.reset()
                readingMemory.reset()
                readerMemorySceneID = nil; readerMemorySkipNextQuestion = false; queryRetryReaderMemory = nil
            }
        }
        didSet { if oldValue != libraryRootURL { readingComponentView = nil; lastReadingComponentSource = nil; rememberedReadingComponentSources = [:]; renderedCompositionState = nil; querySourceRange = nil; if queryScope == .range { queryScope = .page }; currentBookRevision &+= 1; cancelPositionNoteForSourceChange(); readerEditUndo.clear(); positionNoteOpenID = nil; auxiliaryPresentation = nil; notesPresentation = nil; requestedWorkspaceInternalURL = nil; requestedWorkspaceInternalURLOwner = nil; requestedWorkspaceRoute = nil; teacherBackground.cancelAll(); sentenceTranslation.cancelAll(); questionSuggestions.reset(); queryReferencedAnswerIDs = []; companionReferencedAnswerIDs = []; positionNoteBinding = nil; queryMemoryTask?.cancel(); queryMemoryStatus = ""; queryMemoryRequested = false; queryTask?.cancel(); companionTask?.cancel(); pendingPlanRegeneration = nil; readingPreparationState.reset() } }
    }
    @Published var lastTrashedProjectURL: URL?
    let storageState = StorageSettingsState()
    @Published var deletionRequest: WorkspaceDeletion?
    @Published var settings = ProviderSettings()
    @Published var providerCatalog = ProviderCatalog.current
    @Published var apiKey = ""
    @Published var isRecoveringLegacyKey = false
    @Published var legacyKeyRecoveryStatus = ""
    let localCredentials: LocalCredentialStore
    @Published var requestsUsed = 0
    @Published var timeFrom = -5000.0
    @Published var timeTo = 3000.0
    @Published var showUndated = true
    @Published var selectedTemporalEntityID: String?
    @Published var temporalAxis = "legacy"
    @Published var timeCursor = 0.0
    var repository: LibraryRepository
    var modelCatalogRepository: ModelCatalogRepository
    var readingIndexTask: Task<Void, Never>?
    var readingIndexGeneration = 0
    let readingPageSnapshots = ReadingPageSnapshotCache()
    var readingIndexCache: [String: ReadingExperienceState] = [:]
    var readingIndexCacheOrder: [String] = []
    var readableRefreshTask: Task<Void, Never>?
    let serviceProfileDraft = ServiceProfileDraftState()
    let reader: AIReader
    let readingReader: AIReader
    let queryReader: AIReader
    let companionReader: AIReader
    let pdfOCRReader = PDFOCRReader()
    private var loaded = false
    var navigationGeneration = 0
    private var documentGeneration = 0
    var task: Task<Void, Never>?
    @Published var bookCoverOperations: [String: UUID] = [:]
    @Published var bookCoverCropRequest: BookCoverCropRequest?
    var companionScopeRunID: UUID?
    var book: BookProject? { books.first { $0.id == bookID } }
    var selectedUnit: SourceUnit? { book?.units.first { $0.id == selectedUnitID } }
    var visibleEvents: [KnowledgeEvent] {
        let scoped = componentUsesCurrentContext ? readingContextItems.events : (componentDataBook?.events ?? [])
        return scoped.filter {
            guard let year = $0.startYear else { return showUndated }
            return Double($0.endYear ?? year) >= timeFrom && Double(year) <= timeTo
        }.sorted { ($0.startYear ?? Int.max) < ($1.startYear ?? Int.max) }
    }
    init(sharedAIRequests: AIRequestCoordinator = AIRequestCoordinator(),
         localCredentials: LocalCredentialStore = LocalCredentialStore(),
         connectionProbe: @escaping @Sendable (ProviderSettings, String) async throws -> String = {
             try await ProviderProbe.test(settings: $0, apiKey: $1)
         }) {
        ModernMapBasemap.migratePreference(in: .standard)
        self.sharedAIRequests = sharedAIRequests
        self.localCredentials = localCredentials
        self.connectionProbe = connectionProbe
        reader = AIReader(coordinator: sharedAIRequests)
        readingReader = AIReader(coordinator: sharedAIRequests)
        queryReader = AIReader(coordinator: sharedAIRequests, lane: .foreground)
        companionReader = AIReader(coordinator: sharedAIRequests, lane: .foreground)
        let root = AppDataLocations.rootURL
        libraryRootURL = root
        repository = LibraryRepository(rootURL: root)
        modelCatalogRepository = ModelCatalogRepository(rootURL: root.appendingPathComponent("ModelCatalog", isDirectory: true))
        if let data = UserDefaults.standard.data(forKey: "provider"), let saved = try? JSONDecoder().decode(ProviderSettings.self, from: data) { settings = saved }
        loadServiceProfiles()
        queryComposerDraft.onEdit = { [weak self] in self?.scheduleWorkspaceMemorySave() }
    }
    func load() async {
        guard !loaded else { return }; loaded = true
        var completed = false
        // `loaded` also prevents overlapping loads while this call suspends.
        // A missing disk/read failure must remain retryable in this instance.
        defer { if !completed { loaded = false } }
        errorMessage = nil
        guard AppDataLocations.configuredRootAvailable else {
            errorMessage = "书库位置暂不可用。请连接原磁盘，或在设置中打开已有书库。"; route = "library"; return
        }
        await loadModelCatalog()
        do {
            let report = try await repository.loadReport()
            books = report.projects; libraryLoadIssues = report.issues
            removedBooks = try await repository.removedBooksReport().projects
            let lastID = UserDefaults.standard.string(forKey: "workspace-last-book-v1")
            if let first = books.first(where: { $0.id == lastID }) ?? books.first { await selectBook(first.id) }
            refreshMissingReadableFiles()
            if !report.issues.isEmpty { errorMessage = libraryLoadIssueSummary(report.issues) }
            completed = true
        }
        catch { errorMessage = "书库读取失败，原文件已保留：\(error.localizedDescription)" }
    }
    func canOpenBookForReading(_ id: String) -> Bool {
        !isBusy || canReturnToCurrentReading(id)
    }

    private func canReturnToCurrentReading(_ id: String) -> Bool {
        id == bookID && isQueryBusy && hasBackgroundReadingProgress && queryProgressState.value.isRunning
            && !isExclusiveBusy && !storageState.working && !isSavingDocument
    }

    func selectBook(_ id: String, preferredRoute: String? = nil) async {
        let returnsToCurrentReading = preferredRoute == "reader" && canReturnToCurrentReading(id)
        guard !isBusy || returnsToCurrentReading else { return }
        guard !editorDirty else { errorMessage = "请先保存当前文档，再切换书籍。"; return }
        guard let selectedProject = books.first(where: { $0.id == id }) else { errorMessage = "这本书当前不可用，请回到书库重新选择。"; return }
        if returnsToCurrentReading {
            WorkspaceAuxiliaryNavigation.commit(.route("reader"), store: self)
            return
        }
        let owner = repository, root = libraryRootURL
        let previousBookID = bookID, previousRoute = route, previousURL = sourceFileURL
        let previousSourceMode = readingSourceMode
        var operationGeneration = navigationGeneration
        isBusy = true
        defer {
            if libraryRootURL == root, repository.publicationOwner == owner.publicationOwner,
               navigationGeneration == operationGeneration {
                isBusy = false; restoringWorkspaceMemory = false
            }
        }
        NotificationCenter.default.post(name: Notification.Name("ReadingBookCaptureWorkspaceMemory"), object: nil)
        flushWorkspaceMemory()
        restoringWorkspaceMemory = true
        navigationGeneration += 1; documentGeneration += 1
        pdfPasswordRequest = nil
        queryHistoryMessageID = nil
        let generation = navigationGeneration
        operationGeneration = generation
        // Resolve and verify before deciding whether the already mounted PDF
        // can stay alive. The complete selection/reset/restore path still runs.
        let url = await owner.sourceURL(for: selectedProject)
        guard libraryRootURL == root, repository.publicationOwner == owner.publicationOwner,
              navigationGeneration == generation, bookID == previousBookID,
              books.contains(where: { $0.id == id && $0.sourceHash == selectedProject.sourceHash && $0.originalName == selectedProject.originalName }) else { return }
        let isPDF = selectedProject.originalName.lowercased().hasSuffix(".pdf") || url.pathExtension.lowercased() == "pdf"
        let version = isPDF ? (try? await PDFDisplaySourceVersion.verify(at: url, expectedSourceHash: selectedProject.sourceHash)) : nil
        guard !Task.isCancelled, libraryRootURL == root, repository.publicationOwner == owner.publicationOwner,
              navigationGeneration == generation, bookID == previousBookID,
              books.contains(where: { $0.id == id && $0.sourceHash == selectedProject.sourceHash && $0.originalName == selectedProject.originalName }) else { return }
        let admitted = version.flatMap { value -> PDFDisplaySourceLease? in
            guard (try? value.matchesCurrentFileMetadata()) == true else { return nil }
            return PDFDisplaySourceLease(root: root, owner: owner.publicationOwner, project: selectedProject, version: value)
        }
        let previousAdmission = pdfSourceAdmissionLeases[id]
        let retainDisplay = isPDF && previousBookID == id && previousRoute == "reader"
            && previousSourceMode == "original" && previousURL?.standardizedFileURL == url.standardizedFileURL
            && admitted != nil && admitted == previousAdmission
        if isPDF {
            if admitted == nil || (previousAdmission != nil && admitted != previousAdmission) {
                // A replaced/re-encrypted source cannot inherit the old file's
                // already-unlocked admission or in-memory password.
                pdfUnlockedBookIDs.remove(id); pdfSessionPasswords.removeValue(forKey: id)
            }
            pdfSourceAdmissionLeases[id] = admitted
            if !retainDisplay { pdfDisplayReloadID = UUID() }
        }
        // Validation may suspend while the old reader is still mounted. Do not
        // send it a spurious explicit jump before the new selection is ready.
        pdfNavigationToken += 1
        pdfInteractionResetID = UUID()
        clearWorkspaceAuxiliaryForNewSource()
        bookID = id; commitWorkspaceRoute("reader", preservingAuxiliary: true); sourceFileURL = retainDisplay ? url : nil; selectedObjectID = nil; selectedDocumentID = nil; activeReadingUnitID = nil; editorMarkdown = ""; editorTitle = ""; draftEvidence = []; documentError = nil; documentBaseHash = nil
        readingIndexTask?.cancel(); readingIndexTask = nil; readingIndexGeneration &+= 1; readingPageSnapshots.reset()
        readingExperienceIndex = book?.readingExperience ?? ReadingExperienceState()
        readingContextCacheKey = nil; readingContextCache = ReadingContextItems()
        loadWorkspaceMemory()
        sourceReadingSelection = nil; focusedReadingAnchorID = nil; focusedPDFScanRegion = nil; readingCompanionVisible = false; readingCompanionSection = "context"; readingSourceMode = "original"; readingScopeCurrent = false; lastQuestionContext = ""; readingExperienceError = nil
        selectedUnitID = UserDefaults.standard.string(forKey: "position-\(id)") ?? book?.lastUnitID ?? book?.units.first?.id
        if book?.units.contains(where: { $0.id == selectedUnitID }) != true { selectedUnitID = book?.units.first?.id }
        if let page = workspaceMemory.activePDFPage, let unit = book?.units.first(where: { $0.page == page }) { selectedUnitID = unit.id }
        sourceFileURL = url
        await preparePDFSession(bookID: id, sourceURL: url)
        guard libraryRootURL == root, repository.publicationOwner == owner.publicationOwner,
              bookID == id && generation == navigationGeneration else { return }
        let years = book?.events.flatMap { [$0.startYear, $0.endYear].compactMap { $0 } } ?? []
        timeFrom = Double((years.min() ?? -5000) - 1); timeTo = Double((years.max() ?? 3000) + 1)
        restoreDraft()
        await restoreWorkspaceNavigation(expectedBookID: id, generation: generation)
        guard libraryRootURL == root, repository.publicationOwner == owner.publicationOwner,
              bookID == id && generation == navigationGeneration else { return }
        if let preferredRoute, !editorDirty { route = preferredRoute }
        restoreQueryComposerDraft()
        restoringWorkspaceMemory = false
        workspaceMemoryRevision &+= 1
        restorePausedBackgroundWorkbenchReply()
        restorePendingWorkbenchLayoutProgress()
        restoreCompletedBackgroundWorkbench()
        rememberWorkspaceNavigation()
        refreshReadingExperienceIndex()
        Task { try? await owner.refreshReadableViews(id: id, archived: false) }
    }
    @discardableResult
    func publish(_ project: BookProject) -> Bool {
        guard LibraryPublicationStamp.accepts(project, replacing: books.first(where: { $0.id == project.id }), owner: repository.publicationOwner) else { return false }
        if project.id == bookID { currentBookRevision &+= 1 }
        projectRevision += 1
        if let index = books.firstIndex(where: { $0.id == project.id }) { books[index] = project }
        else { books.insert(project, at: 0) }
        if project.id == bookID {
            refreshComponentData(project)
            let activeDocumentIDs = Set(project.activeDocuments.map(\.id))
            queryAttachedDocumentIDs.formIntersection(activeDocumentIDs)
            queryAuthorizedNodeIDs.formIntersection(Set(project.nodes.map(\.id)))
            if let selected = queryDocumentIDs { queryDocumentIDs = selected.intersection(activeDocumentIDs) }
            refreshReadingExperienceIndex()
        }
        return true
    }
    func chooseBook() {
        guard !isBusy else { return }
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType.pdf, .plainText, .epub, UTType(filenameExtension: "md") ?? .text, UTType(filenameExtension: "markdown") ?? .text]
        if panel.runModal() == .OK, let url = panel.url { importBook(url) }
    }
    func importBook(_ url: URL) { startBookImport(url) }
    func resetWorkflowRetry(_ stepID: String, inBook expectedBookID: String) async {
        guard var current = book, current.id == expectedBookID, !isBusy else { return }
        isBusy = true; defer { isBusy = false }
        do { try ReadingWorkflowRuntime.resetRetry(stepID: stepID, in: &current); publish(try await repository.save(current)); activity = "已重置此步骤的重试预算，点击继续分析可重试。" }
        catch { errorMessage = error.localizedDescription }
    }
    var hasConfiguredModel: Bool { !settings.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var providerReady: Bool {
        if !hasConfiguredModel { errorMessage = "请先在模型设置中填写模型名称与服务地址。"; showingSettings = true; return false }
        return true
    }
    func dismissErrorAfterViewUpdate() {
        guard errorMessage != nil else { return }
        let revision = errorMessageRevision
        // AppKit can dismiss a SwiftUI alert while its view graph is updating.
        // Avoid a synchronous publication, and never let that old dismissal
        // erase a newer error (even one with the same visible text).
        DispatchQueue.main.async { [weak self] in
            guard let self, self.errorMessageRevision == revision, self.errorMessage != nil else { return }
            self.errorMessage = nil
        }
    }
    func handle(_ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { activity = "已暂停；从最后一次成功保存的位置继续。" }
        else { errorMessage = error.localizedDescription; activity = "任务暂停，已保存的阅读结果保留。" }
    }
    func saveSettings() {
        do {
            try persistServiceProfile()
            showingSettings = false; activity = "模型配置与密钥已保存到本机。"
        } catch { errorMessage = error.localizedDescription }
    }
    func newDocument() {
        guard book != nil, !isRecognizingPDF else { return }
        guard !editorDirty else { errorMessage = "请先保存当前文档。"; return }
        documentGeneration += 1; documentError = nil; documentBaseHash = nil
        selectedDocumentID = nil; editorTitle = "新的理解"; editorMarkdown = "# 新的理解\n\n"; draftEvidence = []; editorDirty = true; presentWorkspaceAuxiliary(.notes)
    }
    func discardDraftForWorkspaceNavigation() {
        guard !isSavingDocument, let bookID else { return }
        documentGeneration += 1
        editorDirty = false; documentError = nil; documentBaseHash = nil
        selectedDocumentID = nil; editorTitle = ""; editorMarkdown = ""; draftEvidence = []
        UserDefaults.standard.removeObject(forKey: "draft-\(bookID)")
        activity = "未保存修改已放弃；已保存的 Markdown 保留。"
    }
    func discardDraft() {
        guard !isSavingDocument, let bookID else { return }
        documentGeneration += 1; documentError = nil
        let document = book?.activeDocuments.first { $0.id == selectedDocumentID }
        editorDirty = false; documentBaseHash = nil
        UserDefaults.standard.removeObject(forKey: "draft-\(bookID)")
        selectedDocumentID = nil; editorTitle = ""; editorMarkdown = ""; draftEvidence = []
        if let document { Task { await openDocument(document) } }
        activity = "未保存修改已放弃；已保存的文档保留。"
    }
    func openDocument(_ document: DocumentRecord, present: Bool = true) async {
        guard let current = book else { return }
        guard document.trashedAt == nil else { errorMessage = "文档已在回收站，请先恢复。"; showingTrash = true; return }
        guard !editorDirty else {
            if selectedDocumentID == document.id { if present { presentWorkspaceAuxiliary(.notes) }; return }
            errorMessage = "请先保存当前文档。"; return
        }
        documentGeneration += 1
        let generation = documentGeneration
        do {
            let snapshot = try await repository.readDocumentSnapshot(bookID: current.id, document: document)
            guard current.id == bookID, generation == documentGeneration, !editorDirty else { return }
            editorMarkdown = snapshot.markdown; documentBaseHash = snapshot.contentHash
            documentError = nil
            editorTitle = document.title; selectedDocumentID = document.id; draftEvidence = document.evidence; editorDirty = false
            if present { presentWorkspaceAuxiliary(.notes); selectedObjectID = document.id; readingContextDocumentID = document.id }
        } catch { if current.id == bookID && generation == documentGeneration { errorMessage = error.localizedDescription } }
    }
    func saveCurrentDocument(asNew: Bool = false) async {
        guard var current = book, !isBusy, editorDirty else { return }
        guard NoteMarkdownEditorSession.finishActiveEditing(libraryRoot: libraryRootURL, bookID: current.id) else {
            documentError = "请先完成当前文字输入，再保存；草稿已保留。"
            return
        }
        documentError = nil
        let savingBookID = current.id, savingDocumentID = selectedDocumentID
        let savingTitle = editorTitle, savingMarkdown = editorMarkdown, savingEvidence = draftEvidence
        let savingContentHash = SHA256.hash(data: Data(savingMarkdown.utf8)).map { String(format: "%02x", $0) }.joined()
        isBusy = true; isSavingDocument = true; activity = "正在保存 Markdown…"
        defer { isBusy = false; isSavingDocument = false }
        do {
            var document = (asNew ? nil : current.documents.first { $0.id == savingDocumentID }) ?? DocumentRecord(title: savingTitle, linkedIDs: selectedObjectID.map { [$0] } ?? [], evidence: savingEvidence)
            document.title = savingTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名笔记" : savingTitle; document.updatedAt = Date()
            if !current.nodes.contains(where: { $0.targetID == document.id || ($0.documentIDs ?? []).contains(document.id) }) {
                let index = current.nodes.count; current.nodes.append(CanvasNode(targetID: document.id, x: Double(index % 3) * 270 + 60, y: Double(index / 3) * 150 + 60))
            }
            current = try await repository.saveDocument(project: current, document: document, markdown: savingMarkdown, expectedContentHash: asNew ? nil : documentBaseHash)
            publish(current)
            if document.sharedKnowledgeID != nil { knowledgeRevision &+= 1 }
            let unchanged = bookID == savingBookID && selectedDocumentID == savingDocumentID
                && ReadingNoteEditorContinuity.identicalSource(editorTitle, savingTitle)
                && ReadingNoteEditorContinuity.identicalSource(editorMarkdown, savingMarkdown)
                && draftEvidence == savingEvidence
            if bookID == savingBookID && selectedDocumentID == savingDocumentID { selectedDocumentID = document.id; documentBaseHash = savingContentHash }
            if unchanged {
                editorDirty = false; UserDefaults.standard.removeObject(forKey: "draft-\(current.id)"); activity = "Markdown 文档已保存。"
            } else {
                editorDirty = true; persistDraft(); activity = "已保存上一版；保存期间的新编辑保留为待保存草稿。"
            }
        } catch { documentError = error.localizedDescription }
    }
    func cancelQuery() { queryTask?.cancel() }
    func ask(_ question: String, allowsOrganizing: Bool = false, inBackground: Bool = false,
             memorySelection: ReaderMemorySelection? = nil, answerFocus: ReadingAnswerFocus? = nil, composerDraftRevision: UInt64? = nil,
             knowledgeQuestion: KnowledgeReaderQuestion? = nil) {
        guard let current = book, canStartQuery, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, providerReady else { return }
        guard question.count <= 4000 else { errorMessage = "问题最多 4000 字，请缩短后再发送；输入内容保留。"; return }
        let attachedUnderstanding = knowledgeQuestion == nil ? queryKnowledgeMaterial : nil
        let startedAt = Date(), monotonicStart = ProcessInfo.processInfo.systemUptime
        let usesKnowledgeSource = knowledgeQuestion != nil
        if let knowledgeQuestion {
            guard knowledgeQuestion.focus.matches(current), knowledgeReaderQuestion?.id == knowledgeQuestion.id else { return }
        }
        let draft = usesKnowledgeSource ? knowledgeReaderDraft : queryComposerDraft
        let context = knowledgeQuestion?.context ?? queryReadingContext
        let scope = knowledgeQuestion?.scope ?? queryReadingScope
        let materialAnchor: SourceAnchor? = if attachedUnderstanding != nil, scope == .selection,
            let id = context.unitID, let quote = context.selectedText {
            context.selectedSourceAnchor ?? (try? ReadingExperienceRuntime.createAnchor(sourceHash: current.sourceHash,
                unitID: id, quote: quote, prefix: context.selectedPrefix ?? "", suffix: context.selectedSuffix ?? "", in: current))
        } else { nil }
        var preferencesForRun = currentQueryPreferences
        if usesKnowledgeSource { preferencesForRun.interaction = .reading }
        let preferences = preferencesForRun
        let documentIDs = usesKnowledgeSource ? [] : queryDocumentIDs.map { Array($0).sorted() }
        let attachedDocumentIDs = usesKnowledgeSource || scope == .notes ? [] : queryAttachedDocumentIDs.sorted()
        let authorizedNodeIDs = !usesKnowledgeSource && preferences.interaction == .functional ? queryAuthorizedNodeIDs.sorted() : []
        let referencedAnswerIDs = usesKnowledgeSource ? [] : queryReferencedAnswerIDs.sorted()
        let memoryEnabled = !usesKnowledgeSource && queryMemoryEnabled
        let memorySelectionForRun = usesKnowledgeSource ? ReaderMemorySelection(sceneID: nil, enabled: false) : memorySelection ?? readerMemorySelection
        if memorySelection == nil && !usesKnowledgeSource { readerMemorySkipNextQuestion = false }
        queryRetryReaderMemory = memorySelectionForRun
        let requestRoot = libraryRootURL
        let repository = repository
        var requestSettings = settings
        requestSettings.transportSessionID = "readingbook-" + current.id + "-chat-" + preferences.contextIdentity
        let requestKey = apiKey
        if let focus = knowledgeQuestion?.focus { requestSettings.transportSessionID = "readingbook-source-" + focus.turnID.uuidString + "-" + current.id }
        let initialWorkspace = usesKnowledgeSource ? nil : makeReadingWorkspaceSnapshot()
        let initialContents = usesKnowledgeSource ? nil : currentReadingWorkbenchContents()
        let openedSource = activeComponentView.flatMap { state in
            state.issue == nil ? state.snapshot.map { (rendererID: state.route, snapshot: $0) } : nil
        }
        let viewContextID = readingVisibilityContextID
        let pendingProjection = initialWorkspace?.observationStatus == .pending ? renderedCompositionState?.projectionID : nil
        let hostOperationContext = preferences.interaction == .functional ? queryHostOperationContext : nil
        let mayOrganize = allowsOrganizing && preferences.interaction == .functional
        let backgroundOrganization = inBackground && mayOrganize && route == "reader" && !hasWorkspaceAuxiliary
        let pendingDraftQuestionID = composerDraftRevision == nil ? nil : draft.sentQuestionID
        let recordedQuestion = answerFocus?.recordedQuestion(question) ?? question
        if composerDraftRevision != nil {
            draft.interruption = nil
            flushWorkspaceMemory()
        }
        if !usesKnowledgeSource { queryAllowsOrganizing = false }
        let requestRunID = UUID()
        queryRunID = requestRunID
        isQueryBusy = true
        if backgroundOrganization { readingCompanionVisible = false }
        questionSuggestions.cancelActive()
        lastQuestionContext = knowledgeQuestion?.focus.locator ?? queryScopePreview
        queryDisclosure = pendingProjection == nil ? "正在准备阅读内容…" : "正在等地图停稳…"
        queryRetryQuestion = nil; queryRetryAnswerFocus = answerFocus; queryAwaitingReview = false
        let previousChangeIDs = Set(current.controlledChanges?.receipts.map(\.operationID) ?? [])
        queryTask = Task {
            var progressID: UUID?
            var writeGrant: ControlledWriteGrant?
            var completionReviewPending = false
            defer {
                if let progressID { finishAIProgress(progressID, completionReviewPending: completionReviewPending) }
                cancelQueryReviewWait(runID: requestRunID)
                if queryRunID == requestRunID, queryRetryQuestion == nil { queryRetryAnswerFocus = nil }
                if queryRunID == requestRunID { isQueryBusy = false; queryTask = nil; queryRunID = nil; queryActiveGrantID = nil; queryAwaitingReview = false }
            }
            defer {
                if let grant = writeGrant, !pendingAIChanges.contains(where: { $0.grant.id == grant.id }) {
                    Task { await repository.revokeChangeGrant(grant.id) }
                }
            }
            do {
                try Task.checkCancellation()
                guard queryRunID == requestRunID, bookID == current.id, libraryRootURL == requestRoot else { throw CancellationError() }
                let aiRunID = await beginQueryProgress(title: backgroundOrganization ? "后台整理" : "与书对话", settings: requestSettings,
                    startedAt: startedAt, monotonicStart: monotonicStart, backgroundOrganization: backgroundOrganization)
                progressID = aiRunID
                let (workspaceSnapshot, startingWorkbench) = try await settleQuestionWorkspace(initialWorkspace, contents: initialContents,
                    contextID: viewContextID, projectionID: pendingProjection)
                try Task.checkCancellation()
                guard queryRunID == requestRunID, bookID == current.id, libraryRootURL == requestRoot else { throw CancellationError() }
                queryDisclosure = "正在准备阅读内容…"
                if let attachedUnderstanding, attachedUnderstanding.selectedSources != nil {
                    try await repository.verifyKnowledgeChatSources(attachedUnderstanding)
                    try Task.checkCancellation()
                }
                let requestProject = scope == .chapter || (scope == .range && context.queryRange?.kind == .chapters)
                    ? try await ensureBookChapterOutline(project: current) : current
                let last = requestProject.chats.last
                let unfinished = last.flatMap { $0.id == pendingDraftQuestionID && $0.role == "user" ? $0 : nil }
                // The question we are about to send is not an earlier turn.
                var historyProject = requestProject
                if unfinished != nil { historyProject.chats.removeLast() }
                let projectForPreparation = historyProject
                let worker = Task.detached(priority: .userInitiated) {
                    try ReadingPreparedAnswer.freeze(project: projectForPreparation, scope: scope, context: context,
                        documentIDs: documentIDs, appendedDocumentIDs: attachedDocumentIDs,
                        authorizedNodeIDs: authorizedNodeIDs, preferences: preferences, referencedAnswerIDs: referencedAnswerIDs,
                        answerFocus: answerFocus, knowledgeFocus: knowledgeQuestion?.focus, knowledgeChatMaterial: attachedUnderstanding)
                }
                let prepared = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                let snapshot = prepared.snapshot, chatContext = prepared.chatContext, history = prepared.history
                try Task.checkCancellation()
                guard queryRunID == requestRunID, bookID == current.id, libraryRootURL == requestRoot,
                      book?.sourceHash == current.sourceHash else { throw CancellationError() }
                let memory = memoryEnabled ? await loadPreparedQueryMemory(snapshot: snapshot, history: history, root: requestRoot) : nil
                let readerMemory: ReaderMemoryTurn
                if memorySelectionForRun.enabled {
                    do { readerMemory = try await repository.readerMemory().conversationMemory(sceneID: memorySelectionForRun.sceneID) }
                    catch { readerMemory = .unavailable }
                } else { readerMemory = .disabled }
                try Task.checkCancellation()
                guard queryRunID == requestRunID, bookID == current.id, libraryRootURL == requestRoot,
                      book?.sourceHash == current.sourceHash else { throw CancellationError() }
                if let focus = knowledgeQuestion?.focus {
                    lastQuestionContext = (focus.isScan ? "裁图转录 · " : "所选原句 · ") + focus.locator
                } else { lastQuestionContext = snapshot.displayTitle }
                queryDisclosure = ""
                var sentMessage = ChatMessage(role: "user", content: recordedQuestion)
                sentMessage.conversationMode = preferences.interaction; sentMessage.answerStyle = preferences.style
                sentMessage.readingContext = chatContext
                sentMessage.knowledgeChatMaterial = attachedUnderstanding
                sentMessage.knowledgeChatSourceAnchor = materialAnchor
                if !mayOrganize, let unfinished, unfinished.content == recordedQuestion, unfinished.readingContext == chatContext,
                   unfinished.conversationMode == preferences.interaction, unfinished.answerStyle == preferences.style,
                   unfinished.knowledgeChatMaterial == attachedUnderstanding, unfinished.knowledgeChatSourceAnchor == materialAnchor {
                    sentMessage = unfinished
                }
                if draft.rememberSend(sentMessage.id, for: composerDraftRevision) { flushWorkspaceMemory() }
                var pending = requestProject
                if pending.chats.last?.id != sentMessage.id { pending.chats.append(sentMessage) }
                let questionBase = try await repository.commitAIResult(base: requestProject, result: pending, operationID: "question-" + sentMessage.id)
                guard queryRunID == requestRunID, bookID == current.id, libraryRootURL == requestRoot else { throw CancellationError() }
                publish(questionBase)
                recordKnowledgeReaderMessage(sentMessage.id, for: knowledgeQuestion)
                keepWorkbenchReplyQuestion(sentMessage.id, settings: requestSettings, runID: aiRunID)
                try Task.checkCancellation()
                if mayOrganize {
                    writeGrant = try await repository.issueChangeGrant(bookID: current.id, permissions: [.knowledge, .graph, .documents, .bookScheme],
                        allowedUnitIDs: Set(prepared.baseSnapshot.unitIDs), editableDocumentIDs: Set(prepared.baseSnapshot.documentIDs), requiresReceipts: false,
                        reason: "读者选择本次整理；原问题ID：\(sentMessage.id)；摘要：" + String(question.prefix(500)))
                    queryActiveGrantID = writeGrant?.id
                }
                let proposalTools = writeGrant.map { readingProposalAccess(grant: $0, snapshot: prepared.baseSnapshot, runID: requestRunID, progressID: aiRunID) }
                let viewTools = usesKnowledgeSource ? nil : readingViewToolAccess(bookID: current.id, sourceHash: current.sourceHash,
                    runID: requestRunID, grant: writeGrant, snapshot: prepared.baseSnapshot, context: context, initialWorkbenchContents: startingWorkbench,
                    progressID: aiRunID, backgroundOrganization: backgroundOrganization)
                await queryReader.resetBudget()
                var answer = try await queryReader.answerDetailed(question: question, prepared: prepared, settings: requestSettings, apiKey: requestKey,
                    memory: memory, memoryEnabled: memoryEnabled, documentLoader: { document in
                        try Task.checkCancellation()
                        return try await repository.readDocument(bookID: current.id, document: document)
                    }, hostOperationContext: hostOperationContext, workspace: workspaceSnapshot, hostTools: viewTools,
                    proposalAccess: proposalTools, readerMemory: readerMemory)
                try Task.checkCancellation()
                guard queryRunID == requestRunID, bookID == current.id, libraryRootURL == requestRoot,
                      book?.sourceHash == current.sourceHash else { throw CancellationError() }
                if !usesKnowledgeSource {
                    answer.message.content = try await checkingPDFQuoteImages(in: answer.message, project: requestProject, repository: repository)
                }
                guard queryRunID == requestRunID, bookID == current.id, libraryRootURL == requestRoot,
                      book?.sourceHash == current.sourceHash else { throw CancellationError() }
                answer.message.conversationMode = preferences.interaction; answer.message.answerStyle = preferences.style
                answer.message.readingContext = chatContext
                answer.message.knowledgeChatMaterial = attachedUnderstanding
                answer.message.knowledgeChatSourceAnchor = materialAnchor
                answer.message.pendingLayoutContinuation = answer.message.pendingLayoutContinuation?.binding(to: sentMessage.id)
                if let openedSource, let writeGrant, let saved = book {
                    ReadingAnswerWorkbenchNavigation.attachAppendedScope(to: &answer.message, rendererID: openedSource.rendererID,
                        previous: openedSource.snapshot, snapshot: prepared.baseSnapshot, context: context, grantID: writeGrant.id, in: saved)
                }
                var result = questionBase; result.chats.append(answer.message)
                markAIProgressSaving(aiRunID)
                let committed = try await repository.commitAIResult(base: questionBase, result: result, operationID: "answer-" + answer.message.id)
                guard queryRunID == requestRunID, bookID == current.id, libraryRootURL == requestRoot else { throw CancellationError() }
                recordLocalAIProgress(aiRunID, .presenting)
                publish(committed)
                recordKnowledgeReaderMessage(answer.message.id, for: knowledgeQuestion, continuation: answer.nextKnowledgeFocus)
                if draft.revision == composerDraftRevision {
                    draft.replace(); flushWorkspaceMemory()
                }
                requestsUsed = await queryReader.requestCount
                completionReviewPending = answer.diagnostics.completionReview?.skipReason == .outputLimit
                finishWorkbenchReply(aiRunID)
                recordLocalAIProgress(aiRunID, .requestCompleted)
                queryReferencedAnswerIDs.subtract(referencedAnswerIDs)
                queryDisclosure = ([answer.diagnostics.disclosure] + answer.diagnostics.notices).joined(separator: "\n")
                if memoryEnabled, let memory = answer.memory {
                    recordLocalAIProgress(aiRunID, .saving)
                    await saveQueryMemory(memory, for: snapshot, preferences: preferences, root: requestRoot)
                    recordLocalAIProgress(aiRunID, .requestCompleted)
                }
                if !usesKnowledgeSource && !answer.diagnostics.awaitingReview && !answer.diagnostics.layoutSavePending && !completionReviewPending {
                    reviewReaderMemory(bookID: committed.id, automatic: true)
                }
                if answer.diagnostics.awaitingReview {
                    queryRetryQuestion = question
                    queryAwaitingReview = true
                    activity = "修改已准备，审阅后可以继续整理。"
                } else if answer.diagnostics.layoutSavePending {
                    if answer.message.pendingLayoutContinuation != nil {
                        var value = queryProgressState.value
                        value.layoutContinuationAnswerID = answer.message.id
                        queryProgressState.value = value
                    } else { queryRetryQuestion = question }
                    activity = "工作台仍有调整待保存。"
                } else if completionReviewPending {
                    activity = "已有工作台成果可查看，独立复核待完成。"
                } else if !isSmartReadingRunning { activity = "回答已生成，可以选一段记入笔记。" }
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
                if let progressID { finishAIProgress(progressID, error: cancelled ? CancellationError() : error) }
                guard queryRunID == requestRunID, bookID == current.id, libraryRootURL == requestRoot,
                      book?.sourceHash == current.sourceHash else { return }
                let isEditableDraft = draft.revision == composerDraftRevision
                queryRetryQuestion = isEditableDraft || usesKnowledgeSource ? nil : question
                queryAwaitingReview = false
                if isEditableDraft && !backgroundOrganization {
                    draft.interruption = cancelled ? "已停止，问题保留在这里" : "发送未完成，问题保留在这里"
                    queryDisclosure = cancelled ? "已停止回答，可编辑后再次发送。" : error.localizedDescription
                    if !usesKnowledgeSource { restoreReaderMemorySelectionForRetry() }
                    flushWorkspaceMemory()
                }
                else if cancelled { queryDisclosure = progressID == nil ? "已停止准备，可再次发送。" : "已停止回答，已发送的问题保留。" }
                else if backgroundOrganization { queryDisclosure = "后台整理已停下。可在任务进度查看原因。" }
                else if let source = knowledgeQuestion?.focus, route != "reader" || !readingCompanionVisible || readingCompanionTab != "chat"
                    || knowledgeReaderQuestion?.focus.turnID != source.turnID || knowledgeReaderQuestion?.focus.sourceURL != source.sourceURL {
                    queryDisclosure = error.localizedDescription
                } else { errorMessage = error.localizedDescription }
                let saved = book?.id == current.id ? (book?.controlledChanges?.receipts.filter { !previousChangeIDs.contains($0.operationID) && $0.undoneAt == nil }.count ?? 0) : 0
                if saved > 0 { queryDisclosure = "回答未完成；已保存的授权整理可在记录中查看或撤销。" }
                if pendingBackgroundWorkbenchReply != nil {
                    queryRetryQuestion = nil
                    if isEditableDraft { draft.replace(); flushWorkspaceMemory() }
                    queryDisclosure = "工作台已保存，文字回答可在左下角的整理进度继续。"
                    savePausedBackgroundWorkbenchReply()
                }
                requestsUsed = await queryReader.requestCount
            }
        }
    }

    func focus(_ id: String) {
        selectedObjectID = id
        if let event = book?.events.first(where: { $0.id == id }), let year = event.startYear {
            if Double(year) < timeFrom || Double(year) > timeTo { timeFrom = Double(year - 2); timeTo = Double((event.endYear ?? year) + 2) }
        }
    }
    func openObject(_ id: String) {
        if let document = book?.activeDocuments.first(where: { $0.id == id }) { Task { await openDocument(document) } }
        else if let unit = book?.units.first(where: { $0.id == id }) { navigateToUnit(unit.id); route = "reader" }
        else { focus(id) }
    }
    func navigateToUnit(_ id: String) {
        guard book?.units.contains(where: { $0.id == id }) == true else { return }
        pdfNavigationToken += 1
        readerChapterAnchor = nil; sourceReadingSelection = nil; focusedReadingAnchorID = nil
        focusedPDFScanRegion = nil
        readingContextDocumentID = nil
        selectedUnitID = id
    }
    func follow(_ evidence: Evidence) { followReadingEvidence(evidence) }
    func openInternalURL(_ url: URL) async {
        guard url.scheme == "readingbook", finishWorkspaceNotesEditing() else { return }
        if editorDirty && isNotesPresented {
            requestedWorkspaceInternalURLOwner = notesPresentation; requestedWorkspaceInternalURL = url; return
        }
        let requestRoot = libraryRootURL
        let knowledgeEntry = route == "knowledgeLibrary" ? selectedKnowledgeEntryID : nil
        let parts = url.pathComponents.filter { $0 != "/" }
        if url.host == "knowledge" {
            guard let id = KnowledgeEntry.articleID(from: url) else {
                errorMessage = "这个知识条目链接不完整。"
                return
            }
            if !openKnowledgeArticleBody(id) { errorMessage = "请先完成当前操作，再打开这篇摘记。" }
            return
        }
        if let owner = activeKnowledgeSourceOwner, let reference = KnowledgeSourceReference(url: url, parts: parts) {
            await openKnowledgeSource(reference, from: owner)
            return
        }
        if url.host == "book", parts.count == 3, parts[1] == "quote-review" {
            openPDFQuoteReview(url)
            return
        }
        if url.host == "book", parts.count == 3, parts[1] == "scan-review" {
            await openSavedPDFScanReview(url, bookID: parts[0])
            return
        }
        if url.host == "book", parts.count == 3, ["event", "date"].contains(parts[1]) {
            await openAnswerEvent(url, bookID: parts[0], eventID: parts[2], dateLink: parts[1] == "date")
            return
        }
        if url.host == "book", parts.count == 3, parts[1] == "relation" {
            await openAnswerRelation(url, bookID: parts[0], relationID: parts[2])
            return
        }
        if url.host == "book", parts.count == 3, parts[1] == "route" {
            await openAnswerRoute(url, bookID: parts[0], linkID: parts[2])
            return
        }
        if url.host == "book", parts.count == 3, parts[1] == "workbench" {
            openPendingAnswerWorkbench(url, bookID: parts[0], viewID: parts[2])
            return
        }
        answerEventNavigationTask?.cancel()
        let kind: String, id: String
        if url.host == "book", parts.count == 3 {
            let targetBook = parts[0]
            guard books.contains(where: { $0.id == targetBook }) else { errorMessage = "此引用所属的书籍尚未导入当前书库。"; return }
            if bookID != targetBook { await selectBook(targetBook) }
            guard bookID == targetBook, libraryRootURL == requestRoot else { return }
            kind = parts[1]; id = parts[2]
        } else { kind = url.host ?? ""; id = parts.last ?? "" }
        if kind == "anchor" { focusReadingAnchor(id) }
        else if kind == "unit", let project = book, project.units.contains(where: { $0.id == id }) {
            navigateToEvidenceUnit(id)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if query.contains(where: { $0.name == "quote" && $0.value != nil }) {
                guard let anchor = Self.sourceAnchor(in: project, unitID: id, query: query) else { return }
                if !readingExperienceIndex.anchors.contains(where: { $0.id == anchor.id }) { readingExperienceIndex.anchors.append(anchor) }
                focusedReadingAnchorID = anchor.id
                if let target = PDFQuoteReview.target(forSourceLink: url, in: project) {
                    readingSourceMode = "original"
                    focusedPDFQuoteReview = target
                }
            }
            if let knowledgeEntry {
                readingSourceMode = "original"
                knowledgeEvidenceVisit = .init(root: requestRoot, entryID: knowledgeEntry, bookID: project.id)
            }
        }
        else if kind == "message" {
            guard book?.chats.contains(where: { $0.id == id }) == true else { errorMessage = "引用的历史对话不存在于这本书中。"; return }
            if route == "reader" { commitWorkspaceRoute("reader"); readingCompanionVisible = true; readingCompanionTab = "chat" }
            else { route = "query" }
            queryHistoryMessageID = id
        }
        else if kind == "document", let document = book?.documents.first(where: { $0.id == id }) { await openDocument(document) }
        else { errorMessage = "引用的原文或文档不存在于当前书籍。" }
    }
    static func sourceAnchor(in project: BookProject, unitID: String, query: [URLQueryItem]) -> SourceAnchor? {
        func field(_ name: String) -> String? { query.first(where: { $0.name == name })?.value }
        guard let quote = field("quote") else { return nil }
        if let anchorID = field("anchor") {
            guard let start = field("location").flatMap(Int.init), let length = field("length").flatMap(Int.init),
                  let anchor = ReadingExperienceRuntime.restoreAnchor(id: anchorID, unitID: unitID, location: start, length: length, in: project),
                  anchor.quote.utf8.elementsEqual(quote.utf8) else { return nil }
            return anchor
        }
        return try? ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash, unitID: unitID, quote: quote,
            prefix: field("prefix") ?? "", suffix: field("suffix") ?? "", in: project)
    }
    func markReviewed(_ unitID: String) async {
        guard var current = book, !isBusy, let index = current.units.firstIndex(where: { $0.id == unitID }) else { return }
        isBusy = true; defer { isBusy = false }
        current.units[index].warning = nil
        if current.units[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var entry = current.coverage[unitID] ?? CoverageEntry(); entry.status = .completed; entry.message = "用户确认此单元为原书空白。"; entry.updatedAt = Date(); current.coverage[unitID] = entry
            let insightID = "blank-\(unitID)"
            current.insights.removeAll { $0.id == "deferred-\(unitID)" && $0.unitIDs == [unitID] }
            if !current.insights.contains(where: { $0.id == insightID }) { current.insights.append(ReadingInsight(id: insightID, unitIDs: [unitID], markdown: "用户对照原书确认此单元为空白，无需 AI 提取文字。")) }
        } else if current.coverage[unitID]?.status == .needsReview {
            let hasAnalysis = ReadingLedger.hasReadingAnalysis(unitID: unitID, in: current)
            current.coverage[unitID]?.status = hasAnalysis ? .completed : .pending
            current.coverage[unitID]?.message = hasAnalysis ? "用户已对照原文核对内容及回执问题。" : "用户已核对源内容，仍待 AI 读取。"
            current.coverage[unitID]?.updatedAt = Date()
            if !hasAnalysis { current.insights.removeAll { $0.id == "deferred-\(unitID)" && $0.unitIDs == [unitID] } }
        }
        current.audit.append(ToolAudit(name: "user_review", summary: "用户核对单元 \(unitID)"))
        do { publish(try await repository.save(current)) } catch { errorMessage = error.localizedDescription }
    }
    func deferUnit(_ unitID: String) async {
        guard var current = book, !isBusy, let unit = current.units.first(where: { $0.id == unitID }) else { return }
        isBusy = true; defer { isBusy = false }
        var entry = current.coverage[unitID] ?? CoverageEntry(); entry.status = .needsReview; entry.message = "用户保留本单元为待识别，未读取其中内容。"; entry.updatedAt = Date(); current.coverage[unitID] = entry
        let insightID = "deferred-\(unitID)"
        if !current.insights.contains(where: { $0.id == insightID }) { current.insights.append(ReadingInsight(id: insightID, unitIDs: [unitID], markdown: "【未读取，待识别】\(unit.locator)。该单元尚无可靠文本，不得推断其中的事实。")) }
        do { publish(try await repository.save(current)) } catch { errorMessage = error.localizedDescription }
    }
    func installedComponent(for kind: ComponentKind) -> ViewDefinition? {
        guard let component = WorkspaceComponentRegistry.shared.component(for: kind) else { return nil }
        return installedComponent(for: component)
    }
    func installedComponent(for component: WorkspaceComponentDescriptor) -> ViewDefinition? {
        if component.permanent { return ViewDefinition(id: component.id, title: component.title, kind: component.kind, rendererID: component.rendererID) }
        return enabledViews.first { (component.rendererID != nil || $0.rendererID == nil) && WorkspaceComponentRegistry.shared.equivalent($0, component) }
    }
    func savedComponent(for kind: ComponentKind) -> ViewDefinition? {
        guard let component = WorkspaceComponentRegistry.shared.component(for: kind) else { return nil }
        return savedComponent(for: component)
    }
    func savedComponent(for component: WorkspaceComponentDescriptor) -> ViewDefinition? {
        book?.views.first { (component.rendererID != nil || $0.rendererID == nil) && WorkspaceComponentRegistry.shared.equivalent($0, component) }
    }
    func activate(_ kind: ComponentKind, open: Bool = true, onError: ((String) -> Void)? = nil) {
        guard let component = WorkspaceComponentRegistry.shared.component(for: kind) else { return }
        activate(component, open: open, onError: onError)
    }
    func activate(_ descriptor: WorkspaceComponentDescriptor, open: Bool = true, onError: ((String) -> Void)? = nil) {
        guard var current = book, !isBusy, let component = WorkspaceComponentRegistry.shared.component(id: descriptor.id) else { return }
        if let existing = installedComponent(for: component) { if open { route = existing.id }; return }
        // Disabled packs retain their entries. Every entry point must refuse a
        // second equivalent view, even when the saved ID is not "manual-*".
        if savedComponent(for: component) != nil {
            let message = "此组件已由停用的声明包保存，请在插件页启用该包。"
            if let onError { onError(message) } else { errorMessage = message }; return
        }
        let view = ViewDefinition(id: "manual-\(component.id)", title: component.title, kind: component.kind, rendererID: component.rendererID, scope: "current")
        guard !current.views.contains(where: { $0.id == view.id }) else {
            let message = "同名组件入口由已停用声明包保留，请先启用该包。"
            if let onError { onError(message) } else { errorMessage = message }; return
        }
        current.views.append(view); isBusy = true
        Task {
            defer { isBusy = false }
            do { publish(try await repository.save(current)); if open, bookID == current.id { route = view.id }; activity = "已添加\(component.title)。" }
            catch { if let onError { onError(error.localizedDescription) } else { errorMessage = error.localizedDescription } }
        }
    }
    func importPlugin(onError: ((String) -> Void)? = nil) {
        previewImportPlugin(onError: onError)
    }
    func exportProject() {
        guard let current = book, !isBusy else { return }
        guard !editorDirty else { errorMessage = "请先保存或放弃当前 Markdown 草稿，再导出完整书项目。"; return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "\(current.title).readingbook"; panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            isBusy = true; isExportingProject = true
            Task { defer { isBusy = false; isExportingProject = false }; do { try await repository.exportProject(current, to: url); activity = "书项目及 Markdown 已导出。" } catch { errorMessage = error.localizedDescription } }
        }
    }
    func importProject() {
        guard !isBusy else { return }
        guard !editorDirty else { errorMessage = "请先保存或放弃当前 Markdown 草稿，再导入书项目。"; return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.treatsFilePackagesAsDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            isBusy = true; isImportingBookCommit = true; activity = "正在验证并导入书项目…"
            task = Task {
                do {
                    let current = try await repository.importProject(from: url); publish(current)
                    isImportingBookCommit = false; isBusy = false
                    activity = "书项目已导入；原书与用户 Markdown 已保留。"
                    await selectBook(current.id, preferredRoute: "reader")
                } catch { isImportingBookCommit = false; isBusy = false; errorMessage = error.localizedDescription }
            }
        }
    }
    func exportMarkdown() {
        guard let current = book, let document = current.documents.first(where: { $0.id == selectedDocumentID }) else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "\(document.title).md"
        if panel.runModal() == .OK, let url = panel.url {
            Task { do { let content = try await repository.readDocument(bookID: current.id, document: document); try content.write(to: url, atomically: true, encoding: .utf8) } catch { errorMessage = error.localizedDescription } }
        }
    }
    func newNote(for unit: SourceUnit) {
        guard !isRecognizingPDF else { return }
        guard !editorDirty else { errorMessage = "请先保存当前文档。"; return }
        selectedObjectID = unit.id; newDocument(); editorTitle = "关于\(unit.chapter)的理解"
        let quote = String(unit.text.prefix(240))
        draftEvidence = quote.isEmpty ? [] : [Evidence(unitID: unit.id, quote: quote)]
        // Source evidence remains attached and can be opened from the note header.
        // Start with a clean writing surface; never rewrite an existing note.
        editorMarkdown = "# \(editorTitle)\n\n"
    }
    func saveInsight(_ insight: ReadingInsight) async {
        guard var current = book, !isBusy else { return }
        let id = "insight-\(insight.id)"
        if let existing = current.documents.first(where: { $0.id == id }) { await openDocument(existing); return }
        isBusy = true; defer { isBusy = false }
        let title = "阅读笔记 · \(current.units.first { insight.unitIDs.contains($0.id) }?.chapter ?? current.title)"
        let evidence = insight.unitIDs.compactMap { id -> Evidence? in guard let unit = current.units.first(where: { $0.id == id }), !unit.text.isEmpty else { return nil }; return Evidence(unitID: id, quote: String(unit.text.prefix(180))) }
        let document = DocumentRecord(id: id, title: title, origin: "saved-analysis", linkedIDs: insight.unitIDs, evidence: evidence)
        let index = current.nodes.count; current.nodes.append(CanvasNode(targetID: id, x: Double(index % 3) * 270 + 60, y: Double(index / 3) * 150 + 60))
        do { current = try await repository.saveDocument(project: current, document: document, markdown: "# \(title)\n\n\(insight.markdown)\n"); publish(current); activity = "分析已由你保存为 Markdown 文档。" } catch { errorMessage = error.localizedDescription }
    }
    func toggleBookmark(_ unitID: String) async {
        guard var current = book, !isBusy else { return }
        let owner = WorkspacePickerOwner(store: self), wasBookmarked = current.bookmarks.contains(unitID)
        isBusy = true; defer { isBusy = false }
        if current.bookmarks.contains(unitID) { current.bookmarks.removeAll { $0 == unitID } } else { current.bookmarks.append(unitID) }
        do {
            let saved = try await repository.save(current)
            guard owner.matches(self) else { return }
            readerEditUndo.record(.bookmark(unitID: unitID, expected: !wasBookmarked, desired: wasBookmarked), title: "书签", owner: owner)
            publish(saved)
        } catch { if owner.matches(self) { errorMessage = error.localizedDescription } }
    }
    @discardableResult
    func moveNode(id: String, x: Double, y: Double, onError: ((String) -> Void)? = nil) async -> Bool {
        func fail(_ message: String) -> Bool { if let onError { onError(message) } else { errorMessage = message }; return false }
        guard var current = book else { return fail("请先打开书籍，再移动画布节点。") }
        guard !isBusy else { return fail("当前任务尚未结束，请稍后移动节点。") }
        guard x.isFinite, y.isFinite, let index = current.nodes.firstIndex(where: { $0.id == id }) else { return fail("画布节点已移除，或坐标无效，请重新选择节点。") }
        isBusy = true; defer { isBusy = false }
        current.nodes[index].x = x; current.nodes[index].y = y
        do { publish(try await repository.save(current)); return true } catch { return fail(error.localizedDescription) }
    }
    @discardableResult
    func connectNodes(from: String, to: String, label: String, onError: ((String) -> Void)? = nil) async -> Bool {
        func fail(_ message: String) -> Bool { if let onError { onError(message) } else { errorMessage = message }; return false }
        guard let current = book else { return fail("请先打开书籍，再连接画布节点。") }
        guard !isBusy else { return fail("当前任务尚未结束，请稍后连接节点。") }
        isBusy = true; defer { isBusy = false }
        do {
            let connected = try GraphConnections.connecting(from: from, to: to, label: label, in: current)
            guard connected.edges.count != current.edges.count else { activity = "这两个画布节点之间已有同名关系。"; return true }
            publish(try await repository.save(connected))
            activity = "画布节点已连接。"
            return true
        } catch { return fail(error.localizedDescription) }
    }
    @discardableResult
    func renameCanvasEdge(id: String, label: String, onError: ((String) -> Void)? = nil) async -> Bool {
        func fail(_ message: String) -> Bool { if let onError { onError(message) } else { errorMessage = message }; return false }
        guard let current = book else { return fail("请先打开书籍，再修改连线关系。") }
        guard !isBusy else { return fail("当前任务尚未结束，请稍后修改连线。") }
        isBusy = true; defer { isBusy = false }
        do {
            let renamed = try GraphConnections.renaming(edgeID: id, label: label, in: current)
            guard renamed.edges != current.edges else { return true }
            publish(try await repository.save(renamed))
            activity = "连线关系已改名。"
            return true
        } catch { return fail(error.localizedDescription) }
    }
    @discardableResult
    func setPluginEnabled(_ enabled: Bool, id: String, onError: ((String) -> Void)? = nil) async -> Bool {
        guard var current = book, !isBusy else { return false }
        isBusy = true; defer { isBusy = false }
        do {
            try PluginEngine.setEnabled(enabled, pluginID: id, in: &current)
            let saved = try await repository.save(current)
            publish(saved)
            if bookID == saved.id, PluginEngine.disabledViewIDs(in: saved).contains(route) {
                commitWorkspaceRoute("reader", preservingAuxiliary: true)
            }
            return true
        }
        catch { if let onError { onError(error.localizedDescription) } else { errorMessage = error.localizedDescription }; return false }
    }
    @discardableResult
    func saveEntity(_ entity: KnowledgeEntity, inBook expectedBookID: String? = nil, basis: KnowledgeEditBasis = .interpretation,
                    expected: KnowledgeEntity? = nil, onError: ((String) -> Void)? = nil) async -> Bool {
        func fail(_ message: String) -> Bool { if let onError { onError(message) } else { errorMessage = message }; return false }
        guard let current = book, expectedBookID == nil || current.id == expectedBookID else { return fail("书籍已切换，编辑草稿保留，请回到原书保存。") }
        guard !isBusy, let index = current.entities.firstIndex(where: { $0.id == entity.id }) else { return fail("当前任务尚未完成，或卡片已被移除。") }
        guard !entity.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fail("名称不能为空。") }
        guard (entity.latitude == nil) == (entity.longitude == nil) else { return fail("经度和纬度需要同时填写，或同时留空。") }
        if let latitude = entity.latitude, !latitude.isFinite || !(-90...90).contains(latitude) { return fail("纬度应在 -90 到 90 之间。") }
        if let longitude = entity.longitude, !longitude.isFinite || !(-180...180).contains(longitude) { return fail("经度应在 -180 到 180 之间。") }
        guard let type = current.types.first(where: { $0.id == entity.typeID }), type.fields.filter(\.required).allSatisfy({ entity.properties[$0.key]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }) else { return fail("请选择已有类型，并填写该类型的必填字段。") }
        isBusy = true; defer { isBusy = false }
        var edited = entity
        if edited.latitude != nil, (edited.latitude != current.entities[index].latitude || edited.longitude != current.entities[index].longitude), edited.locationNote?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { edited.locationNote = "用户手动指定坐标；尚未作外部考证。" }
        let root = libraryRootURL, sourceHash = current.sourceHash
        do {
            let saved = try await repository.saveKnowledgeEdit(bookID: current.id, sourceHash: sourceHash,
                expected: .entity(expected ?? current.entities[index]), replacement: .entity(edited), basis: basis)
            guard libraryRootURL == root, bookID == current.id, book?.sourceHash == sourceHash else { return false }
            publish(saved); activity = "共享资料已修正，后续 AI 整理保留你的修改。"; return true
        } catch { return fail(error.localizedDescription) }
    }
    var enabledViews: [ViewDefinition] {
        guard let current = book else { return [] }
        let disabled = PluginEngine.disabledViewIDs(in: current)
        return current.views.filter { !disabled.contains($0.id) }
    }
    private struct DocumentDraft: Codable { var documentID: String?; var title: String; var markdown: String; var evidence: [Evidence]; var baseHash: String? = nil }
    private func persistDraft() {
        guard let bookID, editorDirty else { return }
        draftSaveTask?.cancel()
        let generation = documentGeneration
        draftSaveTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.bookID == bookID, self.documentGeneration == generation else { return }
            self.flushDocumentDraft()
        }
    }
    func flushDocumentDraft() {
        draftSaveTask?.cancel(); draftSaveTask = nil
        guard let bookID, editorDirty else { return }
        let draft = DocumentDraft(documentID: selectedDocumentID, title: editorTitle, markdown: editorMarkdown, evidence: draftEvidence, baseHash: documentBaseHash)
        if let data = try? JSONEncoder().encode(draft) { UserDefaults.standard.set(data, forKey: "draft-\(bookID)") }
    }
    private func restoreDraft() {
        guard let bookID, let data = UserDefaults.standard.data(forKey: "draft-\(bookID)"), let draft = try? JSONDecoder().decode(DocumentDraft.self, from: data) else { return }
        selectedDocumentID = book?.activeDocuments.contains(where: { $0.id == draft.documentID }) == true ? draft.documentID : nil
        documentBaseHash = selectedDocumentID == nil ? nil : draft.baseHash
        editorTitle = draft.title; editorMarkdown = draft.markdown; draftEvidence = draft.evidence; editorDirty = true; presentWorkspaceAuxiliary(.notes); activity = "已恢复上次尚未保存的文档草稿。"
    }
    func libraryLoadIssueSummary(_ issues: [LibraryLoadIssue]) -> String {
        "有 \(issues.count) 个目录未载入，其他书籍仍可使用；原文件保留。\n" + issues.prefix(8).map { "\($0.folder)：\($0.message)" }.joined(separator: "\n")
    }
    func objectTitle(_ id: String) -> String {
        let source = componentDataBook
        return source?.entities.first { $0.id == id }?.name ?? source?.events.first { $0.id == id }?.name ?? source?.documents.first { $0.id == id }?.title ?? id
    }
}

/// Read-only compatibility; only the explicit recovery action calls this.
enum LegacyServiceKeychain {
    static let service = "org.readingbook.provider"
    static func read(account: String = "api-key") throws -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?; let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = item as? Data, let text = String(data: data, encoding: .utf8) else { throw ReadingError.invalid("钥匙串读取失败（\(status)）。") }; return text
    }
}
