import Foundation
import XCTest
@testable import ReadingCore

final class QueryFoundationTests: XCTestCase {
    private func book() -> BookProject {
        .init(title:"正文定位",originalName:"source.txt",sourceHash:String(repeating:"a",count:64),units:[
            .init(id:"later",order:9,chapter:"同页",page:7,text:"同页末尾 e\u{301} 😀。"),
            .init(id:"future",order:10,chapter:"后页",page:8,text:"未授权的后页内容。"),
            .init(id:"earlier",order:4,chapter:"同页",page:7,text:"同页起点 é。"),
            .init(id:"first",order:0,chapter:"首",page:1,text:"第一页。")])
    }
    func testCurrentPageKeepsAllItsUnitsOrderedAndDoesNotAdmitAdjacentPages() throws {
        let b=book(), context=ReadingContext(unitID:"later",page:7)
        let prepared=try ReadingPreparedAnswer.freeze(project:b,scope:.page,context:context)
        XCTAssertEqual(prepared.snapshot.unitIDs,["earlier","later"])
        XCTAssertEqual(prepared.snapshot.sources.map(\.text),[b.units[2].text,b.units[0].text])
        XCTAssertFalse(prepared.snapshot.admits(.init(unitID:"future",quote:b.units[1].text)))
        let ranges=try prepared.snapshot.sourceRanges(in:b)
        XCTAssertEqual(ranges.map(\.unitID),["earlier","later"])
        var revised=b;revised.units[0].text="刚改写的正文。"
        XCTAssertThrowsError(try prepared.snapshot.sourceRanges(in:revised))
    }
    func testPagelessContextAndInvalidPageIdentitiesKeepTheirOriginalBoundary() throws {
        var b=book();b.units[0].page=nil
        let snapshot=try ReadingQuerySnapshot.freeze(scope:.page,in:b,context:.init(unitID:"later"))
        XCTAssertEqual(snapshot.unitIDs,["later"])
        XCTAssertThrowsError(try ReadingQuerySnapshot.freeze(scope:.page,in:b))
        XCTAssertThrowsError(try ReadingQuerySnapshot.freeze(scope:.page,in:b,context:.init(sourceHash:"different",unitID:"later")))
        b.units.append(b.units[0])
        XCTAssertThrowsError(try ReadingQuerySnapshot.freeze(scope:.page,in:b,context:.init(unitID:"later")))
    }
    func testCurrentPageDuplicateOtherUnitCannotBecomeAnAmbiguousSource() throws {
        var b=book();b.units.append(.init(id:"earlier",order:5,chapter:"同页",page:7,text:"同名不同原文。"))
        XCTAssertThrowsError(try ReadingQuerySnapshot.freeze(scope:.page,in:b,context:.init(unitID:"later",page:7)))
        // A duplicated ID on another page remains outside this page's source set.
        b=book();b.units.append(.init(id:"future",order:11,chapter:"后页",page:9,text:"另一页。"))
        XCTAssertEqual(try ReadingQuerySnapshot.freeze(scope:.page,in:b,context:.init(unitID:"later",page:7)).unitIDs,["earlier","later"])
    }
    func testSourceLocationUsesCurrentFirstStoredOrderWithoutReadingOrGrantingText() async throws {
        let b=book(), snapshot=try ReadingQuerySnapshot.freeze(scope:.page,in:b,context:.init(unitID:"later",page:7))
        var current=b;current.units.insert(.init(id:"later",order:77,chapter:"临时项目",page:7,text:"不应读取该文本。"),at:0)
        var session=ReadingQuerySession(snapshot:snapshot,history:[],loader:nil,providedDocuments:[:],project:current)
        let raw=try await session.execute(name:"source_locate",arguments:["ids":["later","earlier"]],maximumBytes:4000)
        let value=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any])
        let rows=try XCTUnwrap(value["locations"] as? [[String:Any]])
        XCTAssertEqual(rows.compactMap{$0["id"] as? String},["later","earlier"])
        XCTAssertEqual(rows.first?["order"] as? Int,77)
        XCTAssertFalse(raw.contains("不应读取该文本"));XCTAssertEqual(value["bodyProvided"] as? Bool,false)
        XCTAssertTrue(session.sourceExcerpts.isEmpty);XCTAssertTrue(session.sourceReferences.isEmpty)
        do{_ = try await session.execute(name:"source_locate",arguments:["ids":["future"]],maximumBytes:4000);XCTFail("范围外不能定位")}catch{XCTAssertTrue(error is ReadingError)}
    }
    func testIndexedSourceReadKeepsLiteralUnicodeAndFrozenHashChecks() async throws {
        let b=book(),snapshot=try ReadingQuerySnapshot.freeze(scope:.page,in:b,context:.init(unitID:"later",page:7))
        var session=ReadingQuerySession(snapshot:snapshot,history:[],loader:nil,providedDocuments:[:],project:b)
        let raw=try await session.execute(name:"source_read",arguments:["id":"later"],maximumBytes:4000)
        let value=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any])
        XCTAssertEqual(Data((value["text"] as! String).utf8),Data(b.units[0].text.utf8))
        do{_ = try await session.execute(name:"source_read",arguments:["id":"later","expectedHash":"wrong"],maximumBytes:4000);XCTFail("错误版本不能读取")}catch{XCTAssertTrue(error is ReadingError)}
        XCTAssertEqual(session.sourceExcerpts.count,1)
    }
    func testNonObjectRepliesDoNotMaterializeScopeButObjectSourcesStillStayFiltered() throws {
        var directory=ReadingReturnedObjectDirectory(),evaluations=0
        func scope() -> Set<String>{evaluations+=1;return ["allowed"]}
        try directory.record("not JSON",tool:"source_locate",allowedUnits:scope())
        try directory.record(#"{"ok":true,"items":[]}"#,tool:"objects_search",allowedUnits:scope())
        XCTAssertEqual(evaluations,0)
        try directory.record(#"{"ok":true,"items":[{"id":"event","name":"事件","version":"v1","sourceUnitIDs":["allowed","outside"]}]}"#,tool:"events_query",allowedUnits:scope())
        XCTAssertEqual(evaluations,1)
        let rows=try directory.rows(maximumBytes:4000)
        XCTAssertEqual(rows.values.first?["sourceUnitIDs"] as? [String],["allowed"])
    }
}
