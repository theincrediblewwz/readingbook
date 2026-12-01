import ReadingCore
import SwiftUI

struct KnowledgeReaderSavebackButton: View {
    @EnvironmentObject private var store: AppStore
    let bookID: String
    let messageID: String
    var leaveHistory: (() -> Void)?
    @State private var saved = false
    @State private var request: ReaderSavebackRequest?

    var body: some View {
        let title = saved ? "已记回原摘记" : "记回原摘记"
        Button {
            request = ReaderSavebackRequest(store: store, messageID: messageID)
        } label: {
            Label(title, systemImage: saved ? "checkmark" : "tray.and.arrow.down")
                .font(.system(size: 13, weight: .medium)).lineLimit(1).frame(minHeight: 32)
        }
        .buttonStyle(ReadingQuietButtonStyle())
        .disabled(store.bookID != bookID || store.storageState.working)
        .help("预览这次提问、回答和出处")
        .accessibilityLabel(title)
        .accessibilityIdentifier("knowledge-reader-saveback-" + messageID)
        .knowledgeReaderSaveback(request: $request, saved: $saved, store: store, leaveHistory: leaveHistory)
    }
}

extension View {
    func knowledgeReaderSaveback(request: Binding<ReaderSavebackRequest?>, saved: Binding<Bool>,
                                 store: AppStore, leaveHistory: (() -> Void)? = nil) -> some View {
        sheet(item: request) { selection in
            KnowledgeReaderSavebackSheet(request: selection, saved: saved, showArticle: { preview in
                guard selection.matches(store), store.openKnowledgeArticleBody(preview.entryID, locating: .init(preview)) else { return false }
                request.wrappedValue = nil
                leaveHistory?()
                return true
            })
            .environmentObject(store)
        }
    }
}

struct ReaderSavebackRequest: Identifiable {
    let owner: WorkspacePickerOwner
    let route: String
    let visitID: UUID?
    let messageID: String
    var id: UUID { owner.id }

    @MainActor init(store: AppStore, messageID: String) {
        owner = .init(store: store)
        route = store.route
        visitID = store.knowledgeReaderQuestion?.id
        self.messageID = messageID
    }

    @MainActor func matches(_ store: AppStore) -> Bool {
        owner.matches(store) && store.route == route && store.knowledgeReaderQuestion?.id == visitID
    }
}

private struct KnowledgeReaderSavebackSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let request: ReaderSavebackRequest
    @Binding var saved: Bool
    let showArticle: (KnowledgeReaderAnswerPreview) -> Bool
    @State private var preview: KnowledgeReaderAnswerPreview?
    @State private var saving = false
    @State private var error: String?
    @State private var loadID = 0
    @State private var contentHeight: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(saved ? "已记回原摘记" : "记回原摘记", systemImage: saved ? "checkmark" : "tray.and.arrow.down")
                .font(.system(size: 17, weight: .semibold))
            if let preview {
                Text(verbatim: preview.entryTitle).font(.headline).lineLimit(2)
                    .help(preview.entryTitle).accessibilityIdentifier("knowledge-reader-saveback-destination")
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(preview.isScan ? "裁图转录" : "原书引文").font(.subheadline.weight(.semibold))
                            Text(verbatim: preview.sourceQuote)
                                .padding(.leading, 10)
                                .overlay(alignment: .leading) { Capsule().fill(Palette.accent.opacity(0.5)).frame(width: 2) }
                                .accessibilityIdentifier("knowledge-reader-saveback-quotation")
                            Text(verbatim: preview.bookTitle + " · " + preview.locator)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 5) {
                            Text("你的提问").font(.subheadline.weight(.semibold))
                            Text(verbatim: preview.question)
                                .accessibilityIdentifier("knowledge-reader-saveback-question")
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text("AI 解读").font(.subheadline.weight(.semibold))
                            let text = try? AttributedString(markdown: preview.interpretationMarkdown,
                                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
                            Text(text ?? AttributedString(preview.interpretation))
                                .environment(\.openURL, OpenURLAction { _ in .discarded })
                                .accessibilityIdentifier("knowledge-reader-saveback-interpretation")
                        }
                    }
                    .textSelection(.enabled).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize).frame(height: min(contentHeight, 400))
            } else if error == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 58)
            }
            if let error {
                HStack {
                    Text(error).font(.callout).foregroundStyle(Palette.copper).textSelection(.enabled)
                    Button("重新预览") { self.error = nil; preview = nil; loadID &+= 1 }.buttonStyle(.link)
                }
            }
            HStack {
                if saved, let preview {
                    Button("查看原摘记") {
                        if !showArticle(preview) { error = store.knowledgeFollowUp?.draftWriteError ?? "请先完成当前操作，再打开摘记。" }
                    }.buttonStyle(.link)
                        .disabled(store.isQueryBusy || store.storageState.working || store.editorDirty)
                        .accessibilityIdentifier("knowledge-reader-saveback-show")
                }
                Spacer()
                Button(saved ? "完成" : "取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    .disabled(saving).accessibilityIdentifier(saved ? "knowledge-reader-saveback-finish" : "knowledge-reader-saveback-cancel")
                if let preview, !saved {
                    Button("记入摘记") { Task { await save(preview) } }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(saving || !request.matches(store) || store.storageState.working)
                        .accessibilityIdentifier("knowledge-reader-saveback-confirm")
                }
            }
        }
        .padding(20).frame(minWidth: 350, idealWidth: 520, maxWidth: 600)
        .interactiveDismissDisabled(saving)
        .onChange(of: request.matches(store)) { _, current in if !current { dismiss() } }
        .task(id: loadID) {
            guard request.matches(store), let bookID = request.owner.bookID else { dismiss(); return }
            do {
                let current = try await store.repository.previewKnowledgeReaderAnswer(bookID: bookID, messageID: request.messageID)
                guard !Task.isCancelled, request.matches(store) else { return }
                saved = current.alreadySaved
                preview = current
            } catch {
                if !Task.isCancelled, request.matches(store) { self.error = error.localizedDescription }
            }
        }
    }

    @MainActor private func save(_ preview: KnowledgeReaderAnswerPreview) async {
        guard !saving, request.matches(store), !store.storageState.working else { return }
        saving = true; error = nil
        defer { saving = false }
        do {
            _ = try await store.repository.saveKnowledgeReaderAnswer(preview)
            if request.owner.libraryRoot == store.libraryRootURL { store.knowledgeRevision &+= 1 }
            if request.matches(store) { saved = true }
        } catch {
            if request.matches(store) { self.error = error.localizedDescription }
        }
    }
}

@MainActor extension AppStore {
    func openKnowledgeArticleBody(_ entryID: String, locating answer: KnowledgeArticleAnswerLocation? = nil) -> Bool {
        guard !isQueryBusy, !storageState.working, !editorDirty, knowledgeFollowUp?.saving != true,
              restoreKnowledgeFollowUpDraft(for: entryID) else { return false }
        if knowledgeFollowUp?.isPresented == true {
            knowledgeFollowUp?.isPresented = false
            scheduleKnowledgeFollowUpDraftSave()
        }
        showKnowledgeEntry(entryID, locating: answer)
        return route == "knowledgeLibrary" && selectedKnowledgeEntryID == entryID
    }
}
