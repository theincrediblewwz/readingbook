import Foundation
import XCTest
@testable import ReadingCore

final class ReadingProposalShapeTests: XCTestCase {
    private func data(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }
    func testSingleStringifiedBatchKeepsTheBusinessEnvelopeAndRepairPaths() throws {
        let tool = "knowledge_changes_propose"
        let encoded = #"{"knowledge":{"events":[],"misplaced":[]}}"#
        let validObject = ReadingProposalShape.unwrapBatch(name: tool, arguments: ["batch": encoded])
        let failure = try failure(validObject, tool: tool)
        XCTAssertEqual(failure.issues.first?["path"], "/batch/knowledge/misplaced")
        let draft = ReadingToolDraft(tool: tool, arguments: try data(validObject))
        let fixed = try draft.applying(["draftID": draft.id, "edits": [["operation": "remove", "path": "/batch/knowledge/misplaced"]]])
        XCTAssertNotNil(try ReadingProposalTools.decode(name: tool, arguments: data(fixed)).knowledge)
        let malformed = ReadingProposalShape.unwrapBatch(name: tool, arguments: ["batch": "{"])
        do {
            try ReadingProposalShape.validateReferences(name: tool, data: data(malformed))
            XCTFail("An invalid string is not a JSON object")
        } catch let error as ReadingToolArgumentError {
            XCTAssertEqual(error.issues.first?["path"] as? String, "/batch")
        }
        XCTAssertEqual(ReadingProposalShape.unwrapBatch(name: tool, arguments: ["batch": encoded, "extra": true])["batch"] as? String, encoded)
    }
    private func failure(_ value: [String: Any], tool: String) throws -> ReadingProposalShapeError {
        do { _ = try ReadingProposalTools.decode(name: tool, arguments: data(value)); XCTFail("Unknown fields must not disappear") }
        catch let error as ReadingProposalShapeError { return error }
        throw ReadingError.invalid("Expected shape feedback")
    }
    func testMisgroupedFactsReturnExactPathsAndAnUnambiguousWholeGroupMove() throws {
        let payload: [String: Any] = ["batch": ["bookScheme": ["types": [], "newTypeIDs": ["person"],
            "entities": [], "newEntityIDs": [], "anchors": []]]]
        let error = try failure(payload, tool: "book_scheme_propose")
        XCTAssertEqual(error.issues.map { $0["path"]! }, ["/batch/bookScheme/anchors", "/batch/bookScheme/entities", "/batch/bookScheme/newEntityIDs", "/batch/bookScheme/newTypeIDs"])
        XCTAssertTrue(error.issues.allSatisfy { $0["belongsTo"]?.hasPrefix("/batch/knowledge/") == true })
        XCTAssertEqual(error.groupMoves, [["from": "/batch/bookScheme", "path": "/batch/knowledge", "targetTool": "knowledge_changes_propose"]])
        XCTAssertTrue(error.localizedDescription.contains("没有忽略"))
    }
    func testFlatBatchAndMisplacedDateQuoteCanBeRepairedTogether() throws {
        let row: [String: Any] = ["eventID": "crossing", "kind": "event", "assertion": "explicit", "explanation": "",
            "sourceAnchorIDs": ["event"], "inferredDate": ["sourceAnchorIDs": ["date", "event"], "sourceText": "次日",
                "extent": ["calendar": "甲历", "precision": "day", "uncertainty": "approximate", "kind": "point",
                    "assertion": "inferred", "explanation": "前文纪日后次日渡江。", "start": ["year": 3, "month": 9, "day": 2]]]]
        let payload: [String: Any] = ["batch": ["eventMetadata": [row]]]
        let tool = "knowledge_changes_propose"
        let error = try failure(payload, tool: tool)
        let leaf = "/batch/eventMetadata/0/inferredDate/"
        XCTAssertEqual(error.issues.map { $0["path"]! }, ["/batch/eventMetadata", leaf + "sourceText"])
        XCTAssertEqual(error.issues.map { $0["belongsTo"]! }, ["/batch/knowledge/eventMetadata", leaf + "extent/sourceText"])
        let draft = ReadingToolDraft(tool: tool, arguments: try data(payload))
        let repaired = try draft.applying(["draftID": draft.id, "edits": error.suggestedEdits])
        let fact = try XCTUnwrap(ReadingProposalTools.decode(name: tool, arguments: data(repaired)).knowledge?.eventMetadata?.first)
        XCTAssertEqual(fact.eventID, "crossing")
        XCTAssertEqual(fact.sourceAnchorIDs, ["event"])
        XCTAssertEqual(fact.inferredDate?.sourceAnchorIDs, ["date", "event"])
        XCTAssertEqual(fact.inferredDate?.extent.sourceText, "次日")
    }
    func testNestedDateAnchorsCanBeMovedWithoutDiscardingTheirValues() throws {
        let tool = "knowledge_changes_propose"
        let path = "/batch/knowledge/eventMetadata/0/"
        let first: [String: Any] = ["sourceAnchorIDs": ["story"], "extent": ["sourceAnchorIDs": ["story"]],
            "inferredDate": ["extent": ["sourceAnchorIDs": ["date", "story"]]]]
        let different: [String: Any] = ["sourceAnchorIDs": ["a"], "extent": ["sourceAnchorIDs": ["b"]]]
        let payload: [String: Any] = ["batch": ["knowledge": ["eventMetadata": [first, different]]]]
        let error = try failure(payload, tool: tool)
        XCTAssertEqual(error.issues.first?["belongsTo"], path + "sourceAnchorIDs")
        XCTAssertEqual(error.suggestedEdits.map { $0["operation"] as? String }, ["remove", "move"])
        let draft = ReadingToolDraft(tool: tool, arguments: try data(payload))
        let fixed = try draft.applying(["draftID": draft.id, "edits": error.suggestedEdits])
        let rows = ((fixed["batch"] as? [String: Any])?["knowledge"] as? [String: Any])?["eventMetadata"] as? [[String: Any]]
        let row = try XCTUnwrap(rows?.first)
        XCTAssertEqual(row["sourceAnchorIDs"] as? [String], ["story"])
        XCTAssertEqual((row["inferredDate"] as? [String: Any])?["sourceAnchorIDs"] as? [String], ["date", "story"])
        XCTAssertEqual(error.issues.last?["belongsTo"], "/batch/knowledge/eventMetadata/1/sourceAnchorIDs")
        XCTAssertEqual((rows?.last?["extent"] as? [String: Any])?["sourceAnchorIDs"] as? [String], ["b"])
    }

