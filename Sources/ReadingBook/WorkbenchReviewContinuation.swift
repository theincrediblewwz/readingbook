import Foundation
import ReadingCore

@MainActor extension AppStore {
    func continueWorkbenchReview(answerID: String) {
        guard canStartQuery, providerReady, let bookID,
              book?.chats.contains(where: { $0.id == answerID && $0.pendingWorkbenchReview != nil }) == true else { return }
        let owner = repository, root = libraryRootURL, key = apiKey
        var requestSettings = settings
        requestSettings.transportSessionID = "readingbook-" + bookID + "-workbench-review"
        let run = UUID()
        queryRunID = run; isQueryBusy = true; queryRetryQuestion = nil
        queryTask = Task {
            var progressID: UUID?
            defer {
                if queryRunID == run { isQueryBusy = false; queryTask = nil; queryRunID = nil }
            }
            @MainActor func validateOwner() throws {
                try Task.checkCancellation()
                guard queryRunID == run, self.bookID == bookID, libraryRootURL == root else { throw CancellationError() }
            }
            do {
                // Read the repository's latest revision before any paid request.
                let prepared = try await owner.prepareWorkbenchReview(bookID: bookID, answerID: answerID)
                try validateOwner()
                let progress = await beginQueryProgress(title: "继续核对工作台", settings: requestSettings)
                progressID = progress
                try validateOwner()
                queryDisclosure = "正在沿用上次保存的工作台和已读出处核对。"
                await queryReader.resetBudget()
                let outcome = try await queryReader.reviewSavedWorkbenchAnswer(prepared, settings: requestSettings, apiKey: key)
                try validateOwner()
                markAIProgressSaving(progress)
                let saved = try await owner.commitWorkbenchReview(outcome, prepared: prepared)
                try validateOwner()
                publish(saved)
                recordLocalAIProgress(progress, .requestCompleted)
                requestsUsed = await queryReader.requestCount
                queryDisclosure = outcome.gaps.isEmpty ? "续核已完成，同一条答复已更新。" : "续核仍有缺项，可在这条答复下查看。"
                activity = queryDisclosure
                finishAIProgress(progress, completionReviewPending: !outcome.gaps.isEmpty)
            } catch {
                if let progressID { finishAIProgress(progressID, error: error) }
                guard queryRunID == run, self.bookID == bookID, libraryRootURL == root, !Task.isCancelled,
                      !(error is CancellationError) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
}
