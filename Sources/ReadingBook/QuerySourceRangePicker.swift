import SwiftUI
import ReadingCore

struct QueryChapterRangeDraft {
    let owner: WorkspacePickerOwner
    let range: ReadingQueryRange
}

/// Editing this form changes no permission until the reader presses Apply.
struct QuerySourceRangePicker: View {
    @EnvironmentObject private var store: AppStore
    var apply: (ReadingQueryRange) -> Void
    var cancel: () -> Void
    var review: (PDFChapterReviewTarget, ReadingQueryRange) -> Void
    @State private var byChapter = false
    @State private var firstPage = ""
    @State private var lastPage = ""
    @State private var catalog: ReadingQueryChapterCatalog?
    @State private var firstChapter = ""
    @State private var lastChapter = ""
    @State private var error: String?
    private var chapters: [ReadingQueryChapterCatalog.Chapter] { catalog?.chapters ?? [] }
    private var ends: [ReadingQueryChapterCatalog.Chapter] {
        guard let start = chapters.firstIndex(where: { $0.id == firstChapter }) else { return [] }
        return chapters[start...].filter { $0.level == chapters[start].level }
    }
    private var chapterLocation: Result<String, Error>? {
        guard byChapter, let catalog, !chapters.isEmpty else { return nil }
        return Result { try catalog.location(from: firstChapter, through: lastChapter) }
    }
    private var pageChoice: ReadingQueryRange? {
        guard let first = Int(firstPage), let last = Int(lastPage), first > 0, last >= first,
              store.book?.units.contains(where: { $0.page == first }) == true,
              store.book?.units.contains(where: { $0.page == last }) == true else { return nil }
        return .init(pageStart: first, pageEnd: last)
    }
    var body: some View {
        let location = chapterLocation
        let validChapters = (try? location?.get()) != nil
        let choice: ReadingQueryRange? = byChapter
            ? (validChapters ? .init(chapterStartID: firstChapter, chapterEndID: lastChapter) : nil)
            : pageChoice
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                mode("页码", selected: !byChapter) { byChapter = false }
                    .accessibilityIdentifier("query-range-mode-pages")
                mode("章节", selected: byChapter) { byChapter = true }
                    .accessibilityIdentifier("query-range-mode-chapters")
            }
            if byChapter {
                if catalog == nil && error == nil { ProgressView("读取目录…").frame(minHeight: 80) }
                else if chapters.isEmpty { Text(error ?? "还没有可信的章节目录，可以先按页码选择。").foregroundStyle(.secondary).padding(.vertical, 16) }
                else {
                    chapterMenu("从", selection: $firstChapter, values: chapters)
                    chapterMenu("到", selection: $lastChapter, values: ends)
                    if let location {
                        switch location {
                        case .success(let label):
                            chapterStatus(label, isError: false)
                        case .failure(let error):
                            chapterStatus(error.localizedDescription, isError: true)
                            if let issue = error as? PDFChapterBoundaryIssue {
                                Button {
                                    review(issue.target, .init(chapterStartID: firstChapter, chapterEndID: lastChapter))
                                } label: {
                                    Label("查看章首", systemImage: "book")
                                }
                                .buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
                                .accessibilityIdentifier("query-range-review-boundary")
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: 12) {
                    Text("从"); TextField("起始页", text: $firstPage).textFieldStyle(.roundedBorder).accessibilityIdentifier("query-range-first-page")
                    Text("到"); TextField("结束页", text: $lastPage).textFieldStyle(.roundedBorder).accessibilityIdentifier("query-range-last-page")
                }.font(.system(size: 15)).padding(.vertical, 12)
            }
            HStack {
                Button("返回") { cancel() }.buttonStyle(ReadingQuietButtonStyle())
                Spacer()
                Button("使用这个范围") { if let choice { apply(choice) } }
                    .buttonStyle(ReadingActionButtonStyle()).disabled(choice == nil)
                    .accessibilityIdentifier("query-range-apply").help("只允许这次提问读取所选范围；不会自动开始生成")
            }
        }.padding(12)
            .onAppear {
                let saved = store.pendingChapterRangeSelection ?? store.querySourceRange
                byChapter = saved?.kind == .chapters
                firstPage = String(saved?.pageStart ?? store.selectedUnit?.page ?? 1)
                lastPage = String(saved?.pageEnd ?? store.selectedUnit?.page ?? 1)
                firstChapter = saved?.chapterStartID ?? ""; lastChapter = saved?.chapterEndID ?? ""
            }
            .task(id: byChapter) {
                guard byChapter, catalog == nil else { return }
                error = nil
                do {
                    let result = try await store.readingQueryChapterCatalog()
                    guard !Task.isCancelled else { return }
                    guard let result else { error = "请先打开原书。"; return }
                    if firstChapter.isEmpty {
                        firstChapter = (result.chapters.first(where: \.isComplete) ?? result.chapters.first)?.id ?? ""
                        lastChapter = firstChapter
                    }
                    catalog = result
                } catch is CancellationError { }
                catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
    }
    private func chapterStatus(_ text: String, isError: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle" : "checkmark.circle")
            Text(text).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(isError ? Palette.copper : .secondary)
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
        .accessibilityIdentifier(isError ? "query-range-chapter-error" : "query-range-chapter-location")
    }

    private func mode(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity, minHeight: 38) }
            .buttonStyle(ReadingQuietButtonStyle()).background(selected ? Palette.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 12))
            .help("按\(title)选择范围")
    }
    private func chapterMenu(_ title: String, selection: Binding<String>, values: [ReadingQueryChapterCatalog.Chapter]) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Menu {
                ForEach(values) { chapter in
                    Button(chapter.title + (chapter.isComplete ? "" : " · 待核")) {
                        selection.wrappedValue = chapter.id
                        if title == "从", !ends.contains(where: { $0.id == lastChapter }) { lastChapter = firstChapter }
                    }
                }
            } label: {
                HStack { Text(values.first(where: { $0.id == selection.wrappedValue })?.title ?? "选择章节").lineLimit(2); Spacer(); Image(systemName: "chevron.down") }
                    .padding(10).frame(maxWidth: .infinity, minHeight: 44)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                .background(Palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                .help("选择\(title == "从" ? "起始" : "结束")章节")
                .accessibilityIdentifier(title == "从" ? "query-range-start-chapter" : "query-range-end-chapter")
        }
    }
}
