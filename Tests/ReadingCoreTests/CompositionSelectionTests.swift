import Foundation
import XCTest
@testable import ReadingCore

final class CompositionSelectionTests: XCTestCase {
    private func fixture() throws -> (BookProject, CompositionDefinition) {
        let unit = SourceUnit(id: "u1", order: 0, chapter: "研究记录", page: 1, text: "阿岚参与初测和复测。柏舟参与另一项试验。")
        var book = BookProject(title: "研究记录", originalName: "research.txt", sourceHash: try BookImporter.sha256(Data("selection".utf8)), units: [unit])
        PluginEngine.seed(&book)
        let proof = Evidence(unitID: unit.id, quote: unit.text)
        book.entities = [.init(id: "a", typeID: "person", name: "阿岚", evidence: [proof]), .init(id: "b", typeID: "person", name: "柏舟", evidence: [proof])]
        book.events = [.init(id: "first", name: "初测", participantIDs: ["a"], evidence: [proof]),
            .init(id: "second", name: "复测", participantIDs: ["a"], evidence: [proof]),
            .init(id: "third", name: "其他试验", participantIDs: ["b"], evidence: [proof])]
        let sources: [CompositionDataSource] = [.init(id: "people", collection: .objects, scope: .book, typeIDs: ["person"]),
            .init(id: "events", collection: .events, scope: .book, relation: .events),
            .init(id: "detail", collection: .objects, scope: .book, relation: .selected)]
        let parts: [CompositionPart] = [.init(id: "p", primitive: .objectList, sourceID: "people"), .init(id: "e", primitive: .objectList, sourceID: "events"), .init(id: "d", primitive: .objectDetail, sourceID: "detail")]
        let layout = parts.map { CompositionLayoutNode(id: "l." + $0.id, kind: .part, partID: $0.id) } + [.init(id: "root", kind: .column, children: ["l.p", "l.e", "l.d"])]
        return (book, CompositionDefinition(sources: sources, parts: parts, layout: layout, rootID: "root"))
    }

    func testRelatedEventFocusKeepsPersonFilterAndSwitchesDetail() throws {
        let (book, definition) = try fixture()
        var state = CompositionSelectionState()
        state.select("a", group: "main", sourceID: "people")
        state.select("first", group: "main", sourceID: "events", preservingContext: true)
        let result = try CompositionRuntime.project(definition, in: book, selections: state.focus, selectionContexts: state.contexts)
        XCTAssertEqual(Set(result["events"]!.items.map(\.id)), ["first", "second"])
        XCTAssertEqual(result["detail"]!.items.map(\.id), ["first"])
        XCTAssertEqual(state.contexts["main"], ["a"])
        XCTAssertEqual(state.contextSources["main"], "people")
        // The former single-slot behavior is the specific regression case.
        XCTAssertTrue(try CompositionRuntime.project(definition, in: book, selections: state.focus)["events"]!.items.isEmpty)
        state.select("second", group: "main", sourceID: "events", preservingContext: true)
        let next = try CompositionRuntime.project(definition, in: book, selections: state.focus, selectionContexts: state.contexts)
        XCTAssertEqual(Set(next["events"]!.items.map(\.id)), ["first", "second"])
        XCTAssertEqual(next["detail"]!.items.map(\.id), ["second"])
    }

    func testNewSubjectReplacesFilterAndClearRemovesBothLayers() throws {
        let (book, definition) = try fixture()
        var state = CompositionSelectionState()
        state.select("a", group: "main", sourceID: "people")
        state.select("first", group: "main", sourceID: "events", preservingContext: true)
        state.select("b", group: "main", sourceID: "people")
        let result = try CompositionRuntime.project(definition, in: book, selections: state.focus, selectionContexts: state.contexts)
        XCTAssertEqual(result["events"]!.items.map(\.id), ["third"])
        XCTAssertEqual(result["detail"]!.items.map(\.id), ["b"])
        state.clear("main")
        XCTAssertTrue(state.focus.isEmpty); XCTAssertTrue(state.contexts.isEmpty); XCTAssertTrue(state.contextSources.isEmpty)
    }

    func testGroupsAndCommandSelectionDoNotShareContext() {
        var state = CompositionSelectionState()
        state.select("a", group: "left", sourceID: "people")
        state.select("b", group: "left", sourceID: "people", extending: true)
        state.select("other", group: "right", sourceID: "topics")
        state.select("first", group: "left", sourceID: "events", preservingContext: true)
        XCTAssertEqual(state.contexts["left"], ["a", "b"])
        XCTAssertEqual(state.focus["left"], ["first"])
        XCTAssertEqual(state.focus["right"], ["other"])
        state.clear("left")
        XCTAssertEqual(state.contexts["right"], ["other"])
    }

    func testContextCannotAdmitMissingIDsAndDoesNotChangeSharedFacts() throws {
        let (book, definition) = try fixture()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let original = try encoder.encode(book)
        let result = try CompositionRuntime.project(definition, in: book, selections: ["main": ["missing"]], selectionContexts: ["main": ["not-in-book"]])
        XCTAssertTrue(result["events"]!.items.isEmpty); XCTAssertTrue(result["detail"]!.items.isEmpty)
        XCTAssertEqual(try encoder.encode(book), original)
    }
}
