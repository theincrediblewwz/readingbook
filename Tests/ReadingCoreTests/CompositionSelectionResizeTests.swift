import Foundation
import XCTest
@testable import ReadingCore

final class CompositionSelectionResizeTests: XCTestCase {
    private func fixture(includeSelected: Bool? = nil) -> (BookProject, CompositionDefinition) {
        var book = BookProject(title: "实验记录", originalName: "records.txt", sourceHash: "fixture", units: [
            .init(id: "u", order: 0, chapter: "当前", page: 1, text: "甲参与初测，乙参与复测。"),
            .init(id: "later", order: 1, chapter: "后续", page: 2, text: "后续的实验。")])
        PluginEngine.seed(&book)
        let proof = [Evidence(unitID: "u", quote: book.units[0].text)]
        book.entities = [.init(id: "a", typeID: "person", name: "甲", evidence: proof), .init(id: "b", typeID: "person", name: "乙", evidence: proof)]
        book.events = [.init(id: "first", name: "初测", startYear: 1, participantIDs: ["a"], evidence: proof),
            .init(id: "second", name: "复测", startYear: 2, participantIDs: ["b"], evidence: proof),
            .init(id: "future", name: "后续", participantIDs: ["a"], evidence: [.init(unitID: "later", quote: "后续的实验。")])]
        let sources: [CompositionDataSource] = [.init(id: "all", collection: .objects),
            .init(id: "related", collection: .events, relation: .events, includeSelected: includeSelected)]
        let parts: [CompositionPart] = [.init(id: "map", primitive: .map, sourceID: "all"), .init(id: "main", primitive: .objectList, sourceID: "all"),
            .init(id: "card", primitive: .objectList, sourceID: "related")]
        let layout: [CompositionLayoutNode] = [.init(id: "map", kind: .part, partID: "map"), .init(id: "list", kind: .part, partID: "main"),
            .init(id: "context", kind: .part, partID: "card", presentation: .contextual),
            .init(id: "root", kind: .overlay, children: ["map", "list", "context"])]
        return (book, .init(sources: sources, parts: parts, layout: layout, rootID: "root"))
    }
    func testOptionalUnionKeepsOldBehaviorAndRoundTripIdentity() throws {
        let (book, old) = fixture(), (_, fixed) = fixture(includeSelected: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let oldBytes = try encoder.encode(old)
        XCTAssertFalse(String(decoding: oldBytes, as: UTF8.self).contains("includeSelected"))
        XCTAssertEqual(try encoder.encode(JSONDecoder().decode(CompositionDefinition.self, from: oldBytes)), oldBytes)
        XCTAssertTrue(try CompositionRuntime.project(old, in: book, context: .init(unitID: "u"), selections: ["main": ["first"]])["related"]!.items.isEmpty)
        XCTAssertEqual(try CompositionRuntime.project(fixed, in: book, context: .init(unitID: "u"), selections: ["main": ["first"]])["related"]!.items.map(\.id), ["first"])
        XCTAssertEqual(try JSONDecoder().decode(CompositionDefinition.self, from: encoder.encode(fixed)), fixed)
    }
    func testUnionRespectsCollectionFiltersScopeTimeAndDoesNotPoisonRelationCache() throws {
        let (book, original) = fixture(includeSelected: true)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "u"))
        var declaration = original
        declaration.sources.append(.init(id: "plain", collection: .events, relation: .events))
        declaration.parts.append(.init(id: "plain", primitive: .objectList, sourceID: "plain"))
        declaration.layout.append(.init(id: "plain", kind: .part, partID: "plain")); declaration.layout[3].children.append("plain")
        let prepared = try CompositionRuntime.prepare(declaration, in: book, sourceSnapshot: snapshot)
        let result = try CompositionRuntime.project(prepared, selections: ["main": ["first", "future", "missing"]])
        XCTAssertEqual(result["related"]!.items.map(\.id), ["first"])
        XCTAssertTrue(result["plain"]!.items.isEmpty)
        let person = try CompositionRuntime.project(prepared, selections: ["main": ["a"]])
        XCTAssertEqual(person["related"]!.items.map(\.id), ["first"], "Collection still excludes the selected entity")
        declaration.sources[1].filters = [.init(field: "name", operation: .equals, value: "复测")]
        XCTAssertTrue(try CompositionRuntime.project(declaration, in: book, context: .init(unitID: "u"), selections: ["main": ["first"]])["related"]!.items.isEmpty)
        var dated = book
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "u", quote: book.units[0].text, in: book)
        dated.temporalKnowledge = .init(anchors: [anchor], eventMetadata: [
            .init(eventID: "first", extent: .init(sourceText: "公元1年", calendar: "gregorian", start: .init(year: 1), precision: .year, uncertainty: .exact), sourceAnchorIDs: [anchor.id], assertion: .explicit)])
        let timeFiltered = try CompositionRuntime.project(original, in: dated, context: .init(unitID: "u"), selections: ["main": ["first"]], windows: ["main": .date(from: .init(year: 2), to: .init(year: 2), calendar: "gregorian")])
        XCTAssertTrue(timeFiltered["related"]!.items.isEmpty)
    }
    func testReviewSeparatesDirectEventAndRelatedEntryWithoutChangingFacts() throws {
        let (book, old) = fixture(), (_, fixed) = fixture(includeSelected: true)
        let before = try JSONEncoder().encode(book)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "u"))
        func path(_ definition: CompositionDefinition, _ entry: String) throws -> Bool? {
            let report = try ReadingComponentManifest.boundContent(definition, project: book, snapshot: snapshot)
            XCTAssertLessThanOrEqual(try JSONSerialization.data(withJSONObject: report).count, 6_000)
            let paths = report["selectionPaths"] as? [[String: Any]] ?? []
            let selected = paths.first { $0["entry"] as? String == entry && $0["selectedKind"] as? String == "event" }
            return (selected?["panels"] as? [[String: Any]])?.first?["wouldAppear"] as? Bool
        }
        XCTAssertEqual(try path(old, "direct"), false)
        XCTAssertEqual(try path(old, "related_result_retaining_subject"), true)
        XCTAssertEqual(try path(fixed, "direct"), true)
        XCTAssertEqual(try path(fixed, "related_result_retaining_subject"), true)
        XCTAssertEqual(try JSONEncoder().encode(book), before)
    }
    func testPanelSizesPersistSeparatelyAndResetOnlyTarget() throws {
        var memory = BookWorkspaceMemory(bookID: "b", sourceHash: "s")
        memory.pdf = .init(page: 104, scale: 2.77)
        let positions = ["a": CGPoint(x: 0.1, y: 0.2), "b": CGPoint(x: 0.6, y: 0.2)]
        let sizes = ["a": CGSize(width: 570, height: 460), "b": CGSize(width: 330, height: 280)]
        CompositionPanelMemory.save(positions, sizes: sizes, viewID: "v", nodeIDs: ["a", "b"], in: &memory)
        let copy = try JSONDecoder().decode(BookWorkspaceMemory.self, from: JSONEncoder().encode(memory)).sanitized(bookID: "b", sourceHash: "s")
        XCTAssertEqual(CompositionPanelMemory.sizes(in: copy, viewID: "v", nodeIDs: ["a", "b"]), sizes)
        CompositionPanelMemory.save(positions, viewID: "v", nodeIDs: ["a", "b"], in: &memory)
        XCTAssertEqual(CompositionPanelMemory.sizes(in: memory, viewID: "v", nodeIDs: ["a", "b"]), sizes)
        CompositionPanelMemory.save(["b": positions["b"]!], sizes: ["b": sizes["b"]!], viewID: "v", nodeIDs: ["a", "b"], in: &memory)
        XCTAssertNil(CompositionPanelMemory.sizes(in: memory, viewID: "v", nodeIDs: ["a"])["a"])
        XCTAssertEqual(memory.pdf, copy.pdf)
        XCTAssertEqual(CompositionPanelMemory.sizes(in: memory, viewID: "other", nodeIDs: ["b"]), [:])
    }
    func testResizingPreservesPeerFramesAndCollapsedSizeRestores() throws {
        let (_, base) = fixture()
        var definition = base
        definition.layout[2].presentation = .docked
        definition.layout.append(.init(id: "peer", kind: .part, partID: "card"))
        definition.layout[3].children.append("peer")
        let viewport = CGSize(width: 1320, height: 860)
        let frames = CompositionCanvasLayout.frames(in: definition, viewport: viewport)
        let positions = CompositionCanvasLayout.retainingPositions([:], frames: frames, viewport: viewport)
        let target = try XCTUnwrap(frames["context"]), peer = try XCTUnwrap(frames["peer"])
        let changed = FloatingPanelResizeGeometry.resizedFrame(from: target, delta: CGSize(width: 130, height: -90), direction: .topTrailing,
            in: CompositionCanvasLayout.resizeBounds(in: viewport), minimum: CGSize(width: 280, height: 180))
        var moved = positions; moved["context"] = CGPoint(x: changed.minX / viewport.width, y: changed.minY / viewport.height)
        let resized = CompositionCanvasLayout.frames(in: definition, viewport: viewport, positions: moved, sizes: ["context": changed.size])
        XCTAssertEqual(resized["context"], changed); XCTAssertEqual(resized["peer"], peer)
        let collapsed = CompositionCanvasLayout.frames(in: definition, viewport: viewport, collapsed: ["card"], positions: moved, sizes: ["context": changed.size])
        XCTAssertEqual(collapsed["context"]?.height, 60)
        XCTAssertEqual(CompositionCanvasLayout.frames(in: definition, viewport: viewport, positions: moved, sizes: ["context": changed.size])["context"], changed)
        let small = CGSize(width: 500, height: 380)
        let fitted = try XCTUnwrap(CompositionCanvasLayout.frames(in: definition, viewport: small, positions: moved, sizes: ["context": changed.size])["context"])
        XCTAssertTrue(CompositionCanvasLayout.resizeBounds(in: small).contains(fitted))
    }
}
