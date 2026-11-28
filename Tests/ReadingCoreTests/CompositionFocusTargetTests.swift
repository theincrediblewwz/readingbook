import Foundation
import XCTest
@testable import ReadingCore

final class CompositionFocusTargetTests: XCTestCase {
    private func fixture() throws -> (BookProject, CompositionDefinition) {
        let unit = SourceUnit(id: "u", order: 0, chapter: "试验", text: "阿岚参与初测。柏舟参与复测。")
        var book = BookProject(title: "研究", originalName: "r.txt", sourceHash: "s", units: [unit]); PluginEngine.seed(&book)
        let proof = [Evidence(unitID: "u", quote: unit.text)]
        book.entities = [.init(id: "a", typeID: "person", name: "阿岚", evidence: proof), .init(id: "b", typeID: "person", name: "柏舟", evidence: proof)]
        book.events = [.init(id: "first", name: "初测", participantIDs: ["a"], evidence: proof), .init(id: "second", name: "复测", participantIDs: ["b"], evidence: proof)]
        let sources: [CompositionDataSource] = [.init(id: "people", collection: .objects, scope: .book), .init(id: "all", collection: .events, scope: .book), .init(id: "related", collection: .events, scope: .book, relation: .events)]
        let parts: [CompositionPart] = [.init(id: "people", primitive: .objectList, sourceID: "people"), .init(id: "map", primitive: .map, sourceID: "all"), .init(id: "related", primitive: .objectList, sourceID: "related")]
        let layout = parts.map { CompositionLayoutNode(id: "l." + $0.id, kind: .part, partID: $0.id) }
            + [.init(id: "root", kind: .column, children: parts.map { "l." + $0.id })]
        return (book, .init(sources: sources, parts: parts, layout: layout, rootID: "root"))
    }
    func testUsesCurrentProjectionAndPrefersRelatedListWithoutChangingFacts() throws {
        let (book, definition) = try fixture(); var state = CompositionSelectionState()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(book)
        let start = try CompositionRuntime.project(definition, in: book)
        let person = try CompositionFocusTarget.resolve(objectID: "a", definition: definition, projections: start)
        XCTAssertEqual(person.id, "people"); state.select("a", group: person.selectionGroup, sourceID: person.sourceID)
        let current = try CompositionRuntime.project(definition, in: book, selections: state.focus, selectionContexts: state.contexts)
        let event = try CompositionFocusTarget.resolve(objectID: "first", definition: definition, projections: current)
        XCTAssertEqual(event.id, "related")
        state.select("first", group: event.selectionGroup, sourceID: event.sourceID, preservingContext: true)
        XCTAssertEqual(state.contexts["main"], ["a"])
        XCTAssertEqual(state.focus["main"], ["first"])
        XCTAssertEqual(try encoder.encode(book), before)
    }
    func testFilteredOrMissingObjectCannotBeFoundByExpandingTheSource() throws {
        let (book, definition) = try fixture()
        let none = [String: CompositionProjection]()
        XCTAssertThrowsError(try CompositionFocusTarget.resolve(objectID: "a", definition: definition, projections: none))
        let projections = try CompositionRuntime.project(definition, in: book)
        XCTAssertThrowsError(try CompositionFocusTarget.resolve(objectID: "not-shared", definition: definition, projections: projections))
        XCTAssertThrowsError(try CompositionFocusTarget.resolve(objectID: "a", partID: "map", definition: definition, projections: projections))
    }
    func testIndependentGroupsRequireExplicitPartAndOnlyResolveThatGroup() throws {
        var (book, definition) = try fixture(); book.title = "独立对照"
        definition.sources.append(.init(id: "other-people", collection: .objects, scope: .book, selectionGroup: "other"))
        definition.parts.append(.init(id: "other", primitive: .objectList, sourceID: "other-people", selectionGroup: "other"))
        definition.layout.insert(.init(id: "l.other", kind: .part, partID: "other"), at: 0)
        definition.layout[definition.layout.firstIndex { $0.id == "root" }!].children.append("l.other")
        let projections = try CompositionRuntime.project(definition, in: book)
        XCTAssertThrowsError(try CompositionFocusTarget.resolve(objectID: "a", definition: definition, projections: projections))
        let target = try CompositionFocusTarget.resolve(objectID: "a", partID: "other", definition: definition, projections: projections)
        XCTAssertEqual(target.selectionGroup, "other")
        XCTAssertEqual(target.id, "other")
    }
    func testSubjectSourcePreferredOverSelectedObjectList() throws {
        var (book, definition) = try fixture(); book.title = "回到主体"
        definition.sources.append(.init(id: "participants", collection: .objects, scope: .book, relation: .selected))
        definition.parts.append(.init(id: "participants", primitive: .objectList, sourceID: "participants"))
        definition.layout.insert(.init(id: "l.participants", kind: .part, partID: "participants"), at: 0)
        definition.layout[definition.layout.firstIndex { $0.id == "root" }!].children.append("l.participants")
        var state = CompositionSelectionState(); state.select("a", group: "main", sourceID: "people")
        let projected = try CompositionRuntime.project(definition, in: book, selections: state.focus, selectionContexts: state.contexts)
        XCTAssertTrue(projected["participants"]?.items.contains { $0.objectID == "a" } == true)
        let target = try CompositionFocusTarget.resolve(objectID: "a", definition: definition, projections: projected, contextSources: state.contextSources)
        XCTAssertEqual(target.sourceID, "people")
    }
}
