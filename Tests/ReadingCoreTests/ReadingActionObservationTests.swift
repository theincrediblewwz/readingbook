import Foundation
import XCTest
@testable import ReadingCore

final class ReadingActionObservationTests: XCTestCase {
    private func book() -> BookProject {
        var value = BookProject(id: "action", title: "研究", originalName: "r.txt", sourceHash: "s", units: [
            .init(id: "u", order: 0, chapter: "已分享", page: 1, text: "阿岚参与初测。"), .init(id: "hidden", order: 1, chapter: "后文", page: 2, text: "后文人物。")])
        PluginEngine.seed(&value)
        value.entities = [.init(id: "a", typeID: "person", name: "阿岚", evidence: [.init(unitID: "u", quote: "阿岚参与初测。")]),
            .init(id: "secret", typeID: "person", name: "后文人物", evidence: [.init(unitID: "hidden", quote: "后文人物。")])]
        return value
    }
    private func json(_ text: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any] }
    private func workspace(_ book: BookProject, status: ReadingWorkspaceObservationStatus = .ready) -> ReadingWorkspaceSnapshot {
        .init(bookID: book.id, sourceHash: book.sourceHash, rendererID: "view", selectedObjectIDs: ["a", "secret"],
            visibleObjects: .init(rendererID: "view", objectIDs: ["a", "secret"]), sourceScopeTitle: "第1页", observationStatus: status,
            presentation: .init(parts: [.init(partID: "people", primitive: .objectList, placement: .leading)]))
    }
    private let receipt = Data(#"{"ok":true,"status":"success","rendererID":"view","objectID":"a"}"#.utf8)
    func testPanelActionKeepsRequestedStateAndFreshRendererObservation() async throws {
        let b = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u"))
        var fresh = workspace(b)
        fresh.presentation = .init(parts: [.init(partID: "original", primitive: .sourceExcerpt, placement: .trailing)])
        let observed = fresh
        let result = Data(#"{"ok":true,"status":"success","rendererID":"view","panelPresentation":{"state":"open","confirmedByRenderer":true}}"#.utf8)
        let host = ReadingHostToolAccess(viewActions: ["panel_present"], performViewAction: { _, _ in result }, readWorkspaceAfterOpening: { _ in observed })
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: b, hostTools: host)
        let row = try json(try await session.execute(name: "panel_present", arguments: ["panelID": "original", "state": "open"], maximumBytes: 8000))
        XCTAssertEqual(row["requestedPanelID"] as? String, "original")
        XCTAssertEqual(row["requestedState"] as? String, "open")
        XCTAssertTrue(String(describing: row["actualView"] ?? "").contains("source.excerpt"))
        XCTAssertFalse(String(describing: row).contains("secret"))
        XCTAssertTrue(session.sourceExcerpts.isEmpty)
        XCTAssertEqual(session.toolCalls, 1)
        let invalid: [[String: Any]] = [["panelID": "original", "state": "toggle"], ["panelID": "original", "state": "open", "objectID": "a"]]
        for args in invalid {
            do { _ = try await session.execute(name: "panel_present", arguments: args, maximumBytes: 8000); XCTFail("Invalid presentation arguments") } catch {}
        }
    }
    func testLegacyOpenCarriesActualLayoutIntoIndependentCompletionFacts() async throws {
        let b = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u")), observed = workspace(b)
        let result = Data(#"{"ok":true,"status":"success","opened":true,"viewID":"view","rendererID":"view","compositionParts":{"parts":[],"partial":false}}"#.utf8)
        let host = ReadingHostToolAccess(viewActions: ["view_select"], performViewAction: { _, _ in result }, readWorkspaceAfterOpening: { _ in observed })
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: b, hostTools: host)
        let opened = try json(try await session.execute(name: "view_select", arguments: ["rendererID": "view"], maximumBytes: 16000))
        XCTAssertNotNil(opened["actualView"])
        let revision = try session.taskCompletionRevision(answerDraft: "已打开组件。")
        XCTAssertNotNil(revision)
        let rawFacts = try await session.taskCompletionFacts()
        let facts = try XCTUnwrap(rawFacts)
        XCTAssertTrue(facts.contains("currentLayout"))
        XCTAssertTrue(facts.contains("view"))
        XCTAssertTrue(session.sourceExcerpts.isEmpty)
    }
    func testChangedPanelAcknowledgementAllowsRecheckingTheSameAnswerDraft() throws {
        let b = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u"))
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: b)
        try session.recordHostReceipt(#"{"ok":true,"opened":true,"viewID":"view","compositionParts":{"parts":[]}}"#, tool: "component_show")
        try session.recordHostReceipt(#"{"status":"busy","rendererID":"view","requestedPanelID":"source","requestedState":"open"}"#, tool: "panel_present")
        let prior = try session.taskCompletionRevision(answerDraft: "原文已打开。")
        try session.recordHostReceipt(#"{"ok":true,"status":"success","rendererID":"view","requestedPanelID":"source","requestedState":"open","panelPresentation":{"state":"open","confirmedByRenderer":true}}"#, tool: "panel_present")
        let repaired = try session.taskCompletionRevision(answerDraft: "原文已打开。")
        XCTAssertNotEqual(prior, repaired)
        XCTAssertEqual(repaired, try session.taskCompletionRevision(answerDraft: "原文已打开。"))
    }
    func testLocalObservationAvoidsAnotherModelCallAndFiltersUnsharedObjects() async throws {
        let b = book(), value = workspace(b), result = receipt
        let host = ReadingHostToolAccess(viewActions: ["view_focus"], performViewAction: { _, _ in result }, readWorkspaceAfterOpening: { route in
            XCTAssertEqual(route, "view"); return value
        })
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u"))
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: b, hostTools: host)
        let text = try await session.execute(name: "view_focus", arguments: ["objectID": "a"], maximumBytes: 8000)
        let actual = try XCTUnwrap(try json(text)["actualView"] as? [String: Any])
        XCTAssertEqual(actual["selectionMatchesRequest"] as? Bool, true)
        XCTAssertEqual(actual["selectedObjectIDs"] as? [String], ["a"])
        XCTAssertFalse(text.contains("secret")); XCTAssertFalse(text.contains("后文人物"))
        XCTAssertTrue(text.contains("阿岚")); XCTAssertFalse(text.contains("阿岚参与初测。"))
        XCTAssertNil(actual["mapViewports"]); XCTAssertEqual(actual["mapVisibilityIncluded"] as? Bool, false)
        XCTAssertEqual(session.toolCalls, 1); XCTAssertTrue(session.sourceExcerpts.isEmpty)
        let closing = try XCTUnwrap(session.closingHostReceiptSummaries().last?["actualView"] as? [String: Any])
        XCTAssertEqual(closing["selectedObjectIDs"] as? [String], ["a"])
        XCTAssertTrue(String(describing: closing).contains("actual_renderer_selection_and_layout"))
    }
    func testPendingOrOtherBookDoesNotBorrowTheOldReadyLayout() async throws {
        let b = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u")), result = receipt
        for wrongBook in [false, true] {
            var candidate = workspace(b, status: .pending); if wrongBook { candidate.bookID = "different"; candidate.observationStatus = .ready }
            let next = candidate
            let host = ReadingHostToolAccess(viewActions: ["view_focus"], performViewAction: { _, _ in result }, readWorkspaceAfterOpening: { _ in next })
            var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: b, workspace: workspace(b), hostTools: host)
            let text = try await session.execute(name: "view_focus", arguments: ["objectID": "a"], maximumBytes: 8000)
            let actual = try XCTUnwrap(try json(text)["actualView"] as? [String: Any])
            XCTAssertEqual(actual["status"] as? String, wrongBook ? "unsupported" : "pending")
            XCTAssertNil(actual["displayContext"])
            if wrongBook { XCTAssertNil(session.workspace); XCTAssertNil(actual["selectedObjectIDs"]) }
        }
    }
    func testBudgetTrimsWholeLayoutRowsAndDoesNotInventVisibility() async throws {
        let b = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u")), result = receipt
        var candidate = workspace(b); candidate.presentation = .init(parts: (0..<12).map { .init(partID: String(repeating: "p", count: 110)+String($0), primitive: .objectList, placement: .leading) }); let next = candidate
        let host = ReadingHostToolAccess(viewActions: ["view_focus"], performViewAction: { _, _ in result }, readWorkspaceAfterOpening: { _ in next })
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: b, hostTools: host)
        let text = try await session.execute(name: "view_focus", arguments: ["objectID": "a"], maximumBytes: 1200)
        XCTAssertLessThanOrEqual(text.utf8.count, 1200)
        let actual = try XCTUnwrap(try json(text)["actualView"] as? [String: Any])
        XCTAssertEqual(actual["selectionMatchesRequest"] as? Bool, true)
        XCTAssertEqual(((actual["displayContext"] as? [String: Any])?["layout"] as? [String: Any])?["partial"] as? Bool, true)
    }
    func testFailedActionAndInvalidTargetsNeverPollOrOperateAgain() async throws {
        let b = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u"))
        let host = ReadingHostToolAccess(viewActions: ["view_focus"], performViewAction: { _, _ in Data(#"{"ok":false,"status":"unsupported"}"#.utf8) }, readWorkspaceAfterOpening: { _ in XCTFail("Failed action cannot attach a success observation"); return nil })
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: b, hostTools: host)
        let failed = try json(try await session.execute(name: "view_focus", arguments: ["objectID": "a"], maximumBytes: 8000))
        XCTAssertNil(failed["actualView"])
        do { _ = try await session.execute(name: "view_focus", arguments: ["objectID": "secret"], maximumBytes: 8000); XCTFail("Unshared") } catch {}
        do { _ = try await session.execute(name: "view_focus", arguments: ["objectID": "a", "documentID": "a"], maximumBytes: 8000); XCTFail("Ambiguous") } catch {}
    }
}
