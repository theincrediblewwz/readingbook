import Foundation
import ReadingCore

extension AppStore {
    /// The repository checks the selected answer against the saved conversation.
    @discardableResult
    func saveAnswerComposition(_ composition: SavedAnswerComposition, title: String, inBook: Bool = true,
                               inKnowledge: Bool = false, appendingTo preview: KnowledgeAnswerAppendPreview? = nil,
                               onError: ((String) -> Void)? = nil) async -> Bool {
        func fail(_ message: String) -> Bool { if let onError { onError(message) } else { errorMessage = message }; return false }
        guard bookID == composition.bookID else { return fail("书籍已切换，请从当前会话重新选择回答。") }
        guard !isBusy else { return fail("请等待当前任务完成后再保存回答。") }
        let owner = repository
        let root = libraryRootURL
        isBusy = true; isSavingDocument = true
        defer {
            if libraryRootURL == root, repository.publicationOwner == owner.publicationOwner {
                isBusy = false; isSavingDocument = false
            }
        }
        do {
            let result: SavedAnswerDestinations
            if let preview { result = try await owner.appendAnswer(preview) }
            else { result = try await owner.saveAnswerToDestinations(composition, title: title, inBook: inBook, inKnowledge: inKnowledge) }
            guard libraryRootURL == root, repository.publicationOwner == owner.publicationOwner else { return false }
            if let book = result.book { publish(book) }
            if let entry = result.knowledge {
                selectedKnowledgeEntryID = entry.id
                knowledgeRevision &+= 1
            }
            if let preview {
                activity = result.created ? "已追加到「\(preview.target.entry.title)」。" : "这份回答已经在所选摘记里。"
            } else if !result.created {
                activity = "这份回答已保存；原文档及你的后续修改保留。"
            } else if inBook && result.knowledge != nil {
                activity = "已保存到本书笔记和知识库。"
            } else if inKnowledge {
                activity = "已保存到知识库。"
            } else {
                activity = "已保存到本书笔记和导图。"
            }
            return true
        } catch {
            if libraryRootURL == root, repository.publicationOwner == owner.publicationOwner { knowledgeRevision &+= 1 }
            return fail(error.localizedDescription)
        }
    }
}
