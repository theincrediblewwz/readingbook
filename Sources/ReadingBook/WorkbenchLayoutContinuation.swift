import Foundation
import ReadingCore

@MainActor extension AppStore {
    private func layoutAnswer(_ answerID: String) -> ChatMessage? {
        guard let book, book.readerCollections?.archivedChatIDs.contains(answerID) != true else { return nil }
        return book.chats.first { $0.id == answerID && $0.role == "assistant" && $0.pendingLayoutContinuation != nil }
    }

    func canResolveWorkbenchLayout(answerID: String, itemID: String) -> Bool {
        guard canStartQuery, !isCommittingLocalWrite, let answer = layoutAnswer(answerID) else { return false }
        return answer.pendingLayoutContinuation?.items.contains { $0.id == itemID && !$0.isResolved } == true
    }

    func layoutConflictComparison(answerID: String, itemID: String) -> ReadingLayoutContinuation.ConflictComparison? {
        guard let answer = layoutAnswer(answerID), let pending = answer.pendingLayoutContinuation else { return nil }
        let view = answer.pendingWorkbench.flatMap { navigation in enabledViews.first { $0.id == navigation.rendererID } }
        return pending.conflictComparison(for: itemID, in: view, types: book?.types ?? [])
    }

    private func layoutCardTarget(answerID: String, itemID: String) -> (ReadingAnswerWorkbenchNavigation, String)? {
        guard let answer = layoutAnswer(answerID), let navigation = answer.pendingWorkbench,
              let composition = enabledViews.first(where: { $0.id == navigation.rendererID })?.composition,
              let part = answer.pendingLayoutContinuation?.targetPartID(for: itemID, in: composition) else { return nil }
        return (navigation, part)
    }

    func canLocateWorkbenchLayoutCard(answerID: String, itemID: String) -> Bool {
        canResolveWorkbenchLayout(answerID: answerID, itemID: itemID) && !editorDirty
            && positionNoteRequest == nil && positionNoteBinding == nil && layoutCardTarget(answerID: answerID, itemID: itemID) != nil
    }

    func locateWorkbenchLayoutCard(answerID: String, itemID: String, onLocated: (() -> Void)? = nil) async {
        guard canLocateWorkbenchLayoutCard(answerID: answerID, itemID: itemID), let book,
              let (navigation, part) = layoutCardTarget(answerID: answerID, itemID: itemID) else { return }
        let owner = ReadingQueryHostOwner(root: libraryRootURL, bookID: book.id, sourceHash: book.sourceHash, runID: nil)
        answerEventNavigationTask?.cancel()
        let task = Task { [weak self] in
            guard let self, owner.matches(self) else { return }
            do {
                try showAnswerWorkbench(navigation, in: book)
                let args = try JSONSerialization.data(withJSONObject: ["panelID": part, "state": "open"])
                let command = WorkspaceAICommand(name: "panel_present", arguments: args, revealLayoutCard: true)
                let receipt = try await sendWorkspaceCommand(command, expectedBookID: book.id, owner: owner)
                let row = try JSONSerialization.jsonObject(with: receipt) as? [String: Any]
                let shown = (row?["panelPresentation"] as? [String: Any])?["visiblePartIDs"] as? [String]
                guard row?["ok"] as? Bool == true, shown?.contains(part) == true else {
                    throw ReadingError.invalid("这张卡片当前无法定位，可以从工作台查看它所在的分组。")
                }
                if owner.matches(self), route == navigation.rendererID {
                    activity = "已定位待确认的卡片。"
                    onLocated?()
                }
            } catch is CancellationError { }
            catch { if owner.matches(self) { errorMessage = error.localizedDescription } }
        }
        answerEventNavigationTask = task
        await task.value
    }

    func keepCurrentWorkbenchLayout(answerID: String, itemID: String) async {
        guard canResolveWorkbenchLayout(answerID: answerID, itemID: itemID), let book else { return }
        let owner = ReadingQueryHostOwner(root: libraryRootURL, bookID: book.id, sourceHash: book.sourceHash, runID: nil)
        let repository = repository
        isBusy = true; isCommittingLocalWrite = true
        defer { isBusy = false; isCommittingLocalWrite = false }
        do {
            let kept = try await repository.keepCurrentWorkbenchLayout(bookID: book.id, answerID: answerID, itemID: itemID)
            guard owner.matches(self) else { return }
            publish(kept.project)
            let finished = kept.items.allSatisfy(\.isResolved)
            let message = finished ? "已确认当前布局，原答复已更新。" : "已保留这项布局，其余待办仍可继续。"
            var progress = queryProgressState.value
            if progress.layoutContinuationAnswerID == answerID {
                progress.layoutSaveItems = kept.items
                progress.layoutContinuationAnswerID = finished ? nil : answerID
                progress.status = finished ? .completed : .layoutSavePending
                progress.failureMessage = ""
                queryProgressState.value = progress
                queryDisclosure = message
            }
            activity = message
        } catch is CancellationError { }
        catch { if owner.matches(self) { errorMessage = error.localizedDescription } }
    }

