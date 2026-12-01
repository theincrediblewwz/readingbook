import ReadingCore
import SwiftUI

struct KnowledgeFollowUpTurn: Codable, Identifiable {
    let answer: KnowledgeFollowUpAnswer
    let parentID: UUID?
    var savedTo: String?
    var selections: [KnowledgeSourceChoice]?
    var id: UUID { answer.id }
}

struct KnowledgeFollowUpState {
    let entryID: String
    var isPresented = true
    var selections: [KnowledgeSourceChoice] = []
    var citationIDs: Set<String> { Set(selections.map(\.sourceID)) }
    var question = ""
    var turns: [KnowledgeFollowUpTurn] = []
    var selectedTurnID: UUID?
    var running = false
    var saving = false
    var error: String?
    var draftWriteError: String?
    var selectedTurn: KnowledgeFollowUpTurn? {
        turns.last(where: { $0.id == selectedTurnID }) ?? turns.last
    }

    var answer: KnowledgeFollowUpAnswer? { isPresented ? selectedTurn?.answer : nil }
    var savedTo: String? { selectedTurn?.savedTo }
    var saved: Bool { savedTo != nil }
    var hasUnsavedAnswers: Bool { turns.contains { $0.savedTo == nil } }
    func hasDifferentUnsentQuestion(from readerQuestion: String) -> Bool {
        let reader = readerQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        let comparison = question.trimmingCharacters(in: .whitespacesAndNewlines)
        return !reader.isEmpty && !comparison.isEmpty && reader != comparison
    }

    var relevantHistory: [KnowledgeFollowUpAnswer] {
        var result: [KnowledgeFollowUpAnswer] = []
        var nextID = selectedTurn?.id
        for turn in turns.reversed() where turn.id == nextID {
            result.append(turn.answer)
            nextID = turn.parentID
            if nextID == nil { break }
        }
        return KnowledgeFollowUp.relevantHistory(result.reversed(), entryID: entryID, sources: citationIDs)
    }
}

@MainActor extension AppStore {
    func restoreComparisonSources(_ turn: KnowledgeFollowUpTurn, state: KnowledgeFollowUpState, entries: [KnowledgeEntry]) async {
        let owner = WorkspacePickerOwner(store: self), page = selectedKnowledgeEntryID
        func stillSelected() -> Bool {
            owner.matches(self) && route == "knowledgeLibrary" && selectedKnowledgeEntryID == page &&
                knowledgeFollowUp?.isPresented == true && knowledgeFollowUp?.entryID == state.entryID &&
                knowledgeFollowUp?.selectedTurn?.id == turn.id && knowledgeFollowUp?.selections == state.selections
        }
        do {
            let choices: [KnowledgeSourceChoice]
            if let saved = turn.selections { choices = saved }
            else { choices = try await repository.originalSelections(for: turn.answer, current: state.selections, entries: entries) }
            guard stillSelected(), !Task.isCancelled else { return }
            editKnowledgeFollowUp(for: state.entryID) {
                $0.selections = choices
                $0.error = nil
            }
        } catch {
            if stillSelected(), !Task.isCancelled { knowledgeFollowUp?.error = error.localizedDescription }
        }
    }

    func continueKnowledgeComparison(_ draft: KnowledgeFollowUpState, appendingQuestion: Bool = false) async throws {
        let owner = WorkspacePickerOwner(store: self)
        let pending = queryComposerDraft.text
        guard knowledgeFollowUp?.entryID == draft.entryID, knowledgeFollowUp?.selectedTurn?.id == draft.selectedTurn?.id,
              knowledgeFollowUp?.question == draft.question else { throw CancellationError() }
        flushKnowledgeFollowUpDraft()
        guard !knowledgeFollowUpDraftPending else {
            throw ReadingError.invalid(knowledgeFollowUp?.draftWriteError ?? "请先重试暂存这份对照。")
        }
        try await attachKnowledgeChatSources(entryID: draft.entryID, selections: draft.selections,
            history: draft.relevantHistory, question: draft.question)
        if appendingQuestion, owner.matches(self), route == "reader", queryComposerDraft.text == pending,
           draft.hasDifferentUnsentQuestion(from: pending) {
            queryComposerDraft.text = pending + "\n\n" + draft.question
        }
    }

