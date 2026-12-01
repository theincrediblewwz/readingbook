import Foundation
import ReadingCore

struct KnowledgeFollowUpDraft: Codable {
    fileprivate static let maximumBytes = 32 * 1_024 * 1_024
    let question: String
    let citationIDs: Set<String>?
    let selections: [KnowledgeSourceChoice]?
    let isPresented: Bool
    // Older drafts stored their one pending reply under this key.
    let answer: KnowledgeFollowUpAnswer?
    let turns: [KnowledgeFollowUpTurn]?
    let selectedTurnID: UUID?

    var restoredTurns: [KnowledgeFollowUpTurn] {
        turns ?? answer.map { [KnowledgeFollowUpTurn(answer: $0, parentID: nil)] } ?? []
    }

    func choices(for entryID: String) -> [KnowledgeSourceChoice] {
        selections ?? (citationIDs ?? []).sorted().map { KnowledgeSourceChoice(entryID: entryID, sourceID: $0) }
    }

    func isValid(for entryID: String) -> Bool {
        let choices = choices(for: entryID)
        guard answer == nil || turns == nil else { return false }
        var ids = Set<UUID>()
        for turn in restoredTurns {
            guard turn.answer.entryID == entryID, turn.parentID.map(ids.contains) ?? true,
                  ids.insert(turn.id).inserted else { return false }
            if let picks = turn.selections {
                guard Self.validChoices(picks),
                      picks.count == turn.answer.passages.count + (turn.answer.omittedSources?.count ?? 0),
                      !KnowledgeFollowUp.relevantHistory([turn.answer], entryID: entryID,
                          sources: Set(picks.map(\.sourceID))).isEmpty else { return false }
            }
        }
        return (selectedTurnID.map(ids.contains) ?? true) &&
            question.utf8.count <= 65_536 && Self.validChoices(choices)
    }

    private static func validChoices(_ choices: [KnowledgeSourceChoice]) -> Bool {
        choices.count <= KnowledgeFollowUp.maximumSources &&
            Set(choices.map(\.sourceID)).count == choices.count && choices.allSatisfy {
                $0.entryID.utf8.count == 64 && $0.entryID.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
                !$0.sourceID.isEmpty && $0.sourceID.utf8.count <= 263_000
            }
    }

    static func directory(in root: URL, creating: Bool = false) throws -> URL {
        let files = FileManager.default
        let workspace = root.appendingPathComponent("Workspace", isDirectory: true)
        let folder = workspace.appendingPathComponent("KnowledgeFollowUps", isDirectory: true)
        for directory in [workspace, folder] {
            if creating, !files.fileExists(atPath: directory.path) {
                try files.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            if files.fileExists(atPath: directory.path) {
                let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else {
                    throw ReadingError.invalid("无法打开对照草稿目录。")
                }
            }
        }
        return folder
    }

    static func file(for entryID: String, in root: URL, creating: Bool = false) throws -> URL {
        guard entryID.utf8.count == 64, entryID.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw ReadingError.invalid("无法识别对照草稿所属的摘记。")
        }
        let files = FileManager.default
        let url = try directory(in: root, creating: creating).appendingPathComponent(entryID + ".json")
        if files.fileExists(atPath: url.path) {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw ReadingError.invalid("无法打开对照草稿文件。")
            }
        }
        return url
    }

    static func mostRecentAnswer(in root: URL, entryIDs: Set<String>) async -> String? {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard !entryIDs.isEmpty, let folder = try? directory(in: root),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                                        options: [.skipsHiddenFiles]) else { return nil }
        let candidates = files.compactMap { url -> (id: String, modified: Date)? in
            let id = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "json", entryIDs.contains(id),
                  let metadata = try? url.resourceValues(forKeys: keys), metadata.isRegularFile == true,
                  metadata.isSymbolicLink != true, let date = metadata.contentModificationDate else { return nil }
            return (id, date)
        }.sorted { $0.modified > $1.modified }
        for candidate in candidates {
            guard !Task.isCancelled else { return nil }
            if let draft = try? load(for: candidate.id, in: root),
               draft.restoredTurns.contains(where: { $0.savedTo == nil }) { return candidate.id }
        }
        return nil
    }

    static func load(for entryID: String, in root: URL) throws -> Self? {
        let url = try file(for: entryID, in: root)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= Self.maximumBytes else {
            throw ReadingError.invalid("无法读取这篇摘记的对照草稿。")
        }
        let draft = try JSONDecoder().decode(Self.self, from: data)
        guard draft.isValid(for: entryID) else { throw ReadingError.invalid("无法读取这篇摘记的对照草稿。") }
        return draft.question.isEmpty && draft.choices(for: entryID).isEmpty && draft.restoredTurns.isEmpty ? nil : draft
    }
}

