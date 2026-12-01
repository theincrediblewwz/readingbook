import Foundation
import ReadingCore

struct BackgroundWorkbenchMilestones: Equatable {
    var firstReady: TimeInterval?
    var stagesSaved: TimeInterval?
    private(set) var dateReview: AICalendarReviewProgress?
    private var reviewingSince: TimeInterval?
    private var reviewedSeconds: TimeInterval = 0

    mutating func updateDateReview(_ update: AICalendarReviewProgress, at time: TimeInterval) {
        dateReview = update
        if update == .started {
            if reviewingSince == nil { reviewingSince = time }
        } else if let since = reviewingSince {
            reviewedSeconds += max(0, time - since)
            reviewingSince = nil
        }
    }

    func dateReviewSeconds(at time: TimeInterval) -> TimeInterval {
        reviewedSeconds + (reviewingSince.map { max(0, time - $0) } ?? 0)
    }
}

struct BackgroundWorkbenchResult: Equatable {
    let viewID: String
    let title: String
    let parts: [String]
    let snapshot: ReadingQuerySnapshot
    let context: ReadingContext?
    var openingSeconds: TimeInterval?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.viewID == rhs.viewID && lhs.title == rhs.title && lhs.parts == rhs.parts
            && lhs.snapshot.scopeFingerprint == rhs.snapshot.scopeFingerprint
            && lhs.context == rhs.context && lhs.openingSeconds == rhs.openingSeconds
    }
}

@MainActor extension AppStore {
    var hasBackgroundReadingProgress: Bool {
        let value = queryProgressState.value
        return value.isBackgroundOrganization && value.bookID == bookID && value.libraryRoot == libraryRootURL
    }
    var hasPendingWorkbenchLayout: Bool {
        let value = queryProgressState.value
        return value.hasPendingLayoutSave && value.bookID == bookID && value.libraryRoot == libraryRootURL
    }

    var savedBackgroundWorkbench: BackgroundWorkbenchResult? {
        guard hasBackgroundReadingProgress, let result = queryProgressState.value.backgroundWorkbench,
              result.snapshot.sourceHash == book?.sourceHash else { return nil }
        return result
    }

    var pendingBackgroundWorkbenchReply: ReadingWorkbenchReply? {
        let progress = queryProgressState.value
        guard let result = savedBackgroundWorkbench, let reply = progress.workbenchReply,
              reply.viewID == result.viewID, reply.scopeFingerprint == result.snapshot.scopeFingerprint,
              let questionID = progress.workbenchReplyQuestionID, book?.chats.last?.id == questionID,
              enabledViews.contains(where: { $0.id == result.viewID }) else { return nil }
        return reply
    }

    private var backgroundReplyCheckpoint: ReadingWorkbenchReplyCheckpoint? {
        guard let saved = workspaceMemory.pendingWorkbenchReply,
              saved.questionID == queryProgressState.value.workbenchReplyQuestionID,
              saved.viewID == savedBackgroundWorkbench?.viewID else { return nil }
        return saved
    }

    private var backgroundReplySettings: ProviderSettings? {
        if let checkpoint = backgroundReplyCheckpoint, !checkpoint.matchesService(settings) { return nil }
        if let original = queryProgressState.value.workbenchReplySettings {
            return original.baseURL == settings.baseURL && original.model == settings.model ? original : nil
        }
        guard backgroundReplyCheckpoint != nil, let bookID else { return nil }
        var current = settings
        current.transportSessionID = "readingbook-" + bookID + "-workbench-reply"
        return current
    }

    var canContinueBackgroundWorkbenchReply: Bool {
        canStartQuery && hasConfiguredModel && pendingBackgroundWorkbenchReply != nil && backgroundReplySettings != nil
    }

    func savePausedBackgroundWorkbenchReply() {
        guard let reply = pendingBackgroundWorkbenchReply, let result = savedBackgroundWorkbench,
              let questionID = queryProgressState.value.workbenchReplyQuestionID,
              let original = queryProgressState.value.workbenchReplySettings,
              let checkpoint = try? ReadingWorkbenchReplyCheckpoint(reply: reply, questionID: questionID,
                   snapshot: result.snapshot, context: result.context, settings: original) else { return }
        updateWorkspaceMemory { $0.pendingWorkbenchReply = checkpoint }
        flushWorkspaceMemory()
    }

