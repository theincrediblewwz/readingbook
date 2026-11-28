import Foundation
import XCTest
@testable import ReadingCore

final class BookSchemeTests: XCTestCase {
    private func project() -> BookProject {
        var book = BookProject(title: "代数", originalName: "algebra.pdf", sourceHash: "source", units: [SourceUnit(id: "p1", order: 0, chapter: "第一章", page: 1, text: "初等行变换保持线性方程组的解集。")])
        PluginEngine.seed(&book)
        book.plan = ReadingPlan(methodIDs: ["textbook"], rationale: "教材精读", focus: [])
        book.views = [ViewDefinition(id: "notes", title: "我的笔记", kind: .editor)]
        book.documents = [DocumentRecord(id: "user-note", title: "自己的理解")]
        return book
    }
    private func proposed(_ book: BookProject) -> BookProject {
        var next = book
        next.views.append(ViewDefinition(id: "matrix-cards", title: "矩阵", kind: .cards, typeIDs: ["matrix"]))
        next.types.append(EntityType(id: "matrix", name: "矩阵", fields: [TypeField(key: "shape", label: "形状")]))
        next.plan = ReadingPlan(methodIDs: ["textbook", "analytical"], rationale: "理解定义并检视推导", focus: ["行变换"])
        return next
    }
    private func encode<T: Encodable>(_ value: T) throws -> Data { let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(value) }

    func testPreviewDoesNotActivateConfigurationOrAlterUserWork() throws {
        let original = project(), next = proposed(original)
        let preview = try BookSchemeRuntime.stageAIProposal(from: original, proposed: next)
        XCTAssertEqual(try BookSchemeConfiguration(project: preview).fingerprint(), try BookSchemeConfiguration(project: original).fingerprint())
        XCTAssertNotNil(preview.bookSchemes?.pending)
        XCTAssertEqual(try encode(preview.documents), try encode(original.documents))
        XCTAssertEqual(try encode(preview.coverage), try encode(original.coverage))
        XCTAssertEqual(preview.units, original.units)
        XCTAssertNil(preview.paragraphReceipts)
    }

    func testSelectionApplyAndUndoPreservesReferencedDefinitionsAndDocuments() throws {
        let original = project()
        var book = try BookSchemeRuntime.stageAIProposal(from: original, proposed: proposed(original))
        book.views.append(ViewDefinition(id: "manual-book.scheme", title: "书本方案", kind: .workflow, rendererID: "book.scheme"))
        var selection = try XCTUnwrap(book.bookSchemes?.pending?.selection)
        selection.methodIDs = ["analytical"]
        try BookSchemeRuntime.applyPending(selection: selection, in: &book)
        XCTAssertEqual(book.plan?.methodIDs, ["analytical"])
        XCTAssertNil(book.bookSchemes?.pending)
        XCTAssertEqual(book.bookSchemes?.history.count, 1)
        book.entities.append(KnowledgeEntity(id: "a", typeID: "matrix", name: "A"))
        let documents = try encode(book.documents)
        try BookSchemeRuntime.revertLatest(in: &book)
        XCTAssertEqual(book.plan?.methodIDs, original.plan?.methodIDs)
        XCTAssertTrue(book.types.contains { $0.id == "matrix" })
        XCTAssertEqual(book.entities.count, 1)
        XCTAssertEqual(try encode(book.documents), documents)
        XCTAssertTrue(book.views.contains { $0.rendererID == "book.scheme" })
        XCTAssertFalse(book.views.contains { $0.id == "matrix-cards" })
    }