    func toggleKnowledgeFollowUp(_ entry: KnowledgeEntry) {
        guard activeKnowledgeSourceOwner?.articleID == entry.id else { return }
        if knowledgeFollowUp?.isPresented == true {
            knowledgeFollowUp?.isPresented = false
            scheduleKnowledgeFollowUpDraftSave()
        } else if prepareKnowledgeFollowUpDraft(for: entry.id) {
            knowledgeFollowUp?.isPresented = true
            scheduleKnowledgeFollowUpDraftSave()
        }
    }

    func prepareKnowledgeFollowUpDraft(for entryID: String) -> Bool {
        if knowledgeFollowUp?.entryID == entryID { return true }
        guard !isQueryBusy, knowledgeFollowUp?.saving != true else { return false }
        flushKnowledgeFollowUpDraft()
        guard !knowledgeFollowUpDraftPending, restoreKnowledgeFollowUpDraft(for: entryID) else { return false }
        if knowledgeFollowUp?.entryID != entryID { knowledgeFollowUp = .init(entryID: entryID) }
        return true
    }

    func setKnowledgeSourceForFollowUp(_ sourceID: String, selected: Bool, entryID: String) {
        guard activeKnowledgeSourceOwner?.articleID != nil, !storageState.working else { return }
        let owner = knowledgeFollowUp.flatMap { $0.isPresented ? $0.entryID : nil } ?? entryID
        guard prepareKnowledgeFollowUpDraft(for: owner) else { return }
        editKnowledgeFollowUp(for: owner) { draft in
            draft.isPresented = true
            if !selected { draft.selections.removeAll { $0.sourceID == sourceID } }
            else if draft.citationIDs.contains(sourceID) { return }
            else if draft.selections.count < KnowledgeFollowUp.maximumSources {
                draft.selections.append(.init(entryID: entryID, sourceID: sourceID))
            } else {
                draft.error = "已选满 \(KnowledgeFollowUp.maximumSources) 处，可先移除一处再选。"
                return
            }
            draft.error = nil
        }
    }

    func sendKnowledgeFollowUp(entryID: String) {
        guard canStartQuery, providerReady, activeKnowledgeSourceOwner?.articleID != nil,
              let draft = knowledgeFollowUp, draft.entryID == entryID, !draft.saving,
              !draft.citationIDs.isEmpty, !draft.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let root = libraryRootURL, repository = repository, runID = UUID()
        let history = draft.relevantHistory
        let key = apiKey
        var connection = settings
        connection.transportSessionID = "readingbook-knowledge-follow-up-" + runID.uuidString
        flushKnowledgeFollowUpDraft()
        knowledgeFollowUp?.error = nil
        knowledgeFollowUp?.running = true
        queryRunID = runID
        isQueryBusy = true
        queryTask = Task {
            var progress: UUID?
            defer {
                if queryRunID == runID {
                    if libraryRootURL == root, knowledgeFollowUp?.entryID == entryID { knowledgeFollowUp?.running = false }
                    isQueryBusy = false; queryRunID = nil; queryTask = nil
                }
            }
            do {
                let prepared = try await repository.prepareKnowledgeFollowUp(entryID: entryID,
                    selections: draft.selections, question: draft.question, history: history)
                try Task.checkCancellation()
                guard libraryRootURL == root, queryRunID == runID else { throw CancellationError() }
                let progressID = await beginQueryProgress(title: "对照追问", settings: connection)
                progress = progressID
                await queryReader.resetBudget()
                let response = try await queryReader.answerKnowledgeFollowUp(prepared, settings: connection, apiKey: key)
                try Task.checkCancellation()
                guard libraryRootURL == root, queryRunID == runID, knowledgeFollowUp?.entryID == entryID else { throw CancellationError() }
                knowledgeFollowUp?.turns.append(.init(answer: response, parentID: history.last?.id, selections: draft.selections))
                knowledgeFollowUp?.selectedTurnID = response.id
                knowledgeFollowUp?.question = ""
                saveKnowledgeFollowUpDraftNow()
                requestsUsed = await queryReader.requestCount
                finishAIProgress(progressID)
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
                if let progress { finishAIProgress(progress, error: cancelled ? CancellationError() : error) }
                guard libraryRootURL == root, queryRunID == runID, knowledgeFollowUp?.entryID == entryID else { return }
                knowledgeFollowUp?.error = cancelled ? "已停止。问题和勾选的出处已保留。"
                    : (progress == nil ? "未发送。" : "") + error.localizedDescription
            }
        }
    }