    func restorePausedBackgroundWorkbenchReply() {
        guard !isQueryBusy, !hasBackgroundReadingProgress, let book,
              let checkpoint = workspaceMemory.pendingWorkbenchReply else { return }
        guard let restored = try? checkpoint.restore(in: book),
              let view = enabledViews.first(where: { $0.id == checkpoint.viewID }),
              let definition = view.composition else {
            updateWorkspaceMemory { $0.pendingWorkbenchReply = nil }
            return
        }
        var progress = AIProgressPresentationState()
        progress.runID = UUID()
        progress.bookID = book.id; progress.libraryRoot = libraryRootURL
        progress.title = "后台整理"; progress.startedAt = checkpoint.source.updatedAt; progress.finishedAt = progress.startedAt
        progress.status = .paused; progress.isBackgroundOrganization = true
        progress.backgroundWorkbench = .init(viewID: view.id, title: view.title,
            parts: definition.parts.map { CompositionLabels.title(for: $0, in: definition, types: book.types) },
            snapshot: restored.snapshot, context: checkpoint.source.context)
        progress.workbenchReply = restored.reply
        progress.workbenchReplyQuestionID = checkpoint.questionID
        queryProgressState.value = progress
    }

    func restoreCompletedBackgroundWorkbench() {
        guard !isQueryBusy, !hasBackgroundReadingProgress, !hasPendingWorkbenchLayout, let book else { return }
        let archived = Set(book.readerCollections?.archivedChatIDs ?? [])
        let views = enabledViews
        for answer in book.chats.reversed() where answer.role == "assistant" && !archived.contains(answer.id) {
            guard let navigation = answer.pendingWorkbench, navigation.isBackgroundResult(in: answer),
                  let view = views.first(where: { $0.id == navigation.rendererID }),
                  let original = try? navigation.source.restore(in: book) else { continue }
            let remembered = rememberedReadingComponentSources[view.id]?.snapshot
            let latest = remembered.flatMap { choice in
                choice.updatedAt >= navigation.source.updatedAt ? (try? choice.restore(in: book)).map { ($0, choice.context) } : nil
            }
            let (snapshot, context) = latest ?? (original, navigation.source.context)
            var progress = AIProgressPresentationState()
            progress.runID = UUID(); progress.bookID = book.id; progress.libraryRoot = libraryRootURL
            progress.title = "后台整理"; progress.startedAt = answer.createdAt; progress.finishedAt = answer.createdAt
            progress.status = .completed; progress.isBackgroundOrganization = true
            let parts = view.composition.map { definition in
                definition.parts.map { CompositionLabels.title(for: $0, in: definition, types: book.types) }
            } ?? [view.title]
            progress.backgroundWorkbench = .init(viewID: view.id, title: view.title, parts: parts,
                snapshot: snapshot, context: context)
            queryProgressState.value = progress
            return
        }
    }

    func continueBackgroundWorkbenchReply() {
        guard canContinueBackgroundWorkbenchReply, let current = book, let question = current.chats.last,
              let reply = pendingBackgroundWorkbenchReply, let output = savedBackgroundWorkbench,
              let requestSettings = backgroundReplySettings else { return }
        let checkpoint = backgroundReplyCheckpoint
        let requestKey = apiKey, owner = repository, root = libraryRootURL
        let run = UUID()
        queryRunID = run
        isQueryBusy = true
        queryDisclosure = "正在用已保存的工作台和原文续写回答…"
        queryTask = Task {
            var progressID: UUID?
            defer {
                if let progressID { finishAIProgress(progressID) }
                if queryRunID == run { isQueryBusy = false; queryTask = nil; queryRunID = nil }
            }
            do {
                let progress = await beginQueryProgress(title: "续写回答", settings: requestSettings,
                    backgroundOrganization: true, continuingReply: true)
                progressID = progress
                try Task.checkCancellation()
                guard queryRunID == run, bookID == current.id, libraryRootURL == root else { throw CancellationError() }
                let prepared = if let checkpoint { try await owner.prepareWorkbenchReply(checkpoint) }
                    else { nil as (reply: ReadingWorkbenchReply, snapshot: ReadingQuerySnapshot)? }
                await queryReader.resetBudget()
                var message = try await queryReader.completeWorkbenchReply(prepared?.reply ?? reply,
                    snapshot: prepared?.snapshot ?? output.snapshot, settings: requestSettings, apiKey: requestKey)
                try Task.checkCancellation()
                guard queryRunID == run, bookID == current.id, libraryRootURL == root,
                      book?.sourceHash == current.sourceHash else { throw CancellationError() }
                message.content = try await checkingPDFQuoteImages(in: message, project: current, repository: owner)
                guard queryRunID == run, let base = book, base.id == current.id, libraryRootURL == root,
                      base.sourceHash == current.sourceHash, pendingBackgroundWorkbenchReply == reply else { throw CancellationError() }
                message.readingContext = question.readingContext
                message.conversationMode = question.conversationMode
                message.answerStyle = question.answerStyle
                markAIProgressSaving(progress)
                let committed: BookProject
                if let checkpoint {
                    committed = try await owner.commitWorkbenchReply(message, checkpoint: checkpoint)
                } else {
                    var result = base; result.chats.append(message)
                    committed = try await owner.commitAIResult(base: base, result: result, operationID: "answer-" + message.id)
                }
                guard queryRunID == run, bookID == current.id, libraryRootURL == root else { throw CancellationError() }
                publish(committed)
                reviewReaderMemory(bookID: committed.id, automatic: true)
                finishWorkbenchReply(progress)
                requestsUsed = await queryReader.requestCount
                queryDisclosure = "已用本次保存回执和已读原文补写回答。"
                activity = "回答已续写，可以在对话查看。"
            } catch {
                if let progressID { finishAIProgress(progressID, error: error) }
                if queryRunID == run, bookID == current.id, libraryRootURL == root {
                    queryDisclosure = "工作台已保存，回答可以再次续写。"
                    requestsUsed = await queryReader.requestCount
                }
            }
        }
    }

