import Foundation
import XCTest
@testable import ReadingCore

final class CompositionPanelTargetTests: XCTestCase {
    private func fixture() -> CompositionDefinition {
        .init(sources: [.init(id: "all", collection: .objects)], parts: [
            .init(id: "map", primitive: .map, sourceID: "all"),
            .init(id: "summary", primitive: .objectDetail, sourceID: "all"),
            .init(id: "excerpt", primitive: .sourceExcerpt, sourceID: "all"),
            .init(id: "note", primitive: .markdown, sourceID: "all"),
            .init(id: "list", primitive: .objectList, sourceID: "all")], layout: [
            .init(id: "root", kind: .overlay, children: ["background", "right", "people"]),
            .init(id: "background", kind: .part, partID: "map"),
            .init(id: "right", kind: .tabs, children: ["intro", "nested"]),
            .init(id: "intro", kind: .part, partID: "summary"),
            .init(id: "nested", kind: .tabs, children: ["source", "notebook"]),
            .init(id: "source", kind: .part, partID: "excerpt"),
            .init(id: "notebook", kind: .part, partID: "note"),
            .init(id: "people", kind: .part, partID: "list")], rootID: "root")
    }
    func testNestedTabOpenMakesTheRequestedContentReachableWithoutChangingDefinition() throws {
        let definition = fixture(), encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let original = try encoder.encode(definition)
        XCTAssertEqual(definition.visibleParts(inLayout: "right").map(\.id), ["summary"])
        let plan = try CompositionPanelTarget.resolve("excerpt", in: definition)
        var tabs = ["unrelated": "existing"]
        tabs.merge(plan.tabSelections) { _, new in new }
        XCTAssertEqual(plan.layoutID, "source"); XCTAssertEqual(plan.ownerID, "right")
        XCTAssertEqual(definition.visibleParts(inLayout: "right", selectedTabs: tabs).map(\.id), ["excerpt"])
        XCTAssertTrue(plan.isSelected(in: tabs, definition: definition))
        XCTAssertEqual(tabs["unrelated"], "existing")
        XCTAssertEqual(try encoder.encode(definition), original)
    }
    func testLayoutAndPartTargetsResolveToTheSamePanel() throws {
        let d = fixture(), a = try CompositionPanelTarget.resolve("note", in: d), b = try CompositionPanelTarget.resolve("notebook", in: d)
        XCTAssertEqual(a.layoutID, b.layoutID); XCTAssertEqual(a.ownerID, b.ownerID)
        XCTAssertEqual(a.path, ["root", "right", "nested", "notebook"])
        XCTAssertEqual(a.partIDs, ["note"])
        XCTAssertFalse(a.isSelected(in: ["right": "intro"], definition: d))
    }
    func testOpeningATabContainerDoesNotChooseADifferentInnerTab() throws {
        let d = fixture(), p = try CompositionPanelTarget.resolve("nested", in: d)
        var tabs = ["nested": "notebook"]
        tabs.merge(p.tabSelections) { _, new in new }
        XCTAssertEqual(definitionVisible(d, tabs), ["note"])
        XCTAssertEqual(p.tabSelections, ["right": "nested"])
    }
    private func definitionVisible(_ d: CompositionDefinition, _ tabs: [String: String]) -> [String] {
        d.visibleParts(inLayout: "right", selectedTabs: tabs).map(\.id)
    }
    func testUnknownOrUnreachableIDsDoNotNavigate() throws {
        var d = fixture(); d.layout.append(.init(id: "orphan", kind: .part, partID: "note"))
        XCTAssertThrowsError(try CompositionPanelTarget.resolve("unknown", in: d))
        XCTAssertThrowsError(try CompositionPanelTarget.resolve("orphan", in: d))
        XCTAssertNoThrow(try CompositionPanelTarget.resolve("note", in: d))
    }
    func testAmbiguousPartRequiresAUniqueLayoutTarget() throws {
        var d = fixture(); d.layout.append(.init(id: "copy", kind: .part, partID: "note")); d.layout[0].children.append("copy")
        XCTAssertThrowsError(try CompositionPanelTarget.resolve("note", in: d))
        XCTAssertEqual(try CompositionPanelTarget.resolve("copy", in: d).layoutID, "copy")
    }
    func testOnlyExplicitPresentationArgumentsAreAccepted() throws {
        for state in ["open", "collapse", "close"] {
            let (id, decoded) = try CompositionPanelTarget.request(["panelID": "source", "state": state])
            XCTAssertEqual(id, "source"); XCTAssertEqual(decoded.rawValue, state)
        }
        let invalid: [[String: Any]] = [[:], ["panelID": "source"], ["panelID": "", "state": "open"],
                ["panelID": "source", "state": "toggle"], ["panelID": "source", "state": "open", "objectID": "a"],
                ["panelID": 42, "state": "open"]]
        for bad in invalid {
            XCTAssertThrowsError(try CompositionPanelTarget.request(bad))
        }
    }
    func testDisplayPartsAndLayoutIDsGiveActionableSelectionFeedback() throws {
        let d = fixture()
        for target in ["excerpt", "note", "summary", "source"] {
            do { _ = try CompositionFocusTarget.resolve(objectID: "a", partID: target, definition: d, projections: [:]); XCTFail("Display target is not a selector") }
            catch { XCTAssertTrue(error.localizedDescription.contains("panel_present")); XCTAssertTrue(error.localizedDescription.contains(target)) }
        }
    }
    func testReviewKeepsLatestConfirmedStateAndOtherUnresolvedTargets() {
        let receipts: [[String: Any]] = [
            ["tool": "panel_present", "requestedPanelID": "excerpt", "requestedState": "open", "status": "unsupported"],
            ["tool": "panel_present", "requestedPanelID": "note", "requestedState": "open", "status": "busy"],
            ["tool": "panel_present", "requestedPanelID": "excerpt", "requestedState": "open", "status": "success", "rendererID": "v", "panelPresentation": ["confirmedByRenderer": true, "state": "open"]],
            ["tool": "panel_present", "requestedPanelID": "foreign", "requestedState": "open", "status": "success", "rendererID": "another"]]
        let rows = ReadingTaskCompletionReview.panelActions(receipts, rendererID: "v")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first?["status"] as? String, "busy")
        XCTAssertEqual(rows.last?["status"] as? String, "success")
        XCTAssertEqual((rows.last?["rendererConfirmation"] as? [String: Any])?["confirmedByRenderer"] as? Bool, true)
    }
}