    func saveKnowledgeFollowUp(entryID: String, turnID: UUID, to destination: KnowledgeEntry) async {
        guard let draft = knowledgeFollowUp, draft.entryID == entryID, !draft.running, !draft.saving,
              let turn = draft.turns.first(where: { $0.id == turnID }), turn.savedTo == nil,
              activeKnowledgeSourceOwner?.articleID != nil, !storageState.working else { return }
        let root = libraryRootURL
        knowledgeFollowUp?.saving = true
        knowledgeFollowUp?.error = nil
        do {
            _ = try await repository.saveKnowledgeFollowUp(turn.answer, to: destination.id)
            guard libraryRootURL == root else { return }
            knowledgeRevision &+= 1
            if knowledgeFollowUp?.entryID == entryID, let index = knowledgeFollowUp?.turns.firstIndex(where: { $0.id == turnID }) {
                knowledgeFollowUp?.turns[index].savedTo = destination.title
                saveKnowledgeFollowUpDraftNow()
            }
        } catch {
            if libraryRootURL == root, knowledgeFollowUp?.entryID == entryID { knowledgeFollowUp?.error = error.localizedDescription }
        }
        if libraryRootURL == root, knowledgeFollowUp?.entryID == entryID { knowledgeFollowUp?.saving = false }
    }
}

struct KnowledgeFollowUpView: View {
    @EnvironmentObject private var store: AppStore
    let entry: KnowledgeEntry
    let state: KnowledgeFollowUpState
    let sources: [KnowledgeFollowUpSource]