    func testLaterConfigurationEditsBlockApplyAndUndoWithoutMutation() throws {
        let original = project()
        var preview = try BookSchemeRuntime.stageAIProposal(from: original, proposed: proposed(original))
        preview.views[0].title = "用户后来改的标题"
        let previewBefore = try encode(preview)
        XCTAssertThrowsError(try BookSchemeRuntime.applyPending(in: &preview))
        XCTAssertEqual(try encode(preview), previewBefore)
        var applied = try BookSchemeRuntime.stageAIProposal(from: original, proposed: proposed(original))
        try BookSchemeRuntime.applyPending(in: &applied)
        applied.plan?.rationale = "用户后来的计划调整"
        let before = try encode(applied)
        XCTAssertThrowsError(try BookSchemeRuntime.revertLatest(in: &applied))
        XCTAssertEqual(try encode(applied), before)
    }

    func testChangedSourceBlocksStaleProposalAndOCRClearsIt() throws {
        var original = project(); original.units[0].text = ""
        var book = try BookSchemeRuntime.stageAIProposal(from: original, proposed: proposed(original))
        var changed = book; changed.units[0].text = "新的原文"
        XCTAssertThrowsError(try BookSchemeRuntime.applyPending(in: &changed))
        let result = OCRPageResult(page: 1, markdown: "矩阵 A 的行数为 2。", issues: [], model: "fixture")
        book = try OCRIntegration.applying(result, to: book)
        XCTAssertNil(book.bookSchemes?.pending)
        XCTAssertNil(book.plan)
    }

    func testTemplatesRoundTripOnlyConfigurationAndRequireConfirmation() throws {
        var source = project()
        let template = try BookSchemeRuntime.saveTemplate(name: "教材", in: &source)
        let exported = try encode(template)
        XCTAssertFalse(String(data: exported, encoding: .utf8)!.contains("user-note"))
        let imported = try JSONDecoder().decode(BookSchemeTemplate.self, from: exported)
        var target = project(); target.id = "different-book"; target.views = []
        let before = try BookSchemeConfiguration(project: target).fingerprint()
        try BookSchemeRuntime.stageTemplate(imported, in: &target)
        XCTAssertEqual(try BookSchemeConfiguration(project: target).fingerprint(), before)
        try BookSchemeRuntime.applyPending(in: &target)
        XCTAssertEqual(target.views.map(\.id), ["notes"])
        XCTAssertEqual(target.documents.first?.id, "user-note")
        BookSchemeRuntime.removeTemplate(id: template.id, in: &source)
        XCTAssertTrue(source.bookSchemes?.templates.isEmpty == true)
    }

    func testPluginUpgradesVersionImmutableDefinitionsAndKeepOldReferences() throws {
        var book = project()
        func pack(_ version: Int) -> PluginManifest {
            let composition = CompositionDefinition(
                sources: [.init(id: "objects", collection: .objects, scope: .book, typeIDs: ["matrix-card"])],
                parts: [.init(id: "list", primitive: .objectList, sourceID: "objects")],
                layout: [.init(id: "root", kind: .part, partID: "list")], rootID: "root")
            return PluginManifest(id: "linear.pack", name: "线性代数", version: version, description: "示例声明",
                types: [EntityType(id: "matrix-card", name: "矩阵 v\(version)")],
                methods: [ReadingMethod(id: "matrix-method", name: "矩阵学习 v\(version)", goal: "检查矩阵", steps: ["核对数值 \(version)"])],
                views: [.init(id: "matrix-view", title: "矩阵 v\(version)", kind: .knowledge, typeIDs: ["matrix-card"],
                    rendererID: "reading.composition", composition: composition)])
        }
        try BookSchemeRuntime.stagePlugin(pack(1), in: &book)
        XCTAssertTrue(book.plugins.isEmpty)
        try BookSchemeRuntime.applyPending(in: &book)
        book.plan = ReadingPlan(methodIDs: ["matrix-method"], rationale: "用户选择", focus: [])
        book.entities = [KnowledgeEntity(id: "existing", typeID: "matrix-card", name: "旧矩阵")]
        try BookSchemeRuntime.stagePlugin(pack(2), in: &book)
        let proposal = try XCTUnwrap(book.bookSchemes?.pending)
        let changedID = try XCTUnwrap(proposal.proposed.plugins.first?.types.first?.id)
        XCTAssertNotEqual(changedID, "matrix-card")
        XCTAssertEqual(book.plugins.first?.version, 1)
        try BookSchemeRuntime.applyPending(in: &book)
        XCTAssertEqual(book.plugins.first?.version, 2)
        XCTAssertTrue(book.types.contains { $0.id == "matrix-card" && $0.name == "矩阵 v1" })
        XCTAssertEqual(book.entities.first?.typeID, "matrix-card")
        XCTAssertNotEqual(book.plan?.methodIDs.first, "matrix-method")
        let view = try XCTUnwrap(book.views.first { $0.id == "matrix-view" })
        XCTAssertEqual(view.typeIDs, [changedID])
        XCTAssertEqual(view.composition?.sources.first?.typeIDs, [changedID])
        try BookSchemeRuntime.stagePlugin(pack(3), in: &book)
        try BookSchemeRuntime.applyPending(in: &book)
        XCTAssertEqual(book.plugins.first?.version, 3)
        XCTAssertThrowsError(try BookSchemeRuntime.stagePlugin(pack(3), in: &book))
    }

