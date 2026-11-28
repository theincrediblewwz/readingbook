import Foundation
import XCTest
@testable import ReadingCore

final class SpatialAreaTests: XCTestCase {
    private func fixture() throws -> (BookProject, EventTemporalMetadata) {
        var book = BookProject(id: "area-book", title: "三处的范围", originalName: "area.txt", sourceHash: "area", units: [
            .init(id: "first", order: 0, chapter: "第一段", page: 1, text: "三军已至甲地、乙地与丙地。"),
            .init(id: "proof", order: 1, chapter: "第二段", page: 2, text: "令甲地、乙地、丙地一带同时戒备。")])
        PluginEngine.seed(&book)
        let first = Evidence(unitID: "first", quote: book.units[0].text)
        let firstAnchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "first", quote: first.quote, in: book)
        let proof = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "proof", quote: book.units[1].text, in: book)
        book.types.append(.init(id: "a-custom-category", name: "观测站"))
        book.entities = [
            .init(id: "a", typeID: "a-custom-category", name: "甲地", latitude: 30, longitude: 110, evidence: [first]),
            .init(id: "b", typeID: "a-custom-category", name: "乙地", latitude: 30, longitude: 111, evidence: [first]),
            .init(id: "c", typeID: "a-custom-category", name: "丙地", latitude: 31, longitude: 110, evidence: [first])]
        book.events = [.init(id: "watch", name: "三处戒备", evidence: [first])]
        let extent = TemporalExtent(precision: .narrative, uncertainty: .exact, narrativeStart: 0, assertion: .explicit, narrativeDomain: "source-order")
        let metadata = EventTemporalMetadata(eventID: "watch", extent: extent, sourceAnchorIDs: [firstAnchor.id], assertion: .explicit)
        book.temporalKnowledge = .init(anchors: [firstAnchor, proof], eventMetadata: [metadata])
        var proposed = metadata
        proposed.area = .init(title: "三地戒备范围", placeIDs: ["a", "b", "c"], sourceAnchorIDs: [proof.id], explanation: "按原文三个地点示意。")
        return (book, proposed)
    }

    private func add(_ proposal: EventTemporalMetadata, to original: BookProject, allowed: Set<String>) throws -> BookProject {
        var book = original, identity = ControlledIdentityMap(operationID: "area-test", project: original)
        try ControlledKnowledgeRuntime.apply(.init(eventMetadata: [proposal]), to: &book, allowedUnitIDs: allowed,
                                             requiresReceipts: false, identity: &identity)
        return book
    }

    func testAreaEnrichesTheExistingEventAndFollowsItsClock() throws {
        let (old, update) = try fixture(), book = try add(update, to: old, allowed: ["first", "proof"])
        XCTAssertFalse(TemporalKnowledgeRuntime.locationEntityIDs(in: old).contains("c"))
        XCTAssertTrue(TemporalKnowledgeRuntime.locationEntityIDs(in: book).contains("c"))
        XCTAssertEqual(book.events, old.events)
        XCTAssertEqual(book.temporalKnowledge?.eventMetadata.first?.extent, old.temporalKnowledge?.eventMetadata.first?.extent)
        let definition = CompositionDefinition(sources: [.init(id: "events", collection: .events, scope: .book)],
            parts: [.init(id: "map", primitive: .map, sourceID: "events")], layout: [.init(id: "root", kind: .part, partID: "map")], rootID: "root")
        let inside = try CompositionRuntime.project(definition, in: book, windows: ["main": .ordered(from: 0, to: 0, domain: "source-order")])
        let region = try XCTUnwrap(inside["events"]?.mapAreas.first)
        XCTAssertEqual(region.timeMatch, .matches)
        XCTAssertEqual(region.eventID, "watch")
        XCTAssertEqual(region.placeNames, ["甲地", "乙地", "丙地"])
        XCTAssertEqual(region.evidence.map(\.unitID), ["proof"])
        XCTAssertEqual(region.sourceDestinations, [.anchor(try XCTUnwrap(book.temporalKnowledge?.anchors.first { $0.unitID == "proof" }))])
        XCTAssertTrue(region.labelCoordinate.latitude > 30 && region.labelCoordinate.latitude < 31)
        let outside = try CompositionRuntime.project(definition, in: book, windows: ["main": .ordered(from: 1, to: 1, domain: "source-order")])
        XCTAssertEqual(outside["events"]?.mapAreas.count, 0)
        let edited = try KnowledgeDeletion.removingEntity(id: "b", from: book)
        XCTAssertNil(edited.temporalKnowledge?.eventMetadata.first?.area)
        XCTAssertEqual(edited.events.map(\.id), ["watch"])
        XCTAssertNoThrow(try TemporalKnowledgeRuntime.validateStoredState(in: edited))
    }

    func testUnsharedAreaEvidenceLeavesTheEventButCannotReachTheMapOrModel() async throws {
        let (old, update) = try fixture(), book = try add(update, to: old, allowed: ["first", "proof"])
        XCTAssertThrowsError(try add(update, to: old, allowed: ["first"]))
        let boundary = KnowledgeReadBoundary(allowedUnitIDs: ["first"])
        let events = try TemporalKnowledgeRuntime.events(in: book, boundary: boundary)
        XCTAssertEqual(events.first?.object.id, "watch")
        XCTAssertNil(events.first?.metadata?.area)
        XCTAssertTrue(try SpatialKnowledgeRuntime.areas(in: book, boundary: boundary, eventIDs: ["watch"]).isEmpty)
        XCTAssertFalse(TemporalKnowledgeRuntime.locationEntityIDs(in: book, boundary: boundary).contains("c"))

        let workbench = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: "area-view", parts: [
            .init(id: "map", title: "地图", primitive: .map, records: [.area("watch", .matches)], visibleAreaOutlineEventIDs: ["watch"]),
            .init(id: "area-card", title: "范围和出处", primitive: .objectDetail, records: [.area("watch", .matches)], openMapCard: .area(eventID: "watch"))])
        let map = ReadingMapViewport(partID: "map", latitude: 30, longitude: 110, latitudeDelta: 3, longitudeDelta: 3,
            objectIDs: [], visibleRouteIDs: [], projectedRouteIDs: [], plottedAreaEventIDs: ["watch"], visibleAreaOutlineEventIDs: ["watch"])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: "area-view",
            mapViewports: [map], observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkspace: { workspace },
            readWorkbenchContents: { workbench })
        for page in [1, 2] {
            let range: ReadingQueryScope = page == 1 ? .page : .book
            let query = try ReadingQuerySnapshot.freeze(scope: range, in: book, context: .init(unitID: "first", page: 1))
            var session = ReadingQuerySession(snapshot: query, history: [], loader: nil, providedDocuments: [:], project: book, workspace: workspace, hostTools: host)
            let cards = try XCTUnwrap(session.workbenchAnswerContext(workbench)).mapCards
            let launch = try session.initialMapCardSources(cards, maximumBytes: 2_800)
            if page == 1 { XCTAssertNil(launch) }
            else { XCTAssertTrue(try XCTUnwrap(launch).contains("[unit:proof]｜节选】\n" + book.units[1].text)) }
            let answer = try await session.execute(name: "workspace_content_read", arguments: ["recordKind": "area"], maximumBytes: 4000)
            let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])
            let rows = try XCTUnwrap(raw["items"] as? [[String: Any]])
            XCTAssertEqual(rows.count, page == 1 ? 0 : 1)
            XCTAssertEqual(rows.first?["geometry"] as? String, page == 1 ? nil : "schematic")
            XCTAssertEqual(rows.first?["renderedAs"] as? String, page == 1 ? nil : "filled_polygon_with_dashed_outline")
            XCTAssertEqual(rows.first?["outlineVisible"] as? Bool, page == 1 ? nil : true)
            XCTAssertFalse(answer.contains(book.units[1].text))
            let observation = try await session.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 8000)
            let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(observation.utf8)) as? [String: Any])
            let firstMap = try XCTUnwrap((data["mapViewports"] as? [[String: Any]])?.first)
            XCTAssertEqual(firstMap["plottedAreaCount"] as? Int, page == 1 ? 0 : 1)
            XCTAssertEqual(firstMap["visibleAreaOutlineCount"] as? Int, page == 1 ? 0 : 1)
            XCTAssertEqual(firstMap["visibleRouteCount"] as? Int, 0)
        }
    }

    func testFunctionalQuestionAboutTheOpenAreaUsesItsEvidenceOnTheFirstRequest() async throws {
        let (original, update) = try fixture()
        let book = try add(update, to: original, allowed: ["first", "proof"])
        let record = ReadingWorkbenchContents.Record.area("watch", .matches)
        let map = ReadingWorkbenchContents.Part(id: "map", title: "地图", primitive: .map, records: [record])
        let detail = ReadingWorkbenchContents.Part(id: "detail", title: "范围和出处", primitive: .objectDetail, records: [record],
            openMapCard: .area(eventID: "watch"))
        let contents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: "area-view", parts: [map, detail])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: "area-view", observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkspace: { workspace },
            readWorkbenchContents: { contents }, initialWorkbenchContents: contents)
        let question = "这张范围卡的依据在哪里？"
        let proof = Evidence(unitID: "proof", quote: book.units[1].text)
        let answer = try await ReadingAnswerEngine.run(question: question, project: book,
            settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: nil, scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128_000, remainingRequests: 4, workspace: workspace, hostTools: host,
            preferences: .init(interaction: .functional)) { messages, _, _, _ in
                let source = try XCTUnwrap(messages.compactMap { $0["content"] as? String }.first { $0.hasPrefix("以下是当前地图卡的原文摘引") })
                XCTAssertTrue(source.contains(proof.quote))
                XCTAssertTrue(source.contains("第 2 页 · 行 1"))
                XCTAssertFalse(source.contains(original.units[0].text))
                let marker = try XCTUnwrap(MarkdownReferenceLinks.answerQuoteSpans(source).first?.id)
                return .init(message: .init(role: "assistant", content: "本书原句是[quote:\(marker)]。",
                    refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 100)
            }
        XCTAssertEqual(answer.message.evidence, [proof])
        XCTAssertEqual(answer.diagnostics.toolCalls, 0)

        let session = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: book), history: [], loader: nil,
                                          providedDocuments: [:], project: book, workspace: workspace)
        let another = ReadingWorkbenchContents.Part(id: "another", title: detail.title, primitive: .objectDetail, records: [record],
            openMapCard: .area(eventID: "watch"))
        for parts in [[map], [map, detail, another]] {
            let other = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: contents.rendererID, parts: parts)
            XCTAssertNil(try session.workbenchAnswerContext(other)?.openCard(for: ReadingOpenCardQuestion.match(question)))
        }
        XCTAssertNil(ReadingOpenCardQuestion.match("比较这张范围卡与前一张。"))
        XCTAssertNil(ReadingOpenCardQuestion.match("目前的原文范围是什么？"))
    }

    func testAreaRejectsUncitedAndDegenerateVertices() throws {
        var (book, update) = try fixture()
        let valid = try XCTUnwrap(update.area)
        book.entities[2] = .init(id: "c", typeID: "place", name: "别处", latitude: 31, longitude: 110, evidence: book.entities[0].evidence)
        XCTAssertThrowsError(try add(update, to: book, allowed: ["first", "proof"]))
        book.entities[2] = .init(id: "c", typeID: "place", name: "丙地", latitude: 30, longitude: 112, evidence: book.entities[0].evidence)
        XCTAssertThrowsError(try add(update, to: book, allowed: ["first", "proof"]))
        update.area = valid
        update.area?.placeIDs = ["a", "b", "a"]
        XCTAssertThrowsError(try add(update, to: book, allowed: ["first", "proof"]))
        XCTAssertNil(SpatialAreaGeometry.labelCoordinate([
            .init(latitude: 30, longitude: 110), .init(latitude: 31, longitude: 111),
            .init(latitude: 31, longitude: 110), .init(latitude: 30, longitude: 111)]))
    }

    func testAreaFeedbackGivesTheActualWrappedRepairPath() throws {
        var (book, update) = try fixture()
        update.area?.placeIDs = ["a", "b", "a"]
        book.events[0].placeIDs = ["a", "b", "c"]
        let frozen = try ReadingQuerySnapshot.freeze(scope: .book, in: book, context: .init(unitID: "first", page: 1))
        let session = ReadingQuerySession(snapshot: frozen, history: [], loader: nil, providedDocuments: [:], project: book)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: ["batch": ["knowledge": ["eventMetadata": [value]]]])
        do { _ = try session.preflightProposal(name: "knowledge_changes_propose", data: data); XCTFail("重叠的范围顶点没有退回") }
        catch let problem as ReadingProposalPreflightError {
            XCTAssertTrue(problem.issues.contains { $0["path"] as? String == "/batch/knowledge/eventMetadata/0/area/placeIDs" && $0["pathBase"] as? String == "tool_arguments" })
        }
    }

    func testPlaceOnlyMapDrawsAreasWithTheCompleteRingInTheCurrentTime() throws {
        let (old, update) = try fixture(), book = try add(update, to: old, allowed: ["first", "proof"])
        var view = CompositionDefinition(sources: [.init(id: "places", collection: .objects, scope: .book, typeIDs: ["a-custom-category"])],
            parts: [.init(id: "map", primitive: .map, sourceID: "places")], layout: [.init(id: "root", kind: .part, partID: "map")], rootID: "root")
        let active = ["main": TemporalQueryWindow.ordered(from: 0, to: 0, domain: "source-order")]
        let projected = try XCTUnwrap(CompositionRuntime.project(view, in: book, windows: active)["places"])
        XCTAssertEqual(Set(projected.items.map(\.id)), ["a", "b", "c"])
        XCTAssertEqual(projected.mapAreas.map(\.eventID), ["watch"])
        let next = try CompositionRuntime.project(view, in: book, windows: ["main": .ordered(from: 1, to: 1, domain: "source-order")])
        XCTAssertEqual(next["places"]?.mapAreas.count, 0)
        view.sources[0].filters = [.init(field: "name", operation: .oneOf, values: ["甲地", "丙地"])]
        XCTAssertEqual(try CompositionRuntime.project(view, in: book, windows: active)["places"]?.mapAreas.count, 0)
    }
}
