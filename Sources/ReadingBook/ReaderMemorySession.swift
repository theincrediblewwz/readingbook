import Foundation
import ReadingCore
import SwiftUI

struct ReaderMemorySelection: Sendable {
    let sceneID: UUID?
    let enabled: Bool
}

@MainActor final class ReaderMemorySession: ObservableObject {
    @Published private(set) var state = ReaderMemoryState()
    @Published var reviewingTitle: String?
    @Published var message: String?
    @Published var error: String?
    @Published var checkingConflictsIn: UUID?
    @Published var conflictErrors: [UUID: String] = [:]
    var task: Task<Void, Never>?
    var conflictTask: Task<Void, Never>?
    var conflictJobID: UUID?
    var jobID: UUID?
    var automaticJob = false
    var failedAutomaticBooks = Set<String>()

    func accept(_ next: ReaderMemoryState) {
        if next.revision >= state.revision { state = next }
    }

    func reset() {
        task?.cancel()
        conflictTask?.cancel(); conflictTask = nil; conflictJobID = nil
        checkingConflictsIn = nil; conflictErrors = [:]
        task = nil; jobID = nil; automaticJob = false
        failedAutomaticBooks.removeAll()
        state = .init(); reviewingTitle = nil; message = nil; error = nil
    }
}

extension AppStore {
    var readerMemorySelection: ReaderMemorySelection {
        .init(sceneID: readerMemorySceneID, enabled: !readerMemorySkipNextQuestion)
    }

    func restoreReaderMemorySelectionForRetry() {
        guard let selection = queryRetryReaderMemory else { return }
        readerMemorySceneID = selection.sceneID
        readerMemorySkipNextQuestion = !selection.enabled
    }

    func refreshReaderMemory() async {
        let owner = repository
        let root = libraryRootURL
        do {
            let state = try await owner.readerMemory()
            guard !Task.isCancelled, libraryRootURL == root, repository.publicationOwner == owner.publicationOwner else { return }
            readingMemory.accept(state)
        } catch {
            if !Task.isCancelled, libraryRootURL == root, repository.publicationOwner == owner.publicationOwner {
                readingMemory.error = error.localizedDescription
            }
        }
    }

    func setReaderMemoryAutomaticReview(_ enabled: Bool) async throws {
        try await updateReaderMemory { try await $0.setReaderMemoryAutomaticReview(enabled) }
        if enabled { readingMemory.failedAutomaticBooks.removeAll() }
        if !enabled, readingMemory.automaticJob { readingMemory.task?.cancel() }
    }

    func reviewReaderMemoryConflicts(sceneID: UUID) {
        let session = readingMemory
        guard providerReady, session.conflictTask == nil, !storageState.working else { return }
        let owner = repository, root = libraryRootURL, coordinator = sharedAIRequests
        let settings = settings, key = apiKey, concurrency = aiConcurrencyLimit
        let job = UUID()
        session.conflictJobID = job; session.checkingConflictsIn = sceneID; session.conflictErrors[sceneID] = nil
        session.conflictTask = Task { [weak self, weak session] in
            guard let session else { return }
            defer {
                if session.conflictJobID == job {
                    session.conflictTask = nil; session.checkingConflictsIn = nil; session.conflictJobID = nil
                }
            }
            @MainActor func isCurrent() -> Bool {
                self?.libraryRootURL == root && self?.repository.publicationOwner == owner.publicationOwner
                    && session.conflictJobID == job
            }
            do {
                guard let plan = try await owner.prepareReaderMemoryConflictReview(sceneID: sceneID), isCurrent() else { return }
                let reader = AIReader(coordinator: coordinator, lane: .background)
                let run = try await coordinator.beginManagedRun(settings: settings, maximumConcurrency: concurrency, independentBudget: true)
                defer {
                    run.finish()
                    Task { await coordinator.endRun(run) }
                }
                await reader.setRequestRun(run)
                let conflicts = try await reader.reviewReaderMemoryConflicts(plan, settings: settings, apiKey: key)
                try Task.checkCancellation()
                guard isCurrent(), self?.storageState.working == false else { return }
                let updated = try await owner.recordReaderMemoryConflicts(conflicts, for: plan)
                if isCurrent() { session.accept(updated) }
            } catch {
                if !Task.isCancelled, isCurrent() { session.conflictErrors[sceneID] = error.localizedDescription }
            }
        }
    }