    let entries: [KnowledgeEntry]
    let preview: [KnowledgeSourceChoice: KnowledgeFollowUpSource]?
    @State private var showChoices = false
    @State private var choosingDestination = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !state.selections.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("已选出处 · \(state.selections.count)").font(.headline)
                    Text("本次对照使用以下出处。也可以从其他摘记或左侧的搜索结果继续选取。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(state.selections.enumerated()), id: \.element.sourceID) { index, choice in
                        previewRow(choice, index: index)
                    }
                }.accessibilityElement(children: .contain).accessibilityIdentifier("knowledge-comparison-preview")
            }
            if !sources.isEmpty {
                if state.selections.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("选取原文片段").font(.headline)
                        Text("从本篇选取，也可以打开其他摘记一起对照。").font(.callout).foregroundStyle(.secondary)
                    }
                } else {
                    Button {
                        showChoices.toggle()
                    } label: {
                        Label("选择本篇其他出处", systemImage: showChoices ? "chevron.down" : "chevron.right")
                            .font(.callout.weight(.medium))
                    }.buttonStyle(.plain).foregroundStyle(Palette.accent).accessibilityIdentifier("knowledge-comparison-choices")
                }
                if state.selections.isEmpty || showChoices {
                    LazyVStack(spacing: 5) {
                        ForEach(Array(sources.enumerated()), id: \.element.id) { index, source in
                            sourceRow(source, index: index)
                        }
                    }
                }
            }
            if let turn = state.selectedTurn {
                VStack(alignment: .leading, spacing: 12) {
                    Divider()
                    if state.turns.count > 1 { turnPicker }
                    answerView(turn)
                }.id("knowledge-follow-up-answer")
            }
        }.accessibilityIdentifier("knowledge-follow-up")
    }

    private var turnPicker: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(Array(state.turns.enumerated()), id: \.element.id) { index, turn in
                        let selected = state.selectedTurn?.id == turn.id
                        Button {
                            choosingDestination = false
                            store.editKnowledgeFollowUp(for: state.entryID) { $0.selectedTurnID = turn.id }
                        } label: {
                            Text("第 \(index + 1) 问")
                                .font(.callout.weight(selected ? .semibold : .regular))
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(selected ? Palette.accent.opacity(0.12) : .clear, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(state.running || state.saving)
                        .help(turn.answer.question)
                        .accessibilityLabel("第 \(index + 1) 问 · " + turn.answer.question)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("knowledge-follow-up-turn-\(index + 1)")
                        .id(turn.id)
                    }
                }
            }.scrollIndicators(.hidden)
                .task(id: state.selectedTurn?.id) {
                    await Task.yield()
                    if !Task.isCancelled, let id = state.selectedTurn?.id { scroll.scrollTo(id) }
                }
        }
    }

    private func previewRow(_ choice: KnowledgeSourceChoice, index: Int) -> some View {
        let source = preview?[choice]
        let note = entries.first { $0.id == choice.entryID }?.title
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                if let source {
                    Text(source.bookTitle).font(.callout.weight(.semibold))
                    Text(source.isScan ? "裁图转录 · \(source.locator)" : source.locator).font(.caption).foregroundStyle(.secondary)
                    Text(source.text).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                } else if preview == nil {
                    ProgressView().controlSize(.small).accessibilityLabel("正在读取已选出处")
                } else {
                    Text("这处原文已无法读取，可移除后继续。").font(.callout).foregroundStyle(Palette.copper)
                }
                if let note { Text("摘自《\(note)》").font(.caption).foregroundStyle(.secondary).lineLimit(2).help(note) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button {
                store.setKnowledgeSourceForFollowUp(choice.sourceID, selected: false, entryID: choice.entryID)
            } label: {
                Image(systemName: "xmark.circle").padding(3)
            }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("移除这处出处")
                .disabled(state.saving || state.running)
                .accessibilityIdentifier("knowledge-comparison-remove-\(index + 1)")
        }.padding(10).background(Palette.accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .contain).accessibilityIdentifier("knowledge-comparison-selected-\(index + 1)")
    }

    private func sourceRow(_ source: KnowledgeFollowUpSource, index: Int) -> some View {
        let selected = state.citationIDs.contains(source.id)
        let unavailable = !selected && state.citationIDs.count == KnowledgeFollowUp.maximumSources
        return Button {
            store.setKnowledgeSourceForFollowUp(source.id, selected: !selected, entryID: entry.id)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17)).foregroundStyle(selected ? Palette.accent : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.bookTitle).font(.callout.weight(.semibold)).foregroundStyle(Palette.ink)
                    Text(source.isScan ? "已保存裁图 · \(source.locator)" : source.locator).font(.caption).foregroundStyle(.secondary)
                    Text(source.text).font(.callout).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(9).contentShape(Rectangle())
                .background(Palette.accent.opacity(selected ? 0.10 : 0.035), in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(ReadingQuietButtonStyle(radius: 11))
            .disabled(state.running || state.saving || unavailable)
            .accessibilityLabel("选取" + (source.isScan ? "裁图" : "原文") + " · " + source.bookTitle + " · " + source.locator)
            .accessibilityHint(String(source.text.prefix(400)))
            .accessibilityValue(selected ? "已选" : "未选")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("knowledge-follow-up-source-\(index + 1)")
    }

    private func answerView(_ turn: KnowledgeFollowUpTurn) -> some View {
        let answer = turn.answer
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("对照回答").font(.system(size: 17, weight: .semibold))
                Spacer(minLength: 6)
                if let title = state.savedTo {
                    Label("已记入《\(title)》", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).help(title)
                } else {
                    Button("记入摘记…") { choosingDestination.toggle() }
                        .buttonStyle(.bordered).disabled(state.saving || state.running || store.storageState.working)
                        .accessibilityIdentifier("knowledge-follow-up-save")
                        .popover(isPresented: $choosingDestination) {
                            KnowledgeAnswerDestinationView(entries: entries) { destination in
                                choosingDestination = false
                                Task { await store.saveKnowledgeFollowUp(entryID: state.entryID, turnID: turn.id, to: destination) }
                            }
                        }
                }
            }
            if !state.saved && state.draftWriteError == nil {
                Text("回答已暂存。下次打开这份对照时可以接着读。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if store.book != nil && state.relevantHistory.last?.id != turn.id {
                Button("沿用这一问的出处") {
                    Task { await store.restoreComparisonSources(turn, state: state, entries: entries) }
                }.buttonStyle(.link).disabled(state.running || state.saving)
                    .accessibilityIdentifier("knowledge-comparison-restore-sources")
            }
            Text(answer.question).font(.system(size: 16, weight: .medium)).textSelection(.enabled)
            ForEach(Array(answer.passages.enumerated()), id: \.element.id) { index, passage in
                let source = passage.source
                let locator = passage.citationToOpen?.locator ?? source.locator
                VStack(alignment: .leading, spacing: 7) {
                    Text(source.bookTitle).font(.system(size: 14, weight: .semibold))
                    if let quote = passage.evidenceQuote {
                        HStack(spacing: 9) {
                            RoundedRectangle(cornerRadius: 1).fill(Palette.accent.opacity(0.4)).frame(width: 2)
                            Text(quote).font(.body).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("knowledge-follow-up-quote-\(index + 1)")
                        }
                    }
                    Text(passage.explanation).font(.system(size: 15)).textSelection(.enabled)
                    Button {
                        Task {
                            guard let owner = store.activeKnowledgeSourceOwner, store.knowledgeFollowUp?.entryID == state.entryID,
                                  store.knowledgeFollowUp?.selectedTurn?.id == turn.id else { return }
                            let focus = KnowledgeReadingFocus(answer: answer, passageID: passage.id)
                            let source = passage.citationToOpen.map { KnowledgeSourceReference.citation($0, sourceLink: passage.url) }
                                ?? KnowledgeSourceReference(url: passage.url, parts: passage.url.pathComponents.filter { $0 != "/" })
                            if let source { await store.openKnowledgeSource(source, from: owner, comparisonFocus: focus) }
                        }
                    } label: {
                        Label(source.isScan ? "查看裁图 · \(locator)" : locator,
                              systemImage: source.isScan ? "viewfinder" : "arrow.up.right")
                    }.buttonStyle(.plain).foregroundStyle(Palette.accent).font(.callout.weight(.medium))
                        .help(source.isScan ? "打开已复核的裁图" : "打开这段原文").disabled(store.isBusy)
                        .accessibilityLabel((source.isScan ? "查看裁图" : "打开原句") + " · " + source.bookTitle + " · " + locator)
                        .accessibilityIdentifier("knowledge-follow-up-open-\(index + 1)")
                }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(11).background(Palette.accent.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            }
            Text(answer.comparison).font(.system(size: 15)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.accessibilityIdentifier("knowledge-follow-up-answer")
    }
}

private struct KnowledgeAnswerDestinationView: View {
    let entries: [KnowledgeEntry]
    let choose: (KnowledgeEntry) -> Void
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("记到哪篇摘记？").font(.headline)
            if entries.count > 7 {
                TextField("查找摘记", text: $query).textFieldStyle(.roundedBorder)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(entries.filter { query.isEmpty || $0.title.localizedStandardContains(query) }) { entry in
                        Button { choose(entry) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title).font(.callout.weight(.medium)).lineLimit(2)
                                KnowledgeEntrySourceLabel(entry: entry)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(7).contentShape(Rectangle())
                        }.buttonStyle(ReadingQuietButtonStyle(radius: 8))
                            .accessibilityLabel("记入《\(entry.title)》")
                            .accessibilityIdentifier("knowledge-follow-up-destination-" + entry.id)
                    }
                }
            }.frame(height: min(CGFloat(entries.count * 53), 290))
        }.padding(13).frame(width: 280)
    }
}