    func testImportedTemplateKeepsPackDisabledWithoutChangingUnrelatedPack() throws {
        var source = project()
        let pack = PluginManifest(id: "optional.pack", name: "可选卡片", description: "模板声明",
                                  types: [EntityType(id: "optional-type", name: "可选类型")])
        try PluginEngine.install(pack, into: &source)
        try PluginEngine.setEnabled(false, pluginID: pack.id, in: &source)
        let template = try BookSchemeRuntime.saveTemplate(name: "保留停用状态", in: &source)
        let imported = try JSONDecoder().decode(BookSchemeTemplate.self, from: JSONEncoder().encode(template))
        var target = project()
        let local = PluginManifest(id: "local.pack", name: "本书声明", description: "不在模板内",
                                   types: [EntityType(id: "local-type", name: "本地类型")])
        try PluginEngine.install(local, into: &target)
        try PluginEngine.setEnabled(false, pluginID: local.id, in: &target)
        let documents = try encode(target.documents)
        try BookSchemeRuntime.stageTemplate(imported, in: &target)
        XCTAssertFalse(target.plugins.contains { $0.id == pack.id })
        try BookSchemeRuntime.applyPending(in: &target)
        XCTAssertEqual(Set(target.disabledPluginIDs), [pack.id, local.id])
        XCTAssertEqual(try encode(target.documents), documents)
    }

    func testDeselectingRequiredNewTypeFailsAtomically() throws {
        let original = project()
        var book = try BookSchemeRuntime.stageAIProposal(from: original, proposed: proposed(original))
        var selection = try XCTUnwrap(book.bookSchemes?.pending?.selection); selection.typeIDs.remove("matrix")
        let before = try encode(book)
        XCTAssertThrowsError(try BookSchemeRuntime.applyPending(selection: selection, in: &book))
        XCTAssertEqual(try encode(book), before)
    }

    func testUninstallOfDisplayPackLeavesUserWorkAndCanImportAgain() throws {
        var book = project()
        let original = book
        let view = ViewDefinition(id: "proof-view", title: "出处", kind: .cards)
        let pack = PluginManifest(id: "study-pack", name: "读法", description: "只有显示配置", views: [view])
        try BookSchemeRuntime.stagePlugin(pack, in: &book)
        try BookSchemeRuntime.applyPending(in: &book)
        try PluginEngine.setEnabled(false, pluginID: pack.id, in: &book)
        book.entities.append(.init(id: "new", typeID: "argument", name: "新分析", evidence: [.init(unitID: "p1", quote: "保持线性方程组的解集")]))
        let work = try encode(book.entities)
        try PluginEngine.uninstallDisplayPlugin(pack.id, in: &book)
        XCTAssertEqual(book.views, original.views)
        XCTAssertTrue(book.plugins.isEmpty)
        XCTAssertTrue(book.disabledPluginIDs.isEmpty)
        XCTAssertEqual(try encode(book.entities), work)
        XCTAssertEqual(try encode(book.documents), try encode(original.documents))
        XCTAssertEqual(book.units, original.units)
        XCTAssertEqual(book.plan?.methodIDs, original.plan?.methodIDs)
        try BookSchemeRuntime.stagePlugin(pack, in: &book)
        try BookSchemeRuntime.applyPending(in: &book)
        XCTAssertTrue(book.views.contains(view))
    }

