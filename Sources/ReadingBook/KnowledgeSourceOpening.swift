import AppKit
import ReadingCore
import SwiftUI

struct KnowledgeSourceOwner: Equatable {
    let root: URL
    var articleID: String?
    var noteID: String?
    var notePresentation: UUID?
    var sharedEntryID: String?
    var entryID: String? { articleID ?? sharedEntryID }
}

enum KnowledgeSourceReference {
    enum LinkKind: String { case unit, scan = "scan-review", quote = "quote-review" }

    case citation(KnowledgeCitation, sourceLink: URL? = nil)
    case link(URL, bookID: String, kind: LinkKind, key: String)

    init?(url: URL, parts: [String]) {
        guard url.host == "book", parts.count == 3, let kind = LinkKind(rawValue: parts[1]) else { return nil }
        self = .link(url, bookID: parts[0], kind: kind, key: parts[2])
    }

    var bookID: String {
        switch self {
        case .citation(let citation, _): return citation.bookID
        case .link(_, let id, _, _): return id
        }
    }

    var scanEdition: String? {
        if case .link(let url, _, .scan, _) = self { return PDFQuoteReview.citationEdition(url) }
        return nil
    }

    func storedCitation(in citations: [KnowledgeCitation]) -> KnowledgeCitation? {
        switch self {
        case .citation(let citation, _): return citation
        case .link(let url, _, .unit, let key):
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let quote = query.first(where: { $0.name == "quote" })?.value
            let anchor = query.first(where: { $0.name == "anchor" })?.value
            return citations.first { item in
                item.unitID == key && quote.map { item.quote.utf8.elementsEqual($0.utf8) } != false
                    && anchor.map { item.anchor?.id == $0 } != false
            }
        case .link: return nil
        }
    }
}

struct KnowledgeSourceCopy {
    let bookID: String
    let title: String
}

private enum KnowledgeSourceDestination {
    case original(SourceUnit, SourceAnchor?, PDFQuoteReviewTarget?)
    case review(WorkspacePDFScanReview.Content)
}

private extension KnowledgeSourceProblem {
    var canTryCopy: Bool {
        self == .notInLibrary || self == .missingFile || self == .editionChanged || self == .positionChanged
    }
}

struct KnowledgeSourceNotice: Identifiable {
    let id = UUID()
    let owner: KnowledgeSourceOwner
    let reference: KnowledgeSourceReference
    let expectedSourceHash: String?
    let title: String
    let problem: KnowledgeSourceProblem
    var copy: KnowledgeSourceCopy?
    var recoveryDetail: String?

    var detail: String {
        if let recoveryDetail { return recoveryDetail }
        let reason = problem == .editionChanged ? "当前文件与摘记引用的版本不同。" : problem.errorDescription ?? "暂时无法打开这处原文。"
        if let copy { return reason + " 可用同版副本「\(copy.title)」查看。" }
        if problem == .editionChanged { return reason + " 可以从原书库或备份找回引用的版本。" }
        return reason
    }
}

@MainActor extension AppStore {
    var activeKnowledgeSourceOwner: KnowledgeSourceOwner? {
        if isNotesForeground, let book, let id = selectedDocumentID,
           let document = book.activeDocuments.first(where: { $0.id == id }) {
            return .init(root: libraryRootURL, noteID: id, notePresentation: notesPresentation?.id, sharedEntryID: document.sharedKnowledgeID)
        }
        guard route == "knowledgeLibrary", !hasWorkspaceAuxiliary, let id = selectedKnowledgeEntryID else { return nil }
        return .init(root: libraryRootURL, articleID: id)
    }

    var currentKnowledgeSourceNotice: KnowledgeSourceNotice? {
        guard let notice = knowledgeSourceNotice, notice.owner == activeKnowledgeSourceOwner else { return nil }
        return notice
    }

