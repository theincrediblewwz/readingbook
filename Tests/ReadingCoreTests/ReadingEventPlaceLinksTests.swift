import Foundation
import XCTest
@testable import ReadingCore

final class ReadingEventPlaceLinksTests: XCTestCase {
    private let measurement = "At Cedar Lake the surveyors measured the ascent."
    private let inference = "Later the data were compared in the notebook."

    private func fixture() -> BookProject {
        let type = PluginEngine.standardLocationType
        let field = Evidence(unitID: "survey", quote: measurement)
        var book = BookProject(id: "survey-book", title: "Survey", originalName: "survey.md", sourceHash: "survey-version",
            units: [.init(id: "survey", order: 1, chapter: "Field report", page: 1, text: measurement + "\n" + inference),
                    .init(id: "appendix", order: 2, chapter: "Appendix", page: 2, text: "Other records mention Cedar Lake and North Hill.")])
        book.types = [type]
        book.entities = [
            .init(id: "cedar", typeID: type.id, name: "雪松湖（Cedar Lake）", latitude: 47, longitude: -114, evidence: [field]),
            .init(id: "north", typeID: type.id, name: "North Hill", latitude: 44, longitude: -110,
                  evidence: [.init(unitID: "appendix", quote: "Other records mention Cedar Lake and North Hill.")]),
            .init(id: "unknown", typeID: type.id, name: "Surveyors", evidence: [field])
        ]
        book.events = [
            .init(id: "measure", name: "Surveyors at Cedar Lake", summary: "Measured the ascent.", dateText: "上午", startYear: 1884, evidence: [field]),
            .init(id: "compare", name: "Compare the results", evidence: [.init(unitID: "survey", quote: inference)])
        ]
        book.chats = [.init(role: "user", content: "Compare field notes.")]
        return book
    }

    func testFirstSaveFindsOnlyEventsWithAvailablePlacesAndConnectedTimeline() throws {
        var book = fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        let content = try ReadingComponentManifest.boundContent(definition, project: book, snapshot: snapshot, reviewEventPlaces: true)
        let review = try XCTUnwrap(content["eventPlaceReview"] as? [String: Any])
        XCTAssertEqual(review["repairPath"] as? String, "/batch/knowledge/eventPlaceLinks")
        let rows = try XCTUnwrap(review["events"] as? [[String: Any]])
        XCTAssertEqual(rows.compactMap { $0["eventID"] as? String }, ["measure"])
        XCTAssertEqual((rows.first?["places"] as? [[String: String]])?.compactMap { $0["id"] }, ["cedar"])

        book.events[0].placeIDs = ["cedar"]
        XCTAssertNil(try ReadingComponentManifest.boundContent(definition, project: book, snapshot: snapshot, reviewEventPlaces: true)["eventPlaceReview"])
        book.events[0].placeIDs = []
        let timeline = try XCTUnwrap(definition.parts.firstIndex { $0.primitive == .timeline })
        let eventSource = try XCTUnwrap(definition.sources.firstIndex { $0.id == definition.parts[timeline].sourceID })
        definition.parts[timeline].timeGroup = "unlinked"
        definition.sources[eventSource].timeGroup = "unlinked"
        XCTAssertNil(try ReadingComponentManifest.boundContent(definition, project: book, snapshot: snapshot, reviewEventPlaces: true)["eventPlaceReview"])
    }

