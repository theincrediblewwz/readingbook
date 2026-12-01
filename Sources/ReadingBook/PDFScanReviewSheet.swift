import SwiftUI
import ReadingCore

struct WorkspacePDFScanReview: Identifiable {
    enum Content: Sendable {
        case select(page: Int)
        case quote(PDFQuoteReviewTarget)
        case chapter(PDFChapterReviewTarget)
        case saved(PDFSavedReview)
    }

    let id = UUID()
    let owner: WorkspacePickerOwner
    let project: BookProject
    let content: Content
    let knowledgeEntryID: String?
    var returnsToQuery = false
    var comparisonFocus: KnowledgeReadingFocus? = nil

    var page: Int {
        switch content {
        case .select(let page): page
        case .quote(let target): target.page
        case .chapter(let target): target.page
        case .saved(let review): review.source.page
        }
    }
}

@MainActor extension AppStore {
    func openPDFChapterReview(_ target: PDFChapterReviewTarget, owner: WorkspacePickerOwner) async {
        guard owner.matches(self), !isQueryBusy, !editorDirty, let project = book else { return }
        let from = route
        do {
            let current = try await ensureBookChapterOutline(project: project)
            guard !Task.isCancelled, owner.matches(self), route == from else { return }
            guard current.originalBookOutline?.needsReview(target) == true,
                  let unit = current.units.first(where: { $0.page == target.page }) else {
                throw ReadingError.invalid("书签位置已更新，请重新打开章节范围。")
            }
            readingSourceMode = "original"
            navigateToEvidenceUnit(unit.id)
            pdfScanReviewRequest = .init(owner: owner, project: current, content: .chapter(target),
                                         knowledgeEntryID: nil, returnsToQuery: from == "query")
        } catch is CancellationError {} catch {
            if owner.matches(self), route == from { errorMessage = error.localizedDescription }
        }
    }

    func confirmPDFChapterReview(_ candidate: PDFChapterReviewCandidate, from request: WorkspacePDFScanReview) async throws {
        guard request.owner.matches(self), !editorDirty else { throw CancellationError() }
        let owner = repository
        let saved = try await owner.confirmPDFChapterStart(candidate, password: pdfPassword(for: request.project.id))
        guard request.owner.matches(self), repository.publicationOwner == owner.publicationOwner else { throw CancellationError() }
        _ = publish(saved)
        if case .chapter(let target) = request.content,
           let entry = saved.originalBookOutline?.effectiveEntries.first(where: { $0.id == target.id }),
           selectedUnit?.page == target.page {
            navigateToChapter(entry)
        }
        if request.returnsToQuery { commitWorkspaceRoute("query") }
    }

    func beginPDFScanReview(page: Int) {
        guard route == "reader", readingSourceMode == "original", let book,
              sourceFileURL?.pathExtension.lowercased() == "pdf",
              book.units.contains(where: { $0.page == page }) else { return }
        pdfScanReviewRequest = .init(owner: WorkspacePickerOwner(store: self), project: book,
                                     content: .select(page: page), knowledgeEntryID: nil)
    }

    func openPDFQuoteReview(_ url: URL) {
        guard let project = book, let target = PDFQuoteReview.resolve(url, in: project) else { return }
        openPDFQuoteReview(target, in: project)
    }

    var currentFocusedPDFQuoteReview: PDFQuoteReviewTarget? {
        guard route == "reader", readingSourceMode == "original", let target = focusedPDFQuoteReview,
              target.bookID == bookID, target.sourceHash == book?.sourceHash,
              let anchor = focusedReadingSourceAnchor, anchor.unitID == target.evidence.unitID,
              anchor.quote.utf8.elementsEqual(target.evidence.quote.utf8), selectedUnit?.page == target.page else { return nil }
        return target
    }

    func openFocusedPDFQuoteReview() {
        guard let focused = currentFocusedPDFQuoteReview, let project = book,
              let target = PDFQuoteReview.target(forSourceLink: focused.sourceLink, in: project) else { return }
        openPDFQuoteReview(target, in: project)
    }

    private func openPDFQuoteReview(_ target: PDFQuoteReviewTarget, in project: BookProject) {
        let saved = PDFQuoteReview.saved(proofID: target.proofID, in: project)
        pdfScanReviewRequest = .init(owner: WorkspacePickerOwner(store: self), project: project,
                                     content: saved.map(WorkspacePDFScanReview.Content.saved) ?? .quote(target),
                                     knowledgeEntryID: nil)
    }