    func openKnowledgeSource(_ reference: KnowledgeSourceReference, from owner: KnowledgeSourceOwner, pageOnly: Bool = false, copyID: String? = nil,
                             comparisonFocus: KnowledgeReadingFocus? = nil) async {
        guard owner == activeKnowledgeSourceOwner else { return }
        guard !isSavingDocument, !storageState.working, !editorDirty else {
            errorMessage = "请先保存当前笔记，再打开原文。"; return
        }
        let comparisonEntry = comparisonFocus.flatMap { focus in
            knowledgeFollowUp?.selectedTurn?.id == focus.turnID ? knowledgeFollowUp?.entryID : nil
        }
        guard comparisonFocus == nil || comparisonEntry != nil else { return }
        let request = UUID(), repository = repository
        knowledgeSourceRequestID = request
        defer { if knowledgeSourceRequestID == request { knowledgeSourceRequestID = nil } }
        var expectedHash: String?
        var stored: KnowledgeCitation?
        var originalProblem: KnowledgeSourceProblem?
        var title = books.first(where: { $0.id == reference.bookID })?.title ?? "原文出处"
        do {
            let citations = if let entryID = owner.entryID {
                (try? await repository.knowledgeCitations(in: entryID, from: reference.bookID)) ?? []
            } else { [KnowledgeCitation]() }
            stored = reference.storedCitation(in: citations)
            let versions = Set(citations.map(\.sourceHash))
            expectedHash = reference.scanEdition ?? stored?.sourceHash ?? (versions.count == 1 ? versions.first : nil)
            if let stored { title = stored.bookTitle + " · " + stored.locator }
            else if let bookTitle = citations.first?.bookTitle { title = bookTitle }
            let opened: (BookProject, KnowledgeSourceDestination)
            do {
                let original = try await repository.verifiedKnowledgeBook(reference.bookID, expectedSourceHash: expectedHash)
                opened = (original, try knowledgeDestination(reference, stored: stored, book: original, pageOnly: pageOnly))
            } catch let problem as KnowledgeSourceProblem where problem.canTryCopy && copyID != nil {
                originalProblem = problem
                guard let expectedHash, let copyID, copyID != reference.bookID else { throw problem }
                let copy = try await repository.verifiedKnowledgeBook(copyID, expectedSourceHash: expectedHash)
                opened = (copy, try knowledgeDestination(reference, stored: stored, book: copy))
            }
            guard owner == activeKnowledgeSourceOwner, knowledgeSourceRequestID == request, !Task.isCancelled else { return }
            if let focus = comparisonFocus, knowledgeFollowUp?.selectedTurn?.id != focus.turnID { return }
            let (project, destination) = opened
            guard case .original(let unit, let anchor, let quoteReview) = destination else {
                if case .review(let content) = destination { showKnowledgeReview(content, project: project, returnEntry: comparisonEntry ?? owner.articleID, focus: comparisonFocus) }
                return
            }
            guard canOpenBookForReading(project.id) else { throw ReadingError.invalid("请等当前任务结束，再打开原文。") }
            let loaded = books.first(where: { $0.id == project.id })
            if loaded?.sourceHash != project.sourceHash || loaded?.units.first(where: { $0.id == unit.id }) != unit { publish(project) }
            if bookID != project.id || sourceFileURL == nil { await selectBook(project.id, preferredRoute: "reader") }
            guard libraryRootURL == owner.root, knowledgeSourceRequestID == request, bookID == project.id,
                  let current = book, current.sourceHash == project.sourceHash, !Task.isCancelled else { return }
            guard !editorDirty else { throw ReadingError.invalid("请先保存原书里未完成的笔记。") }
            if let anchor { followReadingEvidence(.anchor(anchor)) }
            else { navigateToEvidenceUnit(unit.id) }
            readingSourceMode = "original"
            focusedPDFQuoteReview = quoteReview
            let linkedEntry = switch reference {
                case .citation: owner.entryID
                case .link: owner.articleID
            }
            if let returnEntry = comparisonEntry ?? linkedEntry {
                knowledgeEvidenceVisit = .init(root: owner.root, entryID: returnEntry, bookID: project.id,
                    question: KnowledgeReaderQuestion(focus: comparisonFocus, book: project, unit: unit, anchor: anchor))
            }
            knowledgeSourceNotice = nil
        } catch {
            guard owner == activeKnowledgeSourceOwner, knowledgeSourceRequestID == request, !Task.isCancelled else { return }
            let problem = originalProblem ?? (error as? KnowledgeSourceProblem) ?? .unreadable
            var copy: KnowledgeSourceCopy?
            var recovery = error is ReadingError ? error.localizedDescription : nil
            if let expectedHash, problem.canTryCopy, !pageOnly {
                let candidates = books.filter { $0.id != reference.bookID && $0.sourceHash == expectedHash }
                var foundEdition = false
                for candidate in candidates {
                    guard owner == activeKnowledgeSourceOwner, knowledgeSourceRequestID == request, !Task.isCancelled else { return }
                    if let book = try? await repository.verifiedKnowledgeBook(candidate.id, expectedSourceHash: expectedHash) {
                        foundEdition = true
                        if (try? knowledgeDestination(reference, stored: stored, book: book)) != nil {
                            copy = .init(bookID: book.id, title: book.title)
                            break
                        }
                    }
                }
                if copy == nil && foundEdition {
                    recovery = "找到了同版文件。这处引文或裁图的位置仍需原书项目，或从完整备份恢复。"
                } else if copy == nil && copyID != nil {
                    recovery = "这个副本现在打不开，可以重新检查书库或从备份找回原书。"
                }
            }
            guard owner == activeKnowledgeSourceOwner, knowledgeSourceRequestID == request, !Task.isCancelled else { return }
            knowledgeSourceNotice = .init(owner: owner, reference: reference, expectedSourceHash: expectedHash,
                title: title, problem: problem, copy: copy, recoveryDetail: recovery)
        }
    }