    func testFieldOnlyProposalPreservesEvidenceAndRequiresReview() throws {
        let book = fixture()
        let batch = ControlledChangeBatch(knowledge: .init(eventPlaceLinks: [.init(eventID: "measure", placeIDs: ["cedar"])]))
        func prepare(_ batch: ControlledChangeBatch, in book: BookProject, allowed: Set<String> = ["survey"]) throws -> PreparedControlledChange {
            let grant = ControlledWriteGrant(id: "event-location-grant", bookID: book.id, sourceHash: book.sourceHash,
                baseRevision: "revision", grantRevision: 1, permissions: [.knowledge], allowedUnitIDs: allowed,
                editableDocumentIDs: [], requiresReceipts: false, reason: "repair fixture", expiresAt: .distantFuture)
            return try ControlledChangeBuilder.prepare(batch, grant: grant, project: book, documents: [:],
                proposalID: "event-location-proposal", operationID: "event-location-operation", baseRevision: "revision")
        }
        let change = try prepare(batch, in: book)
        XCTAssertTrue(change.proposal.requiresConfirmation)
        XCTAssertEqual(change.patches.map(\.collection), [.events])
        var expected = book.events[0]
        expected.placeIDs = ["cedar"]
        XCTAssertEqual(change.project.events, [expected, book.events[1]])
        XCTAssertEqual(change.project.units, book.units)
        XCTAssertEqual(change.project.chats.map(\.content), book.chats.map(\.content))
        XCTAssertThrowsError(try prepare(batch, in: book, allowed: ["appendix"]))
        let unrelated = ControlledChangeBatch(knowledge: .init(eventPlaceLinks: [.init(eventID: "compare", placeIDs: ["cedar"])]))
        XCTAssertThrowsError(try prepare(unrelated, in: book))
        let unlocated = ControlledChangeBatch(knowledge: .init(eventPlaceLinks: [.init(eventID: "measure", placeIDs: ["unknown"])]))
        XCTAssertThrowsError(try prepare(unlocated, in: book))
    }