    func testDateFieldPlacementDeduplicatesAndMovesSourceOrderWithoutChangingEventData() throws {
        let name = "knowledge_changes_propose"
        let dated: [String: Any] = ["eventID": "planned", "kind": "约期", "assertion": "explicit", "explanation": "安排",
            "sourceAnchorIDs": ["a"], "sourceText": "初五", "precision": "day",
            "extent": ["calendar": "景和", "start": ["year": 2, "month": 8, "day": 5], "precision": "day", "kind": "point", "uncertainty": "exact"]]
        let ordered: [String: Any] = ["eventID": "departure", "kind": "point", "assertion": "unknown", "explanation": "仅知先后",
            "sourceAnchorIDs": ["b"], "precision": "narrative", "uncertainty": "unknown", "sourceText": "", "sourceSpan": ["startAnchorID": "b"]]
        let payload: [String: Any] = ["batch": ["knowledge": ["eventMetadata": [dated, ordered]]]]
        let feedback = try failure(payload, tool: name)
        XCTAssertEqual(feedback.automaticDateFieldCount, 6)
        XCTAssertEqual(feedback.suggestedEdits.first?["operation"] as? String, "remove")
        let normalized = ReadingProposalShape.normalizeEventDateFields(name: name, arguments: payload)
        XCTAssertEqual(normalized.count, 6)
        let knowledge = (normalized.arguments["batch"] as? [String: Any])?["knowledge"] as? [String: Any]
        let rows = try XCTUnwrap(knowledge?["eventMetadata"] as? [[String: Any]])
        let first = try XCTUnwrap(rows[0]["extent"] as? [String: Any])
        let second = try XCTUnwrap(rows[1]["extent"] as? [String: Any])
        XCTAssertEqual(first["sourceText"] as? String, "初五")
        XCTAssertEqual(first["start"] as? [String: Int], ["year": 2, "month": 8, "day": 5])
        XCTAssertEqual(rows[0]["kind"] as? String, "约期")
        XCTAssertEqual(rows[1]["sourceAnchorIDs"] as? [String], ["b"])
        XCTAssertEqual(second["sourceSpan"] as? [String: String], ["startAnchorID": "b"])
        XCTAssertNil(second["calendar"])
        XCTAssertNil(rows[0]["precision"])
        XCTAssertEqual(ReadingProposalShape.normalizeEventDateFields(name: name, arguments: normalized.arguments).count, 0)
    }

    func testConflictingDateFieldsKeepBothValuesAndExplainWhereTheModelMustDecide() throws {
        let name = "knowledge_changes_propose"
        let wire: [String: Any] = ["eventMetadata": [["eventID": "return", "precision": "year", "sourceText": "景和二年",
            "extent": ["precision": "month", "calendar": "景和", "start": ["year": 2, "month": 8]]]]]
        let feedback = try failure(wire, tool: name)
        XCTAssertEqual(feedback.issues.first?["belongsTo"], "/eventMetadata/0/extent/precision")
        XCTAssertEqual(feedback.suggestedEdits.first?["path"] as? String, "/eventMetadata/0/extent/sourceText")
        let normalized = ReadingProposalShape.normalizeEventDateFields(name: name, arguments: wire)
        XCTAssertEqual(normalized.count, 0)
        XCTAssertEqual(try data(normalized.arguments), try data(wire))
    }

