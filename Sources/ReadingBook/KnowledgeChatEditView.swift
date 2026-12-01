import ReadingCore
import SwiftUI

struct KnowledgeChatEditView: View {
    @EnvironmentObject private var store: AppStore
    let bookID: String
    let message: ChatMessage
    let material: KnowledgeChatMaterial
    let edit: KnowledgeChatEdit
    @State private var viewing = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Label(statusLabel, systemImage: edit.status == .applied ? "checkmark.circle" : "square.and.pencil")
                    .font(.headline)
                Spacer(minLength: 6)
                Button("查看条目") { viewing = true }.buttonStyle(.link)
                    .accessibilityIdentifier("knowledge-edit-target-" + message.id)
            }
            Text(verbatim: material.entryTitle).font(.subheadline).foregroundStyle(.secondary)
            if edit.status == .pending {
                if let previous = edit.original {
                    Text("原措辞").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: previous)
                }
                Text(edit.original == nil ? "建议补充" : "建议改为").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: edit.text).textSelection(.enabled)
                    .accessibilityIdentifier("knowledge-edit-text-" + message.id)
                if let anchor = message.knowledgeChatSourceAnchor {
                    Label("随附这次选中的原文", systemImage: "text.quote").font(.caption).foregroundStyle(.secondary)
                        .help(anchor.quote)
                }
                HStack {
                    Spacer()
                    Button("不更改") { decide(approve: false) }
                        .accessibilityIdentifier("knowledge-edit-cancel-" + message.id)
                    Button("同意修改") { decide(approve: true) }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("knowledge-edit-confirm-" + message.id)
                }
                .disabled(busy || store.bookID != bookID || store.storageState.working || store.isQueryBusy)
            }
            if let error {
                Text(error).foregroundStyle(Palette.copper).font(.callout).textSelection(.enabled)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $viewing) {
            KnowledgeEditTargetView(material: material, repository: store.repository, root: store.libraryRootURL)
        }
    }

    private var statusLabel: String {
        switch edit.status {
        case .pending: "要更新这篇摘记吗？"
        case .applied: "已更新摘记"
        case .declined: "已保留原文"
        }
    }

    private func decide(approve: Bool) {
        guard !busy, store.bookID == bookID, !store.storageState.working, !store.isQueryBusy else { return }
        let owner = WorkspacePickerOwner(store: store)
        let repository = store.repository
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let updated = try await repository.decideKnowledgeChatEdit(bookID: bookID, messageID: message.id,
                    expected: edit, approve: approve)
                guard owner.matches(store) else { return }
                store.publish(updated)
                if approve { store.knowledgeRevision &+= 1 }
            } catch {
                if owner.matches(store) { self.error = error.localizedDescription }
            }
        }
    }
}

private struct KnowledgeEditTargetView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var typography: ReadingTypographySettings
    let material: KnowledgeChatMaterial
    let repository: LibraryRepository
    let root: URL
    @State private var snapshot: KnowledgeEntrySnapshot?
    @State private var error: String?
    @State private var requestID = UUID()
    @StateObject private var rawSession = NoteMarkdownEditorSession()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: snapshot?.entry.title ?? material.entryTitle).font(.title3.weight(.semibold))
                    .accessibilityIdentifier("knowledge-edit-target-title")
                Spacer()
                Button("返回回答") { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("knowledge-edit-target-close")
            }
            if let snapshot {
                if snapshot.contentHash != material.contentHash {
                    Text("这篇摘记已有新版本。").foregroundStyle(Palette.copper).font(.callout)
                }
                Divider()
                if snapshot.markdown.utf16.count > KnowledgeAnswerReadingWindow.rendererLimit {
                    NoteMarkdownEditor(session: rawSession, markdown: .constant(snapshot.markdown), libraryRoot: root,
                        bookID: nil, documentID: material.entryID, font: typography.nsFont(for: .notes),
                        expanded: false, editable: false, visible: true)
                } else {
                    let focus: ReaderAnswerFocus? = if snapshot.contentHash == material.contentHash,
                        let book = material.bookID, let answer = material.messageID {
                        .init(requestID: requestID, key: book + "/" + answer, field: "interpretation", match: "")
                    } else { nil }
                    ScrollView {
                        ChatMarkdownBody(markdown: snapshot.markdown, context: .notes, presentationActiveOverride: true,
                                         readerAnswerFocus: focus)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if let error { Text(error).foregroundStyle(Palette.copper) }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .padding(18).frame(minWidth: 350, idealWidth: 640, minHeight: 260, idealHeight: 480)
        .task(id: store.knowledgeRevision) {
            do {
                let latest = try await repository.readKnowledge(material.entryID)
                if !Task.isCancelled { snapshot = latest; error = nil }
            } catch { if !Task.isCancelled { snapshot = nil; self.error = error.localizedDescription } }
        }
        .onChange(of: store.libraryRootURL) { _, newValue in if newValue != root { dismiss() } }
    }
}