    func openSavedPDFScanReview(_ url: URL, bookID: String) async {
        let owner = WorkspacePickerOwner(store: self), repository = self.repository
        let sourceRoute = route
        let presentingEntry = route == "knowledgeLibrary" ? selectedKnowledgeEntryID : nil
        do {
            let project = try await repository.loadPDFReviewBook(bookID)
            guard owner.matches(self), sourceRoute == route, !Task.isCancelled,
                  route != "knowledgeLibrary" || presentingEntry == selectedKnowledgeEntryID else { return }
            guard let review = PDFQuoteReview.saved(at: url, in: project) else {
                throw ReadingError.invalid("无法在原书中确认这份复核记录。")
            }
            pdfScanReviewRequest = .init(owner: owner, project: project, content: .saved(review),
                                         knowledgeEntryID: presentingEntry)
        } catch {
            if owner.matches(self), route == sourceRoute {
                errorMessage = "无法打开读图复核。请确认原书仍在当前书库。"
            }
        }
    }

    func loadPDFReviewMaterial<T: Sendable>(project: BookProject, owner: WorkspacePickerOwner,
                                           perform: @escaping @Sendable (URL, String?) throws -> T) async throws -> T {
        guard owner.matches(self) else { throw CancellationError() }
        let password = pdfPassword(for: project.id)
        let file = await repository.sourceURL(for: project)
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) { try perform(file, password) }
        let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        try Task.checkCancellation()
        guard owner.matches(self) else { throw CancellationError() }
        return result
    }

    func archivePDFReview(_ record: PDFQuoteReviewRecord, bookID: String, owner: WorkspacePickerOwner,
                          inBook: Bool, inKnowledge: Bool) async throws {
        guard owner.matches(self), !isSavingDocument, !storageState.working, !editorDirty else {
            throw ReadingError.invalid("请先保存当前编辑，再存入笔记或知识库。")
        }
        let repository = self.repository
        isSavingDocument = true
        defer {
            if self.repository.publicationOwner == repository.publicationOwner { isSavingDocument = false }
        }
        let result = try await repository.savePDFReviewToDestinations(bookID: bookID, sourceHash: record.sourceHash,
            proofID: record.proofID, inBook: inBook, inKnowledge: inKnowledge)
        guard libraryRootURL == owner.libraryRoot, self.repository.publicationOwner == repository.publicationOwner else { return }
        if let project = result.book { publish(project) }
        if let entry = result.knowledge {
            if route != "knowledgeLibrary" { selectedKnowledgeEntryID = entry.id }
            knowledgeRevision &+= 1
        }
    }

    func openPDFReviewOriginal(_ review: PDFSavedReview, from request: WorkspacePDFScanReview) async {
        guard request.owner.matches(self), !editorDirty else { return }
        let opening = request.id, id = request.project.id
        knowledgeSourceRequestID = opening
        defer { if knowledgeSourceRequestID == opening { knowledgeSourceRequestID = nil } }
        if bookID != id {
            guard canOpenBookForReading(id) else { errorMessage = "原书当前无法打开，请稍后再试。"; return }
            await selectBook(id, preferredRoute: "reader")
        }
        guard knowledgeSourceRequestID == opening, !Task.isCancelled, libraryRootURL == request.owner.libraryRoot,
              bookID == id, let book, book.sourceHash == review.record.sourceHash,
              !editorDirty, let current = PDFQuoteReview.saved(proofID: review.record.proofID, in: book) else { return }
        switch current.source {
        case .quote(_, let link, let evidence):
            if let owner = activeKnowledgeSourceOwner,
               let reference = KnowledgeSourceReference(url: link, parts: link.pathComponents.filter { $0 != "/" }) {
                // One navigation owns both the exact quote and its return path.
                await openKnowledgeSource(reference, from: owner, comparisonFocus: request.comparisonFocus)
                return
            }
            let query = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let anchor = Self.sourceAnchor(in: book, unitID: evidence.unitID, query: query) {
                followReadingEvidence(.anchor(anchor))
                focusedPDFQuoteReview = PDFQuoteReview.target(forSourceLink: link, in: book)
            } else {
                navigateToEvidenceUnit(evidence.unitID)
            }
        case .region(let region):
            guard let unit = book.units.first(where: { $0.page == region.page }) else { return }
            navigateToEvidenceUnit(unit.id)
            focusedPDFScanRegion = region
        }
        readingSourceMode = "original"
        if let entry = request.knowledgeEntryID, route == "reader" {
            let question = selectedUnit.flatMap { unit in
                unit.page == current.source.page ? KnowledgeReaderQuestion(focus: request.comparisonFocus,
                    book: book, unit: unit, anchor: nil) : nil
            }
            knowledgeEvidenceVisit = .init(root: libraryRootURL, entryID: entry, bookID: id, question: question)
        }
    }

    func useKnowledgePDFSource(_ source: KnowledgeFollowUpSource, insteadOf alternative: String?,
                               scan: KnowledgeFollowUpSource.SavedScan, from request: WorkspacePDFScanReview) async throws {
        guard let entry = request.knowledgeEntryID, request.owner.matches(self), activeKnowledgeSourceOwner?.articleID == entry,
              !isQueryBusy, !isSavingDocument, !storageState.working, !editorDirty,
              knowledgeFollowUp?.saving != true else { throw ReadingError.invalid("请等当前操作结束，再选用这处出处。") }
        let repository = self.repository
        let snapshot = try await repository.readKnowledge(entry)
        let scans = try await repository.knowledgeFollowUpScans(in: snapshot.markdown)
        guard scans.contains(where: { $0.id == scan.id }) else { throw ReadingError.invalid("这处裁图已变化，请从摘记重新打开。") }
        guard request.owner.matches(self), activeKnowledgeSourceOwner?.articleID == entry, !isQueryBusy,
              repository.publicationOwner == self.repository.publicationOwner else { throw CancellationError() }

        let owner = knowledgeFollowUp.flatMap { $0.isPresented ? $0.entryID : nil } ?? entry
        guard prepareKnowledgeFollowUpDraft(for: owner), let current = knowledgeFollowUp else {
            throw ReadingError.invalid("当前对照草稿尚未保存，请稍后再试。")
        }
        func choices(in draft: KnowledgeFollowUpState) throws -> [KnowledgeSourceChoice] {
            var chosen = draft.selections.filter { $0.sourceID != alternative }
            if !chosen.contains(where: { $0.sourceID == source.id }) {
                chosen.append(.init(entryID: entry, sourceID: source.id))
            }
            guard chosen.count <= KnowledgeFollowUp.maximumSources else {
                throw ReadingError.invalid("对照已选满 \(KnowledgeFollowUp.maximumSources) 处。可以先移除一处，再选用这段。")
            }
            return chosen
        }
        _ = try choices(in: current)

        if case .quotation(let citation) = source {
            _ = try await repository.addKnowledgeCitation(citation, to: entry)
            guard repository.publicationOwner == self.repository.publicationOwner else { throw CancellationError() }
            if !snapshot.entry.citations.contains(where: { $0.id == citation.id }) { knowledgeRevision &+= 1 }
        }
        guard activeKnowledgeSourceOwner?.articleID == entry, request.owner.matches(self), !isQueryBusy else { throw CancellationError() }
        guard let latestDraft = knowledgeFollowUp, latestDraft.entryID == owner else { throw CancellationError() }
        let latest = try choices(in: latestDraft)
        editKnowledgeFollowUp(for: owner) { draft in
            draft.isPresented = true
            draft.selections = latest
        }
    }
}

