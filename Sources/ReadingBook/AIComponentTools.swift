import AppKit
import Foundation
import ReadingCore

/// A mounted workspace reports its actual unobscured canvas. Route equality
/// alone cannot prove that a component is visible behind settings or a sheet.
struct ReadingComponentPresentation: Equatable {
    let mountID: UUID
    let root: URL
    let bookID: String?
    let sourceHash: String?
    let route: String
    let unobscured: Bool
    @MainActor func matches(_ store: AppStore, route expected: String) -> Bool {
        let foreground = expected == "editor" ? store.isNotesForeground : (store.route == expected && !store.hasWorkspaceAuxiliary)
        return unobscured && foreground && root == store.libraryRootURL && bookID == store.bookID && sourceHash == store.book?.sourceHash
            && route == expected
            && !store.showingSettings && !store.showingPlugins && !store.showingOCR
            && store.errorMessage == nil && store.deletionRequest == nil
            && NSApp?.modalWindow == nil && NSApp?.keyWindow?.attachedSheet == nil
    }
}

/// Navigation belongs to one request and one library, including when another
/// library happens to contain a book with identical IDs and source bytes.
struct ReadingQueryHostOwner {
    let root: URL
    let bookID: String
    let sourceHash: String
    let runID: UUID?
    @MainActor func matches(_ store: AppStore) -> Bool {
        !Task.isCancelled && store.libraryRootURL == root && store.bookID == bookID && store.book?.sourceHash == sourceHash &&
            (runID == nil || store.queryRunID == runID)
    }
}

@MainActor final class ReadingComponentToolSession {
    var createdCount = 0
    var backgroundSavedRevision: String?
    var editProtections: [String: ReadingComponentEditProtection] = [:]
    let grant: ControlledWriteGrant?
    let snapshot: ReadingQuerySnapshot?
    let context: ReadingContext?
    let progressID: UUID?
    init(grant: ControlledWriteGrant? = nil, snapshot: ReadingQuerySnapshot? = nil, context: ReadingContext? = nil, progressID: UUID? = nil,
         currentView: ViewDefinition? = nil) {
        self.grant = grant; self.snapshot = snapshot; self.context = context
        self.progressID = progressID
        if let currentView { rememberLayout(currentView) }
    }
    func rememberLayout(_ view: ViewDefinition) {
        if view.composition != nil, editProtections[view.id] == nil {
            editProtections[view.id] = ReadingComponentEditProtection(view)
        }
    }
    func observeLayout(_ view: ViewDefinition) {
        rememberLayout(view)
        editProtections[view.id]?.observeDirectory(view)
    }
}