    func testMisplacedInferenceFieldsGetOneRepairEvenWhenExtentIsMissing() throws {
        let name = "knowledge_changes_propose"
        let row: [String: Any] = ["eventID": "arrival", "kind": "event", "sourceAnchorIDs": ["event"],
            "assertion": "explicit", "explanation": "", "inferredDate": ["sourceAnchorIDs": ["date", "event"],
                "sourceText": "至期", "calendar": "景明", "start": ["year": 2, "month": 8], "precision": "month",
                "kind": "point", "assertion": "inferred", "uncertainty": "approximate", "explanation": "依約期推知。"]]
        let payload: [String: Any] = ["batch": ["knowledge": ["eventMetadata": [row]]]]
        let error = try failure(payload, tool: name)
        XCTAssertEqual(error.suggestedEdits.first?["path"] as? String, "/batch/knowledge/eventMetadata/0/inferredDate/extent")
        let draft = ReadingToolDraft(tool: name, arguments: try data(payload))
        let repaired = try draft.applying(["draftID": draft.id, "edits": error.suggestedEdits])
        let fact = try XCTUnwrap(ReadingProposalTools.decode(name: name, arguments: data(repaired)).knowledge?.eventMetadata?.first)
        XCTAssertEqual(fact.sourceAnchorIDs, ["event"])
        XCTAssertEqual(fact.inferredDate?.sourceAnchorIDs, ["date", "event"])
        XCTAssertEqual(fact.inferredDate?.extent.start, .init(year: 2, month: 8))
        XCTAssertEqual(fact.inferredDate?.extent.sourceText, "至期")
    }

    func testAllBusinessGroupsAndAtomicCompanionsRejectUnknownFields() throws {
        for (group, tool) in [("knowledge", "knowledge_changes_propose"), ("graph", "graph_changes_propose"),
                              ("documents", "document_changes_propose"), ("bookScheme", "book_scheme_propose")] {
            let direct = try failure(["unexpected": true], tool: tool)
            XCTAssertEqual(direct.issues.first?["path"], "/unexpected")
            let wrapped = try failure(["batch": [group: ["unexpected": true]]], tool: tool)
            XCTAssertEqual(wrapped.issues.first?["path"], "/batch/" + group + "/unexpected")
            var groups: [String: Any] = ["knowledge": [:]]
            groups[group] = ["unexpected": true]
            let companion = try failure(["batch": groups], tool: "knowledge_changes_propose")
            XCTAssertEqual(companion.issues.first?["path"], "/batch/" + group + "/unexpected")
        }
    }
    func testNestedUnknownFieldsDoNotDisappearButDeclaredFlexibleMapsRemainOpen() throws {
        let unknown = try failure(["batch": ["knowledge": ["eventMetadata": [["extent": ["dateGuess": "tomorrow"]]]]]], tool: "knowledge_changes_propose")
        XCTAssertEqual(unknown.issues.first?["path"], "/batch/knowledge/eventMetadata/0/extent/dateGuess")
        let evidence = try failure(["batch": ["documents": ["create": [["evidence": [["a/b~key": true]]]]]]], tool: "document_changes_propose")
        XCTAssertEqual(evidence.issues.first?["path"], "/batch/documents/create/0/evidence/0/a~1b~0key")
        let properties = ["future-field": "reader defined", "name/with~escape": "kept"]
        let raw: [String: Any] = ["batch": ["knowledge": ["newEntityIDs": ["new"], "entities": [["id": "new", "typeID": "person", "name": "name", "summary": "", "aliases": [], "properties": properties, "evidence": [["unitID": "u1", "quote": "text"]]]]],
            "bookScheme": ["views": [["id": "view", "title": "view", "kind": "map", "configuration": properties]]]]]
        let decoded = try ReadingProposalTools.decode(name: "knowledge_changes_propose", arguments: data(raw))
        XCTAssertEqual(decoded.knowledge?.entities?.first?.properties, properties)
        XCTAssertEqual(decoded.bookScheme?.views?.first?.configuration, properties)
    }
    func testFeedbackIsBoundedAndDoesNotRecommendOverwritingAnExistingGroup() throws {
        let raw: [String: Any] = ["batch": ["knowledge": [:], "bookScheme": ["entities": [], "newEntityIDs": []]]]
        let error = try failure(raw, tool: "book_scheme_propose")
        XCTAssertTrue(error.groupMoves.isEmpty)
        let many = Dictionary(uniqueKeysWithValues: (0..<100).map { ("unrecognized-\($0)", true) })
        let bounded = try failure(["batch": ["knowledge": many]], tool: "knowledge_changes_propose")
        XCTAssertEqual(bounded.issues.count, 24)
    }
}
