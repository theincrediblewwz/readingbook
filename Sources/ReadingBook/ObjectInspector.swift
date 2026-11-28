import SwiftUI
import ReadingCore

/// Popovers may be dismissed by their host. Keep only card drafts, in memory,
/// scoped to the owning store and book, until explicit save or cancel.
@MainActor private enum ObjectInspectorDraftCache {
    struct Key: Hashable {
        let owner: ObjectIdentifier
        let bookID: String
        let entityID: String
    }
    static var drafts: [Key: EntityEditDraft] = [:]
}

private struct ObjectInspectorProjection: Sendable {
    let owner: String
    let allowed: Set<String>?
    let entity: KnowledgeEntity?
    let event: KnowledgeEvent?
    let relatedEvents: [String: KnowledgeEvent]
    let names: [String: String]
    static func build(owner: String, objectID: String, book: BookProject, allowed: Set<String>?) -> Self {
        let context = ReadingSpoilerProjection.Context(project: book, allowedUnitIDs: allowed)
        let entity = book.entities.first { $0.id == objectID }.flatMap { context.entity($0) }
        let event = book.events.first { $0.id == objectID }.flatMap { context.event($0) }
        let related = book.events.filter { $0.id == objectID || $0.participantIDs.contains(objectID) || $0.placeIDs.contains(objectID) }
            .compactMap { context.event($0) }
        var targetIDs = Set(related.flatMap { $0.participantIDs + $0.placeIDs })
        for relation in book.relations where relation.fromID == objectID || relation.toID == objectID {
            targetIDs.insert(relation.fromID); targetIDs.insert(relation.toID)
        }
        var names: [String: String] = [:]
        for value in book.entities where targetIDs.contains(value.id) { if let visible = context.entity(value) { names[value.id] = visible.name } }
        for value in book.events where targetIDs.contains(value.id) { if let visible = context.event(value) { names[value.id] = visible.name } }
        for value in book.activeDocuments where targetIDs.contains(value.id) { names[value.id] = value.title }
        return Self(owner: owner, allowed: allowed, entity: entity, event: event,
            relatedEvents: Dictionary(related.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), names: names)
    }
}

