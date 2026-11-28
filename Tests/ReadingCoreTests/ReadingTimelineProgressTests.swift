import Foundation
import XCTest
@testable import ReadingCore

final class ReadingTimelineProgressTests: XCTestCase {
    func testProgressOnlyRequestExposesExactEditableFields() throws {
        let revision = String(repeating: "a", count: 64)
        var request: [String: Any] = ["viewID": "board", "layoutRevision": revision, "timelinePartID": "timeline",
            "progressGroups": [["id": "one", "title": "开端", "eventIDs": ["a"]]]]
        func decode() throws -> ReadingComponentRequest {
            try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: request))
        }
        XCTAssertEqual(try decode().timelinePartID, "timeline")
        XCTAssertNil(try decode().resolvedComposition)
        request["timelinePartID"] = nil
        request["layoutRevision"] = nil
        XCTAssertThrowsError(try decode()) { error in
            XCTAssertEqual(Set((error as? ReadingToolArgumentError)?.issues.compactMap { $0["path"] as? String } ?? []),
                ["/timelinePartID", "/layoutRevision"])
        }
        let receipt = #"{"ok":true,"saved":true,"timelineProgressEdits":[{"arguments":{"viewID":"board"}}]}"#
        let discovery = ReadingComponentExposure.discovery(in: [["role": "tool", "tool_call_id": "receipt", "content": receipt]])
        let schemas = ReadingComponentExposure.schemas(ReadingQueryToolCatalog.componentSchemas, discovery: discovery)
        let show = schemas.compactMap { $0["function"] as? [String: Any] }.first { $0["name"] as? String == "component_show" }
        let parameters = show?["parameters"] as? [String: Any]
        let properties = parameters?["properties"] as? [String: Any]
        XCTAssertNotNil(properties?["timelinePartID"])
        XCTAssertNotNil(properties?["progressGroups"])
        XCTAssertNil(properties?["composition"])
    }

    func testProgressOnlyUpdateIsScopedRevisionedAndKeepsUnchangedLayout() async throws {
        let source = Data("开端和经过。\n其他章节。".utf8)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingBook-stages-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("original.txt")
        try source.write(to: file)
        let first = SourceUnit(id: "p1", order: 0, chapter: "本段", page: 1, text: "开端和经过。")
        let other = SourceUnit(id: "p2", order: 1, chapter: "其他章节", page: 2, text: "其他章节。")
        var book = BookProject(title: "阶段测试", originalName: "original.txt", sourceHash: try BookImporter.sha256(source), units: [first, other])
        book.events = [KnowledgeEvent(id: "a", name: "开端", evidence: [.init(unitID: first.id, quote: "开端")]),
                       KnowledgeEvent(id: "b", name: "经过", evidence: [.init(unitID: first.id, quote: "经过")]),
                       KnowledgeEvent(id: "c", name: "范围外标题", evidence: [.init(unitID: other.id, quote: other.text)])]
        var definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        let axis = try XCTUnwrap(definition.parts.firstIndex { $0.primitive == .timeline })
        definition.parts[axis].progressGroups = [.init(id: "mixed", title: "原阶段", eventIDs: ["a", "c"])]
        let view = ViewDefinition(id: "board", title: "原工作台", kind: .knowledge, rendererID: "reading.composition", scope: "current", composition: definition)
        book.views = [view]
        let repo = LibraryRepository(rootURL: directory.appendingPathComponent("library"))
        book = try await repo.create(book, sourceURL: file)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: first.id, page: 1))
        let revision = try ReadingComponentLayout.revision(view)
        let edit = try XCTUnwrap(ReadingTimelineProgressDirectory.make(view: view, in: book, snapshot: snapshot).first)
        let projected = try XCTUnwrap(edit["events"] as? [[String: Any]])
        XCTAssertEqual(Set(projected.compactMap { $0["id"] as? String }), ["a", "b"])
        XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: edit), as: UTF8.self).contains("范围外标题"))
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in Data() }, savesWorkbenchInBackground: true)
        let proposals = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { _, _ in Data() })
        let query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book,
            hostTools: host, proposalAccess: proposals)
        let start = try XCTUnwrap(query.organizationStartingPoint(maximumBytes: 9_000))
        XCTAssertTrue(start.contains("timelineProgressEdits"))
        XCTAssertFalse(start.contains("范围外标题"))
        let next = TimelineProgressGroup(id: "named", title: "新阶段", eventIDs: ["a", "b"])
        for (group, expected) in [(TimelineProgressGroup(id: "named", title: "越界", eventIDs: ["c"]), "/progressGroups/0/eventIDs/0"),
                                  (TimelineProgressGroup(id: "mixed", title: "越界改名", eventIDs: ["a"]), "/progressGroups/0/id")] {
            do {
                _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                    expectedRevision: revision, layout: nil, progressUpdate: .init(partID: "timeline", groups: [group], snapshot: snapshot))
                XCTFail("An unshared event or mixed-scope group must not be overwritten.")
            } catch let error as ReadingToolArgumentError { XCTAssertEqual(error.issues.first?["path"] as? String, expected) }
        }
        let proposal = ReadingTimelineProgressUpdate(partID: "timeline", groups: [next], snapshot: snapshot)
        let saved = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: revision, layout: nil, progressUpdate: proposal)
        XCTAssertEqual(saved.project.views.map(\.id), [view.id])
        XCTAssertEqual(saved.project.events, book.events)
        XCTAssertEqual(saved.view.composition?.layout, definition.layout)
        XCTAssertEqual(saved.view.composition?.sources, definition.sources)
        XCTAssertEqual(saved.view.composition?.parts[axis].progressGroups, [.init(id: "mixed", title: "原阶段", eventIDs: ["c"]), next])
        XCTAssertEqual(saved.view.previousLayout?.composition, definition)
        do {
            _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
                expectedRevision: revision, layout: nil, progressUpdate: proposal)
            XCTFail("The current view revision must be used after saving.")
        } catch let error as ReadingToolArgumentError { XCTAssertEqual(error.issues.first?["path"] as? String, "/layoutRevision") }
        let rereadRevision = try ReadingComponentLayout.revision(saved.view)
        let retry = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: rereadRevision, layout: nil, progressUpdate: proposal)
        XCTAssertEqual(retry.view, saved.view)
    }
}