    func testCommittedLocationReceiptReusesTheActualMapAndTimelineInTheSameView() throws {
        var book = fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        let view = ViewDefinition(id: "field-report", title: "Field report", kind: .map, rendererID: "reading.composition", composition: definition)
        book.views = [view]
        let before = book.events[0]
        book.events[0].placeIDs = ["cedar"]
        let encoder = JSONEncoder()
        book.controlledChanges = ControlledChangeState()
        book.controlledChanges!.receipts = [.init(operationID: "link", originBookID: book.id, digest: "digest", grantID: "grant", createdAt: Date(),
            idMap: [:], groups: [.knowledge], patches: [.init(collection: .events, id: before.id, before: try encoder.encode(before),
            after: try encoder.encode(book.events[0]))], documents: [])]
        let access = ReadingHostToolAccess(viewActions: ["components_list", "component_show"], performViewAction: { _, _ in Data() },
            savesWorkbenchInBackground: true)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: access)
        let revision = try ReadingComponentLayout.revision(view)
        let saved = try session.json(["status": "success", "ok": true, "saved": true, "presentationDeferred": true, "opened": false,
            "viewID": view.id, "layoutRevision": revision])
        let applied = try session.json(["status": "success", "applied": true, "operationID": "link"])
        try session.recordHostReceipt(saved, tool: "component_show")
        try session.recordHostReceipt(applied, tool: "knowledge_changes_propose")
        XCTAssertEqual(try session.modelKnowledgeWriteReceipt(applied, maximumBytes: 120), applied)
        let normalized = try session.modelKnowledgeWriteReceipt(applied, maximumBytes: 4_000)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(normalized.utf8)) as? [String: Any])
        let change = try XCTUnwrap(wire["workbenchPlaceUpdate"] as? [String: Any])
        XCTAssertEqual(change["viewID"] as? String, view.id)
        XCTAssertEqual(change["layoutRevision"] as? String, revision)
        XCTAssertEqual(change["coversPlaceLinks"] as? Bool, true)
        XCTAssertEqual(change["screenObserved"] as? Bool, false)
        let layout = try XCTUnwrap(change["existingLayout"] as? [String: Any])
        XCTAssertEqual(layout["backgroundMapPartID"] as? String, "map")
        XCTAssertEqual(layout["floatingTimelinePartIDs"] as? [String], ["timeline"])
        XCTAssertEqual(layout["selectionDetailPartIDs"] as? [String], ["detail"])
        XCTAssertEqual((layout["originalOrderEventsByTimelinePart"] as? [String: Int])?["timeline"], 2)
        let entry = try XCTUnwrap((change["events"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["eventID"] as? String, before.id)
        XCTAssertEqual(entry["addedPlaceIDs"] as? [String], ["cedar"])
        XCTAssertEqual(entry["timelinePartIDs"] as? [String], definition.parts.filter { $0.primitive == .timeline }.map(\.id))
        XCTAssertTrue(try XCTUnwrap(session.savedBackgroundReplySummary()).contains("committed_patch_and_saved_view_projection"))
        XCTAssertTrue(try XCTUnwrap(session.finalEvidence(maximumBytes: 6_000)).contains("workbenchPlaceUpdate"))
        XCTAssertTrue(session.sourceReferences.isEmpty)
        XCTAssertTrue(session.sourceExcerpts.isEmpty)
        XCTAssertEqual(session.project?.views, [view])

        let opened = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: view.id, parts: [])
        let foreground = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, initialWorkbenchContents: opened)
        var continued = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: foreground)
        try continued.recordHostReceipt(applied, tool: "knowledge_changes_propose")
        XCTAssertTrue(try continued.modelKnowledgeWriteReceipt(applied, maximumBytes: 4_000).contains("workbenchPlaceUpdate"))
        continued.project!.views[0].title = "Replaced while reviewing"
        XCTAssertEqual(try continued.modelKnowledgeWriteReceipt(applied, maximumBytes: 4_000), applied)

        let replay = try session.json(["status": "success", "applied": true, "replayed": true, "operationID": "link"])
        XCTAssertEqual(try session.modelKnowledgeWriteReceipt(replay, maximumBytes: 4_000), replay)
        session.project!.controlledChanges!.receipts[0].undoneAt = Date()
        XCTAssertEqual(try session.modelKnowledgeWriteReceipt(applied, maximumBytes: 4_000), applied)
        session.project!.controlledChanges!.receipts[0].undoneAt = nil
        session.project!.views[0].title = "New revision"
        XCTAssertEqual(try session.modelKnowledgeWriteReceipt(applied, maximumBytes: 4_000), applied)

        let context = ReadingContext(unitID: "survey", selectedText: inference, page: 1)
        let narrower = try ReadingQuerySnapshot.freeze(scope: .selection, in: book, context: context)
        var scoped = ReadingQuerySession(snapshot: narrower, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: access)
        try scoped.recordHostReceipt(saved, tool: "component_show")
        try scoped.recordHostReceipt(applied, tool: "knowledge_changes_propose")
        let restricted = try scoped.modelKnowledgeWriteReceipt(applied, maximumBytes: 4_000)
        XCTAssertTrue(restricted.contains("\"coversPlaceLinks\":false"))
        XCTAssertFalse(restricted.contains("cedar"))
        XCTAssertFalse(restricted.contains(before.id))
    }

    func testNarrowExcerptDoesNotOfferOrAcceptPlaceFromAnotherPartOfSameUnit() throws {
        let book = fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .selection, in: book,
            context: .init(unitID: "survey", selectedText: inference, page: 1))
        let context = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        let rejected = try JSONSerialization.data(withJSONObject: ["batch": ["knowledge": ["eventPlaceLinks": [
            ["eventID": "measure", "placeIDs": ["cedar"]]
        ]]]])
        XCTAssertThrowsError(try context.validateProposal(name: "knowledge_changes_propose", data: rejected))
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        let content = try ReadingComponentManifest.boundContent(definition, project: book, snapshot: snapshot, reviewEventPlaces: true)
        XCTAssertNil(content["eventPlaceReview"])
    }

    func testSpellingSuggestionRequiresExactOriginalWordAndKeepsStoredName() throws {
        var book = fixture()
        let original = "The party continued to Harbourville and measured the ascent."
        let proof = Evidence(unitID: "survey", quote: original)
        book.units[0].text = original + "\n" + inference
        book.entities[0].name = "Harborville"
        book.entities[0].evidence = [proof]
        book.events[0].name = "Measurements at Harborville"
        book.events[0].evidence = [proof]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        let result = try ReadingComponentManifest.boundContent(definition, project: book, snapshot: snapshot, reviewEventPlaces: true)
        let review = try XCTUnwrap(result["eventPlaceReview"] as? [String: Any])
        let rows = try XCTUnwrap(review["events"] as? [[String: Any]])
        let place = try XCTUnwrap((rows.first?["places"] as? [[String: String]])?.first)
        XCTAssertEqual(place["match"], "possibleSpelling")
        XCTAssertEqual(place["sourceName"], "Harbourville")
        XCTAssertEqual(place["sourceExcerpt"], original)
        let admit = try snapshot.savedEvidenceAdmitter(in: book)
        let path = "/batch/knowledge/eventPlaceLinks"
        func issues(_ word: EventPlaceLink.SpellingMatch?) -> [[String: Any]] {
            ReadingEventPlaceLinks.issues([.init(eventID: "measure", placeIDs: ["cedar"], spellingMatches: word.map { [$0] })],
                in: book, admits: admit, path: path)
        }
        XCTAssertEqual(issues(nil).first?["path"] as? String, path + "/0/spellingMatches")
        XCTAssertEqual(issues(.init(placeID: "cedar", unitID: "appendix", sourceName: "Harborville")).compactMap { $0["path"] as? String },
            [path + "/0/spellingMatches/0/unitID", path + "/0/spellingMatches/0/sourceName"])
        XCTAssertTrue(issues(.init(placeID: "cedar", unitID: "survey", sourceName: "Harbourville")).isEmpty)
        let noSharedProof = try ReadingQuerySnapshot.freeze(scope: .selection, in: book,
            context: .init(unitID: "survey", selectedText: inference, page: 1))
        XCTAssertNil(try ReadingComponentManifest.boundContent(definition, project: book, snapshot: noSharedProof, reviewEventPlaces: true)["eventPlaceReview"])
    }

    func testHomonymsStayUnplacedWhileAQualifiedNameAndIndependentPlacesCanLink() throws {
        var book = fixture()
        let type = PluginEngine.standardLocationType
        book.entities.append(.init(id: "west", typeID: type.id, name: "Cedar Lake (West County)", latitude: 53, longitude: -109,
            evidence: [.init(unitID: "appendix", quote: book.units[1].text)]))
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        func receipt(_ book: BookProject) throws -> [[String: String]] {
            let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
            let bound = try ReadingComponentManifest.boundContent(definition, project: book, snapshot: snapshot, reviewEventPlaces: true)
            let review = try XCTUnwrap(bound["eventPlaceReview"] as? [String: Any])
            let event = try XCTUnwrap((review["events"] as? [[String: Any]])?.first)
            return try XCTUnwrap(event["places"] as? [[String: String]])
        }
        XCTAssertEqual(try receipt(book).map { $0["match"] }, ["ambiguous", "ambiguous"])
        let path = "/batch/knowledge/eventPlaceLinks"
        let pick = EventPlaceLink(eventID: "measure", placeIDs: ["cedar"])
        XCTAssertEqual(ReadingEventPlaceLinks.issues([pick], in: book, admits: { _ in true }, path: path).first?["path"] as? String,
            path + "/0/placeIDs/0")

        let qualified = "At Cedar Lake, North County, observers went on to North Hill."
        book.units[0].text = qualified + "\n" + inference
        book.entities[0].name = "Cedar Lake, North County"
        book.entities[0].evidence = [.init(unitID: "survey", quote: qualified)]
        book.events[0].evidence = [.init(unitID: "survey", quote: qualified)]
        let variants = Dictionary(uniqueKeysWithValues: try receipt(book).compactMap { row in
            if let id = row["id"], let name = row["match"] { return (id, name) }
            return nil
        } as [(String, String)])
        XCTAssertEqual(variants, ["cedar": "named", "west": "ambiguous", "north": "named"])
        XCTAssertTrue(ReadingEventPlaceLinks.issues([.init(eventID: "measure", placeIDs: ["cedar", "north"])],
            in: book, admits: { _ in true }, path: path).isEmpty)
    }
}