    func keepBackgroundWorkbench(_ result: BackgroundWorkbenchResult, progressID: UUID?, savedNamedStages: Bool = false) {
        var value = queryProgressState.value
        guard value.runID == progressID, value.isRunning, hasBackgroundReadingProgress,
              result.snapshot.bookID == bookID, result.snapshot.sourceHash == book?.sourceHash else { return }
        var result = result
        if let existing = value.backgroundWorkbench, existing.viewID == result.viewID,
           existing.snapshot.sharesReadingScope(with: result.snapshot) {
            result.openingSeconds = existing.openingSeconds
        }
        let changed = value.backgroundWorkbench != result
        guard changed || savedNamedStages else { return }
        let now = ProcessInfo.processInfo.systemUptime
        value.timing?.markFirstWorkbenchReady(at: now)
        let elapsed = value.timing?.report(at: now).total
        if value.workbenchMilestones.firstReady == nil { value.workbenchMilestones.firstReady = elapsed }
        if savedNamedStages { value.workbenchMilestones.stagesSaved = elapsed }
        // The compact fallback belongs to WorkspaceView. Only a change of
        // saved result needs to invalidate it, never streaming progress.
        if changed { objectWillChange.send() }
        value.backgroundWorkbench = result
        queryProgressState.value = value
    }

    @discardableResult func openBackgroundWorkbench() -> Bool {
        let runID = queryProgressState.value.runID
        guard let output = savedBackgroundWorkbench, let book,
              requestedWorkspaceRoute == nil, positionNoteRequest == nil, positionNoteBinding == nil,
              WorkspaceAuxiliaryNavigation.admission(for: .route(output.viewID), store: self) == .allowed else { return false }
        guard enabledViews.contains(where: { $0.id == output.viewID }) else {
            activity = "该工作台已移除，可以从侧栏查看仍可用的工作台。"
            return false
        }
        if route == output.viewID, activeComponentView?.issue == nil,
           activeComponentView?.snapshot?.sharesReadingScope(with: output.snapshot) == true {
            return true
        }
        let started = ProcessInfo.processInfo.systemUptime
        if workbenchEvidenceReturn?.rendererID != output.viewID || !returnToEvidenceWorkbench() {
            do {
                try installComponentView(route: output.viewID, snapshot: output.snapshot, context: output.context)
            } catch {
                activity = "整理时的阅读范围已变化，请从侧栏检查工作台。"
                return false
            }
            requestedWorkspaceRoute = output.viewID
        }
        let owner = ReadingQueryHostOwner(root: libraryRootURL, bookID: book.id, sourceHash: book.sourceHash, runID: nil)
        Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while let self, owner.matches(self), queryProgressState.value.runID == runID,
                  let saved = savedBackgroundWorkbench, saved.viewID == output.viewID,
                  saved.snapshot.sharesReadingScope(with: output.snapshot) {
                if renderedComponentPresentation?.matches(self, route: output.viewID) == true {
                    var current = queryProgressState.value
                    current.backgroundWorkbench?.openingSeconds = ProcessInfo.processInfo.systemUptime - started
                    queryProgressState.value = current
                    return
                }
                if ContinuousClock.now >= deadline { return }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        return true
    }
}
