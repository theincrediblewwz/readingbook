import Foundation
import XCTest
@testable import ReadingCore

final class ReadingQueryFeedbackTests: XCTestCase {
    func testAutomaticCorrectionHasItsOwnOriginAndDoesNotBecomeAReaderTurn() throws {
        let text = "仅本次已提供的正文可引用，已保存成果保留。"
        let row = ReadingQueryFeedback.correctionMessage(text)
        XCTAssertEqual(row["role"] as? String, "system")
        let content = try XCTUnwrap(row["content"] as? String)
        XCTAssertTrue(content.contains(text))
        XCTAssertTrue(content.contains("不是读者的新发言"))
        XCTAssertTrue(content.contains("授权不变"))
        XCTAssertTrue(content.contains("不要把软件反馈归于读者"))
        XCTAssertTrue(content.contains("实际未完成"))
    }
    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
    private func fixture(records: Bool = false, identity: Bool = false) -> BookProject {
        var book = BookProject(title: "范围反馈合成回归", originalName: "fixture.txt", sourceHash: "feedback-test", units: [
            .init(id: "past", order: 0, chapter: "前文", page: 1, text: "林青从旧城出发。"),
            .init(id: "current", order: 1, chapter: "当前", page: 2, text: "林青在清溪渡等候商队。"),
            .init(id: "future", order: 2, chapter: "后文", page: 3, text: "隐秘城池藏在深山。")])
        PluginEngine.seed(&book)
        book.entities = [.init(id: "hidden", typeID: "place", name: "隐秘城池", latitude: 40, longitude: 120, evidence: [.init(unitID: "future", quote: book.units[2].text)])]
        if records { book.entities.append(.init(id: "ferry", typeID: "place", name: "清溪渡", latitude: 30, longitude: 110, evidence: [.init(unitID: "current", quote: book.units[1].text)])) }
        if identity { book.entities.append(.init(id: "traveler", typeID: "person", name: "林青", summary: "从旧城出发", evidence: [.init(unitID: "past", quote: book.units[0].text)])) }
        return book
    }
    private func session(_ book: BookProject) throws -> ReadingQuerySession {
        .init(snapshot: try .freeze(scope: .page, in: book, context: .init(unitID: "current", page: 2)), history: [], loader: nil, providedDocuments: [:], project: book)
    }

