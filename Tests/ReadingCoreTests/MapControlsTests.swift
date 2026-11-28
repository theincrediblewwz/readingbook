import Foundation
import XCTest
@testable import ReadingCore

final class MapControlsTests: XCTestCase {
    func testViewportPanZoomAndSelectionAreSeparate() {
        let filter = 20.0...40.0
        let whole = TimelineViewport(bounds: 0...100)
        let zoomed = whole.zoomed(by: 0.5), moved = zoomed.panned(by: 10)
        XCTAssertEqual(zoomed.range, 25...75); XCTAssertEqual(moved.range, 35...85)
        XCTAssertEqual(filter, 20...40)
        XCTAssertEqual(moved.panned(by: 1000).range, 50...100)
        XCTAssertEqual(moved.panned(by: -1000).range, 0...50)
        XCTAssertEqual(moved.zoomed(by: 4).range, 0...100)
    }
    func testViewportAnchorsPointRangesAndLargeCalendarSerials() {
        let point = TimelineViewport(bounds: 4...4)
        XCTAssertEqual(point.zoomed(by: 0.1).panned(by: 30), point)
        let range = TimelineViewport(bounds: 16_646_658...16_646_663)
        XCTAssertEqual(range.zoomed(by: 0.2, anchor: 0).range, 16_646_658...16_646_659)
        XCTAssertEqual(range.zoomed(by: 0.2, anchor: 1).range, 16_646_662...16_646_663)
        XCTAssertEqual(range.zoomed(by: 0).range, range.range)
        XCTAssertEqual(range.panned(by: .infinity).range, range.range)
        XCTAssertEqual(range.zoomed(by: 0.0001).span, 1)
    }
    func testRevealFitsSelectionAndViewportCullsInsteadOfClampingEvents() {
        let viewport = TimelineViewport(bounds: 0...100).zoomed(by: 0.2)
        XCTAssertTrue(viewport.showing(4...8).range.contains(4)); XCTAssertTrue(viewport.showing(4...8).range.contains(8))
        XCTAssertEqual(viewport.showing(-10...500).range, 0...100)
        let dates = Array(0...100)
        XCTAssertEqual(dates.filter { viewport.range.contains(Double($0)) }.count, 21)
        XCTAssertEqual(dates.count, 101)
    }
    private func context() -> (CompositionDefinition, [String: CompositionProjection]) {
        let definition = CompositionDefinition(sources: [.init(id: "s", collection: .events, scope: .book)],
            parts: [.init(id: "map", primitive: .map, sourceID: "s"), .init(id: "list", primitive: .objectList, sourceID: "s"), .init(id: "detail", primitive: .objectDetail, sourceID: "s"), .init(id: "spare", primitive: .objectList, sourceID: "s")],
            layout: [.init(id: "root", kind: .overlay, children: ["map-node", "panel"]), .init(id: "map-node", kind: .part, partID: "map"),
                     .init(id: "panel", kind: .tabs, children: ["list-node", "nested"], presentation: .contextual),
                     .init(id: "list-node", kind: .part, partID: "list"), .init(id: "nested", kind: .column, children: ["detail-node", "spare-node"]),
                     .init(id: "detail-node", kind: .part, partID: "detail"), .init(id: "spare-node", kind: .part, partID: "spare")], rootID: "root")
        return (definition, [:])
    }
    func testOnlyActiveNestedTabCanOwnRouteDetails() throws {
        var (definition, _) = context()
        let book = bookFixture()
        let projections = try CompositionRuntime.project(definition, in: book)
        func owner(_ tabs: [String: String], collapsed: Set<String> = []) -> String? {
            CompositionRouteContext.detailPartID(eventID: "e", mapPartID: "map", definition: definition, projections: projections,
                selectedIDs: ["e"], collapsed: collapsed, selectedTabs: tabs)
        }
        XCTAssertNil(owner([:])); XCTAssertNil(owner(["panel": "bad"]))
        XCTAssertEqual(owner(["panel": "nested"]), "detail")
        XCTAssertNil(owner(["panel": "nested"], collapsed: ["detail"]))
        XCTAssertEqual(definition.parts(inLayout: "panel").count, 3)
        XCTAssertEqual(definition.visibleParts(inLayout: "panel").map(\.id), ["list"])
        definition.layout[4].kind = .tabs
        XCTAssertEqual(definition.visibleParts(inLayout: "panel", selectedTabs: ["panel": "nested"]).map(\.id), ["detail"])
    }
    private func bookFixture() -> BookProject {
        let proof = Evidence(unitID: "u", quote: "一次调查。")
        var book = BookProject(id: "controls", title: "资料", originalName: "source.txt", sourceHash: "h", units: [.init(id: "u", order: 0, chapter: "记录", text: "一次调查。")])
        PluginEngine.seed(&book)
        book.entities = [.init(id: "a", typeID: "place", name: "甲站", latitude: 31, longitude: 121, evidence: [proof]), .init(id: "b", typeID: "place", name: "乙站", latitude: 31.1, longitude: 121.1, evidence: [proof])]
        book.events = [.init(id: "e", name: "检查", placeIDs: ["a"], evidence: [proof]), .init(id: "f", name: "检查", placeIDs: ["b"], evidence: [proof])]
        book.relations = [.init(id: "e", fromID: "a", toID: "b", label: "转运", evidence: [proof])]
        return book
    }
    private func viewFixture() -> ViewDefinition {
        let definition = CompositionDefinition(sources: [.init(id: "s", collection: .events)], parts: [.init(id: "map", primitive: .map, sourceID: "s", markerAssets: ["eventLocation": "measurement"])],
            layout: [.init(id: "root", kind: .part, partID: "map")], rootID: "root")
        return .init(id: "view", title: "工作台", kind: .knowledge, rendererID: "reading.composition", composition: definition)
    }
    func testOverridesUseStableIdentitiesAndIndependentNamespaces() throws {
        let choice = SpatialMarkerOverrides(objects: ["e": "warning"], actions: ["e": "water"])
        try choice.validate(); try choice.validateReferences(in: bookFixture())
        let p = CompositionMapPoint(id: "screen.e.a", targetID: "e", title: "检查", subtitle: "", latitude: 31, longitude: 121, evidence: [], kind: "eventLocation")
        var other = p; other.id = "screen.f.b"; other.targetID = "f"
        let r = SpatialRoute(id: "screen.r", relationID: "e", eventID: "e", title: "转运", kind: "转运", actorIDs: [], actorNames: [], placeIDs: ["a", "b"], placeNames: [], coordinates: [.init(latitude: 31, longitude: 121), .init(latitude: 31.1, longitude: 121.1)], assertion: .explicit, timeMatch: .matches, extent: .init(), explanation: "", evidence: [], locationNotes: [])
        let seeds = SpatialMarkerSeeds.make(points: [p, other], routes: [r], mappings: ["eventLocation": "measurement", "转运": "transport"], overrides: choice)
        XCTAssertEqual(seeds.map(\.assetID), ["warning", "measurement", "water"])
        XCTAssertEqual(seeds.map(\.coordinate), [p, other].map { .init(latitude: $0.latitude, longitude: $0.longitude) } + [r.coordinates[1]])
        XCTAssertEqual(try JSONDecoder().decode(SpatialMarkerOverrides.self, from: JSONEncoder().encode(choice)), choice)
    }
    func testOverrideValidationRejectsHiddenIDsInvalidMaterialsAndUnknownFields() throws {
        let book = bookFixture()
        XCTAssertThrowsError(try SpatialMarkerOverrides(objects: ["hidden": "warning"]).validateReferences(in: book))
        XCTAssertThrowsError(try SpatialMarkerOverrides(actions: ["missing": "water"]).validateReferences(in: book))
        for values in [SpatialMarkerOverrides(objects: ["e": "group"]), .init(actions: ["e": "bad"]), .init(objects: [" ": "event"]), .init(objects: Dictionary(uniqueKeysWithValues: (0..<129).map { (String($0), "event") }))] { XCTAssertThrowsError(try values.validate()) }
        XCTAssertThrowsError(try JSONDecoder().decode(SpatialMarkerOverrides.self, from: Data("{\"facts\":[]}".utf8)))
        try SpatialMarkerOverrides().validateReferences(in: book)
    }
    func testPartialOverridePatchClearRestoreAndStaleVersionsKeepSharedFacts() throws {
        let book = bookFixture(), view = viewFixture(), encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(book)
        func patch(_ view: ViewDefinition, _ values: SpatialMarkerOverrides) throws -> ViewDefinition {
            try ReadingComponentLayout.changed(view, expectedRevision: ReadingComponentLayout.revision(view.composition!), layout: nil, rootID: nil, restore: false, markerOverrides: ["map": values], in: book)
        }
        let first = try patch(view, .init(objects: ["e": "warning"], actions: ["e": "water"]))
        let next = try patch(first, .init(objects: ["f": "repair"]))
        XCTAssertEqual(next.composition!.parts[0].markerOverrides, .init(objects: ["e": "warning", "f": "repair"], actions: ["e": "water"]))
        XCTAssertEqual(next.composition!.parts[0].markerAssets, view.composition!.parts[0].markerAssets)
        let clear = try patch(next, .init())
        XCTAssertTrue(clear.composition!.parts[0].markerOverrides!.isEmpty)
        let restored = try ReadingComponentLayout.changed(clear, expectedRevision: ReadingComponentLayout.revision(clear.composition!), layout: nil, rootID: nil, restore: true, in: book)
        XCTAssertEqual(restored.composition, next.composition)
        XCTAssertEqual(try JSONDecoder().decode(ViewDefinition.self, from: encoder.encode(restored)), restored)
        XCTAssertThrowsError(try ReadingComponentLayout.changed(next, expectedRevision: ReadingComponentLayout.revision(view.composition!), layout: nil, rootID: nil, restore: false, markerOverrides: ["map": .init(objects: ["e": "fire"])], in: book))
        XCTAssertEqual(try encoder.encode(book), before)
    }
    func testOverrideRequestsRequireRevisionAndCannotMixRestore() throws {
        let view = viewFixture(), revision = try ReadingComponentLayout.revision(view.composition!)
        let patch: [String: SpatialMarkerOverrides] = ["map": .init(objects: ["e": "warning"])]
        let valid = ReadingComponentRequest(viewID: "view", layoutRevision: revision, markerOverrides: patch)
        XCTAssertEqual(try ReadingComponentRequest.decode(JSONEncoder().encode(valid)).markerOverrides, patch)
        for request in [ReadingComponentRequest(viewID: "view", markerOverrides: patch), .init(componentID: "reading.composition", layoutRevision: revision, markerOverrides: patch), .init(viewID: "view", layoutRevision: revision, restoreLayout: true, markerOverrides: patch)] {
            XCTAssertThrowsError(try ReadingComponentRequest.decode(JSONEncoder().encode(request)))
        }
    }
    func testCanonicalOverridePatchPreservesConcurrentNoteAndOneView() async throws {
        var book = bookFixture(); let view = viewFixture(); book.views = [view]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MapControls-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.txt"); try Data(book.units[0].text.utf8).write(to: source)
        book.id = UUID().uuidString; book.sourceHash = try BookImporter.sha256(Data(contentsOf: source))
        let repository = LibraryRepository(rootURL: root.appendingPathComponent("library"))
        let created = try await repository.create(book, sourceURL: source), note = DocumentRecord(id: "note", title: "原笔记")
        let latest = try await repository.saveDocument(project: created, document: note, markdown: "我的笔记保留。")
        let saved = try await repository.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id, expectedRevision: ReadingComponentLayout.revision(view.composition!), layout: nil, markerOverrides: ["map": .init(objects: ["e": "warning"])])
        XCTAssertEqual(saved.project.documents, latest.documents); XCTAssertEqual(saved.project.events, latest.events); XCTAssertEqual(saved.project.entities, latest.entities); XCTAssertEqual(saved.project.relations, latest.relations)
        XCTAssertEqual(saved.project.views.count, 1)
        let body = try await repository.readDocument(bookID: book.id, document: note); XCTAssertEqual(body, "我的笔记保留。")
    }
    func testOverrideDirectoryDoesNotRevealPreferencesOutsideCurrentSource() throws {
        var book = bookFixture()
        book.units.append(.init(id: "later", order: 1, chapter: "后文", text: "后来的发现。"))
        book.events.append(.init(id: "hidden-event", name: "不应透露的事件", evidence: [.init(unitID: "later", quote: "后来的发现。")]))
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "u"))
        let scoped = try ReadingComponentProjection.project(snapshot, in: book)
        let choice = SpatialMarkerOverrides(objects: ["e": "warning", "hidden-event": "fire"], actions: ["e": "water"])
        try choice.validateReferences(in: book)
        XCTAssertThrowsError(try choice.validateReferences(in: scoped))
        let shown = choice.restricted(to: try SpatialMarkerOverrides.referenceIDs(in: scoped))
        XCTAssertEqual(shown.objects, ["e": "warning"]); XCTAssertEqual(shown.actions, ["e": "water"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(shown), as: UTF8.self).contains("hidden-event"))
    }

}