struct PDFScanReviewSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let request: WorkspacePDFScanReview
    let availableWidth: CGFloat
    let maximumPreviewHeight: CGFloat
    @ObservedObject var activity: PDFReviewActivity
    @State private var pageImage: NSImage?
    @State private var preview: NSImage?
    @State private var selection: PDFScanRegion?
    @State private var dragBounds: CGRect?
    @State private var crop: PDFQuoteReviewCrop?
    @State private var reviewed: PDFSavedReview?
    @State private var chapterCandidate: PDFChapterReviewCandidate?
    @State private var comparison: PDFSavedReviewComparison?
    @State private var layerAlreadySaved = false
    @State private var operation: Task<Void, Never>?
    @State private var loading = true
    @State private var failure: String?
    private var panelWidth: CGFloat {
        if comparesKnowledgeSources { return min(max(280, availableWidth - 64), 780) }
        return PDFReviewResultContent.width(for: saved?.record, available: availableWidth)
    }

    private var comparesKnowledgeSources: Bool { request.knowledgeEntryID != nil && saved != nil }

    private var saved: PDFSavedReview? {
        if case .saved(let record) = request.content { return record }
        return reviewed
    }

    private var chapter: PDFChapterReviewTarget? {
        if case .chapter(let target) = request.content { return target }
        return nil
    }

    private var chapterRecognition: PDFSavedReview? {
        guard let chapterCandidate, let book = store.book, book.id == request.project.id else { return nil }
        return PDFQuoteReview.saved(region: chapterCandidate.region, in: book)
    }

    private var chapterJob: PDFReviewWork? {
        guard let chapterCandidate else { return nil }
        return activity.jobs.first {
            $0.bookID == request.project.id && $0.libraryRoot == request.owner.libraryRoot
                && $0.sourceHash == request.project.sourceHash && $0.source == .region(chapterCandidate.region)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 9) {
                Label(chapter?.title ?? (comparesKnowledgeSources ? "对照 PDF 出处" : "读图复核"), systemImage: "viewfinder").font(.headline).lineLimit(2)
                Text("PDF 第 \(request.page) 页").foregroundStyle(.secondary)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }
                    .buttonStyle(ReadingQuietButtonStyle()).accessibilityLabel("关闭读图复核")
                    .accessibilityIdentifier("pdf-scan-review-close")
            }
            if let comparison, let saved, let preview, let scan = try? KnowledgeFollowUpSource.SavedScan(review: saved, book: request.project) {
                Text(request.project.title).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                PDFKnowledgeComparisonView(image: preview, review: saved.record, comparison: comparison,
                    layerAlreadySaved: layerAlreadySaved, width: panelWidth - 40, height: maximumPreviewHeight - 24,
                    isChoosing: operation != nil, useLayer: { citation in use(.quotation(citation), insteadOf: scan.id, scan: scan) },
                    useReview: { use(.scan(scan), insteadOf: comparison.citation?.id, scan: scan) })
            } else if let saved {
                PDFReviewResultContent(image: preview, record: saved.record, originalText: originalText,
                                       availableWidth: panelWidth - 40, heightLimit: maximumPreviewHeight - 24)
            }
            else if let result = chapterRecognition {
                PDFReviewResultContent(image: preview, record: result.record, originalText: nil,
                                       availableWidth: panelWidth - 40, heightLimit: min(250, maximumPreviewHeight - 90))
            }
            else if let preview { cropPreview(preview) }
            else if let pageImage, saved == nil { selectionSurface(pageImage) }
            else if loading, saved == nil {
                ProgressView("正在从原页读取图像…").controlSize(.small)
                    .frame(maxWidth: .infinity).frame(height: waitsForPage ? maximumPreviewHeight : 72)
            }
            if pageImage != nil, preview == nil {
                Text(chapter == nil ? "拖动框出需要复核的文字。" : "拖动框住章首第一行的开头。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let chapterCandidate {
                VStack(alignment: .leading, spacing: 4) {
                    Text("PDF 文字层").font(.caption).foregroundStyle(.secondary)
                    Text(chapterCandidate.originalText).font(.callout).textSelection(.enabled).lineLimit(4)
                }
                .accessibilityIdentifier("pdf-chapter-review-text")
            }
            if saved == nil, preview != nil, let originalText {
                DisclosureGroup("PDF 文字层") {
                    ScrollView {
                        Text(originalText).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight()
                    }.readingFittedHeight(minimum: 35, maximum: 126)
                }.font(.caption).foregroundStyle(.secondary)
            }
            if loading, saved != nil { ProgressView("正在从原页读取图像…").controlSize(.small) }
            if let failure { Text(failure).font(.callout).foregroundStyle(Palette.copper) }
            else if let job = chapterJob, case .failed(let message) = job.phase {
                Text(message).font(.callout).foregroundStyle(Palette.copper).lineLimit(3)
            }
            Divider()
            if chapter == nil { actions } else { chapterActions }
        }
        .padding(20)
        .frame(width: panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { geometry in ScanReviewSheetSize(contentSize: geometry.size) }
        }
        .presentationSizing(.fitted)
        .onExitCommand { dismiss() }
        .task { await loadImage() }
        .onDisappear { operation?.cancel() }
    }

    private var waitsForPage: Bool {
        switch request.content {
        case .select, .chapter: return true
        case .quote, .saved: return false
        }
    }

    private var originalText: String? {
        switch request.content {
        case .select, .chapter: return nil
        case .quote(let target): return target.evidence.quote
        case .saved(let review):
            if case .quote(_, _, let evidence) = review.source { return evidence.quote }
            return nil
        }
    }

    private var source: PDFReviewWork.Source? {
        if case .quote(let target) = request.content { return .quote(target) }
        return selection.map(PDFReviewWork.Source.region)
    }

    private func selectionSurface(_ image: NSImage) -> some View {
        let size = fitted(image, height: maximumPreviewHeight)
        return ZStack {
            Image(nsImage: image).resizable().interpolation(.high).accessibilityHidden(true)
            if let visible = dragBounds ?? selection?.normalizedBounds {
                Rectangle()
                    .fill(Palette.accent.opacity(0.13))
                    .overlay { Rectangle().strokeBorder(Palette.accent, lineWidth: 1.5) }
                    .frame(width: visible.width * size.width, height: visible.height * size.height)
                    .position(x: visible.midX * size.width, y: visible.midY * size.height)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay { Rectangle().strokeBorder(Palette.line.opacity(0.6)).allowsHitTesting(false) }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { movement in
            failure = nil
            dragBounds = normalizedDrag(movement, size: size)
        }.onEnded { movement in
            selection = PDFScanRegion(page: request.page, normalizedBounds: normalizedDrag(movement, size: size))
            dragBounds = nil
            if selection == nil { failure = "请框选一段文字，可避开页边和其他栏。" }
        })
        .allowsHitTesting(operation == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("扫描页选区")
        .accessibilityIdentifier("pdf-scan-review-selection")
        .frame(maxWidth: .infinity)
    }

    private func normalizedDrag(_ drag: DragGesture.Value, size: CGSize) -> CGRect {
        func clamp(_ value: CGFloat) -> CGFloat { min(1, max(0, value)) }
        let a = CGPoint(x: clamp(drag.startLocation.x / size.width), y: clamp(drag.startLocation.y / size.height))
        let b = CGPoint(x: clamp(drag.location.x / size.width), y: clamp(drag.location.y / size.height))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private func fitted(_ image: NSImage, height: CGFloat) -> CGSize {
        let scale = min((panelWidth - 40) / image.size.width, height / image.size.height)
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    private func cropPreview(_ image: NSImage) -> some View {
        let size = fitted(image, height: saved == nil ? min(400, maximumPreviewHeight) : min(260, maximumPreviewHeight))
        return Image(nsImage: image).resizable().interpolation(.high)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line.opacity(0.6)).allowsHitTesting(false) }
            .accessibilityLabel("扫描原文裁图")
            .accessibilityIdentifier("pdf-scan-review-crop")
            .frame(maxWidth: .infinity)
    }

    private var actions: some View {
        HStack(spacing: 13) {
            if saved == nil, case .quote(let target) = request.content {
                Button {
                    guard request.owner.matches(store) else { return }
                    dismiss()
                    Task { await store.openInternalURL(target.sourceLink) }
                } label: { Label("打开原页", systemImage: "arrow.up.right") }
                .buttonStyle(ReadingQuietButtonStyle()).accessibilityIdentifier("pdf-quote-review-original")
            }
            if let saved {
                Button {
                    dismiss()
                    Task { await store.openPDFReviewOriginal(saved, from: request) }
                } label: { Label("打开原页", systemImage: "book") }
                .buttonStyle(ReadingQuietButtonStyle()).disabled(operation != nil).accessibilityIdentifier("pdf-scan-review-original")
                Spacer()
                PDFReviewSaveMenu(review: saved, bookID: request.project.id, owner: request.owner) { dismiss() }
                    .disabled(operation != nil)
            } else if let operation {
                ProgressView().controlSize(.small)
                Spacer()
                Button("取消") { operation.cancel() }
            } else if let source, let crop, preview != nil {
                if waitsForPage {
                    Button("重新框选") { preview = nil; self.crop = nil; failure = nil }
                        .buttonStyle(ReadingQuietButtonStyle())
                }
                Spacer()
                Text(store.hasConfiguredModel ? "发送上方裁图" : "请先连接支持读图的 AI").font(.caption).foregroundStyle(.secondary)
                Button("后台复核") {
                    do {
                        guard request.owner.matches(store) else { return }
                        try store.startPDFReview(source, crop: crop, bookID: request.project.id)
                        dismiss()
                    } catch { failure = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent).disabled(!store.hasConfiguredModel)
                .accessibilityIdentifier(waitsForPage ? "pdf-scan-review-submit" : "pdf-quote-review-submit")
            } else if waitsForPage {
                Spacer()
                Button("预览选区") { if let selection { prepareSelection(selection) } }
                    .buttonStyle(.borderedProminent).disabled(selection == nil)
                    .accessibilityIdentifier("pdf-scan-review-preview")
            } else {
                Spacer()
            }
        }
    }

    private var chapterActions: some View {
        HStack(spacing: 8) {
            if let candidate = chapterCandidate {
                Button("换一行") { showChapterPage() }
                    .buttonStyle(ReadingQuietButtonStyle()).disabled(operation != nil)
                    .accessibilityIdentifier("pdf-chapter-review-pick-line")
                Spacer(minLength: 4)
                if chapterJob?.phase.isActive == true {
                    ProgressView().controlSize(.small).accessibilityLabel("AI 正在辨字")
                } else if chapterRecognition == nil, store.hasConfiguredModel {
                    Button("AI 辨字") {
                        do { try store.startPDFReview(.region(candidate.region), crop: candidate.crop, bookID: request.project.id); failure = nil }
                        catch { failure = error.localizedDescription }
                    }
                    .buttonStyle(ReadingQuietButtonStyle()).disabled(operation != nil)
                    .accessibilityIdentifier("pdf-chapter-review-model")
                }
                Button("用作章首") {
                    perform {
                        try await store.confirmPDFChapterReview(candidate, from: request)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent).disabled(operation != nil)
                .accessibilityIdentifier("pdf-chapter-review-confirm")
            } else if pageImage != nil {
                Spacer()
                Button("预览章首") { if let selection { prepareSelection(selection) } }
                    .buttonStyle(.borderedProminent).disabled(selection == nil || operation != nil)
                    .accessibilityIdentifier("pdf-chapter-review-preview")
            }
        }
    }

    private func loadImage() async {
        let project = request.project, content = request.content
        defer { loading = false }
        do {
            if let entryID = request.knowledgeEntryID, case .saved(let review) = content {
                let material = try await store.loadPDFReviewMaterial(project: project, owner: request.owner) { file, password in
                    try PDFQuoteReview.prepareSavedComparison(for: review, in: project, file: file, password: password)
                }
                if let citation = material.citation {
                    let saved = try await store.repository.knowledgeCitations(in: entryID, from: citation.bookID)
                    layerAlreadySaved = saved.contains { $0.id == citation.id }
                }
                try Task.checkCancellation()
                guard let image = NSImage(data: material.png), image.size.width > 0, image.size.height > 0 else {
                    throw ReadingError.invalid("无法显示原页图像。")
                }
                preview = image
                comparison = material
                return
            }
            if let chapter {
                let material = try await store.loadPDFReviewMaterial(project: project, owner: request.owner) { file, password in
                    try BookChapterRuntime.preparePDFChapterReview(chapter, in: project, file: file, password: password)
                }
                try showChapterMaterial(material)
                return
            }
            let material: (Data, PDFQuoteReviewCrop?) = try await store.loadPDFReviewMaterial(project: project, owner: request.owner) { file, password in
                switch content {
                case .select(let page): return (try PDFQuoteReview.preparePagePreview(page, in: project, file: file, password: password), nil)
                case .quote(let target):
                    let crop = try PDFQuoteReview.prepareCrop(for: target, in: project, file: file, password: password)
                    return (crop.png, crop)
                case .saved(let review): return (try PDFQuoteReview.prepareSavedImage(for: review, in: project, file: file, password: password), nil)
                case .chapter: throw CancellationError()
                }
            }
            guard let image = NSImage(data: material.0), image.size.width > 0, image.size.height > 0 else {
                throw ReadingError.invalid("无法显示原页图像。")
            }
            crop = material.1
            if case .select = content { pageImage = image } else { preview = image }
        } catch is CancellationError {} catch { failure = error.localizedDescription }
    }

    private func use(_ source: KnowledgeFollowUpSource, insteadOf alternative: String?, scan: KnowledgeFollowUpSource.SavedScan) {
        perform {
            try await store.useKnowledgePDFSource(source, insteadOf: alternative, scan: scan, from: request)
            dismiss()
        }
    }

    private func prepareSelection(_ region: PDFScanRegion) {
        let project = request.project
        perform {
            if let chapter {
                let material = try await store.loadPDFReviewMaterial(project: project, owner: request.owner) { file, password in
                    try BookChapterRuntime.preparePDFChapterReview(chapter, in: project, file: file, password: password, selection: region)
                }
                try showChapterMaterial(material)
                return
            }
            let prepared = try await store.loadPDFReviewMaterial(project: project, owner: request.owner) { file, password in
                try PDFQuoteReview.prepareRegionCrop(region, in: project, file: file, password: password)
            }
            guard let image = NSImage(data: prepared.png), image.size.width > 0, image.size.height > 0 else {
                throw ReadingError.invalid("无法显示选区图像。")
            }
            crop = prepared
            preview = image
            reviewed = store.book.flatMap { PDFQuoteReview.saved(region: region, in: $0) }
        }
    }

    private func showChapterPage() {
        let project = request.project, page = request.page
        perform {
            let image = try await store.loadPDFReviewMaterial(project: project, owner: request.owner) { file, password in
                try PDFQuoteReview.preparePagePreview(page, in: project, file: file, password: password)
            }
            try showChapterMaterial(.page(image))
            selection = nil
        }
    }

    private func showChapterMaterial(_ material: PDFChapterReviewMaterial) throws {
        let png: Data
        switch material {
        case .page(let data): png = data
        case .candidate(let candidate): png = candidate.crop.png
        }
        guard let image = NSImage(data: png), image.size.width > 0, image.size.height > 0 else {
            throw ReadingError.invalid("无法显示原页图像。")
        }
        switch material {
        case .page:
            chapterCandidate = nil; preview = nil; pageImage = image
        case .candidate(let candidate):
            chapterCandidate = candidate; preview = image
        }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        failure = nil
        operation = Task {
            defer { operation = nil }
            do { try await work() }
            catch is CancellationError {}
            catch { failure = error.localizedDescription }
        }
    }
}

/// A macOS sheet can retain the size from before an asynchronously loaded
/// page arrived. Keep the native sheet in sync with the measured SwiftUI body.
private struct ScanReviewSheetSize: NSViewRepresentable {
    let contentSize: CGSize

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let target = CGSize(width: ceil(contentSize.width), height: ceil(contentSize.height))
        guard target.width > 0, target.height > 0 else { return }
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window, let parent = window.sheetParent,
                  target.height <= parent.frame.height else { return }
            let size = window.contentRect(forFrameRect: window.frame).size
            if abs(size.width - target.width) > 1 || abs(size.height - target.height) > 1 {
                window.setContentSize(target)
            }
        }
    }
}

struct PDFReviewSaveMenu: View {
    @EnvironmentObject private var store: AppStore
    let review: PDFSavedReview
    let bookID: String
    let owner: WorkspacePickerOwner
    let close: () -> Void
    @State private var saving = false
    @State private var outcome: String?
    @State private var failed = false

    var body: some View {
        HStack(spacing: 8) {
            if let outcome {
                Text(outcome).font(.caption).foregroundStyle(failed ? Palette.copper : Color.secondary)
                    .accessibilityIdentifier("pdf-scan-review-save-outcome")
            }
            Menu("保存复核…") {
                Button("本书笔记") { save(inBook: true, inKnowledge: false, message: "已存到本书笔记") }
                Button("跨书知识库") { save(inBook: false, inKnowledge: true, message: "已存到跨书知识库") }
                Button("同时保存到两处") { save(inBook: true, inKnowledge: true, message: "已保存到两处") }
                Divider()
                Button("加入已有摘记…") {
                    do {
                        try store.selectKnowledgeScan(review, bookID: bookID, owner: owner)
                        if store.route == "knowledgeLibrary" { close() }
                    } catch {
                        failed = true; outcome = error.localizedDescription
                    }
                }.accessibilityIdentifier("pdf-scan-review-attach")
            }.fixedSize().disabled(saving).accessibilityIdentifier("pdf-scan-review-save")
        }
    }

    private func save(inBook: Bool, inKnowledge: Bool, message: String) {
        guard !saving else { return }
        saving = true
        outcome = nil
        Task {
            defer { saving = false }
            do {
                try await store.archivePDFReview(review.record, bookID: bookID, owner: owner, inBook: inBook, inKnowledge: inKnowledge)
                failed = false; outcome = message
            } catch {
                failed = true; outcome = error.localizedDescription
            }
        }
    }
}
