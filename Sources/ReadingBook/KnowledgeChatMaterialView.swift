import SwiftUI
import ReadingCore

extension AppStore {
    func attachKnowledgeChatMaterial(snapshot: KnowledgeEntrySnapshot, location: KnowledgeArticleAnswerLocation?,
                                     selectedText: String? = nil) async throws {
        let owner = WorkspacePickerOwner(store: self)
        guard route == "knowledgeLibrary", book != nil, selectedKnowledgeEntryID == snapshot.entry.id,
              canStartQuery, !editorDirty else { throw ReadingError.invalid("请先回到打开的书和摘记，再带入对话。") }
        let passage = location?.searchHit.flatMap { $0.isSavedPassage ? $0 : nil }
        let material = try await repository.knowledgeChatMaterial(entryID: snapshot.entry.id,
            expectedContentHash: snapshot.contentHash, bookID: selectedText == nil ? location?.bookID : nil,
            messageID: selectedText == nil && passage == nil ? location?.messageID : nil,
            selectedText: selectedText, savedPassage: passage)
        guard owner.matches(self), selectedKnowledgeEntryID == snapshot.entry.id, route == "knowledgeLibrary",
              knowledgeAnswerLocation?.id == location?.id,
              canStartQuery, !editorDirty else { throw CancellationError() }
        presentKnowledgeChatMaterial(material)
    }

    func attachKnowledgeChatSources(entryID: String, selections: [KnowledgeSourceChoice],
                                    history: [KnowledgeFollowUpAnswer] = [], question: String? = nil) async throws {
        let owner = WorkspacePickerOwner(store: self)
        let browsingEntry = selectedKnowledgeEntryID
        guard route == "knowledgeLibrary", book != nil, canStartQuery, !editorDirty,
              let state = knowledgeFollowUp, state.entryID == entryID, state.selections == selections else {
            throw ReadingError.invalid("请在打开的书里选择本次要讨论的出处。")
        }
        let material = try await repository.knowledgeChatMaterial(entryID: entryID, selections: selections, history: history)
        try Task.checkCancellation()
        guard owner.matches(self), route == "knowledgeLibrary", selectedKnowledgeEntryID == browsingEntry, canStartQuery, !editorDirty,
              let current = knowledgeFollowUp, current.isPresented, current.entryID == entryID, current.selections == selections,
              current.selectedTurn?.id == state.selectedTurn?.id, current.question == state.question,
              !current.saving, !current.running else { throw CancellationError() }
        presentKnowledgeChatMaterial(material)
        if route == "reader", let question, !question.isEmpty,
           queryComposerDraft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            queryComposerDraft.text = question
        }
    }

    private func presentKnowledgeChatMaterial(_ material: KnowledgeChatMaterial) {
        let selection = knowledgePickerSelection ?? readingQueryContext(for: .selection)
        knowledgePickerSelection = nil
        route = "reader"
        guard route == "reader" else { return }
        endKnowledgeReaderQuestion()
        queryKnowledgeMaterial = material
        if selection.sourceHash == book?.sourceHash, selection.selectedText?.isEmpty == false {
            queryKnowledgeSourceSelection = selection
            queryScope = .selection
        }
        readingCompanionTab = "chat"
        readingCompanionVisible = true
        readingCompanionRevealRequest = UUID()
    }
}

struct KnowledgeChatMaterialView: View {
    @EnvironmentObject var store: AppStore
    let material: KnowledgeChatMaterial

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let sources = material.selectedSources {
                if let comparisons = material.priorComparisons, !comparisons.isEmpty {
                    DisclosureGroup("接着讨论 · " + (comparisons.last?.question ?? "")) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(comparisons) { prior in
                                    Text(verbatim: prior.question).font(.callout.weight(.semibold))
                                    Text(verbatim: prior.modelText).font(.callout).textSelection(.enabled)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 150)
                    }.font(.caption).accessibilityIdentifier("knowledge.chat.priorComparisons")
                }
                if sources.count > 3 {
                    ScrollView { sourceRows(sources) }.frame(height: 130)
                } else {
                    sourceRows(sources)
                }
            } else {
                materialRow("旧理解", icon: KnowledgeWorkspaceView.icon,
                            title: material.messageID == nil ? material.entryTitle : material.label,
                            summary: material.text, identifier: "chat-knowledge-material", remove: {
                                store.queryKnowledgeMaterial = nil
                            })
            }
            if store.queryReadingScope == .selection, let text = store.queryReadingContext.selectedText, !text.isEmpty {
                materialRow("原文", icon: "text.quote", title: store.book?.title ?? "",
                            summary: text, identifier: "chat-knowledge-source", remove: {
                                store.queryScope = .page
                            })
            } else {
                Label(store.queryScopePreview, systemImage: "book").font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("chat-knowledge-source")
            }
        }.padding(8).background(Palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func sourceRows(_ sources: [KnowledgeChatSource]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(sources) { item in
                materialRow(item.source.isScan ? "裁图转录" : "原文", icon: item.source.isScan ? "viewfinder" : "text.quote",
                            title: item.source.bookTitle + " · " + item.source.locator, summary: item.source.text,
                            identifier: "knowledge.chat.passage." + item.id,
                            removeIdentifier: "knowledge.chat.removePassage." + item.id) {
                    store.queryKnowledgeMaterial = material.removingSource(id: item.id)
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func materialRow(_ kind: String, icon: String, title: String, summary: String,
                             identifier: String, removeIdentifier: String? = nil, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundStyle(Palette.accent).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(kind + " · " + title).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                Text(verbatim: String(summary.prefix(220))).font(.callout).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button(action: remove) { Image(systemName: "xmark").frame(width: 24, height: 24) }
                .buttonStyle(ReadingQuietButtonStyle()).help("移除" + kind)
                .accessibilityLabel("移除" + kind + " · " + title)
                .accessibilityIdentifier(removeIdentifier ?? (identifier + "-remove")).disabled(store.isQueryBusy)
        }.accessibilityElement(children: .contain).accessibilityIdentifier(identifier)
    }
}
