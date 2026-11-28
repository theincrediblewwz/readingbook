import Foundation
import XCTest
@testable import ReadingCore

final class ReadingStagedWorkbenchTests: XCTestCase {
    func testChronologyTemplateProjectsEventsWithoutMappablePlaces() throws {
        let unit = SourceUnit(id: "passage", order: 0, chapter: "行记", page: 5, text: "清早整理行装，稍晚离开营地。")
        var book = BookProject(title: "行记", originalName: "book.txt", sourceHash: "source", units: [unit])
        book.events = [.init(id: "depart", name: "离营", evidence: [.init(unitID: unit.id, quote: "稍晚离开营地")])]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: unit.id))
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.chronologyTemplateID))
        let projection = try CompositionRuntime.project(CompositionRuntime.prepare(definition, in: book, sourceSnapshot: snapshot))
        XCTAssertEqual(projection["events"]?.items.map(\.objectID), ["depart"])
        XCTAssertEqual(definition.parts.map(\.primitive), [.timeline, .objectList, .objectDetail])
    }

    func testCalendarSourceLinksCollapseTheSameWitnessAndKeepDistinctOccurrences() throws {
        let text = "擬定五月初八行禮。另記今年為景明元年。是日告眾。五月初八又記其他事。"
        let book = BookProject(title: "紀事", originalName: "test.txt", sourceHash: "test", units: [
            .init(id: "page", order: 0, chapter: "一", page: 1, text: text),
            .init(id: "next", order: 1, chapter: "一", page: 2, text: "附記景明元年。")])
        func link(_ text: String, role: AICalendarReviewItem.Source.Role = .date,
                  unit: String = "page", prefix: String = "", suffix: String = "") throws -> AICalendarReviewItem.Source {
            let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: unit, quote: text, prefix: prefix, suffix: suffix, in: book)
            return .init(unitID: unit, role: role, anchor: anchor)
        }
        let sources = try [link("擬定五月初八行禮", role: .event), link("擬定五月初八行禮。另記今年"),
            link("五月初八", prefix: "擬定"), link("五月初八", suffix: "又記其他事"), link("附記景明元年", unit: "next")]
        XCTAssertEqual(AICalendarReviewItem.distinctSourceIndices(in: sources, decision: .recordedAgreement), [0, 3, 4])
        XCTAssertEqual(AICalendarReviewItem.distinctSourceIndices(in: sources, decision: .inferredDate), [0, 1, 2, 3, 4])
        let two = try [link("是日告眾", role: .event), link("擬定五月初八行禮"), link("擬定五月初八行禮")]
        XCTAssertEqual(AICalendarReviewItem.distinctSourceIndices(in: two, decision: .inferredDate), [0, 1])
    }

    func testDateFormOffersShortReferencesOnlyForActuallyReadTextAndHandlesEraChanges() async throws {
        let passage = "有司擇於十月庚午日禪讓。至期，君受禪。改延康元年為黃初元年。"
        let text = "時先定景明五年。" + passage + "值泰安三年。"
        let unit = SourceUnit(id: "local", order: 0, chapter: "紀事", page: 8, text: text)
        let other = SourceUnit(id: "excluded", order: 1, chapter: "續", page: 9, text: "時天和四年，未読。")
        let book = BookProject(title: "紀事", originalName: "book.txt", sourceHash: "test", units: [unit, other])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .selection, in: book,
            context: .init(unitID: unit.id, selectedText: passage, page: 8))
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        XCTAssertNil(try ReadingCalendarFormContext.make(in: session))
        let answer = try await session.execute(name: "source_read", arguments: ["id": unit.id], maximumBytes: 4_000)
        _ = try session.modelSourceReadText(answer)
        XCTAssertNil(try ReadingCalendarFormContext.make(in: session, maximumBytes: 8))
        let offered = try XCTUnwrap(ReadingCalendarFormContext.make(in: session))
        XCTAssertTrue(offered.text.contains("改延康元年為黃初元年"))
        XCTAssertTrue(offered.text.contains("擇於十月庚午日"))
        XCTAssertFalse(offered.text.contains("景明") || offered.text.contains("泰安") || offered.text.contains("天和"))
        let proof = try XCTUnwrap(offered.references.first(where: { $0.value.quote.contains("黃初元年") }))
        session.sourceReferences.merge(offered.references) { current, _ in current }
        let arguments = try JSONSerialization.data(withJSONObject: ["anchors": [["clientID": "era", "sourceRef": proof.key]]])
        let resolved = try XCTUnwrap(JSONSerialization.jsonObject(with: session.resolveSourceReferences(in: arguments)) as? [String: [[String: String]]])
        XCTAssertEqual(resolved["anchors"]?.first, ["clientID": "era", "unitID": unit.id, "quote": proof.value.quote])
        XCTAssertTrue(passage.contains(proof.value.quote))
        session.sourceExcerpts = []
        XCTAssertThrowsError(try session.resolveSourceReferences(in: arguments))
    }

    func testFirstWorkbenchVerifiesSourcesCommitsBeforeLayoutAndReusesReceipt() async throws {
        let text = "八月十二日自甲地出發，經丙地，抵乙地。"
        let hidden = "另有一段未分享。"
        let raw = Data(text.utf8)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingBook-staged-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("book.txt")
        try raw.write(to: source)
        let repository = LibraryRepository(rootURL: directory.appendingPathComponent("library"))
        var book = BookProject(title: "短篇", originalName: "book.txt", sourceHash: try BookImporter.sha256(raw), units: [
            .init(id: "p", order: 0, chapter: "序", page: 1, text: text),
            .init(id: "h", order: 1, chapter: "续", page: 2, text: hidden)
        ])
        book = try await repository.create(book, sourceURL: source)
        let grant = try await repository.issueChangeGrant(bookID: book.id, permissions: [.knowledge], allowedUnitIDs: ["p"],
            requiresReceipts: false, reason: "回归首版")
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "p"))
        let proposals = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { name, data in
            let prepared = try await repository.prepareChanges(ReadingProposalTools.decode(name: name, arguments: data), grant: grant)
            let result = try await repository.commitChanges(proposalID: prepared.id, grant: grant)
            return try JSONSerialization.data(withJSONObject: ["status": "success", "ok": true, "applied": true,
                "operationID": result.receipt.operationID, "idMap": result.receipt.idMap])
        }, currentProject: { try await repository.loadAll().first })
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, data in
            let request = try ReadingComponentRequest.decode(data)
            let all = try await repository.loadAll()
            let canonical = try XCTUnwrap(all.first)
            XCTAssertEqual(Set(canonical.events.map(\.name)), ["出发", "抵达"])
            XCTAssertEqual(canonical.relations.count, 1)
            XCTAssertEqual(canonical.types.count, 1)
            XCTAssertEqual(TemporalKnowledgeRuntime.locationEntityIDs(in: canonical).count, 3)
            XCTAssertEqual(request.templateID, ReadingWorkbench.timeMapTemplateID)
            return Data(#"{"ok":true,"status":"success","saved":true,"presentationDeferred":true,"opened":false,"viewID":"board"}"#.utf8)
        }, savesWorkbenchInBackground: true, allowsWorkbenchStart: true)
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
            project: book, hostTools: host, proposalAccess: proposals)
        _ = try query.initialSource(maximumBytes: 3_000)
        let places: [[String: Any]] = [
            ["key": "a", "name": "甲地", "sourceRef": "p", "latitude": 30.0, "longitude": 113.0],
            ["key": "b", "name": "乙地", "sourceRef": "p", "latitude": 30.2, "longitude": 113.1],
            ["key": "c", "name": "丙地", "sourceRef": "p", "latitude": 30.1, "longitude": 113.1]
        ]
        let events: [[String: Any]] = [["key": "a1", "title": "出发", "sourceRefs": ["p", "p"], "placeIDs": ["a"],
                                       "recordedDay": ["text": "八月十二日", "sourceRef": "p", "quote": text]],
                                      ["key": "b1", "title": "抵达", "sourceRefs": ["p"], "placeIDs": ["b"],
                                       "recordedDay": ["text": "八月十三日", "sourceRef": "p", "quote": text]]]
        let route: [String: Any] = ["title": "甲到乙", "sourceRefs": ["p", "p"], "placeIDs": ["a", "c", "b"],
                                    "eventID": "a1", "progress": "arrived"]
        var form: [String: Any] = ["title": "出发到抵达", "templateID": ReadingWorkbench.timeMapTemplateID, "places": places,
            "events": [["key": "invalid", "title": "越界", "sourceRefs": ["h"]]],
            "routes": [route]]
        do {
            _ = try await query.execute(name: ReadingWorkbenchStart.name, arguments: form, maximumBytes: 16_000)
            XCTFail("Unshared source reference must be rejected before the host writes.")
        } catch let error as ReadingToolArgumentError {
            XCTAssertEqual(error.issues.first?["path"] as? String, "/events/0/sourceRefs/0")
        }
        let before = try await repository.loadAll()
        XCTAssertTrue(before.first?.events.isEmpty == true)
        form["events"] = events
        form["routes"] = [route.merging(["progress": "unknown"]) { _, value in value }]
        do {
            _ = try await query.execute(name: ReadingWorkbenchStart.name, arguments: form, maximumBytes: 16_000)
            XCTFail("未定义的进程不能存为实际抵达")
        } catch let error as ReadingToolArgumentError {
            XCTAssertEqual(error.issues.first?["path"] as? String, "/routes/0/progress")
        }
        form["routes"] = [route]
        let receipt = try await query.execute(name: ReadingWorkbenchStart.name, arguments: form, maximumBytes: 16_000)
        let row = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any])
        XCTAssertEqual(row["coreSaved"] as? Bool, true)
        XCTAssertEqual(row["saved"] as? Bool, true)
        XCTAssertEqual((row["eventIDs"] as? [String])?.count, 2)
        let keys = try XCTUnwrap(row["eventKeyMap"] as? [String: String])
        XCTAssertEqual(Set(keys.keys), ["a1", "b1"])
        XCTAssertEqual(Set(keys.values), Set(row["eventIDs"] as? [String] ?? []))
        let repeated = try await query.execute(name: ReadingWorkbenchStart.name, arguments: form, maximumBytes: 16_000)
        XCTAssertEqual(repeated, receipt)
        let after = try await repository.loadAll()
        XCTAssertEqual(after.first?.controlledChanges?.receipts.count, 1)
        XCTAssertEqual(after.first?.events.first?.evidence.count, 1)
        XCTAssertEqual((row["dateIssues"] as? [[String: String]])?.map { $0["path"] }, ["/events/1/recordedDay"])
        let committed = try XCTUnwrap(after.first)
        XCTAssertEqual(committed.temporalKnowledge?.eventMetadata.compactMap(\.recordedDay).map(\.text), ["八月十二日"])
        let rows = (row["savedTimeSources"] as? [String: Any])?["rows"] as? [[String: Any]]
        XCTAssertEqual(rows?.first(where: { $0["recordID"] as? String == keys["a1"] })?["yearUnrecorded"] as? Bool, true)
        XCTAssertEqual(rows?.first(where: { $0["recordID"] as? String == keys["b1"] })?["dateStatus"] as? String, "source_order_only")
        XCTAssertEqual(after.first?.temporalKnowledge?.relationMetadata.first?.assertion, .inferred)
        let routes = try SpatialKnowledgeRuntime.routes(in: committed)
        XCTAssertEqual(routes.first?.progress, .arrived)
        XCTAssertTrue(routes.first?.isUncertain == true, "抵达进程与制图精度分别保存")
        XCTAssertEqual(SpatialMarkerSeeds.make(points: [], routes: routes).first?.routeProgress, .arrived)
        XCTAssertTrue(query.hasSavedBackgroundWorkbench)
        XCTAssertFalse(ReadingWorkbenchStart.available(nil, proposals))
    }

    func testDateFormKeepsEraAndCalendarCluesAfterRemovingDurations() throws {
        let duration = SourceUnit(id: "duration", order: 0, chapter: "本紀", page: 8,
            text: "朕在位三十二年，享年六十三年，任務歷時三個月；相隔九月，已過2020年。")
        let dates = SourceUnit(id: "dates", order: 1, chapter: "本紀", page: 9,
            text: "朕在位三十二年。時章武三年四月二十四日。遂立嗣君，改元建興。建興元年秋八月，群臣上表。")
        let book = BookProject(title: "本紀", originalName: "book.txt", sourceHash: "source", units: [duration, dates])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book, context: nil)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        session.recordSourceExcerpt(duration.id, text: duration.text)
        XCTAssertTrue(ReadingCalendarFormContext.dateMatches([ReadingCalendarFormContext.regnalYear, ReadingCalendarFormContext.commonEraDate],
            in: duration.text).isEmpty)
        XCTAssertNil(try ReadingCalendarFormContext.make(in: session))
        session.recordSourceExcerpt(dates.id, text: dates.text)
        let form = try XCTUnwrap(ReadingCalendarFormContext.make(in: session))
        XCTAssertEqual(Set(form.references.values.map(\.unitID)), ["dates"])
        XCTAssertTrue(form.references.values.contains { $0.quote.contains("章武三年四月二十四日") })
        XCTAssertTrue(form.references.values.contains { $0.quote.contains("建興元年秋八月") })
        XCTAssertTrue(form.text.contains("point与start"))
        XCTAssertTrue(form.text.contains("uncertainRange与start/end"))
        XCTAssertTrue(form.text.contains("仅填已知端"))
        XCTAssertTrue(form.text.contains("endCalendar"))
    }

    func testSingleEvidenceAndUniqueDayInsideAReadPageSaveInTheSameAttempt() async throws {
        let firstSentence = "April 16. At dawn we marked the harbour channel."
        let longPage = String(repeating: "The old harbour lay quiet.\n", count: 32) + firstSentence
        let survey = "We surveyed the southern entrance later in the day."
        let unrelated = "April 17. In the morning another crew left the harbour."
        let raw = Data([longPage, survey, unrelated].joined(separator: "\n\n").utf8)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingBook-recorded-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("log.txt")
        try raw.write(to: source)
        let repo = LibraryRepository(rootURL: folder.appendingPathComponent("library"))
        let draft = BookProject(title: "港口日记", originalName: "log.txt", sourceHash: try BookImporter.sha256(raw), units: [
            .init(id: "p", order: 0, chapter: "港口", page: 1, text: longPage),
            .init(id: "survey-proof", order: 1, chapter: "港口", page: 2, text: survey),
            .init(id: "other-crew", order: 2, chapter: "港口", page: 3, text: unrelated)
        ])
        let book = try await repo.create(draft, sourceURL: source)
        let grant = try await repo.issueChangeGrant(bookID: book.id, permissions: [.knowledge], allowedUnitIDs: Set(book.units.map(\.id)),
            requiresReceipts: false, reason: "核对月日回执")
        let proposal = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { name, data in
            let prepared = try await repo.prepareChanges(ReadingProposalTools.decode(name: name, arguments: data), grant: grant)
            let committed = try await repo.commitChanges(proposalID: prepared.id, grant: grant)
            return try JSONSerialization.data(withJSONObject: ["status": "success", "ok": true, "applied": true,
                "operationID": committed.receipt.operationID, "idMap": committed.receipt.idMap])
        }, currentProject: { try await repo.loadAll().first })
        var context = ReadingContext()
        context.queryRange = ReadingQueryRange(pageStart: 1, pageEnd: 3)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .range, in: book, context: context)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in
            XCTFail("This test supplies the recorded save receipt directly.")
            return Data()
        }, savesWorkbenchInBackground: true)
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
            project: book, hostTools: host, proposalAccess: proposal)
        _ = try query.initialSource(maximumBytes: 8_000)
        func packet(title: String = "标记港口航道", sources: [String] = ["p", "survey-proof"]) -> [String: Any] {
            ["batch": ["knowledge": [
                "events": [["id": "survey", "name": "标记港口航道", "title": title,
                            "summary": "标记港口航道", "dateText": "时间待考",
                            "placeIDs": [String](), "participantIDs": [String](),
                            "evidence": [["sourceRef": "p"], ["sourceRef": "survey-proof"]]]],
                "newEventIDs": ["survey"],
                "eventMetadata": [["eventID": "survey", "kind": "event", "sourceAnchorIDs": sources, "assertion": "explicit",
                                   "explanation": "逐字原文记录", "recordedDay": ["text": "April 16.", "role": "occurrence", "sourceAnchorID": "p"]]]
            ]]]
        }
        for (form, expectedPath) in [
            (packet(title: "改变事件名"), "/batch/knowledge/events/0/title"),
            (packet(sources: ["p", "other-crew"]), "/batch/knowledge/eventMetadata/0/sourceAnchorIDs/1")
        ] {
            do {
                _ = try await query.execute(name: "knowledge_changes_propose", arguments: form, maximumBytes: 16_000)
                XCTFail("A conflicting title or unrelated page must not be rebound.")
            } catch {
                let shapeIssues = (error as? ReadingProposalShapeError)?.issues.map { $0.mapValues { $0 as Any } }
                let evidenceIssues = (error as? ReadingProposalEvidenceError)?.issues.map { $0.mapValues { $0 as Any } }
                let issues = shapeIssues ?? (error as? ReadingToolArgumentError)?.issues
                    ?? (error as? ReadingProposalPreflightError)?.issues ?? evidenceIssues
                XCTAssertTrue(issues?.contains { $0["path"] as? String == expectedPath } == true, String(describing: error))
            }
        }
        let beforeSave = try await repo.loadAll()
        XCTAssertEqual(beforeSave.first?.events.count, 0)
        let output = try await query.execute(name: "knowledge_changes_propose", arguments: packet(), maximumBytes: 16_000)
        let receipt = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        XCTAssertEqual(receipt["redundantEventTitles"] as? Int, 1)
        XCTAssertEqual(receipt["localizedRecordedDayAnchors"] as? Int, 1)
        let retry = try await query.execute(name: "knowledge_changes_propose", arguments: packet(), maximumBytes: 16_000)
        let repeated = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(retry.utf8)) as? [String: Any])
        XCTAssertEqual(repeated["operationID"] as? String, receipt["operationID"] as? String)
        let stored = try await repo.loadAll()
        let project = try XCTUnwrap(stored.first)
        XCTAssertEqual(project.events.count, 1)
        let day = try XCTUnwrap(project.temporalKnowledge?.eventMetadata.first?.recordedDay)
        XCTAssertEqual(day.text, "April 16")
        let proof = try XCTUnwrap(project.temporalKnowledge?.anchors.first { $0.id == day.sourceAnchorID })
        XCTAssertTrue(proof.quote.contains(firstSentence))
        XCTAssertLessThan(proof.quote.count, 360)
        XCTAssertTrue(project.temporalKnowledge?.anchors.contains { $0.unitID == "survey-proof" && $0.quote == survey } == true)
        XCTAssertEqual(project.events.first?.evidence.first?.quote, longPage)
        try query.recordHostReceipt(output, tool: "knowledge_changes_propose")
        try query.recordHostReceipt(#"{"ok":true,"status":"success","saved":true,"presentationDeferred":true,"opened":false,"viewID":"board","componentTitle":"港口日记"}"#, tool: "component_show")
        let reply = try XCTUnwrap(ReadingWorkbenchReply(viewID: "board", question: "港口航道是哪天标记的？", context: nil, session: query))
        let facts = try XCTUnwrap(reply.messages.last?["content"] as? String)
        XCTAssertTrue(facts.contains("April 16（原文有月日，年份未记）"), facts)
        XCTAssertFalse(facts.contains("April 16（待核对）"))
    }

    func testSaveNewOnlyKeepsExistingFactsAndReportsTheOriginalDraftField() async throws {
        let raw = Data("The boat stood by the shore. April 16. At dawn we marked the channel.".utf8)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingBook-new-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("log.txt")
        try raw.write(to: file)
        let text = String(decoding: raw, as: UTF8.self)
        let unit = SourceUnit(id: "p", order: 0, chapter: "港口", page: 1, text: text)
        var book = BookProject(title: "港口日记", originalName: "log.txt", sourceHash: try BookImporter.sha256(raw), units: [unit])
        let old = KnowledgeEvent(id: "old", name: "等候", summary: "在岸边等候", dateText: "时间待考", evidence: [.init(unitID: unit.id, quote: "The boat stood by the shore.")])
        book.events = [old]
        let repo = LibraryRepository(rootURL: folder.appendingPathComponent("library"))
        let savedBook = try await repo.create(book, sourceURL: file)
        let grant = try await repo.issueChangeGrant(bookID: savedBook.id, permissions: [.knowledge], allowedUnitIDs: [unit.id],
            requiresReceipts: false, reason: "仅保存新增的回执")
        let access = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { name, data in
            let prepared = try ReadingProposalPreparation.prepare(name: name, arguments: data)
            var changes = try ReadingProposalTools.decode(name: name, arguments: prepared.arguments)
            changes.deferredKnowledge = prepared.deferred
            XCTAssertEqual(changes.knowledge?.events?.map(\.id), ["survey"])
            let proposal = try await repo.prepareChanges(changes, grant: grant)
            XCTAssertFalse(proposal.requiresConfirmation)
            let committed = try await repo.commitChanges(proposalID: proposal.id, grant: grant)
            return try JSONSerialization.data(withJSONObject: ["ok": true, "applied": true, "status": "success", "operationID": committed.receipt.operationID])
        }, currentProject: { try await repo.loadAll().first })
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: savedBook, context: .init(unitID: unit.id))
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: savedBook, proposalAccess: access)
        _ = try query.initialSource(maximumBytes: 6_000)
        func row(_ id: String, name: String) -> [String: Any] {
            ["id": id, "name": name, "summary": name, "dateText": "时间待考",
             "placeIDs": [String](), "participantIDs": [String](), "evidence": [["sourceRef": unit.id]]]
        }
        func proposal(_ source: String) -> [String: Any] {
            ["saveNewOnly": true, "batch": ["knowledge": [
                "newEventIDs": ["survey"], "events": [row("old", name: "待审修改"), row("survey", name: "标记航道")],
                "anchors": [["clientID": "date", "sourceRef": unit.id]],
                "eventMetadata": [
                    ["eventID": "old", "kind": "event", "assertion": "explicit", "sourceAnchorIDs": ["date"], "explanation": "改动待审"],
                    ["eventID": "survey", "kind": "event", "assertion": "explicit", "sourceAnchorIDs": [source], "explanation": "见当日日记",
                     "recordedDay": ["sourceAnchorID": "date", "text": "April 16", "role": "occurrence"]]
                ]
            ]]]
        }
        do {
            _ = try await query.execute(name: "knowledge_changes_propose", arguments: proposal("unknown"), maximumBytes: 16_000)
            XCTFail("The new row still needs valid evidence.")
        } catch let error as ReadingProposalPreflightError {
            XCTAssertEqual(error.issues.first?["path"] as? String, "/batch/knowledge/eventMetadata/1/sourceAnchorIDs/0")
        }
        _ = try await query.execute(name: "knowledge_changes_propose", arguments: proposal("date"), maximumBytes: 16_000)
        let results = try await repo.loadAll()
        let saved = try XCTUnwrap(results.first)
        XCTAssertTrue(saved.events.contains(old))
        XCTAssertEqual(saved.events.count, 2)
        XCTAssertEqual(saved.temporalKnowledge?.eventMetadata.first?.recordedDay?.text, "April 16")
        XCTAssertEqual(saved.controlledChanges?.receipts.last?.deferredKnowledge?.heldCounts, ["events": 1, "eventMetadata": 1])
        let held = try XCTUnwrap(saved.controlledChanges?.receipts.last?.deferredKnowledge)
        XCTAssertTrue(String(decoding: held.originalArguments, as: UTF8.self).contains("待审修改"))
    }

    func testSavedWorkbenchReplyUsesOneRestrictedRequestAndActualEvidence() async throws {
        let passage = SourceUnit(id: "admitted", order: 0, chapter: "前篇", page: 1, text: "時建興元年秋八月，群臣上表。")
        let hidden = SourceUnit(id: "hidden", order: 1, chapter: "續篇", page: 2, text: "不可交給本次續答的原文。")
        let book = BookProject(title: "本紀", originalName: "book.txt", sourceHash: "source", units: [passage, hidden])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: passage.id))
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in
            XCTFail("A receipt-only answer cannot run a host tool.")
            return Data()
        }, savesWorkbenchInBackground: true)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        session.recordSourceExcerpt(passage.id, text: passage.text)
        try session.recordHostReceipt(#"{"ok":true,"status":"success","viewID":"draft","saved":false,"presentationDeferred":true,"opened":false}"#, tool: "component_show")
        XCTAssertNil(session.savedBackgroundReplyRevision)
        try session.recordHostReceipt(#"{"ok":true,"status":"success","viewID":"saved","componentTitle":"继位","saved":true,"presentationDeferred":true,"opened":false}"#, tool: "component_show")
        try session.recordHostReceipt(#"{"status":"success","applied":true,"operationID":"committed"}"#, tool: "knowledge_changes_propose")
        let revision = try XCTUnwrap(session.savedBackgroundReplyRevision)
        XCTAssertEqual(revision.viewID, "saved")
        XCTAssertEqual(revision.index, 2)
        try session.recordHostReceipt(#"{"status":"success","applied":true,"replayed":true,"operationID":"committed"}"#, tool: "knowledge_changes_propose")
        XCTAssertEqual(session.savedBackgroundReplyRevision?.index, revision.index)
        let reply = try XCTUnwrap(try ReadingWorkbenchReply(viewID: revision.viewID, question: "解读群臣上表。", context: nil, session: session))
        let settings = ProviderSettings(baseURL: "https://api.deepseek.com/v1", model: "deepseek-flash")
        let reader = AIReader(transport: { prepared in
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(prepared.request.httpBody)) as? [String: Any])
            XCTAssertNil(wire["tools"])
            XCTAssertEqual(wire["reasoning_effort"] as? String, "max")
            let messages = try XCTUnwrap(wire["messages"] as? [[String: String]])
            let text = messages.compactMap { $0["content"] }.joined(separator: "\n")
            XCTAssertTrue(text.contains("解读群臣上表。") && text.contains("「继位」已在后台保存") && text.contains(passage.text))
            XCTAssertFalse(text.contains(hidden.text) || text.contains("operationID") || text.contains("lastSavedWorkbench"))
            return ProviderClient.Result(message: .init(role: "assistant", content: "建興元年秋八月，群臣上表。[unit:admitted]", refusal: nil, tool_calls: nil, reasoning_content: nil),
                finishReason: "stop", tokenCost: 30)
        })
        let answer = try await reader.completeWorkbenchReply(reply, snapshot: snapshot, settings: settings, apiKey: "sandbox-test")
        XCTAssertEqual(answer.evidence, [Evidence(unitID: passage.id, quote: passage.text)])
        let requestCount = await reader.requestCount
        XCTAssertEqual(requestCount, 1)
        let bad = ProviderClient.Result(message: .init(role: "assistant", content: "未读正文。[unit:hidden]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 30)
        XCTAssertThrowsError(try reply.answer(bad, snapshot: snapshot))
        let leaked = ProviderClient.Result(message: .init(role: "assistant",
            content: "成果已经保存。<tool_call><function=save><parameter=text>未核对的内容</parameter></function></tool_call>",
            refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 30)
        let fallback = try reply.answer(leaked, snapshot: snapshot)
        XCTAssertEqual(fallback.evidence, answer.evidence)
        XCTAssertTrue(fallback.content.contains("「继位」已在后台保存"))
        XCTAssertTrue(fallback.content.contains("[unit:admitted]") && fallback.pendingWorkbench?.rendererID == "saved")
        XCTAssertFalse(fallback.content.contains("<tool_call>") || fallback.content.contains("未核对的内容"))
        let correctingReader = AIReader(transport: { prepared in
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(prepared.request.httpBody)) as? [String: Any])
            XCTAssertNil(wire["tools"])
            XCTAssertEqual(wire["reasoning_effort"] as? String, "max")
            let messages = try XCTUnwrap(wire["messages"] as? [[String: String]])
            let repair = messages.first { $0["content"]?.hasPrefix("出处核对结果") == true }
            if let repair {
                XCTAssertTrue(repair["content"]?.contains("hidden") == true)
                return ProviderClient.Result(message: .init(role: "assistant", content: "群臣上表。[unit:admitted]",
                    refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 30)
            }
            return bad
        })
        let corrected = try await correctingReader.completeWorkbenchReply(reply, snapshot: snapshot, settings: settings, apiKey: "sandbox-test")
        let repairRequests = await correctingReader.requestCount
        XCTAssertEqual(repairRequests, 2)
        XCTAssertEqual(corrected.evidence, answer.evidence)
    }

    func testPausedWorkbenchReplyRestoresItsScopeAndDoesNotOverwriteChangedLayoutOrAnAnswer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingReply-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let body = "放船过滩。"
        let raw = Data(body.utf8), original = directory.appendingPathComponent("book.txt")
        try raw.write(to: original)
        let unit = SourceUnit(id: "page", order: 0, chapter: "行记", page: 1, text: body)
        var book = BookProject(title: "行记", originalName: "book.txt", sourceHash: try BookImporter.sha256(raw), units: [unit])
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.chronologyTemplateID))
        let view = ViewDefinition(id: "board", title: "行记进程", kind: .cards, rendererID: "reading.composition", composition: definition)
        book.views = [view]
        let context = ReadingContext(unitID: unit.id)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: context).withContextIdentity("original-chat")
        var question = ChatMessage(id: "question", role: "user", content: "整理这段行记。")
        question.readingContext = try ReadingChatContext(snapshot: snapshot, avoidsSpoilers: true)
        book.chats = [question]
        let repo = LibraryRepository(rootURL: directory.appendingPathComponent("library"))
        book = try await repo.create(book, sourceURL: original)
        let revision = try ReadingComponentLayout.revision(view)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        session.recordSourceExcerpt(unit.id, text: body)
        let reply = try XCTUnwrap(try ReadingWorkbenchReply(viewID: view.id, question: question.content,
            context: context, session: session, layoutRevision: revision))
        let model = ProviderSettings(baseURL: "https://example.invalid/v1", model: "reader-model")
        let checkpoint = try XCTUnwrap(try ReadingWorkbenchReplyCheckpoint(reply: reply, questionID: question.id,
            snapshot: snapshot, context: context, settings: model))
        var memory = BookWorkspaceMemory(bookID: book.id, sourceHash: book.sourceHash)
        memory.pendingWorkbenchReply = checkpoint
        let decoded = try JSONDecoder().decode(BookWorkspaceMemory.self, from: JSONEncoder().encode(memory))
        let reloaded = try XCTUnwrap(decoded.pendingWorkbenchReply)
        XCTAssertEqual(reloaded, checkpoint)
        XCTAssertTrue(reloaded.matchesService(model))
        XCTAssertFalse(reloaded.matchesService(.init(baseURL: model.baseURL, model: "other")))
        let prepared = try await repo.prepareWorkbenchReply(reloaded)
        XCTAssertTrue(prepared.snapshot.sharesReadingScope(with: snapshot))
        XCTAssertEqual(prepared.reply.scopeFingerprint, prepared.snapshot.scopeFingerprint)

        let modelResult = ProviderClient.Result(message: .init(role: "assistant", content: "放船过滩。[unit:page]",
            refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 40)
        let answer = try prepared.reply.answer(modelResult, snapshot: prepared.snapshot)
        var changedDefinition = definition
        changedDefinition.parts[0].title = "新的进程"
        let changed = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: revision, layout: nil, composition: changedDefinition)
        do {
            _ = try await repo.commitWorkbenchReply(answer, checkpoint: reloaded)
            XCTFail("A pending answer cannot describe the superseded layout.")
        } catch let error as ReadingError {
            XCTAssertTrue(error.localizedDescription.contains("已修改"))
        }
        _ = try await repo.updateReadingComponentLayout(bookID: book.id, sourceHash: book.sourceHash, viewID: view.id,
            expectedRevision: ReadingComponentLayout.revision(changed.view), layout: nil, restore: true)
        let saved = try await repo.commitWorkbenchReply(answer, checkpoint: reloaded)
        XCTAssertEqual(saved.chats.map(\.id), [question.id, answer.id])
        XCTAssertEqual(saved.units, book.units)
        do {
            _ = try await repo.prepareWorkbenchReply(reloaded)
            XCTFail("The same checkpoint cannot answer a second time.")
        } catch let error as ReadingError {
            XCTAssertTrue(error.localizedDescription.contains("已回答"))
        }
    }

    func testExactDuplicateEvidenceCoalescesButDifferentSourceIDsSurvive() throws {
        let payload = Data(#"{"batch":{"knowledge":{"events":[{"id":"e","evidence":[{"unitID":"a","quote":"同句"},{"unitID":"a","quote":"同句"},{"unitID":"b","quote":"同句"}]},{"id":"f","evidence":{"unitID":"a","quote":"同句"}}]}}}"#.utf8)
        let compact = try ReadingProposalPreparation.normalizeRecords(in: payload, name: "knowledge_changes_propose")
        XCTAssertEqual(compact.duplicates, 1)
        XCTAssertEqual(compact.wrapped, 1)
        let result = try XCTUnwrap(try JSONSerialization.jsonObject(with: compact.data) as? [String: Any])
        let batch = try XCTUnwrap(result["batch"] as? [String: Any])
        let changes = try XCTUnwrap(batch["knowledge"] as? [String: Any])
        let rows = try XCTUnwrap(changes["events"] as? [[String: Any]])
        let proof = try XCTUnwrap(rows.first?["evidence"] as? [[String: String]])
        XCTAssertEqual(proof.compactMap { $0["unitID"] }, ["a", "b"])
    }

    func testCalendarReviewRejectsTheOccurrenceClaimBeforeAnyWrite() async throws {
        let p = SourceUnit(id: "planned", order: 0, chapter: "前", page: 1, text: "約定三月初四日渡江。")
        let q = SourceUnit(id: "actual", order: 1, chapter: "後", page: 2, text: "次日，眾人渡江。")
        var book = BookProject(title: "渡江", originalName: "book.txt", sourceHash: "hash", units: [p, q])
        PluginEngine.seed(&book)
        book.events = [.init(id: "cross", name: "渡江", evidence: [.init(unitID: q.id, quote: q.text)])]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let proposal = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { name, data in
            let reviewed = try ReadingProposalTools.decode(name: name, arguments: data)
            XCTAssertEqual(reviewed.knowledge?.eventMetadata?.first?.extent?.assertion, .inferred,
                "An explicit date rejected by the independent reviewer must not reach the host.")
            return Data(#"{"ok":true,"applied":true,"status":"success"}"#.utf8)
        })
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, proposalAccess: proposal)
        let read = try await query.execute(name: "source_read", arguments: ["ids": [p.id, q.id]], maximumBytes: 5_000)
        _ = try query.modelSourceReadText(read)
        func arguments(_ assertion: KnowledgeAssertion, uncertainty: TemporalUncertainty) -> [String: Any] {
            let claim: [String: Any] = ["eventID": "cross", "kind": "event", "sourceAnchorIDs": ["premise"], "assertion": "explicit", "explanation": "",
                "extent": ["sourceText": "約定三月初四日渡江", "calendar": "甲历", "start": ["year": 4, "month": 3, "day": 4],
                    "precision": "day", "uncertainty": uncertainty.rawValue, "kind": "point", "assertion": assertion.rawValue,
                    "explanation": "按约定和次日推得渡江日期。"]]
            return ["batch": ["knowledge": ["anchors": [["clientID": "premise", "sourceRef": p.id]], "eventMetadata": [claim]]]]
        }
        func review(_ packet: ReadingCalendarWriteReview) throws -> [[String: Any]] {
            XCTAssertTrue(packet.missingEvidenceIssues.isEmpty)
            XCTAssertEqual(packet.claims.first?.dateSources.first?.unitID, p.id)
            XCTAssertEqual(packet.claims.first?.eventSources.first?.unitID, q.id)
            let response = ProviderClient.Result(message: .init(role: "assistant",
                content: #"{"results":[{"key":"date-0","status":"inferred_only","reason":"原文只记约定。"}]}"#,
                refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 40)
            return try packet.issues(response)
        }
        do {
            _ = try await query.execute(name: "knowledge_changes_propose", arguments: arguments(.explicit, uncertainty: .exact),
                maximumBytes: 16_000, reviewDates: review)
            XCTFail("The pending date must remain unsaved.")
        } catch let error as ReadingProposalPreflightError {
            XCTAssertEqual(error.issues.first?["path"] as? String, "/batch/knowledge/eventMetadata/0/extent/assertion", String(describing: error.issues))
            XCTAssertEqual(query.lastRepairDraft?.tool, "knowledge_changes_propose")
        }
        let accepted = try await query.execute(name: "knowledge_changes_propose", arguments: arguments(.inferred, uncertainty: .approximate),
            maximumBytes: 16_000, reviewDates: review)
        let receipt = try JSONSerialization.jsonObject(with: Data(accepted.utf8)) as? [String: Any]
        XCTAssertEqual(receipt?["applied"] as? Bool, true)
    }

    func testRegnalMonthCannotBeRelabelledAsGregorianBeforeReview() async throws {
        let context = SourceUnit(id: "era", order: 0, chapter: "前", page: 1, text: "時改承安九年，為景明元年。")
        let event = SourceUnit(id: "event", order: 1, chapter: "後", page: 2, text: "是年冬十月，自北門出發。")
        var book = BookProject(title: "紀事", originalName: "book.txt", sourceHash: "hash", units: [context, event])
        PluginEngine.seed(&book)
        book.events = [.init(id: "depart", name: "自北門出發", evidence: [.init(unitID: event.id, quote: event.text)])]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let access = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { name, data in
            let changes = try ReadingProposalTools.decode(name: name, arguments: data)
            let date = changes.knowledge?.eventMetadata?.first?.extent
            XCTAssertEqual(date?.calendar, "景明")
            XCTAssertEqual(date?.start, .init(year: 1, month: 10))
            return Data(#"{"ok":true,"status":"success","applied":true}"#.utf8)
        })
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
            project: book, proposalAccess: access)
        let read = try await session.execute(name: "source_read", arguments: ["ids": [context.id, event.id]], maximumBytes: 5_000)
        _ = try session.modelSourceReadText(read)
        func draft(_ calendar: String, year: Int, includesEra: Bool = true) -> [String: Any] {
            let date: [String: Any] = ["calendar": calendar, "start": ["year": year, "month": 10],
                "sourceText": "是年冬十月", "precision": "month", "assertion": "explicit", "uncertainty": "exact", "kind": "point"]
            let metadata: [String: Any] = ["eventID": "depart", "kind": "event", "assertion": "explicit", "explanation": "",
                "sourceAnchorIDs": includesEra ? ["era-proof", "event-proof"] : ["event-proof"], "extent": date]
            return ["batch": ["knowledge": ["anchors": [
                ["clientID": "era-proof", "sourceRef": context.id], ["clientID": "event-proof", "sourceRef": event.id]
            ], "eventMetadata": [metadata]]]]
        }
        do {
            _ = try await session.execute(name: "knowledge_changes_propose", arguments: draft("公曆", year: 304),
                maximumBytes: 16_000, reviewDates: { _ in
                    XCTFail("The unsupported calendar should be rejected before any model review.")
                    return []
                })
            XCTFail("The unsupported conversion must remain an unsaved draft.")
        } catch let error as ReadingProposalPreflightError {
            let issue = try XCTUnwrap(error.issues.first)
            XCTAssertEqual(issue["path"] as? String, "/batch/knowledge/eventMetadata/0/extent/calendar")
            XCTAssertEqual(issue["kind"] as? String, "calendar_source_mismatch")
            XCTAssertTrue((issue["originalYearPhrases"] as? [String])?.contains("為景明元年") == true)
            XCTAssertEqual(session.lastRepairDraft?.tool, "knowledge_changes_propose")
        }
        for (calendar, includesEra) in [("景明", false), ("永寧", true)] {
            do {
                _ = try await session.execute(name: "knowledge_changes_propose", arguments: draft(calendar, year: 1, includesEra: includesEra),
                    maximumBytes: 16_000, reviewDates: { _ in
                        XCTFail("An unattested era should be rejected before model review.")
                        return []
                    })
                XCTFail("The era has no source anchor for this claim.")
            } catch let error as ReadingProposalPreflightError {
                let issue = try XCTUnwrap(error.issues.first)
                XCTAssertEqual(issue["path"] as? String, "/batch/knowledge/eventMetadata/0/extent/calendar")
                XCTAssertEqual(issue["kind"] as? String, "calendar_source_missing")
                XCTAssertEqual(issue["currentValue"] as? String, calendar)
                XCTAssertEqual((issue["previouslyReadYearSources"] as? [[String: String]])?.first,
                               ["sourceRef": context.id, "quote": "為景明元年"])
                XCTAssertEqual(session.lastRepairDraft?.tool, "knowledge_changes_propose")
            }
        }
        let result = try await session.execute(name: "knowledge_changes_propose", arguments: draft("景明", year: 1),
            maximumBytes: 16_000, reviewDates: { packet in
                XCTAssertTrue(packet.unsupportedConversionIssues.isEmpty)
                let corrected = ProviderClient.Result(message: .init(role: "assistant", content: #"{"results":[{"key":"date-0","status":"calendar_mismatch","reason":"请对照原书纪年。"}]}"#,
                    refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 40)
                XCTAssertEqual(try packet.issues(corrected).first?["path"] as? String, "/batch/knowledge/eventMetadata/0/extent/calendar")
                return []
            })
        XCTAssertTrue(result.contains(#""applied":true"#))
    }

    func testPartialDateRepairReusesExactProofAndMovesTheOldVerdictToItsCurrentPath() throws {
        let unit = SourceUnit(id: "source", order: 0, chapter: "序", page: 1,
            text: "景和二年七月，隊伍啟程。前後相記，至八月入城。")
        var book = BookProject(title: "紀事", originalName: "book.txt", sourceHash: "test", units: [unit])
        let first = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: unit.id,
            quote: "景和二年七月，隊伍啟程", in: book)
        let second = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: unit.id,
            quote: "至八月入城", in: book)
        book.events = [.init(id: "depart", name: "啟程", evidence: [.init(unitID: unit.id, quote: first.quote)]),
                       .init(id: "arrive", name: "入城", evidence: [.init(unitID: unit.id, quote: second.quote)])]
        book.temporalKnowledge = .init(anchors: [first, second])
        let scope = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var session = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: book)
        session.recordSourceExcerpt(unit.id, text: unit.text)
        let july = TemporalExtent(calendar: "景和", start: .init(year: 2, month: 7), precision: .month, uncertainty: .exact, assertion: .explicit)
        let departure = EventTemporalMetadata(eventID: "depart", extent: july, sourceAnchorIDs: [first.id], assertion: .explicit)
        var arrival = EventTemporalMetadata(eventID: "arrive", extent: july, sourceAnchorIDs: [second.id], assertion: .explicit)
        func draft(_ rows: [EventTemporalMetadata]) throws -> Data {
            let encoded = try JSONEncoder().encode(ControlledChangeBatch(knowledge: .init(eventMetadata: rows)))
            let batch = try JSONSerialization.jsonObject(with: encoded)
            return try JSONSerialization.data(withJSONObject: ["batch": batch])
        }
        let initial = try XCTUnwrap(session.calendarWriteReview(in: draft([departure, arrival])))
        let response = ProviderClient.Result(message: .init(role: "assistant",
            content: #"{"results":[{"key":"date-0","status":"supported","reason":"原文支持","witness":{"role":"occurrence","source":"q1","clause":"景和二年七月，隊伍啟程","dateText":"景和二年七月"}},{"key":"date-1","status":"unsupported","fields":["start.month","sourceText"],"reason":"月份和引文有误"}]}"#,
            refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 40)
        var memory = ReadingCalendarWriteReview.ReviewMemory()
        memory.remember(try initial.findings(response), for: initial)
        let reordered = try XCTUnwrap(session.calendarWriteReview(in: draft([arrival, departure])))
        XCTAssertTrue(memory.pending(in: reordered).claims.isEmpty)
        let failed = memory.issues(in: reordered)
        XCTAssertEqual(failed.compactMap { $0["path"] as? String }, [
            "/batch/knowledge/eventMetadata/0/extent/start/month", "/batch/knowledge/eventMetadata/0/extent/sourceText"])
        let accepted = ["/batch/knowledge/eventMetadata/1/extent"]
        XCTAssertEqual(failed.first?["verifiedDatePaths"] as? [String], accepted)
        var kept = ReadingToolDraft(tool: "knowledge_changes_propose", arguments: try draft([arrival, departure]))
        kept.verifiedDatePaths = accepted
        XCTAssertThrowsError(try kept.applying(["draftID": kept.id, "edits": [
            ["operation": "set", "path": accepted[0] + "/start/month", "value": 6]
        ]]))
        XCTAssertNoThrow(try kept.applying(["draftID": kept.id, "edits": [
            ["operation": "set", "path": "/batch/knowledge/eventMetadata/0/extent/start/month", "value": 8]
        ]]))
        book.events[0].summary = "只整理说明文字。"
        session.project = book
        arrival.extent?.start?.month = 8
        let retried = try XCTUnwrap(session.calendarWriteReview(in: draft([arrival, departure])))
        XCTAssertEqual(memory.pending(in: retried).claims.map(\.event), ["入城"])
        XCTAssertTrue(memory.issues(in: retried).isEmpty)
        XCTAssertEqual(ReadingCalendarWriteReview.ReviewMemory().pending(in: retried).claims.count, 2)
        book.temporalKnowledge?.eventMetadata = [departure]
        session.project = book
        let stored = try XCTUnwrap(session.calendarWriteReview(in: draft([departure])))
        XCTAssertTrue(stored.claims.isEmpty)
        XCTAssertEqual(memory.reused(in: stored).map(\.basis), [.saved])
        var changedSource = departure
        changedSource.sourceAnchorIDs = [first.id, second.id]
        let revised = try XCTUnwrap(session.calendarWriteReview(in: draft([changedSource])))
        XCTAssertEqual(memory.pending(in: revised).claims.count, 1, "An unchanged date with changed provenance still requires a review.")
    }

    func testCalendarReviewSharesExactExcerptsAndAcceptsOnlyTheIndependentlyApprovedCorrection() throws {
        let unit = SourceUnit(id: "page", order: 0, chapter: "前篇", page: 1, lineStart: 10, lineEnd: 12,
            text: "📖時在景和二年，\r\n約於七月同歸。\r\n至期登舟，入城。")
        var book = BookProject(title: "紀事", originalName: "book.txt", sourceHash: "test", units: [unit])
        let evidence = Evidence(unitID: unit.id, quote: unit.text)
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: unit.id, quote: unit.text, in: book)
        let addedAnchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: unit.id, quote: "至期登舟", in: book)
        book.events = [.init(id: "sail", name: "登舟", evidence: [evidence]), .init(id: "plan", name: "約期", evidence: [evidence])]
        book.temporalKnowledge = .init(anchors: [anchor, addedAnchor])
        let scope = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var session = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: book)
        session.recordSourceExcerpt(unit.id, text: unit.text)
        let july = TemporalExtent(calendar: "景和", start: .init(year: 2, month: 7), precision: .month, uncertainty: .approximate, assertion: .explicit)
        let plan = EventTemporalMetadata(eventID: "plan", extent: july, sourceAnchorIDs: [anchor.id], assertion: .explicit)
        var sail = EventTemporalMetadata(eventID: "sail", extent: july, sourceAnchorIDs: [anchor.id], assertion: .explicit)
        func review() throws -> ReadingCalendarWriteReview {
            let data = try JSONEncoder().encode(ControlledChangeBatch(knowledge: .init(eventMetadata: [sail, plan])))
            let batch = try JSONSerialization.jsonObject(with: data)
            return try XCTUnwrap(session.calendarWriteReview(in: JSONSerialization.data(withJSONObject: ["batch": batch])))
        }
        func response(_ body: String) -> ProviderClient.Result {
            .init(message: .init(role: "assistant", content: body, refusal: nil, tool_calls: nil, reasoning_content: nil),
                  finishReason: "stop", tokenCost: 50)
        }
        let initial = try review()
        let content = try XCTUnwrap(try initial.messages.last?["content"] as? String)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
        XCTAssertEqual(payload["sources"] as? [String: [String: String]], ["q1": ["unitID": unit.id, "quote": unit.text]])
        let rows = try XCTUnwrap(payload["claims"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["dateSources"] as? [String] }, [["q1"], ["q1"]])
        XCTAssertEqual(rows.map { $0["eventSources"] as? [String] }, [["q1"], ["q1"]])
        XCTAssertTrue(rows.allSatisfy { $0["assertion"] == nil && $0["path"] == nil })
        let approved = "前文約在景和二年七月，後以「至期」承接登舟，可推知月份。"
        let agreement = #"{"key":"date-1","status":"supported","reason":"原文明記約期。","witness":{"role":"agreement","source":"q1","clause":"約於七月同歸","dateText":"七月"}}"#
        let findings = try initial.findings(response(#"{"results":[{"key":"date-0","status":"inferred_only","reason":"\#(approved)","eventPassage":{"source":"q1","clause":"至期登舟"},"datePassage":{"source":"q1","clause":"約於七月同歸"}},\#(agreement)]}"#))
        let origin = UUID()
        var memory = ReadingCalendarWriteReview.ReviewMemory()
        memory.remember(findings, for: initial, requestID: origin)
        let issues = memory.issues(in: initial)
        XCTAssertEqual(issues.compactMap { ($0["suggestedEdit"] as? [String: String])?["value"] }, ["inferred", approved])
        XCTAssertEqual(issues.first?["verifiedDatePaths"] as? [String], [initial.claims[1].path])
        sail.extent?.assertion = .inferred
        sail.extent?.explanation = approved
        let corrected = try review()
        XCTAssertTrue(memory.pending(in: corrected).claims.isEmpty)
        XCTAssertTrue(memory.issues(in: corrected).isEmpty)
        XCTAssertEqual(memory.reused(in: corrected).map(\.basis), [.approvedBounds, .reviewed])
        XCTAssertEqual(memory.reused(in: corrected).map(\.title), ["登舟", "約期"])
        XCTAssertEqual(memory.reused(in: corrected).map(\.reviewRequestID), [origin, origin])
        XCTAssertEqual(memory.reused(in: corrected).map(\.reviewItemID), ["date-0", "date-1"])
        let decisions = initial.reviewItems(for: findings, in: book)
        XCTAssertEqual(decisions.map(\.decision), [.inferredDate, .recordedAgreement])
        XCTAssertEqual(decisions.map(\.id), ["date-0", "date-1"])
        XCTAssertEqual(decisions.first?.reason, approved)
        let inferred = try XCTUnwrap(decisions.first)
        XCTAssertEqual(inferred.sources.map(\.role), [.event, .date])
        let separatePassages = inferred.sources.compactMap { $0.resolve(in: book) }
        XCTAssertEqual(separatePassages.map(\.quote), ["至期登舟", "約於七月同歸"])
        XCTAssertEqual(separatePassages.map { unit.locator(for: $0) }, ["第 1 页 · 行 12", "第 1 页 · 行 11"])
        let invalidPassages = try initial.findings(response(#"{"results":[{"key":"date-0","status":"inferred_only","reason":"\#(approved)","eventPassage":{"source":"q2","clause":"至期登舟"},"datePassage":{"source":"q1","clause":"約於八月同歸"}},\#(agreement)]}"#))
        XCTAssertEqual(initial.reviewItems(for: invalidPassages, in: book).first?.sources.compactMap { $0.resolve(in: book)?.quote }, [unit.text])
        let agenda = try XCTUnwrap(decisions.last?.sources.first)
        XCTAssertEqual(agenda.resolve(in: book)?.quote, "約於七月同歸")
        var changedBook = book
        changedBook.units[0].text += "增補。"
        XCTAssertNil(agenda.resolve(in: changedBook), "Changed source text must not reopen an old anchor as exact.")
        let trace = AIRequestHistoryRecord(id: UUID().uuidString, title: "紀事", number: 4, startedAt: Date(), finishedAt: Date(),
            status: "returned", reasoningCharacters: 0, answerCharacters: 0, purpose: .review,
            reusedDates: memory.reused(in: corrected), calendarReviewItems: decisions)
        let decoded = try JSONDecoder().decode(AIRequestHistoryRecord.self, from: JSONEncoder().encode(trace))
        XCTAssertEqual(decoded.reusedDates?.map(\.reviewRequestID), [origin, origin])
        XCTAssertEqual(decoded.calendarReviewItems, decisions)
        XCTAssertEqual(decoded.calendarReviewItems?.last?.sources.first?.resolve(in: book)?.quote, "約於七月同歸")
        let legacy = try JSONDecoder().decode(AICalendarDateReuse.self,
            from: Data(#"{"eventID":"sail","title":"登舟","date":"七月","basis":"reviewed"}"#.utf8))
        XCTAssertNil(legacy.reviewRequestID)
        XCTAssertNil(legacy.reviewItemID)
        XCTAssertEqual(ReadingCalendarWriteReview.ReviewMemory().pending(in: corrected).claims.count, 2)
        sail.extent?.explanation = approved + "另據史書，實為確切日期。"
        XCTAssertEqual(try memory.pending(in: review()).claims.map(\.event), ["登舟"])
        sail.extent?.explanation = approved
        sail.sourceAnchorIDs.append(addedAnchor.id)
        XCTAssertEqual(try memory.pending(in: review()).claims.map(\.event), ["登舟"])
        sail.sourceAnchorIDs.removeLast()
        sail.extent?.start?.month = 8
        XCTAssertEqual(try memory.pending(in: review()).claims.map(\.event), ["登舟"])

        let inconsistent = try initial.findings(response(#"{"results":[{"key":"date-0","status":"inferred_only","reason":"月份有误。","fields":["start.month"]},\#(agreement)]}"#))
        var unsettled = ReadingCalendarWriteReview.ReviewMemory()
        unsettled.remember(inconsistent, for: initial)
        XCTAssertEqual(unsettled.issues(in: initial).compactMap { $0["path"] as? String }, [initial.claims[0].path + "/start/month"])
        XCTAssertEqual(unsettled.pending(in: corrected).claims.map(\.event), ["登舟"])
    }

    func testDirectDateWitnessCannotBorrowTheDateOfAnAgreementOrEarlierAction() throws {
        let passage = Evidence(unitID: "p", quote: "景和二年，擇於七月初五日行禮。至期行禮。至八月初一，眾人依約\n入城。")
        let earlier = Evidence(unitID: "q", quote: "景和二年九月初三，眾人至驛，次日渡河。")
        let titles = ["行禮", "行禮", "約定行禮日期", "眾人入城", "渡河", "行禮", "行禮", "行禮", "行禮"]
        let packet = ReadingCalendarWriteReview(claims: titles.enumerated().map { index, title in
            .init(key: "d\(index)", fingerprint: "f\(index)", classificationBasis: "f\(index)", eventID: "e\(index)", date: "test",
                event: title, start: nil, end: nil, calendar: nil, endCalendar: nil, precision: .day, kind: .point,
                assertion: .explicit, uncertainty: .exact, explanation: nil, sourceText: "", dateSources: [passage, earlier],
                eventSources: [index == 4 ? earlier : passage], path: "/batch/knowledge/eventMetadata/\(index)/extent")
        })
        let evidence = [
            ("occurrence", "q1", "七月初五日行禮", "七月初五日"), // omitted scheduling verb
            ("occurrence", "q1", "至期行禮", "至期"),
            ("agreement", "q1", "擇於七月初五日行禮", "七月初五日"),
            ("occurrence", "q1", "至八月初一，眾人依約入城", "八月初一"),
            ("occurrence", "q2", "九月初三，眾人至驛，次日渡河", "九月初三"),
            ("agreement", "q1", "擇於七月初五日行禮", "七月初五日"), // wrong action
            ("occurrence", "q2", "九月初三，眾人至驛", "九月初三"), // admissible date premise, unrelated event
            ("occurrence", "q1", "七月初五日，眾人行禮", "七月初五日"), // invented excerpt
            ("relative", "q1", "至期行禮", "至期") // malformed proof stays local to this row
        ]
        let rows = evidence.enumerated().map { index, item in
            ["key": "d\(index)", "status": "supported", "reason": "原文明示",
             "witness": ["role": item.0, "source": item.1, "clause": item.2, "dateText": item.3]] as [String: Any]
        }
        let returned = try JSONSerialization.data(withJSONObject: ["results": rows])
        let response = ProviderClient.Result(message: .init(role: "assistant", content: String(decoding: returned, as: UTF8.self),
            refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 100)
        let findings = try packet.findings(response)
        XCTAssertEqual(findings.values.filter { $0.status == .supported }.map(\.key).sorted(), ["d2", "d3"])
        XCTAssertEqual(try packet.issues(response).compactMap { $0["path"] as? String },
            [0, 1, 4, 5, 6, 7, 8].map { "/batch/knowledge/eventMetadata/\($0)/extent/assertion" })
    }

    func testDateShapeFeedbackAlsoReportsIndependentQuotationError() throws {
        let unit = SourceUnit(id: "page", order: 0, chapter: "前篇", page: 1, text: "景和二年七月，行人歸。")
        var book = BookProject(title: "紀事", originalName: "book.txt", sourceHash: "test", units: [unit])
        let evidence = Evidence(unitID: unit.id, quote: unit.text)
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: "test", unitID: unit.id, quote: unit.text, in: book)
        book.events = [.init(id: "arrive", name: "歸", evidence: [evidence])]
        book.temporalKnowledge = .init(anchors: [anchor])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        session.recordSourceExcerpt(unit.id, text: unit.text)
        let extent: [String: Any] = ["calendar": "景和", "year": 2, "month": 7, "sourceText": "景和二年八月",
                                  "precision": "month", "assertion": "inferred", "uncertainty": "approximate",
                                  "kind": "point", "explanation": "据前文纪年。"]
        let row: [String: Any] = ["eventID": "arrive", "kind": "event", "assertion": "explicit",
            "explanation": "", "sourceAnchorIDs": [anchor.id],
            "inferredDate": ["extent": extent, "sourceAnchorIDs": [anchor.id]]]
        let wire: [String: Any] = ["batch": ["knowledge": ["eventMetadata": [row]]]]
        let data = try JSONSerialization.data(withJSONObject: wire)
        do {
            _ = try session.preflightProposal(name: "knowledge_changes_propose", data: data)
            XCTFail("The draft still needs explicit repair.")
        } catch let error as ReadingProposalShapeError {
            let base = "/batch/knowledge/eventMetadata/0/inferredDate/extent"
            XCTAssertEqual(error.suggestedEdits.first?["path"] as? String, base + "/start")
            let related = ReadingQueryFeedback.proposalIssues(error.relatedDateIssues, arguments: wire)
            XCTAssertTrue(related.contains { $0["path"] as? String == base + "/sourceText" })
            let draft = ReadingToolDraft(tool: "knowledge_changes_propose", arguments: data)
            let edits = error.suggestedEdits + [["operation": "set", "path": base + "/sourceText", "value": "景和二年七月"]]
            let patched = try draft.applying(["draftID": draft.id, "edits": edits])
            XCTAssertNoThrow(try session.preflightProposal(name: "knowledge_changes_propose", data: JSONSerialization.data(withJSONObject: patched)))
        }
    }

    func testDateFeedbackOffersOneLiteralRepairForTheAnchorAndTimePhrase() throws {
        let original = "景和二年七\n月"
        let collapsed = "景和二年七月"
        let unit = SourceUnit(id: "page", order: 0, chapter: "紀", page: 1, text: original + "，行人歸。")
        var book = BookProject(title: "紀事", originalName: "book.txt", sourceHash: "test", units: [unit])
        book.events = [.init(id: "arrive", name: "歸", evidence: [.init(unitID: unit.id, quote: unit.text)])]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        session.recordSourceExcerpt(unit.id, text: unit.text)
        let raw: [String: Any] = ["batch": ["knowledge": ["anchors": [
            ["clientID": "original", "unitID": unit.id, "quote": collapsed]
        ], "eventMetadata": [["eventID": "arrive", "kind": "event", "assertion": "explicit", "explanation": "",
            "sourceAnchorIDs": ["original"], "inferredDate": ["sourceAnchorIDs": ["original"], "extent": [
                "calendar": "景和", "year": 2, "month": 7, "sourceText": collapsed, "precision": "month",
                "assertion": "inferred", "uncertainty": "approximate", "kind": "point", "explanation": "據前文。"
            ]]
        ]]]]]
        let data = try JSONSerialization.data(withJSONObject: raw)
        do {
            _ = try session.preflightProposal(name: "knowledge_changes_propose", data: data)
            XCTFail("The original draft should receive one combined repair.")
        } catch let error as ReadingProposalShapeError {
            let quoteEdits = error.relatedDateIssues.flatMap { $0["suggestedEdits"] as? [[String: Any]] ?? [] }
            XCTAssertEqual(quoteEdits.count, 2)
            XCTAssertEqual(quoteEdits.compactMap { $0["value"] as? String }, [original, original])
            let draft = ReadingToolDraft(tool: "knowledge_changes_propose", arguments: data)
            let repaired = try draft.applying(["draftID": draft.id, "edits": error.suggestedEdits + quoteEdits])
            XCTAssertNoThrow(try session.preflightProposal(name: "knowledge_changes_propose", data: JSONSerialization.data(withJSONObject: repaired)))
        }
    }
}