    func updateReaderMemory(_ change: (LibraryRepository) async throws -> ReaderMemoryState) async throws {
        let owner = repository
        let root = libraryRootURL
        guard !storageState.working else { throw ReadingError.invalid("请等待书库操作完成。") }
        let result = try await change(owner)
        guard libraryRootURL == root, repository.publicationOwner == owner.publicationOwner else { throw CancellationError() }
        readingMemory.error = nil
        readingMemory.accept(result)
    }

    func reviewReaderMemory(bookID: String? = nil, automatic: Bool = false) {
        let session = readingMemory
        let target = bookID.flatMap { id in books.first(where: { $0.id == id }) } ?? book
        guard let target, bookID == nil || bookID == target.id, providerReady, session.task == nil, !storageState.working else { return }
        guard automatic ? session.state.automaticReview && !session.failedAutomaticBooks.contains(target.id) : !isBusy else { return }
        let owner = repository
        let root = libraryRootURL
        let coordinator = sharedAIRequests
        let concurrency = aiConcurrencyLimit
        let service = settings
        let key = apiKey
        let id = UUID()
        session.jobID = id
        session.automaticJob = automatic
        if !automatic { session.error = nil; session.message = nil }
        session.task = Task { [weak self, weak session] in
            guard let session else { return }
            defer {
                if session.jobID == id {
                    session.task = nil; session.jobID = nil; session.reviewingTitle = nil; session.automaticJob = false
                }
            }
            @MainActor func isCurrent() -> Bool {
                self?.libraryRootURL == root && self?.repository.publicationOwner == owner.publicationOwner && session.jobID == id
            }
            do {
                guard let review = try await owner.prepareReaderMemoryReview(bookID: target.id, automatic: automatic) else {
                    if !automatic, isCurrent() { session.message = "这本书暂时没有新完成的对话可回顾。" }
                    return
                }
                try Task.checkCancellation()
                guard isCurrent() else { return }
                session.reviewingTitle = target.title
                let reader = AIReader(coordinator: coordinator, lane: .background)
                let run = try await coordinator.beginManagedRun(settings: service, maximumConcurrency: concurrency,
                                                                independentBudget: true)
                defer {
                    run.finish()
                    Task { await coordinator.endRun(run) }
                }
                await reader.setRequestRun(run)
                let response = try await reader.reviewReaderMemory(review, settings: service, apiKey: key)
                try Task.checkCancellation()
                guard isCurrent(), self?.storageState.working == false else { return }
                let updated = try await owner.recordReaderMemoryReview(response, for: review)
                guard isCurrent() else { return }
                session.accept(updated)
                session.failedAutomaticBooks.remove(target.id)
                session.error = nil
                if let receipt = updated.latestReview {
                    session.message = "已回顾 \(receipt.reviewedTurns) 轮对话，新增 \(receipt.addedCandidates) 条准记忆。"
                }
            } catch is CancellationError {
                if !automatic, isCurrent() { session.message = "回顾已停止，可以从原位置重试。" }
            } catch {
                if !Task.isCancelled, isCurrent() {
                    if automatic { session.failedAutomaticBooks.insert(target.id) }
                    session.error = error.localizedDescription
                }
            }
        }
    }

    func openReaderMemorySource(_ source: ReaderMemorySource) async {
        if !(await openReaderMemoryOrigin(bookID: source.bookID, messageID: source.messageID, quote: source.quote)) {
            readingMemory.error = "原对话暂时不可用，可以查看保留的读者原话。"; return
        }
    }

    func openReaderMemoryOrigin(bookID: String, messageID: String, quote: String? = nil) async -> Bool {
        guard books.first(where: { $0.id == bookID })?.chats.contains(where: { message in
            message.id == messageID && message.role == "user"
                && (quote.map { message.content.range(of: $0, options: .literal) != nil } ?? true)
        }) == true else { return false }
        var url = URLComponents()
        url.scheme = "readingbook"; url.host = "book"; url.path = "/\(bookID)/message/\(messageID)"
        guard let target = url.url else { return false }
        await openInternalURL(target)
        return true
    }
}
