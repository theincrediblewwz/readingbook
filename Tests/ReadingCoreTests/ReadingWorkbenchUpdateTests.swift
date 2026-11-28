import Foundation
import XCTest
@testable import ReadingCore

final class ReadingWorkbenchUpdateTests: XCTestCase {
    private func definition() -> CompositionDefinition {
        .init(sources: [.init(id: "events", collection: .events)],
              parts: [.init(id: "list", primitive: .objectList, sourceID: "events", title: "事件")],
              layout: [.init(id: "root", kind: .part, partID: "list")], rootID: "root")
    }
    private func fixture() -> (BookProject, ViewDefinition) {
        var book = BookProject(title: "跨章节读法", originalName: "book.txt", sourceHash: "hash", units: [
            .init(id: "u1", order: 0, chapter: "第一章", page: 1, text: "第一处原文。"),
            .init(id: "u2", order: 1, chapter: "第二章", page: 2, text: "另一处原文。")])
        PluginEngine.seed(&book)
        let view = ViewDefinition(id: "one-workbench", title: "事件研读", kind: .cards,
            rendererID: "reading.composition", scope: "current", composition: definition())
        book.views = [view]; return (book, view)
    }
    private func expanded() -> CompositionDefinition {
        var value = definition()
        value.parts.append(.init(id: "details", primitive: .objectDetail, sourceID: "events", title: "所选事件"))
        value.layout = [.init(id: "root", kind: .column, children: ["list-row", "detail-row"]),
            .init(id: "list-row", kind: .part, partID: "list"), .init(id: "detail-row", kind: .part, partID: "details")]
        return value
    }
    func testExistingWorkbenchAcceptsARevisedDefinitionInsteadOfRequiringAnotherView() throws {
        let value = definition()
        let arguments: [String: Any] = ["viewID": "existing", "componentID": "reading.composition",
            "layoutRevision": try ReadingComponentLayout.revision(value),
            "composition": try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))]
        do {
            let request = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: arguments))
            XCTAssertEqual(request.viewID, "existing"); XCTAssertEqual(request.composition, value)
        } catch { XCTFail("Updating components must not require a new navigation entry: \(error)") }
    }
    func testSeparateReadingIsAnExplicitCreateChoice() throws {
        let arguments: [String: Any] = ["componentID": "reading.composition", "createNew": true,
            "composition": try JSONSerialization.jsonObject(with: JSONEncoder().encode(definition()))]
        do { _ = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: arguments)) }
        catch { XCTFail("An intentionally separate reading must remain possible: \(error)") }
    }
    func testStructuralUpdateKeepsIdentityAndRestoresAndRedoesWithoutCopyingKnowledge() throws {
        let (book, original) = fixture()
        let changed = try ReadingComponentLayout.changed(original, expectedRevision: ReadingComponentLayout.revision(original),
            layout: nil, rootID: nil, restore: false, composition: expanded(), title: "通用事件研读", in: book)
        XCTAssertEqual(changed.id, original.id); XCTAssertEqual(changed.scope, original.scope)
        XCTAssertEqual(changed.composition?.parts.count, 2); XCTAssertEqual(changed.title, "通用事件研读")
        XCTAssertEqual(changed.previousLayout?.composition, original.composition)
        XCTAssertEqual(changed.previousLayout?.title, original.title)
        XCTAssertEqual(book.views, [original]); XCTAssertEqual(book.entities.count, 0)
        let restored = try ReadingComponentLayout.changed(changed, expectedRevision: ReadingComponentLayout.revision(changed),
            layout: nil, rootID: nil, restore: true, in: book)
        XCTAssertEqual(restored.composition, original.composition); XCTAssertEqual(restored.title, original.title)
        let redone = try ReadingComponentLayout.changed(restored, expectedRevision: ReadingComponentLayout.revision(restored),
            layout: nil, rootID: nil, restore: true, in: book)
        XCTAssertEqual(redone.composition, changed.composition); XCTAssertEqual(redone.title, changed.title)
        XCTAssertEqual(redone.id, original.id)
        XCTAssertLessThan(try JSONEncoder().encode(redone.previousLayout).count, 32_768)
    }

    func testShortPartEditsRenameAndMoveWithoutReplacingDefinitions() throws {
        var original = expanded()
        original.layout[1].preferredHeight = 264
        let arguments: [String: Any] = ["viewID": "one-workbench", "layoutRevision": try ReadingComponentLayout.revision(original),
            "compositionEdits": ["partEdits": [["partID": "list", "title": "事件速查", "afterPartID": "details"]]]]
        let data = try JSONSerialization.data(withJSONObject: arguments)
        let edits = try XCTUnwrap(ReadingComponentRequest.decode(data).compositionEdits)
        var expected = original
        expected.parts[0].title = "事件速查"
        expected.layout[0].children = ["detail-row", "list-row"]
        XCTAssertEqual(try edits.applying(to: original), expected)
        XCTAssertEqual(edits.targetPartIDs, ["list"])
        XCTAssertTrue(edits.refreshReads(viewID: "one-workbench", in: original).contains {
            $0["section"] as? String == "layout" && ($0["ids"] as? [String])?.contains("root") == true
        })

        let invalid = Data(#"{"partEdits":[{"partID":"list","title":"新标题","beforePartID":"missing"}]}"#.utf8)
        let bad = try JSONDecoder().decode(ReadingCompositionEdits.self, from: invalid)
        XCTAssertThrowsError(try bad.applying(to: original)) { error in
            XCTAssertEqual((error as? ReadingToolArgumentError)?.issues.first?["path"] as? String,
                           "/compositionEdits/partEdits/0/beforePartID")
        }
        let undoOrder = Data(#"{"partEdits":[{"partID":"list","beforePartID":"details"}]}"#.utf8)
        let reverse = try JSONDecoder().decode(ReadingCompositionEdits.self, from: undoOrder)
        expected.layout[0].children = original.layout[0].children
        let moved = try edits.applying(to: original)
        XCTAssertEqual(try reverse.applying(to: moved), expected)
    }

    func testMixedSourceTableRepairTargetsTheDraftAndKeepsOtherEdits() throws {
        var book = fixture().0
        book.types.append(.init(id: "claim", name: "论点", fields: [.init(key: "focus", label: "焦点")]))
        let source = CompositionDataSource(id: "mixed", collection: .objects, scope: .book, selectionGroup: "links", timeGroup: "work")
        let list = CompositionPart(id: "saved-list", primitive: .objectList, sourceID: source.id, title: "现有清单",
                                   selectionGroup: source.selectionGroup, timeGroup: source.timeGroup)
        let original = CompositionDefinition(sources: [source], parts: [list], layout: [
            .init(id: "root", kind: .column, children: ["saved"]), .init(id: "saved", kind: .part, partID: list.id)
        ], rootID: "root")
        let args = Data(#"{"viewID":"one-workbench","layoutRevision":"0000000000000000000000000000000000000000000000000000000000000000","compositionEdits":{"parts":[{"id":"new-table","primitive":"object.table","sourceID":"mixed","title":"焦点对照","columns":[{"field":"properties.focus","title":"焦点"}]},{"id":"events","primitive":"object.list","sourceID":"timeline-events","title":"事件旁栏"}],"sources":[{"id":"timeline-events","collection":"events"}],"placements":[{"partID":"new-table","parentID":"root"},{"partID":"events","parentID":"root"}]}}"#.utf8)
        let edits = try XCTUnwrap(ReadingComponentRequest.decode(args).compositionEdits)
        let candidate = try edits.applying(to: original)
        do {
            try CompositionRuntime.validate(candidate, in: book)
            XCTFail("The saved mixed source needs a typed table binding")
        } catch let error as ReadingCompositionError {
            let issues = edits.remap(error, definition: candidate, prior: original, types: book.types).issues
            let issue: [String: Any] = try XCTUnwrap(issues.first { $0["kind"] as? String == "component_table_binding" })
            XCTAssertEqual(issue["path"] as? String, "/compositionEdits/parts/0/sourceID")
            XCTAssertEqual(issue["pathBase"] as? String, "tool_arguments")
            XCTAssertEqual(issue["definitionPath"] as? String, "sources[0].typeIDs")
            let proposed = try XCTUnwrap(issue["suggestedEdits"] as? [[String: Any]])
            XCTAssertEqual(proposed.last?["path"] as? String, "/compositionEdits/sources/-")
            let draft = ReadingToolDraft(tool: "component_show", arguments: args)
            let repaired = try draft.applying(["draftID": draft.id, "edits": proposed])
            let patch = try XCTUnwrap(ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: repaired)).compositionEdits)
            let result = try patch.applying(to: original)
            try CompositionRuntime.validate(result, in: book)
            XCTAssertEqual(result.parts.first, list)
            XCTAssertEqual(result.parts.last, candidate.parts.last)
            XCTAssertEqual(result.layout, candidate.layout)
            XCTAssertEqual(Array(result.sources.dropLast()), candidate.sources)
            XCTAssertEqual(result.sources.last?.typeIDs, ["claim"])
            XCTAssertEqual(result.sources.last?.selectionGroup, source.selectionGroup)
            XCTAssertEqual(result.sources.last?.timeGroup, source.timeGroup)
            var secondType = try XCTUnwrap(book.types.last); secondType.id = "counterclaim"
            let ambiguous = edits.remap(error, definition: candidate, prior: original, types: book.types + [secondType]).issues
            XCTAssertNil(ambiguous.first { $0["kind"] as? String == "component_table_binding" }?["suggestedEdits"] as? [[String: Any]])
        }
    }

    private func cardRepository() async throws -> (URL, LibraryRepository, BookProject, ViewDefinition, CompositionDefinition) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CardPlacement-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("book.txt")
        let contents = Data("原文。".utf8)
        try contents.write(to: file)
        var (book, view) = fixture()
        book.sourceHash = try BookImporter.sha256(contents)
        let ids = ["list", "a", "b", "details", "c", "d", "e", "f", "g"]
        var definition = expanded()
        definition.parts = ids.map { .init(id: $0, primitive: .objectList, sourceID: "events", title: $0) }
        definition.layout = [
            .init(id: "root", kind: .overlay, children: ["left", "right", "third"]),
            .init(id: "left", kind: .tabs, children: ["n-list", "n-a", "n-b"]),
            .init(id: "right", kind: .tabs, children: ["n-details", "n-c", "n-d"]),
            .init(id: "third", kind: .tabs, children: ["n-e", "n-f", "n-g"])
        ] + ids.map { .init(id: "n-" + $0, kind: .part, partID: $0) }
        view.composition = definition; book.views = [view]
        let repo = LibraryRepository(rootURL: root.appendingPathComponent("library"))
        book = try await repo.create(book, sourceURL: file)
        return (root, repo, book, view, definition)
    }

    func testCrossContainerCardEditRebasesWithoutReplacingIndependentChanges() async throws {
        let (root, repo, book, view, definition) = try await cardRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let revision = try ReadingComponentLayout.revision(view)
        var manual = definition
        manual.layout[2].fraction = 0.47
        manual.layout[2].children.swapAt(1, 2)
        manual.parts[1].title = "读者改名"
        let reader = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: revision, layout: nil, composition: manual)
        let draft = try JSONDecoder().decode(ReadingCompositionEdits.self, from: Data(#"""
        {"partEdits":[{"partID":"list","title":"Edited card"}],
         "placements":[{"partID":"list","parentID":"right","afterNodeID":"n-details"}]}
        """#.utf8))
        let changed = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: revision, layout: nil, editProtection: .init(view), compositionEdits: draft)
        var expected = manual
        expected.layout[1].children = ["n-a", "n-b"]
        expected.layout[2].children = ["n-details", "n-list", "n-d", "n-c"]
        expected.parts[0].title = "Edited card"
        XCTAssertTrue(changed.patchRebased)
        XCTAssertEqual(changed.view.composition, expected)
        XCTAssertEqual(changed.view.previousLayout?.composition, reader.view.composition)
        XCTAssertEqual(draft.savedCardPositions(in: expected, types: []).first?["previousCardTitle"], "details")
        let groups = try draft.savedContainerOrders(in: expected, previous: changed.priorComposition, types: [])
        XCTAssertFalse(groups.partial)
        XCTAssertEqual(groups.orders.compactMap { $0["parentID"] as? String }, ["left", "right"])
        XCTAssertEqual((groups.orders.last?["children"] as? [[String: String]])?.compactMap { $0["partID"] }, ["details", "list", "d", "c"])
        let followUp = try JSONDecoder().decode(ReadingCompositionEdits.self, from: Data(#"{"placements":[{"partID":"a","parentID":"right","afterNodeID":"n-list"}]}"#.utf8))
        let followUpSaved = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: ReadingComponentLayout.revision(changed.view), layout: nil, compositionEdits: followUp)
        XCTAssertEqual(followUpSaved.view.composition?.layout.first(where: { $0.id == "left" })?.children, ["n-b"])
        XCTAssertEqual(changed.project.units, book.units)
        XCTAssertEqual(changed.project.documents, book.documents)
    }

    func testReaderCardMoveConflictKeepsTitleDraftAndSurvivesDirectoryRead() async throws {
        let (root, repo, book, view, definition) = try await cardRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let revision = try ReadingComponentLayout.revision(view)
        var manual = definition.layout
        manual[1].children.removeFirst()
        manual[3].children.append("n-list")
        let reader = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: revision, layout: manual)
        var protection = ReadingComponentEditProtection(view)
        let latest = try ReadingComponentLayout.revision(reader.view)
        protection.observeDirectory(reader.view)
        let draft = try JSONDecoder().decode(ReadingCompositionEdits.self, from: Data(#"""
        {"partEdits":[{"partID":"list","title":"Edited card"}],
         "placements":[{"partID":"list","parentID":"right","afterNodeID":"n-details"}]}
        """#.utf8))
        var surviving: ReadingCompositionEdits?
        for observed in [revision, latest] {
            do {
                _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                    expectedRevision: observed, layout: nil, editProtection: protection, compositionEdits: draft)
                XCTFail("The reader's move must remain protected even after a new directory read")
            } catch let error as ReadingToolArgumentError {
                let issue = try XCTUnwrap(error.issues.first)
                XCTAssertEqual(error.issues.count, 1)
                XCTAssertEqual(issue["path"] as? String, "/compositionEdits/placements/0")
                XCTAssertEqual(issue["targetID"] as? String, "list")
                let readerPosition = try XCTUnwrap(issue["readerPosition"] as? [String: String])
                XCTAssertEqual(readerPosition["parentID"], "third")
                XCTAssertEqual(readerPosition["previousCardTitle"], "g")
                let plan = try XCTUnwrap(issue["patchRepair"] as? [String: Any])
                XCTAssertEqual(plan["suggestedEdits"] as? [[String: String]], [["operation": "remove", "path": "/compositionEdits/placements"]])
                XCTAssertEqual(plan["remainingFieldCount"] as? Int, 1)
                XCTAssertEqual(plan["reuseDraftRevision"] as? Bool, true)
                surviving = draft.removingCardConflicts(error.issues).remaining
            }
        }
        let beforeRepair = try await repo.readReadingComponentView(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id)
        XCTAssertEqual(beforeRepair, reader.view)
        let changed = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: revision, layout: nil, editProtection: protection, compositionEdits: XCTUnwrap(surviving))
        XCTAssertEqual(changed.view.composition?.layout, manual)
        XCTAssertEqual(changed.view.composition?.parts.first?.title, "Edited card")

        var order = manual
        order[3].children = ["n-e", "n-list", "n-f", "n-g"]
        let renamedRevision = try ReadingComponentLayout.revision(changed.view)
        let reordered = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: renamedRevision, layout: order)
        let sameContainer = try JSONDecoder().decode(ReadingCompositionEdits.self, from: Data(#"""
        {"partEdits":[{"partID":"list","title":"Later title","beforePartID":"g"}]}
        """#.utf8))
        do {
            _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                expectedRevision: renamedRevision, layout: nil, editProtection: .init(changed.view), compositionEdits: sameContainer)
            XCTFail("A reader's rearrangement within the same group must be preserved")
        } catch let error as ReadingToolArgumentError {
            let issue = try XCTUnwrap(error.issues.first)
            XCTAssertEqual(issue["path"] as? String, "/compositionEdits/partEdits/0/beforePartID")
            let plan = try XCTUnwrap(issue["patchRepair"] as? [String: Any])
            XCTAssertEqual(plan["suggestedEdits"] as? [[String: String]], [
                ["operation": "remove", "path": "/compositionEdits/partEdits/0/beforePartID"]
            ])
            let afterFailure = try await repo.readReadingComponentView(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id)
            XCTAssertEqual(afterFailure, reordered.view)
        }
    }

    func testCrossContainerAnchorChangeRequestsOnlyRelevantLayoutAndPreservesDraft() async throws {
        let (root, repo, book, view, definition) = try await cardRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let revision = try ReadingComponentLayout.revision(view)
        var manual = definition.layout
        manual[2].children.removeFirst()
        manual[3].children.append("n-details")
        let reader = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: revision, layout: manual)
        let draft = try JSONDecoder().decode(ReadingCompositionEdits.self, from: Data(#"""
        {"partEdits":[{"partID":"list","title":"Keep this title"}],
         "placements":[{"partID":"list","parentID":"right","afterNodeID":"n-details"}]}
        """#.utf8))
        let protection = ReadingComponentEditProtection(view)
        do {
            _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                expectedRevision: revision, layout: nil, editProtection: protection, compositionEdits: draft)
            XCTFail("An anchor moved to another container must be reread")
        } catch let error as ReadingToolArgumentError {
            let reads = try XCTUnwrap(error.issues.first?["refreshReads"] as? [[String: Any]])
            XCTAssertEqual(reads.count, 1)
            XCTAssertEqual(reads.first?["section"] as? String, "layout")
            XCTAssertEqual(reads.first?["ids"] as? [String], ["n-details", "right", "third"])
        }
        let afterRejection = try await repo.readReadingComponentView(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id)
        XCTAssertEqual(afterRejection, reader.view)
        let repaired = try JSONDecoder().decode(ReadingCompositionEdits.self, from: Data(#"""
        {"partEdits":[{"partID":"list","title":"Keep this title"}],
         "placements":[{"partID":"list","parentID":"third","afterNodeID":"n-details"}]}
        """#.utf8))
        let changed = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: ReadingComponentLayout.revision(reader.view), layout: nil, editProtection: protection, compositionEdits: repaired)
        XCTAssertEqual(changed.view.composition?.layout[3].children, ["n-e", "n-f", "n-g", "n-details", "n-list"])
        XCTAssertEqual(changed.view.composition?.parts.first?.title, "Keep this title")
        XCTAssertEqual(changed.view.composition?.layout[2].children, ["n-c", "n-d"])
    }

    func testStructuralRevisionRejectsStaleTitleAndLegacyCompositionOnlyHash() throws {
        let (book, original) = fixture(), revision = try ReadingComponentLayout.revision(fixture().1)
        var renamed = original; renamed.title = "读者刚改的名字"
        for stale in [revision, try ReadingComponentLayout.revision(original.composition!)] {
            XCTAssertThrowsError(try ReadingComponentLayout.changed(renamed, expectedRevision: stale,
                layout: nil, rootID: nil, restore: false, composition: expanded(), in: book))
        }
        let result = try ReadingComponentLayout.changed(renamed, expectedRevision: ReadingComponentLayout.revision(renamed),
            layout: nil, rootID: nil, restore: false, composition: expanded(), in: book)
        XCTAssertEqual(result.title, renamed.title)
        var backupOnly = result; backupOnly.previousLayout = nil
        XCTAssertEqual(try ReadingComponentLayout.revision(result), try ReadingComponentLayout.revision(backupOnly))
    }
    func testNoOpDefinitionDoesNotReplacePreviousRecoverableDisplay() throws {
        let (book, original) = fixture()
        let changed = try ReadingComponentLayout.changed(original, expectedRevision: ReadingComponentLayout.revision(original),
            layout: nil, rootID: nil, restore: false, composition: expanded(), in: book)
        let same = try ReadingComponentLayout.changed(changed, expectedRevision: ReadingComponentLayout.revision(changed),
            layout: nil, rootID: nil, restore: false, composition: expanded(), in: book)
        XCTAssertEqual(same, changed)
        var invalid = expanded(); invalid.parts[1].sourceID = "missing-source"
        XCTAssertThrowsError(try ReadingComponentLayout.changed(changed, expectedRevision: ReadingComponentLayout.revision(changed),
            layout: nil, rootID: nil, restore: false, composition: invalid, in: book))
        XCTAssertEqual(changed.previousLayout?.composition, original.composition)
    }
    func testLatestDeclarationOmitsPreviousDefinitionAndFacts() throws {
        let (book, original) = fixture()
        let changed = try ReadingComponentLayout.changed(original, expectedRevision: ReadingComponentLayout.revision(original),
            layout: nil, rootID: nil, restore: false, composition: expanded(), title: "新读法", in: book)
        let page = try ReadingComponentDeclaration.page(changed, request: .decode(Data(#"{"viewID":"one-workbench"}"#.utf8)))
        let wire = String(decoding: try JSONSerialization.data(withJSONObject: page), as: UTF8.self)
        XCTAssertEqual(page["viewID"] as? String, original.id)
        XCTAssertEqual(page["layoutRevision"] as? String, try ReadingComponentLayout.revision(changed))
        XCTAssertNotNil(page["composition"]); XCTAssertEqual(page["canRestoreLayout"] as? Bool, true)
        XCTAssertEqual(page["definitionComplete"] as? Bool, true); XCTAssertNil(page["nextReads"])
        if let data = page["composition"] {
            XCTAssertEqual(try JSONDecoder().decode(CompositionDefinition.self, from: JSONSerialization.data(withJSONObject: data)), changed.composition)
        }
        XCTAssertFalse(wire.contains("previousLayout")); XCTAssertFalse(wire.contains("第一处原文"))
        XCTAssertFalse(wire.contains("事件研读"))
    }
    func testLargeDeclarationCanBeReassembledFromBoundedVersionedPages() throws {
        var (_, view) = fixture(), value = definition()
        value.parts = (0..<24).map { .init(id: "p\($0)", primitive: .objectList, sourceID: "events", title: String(repeating: "标题", count: 64)) }
        value.layout = [.init(id: "root", kind: .column, children: value.parts.map { "n" + $0.id })]
            + value.parts.map { .init(id: "n" + $0.id, kind: .part, partID: $0.id) }
        view.composition = value
        let initial = try ReadingComponentDeclaration.page(view, request: .decode(Data(#"{"viewID":"one-workbench"}"#.utf8)))
        XCTAssertEqual(initial["compositionOmitted"] as? Bool, true); XCTAssertNil(initial["composition"])
        XCTAssertEqual(initial["definitionComplete"] as? Bool, false)
        XCTAssertEqual((initial["panelIndex"] as? [[String: Any]])?.count, value.parts.count)
        let nextReads = try XCTUnwrap(initial["nextReads"] as? [[String: Any]])
        XCTAssertEqual(nextReads.compactMap { $0["section"] as? String }, ["sources", "parts", "layout"])
        var sections: [String: Any] = [:]
        for firstArguments in nextReads {
            let section = try XCTUnwrap(firstArguments["section"] as? String)
            var collected: [Any] = [], next: [String: Any]? = firstArguments
            while let arguments = next {
                let request = try ReadingComponentDirectoryRequest.decode(JSONSerialization.data(withJSONObject: arguments))
                var renamed = view; renamed.title += "新版"
                XCTAssertThrowsError(try ReadingComponentDeclaration.page(renamed, request: request)) { error in
                    XCTAssertEqual((error as? ReadingToolArgumentError)?.issues.first?["path"] as? String, "/layoutRevision")
                }
                let page = try ReadingComponentDeclaration.page(view, request: request), items = try XCTUnwrap(page["items"] as? [Any])
                XCTAssertEqual(page["layoutRevision"] as? String, initial["layoutRevision"] as? String)
                XCTAssertLessThan(try JSONSerialization.data(withJSONObject: page).count, 14_001)
                collected += items
                if let offset = page["nextOffset"] as? Int {
                    XCTAssertGreaterThan(offset, request.offset)
                    next = try XCTUnwrap(page["nextRead"] as? [String: Any]); XCTAssertEqual(next?["offset"] as? Int, offset)
                } else { next = nil }
            }
            sections[section] = collected
        }
        sections["version"] = value.version; sections["rootID"] = value.rootID
        XCTAssertEqual(try JSONDecoder().decode(CompositionDefinition.self, from: JSONSerialization.data(withJSONObject: sections)), value)
    }
    func testTargetedReadsReportMissingIDsAndRestartOnlyTheChangedSection() throws {
        let (_, start) = fixture()
        var view = start; view.composition = expanded()
        let data = Data(#"{"viewID":"one-workbench","section":"layout","ids":["detail-row","unknown","list-row"],"limit":1}"#.utf8)
        let first = try ReadingComponentDeclaration.page(view, request: .decode(data))
        XCTAssertEqual(first["missingIDs"] as? [String], ["unknown"])
        XCTAssertEqual((first["items"] as? [[String: Any]])?.first?["id"] as? String, "detail-row")
        let second = try XCTUnwrap(first["nextRead"] as? [String: Any])
        XCTAssertEqual(second["limit"] as? Int, 1)
        XCTAssertEqual(second["ids"] as? [String], ["detail-row", "unknown", "list-row"])
        let secondRequest = try ReadingComponentDirectoryRequest.decode(JSONSerialization.data(withJSONObject: second))
        let next = try ReadingComponentDeclaration.page(view, request: secondRequest)
        XCTAssertEqual((next["items"] as? [[String: Any]])?.first?["id"] as? String, "list-row")
        var newer = view; newer.composition?.layout[2].fraction = 0.3
        do {
            _ = try ReadingComponentDeclaration.page(newer, request: secondRequest)
            XCTFail("A previous page cannot continue on a new definition")
        } catch let error as ReadingToolArgumentError {
            let fields = try XCTUnwrap(error.issues.first?["readArguments"] as? [String: Any])
            XCTAssertEqual(fields["section"] as? String, "layout")
            XCTAssertEqual(fields["offset"] as? Int, 0)
            XCTAssertEqual(fields["ids"] as? [String], ["detail-row", "unknown", "list-row"])
            XCTAssertNil(fields["layoutRevision"])
            let restarted = try ReadingComponentDeclaration.page(newer, request: .decode(JSONSerialization.data(withJSONObject: fields)))
            XCTAssertNotEqual(restarted["layoutRevision"] as? String, first["layoutRevision"] as? String)
        }
    }
    func testUpdateAndSeparateModesRejectContradictions() throws {
        let rawDefinition = try JSONSerialization.jsonObject(with: JSONEncoder().encode(definition()))
        let base: [String: Any] = ["viewID":"one-workbench","composition":rawDefinition,"layoutRevision":String(repeating:"a",count:64)]
        for (key, extra) in [("createNew",true as Any), ("restoreLayout",true as Any), ("templateID",ReadingWorkbench.timeMapTemplateID as Any)] {
            var fields = base; fields[key] = extra
            XCTAssertThrowsError(try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: fields)))
        }
        for raw in [#"{"viewID":"one-workbench","title":"ignored"}"#, #"{"componentID":"relations","createNew":true}"#,
                    #"{"section":"parts"}"#] {
            if raw.contains("section") { XCTAssertThrowsError(try ReadingComponentDirectoryRequest.decode(Data(raw.utf8))) }
            else { XCTAssertThrowsError(try ReadingComponentRequest.decode(Data(raw.utf8))) }
        }
    }
    func testCanonicalMultipleUpdatesKeepFreshNotesFactsAndSingleViewThenExplicitSeparate() async throws {
        var (book, view) = fixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkbenchReuse-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("book.txt"); try Data(book.units.map(\.text).joined(separator:"\n").utf8).write(to:source)
        book.id = UUID().uuidString; book.sourceHash = try BookImporter.sha256(Data(contentsOf:source))
        let repo = LibraryRepository(rootURL:root.appendingPathComponent("library"))
        var latest = try await repo.create(book, sourceURL:source)
        latest.entities = [.init(id:"object1",typeID:"person",name:"读者补充",evidence:[.init(unitID:"u1",quote:"第一处原文。")])]
        let note = DocumentRecord(id:"note1",title:"保留笔记")
        latest = try await repo.saveDocument(project:latest, document:note, markdown:"不能变成显示配置副本。")
        let expectedFacts = latest.entities, expectedDocuments = latest.documents
        for number in 1...3 {
            var next = expanded(); next.parts[1].title = "详情\(number)"
            let saved = try await repo.updateReadingComponentLayout(bookID:book.id, sourceHash:book.sourceHash, viewID:view.id,
                expectedRevision:ReadingComponentLayout.revision(view), layout:nil, composition:next)
            XCTAssertFalse(saved.created); XCTAssertEqual(saved.project.views.map(\.id),[view.id]); view = saved.view
            XCTAssertEqual(saved.project.entities,expectedFacts); XCTAssertEqual(saved.project.documents,expectedDocuments)
        }
        let noteBody = try await repo.readDocument(bookID:book.id,document:note)
        XCTAssertEqual(noteBody,"不能变成显示配置副本。")
        let file = root.appendingPathComponent("library/books/\(book.id)/project.json"), bytes = try Data(contentsOf:root.appendingPathComponent("library/books/\(book.id)/project.json"))
        do { _ = try await repo.updateReadingComponentLayout(bookID:book.id,sourceHash:book.sourceHash,viewID:view.id,expectedRevision:ReadingComponentLayout.revision(book.views[0]),layout:nil,composition:definition()); XCTFail("stale overwrite") } catch { }
        XCTAssertEqual(try Data(contentsOf:file),bytes)
        var independent = view; independent.id = "separate"; independent.previousLayout = nil
        let reused = try await repo.ensureReadingComponent(bookID:book.id,sourceHash:book.sourceHash,view:independent)
        XCTAssertFalse(reused.created); XCTAssertEqual(reused.view.id,view.id)
        let separate = try await repo.ensureReadingComponent(bookID:book.id,sourceHash:book.sourceHash,view:independent,forceNew:true)
        XCTAssertTrue(separate.created); XCTAssertEqual(separate.project.views.count,2)
        XCTAssertEqual(separate.project.views[0],view); XCTAssertEqual(separate.project.entities,expectedFacts)
    }
}
