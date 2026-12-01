import AppKit
import ReadingCore
import SwiftUI

struct KnowledgeEvidenceVisit {
    let root: URL
    let entryID: String
    let bookID: String
    var question: KnowledgeReaderQuestion? = nil
}

struct KnowledgeArticleAnswerLocation: Identifiable, Sendable {
    let id = UUID()
    let entryID: String
    let bookID: String?
    let messageID: String
    let sourceURL: URL?
    let locator: String
    let isScan: Bool
    let searchHit: KnowledgeReaderAnswerHit?
    let question: String
    let interpretationExcerpt: String?

    init(_ hit: KnowledgeReaderAnswerHit) {
        entryID = hit.entryID; bookID = hit.bookID; messageID = hit.messageID
        sourceURL = hit.sourceURL; locator = hit.locator; isScan = hit.isScan; searchHit = hit
        question = hit.question; interpretationExcerpt = nil
    }
    init(_ preview: KnowledgeReaderAnswerPreview) {
        entryID = preview.entryID; bookID = preview.bookID; messageID = preview.messageID
        sourceURL = preview.sourceURL; locator = preview.locator; isScan = preview.isScan; searchHit = nil
        question = preview.question; interpretationExcerpt = String(preview.interpretation.prefix(480))
    }
    var focus: ReaderAnswerFocus {
        .init(requestID: id, key: (bookID ?? "saved") + "/" + messageID,
              field: searchHit?.field == .interpretation ? "interpretation" : "question", match: searchHit?.match ?? "")
    }
}

struct KnowledgeReaderQuestion {
    let id = UUID()
    var messageIDs = Set<String>()
    var focus: KnowledgeReadingFocus
    let scope: ReadingQueryScope
    let context: ReadingContext

    init?(focus: KnowledgeReadingFocus?, book: BookProject, unit: SourceUnit, anchor: SourceAnchor?) {
        guard let focus, focus.matches(book) else { return nil }
        self.focus = focus
        if focus.isScan {
            scope = .page
            context = .init(sourceHash: book.sourceHash, unitID: unit.id, page: unit.page)
        } else {
            guard let anchor, anchor.unitID == unit.id else { return nil }
            scope = .selection
            context = .init(sourceHash: book.sourceHash, unitID: unit.id,
                selectedText: anchor.quote, selectedPrefix: anchor.prefix, selectedSuffix: anchor.suffix,
                page: unit.page, selectedSourceAnchor: anchor)
        }
    }
}

struct KnowledgeSourceSelection: Identifiable {
    let id = UUID()
    let source: KnowledgeFollowUpSource
}

extension AppStore {
    func resetKnowledgeSearchPosition() {
        knowledgeExpandedSearchEntries.removeAll()
        knowledgeListScroll = ReadingScrollMemory()
    }

    var canReturnToKnowledge: Bool {
        guard let visit = knowledgeEvidenceVisit else { return false }
        return route == "reader" && visit.root == libraryRootURL && visit.bookID == bookID
    }

    func showKnowledgeEntry(_ id: String, locating answer: KnowledgeArticleAnswerLocation? = nil) {
        knowledgeSourceRequestID = nil
        selectedKnowledgeEntryID = id
        route = "knowledgeLibrary"
        if route == "knowledgeLibrary" { knowledgeAnswerLocation = answer }
    }

    func selectKnowledgeSource(_ anchor: SourceAnchor) {
        guard route == "reader", let book else { return }
        do {
            knowledgeSourceSelection = .init(source: .quotation(try KnowledgeCitation(anchor: anchor, in: book)))
            route = "knowledgeLibrary"
        } catch { errorMessage = error.localizedDescription }
    }

    func selectKnowledgeScan(_ review: PDFSavedReview, bookID: String, owner: WorkspacePickerOwner) throws {
        guard owner.matches(self), !isSavingDocument, !storageState.working, !editorDirty else {
            throw ReadingError.invalid("请先保存当前编辑，再加入摘记。")
        }
        guard let book = books.first(where: { $0.id == bookID }) else {
            throw ReadingError.invalid("请确认原书仍在当前书库。")
        }
        let source = try KnowledgeFollowUpSource.SavedScan(review: review, book: book)
        route = "knowledgeLibrary"
        guard route == "knowledgeLibrary" else { return }
        knowledgeSourceSelection = .init(source: .scan(source))
    }

    func openListedKnowledgeSource(_ source: KnowledgeSourceReference, in entryID: String) async {
        guard let owner = activeKnowledgeSourceOwner, owner.entryID == entryID else { return }
        await openKnowledgeSource(source, from: owner)
    }

    func openBookNote(for entry: KnowledgeEntry) async {
        guard !editorDirty, let original = books.first(where: { $0.id == entry.originBookID }),
              original.activeDocuments.contains(where: { $0.sharedKnowledgeID == entry.id }),
              canOpenBookForReading(original.id) else { return }
        let root = libraryRootURL
        if bookID != original.id { await selectBook(original.id, preferredRoute: "reader") }
        guard libraryRootURL == root, bookID == original.id, !editorDirty,
              let note = book?.activeDocuments.first(where: { $0.sharedKnowledgeID == entry.id }) else { return }
        route = "reader"
        await openDocument(note)
    }

    func returnToKnowledge() {
        guard canReturnToKnowledge, let visit = knowledgeEvidenceVisit else { return }
        knowledgeEvidenceVisit = nil
        if let turnID = visit.question?.focus.turnID, knowledgeFollowUp?.entryID == visit.entryID,
           knowledgeFollowUp?.turns.contains(where: { $0.id == turnID }) == true {
            knowledgeFollowUp?.selectedTurnID = turnID
            knowledgeFollowUp?.isPresented = true
        }
        let location = knowledgeAnswerLocation.flatMap { $0.entryID == visit.entryID && visit.question == nil ? $0 : nil }
        showKnowledgeEntry(visit.entryID, locating: location)
    }
}

struct KnowledgeWorkspaceView: View {
    static let icon = "tray.2"
    @EnvironmentObject private var store: AppStore
    @State private var entries: [KnowledgeEntry] = []
    @State private var snapshot: KnowledgeEntrySnapshot?
    @State private var chatTextSelection: (entry: String, hash: String, location: UUID?, text: String)?
    @State private var verifiedAnswer: (lookup: AnswerLookup, window: KnowledgeAnswerReadingWindow)?
    @State private var unavailableAnswer: AnswerLookup?
    @State private var scanReferences: [KnowledgeScanReference] = []
    @State private var loadError: String?
    @State private var listed: LoadKey?
    @State private var searchResult: SearchResult?
    @State private var readError: String?
    @State private var loading = true
    @State private var editing = false
    @State private var showingSources = false
    @State private var showingFilters = false
    @State private var addingSource = false
    @State private var openingSearchHit = false
    @State private var previewKey: PreviewKey?
    @State private var previewSources: [KnowledgeSourceChoice: KnowledgeFollowUpSource] = [:]

