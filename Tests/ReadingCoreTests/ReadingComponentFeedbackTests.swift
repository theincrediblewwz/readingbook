import Foundation
import XCTest
@testable import ReadingCore

final class ReadingComponentFeedbackTests: XCTestCase {
    private func definition() -> CompositionDefinition {
        .init(sources: [.init(id: "events", collection: .events, scope: .book), .init(id: "people", collection: .objects, scope: .book)],
              parts: [.init(id: "map", primitive: .map, sourceID: "events"), .init(id: "time", primitive: .timeline, sourceID: "events"),
                      .init(id: "people", primitive: .objectList, sourceID: "people")],
              layout: [.init(id: "root", kind: .overlay, children: ["map-frame", "time-frame", "people-frame"]),
                       .init(id: "map-frame", kind: .part, partID: "map"),
                       .init(id: "time-frame", kind: .part, partID: "time", dock: .bottomCenter, preferredHeight: 170),
                       .init(id: "people-frame", kind: .part, partID: "people", dock: .topLeading)], rootID: "root")
    }
    private func raw<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    private func local() throws -> [String: Any] {
        ["viewID": "workbench", "layoutRevision": String(repeating: "a", count: 64), "layout": try raw(definition().layout),
         "rootID": "root", "confirmationOnly": false, "markerAssets": ["map": ["驻营": "camp"]]]
    }
    private func issues(_ args: [String: Any]) throws -> [[String: Any]] {
        do { _ = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: args)); XCTFail("must identify the rejected field"); return [] }
        catch let error as ReadingToolArgumentError { return error.issues }
    }

    func testRepeatedSavedIDDoesNotBecomeASecondRendererTarget() throws {
        var fields: [String: Any] = ["viewID": "my-board", "componentID": "my-board",
            "layoutRevision": String(repeating: "a", count: 64),
            "compositionEdits": ["partEdits": [["partID": "table", "title": "对照"]]]]
        try XCTAssertEqual(ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: fields)).viewID, "my-board")
        try XCTAssertNil(ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: fields)).componentID)
        fields["componentID"] = "another-board"
        XCTAssertTrue(try issues(fields).contains { $0["path"] as? String == "/componentID" })
        fields["componentID"] = "my-board"
        fields["layoutRevision"] = "stale"
        XCTAssertTrue(try issues(fields).contains { $0["path"] as? String == "/layoutRevision" })
    }

    func testPreparedDefinitionPrefillsSharedTableColumnsAndNeverHidesANewerRevision() throws {
        XCTAssertTrue(ReadingWorkspaceQuestion.requestsLayoutChange("请在现有的「比较笔记」工作台就地加一张对照表。"))
        XCTAssertFalse(ReadingWorkspaceQuestion.requestsLayoutChange("先核对「比较笔记」里这句话，然后查看现有布局。"))
        XCTAssertFalse(ReadingWorkspaceQuestion.requestsLayoutChange("不要在「比较笔记」里加一张新表。"))
        let unit = SourceUnit(id: "u", order: 0, chapter: "一", text: "观测记录与文献比较。")
        var book = BookProject(title: "阅读材料", originalName: "source.txt", sourceHash: "hash", units: [unit])
        book.types = [.init(id: "observation", name: "观察", fields: [.init(key: "method", label: "方法"), .init(key: "claim", label: "判断")]),
                      .init(id: "reference", name: "转引", fields: [.init(key: "method", label: "方法")])]
        let evidence = [Evidence(unitID: unit.id, quote: unit.text)]
        book.entities = [.init(id: "observed", typeID: "observation", name: "观察到", evidence: evidence),
                         .init(id: "quoted", typeID: "reference", name: "转述", evidence: evidence)]
        let definition = CompositionDefinition(sources: [.init(id: "mixed", collection: .objects)],
            parts: [.init(id: "list", primitive: .objectList, sourceID: "mixed")],
            layout: [.init(id: "root", kind: .part, partID: "list")], rootID: "root")
        let view = ViewDefinition(id: "reading-notes", title: "比较笔记", kind: .knowledge, rendererID: "reading.composition", scope: "current", composition: definition)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let prefill = try XCTUnwrap(ReadingComponentDeclaration.prefilledDefinition(view, project: book, snapshot: snapshot))
        let page = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(prefill.dropFirst(ReadingComponentDeclaration.prefilledPrefix.count).utf8)) as? [String: Any])
        let options = try XCTUnwrap((page["tableSourceOptions"] as? [[String: Any]])?.first)
        let shared = try XCTUnwrap(options["sharedColumnsCandidate"] as? [String: Any])
        XCTAssertEqual(Set(shared["typeIDs"] as? [String] ?? []), ["observation", "reference"])
        XCTAssertTrue((shared["fieldKeys"] as? [String])?.contains("properties.method") == true)
        XCTAssertFalse((shared["fieldKeys"] as? [String])?.contains("properties.claim") == true)
        XCTAssertFalse(prefill.contains(unit.text))
        let response = String(decoding: try JSONSerialization.data(withJSONObject: page), as: UTF8.self)
        let previous = [["role": "user", "content": prefill] as [String: Any]]
        XCTAssertEqual(try ReadingComponentDeclaration.reuseSuppliedDefinition(response, in: previous), response)
        XCTAssertEqual(try ReadingComponentDeclaration.reuseSuppliedDefinition(response, in: [], prefilled: prefill), response)
        XCTAssertTrue(try ReadingComponentDeclaration.reuseSuppliedDefinition(response, in: previous, prefilled: prefill).contains("definitionAlreadySupplied"))
        var newer = page; newer["layoutRevision"] = String(repeating: "f", count: 64)
        let changed = String(decoding: try JSONSerialization.data(withJSONObject: newer), as: UTF8.self)
        XCTAssertEqual(try ReadingComponentDeclaration.reuseSuppliedDefinition(changed, in: previous, prefilled: prefill), changed)
    }

    func testFirstCompositionInfersItsRendererAndQualifiesExactDeclaredColumns() throws {
        var book = BookProject(title: "资料集", originalName: "source.txt", sourceHash: "hash", units: [])
        book.types = [
            .init(id: "observation", name: "观察", fields: [.init(key: "claim", label: "归纳"), .init(key: "name", label: "别名")]),
            .init(id: "reference", name: "出处", fields: [.init(key: "report", label: "转述")])
        ]
        let source = CompositionDataSource(id: "cases", collection: .objects, typeIDs: ["observation"])
        var definition = CompositionDefinition(sources: [source],
            parts: [.init(id: "compare", primitive: .table, sourceID: "cases",
                          columns: [.init(field: "name"), .init(field: "claim", title: "作者归纳"), .init(field: "properties.name")])],
            layout: [.init(id: "root", kind: .part, partID: "compare")], rootID: "root")
        func rawRequest(_ composition: CompositionDefinition, extra: [String: Any] = [:]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["title": "对照", "composition": raw(composition)].merging(extra) { _, value in value })
        }
        let initial = try ReadingComponentRequest.decode(rawRequest(definition), types: book.types)
        XCTAssertEqual(initial.componentID, "reading.composition")
        let normalized = try XCTUnwrap(initial.composition)
        XCTAssertEqual(normalized.parts[0].columns?.map(\.field), ["name", "properties.claim", "properties.name"])
        XCTAssertEqual(normalized.parts[0].columns?[1].title, "作者归纳")
        try CompositionRuntime.validate(normalized, in: book)
        XCTAssertThrowsError(try ReadingComponentRequest.decode(rawRequest(definition, extra: ["componentID": "time.map"]), types: book.types))
        XCTAssertThrowsError(try ReadingComponentRequest.decode(rawRequest(definition, extra: ["viewID": "old"]), types: book.types))
        let update = try ReadingComponentRequest.decode(rawRequest(definition, extra: ["viewID": "old", "layoutRevision": String(repeating: "f", count: 64)]), types: book.types)
        XCTAssertEqual(update.composition, definition)
        for invalid in ["report", "properties.claim"] {
            definition.parts[0].columns?.append(.init(field: invalid))
            let unvalidated = try XCTUnwrap(ReadingComponentRequest.decode(rawRequest(definition), types: book.types).composition)
            XCTAssertThrowsError(try CompositionRuntime.validate(unvalidated, in: book))
            definition.parts[0].columns?.removeLast()
        }
    }

    func testStructuralEditsMountEvidenceAndGraphWithoutReplacingTheWorkbench() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CompositionChange-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = "两人商量如何渡河。"
        let file = folder.appendingPathComponent("book.txt")
        try Data(text.utf8).write(to: file)
        var book = BookProject(title: "读书笔记", originalName: "book.txt", sourceHash: try BookImporter.sha256(Data(text.utf8)),
                               units: [.init(id: "p", order: 0, chapter: "第一节", text: text)])
        PluginEngine.seed(&book)
        var base = definition()
        base.sources[0].selectionGroup = "scene"
        base.sources[0].timeGroup = "as-read"
        for index in [0, 1] {
            base.parts[index].selectionGroup = "scene"
            base.parts[index].timeGroup = "as-read"
        }
        let view = ViewDefinition(id: "workbench", title: "读书工作台", kind: .cards, rendererID: "reading.composition", composition: base)
        book.views = [view]
        let repo = LibraryRepository(rootURL: folder.appendingPathComponent("library"))
        let original = try await repo.create(book, sourceURL: file)
        let revision = try ReadingComponentLayout.revision(view)
        let changes: [String: Any] = [
            "sources": [
                ["id": "selected-proof", "collection": "evidence", "relation": "selected", "selectionGroup": "scene", "timeGroup": "as-read"],
                ["id": "links", "collection": "relations", "selectionGroup": "scene", "timeGroup": "as-read"]
            ],
            "parts": [
                ["id": "quote-panel", "primitive": "source.excerpt", "sourceID": "selected-proof", "title": "原句"],
                ["id": "relation-panel", "primitive": "relation.graph", "sourceID": "links", "title": "关系"]
            ],
            "layout": [["id": "quote-card", "kind": "part", "partID": "quote-panel", "presentation": "contextual"]],
            "placements": [
                ["partID": "quote-panel", "parentID": "root", "nodeID": "quote-card", "afterNodeID": "time-frame"],
                ["partID": "relation-panel", "parentID": "root"]
            ]
        ]
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: changes), as: UTF8.self)
        let payload = try JSONSerialization.data(withJSONObject: ["viewID": view.id, "layoutRevision": revision, "compositionEdits": encoded])
        let request = try ReadingComponentRequest.decode(payload)
        let written = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash,
            viewID: view.id, expectedRevision: revision, layout: nil, editProtection: .init(view), compositionEdits: request.compositionEdits)
        let composition = try XCTUnwrap(written.view.composition)
        XCTAssertEqual(written.project.views.map(\.id), [view.id])
        XCTAssertEqual(written.project.units, original.units)
        XCTAssertEqual(written.project.documents, original.documents)
        XCTAssertEqual(Array(composition.parts.prefix(base.parts.count)), base.parts)
        XCTAssertEqual(composition.layout.first?.children, ["map-frame", "time-frame", "quote-card", "people-frame", "relation-panel"])
        XCTAssertEqual(composition.parts.last?.selectionGroup, "scene")
        XCTAssertEqual(composition.parts.last?.timeGroup, "as-read")
        XCTAssertEqual(composition.layout.first { $0.id == "quote-card" }?.presentation, .contextual)

        var invalid = changes
        invalid["parts"] = [["id": "quote-panel", "primitive": "source.excerpt", "sourceID": "absent"]]
        let bad = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: [
            "viewID": view.id, "layoutRevision": try ReadingComponentLayout.revision(written.view), "compositionEdits": invalid]))
        do {
            _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                expectedRevision: try ReadingComponentLayout.revision(written.view), layout: nil, compositionEdits: bad.compositionEdits)
            XCTFail("The bundle with a bad binding must not be applied.")
        } catch let failure as ReadingToolArgumentError {
            XCTAssertTrue(failure.issues.contains { $0["path"] as? String == "/compositionEdits/parts/0/sourceID" })
        }
        let same = try await repo.readReadingComponentView(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id)
        XCTAssertEqual(same, written.view)
        let removal = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: [
            "viewID": view.id, "layoutRevision": try ReadingComponentLayout.revision(written.view),
            "compositionEdits": ["removePartIDs": ["relation-panel"], "removeSourceIDs": ["links"]]
        ]))
        let removed = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash,
            viewID: view.id, expectedRevision: try ReadingComponentLayout.revision(written.view), layout: nil, compositionEdits: removal.compositionEdits)
        XCTAssertEqual(removed.view.composition?.parts.map(\.id), base.parts.map(\.id) + ["quote-panel"])
        XCTAssertEqual(removed.view.composition?.layout.first?.children, ["map-frame", "time-frame", "quote-card", "people-frame"])
        let restored = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: try ReadingComponentLayout.revision(removed.view), layout: nil, restore: true)
        XCTAssertEqual(restored.view.composition, composition)
    }
    func testFieldEditsKeepOmittedValuesAndResetOnlyExplicitNull() throws {
        let original = definition()
        let view = ViewDefinition(id: "workbench", title: "研读", kind: .cards, rendererID: "reading.composition", composition: original)
        let fields: [String: Any] = ["viewID": view.id, "layoutRevision": try ReadingComponentLayout.revision(view),
            "layoutEdits": [["nodeID": "time-frame", "fraction": 0.65, "preferredHeight": NSNull()],
                            ["nodeID": "people-frame", "dock": "topTrailing"]]]
        let request = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: fields))
        let encoded = try XCTUnwrap(try raw(request) as? [String: Any])
        let wire = try XCTUnwrap(encoded["layoutEdits"] as? [[String: Any]])
        XCTAssertTrue(wire[0]["preferredHeight"] is NSNull)
        XCTAssertNil(wire[0]["dock"])
        let book = BookProject(title: "游记", originalName: "book.txt", sourceHash: "a", units: [])
        let updated = try ReadingComponentLayout.changed(view, expectedRevision: request.layoutRevision!, layout: nil,
            rootID: nil, restore: false, patch: request.patch, in: book)
        var expected = original
        expected.layout[2].fraction = 0.65; expected.layout[2].preferredHeight = nil
        expected.layout[3].dock = .topTrailing
        XCTAssertEqual(updated.composition, expected)
        XCTAssertEqual(updated.previousLayout?.layout, original.layout)
        let receipt = try XCTUnwrap(try request.patch?.savedFields(in: expected)["layout"] as? [[String: Any]])
        XCTAssertEqual(receipt[0]["dock"] as? String, "bottomCenter")
        XCTAssertTrue(receipt[0]["preferredHeight"] is NSNull)
        XCTAssertEqual(receipt[1]["dock"] as? String, "topTrailing")
    }

    func testIndependentPatchProblemsPointIntoTheRepairablePayload() throws {
        let fields: [String: Any] = ["viewID": "workbench", "layoutRevision": String(repeating: "a", count: 64),
            "layoutEdits": [["nodeID": "time-frame", "fraction": 65, "preferredHeight": 210, "width": 200],
                            ["nodeID": "time-frame", "dock": "north"]],
            "bindingEdits": [["partID": "people", "sourceID": ""]]]
        let paths = try issues(fields).compactMap { $0["path"] as? String }
        XCTAssertEqual(Set(paths), ["/layoutEdits/0/width", "/layoutEdits/0/fraction", "/layoutEdits/1/nodeID",
                                    "/layoutEdits/1/dock", "/bindingEdits/0/sourceID"])
        let draft = ReadingToolDraft(tool: "component_show", arguments: try JSONSerialization.data(withJSONObject: fields))
        let corrected = try draft.applying(["draftID": draft.id, "edits": [
            ["operation": "remove", "path": "/layoutEdits/0/width"], ["operation": "set", "path": "/layoutEdits/0/fraction", "value": 0.65],
            ["operation": "remove", "path": "/layoutEdits/1"], ["operation": "set", "path": "/bindingEdits/0/sourceID", "value": "events"]]])
        let request = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: corrected))
        XCTAssertEqual(request.layoutEdits?.first?.preferredHeight?.value, 210)
        XCTAssertEqual(request.bindingEdits?.first?.sourceID, "events")
        var mixed = corrected; mixed["layout"] = try raw(definition().layout)
        XCTAssertEqual(try issues(mixed).compactMap { $0["path"] as? String }, ["/layout"])
    }

    func testCanonicalLocalRebindingAndGeometryAreAtomicAndUseLatestViewRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LayoutFields-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = Data("两地之间。".utf8), file = root.appendingPathComponent("book.txt")
        try text.write(to: file)
        var book = BookProject(title: "游记", originalName: "book.txt", sourceHash: try BookImporter.sha256(text),
                               units: [.init(id: "u", order: 0, chapter: "渡河", page: 1, text: "两地之间。")])
        PluginEngine.seed(&book)
        var composition = definition()
        composition.sources[1].selectionGroup = "people-link"; composition.sources[1].timeGroup = "people-time"
        composition.parts[2].selectionGroup = "people-link"; composition.parts[2].timeGroup = "people-time"
        composition.parts.append(.init(id: "people-copy", primitive: .objectList, sourceID: "people", selectionGroup: "people-link", timeGroup: "people-time"))
        composition.layout[0].children.append("second-list")
        composition.layout.append(.init(id: "second-list", kind: .part, partID: "people-copy"))
        let view = ViewDefinition(id: "workbench", title: "研读", kind: .cards, rendererID: "reading.composition", composition: composition)
        book.views = [view]
        let repo = LibraryRepository(rootURL: root.appendingPathComponent("library"))
        book = try await repo.create(book, sourceURL: file)
        let first = try ReadingComponentLayout.revision(view)
        var manual = composition.layout; manual[3].dock = .topTrailing
        let other = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: first, layout: manual)
        var payload: [String: Any] = ["viewID": view.id, "layoutRevision": first,
            "layoutEdits": [["nodeID": "time-frame", "fraction": 0.62]],
            "bindingEdits": [["partID": "people-copy", "sourceID": "events"]]]
        var request = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: payload))
        do {
            _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                expectedRevision: first, layout: nil, patch: request.patch)
            XCTFail("A stale field edit should never override the current workbench")
        } catch let error as ReadingToolArgumentError {
            XCTAssertEqual(error.issues.first?["path"] as? String, "/layoutRevision")
            let reads = try XCTUnwrap(error.issues.first?["refreshReads"] as? [[String: Any]])
            XCTAssertEqual(reads.compactMap { $0["section"] as? String }, ["layout", "parts", "sources"])
            XCTAssertEqual(reads[0]["ids"] as? [String], ["time-frame"])
        }
        let current = try await repo.readReadingComponentView(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id)
        XCTAssertEqual(current, other.view)

        let latest = try ReadingComponentLayout.revision(other.view)
        payload["layoutRevision"] = latest
        payload["bindingEdits"] = [["partID": "people-copy", "sourceID": "absent"]]
        request = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: payload))
        do {
            _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                expectedRevision: latest, layout: nil, patch: request.patch)
            XCTFail("An invalid binding must not save the other edits")
        } catch let error as ReadingToolArgumentError {
            XCTAssertEqual(error.issues.first?["path"] as? String, "/bindingEdits/0/sourceID")
        }
        let afterFailure = try await repo.readReadingComponentView(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id)
        XCTAssertEqual(afterFailure, other.view)
        payload["layoutRevision"] = first
        payload["bindingEdits"] = [["partID": "people-copy", "sourceID": "events"]]
        request = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: payload))
        var updatedSources = try XCTUnwrap(other.view.composition)
        updatedSources.sources[0].filters = [.init(field: "name", operation: .contains, value: "渡河")]
        let sourceChange = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: latest, layout: nil, composition: updatedSources)
        do {
            _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                expectedRevision: first, layout: nil, patch: request.patch, editProtection: .init(view))
            XCTFail("A changed destination source must be reread before rebinding")
        } catch let failure as ReadingToolArgumentError {
            let reads = try XCTUnwrap(failure.issues.first?["refreshReads"] as? [[String: Any]])
            XCTAssertEqual(reads.compactMap { $0["section"] as? String }, ["sources"])
            XCTAssertEqual(reads.first?["ids"] as? [String], ["events"])
        }
        let afterSourceFailure = try await repo.readReadingComponentView(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id)
        XCTAssertEqual(afterSourceFailure, sourceChange.view)
        _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: ReadingComponentLayout.revision(sourceChange.view), layout: nil, restore: true)
        let saved = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: first, layout: nil, patch: request.patch, editProtection: .init(view))
        XCTAssertTrue(saved.patchRebased)
        var expected = composition; expected.layout = manual; expected.layout[2].fraction = 0.62
        expected.parts[3].sourceID = "events"; expected.parts[3].selectionGroup = "main"; expected.parts[3].timeGroup = "main"
        XCTAssertEqual(saved.project.views.map(\.id), [view.id])
        XCTAssertEqual(saved.view.composition, expected)
        XCTAssertEqual(saved.project.units, book.units)
        XCTAssertEqual(saved.view.previousLayout?.composition, other.view.composition)
        XCTAssertEqual(saved.priorComposition, other.view.composition)
        let summary = try XCTUnwrap(try request.patch?.savedFields(in: expected, previous: saved.priorComposition))
        let settings = try XCTUnwrap((summary["layout"] as? [[String: Any]])?.first)
        XCTAssertEqual((settings["before"] as? [String: Any])?["dock"] as? String, "bottomCenter")
        let binding = try XCTUnwrap((summary["bindings"] as? [[String: Any]])?.first)
        XCTAssertEqual(binding["previousSourceID"] as? String, "people")
        XCTAssertEqual(binding["sourceID"] as? String, "events")
        XCTAssertEqual((binding["sameSourcePanels"] as? [String])?.count, 2)
        let restored = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: ReadingComponentLayout.revision(saved.view), layout: nil, restore: true)
        XCTAssertEqual(restored.view.composition, other.view.composition)
    }

    func testReaderWidthSurvivesFreshRevisionDraftRepairAndFullReplacement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReaderFieldConflict-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let originalText = Data("两地之间。".utf8), file = root.appendingPathComponent("book.txt")
        try originalText.write(to: file)
        var book = BookProject(title: "游记", originalName: "book.txt", sourceHash: try BookImporter.sha256(originalText),
            units: [.init(id: "u", order: 0, chapter: "渡河", page: 1, text: "两地之间。")])
        PluginEngine.seed(&book)
        let def = definition()
        let view = ViewDefinition(id: "workbench", title: "研读", kind: .cards, rendererID: "reading.composition", composition: def)
        book.views = [view]
        let repo = LibraryRepository(rootURL: root.appendingPathComponent("library"))
        book = try await repo.create(book, sourceURL: file)
        let start = try ReadingComponentLayout.revision(view)
        let protect = ReadingComponentEditProtection(view)
        var user = def.layout; user[2].fraction = 0.47
        let edited = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: start, layout: user)
        let latest = try ReadingComponentLayout.revision(edited.view)
        var arguments: [String: Any] = ["viewID": view.id, "layoutRevision": start,
                "layoutEdits": [["nodeID": "time-frame", "fraction": 0.65, "preferredHeight": 250]]]
        let originalDraft = ReadingToolDraft(tool: "component_show", arguments: try JSONSerialization.data(withJSONObject: arguments))
        var suggestedEdits: [[String: String]] = []
        for revision in [start, latest] {
            arguments["layoutRevision"] = revision
            let request = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: arguments))
            do {
                _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                    expectedRevision: revision, layout: nil, patch: request.patch, editProtection: protect)
                XCTFail("A reader width cannot be overwritten by a stale edit or by merely refreshing the revision")
            } catch let failure as ReadingToolArgumentError {
                let conflict = try XCTUnwrap(failure.issues.first { $0["kind"] as? String == "component_reader_conflict" })
                XCTAssertEqual(conflict["path"] as? String, "/layoutEdits/0/fraction")
                XCTAssertEqual(conflict["currentValue"] as? Double, 0.47)
                XCTAssertEqual(conflict["requestedValue"] as? Double, 0.65)
                let repair = try XCTUnwrap(conflict["patchRepair"] as? [String: Any])
                XCTAssertEqual(repair["reuseDraftRevision"] as? Bool, true)
                XCTAssertEqual(repair["remainingFieldCount"] as? Int, 1)
                suggestedEdits = try XCTUnwrap(repair["suggestedEdits"] as? [[String: String]])
                XCTAssertEqual(suggestedEdits, [["operation": "remove", "path": "/layoutEdits/0/fraction"]])
            }
        }
        let unsaved = try await repo.readReadingComponentView(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id)
        XCTAssertEqual(unsaved, edited.view)
        let corrected = try originalDraft.applying(["draftID": originalDraft.id, "edits": suggestedEdits])
        let valid = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: corrected))
        XCTAssertEqual(valid.layoutRevision, start)
        let saved = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: start, layout: nil, patch: valid.patch, editProtection: protect)
        XCTAssertTrue(saved.patchRebased)
        let savedDefinition = try XCTUnwrap(saved.view.composition)
        XCTAssertEqual(savedDefinition.layout[2].fraction, 0.47)
        XCTAssertEqual(savedDefinition.layout[2].preferredHeight, 250)
        var full = savedDefinition; full.layout[2].fraction = 0.65
        do {
            _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                expectedRevision: ReadingComponentLayout.revision(saved.view), layout: nil, composition: full,
                editProtection: try XCTUnwrap(saved.editProtection))
            XCTFail("A full replacement cannot bypass a reader field retained earlier in the task")
        } catch let failure as ReadingToolArgumentError {
            XCTAssertEqual(failure.issues.first?["path"] as? String, "/composition/layout/2/fraction")
        }
        let explicitlyRequested = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: ReadingComponentLayout.revision(saved.view), layout: nil, composition: full,
            editProtection: .init(saved.view))
        XCTAssertEqual(explicitlyRequested.view.composition?.layout[2].fraction, 0.65)
    }

    func testMovedOrRemovedPatchTargetReportsTheRowWithoutTouchingOtherEdits() throws {
        let original = ViewDefinition(id: "workbench", title: "研读", kind: .cards, rendererID: "reading.composition", composition: definition())
        let guardState = ReadingComponentEditProtection(original)
        let fields: [String: Any] = ["viewID": original.id, "layoutRevision": try ReadingComponentLayout.revision(original),
            "layoutEdits": [["nodeID": "time-frame", "fraction": 0.63], ["nodeID": "people-frame", "preferredHeight": 230]]]
        let patch = try XCTUnwrap(ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: fields)).patch)
        var moved = original
        moved.composition?.layout[0].children = ["map-frame", "group", "people-frame"]
        moved.composition?.layout.append(.init(id: "group", kind: .column, children: ["time-frame"]))
        let move = guardState.issues(for: patch, current: moved, types: [])
        XCTAssertEqual(move.compactMap { $0["status"] as? String }, ["target_moved"])
        XCTAssertEqual(move.first?["path"] as? String, "/layoutEdits/0/nodeID")
        var removed = original
        removed.composition?.layout[0].children.removeAll { $0 == "time-frame" }
        removed.composition?.layout.removeAll { $0.id == "time-frame" }
        removed.composition?.parts.removeAll { $0.id == "time" }
        let missing = guardState.issues(for: patch, current: removed, types: [])
        XCTAssertEqual(missing.first?["status"] as? String, "target_missing")
        XCTAssertEqual(missing.first?["path"] as? String, "/layoutEdits/0/nodeID")
        XCTAssertEqual(missing.count, 1)
        let repair = patch.removingConflicts(missing)
        XCTAssertEqual(repair.edits, [["operation": "remove", "path": "/layoutEdits/0"]])
        XCTAssertEqual(repair.fieldCount, 1)
        XCTAssertEqual(repair.patch?.layout?.map(\.nodeID), ["people-frame"])
    }

    func testLocalTitlePointsOnlyToTitleAndKeepsLegalRootAndMaterials() throws {
        var args = try local(); args["title"] = "本来只想调整位置"
        let rows = try issues(args)
        XCTAssertEqual(rows.compactMap { $0["path"] as? String }, ["/title"])
        XCTAssertEqual(rows.first?["mode"] as? String, "layout")
        XCTAssertTrue((rows.first?["reason"] as? String)?.contains("移除/title") == true)
        args["title"] = nil
        let value = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: args))
        XCTAssertEqual(value.rootID, "root"); XCTAssertEqual(value.markerAssets?["map"], ["驻营": "camp"])
        XCTAssertEqual(value.layout, definition().layout)
    }
    func testAllIndependentLocalProblemsHaveEditablePaths() throws {
        var args = try local(); args["viewID"] = ""; args["layoutRevision"] = "short"; args["title"] = "不能静默丢掉"
        args["layout"] = []; args["rootID"] = ""; args["createNew"] = true
        args["markerAssets"] = ["map": ["驻营": "unknown-asset"]]
        let rows = try issues(args), paths = rows.compactMap { $0["path"] as? String }
        XCTAssertEqual(Set(paths), ["/viewID", "/layoutRevision", "/title", "/layout", "/rootID", "/createNew", "/markerAssets/map"])
        XCTAssertEqual(paths.count, Set(paths).count)
        XCTAssertTrue(rows.allSatisfy { $0["pathBase"] as? String == "tool_arguments" })
    }
    func testFullCompositionAndRestoreIdentifyTheirOwnConflicts() throws {
        var args = try local(); args["composition"] = try raw(definition()); args["title"] = "合法的结构改名"
        XCTAssertEqual(Set(try issues(args).compactMap { $0["path"] as? String }), ["/layout", "/rootID", "/markerAssets"])
        args = try local(); args["restoreLayout"] = true; args["title"] = "待选择的改名"
        let rows = try issues(args)
        XCTAssertEqual(Set(rows.compactMap { $0["path"] as? String }), ["/layout", "/rootID", "/markerAssets", "/title"])
        XCTAssertTrue(rows.allSatisfy { $0["mode"] as? String == "restore" })
        args["restoreLayout"] = nil; args["title"] = nil
        XCTAssertNoThrow(try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: args)))
    }
    func testNestedDecodeErrorsUseTheActualRepairPath() throws {
        var args = try local(), layout = args["layout"] as! [[String: Any]]
        layout[0]["kind"] = "unregistered-kind"; args["layout"] = layout
        let rows = try issues(args)
        XCTAssertEqual(rows.compactMap { $0["path"] as? String }, ["/layout/0/kind"])
        XCTAssertEqual(rows.first?["kind"] as? String, "field_decode")
        XCTAssertEqual(rows.first?["pathBase"] as? String, "tool_arguments")
    }
    func testStructuralAndLayoutIssuesCanBeFixedOnTheOriginalDraftTogether() throws {
        var wire = try raw(definition()) as! [String: Any]
        var parts = wire["parts"] as! [[String: Any]], layout = wire["layout"] as! [[String: Any]]
        parts[2]["filters"] = [] as [String]; parts[2]["columns"] = [["field": "name"]]
        layout[3]["fraction"] = 1.3
        wire["parts"] = parts; wire["layout"] = layout
        let arguments: [String: Any] = ["viewID": "workbench", "layoutRevision": String(repeating: "a", count: 64), "composition": wire]
        let originals = try JSONSerialization.data(withJSONObject: arguments)
        let rows = try issues(arguments)
        XCTAssertEqual(Set(rows.compactMap { $0["path"] as? String }), ["/composition/parts/2/filters", "/composition/parts/2/columns", "/composition/layout/3/fraction"])
        XCTAssertTrue(rows.allSatisfy { $0["pathBase"] as? String == "tool_arguments" })
        let draft = ReadingToolDraft(tool: "component_show", arguments: originals)
        let repaired = try draft.applying(["draftID": draft.id, "edits": [
            ["operation": "remove", "path": "/composition/parts/2/filters"],
            ["operation": "set", "path": "/composition/parts/2/primitive", "value": "object.table"],
            ["operation": "set", "path": "/composition/layout/3/fraction", "value": 0.3]]])
        let value = try XCTUnwrap(ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: repaired)).composition)
        XCTAssertEqual(value.parts[2].primitive, .table); XCTAssertEqual(value.parts[2].columns?.map(\.field), ["name"])
        XCTAssertEqual(value.parts[0...1], definition().parts[0...1]); XCTAssertEqual(value.sources, definition().sources)
        XCTAssertEqual(value.layout[3].fraction, 0.3)
    }

    func testLayoutWeightOneMatchesDefaultAndFloatingWidthStillHasASpecificRepairPath() throws {
        let book = BookProject(title: "观察札记", originalName: "source.txt", sourceHash: "hash", units: [])
        var composition = definition()
        composition.layout[1].fraction = 1
        XCTAssertNoThrow(try CompositionRuntime.validate(composition, in: book))
        composition.layout[2].fraction = 1
        do { try CompositionRuntime.validate(composition, in: book); XCTFail("100%浮卡宽度应返回原字段") }
        catch let error as ReadingCompositionError { XCTAssertEqual(error.issues.map(\.path), ["layout[2].fraction"]) }
        let request = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject:
            ["viewID": "workbench", "layoutRevision": String(repeating: "a", count: 64),
             "layoutEdits": [["nodeID": "time-frame", "fraction": 1]]]))
        let patch = try XCTUnwrap(request.patch)
        do { _ = try patch.applying(to: composition); XCTFail("局部修改也返回可修的输入路径") }
        catch let error as ReadingToolArgumentError {
            XCTAssertEqual(error.issues.compactMap { $0["path"] as? String }, ["/layoutEdits/0/fraction"])
        }
        composition.layout[0].kind = .row
        composition.layout[2].preferredHeight = nil
        XCTAssertNoThrow(try CompositionRuntime.validate(composition, in: book))
        XCTAssertEqual(try patch.applying(to: composition).layout[2].fraction, 1)
    }

    func testStructuralSourceEditUpdatesOnlyThePartsBoundToThatPrimarySource() throws {
        let original = definition()
        var source = original.sources[0]
        source.selectionGroup = "shared-events"
        source.timeGroup = "shared-time"
        let request = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject:
            ["viewID": "workbench", "layoutRevision": String(repeating: "a", count: 64),
             "compositionEdits": ["sources": [raw(source)]]]))
        let changed = try XCTUnwrap(request.compositionEdits).applying(to: original)
        XCTAssertEqual(changed.parts.prefix(2).map(\.selectionGroup), ["shared-events", "shared-events"])
        XCTAssertEqual(changed.parts.prefix(2).map(\.timeGroup), ["shared-time", "shared-time"])
        XCTAssertEqual(changed.parts[2], original.parts[2])
        XCTAssertEqual(changed.layout, original.layout)
        let book = BookProject(title: "读本", originalName: "book.txt", sourceHash: "hash", units: [])
        XCTAssertNoThrow(try CompositionRuntime.validate(changed, in: book))
    }

    func testStructuralEditRejectsExplicitGroupConflictsOnTheSubmittedFields() throws {
        let original = definition()
        var source = original.sources[0]
        source.selectionGroup = "current-topic"
        source.timeGroup = "as-read"
        let data = try JSONSerialization.data(withJSONObject: [
            "viewID": "workbench", "layoutRevision": String(repeating: "a", count: 64),
            "compositionEdits": ["sources": [raw(source)], "parts": [
                ["id": "map", "primitive": "geo.map", "sourceID": "events", "title": "视野",
                 "selectionGroup": "picked-item", "timeGroup": "main"]
            ]] as [String: Any]
        ])
        let request = try ReadingComponentRequest.decode(data)
        let edit = try XCTUnwrap(request.compositionEdits)
        let paths = ["/compositionEdits/parts/0/selectionGroup", "/compositionEdits/parts/0/timeGroup"]
        do { _ = try edit.applying(to: original); XCTFail("显式冲突应退回原字段") }
        catch let failure as ReadingToolArgumentError {
            XCTAssertEqual(failure.issues.compactMap { $0["path"] as? String }, paths)
            XCTAssertEqual(failure.issues.compactMap { $0["expectedValue"] as? String }, ["current-topic", "as-read"])
        }
        let draft = ReadingToolDraft(tool: "component_show", arguments: data)
        let repaired = try draft.applying(["draftID": draft.id, "edits": paths.map { ["operation": "remove", "path": $0] }])
        let repairedEdit = try XCTUnwrap(ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: repaired)).compositionEdits)
        let changed = try repairedEdit.applying(to: original)
        XCTAssertEqual(changed.parts[0].title, "视野")
        XCTAssertEqual(changed.parts[0].selectionGroup, "current-topic")
        XCTAssertEqual(changed.parts[0].timeGroup, "as-read")
        XCTAssertEqual(changed.sources[0], source)
        XCTAssertEqual(changed.layout, original.layout)
    }

    func testReusedWorkbenchEvidenceStillObeysCurrentSourceBoundary() throws {
        var book = BookProject(title: "游记", originalName: "book.txt", sourceHash: "digest", units: [
            .init(id: "in", order: 0, chapter: "游记", page: 1, text: "车从北站出发。"),
            .init(id: "out", order: 1, chapter: "游记", page: 2, text: "背面题字。")])
        let inScope = Evidence(unitID: "in", quote: "车从北站出发。"), outside = Evidence(unitID: "out", quote: "背面题字。")
        book.events = [.init(id: "depart", name: "出发", evidence: [inScope, outside])]
        book.views = [.init(id: "workbench", title: "游记工作台", kind: .map, rendererID: "reading.composition", composition: definition())]
        let previousScope = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var answer = ChatMessage(role: "assistant", content: "已选中出发事件。", evidence: [inScope, outside])
        answer.eventNavigation = .init(rendererID: "workbench", source: try .init(snapshot: previousScope, context: nil), eventIDs: ["depart"])
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "in"))
        let initial = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: "workbench", parts: [])
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in Data() }, initialWorkbenchContents: initial)
        var session = ReadingQuerySession(snapshot: scope, history: [answer], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        let response = #"{"ok":true,"created":false,"opened":true,"definitionUpdated":true,"viewID":"workbench"}"#
        let enriched = try session.componentReceiptWithReusedSources(response, maximumBytes: 4000)
        XCTAssertTrue(enriched.contains(inScope.quote)); XCTAssertFalse(enriched.contains(outside.quote))
        try session.recordReturnedEvidence(enriched)
        XCTAssertEqual(session.sourceExcerpts.map { $0.0 }, ["in"])
        XCTAssertEqual(try session.componentReceiptWithReusedSources(response, maximumBytes: 60), response)
        XCTAssertEqual(try session.componentReceiptWithReusedSources(response.replacingOccurrences(of: "workbench", with: "another"), maximumBytes: 4000),
                       response.replacingOccurrences(of: "workbench", with: "another"))
    }
    func testRootOnlyAndOpenRenameDoNotMisidentifyTheVersion() throws {
        var args: [String: Any] = ["viewID": "workbench", "layoutRevision": String(repeating: "a", count: 64), "rootID": "root"]
        XCTAssertEqual(try issues(args).compactMap { $0["path"] as? String }, ["/rootID"])
        args = ["viewID": "workbench", "title": "需要改名"]
        XCTAssertEqual(try issues(args).compactMap { $0["path"] as? String }, ["/title"])
    }
    func testStructuralExpansionAndExplicitIndependentReadingStayAvailable() throws {
        var expanded = definition()
        expanded.sources.append(.init(id: "notes", collection: .documents, scope: .book))
        expanded.parts.append(.init(id: "notes", primitive: .markdown, sourceID: "notes"))
        expanded.layout[0].children.append("note-frame"); expanded.layout.append(.init(id: "note-frame", kind: .part, partID: "notes"))
        let update: [String: Any] = ["viewID": "workbench", "layoutRevision": String(repeating: "a", count: 64), "title": "通用读法", "composition": try raw(expanded)]
        XCTAssertEqual(try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: update)).composition, expanded)
        let separate: [String: Any] = ["componentID": "reading.composition", "createNew": true, "composition": try raw(expanded)]
        XCTAssertEqual(try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: separate)).createNew, true)
    }
    func testOneLocalRepairSavesCanonicallyThenAllowsNewPartsInTheSameQuery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ComponentFeedback-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("book.txt"), text = "商队从清溪渡过河。"
        try Data(text.utf8).write(to: source)
        var book = BookProject(title: "旅途", originalName: "book.txt", sourceHash: try BookImporter.sha256(Data(text.utf8)),
                               units: [.init(id: "unit", order: 0, chapter: "渡河", page: 1, text: text)])
        PluginEngine.seed(&book)
        let view = ViewDefinition(id: "workbench", title: "旅途研读", kind: .cards, rendererID: "reading.composition", composition: definition())
        book.views = [view]
        let repo = LibraryRepository(rootURL: root.appendingPathComponent("library"))
        book = try await repo.create(book, sourceURL: source)
        let note = DocumentRecord(id: "note", title: "保留笔记")
        book = try await repo.saveDocument(project: book, document: note, markdown: "显示调整不能改写这篇笔记。")
        actor Host {
            let repo: LibraryRepository
            var current: BookProject
            var calls = 0
            init(_ repo: LibraryRepository, _ book: BookProject) { self.repo = repo; self.current = book }
            func show(_ data: Data) async throws -> Data {
                let request = try ReadingComponentRequest.decode(data); calls += 1
                let result = try await repo.updateReadingComponentLayout(bookID: current.id, sourceHash: current.sourceHash,
                    viewID: request.viewID!, expectedRevision: request.layoutRevision!, layout: request.layout, rootID: request.rootID,
                    markerAssets: request.markerAssets, markerOverrides: request.markerOverrides, composition: request.composition, title: request.title)
                current = result.project
                return try JSONSerialization.data(withJSONObject: ["ok": true, "opened": true, "viewID": result.view.id, "rendererID": "reading.composition"])
            }
        }
        let host = Host(repo, book)
        var query = ReadingQuerySession(snapshot: try .freeze(scope: .page, in: book, context: .init(unitID: "unit")), history: [],
                                       loader: nil, providedDocuments: [:], project: book,
                                       hostTools: .init(viewActions: ["component_show"], performViewAction: { _, data in try await host.show(data) }))
        var args = try local(); args["layoutRevision"] = try ReadingComponentLayout.revision(view); args["title"] = "局部请求不能顺便改名"
        do { _ = try await query.execute(name: "component_show", arguments: args, maximumBytes: 16000); XCTFail("reject before host") }
        catch let error as ReadingToolArgumentError { XCTAssertEqual(error.issues.first?["path"] as? String, "/title") }
        let callsBefore = await host.calls; XCTAssertEqual(callsBefore, 0)
        let draft = try XCTUnwrap(query.rejectedComponentDraft)
        _ = try await query.execute(name: "tool_draft_repair", arguments: ["draftID": draft.id, "edits": [["operation": "remove", "path": "/title"]]], maximumBytes: 16000)
        let saved = await host.current, callsAfter = await host.calls
        XCTAssertEqual(callsAfter, 1); XCTAssertNil(query.rejectedComponentDraft)
        XCTAssertEqual(saved.views.map(\.id), [view.id]); XCTAssertEqual(saved.views[0].title, view.title)
        XCTAssertEqual(saved.views[0].composition?.sources, view.composition?.sources)
        XCTAssertEqual(saved.views[0].composition?.parts.first?.markerAssets, ["驻营": "camp"])
        XCTAssertEqual(saved.documents, book.documents); XCTAssertEqual(saved.units, book.units); XCTAssertTrue(query.sourceExcerpts.isEmpty)
        var expanded = saved.views[0].composition!
        expanded.sources.append(.init(id: "notes", collection: .documents, scope: .book))
        expanded.parts.append(.init(id: "notes", primitive: .markdown, sourceID: "notes"))
        expanded.layout[0].children.append("note-frame"); expanded.layout.append(.init(id: "note-frame", kind: .part, partID: "notes"))
        let next: [String: Any] = ["viewID": view.id, "layoutRevision": try ReadingComponentLayout.revision(saved.views[0]), "composition": try raw(expanded)]
        _ = try await query.execute(name: "component_show", arguments: next, maximumBytes: 16000)
        let final = await host.current
        XCTAssertEqual(final.views.count, 1); XCTAssertEqual(final.views[0].composition?.parts.count, 4)
        XCTAssertEqual(final.documents, book.documents); XCTAssertEqual(final.events, book.events); XCTAssertEqual(final.entities, book.entities)
        let noteText = try await repo.readDocument(bookID: book.id, document: note)
        XCTAssertEqual(noteText, "显示调整不能改写这篇笔记。")
    }
}