@MainActor struct ObjectInspector: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject private var typography: ReadingTypographySettings
    let id: String
    var onClose: (() -> Void)? = nil
    @State private var displayedID: String?
    @State private var loadedBookID: String?
    @State private var draft: EntityEditDraft?
    @State private var localError: String?
    @State private var restoredDraft = false
    @State private var saving = false
    @State private var pendingAction: PendingAction?
    @State private var showsDraftConfirmation = false
    @State private var projection: ObjectInspectorProjection?
    @State private var sharedEdit: SharedKnowledgeEditRequest?

    private enum PendingAction { case show(String), close }
    private var objectID: String { displayedID ?? id }
    private var hasChanges: Bool { draft?.isDirty == true }
    private var projectionOwner: String { store.libraryRootURL.path + "|" + (store.bookID ?? "") + "|" + (store.book?.sourceHash ?? "") + "|" + objectID + "|" + (store.selectedUnitID ?? "") + "|" + (store.book?.temporalKnowledge?.profile?.avoidsSpoilers != false ? "safe" : "open") + "|" + (store.componentDataScopeID?.uuidString ?? "reader") + "|" + (store.activeComponentView?.issue ?? "") }
    private var projectionRequest: String { projectionOwner + "|" + String(store.projectRevision) }
    private var presentedEntity: KnowledgeEntity? { projection?.owner == projectionOwner ? projection?.entity : nil }
    private var presentedEvent: KnowledgeEvent? { projection?.owner == projectionOwner ? projection?.event : nil }
    private var draftBinding: Binding<EntityEditDraft> {
        Binding(get: { draft ?? EntityEditDraft(entity: KnowledgeEntity(id: objectID, typeID: "", name: "")) }, set: { next in
            if draft != nil { draft = next }
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(draft == nil ? (store.queryAnswerStyle == .mentor ? "读到这里" : "原文依据") : "编辑卡片").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { request(.close) } label: { Image(systemName: "xmark") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("收起详情").accessibilityLabel("收起详情").disabled(saving)
            }.padding(.leading, 20).padding(.trailing, 8).padding(.vertical, 8).readingPanelHeight("inspector.header", extra: 1)
            Divider().opacity(0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if draft != nil {
                        if restoredDraft {
                            Text("已保留上次未保存的修改；可继续编辑、保存或取消。").font(.caption).foregroundStyle(Palette.copper)
                        }
                        EntityEditView(draft: draftBinding, types: store.book?.types ?? []).disabled(saving || store.isBusy)
                        if let evidence = draft?.entity.evidence, !evidence.isEmpty {
                            DisclosureGroup("原文依据 · 保留不变") { EvidenceList(evidence: evidence).padding(.top, 6) }
                                .font(.caption).tint(Palette.accent).disabled(saving)
                        }
                    } else {
                        if presentedEntity != nil || presentedEvent != nil {
                            ManagementSegmentedControl(selection: Binding(get: { store.queryAnswerStyle.rawValue }, set: { if let style = ReadingAnswerStyle(rawValue: $0) { store.queryAnswerStyle = style } }), options: [
                                .init(id: "mentor", title: "老师伴读", detail: "先解释人物与事件，背景补充单独显示。"),
                                .init(id: "research", title: "原文考据", detail: "查看当前阅读范围内的原文介绍和真实出处。")
                            ]).padding(.bottom, 2)
                        }
                        objectContents
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight("inspector.body")
            }
            if let localError {
                ScrollView {
                    Text(localError).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 66).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).padding(.bottom, 8).readingPanelHeight("inspector.error")
            }
            if draft != nil {
                Divider().opacity(0.5)
                HStack(spacing: 10) {
                    Button("取消") {
                        cancelEditing()
                    }.disabled(saving)
                    Spacer(minLength: 0)
                    Button(saving ? "保存中…" : "保存") { saveDraft() }
                        .buttonStyle(.borderedProminent).disabled(saving || store.isBusy)
                }.controlSize(.large).padding(.horizontal, 20).padding(.vertical, 14).readingPanelHeight("inspector.actions", extra: 1)
            }
        }.background(Palette.surface.opacity(0.94), in: RoundedRectangle(cornerRadius: 20))
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .environment(\.markdownReadingStyle, "companion")
            .readingTextContext(.knowledge)
            .interactiveDismissDisabled(hasChanges || saving)
            .onAppear { loadedBookID = store.bookID; displayedID = id; restoreDraft(checkOtherDrafts: true) }
            .onChange(of: id) { _, next in
                guard loadedBookID == store.bookID else { return }
                if next != objectID { request(.show(next)) }
            }
            .onChange(of: draft) { _, _ in cacheDraft() }
            .onChange(of: store.bookID) { _, next in
                cacheDraft(); draft = nil; loadedBookID = next; displayedID = id
                localError = nil; restoredDraft = false; pendingAction = nil; showsDraftConfirmation = false
                restoreDraft(checkOtherDrafts: true)
            }
            .onDisappear { cacheDraft() }
            .sheet(item: $sharedEdit) { request in SharedKnowledgeEditor(request: request).environmentObject(store) }
            .task(id: projectionRequest) {
                guard let book = store.componentDataBook else { projection = nil; return }
                let owner = projectionOwner, target = objectID, allowed = store.temporalBoundary.allowedUnitIDs
                let worker = Task.detached(priority: .userInitiated) { ObjectInspectorProjection.build(owner: owner, objectID: target, book: book, allowed: allowed) }
                let result = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, projectionOwner == owner else { return }
                projection = result
            }
            .confirmationDialog("保存卡片的修改？", isPresented: $showsDraftConfirmation, titleVisibility: .visible) {
                Button("保存后继续") { let action = pendingAction; pendingAction = nil; saveDraft(then: action) }.disabled(saving || store.isBusy)
                Button("放弃修改", role: .destructive) {
                    let action = pendingAction; pendingAction = nil; cancelEditing()
                    if let action { perform(action) }
                }
                Button("继续编辑", role: .cancel) { pendingAction = nil }
            } message: {
                Text("“\(draft?.entity.name ?? "卡片")”尚未保存。失败时保留标题、字段和坐标输入。")
            }
    }

    @ViewBuilder private var objectContents: some View {
        if let entity = presentedEntity {
            KnowledgeOwnershipBadge(id: entity.id, kind: .entity)
            Text(store.book?.types.first { $0.id == entity.typeID }?.name ?? entity.typeID).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.accent).padding(.horizontal, 10).padding(.vertical, 6).background(Palette.accent.opacity(0.08), in: Capsule())
            Text(entity.name).font(.system(size: 25, weight: .semibold)).textSelection(.enabled)
            if store.queryAnswerStyle == .mentor { TeacherBackgroundCard(objectID: entity.id) }
            if canShow(entity.evidence), !entity.summary.isEmpty { MarkdownText(markdown: entity.summary) }
            explanationButton(entity.name)
            HStack(spacing: 12) {
                Button {
                    guard let original = store.book?.entities.first(where: { $0.id == entity.id }) else { return }
                    draft = EntityEditDraft(entity: original, basis: KnowledgeUserEditsRuntime.record(original.id, kind: .entity, in: store.book!)?.basis ?? .interpretation); localError = nil; restoredDraft = false
                } label: { Label("编辑", systemImage: "square.and.pencil") }
                Spacer(minLength: 0)
                ObjectManagementControl(kind: .entity, id: entity.id, title: entity.name)
            }.buttonStyle(ReadingToolbarButtonStyle()).font(.system(size: 15)).disabled(store.isBusy)
            ForEach(entity.properties.keys.sorted().filter { canShow(entity.evidence) && entity.properties[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }, id: \.self) { key in
                VStack(alignment: .leading, spacing: 5) {
                    Text(fieldLabel(key, type: entity.typeID)).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    MarkdownText(markdown: entity.properties[key] ?? "")
                }
            }
            if canShow(entity.evidence), let lat = entity.latitude, let lon = entity.longitude {
                Label("\(lat), \(lon)", systemImage: "location").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if canShow(entity.evidence), let note = entity.locationNote, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            ForEach((store.componentDataBook?.events ?? []).filter { $0.participantIDs.contains(objectID) || $0.placeIDs.contains(objectID) }.compactMap(visibleEvent)) { event in
                Button { showObject(event.id) } label: { Label(event.name, systemImage: "calendar").frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
            }
            EvidenceList(evidence: visibleEvidence(entity.evidence))
        } else if let event = presentedEvent {
            KnowledgeOwnershipBadge(id: event.id, kind: .event)
            Text("事件").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.accent).padding(.horizontal, 10).padding(.vertical, 6).background(Palette.accent.opacity(0.08), in: Capsule())
            Text(event.name).font(.system(size: 25, weight: .semibold))
            if store.queryAnswerStyle == .mentor { TeacherBackgroundCard(objectID: event.id) }
            if canShow(event.evidence) { Label(event.dateText, systemImage: "clock").font(.subheadline).foregroundStyle(.secondary) }
            if canShow(event.evidence) { MarkdownText(markdown: event.summary) }
            explanationButton(event.name)
            if canShow(event.evidence) { linkGroup("地点", ids: event.placeIDs); linkGroup("参与者", ids: event.participantIDs) }
            EvidenceList(evidence: visibleEvidence(event.evidence))
            Button { if let current = store.book?.events.first(where: { $0.id == event.id }) { sharedEdit = .init(value: .event(current), store: store) } } label: {
                Label("修正事件介绍", systemImage: "square.and.pencil").frame(minHeight: 44)
            }.buttonStyle(ReadingToolbarButtonStyle()).help("修改共享的事件名称和概述；所有组件同步，后续 AI 整理保留。")
            ObjectManagementControl(kind: .event, id: event.id, title: event.name, showsTitle: true).disabled(store.isBusy)
        } else if projection?.owner != projectionOwner {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("读取本地介绍…").font(.callout).foregroundStyle(.secondary) }
        } else if store.book?.entities.contains(where: { $0.id == objectID }) == true || store.book?.events.contains(where: { $0.id == objectID }) == true {
            Text("当前阅读位置还没有可显示的介绍。").font(.callout).foregroundStyle(.secondary)
        } else if let document = store.componentDataBook?.activeDocuments.first(where: { $0.id == objectID }) {
            Text("Markdown 文档").font(.system(size: 13)).foregroundStyle(Palette.accent)
            Text(document.title).font(.system(size: 25, weight: .semibold))
            Button { store.openObject(document.id) } label: { Label("打开文档", systemImage: "doc.text").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(ReadingToolbarButtonStyle())
            ObjectManagementControl(kind: .document, id: document.id, title: document.title, showsTitle: true).disabled(store.isBusy)
            if !document.origin.hasPrefix("ai-perspective:") { DocumentPerspectiveView(document: document) }
            EvidenceList(evidence: document.evidence)
        } else if let unit = store.componentDataBook?.units.first(where: { $0.id == objectID }) {
            Text(unit.chapter).font(.title3); Text(unit.locator).font(.caption).foregroundStyle(.secondary)
            Text(String(unit.text.prefix(500))).font(typography.font(for: .source)).lineSpacing(6).textSelection(.enabled)
        } else {
            Text("对象已不存在，或已移入回收站。").font(.callout).foregroundStyle(.secondary)
        }
        ForEach((store.componentDataBook?.relations ?? []).filter { canShow($0.evidence) && ($0.fromID == objectID || $0.toID == objectID) }) { relation in
            if let title = visibleObjectTitle(relation.fromID == objectID ? relation.toID : relation.fromID) { HStack {
                KnowledgeOwnershipBadge(id: relation.id, kind: .relation, compact: true)
                Button { showObject(relation.fromID == objectID ? relation.toID : relation.fromID) } label: {
                    Label("\(relation.label) · \(title)", systemImage: "arrow.up.right").font(.system(size: 14)).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
                Spacer(minLength: 0)
                Button { if let current = store.book?.relations.first(where: { $0.id == relation.id }) { sharedEdit = .init(value: .relation(current), store: store) } } label: { Image(systemName: "square.and.pencil") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("修正关系名称；各组件共用，保留原文出处。").accessibilityLabel("修正关系名称").disabled(store.isBusy || store.editorDirty)
                Button {
                    let sourceBookID = store.bookID
                    Task { guard store.bookID == sourceBookID else { return }; await store.removeConnection(relation.id, relation: true) }
                } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("将这条知识关系移入回收站").accessibilityLabel("将知识关系移入回收站").disabled(store.isBusy || store.editorDirty)
            } }
        }
        ForEach((store.componentDataBook?.activeDocuments ?? []).filter { $0.linkedIDs.contains(objectID) }) { document in
            Button { Task { await store.openDocument(document) } } label: { Label(document.title, systemImage: "doc.text").font(.system(size: 14)).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle()) }
                .buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
        }
    }

    private func visibleEvent(_ event: KnowledgeEvent) -> KnowledgeEvent? {
        guard projection?.owner == projectionOwner else { return nil }
        return projection?.relatedEvents[event.id]
    }
    private func visibleObjectTitle(_ id: String) -> String? {
        guard projection?.owner == projectionOwner else { return nil }
        return projection?.names[id]
    }

    private func visibleEvidence(_ evidence: [Evidence]) -> [Evidence] {
        guard projection?.owner == projectionOwner else { return [] }
        guard let allowed = projection?.allowed else { return evidence }
        return evidence.filter { allowed.contains($0.unitID) }
    }
    private func canShow(_ evidence: [Evidence]) -> Bool {
        guard projection?.owner == projectionOwner else { return false }
        guard let allowed = projection?.allowed else { return true }
        return !evidence.isEmpty && evidence.allSatisfy { allowed.contains($0.unitID) }
    }
    private func explanationButton(_ name: String) -> some View {
        Button {
            store.selectedObjectID = objectID
            store.queryInteractionMode = .reading; store.queryScope = .page
            store.queryComposerDraft.text = store.queryAnswerStyle == .mentor ? "像一起读书那样，给我讲讲\(name)，以及这一页为什么会提到它。" : "请结合这一页原文解释\(name)，区分明载和推断。"
            store.readingCompanionVisible = true; store.readingCompanionTab = "chat"
            onClose?()
        } label: { Label(store.queryAnswerStyle == .mentor ? "听老师讲讲" : "继续核对原文", systemImage: "bubble.left.and.bubble.right").frame(minHeight: 44) }
            .buttonStyle(ReadingToolbarButtonStyle()).disabled(store.isQueryBusy)
    }

    private func key(bookID: String, entityID: String) -> ObjectInspectorDraftCache.Key {
        .init(owner: ObjectIdentifier(store), bookID: bookID, entityID: entityID)
    }
    private func cacheDraft() {
        guard let bookID = loadedBookID, let draft else { return }
        let cacheKey = key(bookID: bookID, entityID: draft.entity.id)
        if draft.isDirty { ObjectInspectorDraftCache.drafts[cacheKey] = draft }
        else { ObjectInspectorDraftCache.drafts.removeValue(forKey: cacheKey) }
    }
    private func restoreDraft(checkOtherDrafts: Bool = false) {
        guard let bookID = loadedBookID else { return }
        if store.book?.entities.contains(where: { $0.id == objectID }) == true,
           let retained = ObjectInspectorDraftCache.drafts[key(bookID: bookID, entityID: objectID)] {
            draft = retained; restoredDraft = true; return
        }
        // An item-driven popover can replace this View instead of changing `id`.
        // Bring the previous card back before asking how to leave its draft.
        guard checkOtherDrafts, let entry = ObjectInspectorDraftCache.drafts.first(where: { entry in
            entry.key.owner == ObjectIdentifier(store) && entry.key.bookID == bookID && entry.value.isDirty
                && store.book?.entities.contains(where: { $0.id == entry.key.entityID }) == true
        }) else { return }
        let requestedID = objectID
        displayedID = entry.key.entityID; draft = entry.value; restoredDraft = true
        pendingAction = .show(requestedID); showsDraftConfirmation = true
    }
    private func cancelEditing() {
        if let bookID = loadedBookID, let draft { ObjectInspectorDraftCache.drafts.removeValue(forKey: key(bookID: bookID, entityID: draft.entity.id)) }
        draft = nil; localError = nil; restoredDraft = false
    }
    private func request(_ action: PendingAction) {
        guard !saving else { return }
        if hasChanges { pendingAction = action; showsDraftConfirmation = true }
        else { cancelEditing(); perform(action) }
    }
    private func perform(_ action: PendingAction) {
        switch action {
        case .show(let next): displayedID = next; localError = nil; restoredDraft = false; restoreDraft()
        case .close: if let onClose { onClose() } else { store.selectedObjectID = nil }
        }
    }
    private func saveDraft(then action: PendingAction? = nil) {
        guard let draft, let expectedBookID = loadedBookID, !saving, !store.isBusy else { return }
        guard store.bookID == expectedBookID else { localError = "书籍已切换，草稿已保留，请返回原书后保存。"; return }
        do {
            guard let current = store.book?.entities.first(where: { $0.id == draft.entity.id }) else {
                throw ReadingError.invalid("卡片已不存在或已回收。草稿已保留，请先恢复原卡片。")
            }
            guard current == draft.original else {
                throw ReadingError.invalid("原卡片已在其他操作中更新。草稿已保留，请核对后取消并重新编辑，避免覆盖新内容。")
            }
            let entity = try draft.validated(types: store.book?.types ?? [])
            saving = true; localError = nil
            Task {
                let saved = await store.saveEntity(entity, inBook: expectedBookID, basis: draft.basis, expected: draft.original, onError: { message in
                    if loadedBookID == expectedBookID { localError = message }
                })
                saving = false
                if saved {
                    ObjectInspectorDraftCache.drafts.removeValue(forKey: key(bookID: expectedBookID, entityID: entity.id))
                    guard loadedBookID == expectedBookID else { return }
                    self.draft = nil; restoredDraft = false
                    if let action { perform(action) }
                } else if loadedBookID == expectedBookID, localError == nil { localError = "未能保存，所有输入已保留，请重试。" }
            }
        } catch { localError = error.localizedDescription; cacheDraft() }
    }
    private func fieldLabel(_ key: String, type: String) -> String {
        store.book?.types.first { $0.id == type }?.fields.first { $0.key == key }?.label ?? key
    }
    private func showObject(_ next: String) { request(.show(next)); store.focus(next) }
    private func linkGroup(_ title: String, ids: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !ids.isEmpty { Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary) }
            ForEach(ids, id: \.self) { target in
                if let name = visibleObjectTitle(target) {
                    Button { showObject(target) } label: { Text(name).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
                }
            }
        }
    }
}

private struct ObjectManagementControl: View {
    @EnvironmentObject private var store: AppStore
    let kind: WorkspaceDeletion.Kind
    let id: String
    let title: String
    var showsTitle = false
    @State private var owner: WorkspacePickerOwner?
    @State private var presented = false
    private var heading: String { kind == .document ? "文档管理" : kind == .event ? "事件管理" : "卡片管理" }
    var body: some View {
        Button { owner = WorkspacePickerOwner(store: store); presented = true } label: {
            if showsTitle { Label(heading, systemImage: "ellipsis").font(.system(size: 14)).frame(minHeight: 44).padding(.horizontal, 8) }
            else { Image(systemName: "ellipsis").frame(width: 40, height: 40) }
        }.buttonStyle(ReadingQuietButtonStyle()).help(heading + "：查看可执行的操作与说明。")
            .popover(isPresented: $presented) {
                ManagementActionPopover(title: heading, options: options, width: 360, close: { presented = false }, select: { action in
                    guard let owner, owner.matches(store), !store.isBusy else { return }; presented = false
                    Task { @MainActor in
                        await Task.yield(); guard owner.matches(store), !store.isBusy else { return }
                        if action == "graph", let document = store.book?.activeDocuments.first(where: { $0.id == id }) { await store.addDocumentToGraph(document) }
                        else if action == "trash" { store.requestDeletion(kind, id: id, title: title) }
                    }
                })
            }
            .onChange(of: store.collectionOwnerKey) { _, _ in presented = false; owner = nil }
    }
    private var options: [ManagementActionOption] {
        var values: [ManagementActionOption] = []
        if kind == .document { values.append(.init(id: "graph", title: "加入导图", detail: "为这篇笔记添加一个导图节点，正文保留。", icon: "point.3.connected.trianglepath.dotted")) }
        values.append(.init(id: "trash", title: "移入回收站…", detail: "确认后移入回收站，之后仍可恢复。", icon: "trash", destructive: true))
        return values
    }
}