    func testUninstallPreservesEditedAndSharedViewsAndUncommittedPreview() throws {
        var book = project()
        let edited = ViewDefinition(id: "editable", title: "待编辑", kind: .cards)
        let shared = ViewDefinition(id: "shared", title: "共用", kind: .cards)
        let pack = PluginManifest(id: "display-pack", name: "读法", description: "显示配置", views: [edited, shared])
        try PluginEngine.install(pack, into: &book)
        book.plugins.append(.init(id: "shared-pack", name: "另一读法", description: "模板沿用的视图", views: [shared]))
        let i = try XCTUnwrap(book.views.firstIndex(where: { $0.id == edited.id }))
        book.views[i].title = "我的标题"
        let next = PluginManifest(id: "later-pack", name: "待确认包", description: "待确认的类型", types: [.init(id: "next-type", name: "术语")])
        try BookSchemeRuntime.stagePlugin(next, in: &book)
        let preview = try encode(book)
        XCTAssertThrowsError(try PluginEngine.uninstallDisplayPlugin(pack.id, in: &book))
        XCTAssertEqual(try encode(book), preview)
        BookSchemeRuntime.discardPending(in: &book)
        try PluginEngine.uninstallDisplayPlugin(pack.id, in: &book)
        XCTAssertTrue(book.views.contains { $0.id == edited.id && $0.title == "我的标题" })
        XCTAssertTrue(book.views.contains(shared))
        XCTAssertEqual(book.plugins.map(\.id), ["shared-pack"])
    }

    private func workbenchExportFixture() throws -> (book: BookProject, view: ViewDefinition) {
        var book = project()
        book.types.append(.init(id: "original-local-type", name: "读法条目", fields: [.init(key: "focus", label: "关注点")]))
        let sources: [CompositionDataSource] = [
            .init(id: "original-table-source", collection: .objects, typeIDs: ["original-local-type"], selectionGroup: "original-group", filters: [
                .init(field: "kind", operation: .equals, value: "entity"), .init(field: "name", operation: .contains, value: "原书专用名")]),
            .init(id: "original-chosen-source", collection: .evidence, selectionGroup: "original-group", relation: .selected),
            .init(id: "original-events", collection: .events, selectionGroup: "original-group")]
        let parts: [CompositionPart] = [
            .init(id: "original-table", primitive: .table, sourceID: sources[0].id, title: "要点对照", selectionGroup: "original-group",
                  columns: [.init(field: "name"), .init(field: "properties.focus", title: "关注点")]),
            .init(id: "original-excerpt", primitive: .sourceExcerpt, sourceID: sources[1].id, title: "阅读依据", selectionGroup: "original-group"),
            .init(id: "original-axis", primitive: .timeline, sourceID: sources[2].id, title: "事件先后", selectionGroup: "original-group",
                  progressGroups: [.init(id: "original-phase", title: "原书事件阶段", eventIDs: ["origin-event"])])]
        let leaves = parts.map { CompositionLayoutNode(id: "frame-" + $0.id, kind: .part, partID: $0.id) }
        let definition = CompositionDefinition(sources: sources, parts: parts,
            layout: leaves + [.init(id: "original-root", kind: .column, children: leaves.map(\.id))], rootID: "original-root")
        var view = ViewDefinition(id: "original-board", title: "第一册专属标题", kind: .knowledge, rendererID: "reading.composition", scope: "book",
                                  configuration: ["label": "原书专用配置"], composition: definition)
        view.previousLayout = .init(rootID: "原书旧备份", layout: [], bindingsRevision: "original-history")
        book.views.append(view)
        return (book, view)
    }