@MainActor extension AppStore {
    func readingComponentBusyReasons() -> [String] {
        var reasons: [String] = []
        if NSEvent.pressedMouseButtons != 0 { reasons.append("pointer") }
        if !canEditAISettings { reasons.append("application_operation") }
        if storageState.working { reasons.append("storage") }
        if isSavingDocument { reasons.append("document_save") }
        if isCommittingLocalWrite { reasons.append("local_write") }
        return reasons
    }
    func awaitReadingComponentAvailability(owner: ReadingQueryHostOwner, saveOnly: Bool = false) async throws -> [String] {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while true {
            try Task.checkCancellation()
            guard owner.matches(self) else { throw CancellationError() }
            let reasons = readingComponentBusyReasons().filter { !saveOnly || $0 != "pointer" }
            guard !reasons.isEmpty else { return [] }
            let transient = reasons.allSatisfy { $0 == "document_save" || $0 == "local_write" }
            guard transient, !editorDirty, positionNoteRequest == nil, positionNoteBinding == nil,
                  ContinuousClock.now < deadline else { return reasons }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func performReadingComponentAction(_ name: String, data: Data, owner: ReadingQueryHostOwner,
                                       session: ReadingComponentToolSession, background: Bool = false,
                                       preferSavingOnReader: Bool = false) async throws -> Data {
        guard owner.matches(self), self.book != nil else { throw CancellationError() }
        let registry = WorkspaceComponentRegistry.shared
        if name == "components_list" {
            guard let book else { throw CancellationError() }
            let page = try ReadingComponentDirectoryRequest.decode(data)
            if let id = page.viewID {
                let current = try await repository.readReadingComponentDirectory(bookID: book.id, sourceHash: book.sourceHash,
                    request: page, reuseWithin: session.snapshot, includeRelations: session.grant != nil)
                guard owner.matches(self) else { throw CancellationError() }
                guard let current, let descriptor = registry.component(for: current.view) else {
                    if let definition = ReadingWorkbench.definition(for: id) {
                        let template = ViewDefinition(id: id, title: ReadingWorkbench.title(for: id), kind: .knowledge,
                            rendererID: "reading.composition", scope: "current", composition: definition)
                        var declaration = try ReadingComponentDeclaration.page(template, request: page, types: book.types)
                        for key in ["viewID", "layoutRevision", "canRestoreLayout"] { declaration.removeValue(forKey: key) }
                        declaration["templateID"] = id
                        declaration["componentShowArguments"] = ["componentID": "reading.composition", "templateID": id]
                        return try viewToolResult("success", "这是模板的布局骨架。可直接使用componentShowArguments，或按需求调整composition后提交。", extra: declaration)
                    }
                    return try viewToolResult("unsupported", "没有这个可用工作台；请从目录选择，不要另建替代错误ID。")
                }
                guard !current.data.isEmpty, let declarationValue = try JSONSerialization.jsonObject(with: current.data) as? [String: Any] else {
                    throw ReadingError.invalid("此视图没有可原位完善的组合定义。")
                }
                var declaration = declarationValue
                session.observeLayout(current.view)
                declaration["components"] = [["id": descriptor.id, "title": descriptor.title, "customDefinition": descriptor.requiresDefinition]]
                let status = declaration["definitionComplete"] as? Bool == true ? "已一次返回元件、布局和数据源。" : "这是当前工作台的显示定义。"
                let usesScopedRelations = declaration["scopedRelationBindings"] != nil
                    ? "可用scopedRelationBindings的当前已存关系直接修订。沿用已取得的定义和关系，范围或资料有变化、确有字段缺失时再查。"
                    : "此定义不包含书中事实或笔记正文。"
                return try viewToolResult("success", status + "以同一viewID和此layoutRevision完善，不新增入口。" + usesScopedRelations, extra: declaration)
            }
            let components: [[String: Any]] = registry.components.filter { $0.id != "book.scheme" }.map { descriptor in
                let views = book.views.filter { view in
                    descriptor.requiresDefinition ? view.rendererID == descriptor.id : registry.equivalent(view, descriptor)
                }
                return ["id": descriptor.id, "title": descriptor.title, "purpose": descriptor.purpose,
                    "customDefinition": descriptor.requiresDefinition, "permanent": descriptor.permanent,
                    "viewCount": views.count]
            }
            let disabledPacks = Set(book.disabledPluginIDs)
            let enabledIDs = Set(enabledViews.map(\.id))
            let catalogueViews = book.views.dropFirst(page.offset).prefix(page.limit)
            let views: [[String: Any]] = catalogueViews.map { view in
                var row: [String: Any] = ["id": view.id, "componentID": registry.component(for: view)?.id ?? (view.rendererID ?? view.kind.rawValue),
                    "title": String(view.title.prefix(40)), "enabled": enabledIDs.contains(view.id),
                    "inNavigation": view.configuration?["presentation"] != "inline",
                    "canUpdateDefinition": view.rendererID == "reading.composition"]
                let packs = book.plugins.lazy.filter {
                    !disabledPacks.contains($0.id) && $0.views.contains { $0.id == view.id }
                }.prefix(3).map { ["id": $0.id, "name": String($0.name.prefix(40)), "version": $0.version] as [String: Any] }
                if !packs.isEmpty { row["readingPacks"] = Array(packs) }
                return row
            }
            return try viewToolResult("success", "按当前需求选择组件；显示配置不代表已有分析。", extra: ["components": components,
                "views": views, "totalViews": book.views.count, "pageLimit": page.limit,
                "nextOffset": page.offset + views.count < book.views.count ? page.offset + views.count as Any : NSNull(),
                "mapMarkerAssets": SpatialMarkerAssets.selectable.map { ["id": $0.id, "title": $0.title] },
                "templates": ReadingWorkbench.templateIDs.map { id in ["id": id, "componentID": "reading.composition", "title": ReadingWorkbench.title(for: id), "purpose": ReadingWorkbench.purpose(for: id)] },
                "currentViewID": enabledIDs.contains(self.route) ? self.route as Any : NSNull(),
                "workbenchUse": "相同读法先复用或原位完善，补地图/时间/事件也不另建；场景由本次范围决定。明确另存独立读法才createNew:true。",
                "customComponents": "只能组合现有元件，不执行代码；打开的组件沿用这次提问的原文范围，正文读取仍限本次授权。"])
        }
        let request = try ReadingComponentRequest.decode(data, types: book?.types)
        let saveOnly = request.saveOnly ?? (preferSavingOnReader && self.route == "reader" && request.compositionEdits != nil)
        guard background || (!editorDirty && positionNoteRequest == nil && positionNoteBinding == nil) else {
            return try viewToolResult("needs_confirmation", "请先保存或放弃正在编辑的笔记，或完成位置选择；没有切走。")
        }
        let busy = if background {
            readingComponentBusyReasons().filter { !["pointer", "document_save", "local_write"].contains($0) }
        } else {
            try await awaitReadingComponentAvailability(owner: owner, saveOnly: saveOnly)
        }
        // A local save can finish while waiting. Read the current project and
        // recheck the reader's draft before validating the requested revision.
        guard owner.matches(self), let book else { throw CancellationError() }
        guard background || (!editorDirty && positionNoteRequest == nil && positionNoteBinding == nil) else {
            return try viewToolResult("needs_confirmation", "请先完成正在编辑的笔记或位置选择；没有切走。")
        }
        guard busy.isEmpty else {
            let message = busy.contains("pointer") ? "鼠标仍在操作，未抢占界面。" : "应用正在完成其他操作，未切换界面；已保存成果保留。"
            return try viewToolResult("busy", message, extra: ["busyReasons": busy])
        }
        let savedView = request.viewID.flatMap { id in enabledViews.first { $0.id == id && $0.configuration?["presentation"] != "inline" } }
        // A saved view already owns its renderer. The model need not repeat a
        // second, different kind of ID to open it. An explicit mismatch remains
        // an error, rather than silently opening another component.
        let componentID = request.componentID ?? savedView.flatMap { registry.component(for: $0)?.id }
        guard name == "component_show", let componentID, componentID != "book.scheme", let descriptor = registry.component(id: componentID) else {
            return try viewToolResult("unsupported", "这个组件没有安装，请从组件目录选择。")
        }
        let route: String
        var created = false
        var layoutAdjusted = false
        var definitionUpdated = false
        var namedStagesChanged = false
        let patch = request.patch
        let structure = request.compositionEdits
        var patchRebased = false
        var priorPatchDefinition: CompositionDefinition?
        var savedStructure: ReadingComponentInstallation?
        let composition = request.resolvedComposition
        let hasProgressGroups = request.submittedParts.contains { $0.progressGroups?.isEmpty == false }
        if request.viewID != nil {
            guard let view = savedView,
                  descriptor.requiresDefinition ? view.rendererID == descriptor.id : registry.equivalent(view, descriptor) else {
                return try viewToolResult("unsupported", "本书没有这个已启用的组件视图；没有改动配置。")
            }
            route = view.id
            session.rememberLayout(view)
            if composition != nil || structure != nil || request.layout != nil || patch != nil || request.markerAssets != nil || request.markerOverrides != nil || request.restoreLayout == true || request.timelinePartID != nil {
                guard let revision = request.layoutRevision else { throw ReadingError.invalid("请先取得当前布局版本。") }
                let stageUpdate: ReadingTimelineProgressUpdate?
                if let partID = request.timelinePartID, let groups = request.progressGroups {
                    guard let snapshot = session.snapshot else { throw ReadingError.invalid("阶段分组需要本次阅读范围。") }
                    stageUpdate = .init(partID: partID, groups: groups, snapshot: snapshot)
                } else { stageUpdate = nil }
                if hasProgressGroups || request.markerOverrides != nil || request.submittedParts.contains(where: { $0.markerOverrides?.isEmpty == false }) {
                    guard let snapshot = session.snapshot else { throw ReadingError.invalid("事件分组和单对象素材需要本次阅读范围。") }
                    let scoped = try ReadingComponentProjection.project(snapshot, in: book)
                    try request.validateMarkerReferences(in: scoped, preserving: view.composition)
                    if hasProgressGroups { try request.validateProgressReferences(in: scoped, preserving: view.composition) }
                }
                let saved = try await withLocalToolProgress(session.progressID, phase: .saving) {
                    try await repository.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash,
                        viewID: view.id, expectedRevision: revision, layout: request.layout, rootID: request.rootID,
                        restore: request.restoreLayout == true, markerAssets: request.markerAssets, markerOverrides: request.markerOverrides,
                        composition: composition, title: request.title, progressUpdate: stageUpdate, grant: session.grant, patch: patch,
                        editProtection: session.editProtections[view.id], compositionEdits: structure)
                }
                guard owner.matches(self) else { throw CancellationError() }
                if let continued = saved.editProtection { session.editProtections[view.id] = continued }
                priorPatchDefinition = saved.priorComposition
                patchRebased = saved.patchRebased
                layoutAdjusted = saved.view.composition != view.composition
                definitionUpdated = saved.view.composition?.sources != view.composition?.sources || saved.view.composition?.parts != view.composition?.parts || saved.view.title != view.title
                namedStagesChanged = saved.view.composition?.parts.contains { part in
                    part.progressGroups?.isEmpty == false
                        && view.composition?.parts.first(where: { $0.id == part.id })?.progressGroups != part.progressGroups
                } == true
                if structure != nil { savedStructure = saved }
                if saved.view != view { publish(saved.project) }
            }
        } else if descriptor.permanent {
            guard composition == nil else { throw ReadingError.invalid("这个组件不接受组合定义。") }
            guard !background else {
                return try viewToolResult("unsupported", "这个内置页面无需组装。在后台可选择已有工作台或用组件定义保存可打开的成果。")
            }
            route = descriptor.rendererID ?? descriptor.kind.rawValue
        } else if request.createNew != true, let existing = enabledViews.first(where: { view in
            guard view.configuration?["presentation"] != "inline" else { return false }
            if descriptor.requiresDefinition {
                return view.rendererID == descriptor.id && composition != nil && view.composition == composition && (request.templateID != nil || view.title == (request.title ?? "本书专属视图"))
            }
            return composition == nil && registry.equivalent(view, descriptor)
        }) {
            // Navigation needs no canonical reload or publication. In
            // particular, repeated AI presentation must not invalidate graph
            // and composition preparations for unchanged book content.
            route = existing.id
        } else {
            guard descriptor.requiresDefinition == (composition != nil) else {
                return try viewToolResult("unsupported", "请提供组合定义，或选择已经保存的视图。")
            }
            if let definition = composition {
                try CompositionRuntime.validate(definition, in: book)
                if hasProgressGroups || definition.parts.contains(where: { $0.markerOverrides?.isEmpty == false }) {
                    guard let snapshot = session.snapshot else { throw ReadingError.invalid("事件分组和单对象素材需要本次阅读范围。") }
                    let scoped = try ReadingComponentProjection.project(snapshot, in: book)
                    try request.validateMarkerReferences(in: scoped)
                    if hasProgressGroups { try request.validateProgressReferences(in: scoped) }
                }
            }
            if descriptor.requiresDefinition, request.createNew != true {
                let reusable = enabledViews.filter { $0.rendererID == descriptor.id && $0.configuration?["presentation"] != "inline" }
                if !reusable.isEmpty {
                    return try viewToolResult("reuse_required", "本书已有可完善的工作台，尚未新建。相同读法请先components_list(viewID)读取，再以同一viewID、layoutRevision和composition补充。只有明确另存独立读法才createNew:true。", extra: [
                        "existingViews": reusable.prefix(8).map { ["id": $0.id, "title": String($0.title.prefix(80))] },
                        "existingViewsPartial": reusable.count > 8])
                }
            }
            // Repeated tool calls reuse the same declaration; a single turn may
            // not fill the sidebar with unbounded generated pages.
            guard session.createdCount < 3 else { return try viewToolResult("busy", "这次已经加入三个组件，请先使用它们。") }
            let title = composition == nil ? descriptor.title : (request.title ?? request.templateID.map { ReadingWorkbench.title(for: $0) } ?? "本书专属视图")
            let definition = ViewDefinition(id: "chat-component-" + UUID().uuidString, title: title, kind: descriptor.kind,
                rendererID: descriptor.rendererID, scope: "current", composition: composition)
            let saved = try await withLocalToolProgress(session.progressID, phase: .saving) {
                try await repository.ensureReadingComponent(bookID: book.id, sourceHash: book.sourceHash,
                    view: definition, equivalentKinds: descriptor.aliases, forceNew: request.createNew == true, grant: session.grant)
            }
            // The atomic append may have completed before cancellation. Keep
            // it on disk, but never publish/navigate into a different owner.
            guard owner.matches(self) else { throw CancellationError() }
            publish(saved.project)
            route = saved.view.id; created = saved.created
            guard enabledViews.contains(where: { $0.id == route }) else {
                return try viewToolResult("conflict", "组件保存后界面已更新，请重新选择；没有打开旧视图。", extra: ["created": created, "opened": false])
            }
            if created { session.createdCount += 1 }
        }
        guard owner.matches(self) else { throw CancellationError() }
        if saveOnly, !background, let savedStructure {
            return try await savedLayoutResult(savedStructure, openStatus: "not_requested")
        }
        if background {
            guard let snapshot = session.snapshot, let view = self.book?.views.first(where: { $0.id == route }) else {
                return try viewToolResult("conflict", "当前工作台或本次阅读范围已更新，无法准备打开。", extra: ["viewID": route, "opened": false])
            }
            let revision = try ReadingComponentLayout.revision(view)
            if request.confirmationOnly == true, request.viewID == route,
               session.backgroundSavedRevision == revision, queryProgressState.value.runID == session.progressID,
               let saved = savedBackgroundWorkbench, saved.viewID == route, saved.snapshot.sharesReadingScope(with: snapshot),
               let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               Set(fields.keys).isSubset(of: ["viewID", "componentID", "confirmationOnly"]) {
                return try viewToolResult("success", "已确认同一份后台保存结果，可从左下角打开。", extra: [
                    "viewID": route, "rendererID": descriptor.id, "componentTitle": view.title, "layoutRevision": revision,
                    "saved": true, "presentationDeferred": true, "opened": false, "confirmationOnly": true, "analysisCreated": false])
            }
            let receipt = try await componentResult(opened: false, savedRevision: revision)
            guard owner.matches(self) else { throw CancellationError() }
            guard let current = self.book?.views.first(where: { $0.id == route }), current == view else {
                return try viewToolResult("conflict", "生成回执时工作台发生变化，请检查当前定义。", extra: ["viewID": route, "opened": false])
            }
            let names = view.composition.map { definition in
                definition.parts.map { CompositionLabels.title(for: $0, in: definition, types: self.book?.types ?? []) }
            } ?? [descriptor.title]
            let result = BackgroundWorkbenchResult(viewID: route, title: view.title, parts: names, snapshot: snapshot, context: session.context)
            if let bookmark = try? ReadingComponentSourceBookmark(snapshot: snapshot, context: session.context) {
                rememberComponentSource(bookmark, route: route, activate: false)
            }
            keepBackgroundWorkbench(result, progressID: session.progressID, savedNamedStages: namedStagesChanged || (created && hasProgressGroups))
            session.backgroundSavedRevision = revision
            return receipt
        }
        // The repository append can suspend while the reader starts editing.
        // Keep any appended configuration, but never dismiss the new draft.
        guard !editorDirty, positionNoteRequest == nil, positionNoteBinding == nil else {
            if let savedStructure { return try await savedLayoutResult(savedStructure, openStatus: "needs_confirmation") }
            return try viewToolResult("needs_confirmation", "组件配置已保留；请先完成笔记编辑或位置选择，未切换界面。",
                extra: ["viewID": route, "created": created, "opened": false, "analysisCreated": false])
        }
        guard requestedWorkspaceRoute == nil || requestedWorkspaceRoute == route else {
            if let savedStructure { return try await savedLayoutResult(savedStructure, openStatus: "busy") }
            return try viewToolResult("busy", "已有其他界面切换正在处理，未覆盖这次操作。",
                extra: ["viewID": route, "created": created, "opened": false, "analysisCreated": false])
        }
        if let snapshot = session.snapshot {
            let current = readingComponentView
            if current?.route != route || current?.snapshot?.scopeFingerprint != snapshot.scopeFingerprint {
                do { try installComponentView(route: route, snapshot: snapshot, context: session.context) }
                catch let error as ReadingError {
                    if let savedStructure { return try await savedLayoutResult(savedStructure, openStatus: "unavailable", detail: error.localizedDescription) }
                    throw error
                }
            }
        }
        func addStructureProof(to extra: inout [String: Any], from saved: ReadingComponentInstallation) throws {
            guard let structure, let definition = saved.view.composition else { return }
            extra["layoutSaved"] = true
            var positions = structure.savedCardPositions(in: definition, types: saved.project.types)
            while !positions.isEmpty, try JSONSerialization.data(withJSONObject: positions).count > 3_500 { positions.removeLast() }
            if !positions.isEmpty { extra["savedCardPositions"] = positions }
            if positions.count < structure.targetCardPositionIDs.count { extra["savedCardPositionsPartial"] = true }
            let groups = try structure.savedContainerOrders(in: definition, previous: saved.priorComposition, types: saved.project.types)
            if !groups.orders.isEmpty { extra["savedContainerOrders"] = groups.orders }
            if groups.partial { extra["savedContainerOrdersPartial"] = true }
            if saved.patchRebased { extra["cardEditsRebased"] = true }
        }
        func savedLayoutResult(_ saved: ReadingComponentInstallation, openStatus: String, detail: String? = nil) async throws -> Data {
            guard let definition = saved.view.composition else { throw ReadingError.invalid("已保存的工作台缺少组合定义。") }
            var extra: [String: Any] = ["viewID": saved.view.id, "rendererID": descriptor.id, "componentTitle": saved.view.title,
                "layoutRevision": try ReadingComponentLayout.revision(saved.view), "opened": false, "openStatus": openStatus,
                "created": false, "analysisCreated": false, "layoutAdjusted": layoutAdjusted, "definitionUpdated": definitionUpdated,
                "compositionParts": try ReadingComponentManifest.summary(definition, types: saved.project.types)]
            try addStructureProof(to: &extra, from: saved)
            if let frozen = session.snapshot, let edited = structure?.targetPartIDs,
               definition.parts.contains(where: { $0.primitive == .table && edited.contains($0.id) }) {
                let project = saved.project
                do {
                    let data = try await Task.detached(priority: .utility) {
                        let proof = try ReadingComponentManifest.boundContent(definition, project: project, snapshot: frozen, preferredPartIDs: edited)
                        return try JSONSerialization.data(withJSONObject: proof)
                    }.value
                    try Task.checkCancellation()
                    guard owner.matches(self) else { throw CancellationError() }
                    if try JSONSerialization.data(withJSONObject: extra).count + data.count <= 14_000 {
                        extra["boundContent"] = try JSONSerialization.jsonObject(with: data)
                    } else {
                        extra["boundContentUnavailable"] = "数据投影超过本次回执空间。"
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { extra["boundContentUnavailable"] = "本次保存范围的数据投影未取得。" }
            }
            if let detail { extra["openDetail"] = String(detail.prefix(300)) }
            let status = openStatus == "not_requested" ? "已保存到原工作台，保留当前阅读位置。" : "布局已保存，界面还未确认打开。"
            return try viewToolResult("success", status + "卡名和顺序依据savedCardPositions及savedContainerOrders。只需回答保存结果时可直接作答。需要展示时单独打开已有viewID，无需再提交同一修改。", extra: extra)
        }
        func componentResult(opened: Bool, savedRevision: String? = nil) async throws -> Data {
            let confirmationOnly = opened && request.confirmationOnly == true && !created && !layoutAdjusted && !definitionUpdated
            var extra: [String: Any] = ["rendererID": descriptor.id, "componentTitle": self.book?.views.first(where: { $0.id == route })?.title ?? descriptor.title,
                "viewID": route, "created": created, "opened": opened, "analysisCreated": false, "layoutAdjusted": layoutAdjusted, "definitionUpdated": definitionUpdated,
                "confirmationOnly": confirmationOnly, "sourceScope": session.snapshot?.displayTitle ?? "跟随阅读位置", "displayPurpose": descriptor.purpose]
            if !opened { extra["saved"] = true; extra["presentationDeferred"] = true }
            if !confirmationOnly, let view = self.book?.views.first(where: { $0.id == route }), let definition = view.composition {
                extra["compositionParts"] = try ReadingComponentManifest.summary(definition, types: readingComponentView?.projection?.types ?? [])
                if let patch {
                    extra["savedDisplayFields"] = try patch.savedFields(in: definition, previous: priorPatchDefinition, types: self.book?.types ?? [])
                    if patchRebased { extra["patchRebased"] = true }
                }
                if let structure {
                    extra["changedParts"] = definition.parts.filter { structure.targetPartIDs.contains($0.id) }.map {
                        ["id": $0.id, "primitive": $0.primitive.rawValue, "sourceID": $0.sourceID]
                    }
                    if let savedStructure, savedStructure.view == view { try addStructureProof(to: &extra, from: savedStructure) }
                }
                if let frozen = session.snapshot, let project = self.book {
                    do {
                        let allowEditing = session.grant != nil
                        let checkPlaceLinks = patch == nil && session.grant?.permissions.contains(.knowledge) == true
                            && (created || definitionUpdated)
                        let editedParts = structure?.targetPartIDs ?? patch?.targetPartIDs(in: definition) ?? []
                        let content = try await Task.detached(priority: .utility) {
                            var value: [String: Any] = ["boundContent": try ReadingComponentManifest.boundContent(
                                definition, project: project, snapshot: frozen, reviewEventPlaces: checkPlaceLinks, preferredPartIDs: editedParts)]
                            if allowEditing, let options = try? ReadingTimelineProgressDirectory.make(view: view, in: project, snapshot: frozen), !options.isEmpty {
                                value["timelineProgressEdits"] = options
                            }
                            return try JSONSerialization.data(withJSONObject: value)
                        }.value
                        guard owner.matches(self) else { throw CancellationError() }
                        if let values = try JSONSerialization.jsonObject(with: content) as? [String: Any] {
                            extra.merge(values) { _, current in current }
                            if let bound = values["boundContent"] as? [String: Any],
                               let readers = bound["rangeReading"] as? [[String: Any]], !readers.isEmpty {
                                extra["rangeReading"] = readers
                            }
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { extra["boundContentUnavailable"] = "本次数据投影未取得，不能从标题猜测图中主体。" }
                }
                extra["layoutRevision"] = try savedRevision ?? ReadingComponentLayout.revision(view)
                session.observeLayout(view)
                extra["rootID"] = definition.rootID; extra["canRestoreLayout"] = view.previousLayout != nil
                let admittedReferences: (objects: Set<String>, actions: Set<String>)?
                if definition.parts.contains(where: { $0.markerOverrides?.isEmpty == false }),
                   let snapshot = session.snapshot, let current = self.readingComponentView,
                   current.route == route, current.snapshot?.scopeFingerprint == snapshot.scopeFingerprint, let projected = current.projection {
                    admittedReferences = try SpatialMarkerOverrides.referenceIDs(in: projected)
                } else { admittedReferences = nil }
                extra["mapParts"] = try definition.parts.filter { $0.primitive == .map }.map { part -> [String: Any] in
                    ["id": part.id, "markerAssets": part.markerAssets as Any? ?? NSNull(),
                     "markerOverrides": try part.markerOverrides.flatMap { choices in try admittedReferences.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode(choices.restricted(to: $0))) } } ?? NSNull()]
                }
                if definition.parts.contains(where: { $0.primitive == .map }) { extra["mapMarkerAssets"] = SpatialMarkerAssets.selectable.map { ["id": $0.id, "title": $0.title] } }
                // Reuse the exact projection installed for this question;
                // never derive a convenience directory from the full book.
                if definition.parts.contains(where: { $0.primitive == .map }), let snapshot = session.snapshot,
                   let state = self.readingComponentView, state.route == route,
                   state.snapshot?.scopeFingerprint == snapshot.scopeFingerprint, let projected = state.projection,
                   let catalog = try? ReadingMapKindCatalog.make(in: projected),
                   let encoded = try? JSONEncoder().encode(catalog),
                   let value = try? JSONSerialization.jsonObject(with: encoded) {
                    extra["mapKinds"] = value
                    extra["mapKindsScope"] = "当前提问获准资料的唯一kind；eventCount/actionCount分别计数，同一kind共用一个素材。partial为true时并非全量。选类别素材通常无需再逐页查询全部事件和关系。"
                }
                if patch == nil && structure == nil {
                    let encoded = try JSONEncoder().encode(definition.layout)
                    if encoded.count <= 10_000 { extra["layout"] = try JSONSerialization.jsonObject(with: encoded) }
                    else { extra["layoutUnavailable"] = "布局超过单次回执大小，未返回完整布局，请勿猜测或覆盖。" }
                }
            }
            for key in ["layout", "mapKinds", "mapParts", "mapMarkerAssets", "timelineProgressEdits", "boundContent", "changedParts"] where extra[key] != nil {
                if try JSONSerialization.data(withJSONObject: extra).count <= 14_000 { break }
                extra.removeValue(forKey: key); extra["declarationDetailsOmitted"] = true
            }
            let message = !opened ? "工作台已保存，可从左下角打开。回执记录的是保存时的组件和资料。"
                : definitionUpdated ? "已在同一个工作台中完善元件或联动，入口与ID不变；共享分析、笔记与原书保留，可恢复上次显示。"
                : layoutAdjusted ? "已保存现有组件的布局或地图素材；右键地图的全部内容按钮可恢复上次显示。"
                : created ? "已加入并打开独立工作台；显示已有资料，尚未新增分析。" : "已打开已有组件；没有重复创建。"
            let guide = extra["layoutSaved"] as? Bool == true
                ? " 卡名和顺序依据保存位置与容器顺序回执；仅说明保存结果时可直接作答。" : ""
            return try viewToolResult("success", message + guide, extra: extra)
        }
        if renderedComponentPresentation?.matches(self, route: route) == true {
            // Repeated same-route intentions can be coalesced by onChange.
            // A genuine presentation needs neither a new navigation nor another
            // whole-workspace update; clear only an identical redundant intent.
            if requestedWorkspaceRoute == route { requestedWorkspaceRoute = nil }
            return try await componentResult(opened: true)
        }
        let mounted = try await withLocalToolProgress(session.progressID, phase: .presenting) {
            requestedWorkspaceRoute = route
            for _ in 0..<75 {
                guard owner.matches(self) else { throw CancellationError() }
                if renderedComponentPresentation?.matches(self, route: route) == true && requestedWorkspaceRoute == nil { return true }
                try await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
        if mounted { return try await componentResult(opened: true) }
        if let savedStructure { return try await savedLayoutResult(savedStructure, openStatus: "pending") }
        return try viewToolResult("busy", created ? "组件配置已加入，但界面尚未完成打开。" : "界面尚未完成打开。",
            extra: ["viewID": route, "created": created, "opened": false, "analysisCreated": false])
    }
    func restoreReadingComponentLayout(_ viewID: String) async {
        guard let book, let view = book.views.first(where: { $0.id == viewID }), view.composition != nil,
              view.previousLayout != nil, !editorDirty, positionNoteRequest == nil, positionNoteBinding == nil,
              !isCommittingLocalWrite, !isSavingDocument, !storageState.working else { return }
        let owner = ReadingQueryHostOwner(root: libraryRootURL, bookID: book.id, sourceHash: book.sourceHash, runID: nil)
        isCommittingLocalWrite = true
        defer { isCommittingLocalWrite = false }
        do {
            let saved = try await repository.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash,
                viewID: viewID, expectedRevision: ReadingComponentLayout.revision(view), layout: nil, restore: true)
            guard owner.matches(self) else { return }
            publish(saved.project); activity = "已恢复上次显示，书籍资料保持不变。"
        } catch { if owner.matches(self) { errorMessage = error.localizedDescription } }
    }

}