@MainActor extension AppStore {
    @discardableResult
    func restoreKnowledgeFollowUpDraft(for entryID: String) -> Bool {
        if knowledgeFollowUp?.entryID == entryID { return true }
        guard !isQueryBusy, knowledgeFollowUp?.saving != true else { return false }
        do {
            guard let draft = try KnowledgeFollowUpDraft.load(for: entryID, in: libraryRootURL) else { return true }
            flushKnowledgeFollowUpDraft()
            guard !knowledgeFollowUpDraftPending else { return false }
            knowledgeFollowUp = .init(entryID: entryID, isPresented: draft.isPresented,
                                      selections: draft.choices(for: entryID), question: draft.question,
                                      turns: draft.restoredTurns, selectedTurnID: draft.selectedTurnID)
            return true
        } catch {
            activity = "无法读取这篇摘记的对照草稿。"
            return false
        }
    }

    func editKnowledgeFollowUp(for entryID: String, _ edit: (inout KnowledgeFollowUpState) -> Void) {
        guard var value = knowledgeFollowUp, value.entryID == entryID, !value.running, !value.saving else { return }
        edit(&value)
        knowledgeFollowUp = value
        scheduleKnowledgeFollowUpDraftSave()
    }

    func scheduleKnowledgeFollowUpDraftSave() {
        knowledgeFollowUpDraftPending = true
        knowledgeFollowUpDraftTask?.cancel()
        knowledgeFollowUpDraftTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.flushKnowledgeFollowUpDraft()
        }
    }

    func saveKnowledgeFollowUpDraftNow() {
        knowledgeFollowUpDraftPending = true
        flushKnowledgeFollowUpDraft()
    }

    func resetKnowledgeFollowUp(for entryID: String) {
        guard knowledgeFollowUp?.entryID == entryID, knowledgeFollowUp?.running == false, knowledgeFollowUp?.saving == false else { return }
        knowledgeFollowUp = .init(entryID: entryID)
        saveKnowledgeFollowUpDraftNow()
    }

    func flushKnowledgeFollowUpDraft() {
        knowledgeFollowUpDraftTask?.cancel(); knowledgeFollowUpDraftTask = nil
        guard knowledgeFollowUpDraftPending, !storageState.working, let state = knowledgeFollowUp else { return }
        let draft = KnowledgeFollowUpDraft(question: state.question, citationIDs: nil, selections: state.selections,
            isPresented: state.isPresented && (state.turns.isEmpty || state.hasUnsavedAnswers || !state.question.isEmpty),
            answer: nil, turns: state.turns, selectedTurnID: state.selectedTurnID)
        do {
            guard draft.isValid(for: state.entryID) else { throw ReadingError.invalid("对照草稿过长或出处无效。") }
            let hasContent = !draft.question.isEmpty || !state.selections.isEmpty || !state.turns.isEmpty
            let file = try KnowledgeFollowUpDraft.file(for: state.entryID, in: libraryRootURL, creating: hasContent)
            if hasContent {
                let data = try JSONEncoder().encode(draft)
                guard data.count <= KnowledgeFollowUpDraft.maximumBytes else {
                    throw ReadingError.invalid("这份对照超过 32 MB。请先将需要的回答记入摘记，再开始新对照。")
                }
                try data.write(to: file, options: .atomic)
            } else if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            knowledgeFollowUpDraftPending = false
            if state.draftWriteError != nil { knowledgeFollowUp?.draftWriteError = nil }
        } catch {
            let message = "本地草稿暂存失败。" + error.localizedDescription
            if state.draftWriteError != message { knowledgeFollowUp?.draftWriteError = message }
            activity = message
        }
    }
}