struct KnowledgeFollowUpComposer: View {
    @EnvironmentObject private var store: AppStore
    let entryID: String
    let state: KnowledgeFollowUpState
    let hasUnavailableSources: Bool
    @State private var confirmingNewComparison = false
    @State private var choosingWhichQuestion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.turns.isEmpty && !state.selections.isEmpty {
                let historyIDs = Set(state.relevantHistory.map(\.id))
                let numbers = state.turns.enumerated().compactMap { index, turn in
                    historyIDs.contains(turn.id) ? String(index + 1) : nil
                }
                Text(numbers.isEmpty ? "出处已更换，将按当前选段重新作答。" :
                        "本次追问参考第 " + numbers.joined(separator: "、") + " 问和当前选段。")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("knowledge-follow-up-context")
            }
            if store.book == nil {
                TextField("想对照了解什么？", text: Binding(get: { store.knowledgeFollowUp?.question ?? "" }, set: { text in
                    store.editKnowledgeFollowUp(for: entryID) { $0.question = text }
                }), axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 15)).lineLimit(1...5).frame(minHeight: 26, alignment: .topLeading)
                    .accessibilityLabel("对照问题").accessibilityIdentifier("knowledge-follow-up-question")
                    .disabled(state.running || state.saving)
            } else if !state.question.isEmpty {
                Text(state.question).font(.callout).textSelection(.enabled).lineLimit(3)
                    .accessibilityLabel("暂存的问题 · " + state.question)
            }
            if let error = state.draftWriteError {
                HStack {
                    Text(error).font(.callout).foregroundStyle(Palette.copper)
                    Button("重试暂存") { store.saveKnowledgeFollowUpDraftNow() }.buttonStyle(.link)
                }
            }
            if let error = state.error {
                Text(error).font(.callout).foregroundStyle(Palette.copper).textSelection(.enabled)
                    .accessibilityIdentifier("knowledge-follow-up-error")
            }
            HStack(spacing: 8) {
                if state.running {
                    ProgressView().controlSize(.small).accessibilityLabel("正在对照原文")
                    Text("正在对照原文…").font(.caption).foregroundStyle(.secondary)
                } else if !store.hasConfiguredModel && store.book == nil {
                    Button("连接自己的 AI") { store.requestedWorkspaceRoute = "models" }.buttonStyle(.link)
                }
                Spacer(minLength: 0)
                if !state.running && (!state.selections.isEmpty || !state.question.isEmpty || !state.turns.isEmpty) {
                    Button("新对照") {
                        if !state.turns.isEmpty && !state.hasUnsavedAnswers && state.question.isEmpty {
                            store.resetKnowledgeFollowUp(for: entryID)
                        } else { confirmingNewComparison = true }
                    }
                        .buttonStyle(.link).disabled(state.saving)
                        .accessibilityIdentifier("knowledge-comparison-new")
                        .confirmationDialog("开始新的对照？", isPresented: $confirmingNewComparison) {
                            Button("开始新对照", role: .destructive) {
                                store.resetKnowledgeFollowUp(for: entryID)
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("将清空本次对照的所选出处、输入中的问题和问答记录。已记入摘记的内容仍可在摘记中阅读。")
                        }
                }
                if state.running {
                    Button("停止") { store.cancelQuery() }.buttonStyle(.bordered)
                } else if store.book != nil {
                    Button(state.relevantHistory.isEmpty ? "带入伴读" : "在伴读继续") {
                        if state.hasDifferentUnsentQuestion(from: store.queryComposerDraft.text) {
                            choosingWhichQuestion = true
                        } else { openBookChat() }
                    }.buttonStyle(.borderedProminent)
                        .disabled(!store.canStartQuery || store.editorDirty || state.saving || hasUnavailableSources || state.selections.isEmpty)
                        .accessibilityIdentifier("knowledge-comparison-open-chat")
                        .confirmationDialog("伴读中已有未发送的问题", isPresented: $choosingWhichQuestion) {
                            Button("保留伴读里的问题") { openBookChat() }
                            Button("把对照问题接在后面") { openBookChat(appendQuestion: true) }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("对照草稿仍保存在这篇摘记中。材料会随你进入伴读。")
                        }
                } else {
                    Button("发送追问") { store.sendKnowledgeFollowUp(entryID: entryID) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!store.hasConfiguredModel || !store.canStartQuery || state.saving || hasUnavailableSources || state.citationIDs.isEmpty
                            || state.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("knowledge-follow-up-send")
                }
            }
        }.padding(12)
            .background(Palette.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
    }

    private func openBookChat(appendQuestion: Bool = false) {
        let owner = WorkspacePickerOwner(store: store)
        Task {
            do {
                try await store.continueKnowledgeComparison(state, appendingQuestion: appendQuestion)
            } catch is CancellationError {
                return
            } catch {
                guard owner.matches(store), store.route == "knowledgeLibrary", store.knowledgeFollowUp?.entryID == entryID,
                      store.knowledgeFollowUp?.selectedTurn?.id == state.selectedTurn?.id,
                      store.knowledgeFollowUp?.selections == state.selections else { return }
                store.knowledgeFollowUp?.error = error.localizedDescription
            }
        }
    }
}