    func testPortableWorkbenchRebindsFieldsAndSelectedEvidenceInTheReceivingBook() throws {
        let original = try workbenchExportFixture()
        let beforeExport = try encode(original.book)
        let draft = try WorkbenchPack.prepareExport(viewID: original.view.id, in: original.book)
        XCTAssertEqual(draft.components, ["要点对照", "阅读依据", "事件先后"])
        XCTAssertEqual(draft.localSettings, ["1 条原书筛选", "1 组已选事件"])
        let data = try draft.data(named: "条目阅读法")
        let exported = String(decoding: data, as: UTF8.self)
        for value in ["original-local-type", "original-table", "original-group", "original-root", "original-history", "origin-event",
                      "第一册专属标题", "原书专用名", "原书专用配置", "原书事件阶段", original.book.units[0].text, original.book.documents[0].title] {
            XCTAssertFalse(exported.contains(value), value)
        }
        XCTAssertEqual(try encode(original.book), beforeExport)
        let pack = try JSONDecoder().decode(PluginManifest.self, from: data)
        XCTAssertTrue(pack.isDisplayOnly)
        XCTAssertEqual(pack.workbenchTypes?.first?.fields, ["focus"])
        var other = BookProject(title: "第二册", originalName: "second.txt", sourceHash: "other", units: [
            .init(id: "other-page", order: 1, chapter: "开场", text: "观察井水涨落。")])
        other.types = [.init(id: "another-type", name: "读法条目", fields: [.init(key: "focus", label: "本书关注")])]
        let proof = Evidence(unitID: "other-page", quote: "井水涨落")
        other.entities = [.init(id: "other-record", typeID: "another-type", name: "井水", properties: ["focus": "涨落"], evidence: [proof])]
        other.documents = [.init(id: "known-note", title: "第二册笔记", evidence: [proof])]
        let initial = other
        try BookSchemeRuntime.stagePlugin(pack, in: &other)
        XCTAssertTrue(other.views.isEmpty && other.plugins.isEmpty)
        XCTAssertTrue(other.bookSchemes?.pending?.notes.contains(where: { $0.contains("读法条目 → 读法条目") }) == true)
        try BookSchemeRuntime.applyPending(in: &other)
        XCTAssertEqual(other.types, initial.types)
        let view = try XCTUnwrap(other.views.first)
        let definition = try XCTUnwrap(view.composition)
        XCTAssertEqual(definition.sources[0].typeIDs, ["another-type"])
        XCTAssertEqual(definition.sources[0].filters, [.init(field: "kind", operation: .equals, value: "entity")])
        XCTAssertEqual(definition.parts[0].columns, original.view.composition?.parts[0].columns)
        let picked = [definition.parts[0].selectionGroup: Set(["other-record"])]
        let projections = try CompositionRuntime.project(definition, in: other,
            context: .init(unitID: "other-page"), selections: picked)
        XCTAssertEqual(projections[definition.parts[0].sourceID]?.items.map(\.title), ["井水"])
        XCTAssertEqual(projections[definition.parts[1].sourceID]?.items.flatMap(\.evidence), [proof])
        XCTAssertThrowsError(try BookSchemeRuntime.stagePlugin(pack, in: &other))
        try BookSchemeRuntime.revertLatest(in: &other)
        XCTAssertTrue(other.views.isEmpty && other.plugins.isEmpty)
        XCTAssertEqual(other.entities, initial.entities)
        XCTAssertEqual(other.documents, initial.documents)
        XCTAssertEqual(other.units, initial.units)
    }