    private func knowledgeDestination(_ reference: KnowledgeSourceReference, stored: KnowledgeCitation?, book: BookProject,
                                      pageOnly: Bool = false) throws -> KnowledgeSourceDestination {
        let isCopy = book.id != reference.bookID
        let unitID: String?
        var anchor: SourceAnchor?
        var quoteReview: PDFQuoteReviewTarget?
        switch reference {
        case .citation(let citation, let sourceLink):
            unitID = citation.unitID
            if !pageOnly {
                _ = try citation.resolve(inSameEdition: book)
                anchor = citation.anchor
                if let sourceLink {
                    if anchor == nil {
                        let query = URLComponents(url: sourceLink, resolvingAgainstBaseURL: false)?.queryItems ?? []
                        guard let exact = Self.sourceAnchor(in: book, unitID: citation.unitID, query: query) else {
                            throw KnowledgeSourceProblem.positionChanged
                        }
                        anchor = exact
                    }
                    quoteReview = PDFQuoteReview.target(forSourceLink: sourceLink, in: book)
                }
            }
        case .link(let url, _, .unit, let key):
            unitID = key
            if !pageOnly {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                if let stored, isCopy || query.contains(where: { $0.name == "quote" }) {
                    _ = try stored.resolve(inSameEdition: book)
                }
                if query.contains(where: { $0.name == "quote" || $0.name == "anchor" }) {
                    guard let exact = Self.sourceAnchor(in: book, unitID: key, query: query) else { throw KnowledgeSourceProblem.positionChanged }
                    anchor = exact
                    quoteReview = PDFQuoteReview.target(forSourceLink: url, in: book)
                } else if isCopy && stored == nil { throw KnowledgeSourceProblem.positionChanged }
            }
        case .link(let url, _, let kind, let key):
            if !pageOnly {
                guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw KnowledgeSourceProblem.positionChanged }
                parts.path = "/\(book.id)/\(kind.rawValue)/\(key)"
                guard let local = parts.url else { throw KnowledgeSourceProblem.positionChanged }
                if kind == .scan, let review = PDFQuoteReview.saved(at: local, in: book) { return .review(.saved(review)) }
                if kind == .quote, let target = PDFQuoteReview.resolve(local, in: book) {
                    return .review(PDFQuoteReview.saved(proofID: target.proofID, in: book).map(WorkspacePDFScanReview.Content.saved) ?? .quote(target))
                }
                throw KnowledgeSourceProblem.positionChanged
            }
            unitID = nil
        }
        guard let unit = book.units.first(where: { $0.id == unitID }) ?? (pageOnly ? book.units.first : nil) else {
            throw KnowledgeSourceProblem.positionChanged
        }
        return .original(unit, anchor, quoteReview)
    }

    func openKnowledgeCopy(_ notice: KnowledgeSourceNotice) async {
        guard currentKnowledgeSourceNotice?.id == notice.id, let copy = notice.copy else { return }
        await openKnowledgeSource(notice.reference, from: notice.owner, copyID: copy.bookID)
    }

    private func showKnowledgeReview(_ content: WorkspacePDFScanReview.Content, project: BookProject, returnEntry: String?, focus: KnowledgeReadingFocus?) {
        pdfScanReviewRequest = .init(owner: WorkspacePickerOwner(store: self), project: project,
            content: content, knowledgeEntryID: returnEntry, comparisonFocus: focus)
        knowledgeSourceNotice = nil
    }

    func chooseKnowledgeOriginal(for notice: KnowledgeSourceNotice) async {
        guard currentKnowledgeSourceNotice?.id == notice.id else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.prompt = "找回原书"
        picker.message = "选择摘记引用的原书版本。"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        await restoreKnowledgeOriginal(for: notice, from: url)
    }

    func restoreKnowledgeOriginal(for notice: KnowledgeSourceNotice, from file: URL) async {
        guard currentKnowledgeSourceNotice?.id == notice.id, notice.problem == .missingFile, !isBusy else { return }
        do {
            let book = try await repository.restoreKnowledgeOriginal(notice.reference.bookID, expectedSourceHash: notice.expectedSourceHash, from: file)
            guard currentKnowledgeSourceNotice?.id == notice.id else { return }
            publish(book)
            await openKnowledgeSource(notice.reference, from: notice.owner)
        } catch {
            guard currentKnowledgeSourceNotice?.id == notice.id else { return }
            var failure = notice
            failure.recoveryDetail = (error as? KnowledgeSourceProblem) == .editionChanged
                ? "选中的文件与摘记引用的版本不同。请选择引用的那一版。" : "没能找回原书。可以换一个文件再试。"
            knowledgeSourceNotice = failure
        }
    }

    func recoverKnowledgeSource(_ notice: KnowledgeSourceNotice) async {
        guard currentKnowledgeSourceNotice?.id == notice.id else { return }
        switch notice.problem {
        case .notInLibrary: requestedWorkspaceRoute = "preferences"
        case .archived: presentWorkspaceAuxiliary(.trash)
        case .missingFile: await chooseKnowledgeOriginal(for: notice)
        case .positionChanged: await openKnowledgeSource(notice.reference, from: notice.owner, pageOnly: true)
        case .editionChanged:
            if let path = try? await repository.knowledgeOriginalLocation(notice.reference.bookID),
               currentKnowledgeSourceNotice?.id == notice.id { NSWorkspace.shared.activateFileViewerSelecting([path]) }
        case .removed:
            guard !isBusy else { return }
            do {
                let book = try await repository.rejoinBook(id: notice.reference.bookID)
                guard currentKnowledgeSourceNotice?.id == notice.id else { return }
                publish(book); removedBooks.removeAll { $0.id == book.id }
                await openKnowledgeSource(notice.reference, from: notice.owner)
            } catch {
                await openKnowledgeSource(notice.reference, from: notice.owner)
            }
        case .unreadable: await openKnowledgeSource(notice.reference, from: notice.owner)
        }
    }
}