    func testCompositionPathsAreExecutablePointersIntoTheWholeRequest() throws {
        let issues: [[String: Any]] = [["path":"sources[1]","reason":"unused"],["path":"parts[2].timeGroup","reason":"mismatch","currentValue":"wrong","expectedValue":"main"],["path":"layout[0].children[1]","reason":"missing"]]
        let arguments: [String: Any] = ["componentID":"reading.composition","composition":["sources":[["id":"kept"],["id":"unused"]],"parts":[[:],[:],["timeGroup":"wrong"]],"layout":[["children":["a","bad"]]]]]
        let rows = ReadingQueryFeedback.compositionIssues(issues, arguments: arguments)
        XCTAssertEqual(rows.compactMap { $0["path"] as? String }, ["/composition/sources/1","/composition/parts/2/timeGroup","/composition/layout/0/children/1"])
        XCTAssertTrue(rows.allSatisfy { $0["pathBase"] as? String == "tool_arguments" })
        let draft = ReadingToolDraft(tool: "component_show", arguments: try JSONSerialization.data(withJSONObject: arguments))
        let fixed = try draft.applying(["draftID":draft.id,"edits":[["operation":"remove","path":rows[0]["path"]!],["operation":"set","path":rows[1]["path"]!,"value":"main"],["operation":"set","path":rows[2]["path"]!,"value":"b"]]])
        let definition = try XCTUnwrap(fixed["composition"] as? [String:Any])
        XCTAssertEqual((definition["sources"] as? [[String:String]])?.count,1)
        XCTAssertEqual((definition["parts"] as? [[String:String]])?[2]["timeGroup"],"main")
        XCTAssertEqual(rows[1]["expectedValue"] as? String,"main")
        XCTAssertEqual(issues[0]["path"] as? String,"sources[1]", "Validator paths are not rewritten for other callers")
    }
    func testExistingViewLayoutUsesTopLevelRequestPaths() throws {
        let rows = ReadingQueryFeedback.compositionIssues([["path":"layout[0].children[0]","reason":"missing"],["path":"rootID","reason":"missing"]], arguments:["viewID":"saved","layout":[["id":"root"]]])
        XCTAssertEqual(rows.compactMap { $0["path"] as? String },["/layout/0/children/0","/rootID"])
        XCTAssertTrue(rows.allSatisfy { $0["pathBase"] as? String == "tool_arguments" })
    }
    func testSavedDefinitionIssueIsNotMisrepresentedAsAnEditableRequestField() throws {
        let rows = ReadingQueryFeedback.compositionIssues([["path":"sources[0]","reason":"saved definition"]], arguments:["viewID":"saved","layout":[["id":"root"]]])
        XCTAssertEqual(rows[0]["pathBase"] as? String,"saved_composition")
        XCTAssertEqual(rows[0]["path"] as? String,"sources[0]")
        XCTAssertNil(rows[0]["value"])
    }
    func testEngineFeedbackDrivesOneValidatedPatchWithoutGuessingWrapper() async throws {
        actor Host { var calls=0; func show() -> Data { calls+=1; return Data(#"{"ok":true,"status":"success","opened":true,"viewID":"opened","analysisCreated":false}"#.utf8) } }
        let host=Host(), book=fixture()
        var definition=try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        definition.parts[2].timeGroup="wrong"
        definition.layout[0].children[0]=definition.parts[0].id
        let args=try JSONEncoder().encode(ReadingComponentRequest(componentID:"reading.composition",composition:definition))
        var requests=0
        let answer=try await ReadingAnswerEngine.run(question:"打开这个自由组合，不分析原书。",project:book,settings:.init(model:"offline",maxOutputTokens:512,contextWindowTokens:128_000),documents:[:],context:.init(unitID:"current"),scope:.page,history:[],memory:nil,memoryEnabled:false,documentIDs:[],loader:nil,operationLimit:128_000,remainingRequests:4,hostTools:.init(viewActions:["component_show"],performViewAction:{_,_ in await host.show()}),preferences:.init(interaction:.functional)) { messages,_,_,_ in
            requests+=1
            if requests==1 { return .init(message:.init(role:"assistant",content:nil,refusal:nil,tool_calls:[.init(id:"bad",type:"function",function:.init(name:"component_show",arguments:String(decoding:args,as:UTF8.self)))],reasoning_content:nil),finishReason:"tool_calls",tokenCost:20) }
            if requests==2 {
                let receipt=try self.object(try XCTUnwrap(messages.last?["content"] as? String))
                let issues=try XCTUnwrap(receipt["compositionIssues"] as? [[String:Any]])
                let offer=try XCTUnwrap(receipt["repair"] as? [String:Any])
                XCTAssertEqual(issues.count,2)
                var edits=[[String:Any]]()
                for issue in issues {
                    let path=try XCTUnwrap(issue["path"] as? String)
                    XCTAssertEqual(issue["pathBase"] as? String,"tool_arguments")
                    if let value=issue["expectedValue"] { edits.append(["operation":"set","path":path,"value":value]) }
                    else { edits.append(["operation":"set","path":path,"value":definition.layout[1].id]) }
                }
                let repair:[String:Any]=["draftID":offer["draftID"]!,"edits":edits]
                return .init(message:.init(role:"assistant",content:nil,refusal:nil,tool_calls:[.init(id:"fixed",type:"function",function:.init(name:"tool_draft_repair",arguments:String(decoding:try JSONSerialization.data(withJSONObject:repair),as:UTF8.self)))],reasoning_content:nil),finishReason:"tool_calls",tokenCost:20)
            }
            return .init(message:.init(role:"assistant",content:"视图已打开。",refusal:nil,tool_calls:nil,reasoning_content:nil),finishReason:"stop",tokenCost:20)
        }
        XCTAssertFalse(answer.message.content.isEmpty)
        let calls=await host.calls; XCTAssertEqual(calls,1); XCTAssertEqual(requests,3)
    }

    func testEmptyLookupExplainsOnlyCurrentScopeAndDoesNotLeakFutureData() async throws {
        let book=fixture(); var query=try session(book)
        let result=try object(await query.execute(name:"objects_search",arguments:["query":"商队"],maximumBytes:8000))
        let availability=try XCTUnwrap(result["availability"] as? [String:Any])
        XCTAssertEqual(availability["complete"] as? Bool,true)
        XCTAssertEqual(availability["records"] as? Int,0); XCTAssertEqual(availability["identityCandidates"] as? Int,0)
        XCTAssertEqual(result["total"] as? Int,0)
        let encoded=String(decoding:try JSONSerialization.data(withJSONObject:result),as:UTF8.self)
        XCTAssertFalse(encoded.contains("隐秘城池")); XCTAssertFalse(encoded.contains("hidden"))
        XCTAssertTrue(query.sourceExcerpts.isEmpty)
    }
    func testIdentityCandidatesAreNotCountedAsCurrentConfirmedRecords() async throws {
        let book=fixture(identity:true); var query=try session(book)
        let result=try object(await query.execute(name:"objects_search",arguments:["query":"林青"],maximumBytes:16000))
        let availability=try XCTUnwrap(result["availability"] as? [String:Any])
        XCTAssertEqual(availability["records"] as? Int,0); XCTAssertEqual(availability["identityCandidates"] as? Int,1)
        let items=try XCTUnwrap(result["items"] as? [[String:Any]])
        XCTAssertEqual(items.first?["identityOnly"] as? Bool,true)
        XCTAssertTrue((availability["note"] as? String)?.contains("身份候选") == true)
    }
    func testSearchMissDoesNotClaimThatTheWholeScopeHasNoRecordsOrBlockAnotherQuery() async throws {
        let book=fixture(records:true);var query=try session(book)
        let miss=try object(await query.execute(name:"objects_search",arguments:["query":"云港","typeIDs":["person"]],maximumBytes:8000))
        XCTAssertEqual(miss["total"] as? Int,0)
        XCTAssertEqual((miss["availability"] as? [String:Any])?["records"] as? Int,1)
        let hit=try object(await query.execute(name:"objects_search",arguments:["query":"清溪渡"],maximumBytes:8000))
        XCTAssertEqual(hit["total"] as? Int,1)
        XCTAssertEqual(((hit["items"] as? [[String:Any]])?.first)?["id"] as? String,"ferry")
    }
    func testDirectoryCensusIsNotTruncatedToTheRequestedResultPage() async throws {
        var book=fixture(records:true)
        for n in 1...4 { book.entities.append(.init(id:"extra-\(n)",typeID:"place",name:"地点\(n)",evidence:[.init(unitID:"current",quote:book.units[1].text)])) }
        var query=try session(book)
        let value=try object(await query.execute(name:"objects_search",arguments:["limit":1],maximumBytes:8000))
        XCTAssertEqual((value["items"] as? [[String:Any]])?.count,1)
        XCTAssertEqual(value["total"] as? Int,5)
        XCTAssertEqual((value["availability"] as? [String:Any])?["records"] as? Int,5)
        XCTAssertEqual(value["nextOffset"] as? Int,1)
    }
    func testSmallBudgetKeepsAValidBoundedReceiptInsteadOfClippingMetadataOrRows() async throws {
        var query=try session(fixture(records:true))
        for cap in [400,700,1200,4000] {
            let text=try await query.execute(name:"objects_search",arguments:[:],maximumBytes:cap)
            XCTAssertLessThanOrEqual(text.utf8.count,cap)
            let value=try object(text);XCTAssertNotNil(value["ok"])
            if let availability=value["availability"] as? [String:Any] { XCTAssertEqual(availability["records"] as? Int,1) }
        }
    }
    func testNewSessionRecomputesAvailabilityAfterFactsAreSavedWithoutNegativeCaching() async throws {
        var query=try session(fixture())
        let empty=try object(await query.execute(name:"objects_search",arguments:[:],maximumBytes:8000))
        XCTAssertEqual((empty["availability"] as? [String:Any])?["records"] as? Int,0)
        var next=try session(fixture(records:true))
        let filled=try object(await next.execute(name:"objects_search",arguments:[:],maximumBytes:8000))
        XCTAssertEqual((filled["availability"] as? [String:Any])?["records"] as? Int,1)
    }
    func testMarkerReferenceErrorsReportAllActualRequestPathsWithoutExposingHiddenFacts() throws {
        let book=fixture(records:true)
        let snapshot=try ReadingQuerySnapshot.freeze(scope:.page,in:book,context:.init(unitID:"current"))
        let scoped=try ReadingComponentProjection.project(snapshot,in:book)
        var definition=try XCTUnwrap(ReadingWorkbench.definition(for:ReadingWorkbench.timeMapTemplateID))
        let index=try XCTUnwrap(definition.parts.firstIndex { $0.primitive == .map })
        definition.parts[index].markerOverrides = .init(objects:["hidden":"place"])
        let request=ReadingComponentRequest(componentID:"reading.composition",composition:definition)
        do { try request.validateMarkerReferences(in:scoped);XCTFail("Hidden identities must stay unavailable") }
        catch let error as ReadingToolArgumentError {
            XCTAssertEqual(error.issues.count,1)
            XCTAssertEqual(error.issues.first?["path"] as? String,"/composition/parts/\(index)/markerOverrides")
            XCTAssertEqual(error.issues.first?["kind"] as? String,"component_reference")
            XCTAssertFalse(String(describing:error.issues).contains("隐秘城池"))
        }
        let existing=ReadingComponentRequest(viewID:"saved",markerOverrides:["map/a~b":.init(objects:["hidden":"place"]),"other":.init(objects:["missing":"place"])])
        do { try existing.validateMarkerReferences(in:scoped);XCTFail("All independent patches need validation") }
        catch let error as ReadingToolArgumentError { XCTAssertEqual(error.issues.compactMap { $0["path"] as? String },["/markerOverrides/map~1a~0b","/markerOverrides/other"]) }
        definition.parts[index].markerOverrides = .init(objects:["ferry":"place"])
        try ReadingComponentRequest(componentID:"reading.composition",composition:definition).validateMarkerReferences(in:scoped)
        XCTAssertEqual(book.entities.count,2)
    }
    func testMarkerFailureCanBeRepairedFromTheReturnedWholeRequestPath() async throws {
        actor Host {
            let scoped:BookProject
            var attempts=0;var opened=0
            init(_ scoped:BookProject) { self.scoped=scoped }
            func show(_ data:Data) throws -> Data {
                attempts+=1;let request=try ReadingComponentRequest.decode(data)
                try request.validateMarkerReferences(in:scoped)
                opened+=1;return Data(#"{"ok":true,"status":"success","opened":true,"viewID":"opened","analysisCreated":false}"#.utf8)
            }
        }
        let book=fixture(records:true)
        let snapshot=try ReadingQuerySnapshot.freeze(scope:.page,in:book,context:.init(unitID:"current"))
        let host=Host(try ReadingComponentProjection.project(snapshot,in:book))
        var definition=try XCTUnwrap(ReadingWorkbench.definition(for:ReadingWorkbench.timeMapTemplateID))
        let index=try XCTUnwrap(definition.parts.firstIndex { $0.primitive == .map })
        definition.parts[index].markerOverrides = .init(objects:["hidden":"place"])
        let args=try JSONEncoder().encode(ReadingComponentRequest(componentID:"reading.composition",composition:definition));var requests=0
        _ = try await ReadingAnswerEngine.run(question:"用已有资料打开地图。",project:book,settings:.init(model:"offline",maxOutputTokens:512,contextWindowTokens:128_000),documents:[:],context:.init(unitID:"current"),scope:.page,history:[],memory:nil,memoryEnabled:false,documentIDs:[],loader:nil,operationLimit:128_000,remainingRequests:4,hostTools:.init(viewActions:["component_show"],performViewAction:{_,data in try await host.show(data)}),preferences:.init(interaction:.functional)) { messages,_,_,_ in
            requests+=1
            if requests==1 { return .init(message:.init(role:"assistant",content:nil,refusal:nil,tool_calls:[.init(id:"bad-marker",type:"function",function:.init(name:"component_show",arguments:String(decoding:args,as:UTF8.self)))],reasoning_content:nil),finishReason:"tool_calls",tokenCost:20) }
            if requests==2 {
                let receipt=try self.object(try XCTUnwrap(messages.last?["content"] as? String));let issues=try XCTUnwrap(receipt["argumentIssues"] as? [[String:Any]]);let repair=try XCTUnwrap(receipt["repair"] as? [String:Any])
                let patch:[String:Any]=["draftID":repair["draftID"]!,"edits":[["operation":"remove","path":issues[0]["path"]!]]]
                XCTAssertEqual(issues[0]["path"] as? String,"/composition/parts/\(index)/markerOverrides")
                return .init(message:.init(role:"assistant",content:nil,refusal:nil,tool_calls:[.init(id:"fixed-marker",type:"function",function:.init(name:"tool_draft_repair",arguments:String(decoding:try JSONSerialization.data(withJSONObject:patch),as:UTF8.self)))],reasoning_content:nil),finishReason:"tool_calls",tokenCost:20)
            }
            return .init(message:.init(role:"assistant",content:"已打开。",refusal:nil,tool_calls:nil,reasoning_content:nil),finishReason:"stop",tokenCost:20)
        }
        let attempts=await host.attempts,opened=await host.opened;XCTAssertEqual(attempts,2);XCTAssertEqual(opened,1);XCTAssertEqual(requests,3)
    }
    func testProposalFeedbackPointersEditOnlyTheRejectedWireDraft() throws {
        let args: [String: Any] = ["batch": ["knowledge": ["eventMetadata": [["extent": ["precision": "narrative", "sourceSpan": ["startAnchorID": "a"], "narrativeStart": 7]]]]]]
        let issues: [[String: Any]] = [["path": "$.batch.knowledge.eventMetadata[0].extent", "reason": "mixed axes"]]
        let row = try XCTUnwrap(ReadingQueryFeedback.proposalIssues(issues, arguments: args).first)
        XCTAssertEqual(row["path"] as? String, "/batch/knowledge/eventMetadata/0/extent")
        XCTAssertEqual(row["pathBase"] as? String, "tool_arguments")
        XCTAssertEqual(row["diagnosticPath"] as? String, issues[0]["path"] as? String)
        let data = try JSONSerialization.data(withJSONObject: args)
        let draft = ReadingToolDraft(tool: "knowledge_changes_propose", arguments: data)
        let replacement: [String: Any] = ["precision": "narrative", "sourceSpan": ["startAnchorID": "a"]]
        let fixed = try draft.applying(["draftID": draft.id, "edits": [["operation": "set", "path": row["path"]!, "value": replacement]]])
        let knowledge = try XCTUnwrap((fixed["batch"] as? [String: Any])?["knowledge"] as? [String: Any])
        let extent = try XCTUnwrap((knowledge["eventMetadata"] as? [[String: Any]])?.first?["extent"] as? [String: Any])
        XCTAssertNil(extent["narrativeStart"])
        XCTAssertEqual(draft.arguments, data, "Suggestions do not rewrite or save the draft")
    }
    func testProposalFeedbackDoesNotAdvertiseUnresolvableOrAmbiguousPaths() throws {
        let args: [String: Any] = ["batch": ["knowledge": ["anchors": [["clientID": "a"]]]]]
        let invalid = ["$.knowledge.anchors[0]", "$.batch.knowledge.anchors[9]", "$.batch.knowledge.anchors[01]", "$.batch.knowledge['ambiguous.name']"]
        for path in invalid {
            let row = ReadingQueryFeedback.proposalIssues([["path": path]], arguments: args)[0]
            XCTAssertNil(row["pathBase"]); XCTAssertEqual(row["path"] as? String, path)
        }
        let row = ReadingQueryFeedback.proposalIssues([["path": "$.batch.knowledge.anchors[0].sourceRef"]], arguments: args)[0]
        XCTAssertEqual(row["path"] as? String, "/batch/knowledge/anchors/0/sourceRef")
    }

}