    func testPortableWorkbenchRequiresAnExplicitCompatibleChoiceForAmbiguousTypes() throws {
        let original = try workbenchExportFixture()
        let draft = try WorkbenchPack.prepareExport(viewID: original.view.id, in: original.book)
        let pack = try JSONDecoder().decode(PluginManifest.self, from: draft.data(named: "新读法"))
        let alias = try XCTUnwrap(pack.workbenchTypes?.first?.id)
        var book = project()
        book.types = [.init(id: "first", name: "读法条目", fields: [.init(key: "focus", label: "关注点")]),
                      .init(id: "second", name: "读法条目", fields: [.init(key: "focus", label: "关注点")]),
                      .init(id: "incompatible", name: "读法条目")]
        let binding = try XCTUnwrap(WorkbenchPack.bindings(for: pack, in: book).first)
        XCTAssertNil(binding.suggestedID)
        XCTAssertEqual(binding.compatible.map(\.id), ["first", "second"])
        let before = try encode(book)
        XCTAssertThrowsError(try BookSchemeRuntime.stagePlugin(pack, in: &book))
        XCTAssertThrowsError(try BookSchemeRuntime.stagePlugin(pack, in: &book, typeBindings: [alias: "incompatible"]))
        XCTAssertEqual(try encode(book), before)
        try BookSchemeRuntime.stagePlugin(pack, in: &book, typeBindings: [alias: "second"])
        try BookSchemeRuntime.applyPending(in: &book)
        XCTAssertEqual(book.views.last?.composition?.sources[0].typeIDs, ["second"])
        let installed = try XCTUnwrap(book.plugins.last)
        XCTAssertNil(installed.workbenchTypes)
        try PluginEngine.uninstallDisplayPlugin(installed.id, in: &book)
        XCTAssertEqual(book.views.map(\.id), ["notes"])
    }

    func testPluginUpgradePreservesLocalSharedAndRemovedViewsAcrossVersions() throws {
        var book = project()
        let edited = ViewDefinition(id: "editable", title: "默认标题", kind: .cards)
        let common = ViewDefinition(id: "common", title: "共用视图", kind: .cards)
        let removed = ViewDefinition(id: "removed", title: "不再用的视图", kind: .cards)
        let retired = ViewDefinition(id: "retired", title: "旧视图", kind: .cards)
        let standalone = ViewDefinition(id: "standalone", title: "另一个旧视图", kind: .cards)
        let untouched = ViewDefinition(id: "untouched", title: "原版视图", kind: .cards)
        let added = ViewDefinition(id: "added", title: "新版新增视图", kind: .cards)
        let first = PluginManifest(id: "display-pack", name: "读法", description: "显示配置", views: [edited, common, removed, retired, standalone, untouched])
        try PluginEngine.install(first, into: &book)
        book.plugins.append(.init(id: "sharing-pack", name: "共用读法", description: "共用视图", views: [common]))
        var localEdit = edited; localEdit.title = "读者标题"
        var localStandalone = standalone; localStandalone.title = "读者保留的旧视图"
        book.views = [book.views[0], localEdit, common, retired, localStandalone, untouched]
        var next = first; next.version = 2
        var upgradedCommon = common; upgradedCommon.title = "共用视图新版"
        var upgradedUntouched = untouched; upgradedUntouched.title = "新版视图"
        next.views = [localEdit, upgradedCommon, removed, upgradedUntouched, added]
        try BookSchemeRuntime.stagePlugin(next, in: &book)
        let pending = try XCTUnwrap(book.bookSchemes?.pending)
        XCTAssertTrue(pending.notes.contains { $0.contains("读者标题") && $0.contains("本书已修改") })
        XCTAssertTrue(pending.notes.contains { $0.contains("共用视图") && $0.contains("其他声明包") })
        XCTAssertTrue(pending.notes.contains { $0.contains("不再用的视图") && $0.contains("仍保持移除") })
        XCTAssertEqual(book.plugins.first?.version, 1)
        try BookSchemeRuntime.applyPending(in: &book)
        XCTAssertEqual(book.views.map(\.id), ["notes", "editable", "common", "standalone", "untouched", "added"])
        XCTAssertEqual(book.views.dropFirst().map { $0 }, [localEdit, common, localStandalone, upgradedUntouched, added])
        try PluginEngine.setEnabled(false, pluginID: first.id, in: &book)
        XCTAssertFalse(PluginEngine.disabledViewIDs(in: book).contains(common.id))
        try PluginEngine.setEnabled(false, pluginID: "sharing-pack", in: &book)
        XCTAssertTrue(PluginEngine.disabledViewIDs(in: book).contains(common.id))
        try PluginEngine.setEnabled(true, pluginID: first.id, in: &book)
        next.version = 3; next.views[0] = edited
        try BookSchemeRuntime.stagePlugin(next, in: &book)
        try BookSchemeRuntime.applyPending(in: &book)
        XCTAssertTrue(book.views.contains(localEdit))
        try PluginEngine.uninstallDisplayPlugin(first.id, in: &book)
        XCTAssertEqual(book.views.dropFirst().map { $0 }, [localEdit, common, localStandalone])
    }