struct KnowledgeSourceNoticeView: View {
    @EnvironmentObject private var store: AppStore
    let notice: KnowledgeSourceNotice
    @State private var checking = false

    private var action: String? {
        switch notice.problem {
        case .missingFile: return "选择原书文件…"
        case .notInLibrary: return "书库与备份"
        case .removed: return "重新加入书库"
        case .archived: return "查看回收站"
        case .editionChanged: return "查看文件位置"
        case .positionChanged: return "打开原书"
        case .unreadable: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                Label(notice.title, systemImage: "book.closed").font(.callout.weight(.semibold)).foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button { store.knowledgeSourceNotice = nil } label: { Image(systemName: "xmark").frame(width: 24, height: 20) }
                    .buttonStyle(ReadingQuietButtonStyle()).accessibilityLabel("关闭出处提示")
            }
            Text(notice.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if notice.copy != nil {
                    Button("用同版副本打开") { run { await store.openKnowledgeCopy(notice) } }
                        .buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
                        .accessibilityIdentifier("knowledge-source-open-copy")
                }
                if let action {
                    Button(action) { run { await store.recoverKnowledgeSource(notice) } }
                        .buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
                        .accessibilityIdentifier("knowledge-source-recover")
                }
                Button("再试一次") { run { await store.openKnowledgeSource(notice.reference, from: notice.owner) } }
                    .buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(.secondary)
                    .accessibilityIdentifier("knowledge-source-retry")
            }.font(.caption.weight(.medium)).disabled(checking)
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.accent.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .contain).accessibilityIdentifier("knowledge-source-notice")
    }

    private func run(_ operation: @escaping @MainActor () async -> Void) {
        checking = true
        Task { defer { checking = false }; await operation() }
    }
}
