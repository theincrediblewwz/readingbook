import Foundation
import XCTest
@testable import ReadingCore

final class ReadingQueryIdentityTests: XCTestCase {
    private func fixture() -> BookProject {
        var book = BookProject(title: "旅途", originalName: "journey.txt", sourceHash: "query-identities", units: [
            .init(id: "now", order: 0, chapter: "渡河", page: 1, text: "林青在清溪渡带领商队渡河。"),
            .init(id: "later", order: 1, chapter: "后文", page: 2, text: "隐秘队伍在山城会面。")])
        PluginEngine.seed(&book)
        let evidence = [Evidence(unitID: "now", quote: book.units[0].text)]
        book.entities = [.init(id: "traveler", typeID: "person", name: "林青", evidence: evidence),
            .init(id: "ferry", typeID: "place", name: "清溪渡", evidence: evidence)]
        book.events = [.init(id: "crossing", name: "商队渡河", participantIDs: ["traveler"], evidence: evidence),
            .init(id: "secret", name: "不可披露的事件", evidence: [.init(unitID: "later", quote: book.units[1].text)])]
        return book
    }
    private func session(_ book: BookProject, host: ReadingHostToolAccess? = nil) throws -> ReadingQuerySession {
        .init(snapshot: try .freeze(scope: .page, in: book, context: .init(unitID: "now")), history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
    }
    private func json(_ text: String) throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) }

    func testUnknownEventFilterCannotSilentlyReturnAllEvents() async throws {
        var query = try session(fixture())
        for id in ["crossing", "secret", "missing"] {
            do {
                _ = try await query.execute(name: "events_query", arguments: ["eventID": id, "limit": 5], maximumBytes: 8_000)
                XCTFail("Unsupported filters must not be ignored")
            } catch let error as ReadingToolArgumentError {
                let issue = try XCTUnwrap(error.issues.first)
                XCTAssertEqual(issue["kind"] as? String, "unknown_query_argument")
                XCTAssertEqual(issue["path"] as? String, "/eventID")
                XCTAssertEqual(issue["pathBase"] as? String, "tool_arguments")
                XCTAssertTrue((issue["reason"] as? String)?.contains("object_get") == true)
                XCTAssertFalse(String(describing: issue).contains("不可披露"))
            }
        }
        XCTAssertTrue(query.sourceExcerpts.isEmpty)
        let all = try json(await query.execute(name: "events_query", arguments: ["limit": 5], maximumBytes: 8_000))
        XCTAssertEqual(all["total"] as? Int, 1, "An explicit unfiltered directory is still allowed")
        let detail = try json(await query.execute(name: "object_get", arguments: ["id": "crossing"], maximumBytes: 8_000))
        XCTAssertEqual((detail["object"] as? [String: Any])?["name"] as? String, "商队渡河")
    }
    func testEventFilterContractMatchesAdvertisedFieldsAndEscapesUnknownPaths() async throws {
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: fixture(), context: .init(unitID: "now"))
        let tools = ReadingQueryToolCatalog.schemas(snapshot: snapshot, host: nil, proposals: nil)
        let function = try XCTUnwrap(tools.compactMap { $0["function"] as? [String: Any] }.first { $0["name"] as? String == "events_query" })
        let parameters = try XCTUnwrap(function["parameters"] as? [String: Any])
        let properties = try XCTUnwrap(parameters["properties"] as? [String: Any])
        var query = try session(fixture())
        do {
            _ = try await query.execute(name: "events_query", arguments: ["event/ID~": "crossing", "typo": true], maximumBytes: 8_000)
            XCTFail("Every unsupported filter should be reported")
        } catch let error as ReadingToolArgumentError {
            XCTAssertEqual(error.issues.compactMap { $0["path"] as? String }, ["/event~1ID~0", "/typo"])
            XCTAssertEqual(error.issues.first?["allowedFields"] as? [String], properties.keys.sorted())
        }
        let valid = try json(await query.execute(name: "events_query", arguments: ["entityID": "traveler", "offset": 0, "limit": 5, "includeEvidence": true], maximumBytes: 8_000))
        XCTAssertEqual(valid["total"] as? Int, 1)
    }
    func testReadArgumentFeedbackDoesNotOfferANonexistentDraftRepair() async throws {
        var requests = 0
        _ = try await ReadingAnswerEngine.run(question: "读取已保存事件crossing的详情。", project: fixture(),
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "now"), scope: .page, history: [], memory: nil, memoryEnabled: false,
            documentIDs: [], loader: nil, operationLimit: 128_000, remainingRequests: 3, preferences: .init(interaction: .functional)) { messages, _, _, _ in
            requests += 1
            if requests == 1 {
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: "bad-filter", type: "function", function: .init(name: "events_query", arguments: #"{"eventID":"crossing"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            if requests == 2 {
                let receipt = try self.json(try XCTUnwrap(messages.last?["content"] as? String))
                XCTAssertEqual(receipt["ok"] as? Bool, false)
                XCTAssertNil(receipt["repair"])
                XCTAssertFalse((receipt["repairRule"] as? String ?? "").contains("tool_draft_repair"))
                XCTAssertEqual((receipt["argumentIssues"] as? [[String: Any]])?.first?["path"] as? String, "/eventID")
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: "correct-detail", type: "function", function: .init(name: "object_get", arguments: #"{"id":"crossing"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            return .init(message: .init(role: "assistant", content: "林青在清溪渡带领商队渡河。[unit:now]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
        }
        XCTAssertEqual(requests, 3)
    }

    func testEventInEntitySlotReturnsAnActionablePathInsteadOfAnEmptyCensus() async throws {
        var query = try session(fixture())
        do {
            _ = try await query.execute(name: "events_query", arguments: ["entityID": "crossing"], maximumBytes: 8_000)
            XCTFail("A kind error must not masquerade as zero related events")
        } catch let error as ReadingToolArgumentError {
            let issue = try XCTUnwrap(error.issues.first)
            XCTAssertEqual(issue["path"] as? String, "/entityID")
            XCTAssertEqual(issue["actualKind"] as? String, "event")
            XCTAssertTrue((issue["reason"] as? String)?.contains("parentEventID") == true)
        }
        let valid = try json(await query.execute(name: "events_query", arguments: ["entityID": "traveler"], maximumBytes: 8_000))
        XCTAssertEqual(valid["total"] as? Int, 1)
        let noChildren = try json(await query.execute(name: "events_query", arguments: ["parentEventID": "crossing"], maximumBytes: 8_000))
        XCTAssertEqual(noChildren["total"] as? Int, 0)
        XCTAssertNotNil(noChildren["queryFeedback"])
    }
    func testHiddenAndMissingIDsHaveTheSameFeedbackWithoutLeakingKindOrName() async throws {
        var query = try session(fixture())
        var feedback = [[String: String]]()
        for id in ["secret", "not-saved"] {
            let result = try json(await query.execute(name: "events_query", arguments: ["entityID": id], maximumBytes: 8_000))
            XCTAssertEqual(result["total"] as? Int, 0)
            let row = try XCTUnwrap(result["queryFeedback"] as? [String: Any])
            XCTAssertNil(row["actualKind"])
            XCTAssertFalse(String(describing: result).contains("不可披露"))
            feedback.append(row.compactMapValues { $0 as? String })
        }
        XCTAssertEqual(feedback.first, feedback.last)
    }
    func testEveryIndependentFilterErrorIsReportedTogetherAndHistoryChecksKind() async throws {
        var query = try session(fixture())
        do { _ = try await query.execute(name: "events_query", arguments: ["entityID": 3, "placeID": "crossing", "parentEventID": "traveler"], maximumBytes: 8_000); XCTFail("Invalid filters") }
        catch let error as ReadingToolArgumentError {
            XCTAssertEqual(error.issues.compactMap { $0["path"] as? String }, ["/entityID", "/placeID", "/parentEventID"])
        }
        do { _ = try await query.execute(name: "entity_history_get", arguments: ["entityID": "crossing"], maximumBytes: 8_000); XCTFail("Events are not entities") }
        catch let error as ReadingToolArgumentError { XCTAssertEqual(error.issues.first?["actualKind"] as? String, "event") }
    }
    func testRepeatedEmptyReadsKeepExecutingAndDoNotPoisonChangedFiltersOrNewData() async throws {
        var book = fixture(), query = try session(book)
        for (index, limit) in [1, 20].enumerated() {
            let row = try json(await query.execute(name: "relations_list", arguments: ["objectID": "traveler", "limit": limit], maximumBytes: 8_000))
            let feedback = try XCTUnwrap(row["queryFeedback"] as? [String: Any])
            XCTAssertEqual(feedback["sameEmptyQueryCount"] as? Int, index + 1)
            XCTAssertEqual(feedback["retryBlocked"] as? Bool, false)
        }
        let other = try json(await query.execute(name: "relations_list", arguments: ["objectID": "ferry"], maximumBytes: 8_000))
        XCTAssertEqual((other["queryFeedback"] as? [String: Any])?["sameEmptyQueryCount"] as? Int, 1)
        book.relations = [.init(id: "arrive", fromID: "traveler", toID: "ferry", label: "到达", evidence: [Evidence(unitID: "now", quote: book.units[0].text)])]
        query.project = book // Deliberately retain the old empty diagnostic state.
        let updated = try json(await query.execute(name: "relations_list", arguments: ["objectID": "traveler"], maximumBytes: 8_000))
        XCTAssertEqual(updated["total"] as? Int, 1)
        XCTAssertNil(updated["queryFeedback"], "An empty feedback entry must never serve as a negative cache")
    }
    func testSmallReceiptsRemainBoundedAndFeedbackDoesNotGrantSources() async throws {
        var query = try session(fixture())
        for cap in [700, 1_000, 8_000] {
            let text = try await query.execute(name: "objects_search", arguments: ["query": "不存在"], maximumBytes: cap)
            XCTAssertLessThanOrEqual(text.utf8.count, cap)
            XCTAssertEqual(try json(text)["total"] as? Int, 0)
        }
        XCTAssertTrue(query.sourceExcerpts.isEmpty)
        XCTAssertEqual(query.snapshot.unitIDs, ["now"])
    }
    func testCategoryNameSearchSuggestsKeepingTheTypeFilterAndDroppingOnlyTheText() async throws {
        var query = try session(fixture())
        let empty = try json(await query.execute(name: "objects_search", arguments: ["query": "人物", "typeIDs": ["person"]], maximumBytes: 8_000))
        let feedback = try XCTUnwrap(empty["queryFeedback"] as? [String: Any])
        XCTAssertTrue((feedback["nextStep"] as? String)?.contains("可保留typeIDs") == true)
        let category = try json(await query.execute(name: "objects_search", arguments: ["typeIDs": ["person"]], maximumBytes: 8_000))
        XCTAssertEqual(category["total"] as? Int, 1)
        XCTAssertEqual((category["items"] as? [[String: Any]])?.first?["id"] as? String, "traveler")
    }
    func testImpossibleBindingsReportAllPathsWithoutChoosingTheReadersIntent() throws {
        let sources: [CompositionDataSource] = [.init(id: "a", collection: .events, relation: .participants),
            .init(id: "b", collection: .documents, relation: .events), .init(id: "c", collection: .objects, relation: .documents),
            .init(id: "d", collection: .evidence, relation: .selected), .init(id: "e", collection: .objects, relation: .events)]
        let value = CompositionDefinition(sources: sources, parts: [], layout: [], rootID: "root")
        let issues = ReadingQueryFeedback.emptyBindings(value)
        XCTAssertEqual(issues.compactMap { $0["path"] as? String }, ["/composition/sources/0/relation", "/composition/sources/1/relation", "/composition/sources/2/relation"])
        let options = try XCTUnwrap(issues.first?["repairOptions"] as? [[String: String]])
        XCTAssertEqual(options.compactMap { $0["path"] }, ["/composition/sources/0/relation", "/composition/sources/0/collection"])
        XCTAssertFalse(options.contains { $0["value"] != nil }, "Only the model knows which direction the reader wanted")
        XCTAssertEqual(ReadingQueryFeedback.emptyBindings(value, pathBase: "saved_composition").first?["path"] as? String, "/sources/0/relation")
    }
    func testRealProjectionDirectionsAndLocalDraftRepairKeepFactsAndHostAtomic() async throws {
        let book = fixture()
        var definition = CompositionDefinition(sources: [.init(id: "related", collection: .events, scope: .book, relation: .participants)],
            parts: [.init(id: "list", primitive: .objectList, sourceID: "related")],
            layout: [.init(id: "root", kind: .part, partID: "list")], rootID: "root")
        // Old declarations remain readable and really are empty in either direction.
        for selected in ["traveler", "crossing"] {
            XCTAssertTrue(try CompositionRuntime.project(definition, in: book, selections: ["main": [selected]])["related"]!.items.isEmpty)
        }
        actor Host { var calls = 0; func show() -> Data { calls += 1; return Data(#"{"ok":true,"opened":true,"viewID":"fixed"}"#.utf8) } }
        let host = Host()
        var query = try session(book, host: .init(viewActions: ["component_show"], performViewAction: { _, _ in await host.show() }))
        let arguments = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(ReadingComponentRequest(componentID: "reading.composition", composition: definition))) as? [String: Any])
        do { _ = try await query.execute(name: "component_show", arguments: arguments, maximumBytes: 16_000); XCTFail("must return actionable feedback before saving") }
        catch let error as ReadingToolArgumentError { XCTAssertEqual(error.issues.first?["kind"] as? String, "empty_binding") }
        let before = await host.calls; XCTAssertEqual(before, 0)
        let draft = try XCTUnwrap(query.rejectedComponentDraft)
        _ = try await query.execute(name: "tool_draft_repair", arguments: ["draftID": draft.id, "edits": [["operation": "set", "path": "/composition/sources/0/relation", "value": "events"]]], maximumBytes: 16_000)
        let after = await host.calls; XCTAssertEqual(after, 1); XCTAssertNil(query.rejectedComponentDraft)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try encoder.encode(query.project), try encoder.encode(Optional(book))); XCTAssertTrue(query.sourceExcerpts.isEmpty)
        definition.sources[0].relation = .events
        XCTAssertEqual(try CompositionRuntime.project(definition, in: book, selections: ["main": ["traveler"]])["related"]!.items.map(\.id), ["crossing"])
        definition.sources[0].collection = .objects; definition.sources[0].relation = .participants
        XCTAssertEqual(try CompositionRuntime.project(definition, in: book, selections: ["main": ["crossing"]])["related"]!.items.map(\.id), ["traveler"])
    }
    func testOpeningAnOldViewDoesNotRejectOrRewriteItsSavedBinding() async throws {
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in Data(#"{"ok":true,"opened":true,"viewID":"legacy"}"#.utf8) })
        var query = try session(fixture(), host: host)
        let text = try await query.execute(name: "component_show", arguments: ["viewID": "legacy"], maximumBytes: 16_000)
        XCTAssertTrue(text.contains("legacy")); XCTAssertNil(query.rejectedComponentDraft)
    }
    func testUnknownNestedFieldsAndModeConflictsHaveIndependentEditablePaths() throws {
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        var composition = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(definition)) as? [String: Any])
        composition["title"] = "放错位置的标题"
        var parts = composition["parts"] as! [[String: Any]]
        parts[0]["markerAssets"] = ["自定义/类别": "fire"] // Dynamic dictionary keys are legal.
        parts[0]["unsupported/key"] = true
        composition["parts"] = parts
        let arguments: [String: Any] = ["viewID": "old", "layoutRevision": String(repeating: "a", count: 64), "composition": composition]
        do { _ = try ReadingComponentRequest.decode(JSONSerialization.data(withJSONObject: arguments)); XCTFail("unknown keys") }
        catch let error as ReadingToolArgumentError {
            XCTAssertEqual(Set(error.issues.compactMap { $0["path"] as? String }), ["/composition/title", "/composition/parts/0/unsupported~1key"])
            XCTAssertTrue(error.issues.allSatisfy { $0["pathBase"] as? String == "tool_arguments" })
            XCTAssertFalse(error.issues.contains { ($0["path"] as? String)?.contains("markerAssets") == true })
        }
    }
    func testLocalFieldRepairPreservesLegalMapSettingsAndOnlyThenExecutes() async throws {
        var definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        definition.parts[0].markerAssets = ["自定义行军": "march"]
        var composition = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(definition)) as? [String: Any])
        composition["title"] = "只放错了标题"
        let arguments: [String: Any] = ["viewID": "old", "layoutRevision": String(repeating: "a", count: 64), "composition": composition]
        actor Host {
            var data: [Data] = []
            func show(_ value: Data) -> Data { data.append(value); return Data(#"{"ok":true,"opened":true,"viewID":"fixed"}"#.utf8) }
        }
        let host = Host(); var query = try session(fixture(), host: .init(viewActions: ["component_show"], performViewAction: { _, data in await host.show(data) }))
        do { _ = try await query.execute(name: "component_show", arguments: arguments, maximumBytes: 16_000); XCTFail("invalid") } catch is ReadingToolArgumentError {}
        let before = await host.data; XCTAssertTrue(before.isEmpty)
        let draft = try XCTUnwrap(query.rejectedComponentDraft)
        _ = try await query.execute(name: "tool_draft_repair", arguments: ["draftID": draft.id, "edits": [
            ["operation": "set", "path": "/componentID", "value": "reading.composition"],
            ["operation": "set", "path": "/title", "value": "只放错了标题"],
            ["operation": "remove", "path": "/composition/title"]]], maximumBytes: 16_000)
        let calls = await host.data; XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try ReadingComponentRequest.decode(calls[0]).composition, definition)
        XCTAssertEqual(try ReadingComponentRequest.decode(calls[0]).viewID, "old")
        XCTAssertEqual(try ReadingComponentRequest.decode(calls[0]).layoutRevision, String(repeating: "a", count: 64))
        XCTAssertNil(query.rejectedComponentDraft)
    }
}