    func testPluginUpgradeReportsConflictingIDAndRejectsStaleUserEdit() throws {
        var book = project()
        let view = ViewDefinition(id: "reading-list", title: "条目", kind: .cards)
        let first = PluginManifest(id: "display-pack", name: "读法", description: "显示配置", views: [view])
        try PluginEngine.install(first, into: &book)
        var next = first; next.version = 2
        next.views.append(.init(id: "notes", title: "新增组件", kind: .cards))
        let original = try encode(book)
        XCTAssertThrowsError(try BookSchemeRuntime.stagePlugin(next, in: &book)) { error in
            XCTAssertTrue(error.localizedDescription.contains("notes") && error.localizedDescription.contains("我的笔记"))
        }
        XCTAssertEqual(try encode(book), original)
        next.views.removeLast(); next.views[0].title = "新版条目"
        try BookSchemeRuntime.stagePlugin(next, in: &book)
        let index = try XCTUnwrap(book.views.firstIndex(where: { $0.id == view.id }))
        book.views[index].title = "预览之后的手改"
        let updated = try encode(book)
        XCTAssertThrowsError(try BookSchemeRuntime.applyPending(in: &book))
        XCTAssertEqual(try encode(book), updated)
        BookSchemeRuntime.discardPending(in: &book)
        try BookSchemeRuntime.stagePlugin(next, in: &book)
        try BookSchemeRuntime.applyPending(in: &book)
        XCTAssertEqual(book.views[index].title, "预览之后的手改")
    }

    func testAcceptedPlanKeepsAIExecutionOrder() throws {
        let original = project()
        var next = proposed(original); next.plan?.methodIDs = ["textbook", "analytical", "active-retelling"]
        var book = try BookSchemeRuntime.stageAIProposal(from: original, proposed: next)
        try BookSchemeRuntime.applyPending(in: &book)
        XCTAssertEqual(book.plan?.methodIDs, ["textbook", "analytical", "active-retelling"])
    }

    func testPendingSchemeBlocksModelCallsBeforeBudgetIsConsumed() async throws {
        let original = project()
        let book = try BookSchemeRuntime.stageAIProposal(from: original, proposed: proposed(original))
        let reader = AIReader()
        do { _ = try await reader.readNext(project: book, settings: ProviderSettings(), apiKey: ""); XCTFail("待确认方案不能开始精读") } catch {}
        do { _ = try await reader.plan(project: book, settings: ProviderSettings(), apiKey: ""); XCTFail("待确认方案不能再次预读") } catch {}
        let used = await reader.requestCount
        XCTAssertEqual(used, 0)
    }
}
