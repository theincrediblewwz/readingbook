import Foundation
import XCTest
@testable import ReadingCore

final class WorkspaceMemoryTests: XCTestCase {
    func testLegacyMapRegionKeepsItsPositionWithoutInventingCamera() throws {
        let old = Data(#"{"latitude":30.2,"longitude":109.7,"latitudeDelta":21.8,"longitudeDelta":48.4}"#.utf8)
        let memory = try JSONDecoder().decode(WorkspaceMapMemory.self, from: old)
        XCTAssertTrue(memory.isValid); XCTAssertNil(memory.camera)
        XCTAssertEqual(memory.latitude, 30.2); XCTAssertEqual(memory.longitudeDelta, 48.4)
    }
    func testActualMapCameraRoundTripsWithoutRefittingRegion() throws {
        let camera = WorkspaceMapCameraMemory(latitude: 30.1, longitude: 110.2, distance: 234567.8, heading: 35, pitch: 42)
        let map = WorkspaceMapMemory(latitude: 30.2, longitude: 110.3, latitudeDelta: 3.2, longitudeDelta: 5.6, camera: camera)
        let restored = try JSONDecoder().decode(WorkspaceMapMemory.self, from: JSONEncoder().encode(map))
        XCTAssertEqual(restored, map); XCTAssertEqual(restored.camera, camera); XCTAssertTrue(restored.camera!.isValid)
        var bad = camera; bad.distance = .infinity; XCTAssertFalse(bad.isValid)
        bad = camera; bad.pitch = 95; XCTAssertFalse(bad.isValid)
        bad = camera; bad.heading = -1; XCTAssertFalse(bad.isValid)
        bad = camera; bad.latitude = 91; XCTAssertFalse(bad.isValid)
        var fallback = map; fallback.camera = bad
        XCTAssertTrue(fallback.isValid)
        XCTAssertFalse(fallback.camera!.isValid)
    }
    func testPDFDirectionDecodesOldMemoryWithoutChangingPosition() throws {
        let old = Data(#"{"page":8,"location":{"x":0.2,"y":0.6},"scale":2.5,"fitMode":"custom","continuous":false,"thumbnails":true}"#.utf8)
        let memory = try JSONDecoder().decode(WorkspacePDFMemory.self, from: old)
        XCTAssertNil(memory.direction)
        XCTAssertEqual(memory.page, 8); XCTAssertEqual(memory.location, WorkspacePoint(x: 0.2, y: 0.6))
        XCTAssertEqual(memory.scale, 2.5); XCTAssertFalse(memory.continuous); XCTAssertTrue(memory.thumbnails)
        var changed = memory; changed.direction = .horizontal
        XCTAssertEqual(try JSONDecoder().decode(WorkspacePDFMemory.self, from: JSONEncoder().encode(changed)), changed)
    }
    func testUnknownDirectionDoesNotDiscardBookReadingPosition() throws {
        let future = Data(#"{"page":12,"scale":1.5,"fitMode":"width","continuous":true,"thumbnails":false,"direction":"future-axis"}"#.utf8)
        let memory = try JSONDecoder().decode(WorkspacePDFMemory.self, from: future)
        XCTAssertEqual(memory.page, 12); XCTAssertEqual(memory.scale, 1.5); XCTAssertNil(memory.direction)
    }
    func testHiddenPDFCannotReplaceTextOrParallelReadingPosition() throws {
        var memory = BookWorkspaceMemory(bookID: "a", sourceHash: "s")
        memory.pdf = WorkspacePDFMemory(page: 8)
        XCTAssertEqual(memory.activePDFPage, 8)
        memory.readerShowsPDF = false
        XCTAssertNil(memory.activePDFPage)
        memory.readerShowsPDF = true; memory.readingSourceMode = "parallel"
        XCTAssertNil(memory.activePDFPage)
        let restored = try JSONDecoder().decode(BookWorkspaceMemory.self, from: JSONEncoder().encode(memory))
        XCTAssertEqual(restored.readingSourceMode, "parallel"); XCTAssertNil(restored.activePDFPage)
    }
    func testSourceIdentityCannotRestoreAnotherBookOrReplacementSource() {
        var memory = BookWorkspaceMemory(bookID: "a", sourceHash: "first")
        memory.route = "editor"; memory.documentID = "note-a"
        memory.pdf = WorkspacePDFMemory(page: 30)
        XCTAssertEqual(memory.sanitized(bookID: "b", sourceHash: "first"), BookWorkspaceMemory(bookID: "b", sourceHash: "first"))
        XCTAssertEqual(memory.sanitized(bookID: "a", sourceHash: "replacement"), BookWorkspaceMemory(bookID: "a", sourceHash: "replacement"))
    }
    func testInvalidGeometryAndPDFSettingsFallBackWithoutLosingNavigation() {
        var memory = BookWorkspaceMemory(bookID: "a", sourceHash: "s")
        memory.route = "mindmap"; memory.documentID = "valid-note"
        memory.graphs["good"] = WorkspaceGraphCamera(center: WorkspacePoint(x: 100, y: 80), scale: 0.75)
        memory.graphs["bad"] = WorkspaceGraphCamera(center: WorkspacePoint(x: .nan, y: 80), scale: 0.75)
        memory.pdf = WorkspacePDFMemory(page: 0, scale: 100)
        memory.panels["bad"] = WorkspacePanelMemory(origin: WorkspacePoint(x: .infinity, y: 10))
        memory.timeFrom = 100; memory.timeTo = -100
        memory.map = WorkspaceMapMemory(latitude: 200, longitude: 0, latitudeDelta: 2, longitudeDelta: 2)
        let restored = memory.sanitized(bookID: "a", sourceHash: "s")
        XCTAssertEqual(restored.route, "mindmap"); XCTAssertEqual(restored.documentID, "valid-note")
        XCTAssertEqual(restored.graphs.count, 1); XCTAssertNotNil(restored.graphs["good"])
        XCTAssertNil(restored.pdf); XCTAssertNil(restored.map); XCTAssertNil(restored.timeFrom); XCTAssertNil(restored.timeTo)
        XCTAssertTrue(restored.panels.isEmpty)
    }
    func testLayoutResetRetainsReadingAndDocumentPosition() throws {
        var memory = BookWorkspaceMemory(bookID: "a", sourceHash: "s")
        memory.route = "editor"; memory.documentID = "note"
        memory.pdf = WorkspacePDFMemory(page: 8, location: WorkspacePoint(x: 0.2, y: 0.6), scale: 2.5, fitMode: "custom", continuous: false, thumbnails: true)
        memory.graphs["mindmap"] = WorkspaceGraphCamera(center: WorkspacePoint(x: 30, y: 20), scale: 2)
        memory.panels["reader.outline"] = WorkspacePanelMemory(isPresented: true, collapsed: true)
        memory.timeFrom = -10; memory.timeTo = 60
        memory.resetLayout()
        XCTAssertEqual(memory.documentID, "note"); XCTAssertEqual(memory.route, "editor")
        XCTAssertEqual(memory.pdf?.page, 8); XCTAssertEqual(memory.pdf?.location, WorkspacePoint(x: 0.2, y: 0.6))
        XCTAssertEqual(memory.pdf?.fitMode, "width"); XCTAssertTrue(memory.graphs.isEmpty); XCTAssertTrue(memory.panels.isEmpty)
        XCTAssertEqual(memory.timeFrom, -10); XCTAssertEqual(memory.timeTo, 60)
        XCTAssertEqual(try JSONDecoder().decode(BookWorkspaceMemory.self, from: JSONEncoder().encode(memory)), memory)
    }
}
