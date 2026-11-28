import Foundation
import XCTest
@testable import ReadingCore

final class ReadingReviewPayloadTests: XCTestCase {
    private func layout(_ placement: String = "trailing") -> [String: Any] {
        ["partial": false, "parts": [["partID": "detail", "title": "对象详情", "primitive": "object.detail", "placement": placement]]]
    }
    private func facts(opening: Any, current: Any) -> [String: Any] {
        ["lastOpenedView": ["viewID": "active", "observedLayoutAtOpening": opening, "currentLayout": current,
            "openedSourceScope": "指定范围 · 第 1–4 页", "observationStatusAtOpening": "ready",
            "compositionParts": ["basis": "saved_definition", "parts": [["id": "detail", "sourceID": "selected"]]],
            "boundContent": ["partial": true, "selectionChecks": [["filtersBySelection": true]]]],
         "currentRenderer": "active", "currentObservation": "ready", "currentSourceScope": "指定范围 · 第 2–3 页",
         "savedChanges": [["tool": "knowledge_changes_propose", "applied": true]]]
    }
    private func encoded(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    func testIdenticalCompleteLayoutRemovesOnlyTheRepeatedOpeningCopy() throws {
        let input = facts(opening: layout(), current: layout())
        let result = ReadingTaskCompletionReview.compactFacts(input)
        var expected = input, view = try XCTUnwrap(input["lastOpenedView"] as? [String: Any])
        view.removeValue(forKey: "observedLayoutAtOpening")
        view["observedLayoutAtOpeningSameAsCurrent"] = true; expected["lastOpenedView"] = view
        XCTAssertEqual(try encoded(result), try encoded(expected))
        XCTAssertLessThan(try encoded(result).count, try encoded(input).count)
        XCTAssertNotNil((input["lastOpenedView"] as? [String: Any])?["observedLayoutAtOpening"], "Preparing a review must not mutate its original receipt")
        XCTAssertEqual(result["currentSourceScope"] as? String, "指定范围 · 第 2–3 页", "Equal layout is not equal viewing range or observation time")
        XCTAssertEqual(view["openedSourceScope"] as? String, "指定范围 · 第 1–4 页")
    }
    func testChangedPositionOrPartContentKeepsBothObservations() throws {
        var renamed = layout(); renamed["parts"] = [["partID": "detail", "title": "另一个详情", "primitive": "object.detail", "placement": "trailing"]]
        var hidden = layout(); hidden["parts"] = [] as [[String: Any]]
        for current in [layout("center"), renamed, hidden] {
            let input = facts(opening: layout(), current: current)
            XCTAssertEqual(try encoded(ReadingTaskCompletionReview.compactFacts(input)), try encoded(input))
        }
    }
    func testMatchingPartialSummariesCannotAssertTheFullLayoutsAreEqual() throws {
        for partial in [true, false] {
            var opening = layout(); opening["partial"] = partial
            var current = layout(); current["partial"] = true
            let input = facts(opening: opening, current: current)
            XCTAssertEqual(try encoded(ReadingTaskCompletionReview.compactFacts(input)), try encoded(input))
        }
    }
    func testMissingNullOrUnknownCompletenessIsNotAnEqualityProof() throws {
        var unknown = layout(); unknown.removeValue(forKey: "partial")
        for pair in [(NSNull() as Any, NSNull() as Any), (layout() as Any, NSNull() as Any),
                     (NSNull() as Any, layout() as Any), (unknown as Any, unknown as Any),
                     ([:] as [String: Any], [:] as [String: Any])] {
            let input = facts(opening: pair.0, current: pair.1)
            XCTAssertEqual(try encoded(ReadingTaskCompletionReview.compactFacts(input)), try encoded(input))
        }
        let noView: [String: Any] = ["currentObservation": "pending"]
        XCTAssertEqual(try encoded(ReadingTaskCompletionReview.compactFacts(noView)), try encoded(noView))
        var input = facts(opening: layout(), current: layout()), view = try XCTUnwrap(input["lastOpenedView"] as? [String: Any])
        view.removeValue(forKey: "currentLayout"); input["lastOpenedView"] = view
        XCTAssertEqual(try encoded(ReadingTaskCompletionReview.compactFacts(input)), try encoded(input))
    }
    func testJSONTypeDifferencesAreKeptInsteadOfUsingLooseFoundationEquality() throws {
        var opening = layout(), current = layout()
        opening["selected"] = false; current["selected"] = 0
        let input = facts(opening: opening, current: current)
        XCTAssertEqual(try encoded(ReadingTaskCompletionReview.compactFacts(input)), try encoded(input))
    }
    func testObjectKeyOrderDoesNotCreateASecondLayoutCopy() throws {
        let opening = layout(), data = try encoded(opening)
        let reordered = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result = ReadingTaskCompletionReview.compactFacts(facts(opening: opening, current: reordered))
        let view = try XCTUnwrap(result["lastOpenedView"] as? [String: Any])
        XCTAssertEqual(view["observedLayoutAtOpeningSameAsCurrent"] as? Bool, true)
        XCTAssertEqual(try encoded(try XCTUnwrap(view["currentLayout"] as? [String: Any])), data)
    }
    func testReviewInstructionsKeepHistoricalIdentityAndAllowFurtherComposition() throws {
        let supplied = String(decoding: try encoded(ReadingTaskCompletionReview.compactFacts(facts(opening: layout(), current: layout()))), as: UTF8.self)
        let messages = ReadingTaskCompletionReview.messages(question: "继续完善这个读法", facts: supplied)
        let system = try XCTUnwrap(messages.first?["content"] as? String)
        XCTAssertTrue(system.contains("observedLayoutAtOpeningSameAsCurrent"))
        XCTAssertTrue(system.contains("时间身份仍不同"))
        XCTAssertTrue(system.contains("有变化时仍分别提供"))
        let feedback = ReadingTaskCompletionReview.feedback(["需要可点选的详情"])
        XCTAssertTrue(feedback.contains("按需发现、创建和自由组合"))
    }
}