    private struct PreviewKey: Hashable {
        let load: LoadKey
        let choices: [KnowledgeSourceChoice]
    }

    private var loadKey: LoadKey { .init(root: store.libraryRootURL, revision: store.knowledgeRevision) }
    private var searchScope: SearchScope {
        .init(term: store.knowledgeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines), filter: store.knowledgeSourceFilter)
    }
    private var searchKey: SearchKey? {
        let scope = searchScope
        guard listed == loadKey, scope.isActive else { return nil }
        return .init(load: loadKey, scope: scope)
    }
    private var currentSearch: SearchResult? {
        guard let searchKey, let searchResult, searchResult.key == searchKey else { return nil }
        return searchResult
    }

    private var visibleEntries: [KnowledgeEntry] {
        if !searchScope.isActive { return entries }
        guard let currentSearch else { return [] }
        return entries.filter { currentSearch.matches.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let selection = store.knowledgeSourceSelection { sourceSelectionBanner(selection) }
            VStack(alignment: .leading, spacing: 0) {
                Label("跨书知识库", systemImage: Self.icon)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 19).frame(height: 51)
                Divider().opacity(0.7)
                GeometryReader { bounds in
                    HStack(alignment: .top, spacing: 0) {
                        sidebar.frame(width: min(246, max(174, bounds.size.width * 0.25)))
                        Divider().opacity(0.7)
                        detail
                    }
                }
            }
            .readingGlass(radius: 22, prominent: true)
        }
        .padding(.horizontal, 20).padding(.top, 78).padding(.bottom, 20)
        .task(id: loadKey) { await refresh() }
        .task(id: searchKey) { if let searchKey { await search(searchKey) } }
        .task(id: ReadKey(load: loadKey, id: store.selectedKnowledgeEntryID)) { await loadSelection() }
        .onChange(of: store.selectedKnowledgeEntryID) { _, _ in showingSources = false }
        .sheet(isPresented: $editing) {
            if let snapshot {
                KnowledgeBodyEditor(snapshot: snapshot, root: store.libraryRootURL) {
                    self.snapshot = $0
                }
            }
        }
    }

    private struct LoadKey: Hashable {
        let root: URL
        let revision: Int
    }
    private struct ReadKey: Hashable {
        let load: LoadKey
        let id: String?
    }
    private struct SearchScope: Hashable {
        let term: String
        let filter: KnowledgeSourceFilter
        var isActive: Bool { !term.isEmpty || filter.isActive }
    }
    private struct SearchKey: Hashable {
        let load: LoadKey
        let scope: SearchScope
    }
    private struct SearchResult {
        let key: SearchKey
        let matches: Set<String>
        let sourceMatches: [String: [KnowledgeSearchHit]]
        let answerMatches: [String: [KnowledgeReaderAnswerHit]]
        let unreadable: Int
    }

    private struct AnswerLookup: Hashable {
        let requestID: UUID
        let entryID: String
        let contentHash: String
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("查找标题、正文或出处", text: $store.knowledgeSearchQuery)
                        .textFieldStyle(.plain).accessibilityIdentifier("knowledge-search")
                    if !store.knowledgeSearchQuery.isEmpty {
                        Button { store.knowledgeSearchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                    }
                }.font(.system(size: 13)).padding(.horizontal, 9).frame(height: 32)
                    .background(Palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                Button { showingFilters.toggle() } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(store.knowledgeSourceFilter.isActive ? Palette.accent : Palette.ink)
                        .frame(width: 32, height: 32)
                        .background(Palette.accent.opacity(store.knowledgeSourceFilter.isActive ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(ReadingQuietButtonStyle(radius: 8)).help("按来源书和出处类型筛选")
                    .accessibilityLabel("筛选出处").accessibilityIdentifier("knowledge-filter-open")
                    .accessibilityValue(store.knowledgeSourceFilter.isActive ? "已筛选" : "全部")
                    .popover(isPresented: $showingFilters, arrowEdge: .bottom) {
                        KnowledgeSourceFilterPopover(filter: $store.knowledgeSourceFilter, books: filterBooks)
                    }
            }
            if store.knowledgeSourceFilter.isActive { filterSummary }
            resultsList
            if let count = currentSearch?.unreadable, count > 0 {
                Text("有 \(count) 篇摘记的正文暂时无法搜索。")
                    .font(.caption).foregroundStyle(Palette.copper)
            }
            if let loadError {
                Text(loadError).font(.caption).foregroundStyle(Palette.copper).textSelection(.enabled)
            }
        }.padding(12).frame(maxHeight: .infinity, alignment: .top)
            .background(Palette.ink.opacity(0.025))
            .accessibilityIdentifier("knowledge-index-pane")
    }

    private var filterBooks: [KnowledgeFilterBook] {
        var titles: [String: String] = [:]
        for entry in entries {
            for citation in entry.citations where titles[citation.bookID] == nil {
                titles[citation.bookID] = citation.bookTitle
            }
        }
        for book in store.books where titles[book.id] != nil || book.pdfQuoteReviews?.isEmpty == false {
            titles[book.id] = book.title
        }
        let counts = Dictionary(grouping: titles.values, by: { $0 }).mapValues(\.count)
        let books = Dictionary(store.books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return titles.map { id, title in
            let detail: String? = if counts[title, default: 0] > 1 {
                books[id].map { $0.originalName + " · " + $0.importedAt.formatted(date: .abbreviated, time: .shortened) } ?? "已保存的出处"
            } else { nil }
            return KnowledgeFilterBook(id: id, title: title, detail: detail)
        }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private var filterSummary: some View {
        let filter = store.knowledgeSourceFilter
        let bookTitle = filter.bookID.flatMap { id in
            store.books.first(where: { $0.id == id })?.title
                ?? entries.lazy.flatMap(\.citations).first(where: { $0.bookID == id })?.bookTitle
        }
        return HStack(spacing: 5) {
            if filter.bookID != nil { Text(bookTitle ?? "所选来源书").lineLimit(1) }
            if filter.bookID != nil && filter.kind != .all { Text("·").accessibilityHidden(true) }
            if filter.kind != .all { Text(filter.kind.title).fixedSize() }
            Spacer(minLength: 2)
            Button { store.knowledgeSourceFilter = .init() } label: {
                Image(systemName: "xmark").padding(3)
            }.buttonStyle(.plain).accessibilityLabel("清除筛选").accessibilityIdentifier("knowledge-filter-clear")
        }.font(.caption).foregroundStyle(Palette.accent).padding(.horizontal, 8).padding(.vertical, 4)
            .background(Palette.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityElement(children: .contain).accessibilityIdentifier("knowledge-filter-active")
    }

    @ViewBuilder private var resultsList: some View {
        let rows = visibleEntries
        if (loading && listed != loadKey) || (searchKey != nil && currentSearch == nil) {
            ProgressView().controlSize(.small).padding(8).accessibilityLabel("正在查找摘记")
        } else if rows.isEmpty, searchScope.isActive {
            Text("没有匹配的摘记").font(.callout).foregroundStyle(.secondary).padding(8)
                .accessibilityIdentifier("knowledge-search-empty")
        } else if !rows.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(rows) { entry in entryRow(entry) }
                }.scrollTargetLayout()
            }.modifier(ReadingScrollRestoration(scroll: store.knowledgeListScroll, rowIDs: rows.map(\.id)))
                .id(searchScope)
        }
    }

    private func entryRow(_ entry: KnowledgeEntry) -> some View {
        let selected = store.selectedKnowledgeEntryID == entry.id
        let hits = currentSearch?.sourceMatches[entry.id] ?? []
        let answers = currentSearch?.answerMatches[entry.id] ?? []
        let expanded = store.knowledgeExpandedSearchEntries.contains(entry.id)
        let shownAnswers = expanded ? answers.count : min(hits.isEmpty ? 3 : 2, answers.count)
        let shown = expanded ? hits.count : min(3 - shownAnswers, hits.count)
        return VStack(alignment: .leading, spacing: 4) {
            Button { store.showKnowledgeEntry(entry.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title).font(.system(size: 14, weight: selected ? .semibold : .medium)).lineLimit(2)
                    KnowledgeEntrySourceLabel(entry: entry)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9).padding(.vertical, 8).contentShape(Rectangle())
                    .background(Palette.accent.opacity(selected ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(ReadingQuietButtonStyle(radius: 8)).accessibilityIdentifier("knowledge-entry-" + entry.id)
                .accessibilityAddTraits(selected ? .isSelected : [])
            if let key = currentSearch?.key, !hits.isEmpty || !answers.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(answers.prefix(shownAnswers)) { answer in
                        answerHitRow(answer, key: key)
                    }
                    ForEach(Array(hits.prefix(shown).enumerated()), id: \.element.id) { index, hit in
                        searchHitRow(hit, entryID: entry.id, index: index, key: key)
                    }
                    if hits.count + answers.count > 3 {
                        Button(expanded ? "收起其余结果" : "另有 \(hits.count + answers.count - 3) 处") {
                            if expanded { store.knowledgeExpandedSearchEntries.remove(entry.id) }
                            else { store.knowledgeExpandedSearchEntries.insert(entry.id) }
                        }.buttonStyle(.link).font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
                            .accessibilityIdentifier("knowledge-search-more-" + entry.id)
                    }
                }.padding(.leading, 8).padding(.bottom, 6)
            }
        }
    }

    private func answerHitRow(_ hit: KnowledgeReaderAnswerHit, key: SearchKey) -> some View {
        let field = hit.field == .interpretation ? (hit.isSavedPassage ? "回答内容" : "AI 解读") : "读者提问"
        let source = [store.books.first(where: { $0.id == hit.bookID })?.title, hit.locator]
            .compactMap { $0 }.joined(separator: " · ")
        return Button {
            guard currentSearch?.key == key, store.route == "knowledgeLibrary" else { return }
            store.showKnowledgeEntry(hit.entryID, locating: .init(hit))
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Label(field, systemImage: "text.bubble").fixedSize()
                    Text(hit.locator).lineLimit(1).truncationMode(.middle)
                }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Text("\(hit.before)\(Text(hit.match).bold().foregroundStyle(Palette.accent))\(hit.after)")
                    .font(.system(size: 13)).multilineTextAlignment(.leading).lineLimit(3)
            }.padding(.horizontal, 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(ReadingQuietButtonStyle(radius: 8))
            .help("\(source)\n\(hit.question)")
            .accessibilityLabel("\(field) · \(source) · \(hit.before)\(hit.match)\(hit.after)")
            .accessibilityHint("在摘记中定位这条回答")
            .accessibilityIdentifier("knowledge-answer-hit-" + (hit.isSavedPassage ? hit.id : hit.messageID))
    }

    private func searchHitRow(_ hit: KnowledgeSearchHit, entryID: String, index: Int, key: SearchKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            searchHitLink(hit, entryID: entryID, index: index, key: key)
            searchHitActions(hit, entryID: entryID, index: index, key: key)
        }.padding(.horizontal, 8).padding(.vertical, 5)
            .background(Palette.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func searchHitLink(_ hit: KnowledgeSearchHit, entryID: String, index: Int, key: SearchKey) -> some View {
        let sourceDescription = "\(hit.bookTitle) · \(hit.locator)\n\(hit.before)\(hit.match)\(hit.after)"
        return Button { openSearchHit(hit, in: entryID, key: key) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(hit.before)\(Text(hit.match).bold().foregroundStyle(Palette.accent))\(hit.after)")
                    .font(.system(size: 13)).lineLimit(3).multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    Image(systemName: hit.isScan ? "viewfinder" : "book").foregroundStyle(Palette.accent).accessibilityHidden(true)
                    Text(hit.bookTitle).lineLimit(1)
                    Spacer(minLength: 2)
                    Image(systemName: "arrow.up.right").accessibilityHidden(true)
                }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(ReadingQuietButtonStyle(radius: 8)).disabled(openingSearchHit)
            .help(hit.isScan ? "\(sourceDescription)\n对照文字层与复核裁图" : sourceDescription)
            .accessibilityLabel("\(hit.isScan ? "打开裁图" : "打开原句") · \(sourceDescription)")
            .accessibilityHint(searchSourceLabel(hit))
            .accessibilityIdentifier("knowledge-search-source-\(entryID)-\(index + 1)")
    }

    private func searchHitActions(_ hit: KnowledgeSearchHit, entryID: String, index: Int, key: SearchKey) -> some View {
        let draft = store.knowledgeFollowUp.flatMap { $0.isPresented || $0.entryID == entryID ? $0 : nil }
        let selected = hit.selectionID.map { draft?.citationIDs.contains($0) == true } ?? false
        return HStack(spacing: 3) {
            Text(searchSourceLabel(hit)).lineLimit(1)
            Text("·")
            Text(hit.locator).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 1)
            if let sourceID = hit.selectionID {
                let isFull = !selected && (draft?.citationIDs.count ?? 0) >= KnowledgeFollowUp.maximumSources
                let action = selected ? "从对照中移除" : "选入对照"
                Button {
                    guard currentSearch?.key == key, store.route == "knowledgeLibrary" else { return }
                    store.knowledgeAnswerLocation = nil
                    if store.knowledgeFollowUp?.isPresented != true { store.selectedKnowledgeEntryID = entryID }
                    store.setKnowledgeSourceForFollowUp(sourceID, selected: !selected, entryID: entryID)
                } label: {
                    Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(selected ? Palette.accent : Color.secondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(ReadingQuietButtonStyle(radius: 6))
                    .disabled(openingSearchHit || store.isQueryBusy || store.knowledgeFollowUp?.saving == true || store.storageState.working || isFull)
                    .help(isFull ? "已选满 \(KnowledgeFollowUp.maximumSources) 处，可先移除一处再选。" : action)
                    .accessibilityLabel("\(action) · \(searchSourceLabel(hit)) · \(hit.bookTitle) · \(hit.locator)")
                    .accessibilityValue(selected ? "已选" : "未选")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("knowledge-search-select-\(entryID)-\(index + 1)")
            }
        }.font(.system(size: 11)).foregroundStyle(.secondary)
    }

    private func searchSourceLabel(_ hit: KnowledgeSearchHit) -> String {
        switch hit.target {
        case .scan: return hit.matchedTextLayer ? "文字层命中 · 对照" : "复核裁图 · 对照"
        case .quotation(let citation):
            let book = store.books.first { $0.id == citation.bookID && $0.sourceHash == citation.sourceHash }
            return book?.originalName.lowercased().hasSuffix(".pdf") == true ? "PDF 文字层" : "原文摘录"
        }
    }

    private func openSearchHit(_ hit: KnowledgeSearchHit, in entryID: String, key: SearchKey) {
        guard !openingSearchHit, currentSearch?.key == key, store.route == "knowledgeLibrary" else { return }
        let reference: KnowledgeSourceReference
        switch hit.target {
        case .quotation(let citation): reference = .citation(citation)
        case .scan(let url):
            guard let scan = KnowledgeSourceReference(url: url, parts: url.pathComponents.filter({ $0 != "/" })) else { return }
            reference = scan
        }
        openingSearchHit = true
        store.knowledgeAnswerLocation = nil
        store.selectedKnowledgeEntryID = entryID
        Task {
            defer { openingSearchHit = false }
            await store.openListedKnowledgeSource(reference, in: entryID)
        }
    }

    @ViewBuilder private var detail: some View {
        Group {
            if let snapshot, snapshot.entry.id == store.selectedKnowledgeEntryID {
                article(snapshot)
            } else if let readError {
                EmptyState(title: "无法读取摘记", detail: readError, icon: "doc.badge.exclamationmark",
                    actionTitle: "重新读取", action: { Task { await loadSelection() } })
            } else if loading || store.selectedKnowledgeEntryID != nil {
                ProgressView().controlSize(.small).accessibilityLabel("正在读取知识库")
            } else {
                EmptyState(title: "还没有知识库摘记", detail: "保存回答或读图复核时，可以选择「跨书知识库」。", icon: Self.icon)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityIdentifier("knowledge-note-pane")
    }

    private func article(_ snapshot: KnowledgeEntrySnapshot) -> some View {
        let entry = snapshot.entry
        let location = store.knowledgeAnswerLocation.flatMap { $0.entryID == entry.id ? $0 : nil }
        let lookup = location.map { AnswerLookup(requestID: $0.id, entryID: entry.id, contentHash: snapshot.contentHash) }
        let activeLocation = lookup != nil && verifiedAnswer?.lookup == lookup ? location : nil
        let cachedArticle: KnowledgeAnswerReadingWindow? = if let verifiedAnswer,
            verifiedAnswer.lookup.entryID == entry.id, verifiedAnswer.lookup.contentHash == snapshot.contentHash,
            location?.searchHit?.isSavedPassage != true, case .article = verifiedAnswer.window { verifiedAnswer.window } else { nil }
        let followUp = store.knowledgeFollowUp.flatMap { $0.isPresented && location == nil ? $0 : nil }
        let key = PreviewKey(load: loadKey, choices: followUp?.selections ?? [])
        let attached = entry.citations.map(KnowledgeFollowUpSource.quotation)
            + scanReferences.compactMap(\.scan).map(KnowledgeFollowUpSource.scan)
        let sources = KnowledgeFollowUpSource.includingSelectedTextLayers(in: attached, selectedIDs: followUp?.citationIDs ?? [])
        let hasReferences = !entry.citations.isEmpty || !scanReferences.isEmpty
        return ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(followUp == nil ? entry.title : "对照追问").font(.system(size: 19, weight: .semibold)).lineLimit(2)
                        .help(entry.title)
                    Spacer(minLength: 4)
                    if let activeLocation, let url = activeLocation.sourceURL {
                        Button {
                            guard let reference = KnowledgeSourceReference(url: url,
                                parts: url.pathComponents.filter({ $0 != "/" })) else { return }
                            Task {
                                guard store.knowledgeAnswerLocation?.id == activeLocation.id else { return }
                                await store.openListedKnowledgeSource(reference, in: entry.id)
                            }
                        } label: {
                            Label(activeLocation.isScan ? "这次追问的裁图" : "这次追问的原句",
                                  systemImage: activeLocation.isScan ? "viewfinder" : "text.quote")
                                .font(.system(size: 13, weight: .medium)).lineLimit(1)
                        }.buttonStyle(ReadingQuietButtonStyle(radius: 8))
                            .help(activeLocation.locator)
                            .accessibilityIdentifier("knowledge-answer-located-source")
                    }
                    if followUp == nil, store.book != nil {
                        let selected = chatTextSelection.flatMap { selection in
                            selection.entry == entry.id && selection.hash == snapshot.contentHash && selection.location == location?.id
                                ? selection.text : nil
                        }
                        let answerAction = location?.searchHit?.isSavedPassage == true ? "带这条回答到对话" : "带这条解读到对话"
                        let title = selected != nil ? "带选段到对话" : (location == nil ? "带摘记到对话" : answerAction)
                        Button {
                            Task {
                                do {
                                    try await store.attachKnowledgeChatMaterial(snapshot: snapshot,
                                        location: activeLocation, selectedText: selected)
                                } catch is CancellationError { }
                                catch { store.errorMessage = error.localizedDescription }
                            }
                        } label: {
                            Label("带入对话", systemImage: "arrow.turn.up.right")
                                .font(.system(size: 13, weight: .semibold)).fixedSize()
                                .padding(.horizontal, 6).frame(height: 36)
                        }.buttonStyle(ReadingQuietButtonStyle(radius: 10))
                            .help(title).accessibilityLabel(title)
                            .disabled((location != nil && activeLocation == nil && selected == nil) || store.isBusy || store.editorDirty)
                            .accessibilityIdentifier("knowledge-bring-to-chat")
                    }
                    if followUp == nil, hasReferences {
                        DockIconButton(title: "查看原文出处", icon: "quote.bubble") { showingSources.toggle() }
                            .accessibilityIdentifier("knowledge-show-citations")
                            .popover(isPresented: $showingSources, arrowEdge: .bottom) {
                                KnowledgeSourcePopover(entry: entry, scans: scanReferences)
                            }
                    }
                    if !sources.isEmpty || followUp != nil || store.knowledgeFollowUp?.entryID == entry.id {
                        Button {
                            store.knowledgeAnswerLocation = nil
                            if location == nil || store.knowledgeFollowUp?.isPresented != true || store.knowledgeFollowUp?.entryID != entry.id {
                                store.toggleKnowledgeFollowUp(entry)
                            }
                        } label: {
                            Label(followUp == nil ? "对照追问" : "摘记正文", systemImage: followUp == nil ? "text.bubble" : "doc.text")
                                .font(.system(size: 13, weight: .medium)).fixedSize().padding(.horizontal, 8).frame(height: 36)
                        }.buttonStyle(ReadingQuietButtonStyle(radius: 10))
                            .disabled(store.isQueryBusy && store.knowledgeFollowUp?.entryID != entry.id)
                            .accessibilityIdentifier("knowledge-follow-up-toggle")
                    }
                    if followUp == nil {
                        if store.books.first(where: { $0.id == entry.originBookID })?.activeDocuments.contains(where: { $0.sharedKnowledgeID == entry.id }) == true {
                            DockIconButton(title: "打开书内笔记", icon: "book.pages") {
                                Task { await store.openBookNote(for: entry) }
                            }.accessibilityIdentifier("knowledge-open-book-note").disabled(store.isBusy || store.editorDirty)
                        }
                        DockIconButton(title: "编辑知识库正文", icon: "square.and.pencil") { editing = true }
                            .accessibilityIdentifier("knowledge-edit").disabled(store.isSavingDocument || store.storageState.working)
                    }
                }.padding(.horizontal, 22).padding(.vertical, 6)
                if !showingSources, let notice = store.currentKnowledgeSourceNotice, notice.owner.articleID == entry.id {
                    KnowledgeSourceNoticeView(notice: notice).padding(.horizontal, 22).padding(.bottom, 8)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 17) {
                        if let lookup, lookup == unavailableAnswer {
                            Text("这次追问已更改，当前显示摘记正文。").font(.callout).foregroundStyle(.secondary)
                        }
                        if let followUp {
                            KnowledgeFollowUpView(entry: entry, state: followUp, sources: sources, entries: entries,
                                preview: previewKey == key ? previewSources : nil)
                        }
                        else if let location, let window = activeLocation != nil ? verifiedAnswer?.window : cachedArticle {
                            locatedAnswerBody(location, window: window, focus: activeLocation?.focus, snapshot: snapshot)
                        } else if location != nil && unavailableAnswer != lookup {
                            ProgressView().controlSize(.small).accessibilityLabel("正在定位追问")
                        } else {
                            articleMarkdown(ChatMarkdownBody.prepare(Self.withoutDuplicateHeading(snapshot.markdown, title: entry.title),
                                bookID: entry.originBookID, project: store.books.first(where: { $0.id == entry.originBookID })),
                                snapshot: snapshot)
                        }
                    }.id("knowledge-article-contents").frame(maxWidth: 730, alignment: .leading)
                        .padding(.horizontal, 24).padding(.top, 5).padding(.bottom, 28)
                        .frame(maxWidth: .infinity)
                }.onChange(of: location?.id) { previous, current in
                    if previous != nil && current == nil && followUp == nil {
                        scroll.scrollTo("knowledge-article-contents", anchor: .top)
                    }
                }.task(id: followUp?.answer?.id) {
                    if followUp?.answer != nil {
                        await Task.yield()
                        if !Task.isCancelled { scroll.scrollTo("knowledge-follow-up-answer", anchor: .top) }
                    }
                }
                if let followUp {
                    Divider().opacity(0.5)
                    KnowledgeFollowUpComposer(entryID: followUp.entryID, state: followUp,
                        hasUnavailableSources: previewKey != key || previewSources.count != followUp.selections.count)
                        .frame(maxWidth: 730).padding(.horizontal, 24).padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .task(id: key) { await resolvePreview(key) }
            .task(id: lookup) {
                guard let location, let lookup else { return }
                let repository = store.repository
                let project = store.books.first(where: { $0.id == entry.originBookID })
                let work = Task.detached(priority: .userInitiated) { () throws -> KnowledgeAnswerReadingWindow? in
                    let range: Range<Int>?
                    if let hit = location.searchHit { range = hit.sectionRange(in: snapshot) }
                    else if let bookID = location.bookID {
                        range = try await repository.knowledgeReaderAnswerSection(bookID: bookID, messageID: location.messageID, in: snapshot)
                    } else { return nil }
                    try Task.checkCancellation()
                    guard let range else { return nil }
                    if let cachedArticle { return cachedArticle }
                    return KnowledgeAnswerReadingWindow(markdown: snapshot.markdown, section: range,
                        isolateSection: location.searchHit?.isSavedPassage == true) {
                        MarkdownReferenceLinks.render(Self.withoutDuplicateHeading($0, title: entry.title),
                            bookID: entry.originBookID, project: project, compact: true)
                    }
                }
                let window = try? await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, store.knowledgeAnswerLocation?.id == location.id else { return }
                if let window { verifiedAnswer = (lookup, window) } else { unavailableAnswer = lookup }
            }
    }

    @ViewBuilder private func locatedAnswerBody(_ location: KnowledgeArticleAnswerLocation, window: KnowledgeAnswerReadingWindow,
                                                focus: ReaderAnswerFocus?, snapshot: KnowledgeEntrySnapshot) -> some View {
        switch window {
        case .article(let markdown):
            articleMarkdown(markdown, snapshot: snapshot, focus: focus)
        case .section(let markdown):
            if location.searchHit?.isSavedPassage == true {
                Button("查看整篇摘记") { store.knowledgeAnswerLocation = nil }
                    .buttonStyle(.link).font(.callout).accessibilityIdentifier("knowledge-answer-show-note")
            } else { answerScopeNotice("摘记较长，当前显示这次追问。") }
            articleMarkdown(markdown, snapshot: snapshot, focus: focus)
        case .fragment:
            answerScopeNotice("这次追问较长，当前显示节选。")
            VStack(alignment: .leading, spacing: 10) {
                Text("读者提问").font(.headline)
                if let hit = location.searchHit, hit.field == .question {
                    answerMatchText(hit)
                } else { Text(verbatim: String(location.question.prefix(480))) }
                if let hit = location.searchHit, hit.field == .interpretation {
                    Text("AI 解读").font(.headline)
                    answerMatchText(hit)
                } else if let excerpt = location.interpretationExcerpt {
                    Text("AI 解读").font(.headline)
                    Text(verbatim: excerpt)
                }
            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain).accessibilityIdentifier("knowledge-answer-excerpt")
        }
    }

    private func articleMarkdown(_ markdown: String, snapshot: KnowledgeEntrySnapshot,
                                 focus: ReaderAnswerFocus? = nil) -> some View {
        let locationID = store.knowledgeAnswerLocation?.id
        return ChatMarkdownBody(markdown: markdown, context: .notes, onSelectionChange: { selection in
            guard store.selectedKnowledgeEntryID == snapshot.entry.id, store.knowledgeAnswerLocation?.id == locationID else { return }
            if let selection, selection.sourceMarkdown == markdown {
                chatTextSelection = (snapshot.entry.id, snapshot.contentHash, locationID, selection.text)
            } else if chatTextSelection?.hash == snapshot.contentHash { chatTextSelection = nil }
        }, presentationActiveOverride: true, readerAnswerFocus: focus)
    }

    private func answerMatchText(_ hit: KnowledgeReaderAnswerHit) -> Text {
        Text("\(hit.before)\(Text(hit.match).bold().foregroundStyle(Palette.accent))\(hit.after)")
    }

    private func answerScopeNotice(_ text: String) -> some View {
        HStack {
            Text(text).foregroundStyle(.secondary)
            Button("查看整篇原稿") { editing = true }.buttonStyle(.link)
                .disabled(store.isSavingDocument || store.storageState.working)
                .accessibilityIdentifier("knowledge-answer-open-full")
        }.font(.callout)
    }

    private func resolvePreview(_ key: PreviewKey) async {
        let repository = store.repository
        var resolved: [KnowledgeSourceChoice: KnowledgeFollowUpSource] = [:]
        if !key.choices.isEmpty {
            do {
                let all = try await repository.knowledgeFollowUpSources(for: key.choices)
                resolved = Dictionary(uniqueKeysWithValues: zip(key.choices, all))
            } catch {
                for choice in key.choices {
                    guard !Task.isCancelled else { return }
                    if let result = try? await repository.knowledgeFollowUpSources(for: [choice]).first {
                        resolved[choice] = result
                    }
                }
            }
        }
        guard !Task.isCancelled, loadKey == key.load else { return }
        previewSources = resolved
        previewKey = key
    }

    private nonisolated static func withoutDuplicateHeading(_ markdown: String, title: String) -> String {
        guard let lineEnd = markdown.firstIndex(of: "\n"),
              markdown[..<lineEnd] == "# " + title else { return markdown }
        return markdown[markdown.index(after: lineEnd)...].trimmingCharacters(in: .newlines)
    }

    private func sourceSelectionBanner(_ selection: KnowledgeSourceSelection) -> some View {
        let source = selection.source
        let location = (source.isScan ? "裁图 · " : "") + source.bookTitle + " · " + source.locator
        return HStack(spacing: 12) {
            Image(systemName: source.isScan ? "viewfinder" : "quote.bubble").foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(source.text).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Text(location).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("取消") { store.knowledgeSourceSelection = nil }.disabled(addingSource)
            Button("加入所选摘记") {
                guard let id = snapshot?.entry.id, id == store.selectedKnowledgeEntryID,
                      !addingSource, !store.isSavingDocument, !store.storageState.working, !store.editorDirty else { return }
                addingSource = true
                let repository = store.repository
                Task { await add(selection, to: id, in: repository) }
            }.buttonStyle(.borderedProminent)
                .disabled(snapshot?.entry.id != store.selectedKnowledgeEntryID || snapshot == nil || addingSource
                          || store.isSavingDocument || store.storageState.working || store.editorDirty)
                .accessibilityIdentifier("knowledge-add-source")
        }.padding(14).readingGlass(radius: 18)
    }

    private func add(_ selection: KnowledgeSourceSelection, to id: String, in repository: LibraryRepository) async {
        defer { addingSource = false }
        do {
            switch selection.source {
            case .quotation(let citation): _ = try await repository.addKnowledgeCitation(citation, to: id)
            case .scan(let scan): _ = try await repository.addKnowledgeScan(scan, to: id)
            }
            guard store.repository.publicationOwner == repository.publicationOwner else { return }
            if store.knowledgeSourceSelection?.id == selection.id { store.knowledgeSourceSelection = nil }
            store.knowledgeRevision &+= 1
            store.activity = selection.source.isScan ? "已加入裁图出处。" : "已加入原文出处。"
        } catch {
            if store.repository.publicationOwner == repository.publicationOwner, store.knowledgeSourceSelection?.id == selection.id {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func refresh() async {
        let key = loadKey
        loading = true
        defer { if loadKey == key, !Task.isCancelled { loading = false } }
        do {
            let listing = try await store.repository.listKnowledge()
            guard !Task.isCancelled, loadKey == key else { return }
            entries = listing.entries
            loadError = listing.issues.first.map { "有 \(listing.issues.count) 条记录待读取检查。\n\($0.message)" }
            listed = key
            if store.selectedKnowledgeEntryID == nil {
                let pending = store.knowledgeSourceSelection == nil
                    ? await KnowledgeFollowUpDraft.mostRecentAnswer(in: store.libraryRootURL, entryIDs: Set(entries.map(\.id)))
                    : nil
                guard !Task.isCancelled, loadKey == key, store.selectedKnowledgeEntryID == nil else { return }
                store.selectedKnowledgeEntryID = (store.knowledgeSourceSelection == nil ? pending : nil) ?? entries.first?.id
            }
        } catch {
            guard !Task.isCancelled, loadKey == key else { return }
            entries = []
            loadError = error.localizedDescription
        }
    }

    private func search(_ key: SearchKey) async {
        let repository = store.repository
        do {
            try await Task.sleep(for: .milliseconds(180))
            guard searchKey == key else { return }
            let result = try await repository.searchKnowledge(key.scope.term, entries: entries, filter: key.scope.filter)
            guard !Task.isCancelled, searchKey == key else { return }
            searchResult = .init(key: key, matches: Set(result.entries.map(\.id)), sourceMatches: result.sourceMatches,
                                 answerMatches: result.answerMatches, unreadable: result.issues.count)
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled, searchKey == key {
                loadError = error.localizedDescription
                searchResult = .init(key: key, matches: [], sourceMatches: [:], answerMatches: [:], unreadable: 0)
            }
        }
    }

    private func loadSelection() async {
        let root = store.libraryRootURL
        let selected = store.selectedKnowledgeEntryID
        readError = nil
        if snapshot?.entry.id != selected { snapshot = nil; scanReferences = [] }
        guard let selected else { return }
        do {
            let result = try await store.repository.readKnowledge(selected)
            let scans = try await store.repository.knowledgeScanReferences(in: result.markdown, includingTextLayers: true)
            guard !Task.isCancelled, root == store.libraryRootURL, store.selectedKnowledgeEntryID == selected else { return }
            scanReferences = scans
            snapshot = result
            if store.knowledgeFollowUp?.isPresented != true { store.restoreKnowledgeFollowUpDraft(for: selected) }
        } catch {
            guard !Task.isCancelled, root == store.libraryRootURL, store.selectedKnowledgeEntryID == selected else { return }
            snapshot = nil
            readError = error.localizedDescription
        }
    }
}

struct KnowledgeEntrySourceLabel: View {
    @EnvironmentObject private var store: AppStore
    let entry: KnowledgeEntry
    @State private var loaded: (key: Key, bookIDs: Set<String>)?

    private struct Key: Hashable {
        let root: URL
        let entryID: String
        let revision: Int
    }

    var body: some View {
        let key = Key(root: store.libraryRootURL, entryID: entry.id, revision: store.knowledgeRevision)
        let ids = loaded.flatMap { $0.key == key ? $0.bookIDs : nil }
        let origin = title(for: entry.originBookID).map { "原书 · " + $0 } ?? "原书未在书库"
        let count = ids.flatMap { !$0.isEmpty && $0 != [entry.originBookID] ? "引用 \($0.count) 本" : nil }
        let sources = ids?.map { title(for: $0) ?? "未在书库的来源" }.sorted() ?? []
        let detail = sources.isEmpty ? origin : origin + "\n引用 · " + sources.joined(separator: "、")
        HStack(spacing: 5) {
            Text(origin).lineLimit(1).truncationMode(.tail)
            if let count { Text(count).fixedSize().layoutPriority(1) }
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([origin, count].compactMap { $0 }.joined(separator: "，"))
        .accessibilityIdentifier("knowledge-entry-origin-" + entry.id)
        .task(id: key) {
            guard loaded?.key != key else { return }
            if let result = try? await store.repository.knowledgeSourceBookIDs(for: entry), !Task.isCancelled {
                loaded = (key, result)
            }
        }
    }

    private func title(for bookID: String) -> String? {
        store.books.first(where: { $0.id == bookID })?.title
            ?? entry.citations.first(where: { $0.bookID == bookID })?.bookTitle
    }
}

private struct KnowledgeFilterBook: Identifiable {
    let id: String
    let title: String
    let detail: String?
}

private extension KnowledgeSourceFilter.Kind {
    var title: String {
        switch self {
        case .all: "全部类型"
        case .quotation: "原文摘录"
        case .scan: "复核裁图"
        }
    }
}

private struct KnowledgeSourceFilterPopover: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: KnowledgeSourceFilter
    let books: [KnowledgeFilterBook]
    @State private var bookQuery = ""

    private var matchingBooks: [KnowledgeFilterBook] {
        let term = bookQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? books : books.filter { $0.title.localizedStandardContains(term) || $0.detail?.localizedStandardContains(term) == true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("筛选出处").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(.link).accessibilityIdentifier("knowledge-filter-done")
            }
            HStack(spacing: 4) {
                ForEach([KnowledgeSourceFilter.Kind.all, .quotation, .scan], id: \.self) { kind in
                    Button { filter.kind = kind } label: {
                        Text(kind.title).font(.callout.weight(filter.kind == kind ? .semibold : .regular))
                            .foregroundStyle(filter.kind == kind ? Palette.accent : Palette.ink)
                            .frame(maxWidth: .infinity).padding(.vertical, 6).contentShape(Rectangle())
                            .background(filter.kind == kind ? Palette.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(ReadingQuietButtonStyle(radius: 7))
                        .accessibilityAddTraits(filter.kind == kind ? .isSelected : [])
                        .accessibilityIdentifier("knowledge-filter-kind-\(kind)")
                }
            }.padding(3).background(Palette.ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityElement(children: .contain).accessibilityLabel("出处类型")
            if books.count > 8 {
                TextField("查找来源书", text: $bookQuery).textFieldStyle(.roundedBorder)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    bookRow(id: nil, title: "全部来源书")
                    ForEach(matchingBooks) { book in bookRow(id: book.id, title: book.title, detail: book.detail) }
                    if !bookQuery.isEmpty && matchingBooks.isEmpty {
                        Text("没有匹配的来源书").font(.caption).foregroundStyle(.secondary).padding(7)
                    }
                }.readingPanelHeight()
            }.readingFittedHeight(minimum: 32, maximum: 270)
                .accessibilityElement(children: .contain).accessibilityLabel("来源书")
        }.padding(13).frame(width: 296)
    }

    private func bookRow(id: String?, title: String, detail: String? = nil) -> some View {
        Button { filter.bookID = id } label: {
            HStack(spacing: 7) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout).lineLimit(2).foregroundStyle(Palette.ink)
                    if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer(minLength: 4)
                if filter.bookID == id {
                    Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(Palette.accent)
                        .accessibilityHidden(true)
                }
            }.frame(minHeight: 29).padding(.horizontal, 6).padding(.vertical, 2).contentShape(Rectangle())
        }.buttonStyle(ReadingQuietButtonStyle(radius: 6))
            .accessibilityAddTraits(filter.bookID == id ? .isSelected : [])
            .accessibilityIdentifier("knowledge-filter-book-" + (id ?? "all"))
    }
}

struct KnowledgeSourcePopover: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let entry: KnowledgeEntry
    let scans: [KnowledgeScanReference]
    @State private var opening = false

    var body: some View {
        ScrollView {
            sources.padding(16).readingPanelHeight()
        }.frame(width: 445).readingFittedHeight(minimum: 84, maximum: 370)
            .onChange(of: store.pdfScanReviewRequest?.id) { _, id in if id != nil { dismiss() } }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("原文出处").font(.system(size: 15, weight: .semibold)).padding(.bottom, 7)
            if let notice = store.currentKnowledgeSourceNotice, notice.owner.entryID == entry.id {
                KnowledgeSourceNoticeView(notice: notice).padding(.bottom, 8)
            }
            if entry.citations.isEmpty, scans.isEmpty {
                Text("这篇摘记暂未附上原文出处。").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(entry.citations) { citation in
                sourceRow(citation.bookTitle + " · " + citation.locator, icon: "arrow.up.right", excerpt: citation.quote,
                    identifier: "knowledge-source-" + citation.bookID + "-" + citation.unitID, reference: .citation(citation))
            }
            ForEach(scans) { item in
                let parts = item.url.pathComponents.filter { $0 != "/" }
                if let reference = KnowledgeSourceReference(url: item.url, parts: parts) {
                    let title = item.scan.map { "裁图 · " + $0.bookTitle + " · " + $0.locator }
                        ?? (item.label.isEmpty ? "查看原文裁图" : item.label)
                    sourceRow(title, icon: "viewfinder", excerpt: item.scan?.transcription, lineLimit: 3,
                        identifier: "knowledge-scan-source-" + reference.bookID + "-" + item.url.lastPathComponent, reference: reference)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("knowledge-source-list")
    }

    private func sourceRow(_ title: String, icon: String, excerpt: String?, lineLimit: Int? = nil,
                           identifier: String, reference: KnowledgeSourceReference) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().opacity(0.5)
            VStack(alignment: .leading, spacing: 5) {
                Button {
                    opening = true
                    Task {
                        defer { opening = false }
                        await store.openListedKnowledgeSource(reference, in: entry.id)
                    }
                } label: {
                    Label(title, systemImage: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }.buttonStyle(.plain).disabled(opening).accessibilityIdentifier(identifier)
                if let excerpt {
                    Text(excerpt).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(lineLimit).textSelection(.enabled)
                }
            }.padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SharedNoteSourcePopover: View {
    @EnvironmentObject private var store: AppStore
    let entryID: String
    @State private var entry: KnowledgeEntry?
    @State private var scans: [KnowledgeScanReference] = []
    @State private var message: String?

    var body: some View {
        Group {
            if let entry { KnowledgeSourcePopover(entry: entry, scans: scans) }
            else if let message { Text(message).font(.callout).padding(16).textSelection(.enabled).frame(width: 445) }
            else { ProgressView().padding(16) }
        }.task(id: store.knowledgeRevision) {
            let repository = store.repository
            do {
                let snapshot = try await repository.readKnowledge(entryID)
                let references = try await repository.knowledgeScanReferences(in: snapshot.markdown)
                guard !Task.isCancelled, repository.publicationOwner == store.repository.publicationOwner else { return }
                scans = references
                entry = snapshot.entry
                message = nil
            } catch {
                guard !Task.isCancelled, repository.publicationOwner == store.repository.publicationOwner else { return }
                entry = nil
                message = error.localizedDescription
            }
        }
    }
}

private struct KnowledgeBodyEditor: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var typography: ReadingTypographySettings
    @Environment(\.dismiss) private var dismiss
    let snapshot: KnowledgeEntrySnapshot
    let root: URL
    let onSave: (KnowledgeEntrySnapshot) -> Void
    @State private var markdown: String
    @StateObject private var markdownSession = NoteMarkdownEditorSession()
    @State private var saving = false
    @State private var asksToDiscard = false
    @State private var error: String?

    init(snapshot: KnowledgeEntrySnapshot, root: URL, onSave: @escaping (KnowledgeEntrySnapshot) -> Void) {
        self.snapshot = snapshot; self.root = root; self.onSave = onSave
        _markdown = State(initialValue: snapshot.markdown)
    }

    private var dirty: Bool { !markdown.utf8.elementsEqual(snapshot.markdown.utf8) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(snapshot.entry.title).font(.system(size: 18, weight: .semibold)).lineLimit(2)
            NoteMarkdownEditor(session: markdownSession, markdown: $markdown, libraryRoot: root,
                bookID: nil, documentID: snapshot.entry.id, font: typography.nsFont(for: .notes),
                expanded: false, editable: !saving, visible: true)
                .padding(8).overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line))
                .accessibilityIdentifier("knowledge-markdown-editor")
            if let error { Text(error).font(.callout).foregroundStyle(Palette.copper).textSelection(.enabled) }
            HStack {
                Button("取消") {
                    if dirty { asksToDiscard = true } else { dismiss() }
                }.keyboardShortcut(.cancelAction).disabled(saving)
                Spacer()
                Button(saving ? "正在保存…" : "保存") { save() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!dirty || saving || store.libraryRootURL != root).accessibilityIdentifier("knowledge-save")
            }
        }.padding(18).frame(minWidth: 540, idealWidth: 720, minHeight: 340, idealHeight: 530)
            .interactiveDismissDisabled(dirty || saving)
            .confirmationDialog("放弃未保存的修改？", isPresented: $asksToDiscard) {
                Button("放弃修改", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
    }

    private func save() {
        guard !saving, dirty, root == store.libraryRootURL else { return }
        guard markdownSession.finishEditing() else {
            error = "请先完成当前文字输入，草稿已保留。"; return
        }
        let owner = store.repository
        saving = true; error = nil
        Task {
            defer { saving = false }
            do {
                let updated = try await owner.saveKnowledgeBody(snapshot.entry.id, markdown: markdown, expectedContentHash: snapshot.contentHash)
                guard store.libraryRootURL == root else { return }
                onSave(updated)
                store.knowledgeRevision &+= 1
                store.activity = "知识库正文已保存。"
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