    func canContinueWorkbenchLayout(answerID: String) -> Bool {
        canStartQuery && !isCommittingLocalWrite && !settings.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && layoutAnswer(answerID) != nil
    }

    func restorePendingWorkbenchLayoutProgress() {
        guard !isQueryBusy, !hasBackgroundReadingProgress,
              let book, let answer = book.chats.last,
              book.readerCollections?.archivedChatIDs.contains(answer.id) != true,
              let pending = answer.pendingLayoutContinuation else { return }
        var value = AIProgressPresentationState()
        value.runID = UUID(); value.bookID = book.id; value.libraryRoot = libraryRootURL
        value.title = "与书对话"; value.status = .layoutSavePending
        value.startedAt = answer.createdAt; value.finishedAt = answer.createdAt
        value.layoutSaveItems = pending.items; value.layoutContinuationAnswerID = answer.id
        queryProgressState.value = value
    }

    func continueWorkbenchLayout(answerID: String) {
        guard canContinueWorkbenchLayout(answerID: answerID), let bookID else { return }
        let owner = repository, root = libraryRootURL, key = apiKey
        let profile = settings
        let run = UUID()
        queryRunID = run; isQueryBusy = true; queryRetryQuestion = nil
        queryTask = Task {
            var progressID: UUID?
            @MainActor func checkOwner() throws {
                try Task.checkCancellation()
                guard queryRunID == run, self.bookID == bookID, libraryRootURL == root else { throw CancellationError() }
            }
            defer {
                if queryRunID == run { isQueryBusy = false; queryTask = nil; queryRunID = nil }
            }
            do {
                let prepared = try await owner.prepareLayoutContinuation(bookID: bookID, answerID: answerID)
                try checkOwner()
                var requestSettings = profile
                requestSettings.transportSessionID = "readingbook-" + bookID + "-chat-" + prepared.preferences.contextIdentity
                let progress = await beginQueryProgress(title: "继续保存布局", settings: requestSettings)
                progressID = progress
                try checkOwner()
                var value = queryProgressState.value
                value.layoutSaveItems = prepared.items; value.layoutContinuationAnswerID = answerID
                queryProgressState.value = value
                var arguments: String?
                if prepared.requiresModel {
                    queryDisclosure = "正在沿用已保存的布局，处理可以安全写入的待办。"
                    await queryReader.resetBudget()
                    arguments = try await queryReader.continueWorkbenchLayout(prepared, settings: requestSettings, apiKey: key)
                }
                try checkOwner()
                markAIProgressSaving(progress)
                let committed = try await owner.commitLayoutContinuation(arguments, prepared: prepared)
                guard queryRunID == run, self.bookID == bookID, libraryRootURL == root else { throw CancellationError() }
                publish(committed.project)
                value = queryProgressState.value
                value.layoutSaveItems = committed.items
                value.layoutContinuationAnswerID = committed.items.allSatisfy(\.isResolved) ? nil : answerID
                queryProgressState.value = value
                requestsUsed = prepared.requiresModel ? await queryReader.requestCount : 0
                if committed.items.contains(where: { $0.conflict != nil }) {
                    queryDisclosure = "已保留读者修改。待确认的卡片和字段可以在原答复或进度中查看。"
                } else if committed.items.contains(where: { !$0.isResolved }) {
                    queryDisclosure = "已核对本次保存结果，剩余布局还可以继续。"
                } else if committed.items.contains(where: { $0.keptByReader == true }) {
                    queryDisclosure = "已完成余下待办，原答复记录了读者保留的布局。"
                } else {
                    queryDisclosure = "已补齐待办，原对话答复已更新。"
                }
                activity = queryDisclosure
                finishAIProgress(progress)
            } catch {
                if let progressID { finishAIProgress(progressID, error: error) }
                guard queryRunID == run, self.bookID == bookID, libraryRootURL == root,
                      !Task.isCancelled, !(error is CancellationError) else { return }
                queryDisclosure = error.localizedDescription
                activity = "布局还有调整待保存。"
                if progressID == nil { errorMessage = error.localizedDescription }
            }
        }
    }
}
