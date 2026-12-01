import ReadingCore
import SwiftUI

struct PDFReviewWork: Identifiable {
    enum Source: Equatable {
        case quote(PDFQuoteReviewTarget)
        case region(PDFScanRegion)

        var page: Int {
            switch self {
            case .quote(let target): target.page
            case .region(let region): region.page
            }
        }

        var originalText: String? {
            if case .quote(let target) = self { return target.evidence.quote }
            return nil
        }

        func matches(_ other: Self) -> Bool {
            if case .quote(let first) = self, case .quote(let second) = other { return first.proofID == second.proofID }
            return self == other
        }

        func matches(_ crop: PDFQuoteReviewCrop, in project: BookProject) -> Bool {
            switch self {
            case .quote(let target): target.bookID == project.id && target.sourceHash == project.sourceHash && crop.matches(target)
            case .region(let region): crop.matches(region, sourceHash: project.sourceHash)
            }
        }

        func saved(in project: BookProject) -> PDFSavedReview? {
            switch self {
            case .quote(let target): PDFQuoteReview.saved(proofID: target.proofID, in: project)
            case .region(let region): PDFQuoteReview.saved(region: region, in: project)
            }
        }
    }

    enum Phase {
        case working, stopping, ready(PDFSavedReview), stopped, failed(String)

        var isActive: Bool {
            switch self {
            case .working, .stopping: true
            default: false
            }
        }

        var title: String {
            switch self {
            case .working: "正在复核选区"
            case .stopping: "正在取消"
            case .ready: "读图复核完成"
            case .stopped: "读图复核已取消"
            case .failed: "读图复核未完成"
            }
        }

        var result: PDFSavedReview? {
            if case .ready(let result) = self { return result }
            return nil
        }
    }

    let id = UUID()
    let libraryRoot: URL
    let bookID: String
    let bookTitle: String
    let sourceHash: String
    let source: Source
    let crop: PDFQuoteReviewCrop
    var phase: Phase = .working

    var pageLabel: String { "PDF 第 \(source.page) 页" }

    func matches(_ other: Self) -> Bool {
        libraryRoot == other.libraryRoot && bookID == other.bookID && sourceHash == other.sourceHash && source.matches(other.source)
    }
}

/// A confirmed review runs independently of the sheet and the reader's current
/// page. The captured book and repository remain the destination for its result.
@MainActor final class PDFReviewActivity: ObservableObject {
    @Published private(set) var jobs: [PDFReviewWork] = []
    private var tasks: [UUID: Task<Void, Never>] = [:]

    var featured: PDFReviewWork? { jobs.first(where: { $0.phase.isActive }) ?? jobs.first }
    var workingCount: Int { jobs.count { $0.phase.isActive } }

    func start(_ work: PDFReviewWork, perform: @escaping @MainActor () async throws -> PDFSavedReview) {
        guard !jobs.contains(where: { $0.matches(work) && $0.phase.isActive }) else { return }
        jobs.removeAll { $0.matches(work) }
        jobs.insert(work, at: 0)
        tasks[work.id] = Task { [weak self] in
            let phase: PDFReviewWork.Phase
            do { phase = .ready(try await perform()) }
            catch is CancellationError { phase = .stopped }
            catch { phase = Task.isCancelled ? .stopped : .failed(error.localizedDescription) }
            self?.finish(work.id, phase: phase)
        }
    }

    func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), case .working = jobs[index].phase else { return }
        jobs[index].phase = .stopping
        tasks[id]?.cancel()
    }

    func remove(_ id: UUID) {
        jobs.removeAll { $0.id == id && !$0.phase.isActive }
    }

    func reset() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        jobs.removeAll()
    }

    private func finish(_ id: UUID, phase: PDFReviewWork.Phase) {
        tasks[id] = nil
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].phase = phase
        let old = Set(jobs.filter { !$0.phase.isActive }.dropFirst(6).map(\.id))
        jobs.removeAll { old.contains($0.id) }
    }
}

@MainActor extension AppStore {
    func startPDFReview(_ source: PDFReviewWork.Source, crop: PDFQuoteReviewCrop, bookID: String) throws {
        guard let project = books.first(where: { $0.id == bookID }), source.matches(crop, in: project) else {
            throw ReadingError.invalid("原书或选区已改变，请重新打开原页。")
        }
        guard providerReady else { throw ReadingError.invalid("请先连接支持读图的 AI 服务。") }
        let owner = repository, root = libraryRootURL, requests = sharedAIRequests, concurrency = aiConcurrencyLimit
        var configuration = settings
        configuration.transportSessionID = "readingbook-quote-review-" + bookID
        let key = apiKey
        let work = PDFReviewWork(libraryRoot: root, bookID: bookID, bookTitle: project.title, sourceHash: project.sourceHash,
                                 source: source, crop: crop)
        pdfReviewActivity.start(work) { [weak self] in
            try Task.checkCancellation()
            let current = try await owner.loadPDFReviewBook(bookID)
            guard source.matches(crop, in: current), self?.libraryRootURL == root,
                  self?.repository.publicationOwner == owner.publicationOwner else { throw CancellationError() }
            if let saved = source.saved(in: current) { return saved }
            let record = try await PDFQuoteReview.recognize(crop, settings: configuration, apiKey: key,
                                                            coordinator: requests, concurrency: concurrency)
            try Task.checkCancellation()
            guard self?.libraryRootURL == root, self?.repository.publicationOwner == owner.publicationOwner else { throw CancellationError() }
            let updated: BookProject
            switch source {
            case .quote(let target): updated = try await owner.savePDFQuoteReview(record, target: target)
            case .region(let region): updated = try await owner.savePDFScanReview(record, region: region, bookID: bookID)
            }
            guard self?.libraryRootURL == root, self?.repository.publicationOwner == owner.publicationOwner else { throw CancellationError() }
            self?.publish(updated)
            guard let saved = source.saved(in: updated) else {
                throw ReadingError.invalid("无法确认复核对应的原页。")
            }
            return saved
        }
    }

    func openPDFReviewOriginal(_ result: PDFSavedReview, work: PDFReviewWork) async {
        guard work.libraryRoot == libraryRootURL,
              let project = books.first(where: { $0.id == work.bookID && $0.sourceHash == work.sourceHash }) else { return }
        let request = WorkspacePDFScanReview(owner: WorkspacePickerOwner(store: self), project: project,
                                              content: .saved(result), knowledgeEntryID: nil)
        await openPDFReviewOriginal(result, from: request)
    }
}
