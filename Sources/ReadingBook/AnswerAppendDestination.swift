import ReadingCore
import SwiftUI

struct AnswerAppendDestination: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var typography: ReadingTypographySettings
    @Environment(\.dismiss) private var dismiss
    let composition: SavedAnswerComposition
    let owner: WorkspacePickerOwner
    @Binding var saving: Bool
    let onSaved: () -> Void

    @State private var entries: [KnowledgeEntry]?
    @State private var query = ""
    @State private var selected: KnowledgeEntry?
    @State private var preview: KnowledgeAnswerAppendPreview?
    @State private var showingAddition = false
    @State private var error: String?
    @State private var reload = 0

    private struct PreviewKey: Equatable { let entryID: String?; let revision: Int }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                if let selected {
                    HStack {
                        entryLabel(selected)
                        Spacer()
                        Button("重选摘记") { choose(nil) }
                            .buttonStyle(.link).accessibilityIdentifier("answer-append-reselect")
                    }
                    Picker("预览", selection: $showingAddition) {
                        Text("原摘记全文").tag(false)
                        Text("将追加的内容").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize().disabled(preview == nil)
                    if let preview {
                        previewBody(preview).id(showingAddition)
                    } else if error == nil { ProgressView().controlSize(.small) }
                    Spacer(minLength: 0)
                } else {
                    TextField("搜索摘记标题或书名", text: $query)
                        .textFieldStyle(.roundedBorder).accessibilityIdentifier("answer-append-search")
                    if let entries {
                        choices(entries)
                    } else if error == nil { ProgressView().controlSize(.small) }
                }
                if let error {
                    HStack {
                        Text(verbatim: error).font(.callout).foregroundStyle(Palette.copper)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("重新载入") { reload += 1 }
                            .buttonStyle(.link).accessibilityIdentifier("answer-append-reload")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, ReadingLayout.panelPadding).padding(.vertical, 14)
            .disabled(saving)
            Divider().opacity(0.5)
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("answer-append-cancel").disabled(saving)
                Spacer()
                if preview?.alreadySaved == true {
                    Label("已在这篇摘记中", systemImage: "checkmark").font(.callout).foregroundStyle(.secondary)
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("确认追加") { save() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(preview == nil || saving || store.isBusy || !owner.matches(store))
                        .accessibilityIdentifier("answer-append-confirm")
                }
            }.controlSize(.large).frame(minHeight: ReadingLayout.controlHeight)
                .padding(.horizontal, ReadingLayout.panelPadding).padding(.vertical, 12)
        }
        .task(id: PreviewKey(entryID: selected?.id, revision: reload)) { await load() }
    }

    @ViewBuilder private func choices(_ entries: [KnowledgeEntry]) -> some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = term.isEmpty ? entries : entries.filter { $0.title.localizedStandardContains(term) || sourceBook($0).localizedStandardContains(term) }
        if matches.isEmpty {
            Text(entries.isEmpty ? "知识库里还没有摘记，可以先新建一篇。" : "没有找到匹配的摘记。")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(matches) { entry in
                        Button { choose(entry) } label: {
                            HStack {
                                entryLabel(entry)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
                        }.buttonStyle(ReadingQuietButtonStyle())
                            .accessibilityIdentifier("answer-append-target-" + entry.id)
                    }
                }
            }
        }
    }

    private func sourceBook(_ entry: KnowledgeEntry) -> String {
        store.books.first(where: { $0.id == entry.originBookID })?.title
            ?? entry.citations.first(where: { $0.bookID == entry.originBookID })?.bookTitle ?? "原书未在书库"
    }

    private func entryLabel(_ entry: KnowledgeEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: entry.title).font(.headline).lineLimit(2)
            Text(sourceBook(entry) + " · " + entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func previewBody(_ preview: KnowledgeAnswerAppendPreview) -> some View {
        let source = showingAddition ? preview.addition : preview.target.markdown
        let bookID = showingAddition ? composition.bookID : preview.target.entry.originBookID
        if source.utf16.count > KnowledgeAnswerReadingWindow.rendererLimit {
            MarkdownSourceSelector(source: source, font: typography.nsFont(for: .notes)) { _, _ in }
        } else {
            let rendered = ChatMarkdownBody.prepare(source, bookID: bookID, project: store.books.first { $0.id == bookID })
            if rendered.utf16.count > KnowledgeAnswerReadingWindow.rendererLimit {
                MarkdownSourceSelector(source: source, font: typography.nsFont(for: .notes)) { _, _ in }
            } else {
                ScrollView {
                    ChatMarkdownBody(markdown: rendered, context: .notes, presentationActiveOverride: true)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func choose(_ entry: KnowledgeEntry?) {
        preview = nil; error = nil; showingAddition = false; selected = entry
    }

    private func load() async {
        let target = selected?.id
        error = nil
        do {
            if let target {
                preview = nil
                let value = try await store.repository.previewAnswerAppend(composition, to: target)
                guard !Task.isCancelled, owner.matches(store), selected?.id == target else { return }
                preview = value
            } else {
                let listing = try await store.repository.listKnowledge()
                guard !Task.isCancelled, owner.matches(store), selected == nil else { return }
                entries = listing.entries
                if let issue = listing.issues.first { error = issue.message }
            }
        } catch {
            if !Task.isCancelled, owner.matches(store), selected?.id == target { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard let current = preview, selected?.id == current.target.entry.id,
              owner.matches(store), !saving, !store.isBusy else { return }
        saving = true
        Task {
            let saved = await store.saveAnswerComposition(composition, title: composition.suggestedTitle, appendingTo: current) { error in
                self.error = error; preview = nil
            }
            saving = false
            if saved, owner.matches(store) { onSaved(); dismiss() }
        }
    }
}
