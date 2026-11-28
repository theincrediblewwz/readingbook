import Foundation
import XCTest
@testable import ReadingCore

final class SpatialRouteDrawingTests: XCTestCase {
    private func y(_ lat: Double) -> Double { (1 - log(tan(.pi / 4 + lat * .pi / 360)) / .pi) / 2 }
    private func world(_ p: SpatialCoordinate) -> CGPoint { .init(x: (p.longitude + 180) / 360, y: y(p.latitude)) }
    private func width(_ a: SpatialCoordinate, _ b: SpatialCoordinate, scale: Double) -> Double {
        let p = world(a), q = world(b); var x = Double(q.x - p.x); x -= x.rounded()
        return hypot(x, Double(q.y - p.y)) / scale
    }
    func testScreenWidthAndTaperStayProportionalAcrossHundredfoldZoom() throws {
        let path = [SpatialCoordinate(latitude: 0, longitude: 0), .init(latitude: 0, longitude: 1)]
        for span in [0.02, 0.002, 0.0002, 0.00002] {
            let viewport = try XCTUnwrap(SpatialRouteViewport(x: 0.5013889 - span / 2, y: 0.5 - span / 2, width: span, height: span, screenWidth: 800))
            let drawing = try XCTUnwrap(SpatialRouteDrawing.make(path, viewport: viewport)), band = drawing.ribbon
            XCTAssertEqual(band.count, 4)
            XCTAssertLessThan(abs(width(band[0], band[3], scale: viewport.unitsPerPoint) - 8), 0.0001)
            XCTAssertLessThan(abs(width(band[1], band[2], scale: viewport.unitsPerPoint) - 3.52), 0.0001)
            XCTAssertLessThan(width(band[1], band[2], scale: viewport.unitsPerPoint), width(band[0], band[3], scale: viewport.unitsPerPoint))
        }
    }
    func testMiddleCloseupKeepsDirectionWhenBothEndpointsAreOffscreen() throws {
        let viewport = try XCTUnwrap(SpatialRouteViewport(x: 0.49975, y: 0.4998, width: 0.0005, height: 0.0004, screenWidth: 900))
        for reverse in [false, true] {
            var path = [SpatialCoordinate(latitude: 0, longitude: -10), .init(latitude: 0, longitude: 10)]
            if reverse { path.reverse() }
            let drawing = try XCTUnwrap(SpatialRouteDrawing.make(path, viewport: viewport))
            XCTAssertFalse(drawing.arrows.isEmpty)
            XCTAssertLessThanOrEqual(drawing.arrows.count, 8)
            for arrow in drawing.arrows {
                XCTAssertEqual(arrow.count, 4)
                let tip = world(arrow[0]), notch = world(arrow[2])
                XCTAssertGreaterThanOrEqual(Double(tip.x), viewport.x - 16 * viewport.unitsPerPoint)
                XCTAssertLessThanOrEqual(Double(tip.x), viewport.x + viewport.width + 16 * viewport.unitsPerPoint)
                XCTAssertEqual(tip.x < notch.x, reverse)
                XCTAssertLessThan(abs(width(arrow[1], arrow[3], scale: viewport.unitsPerPoint) - 16.4), 0.001)
            }
        }
    }
    func testTerminalArrowSizeTracksItsBandInsteadOfGeographicLength() throws {
        for span in [0.03, 0.003, 0.0003] {
            let viewport = try XCTUnwrap(SpatialRouteViewport(x: 0.502777778 - span / 2, y: 0.5 - span / 2, width: span, height: span, screenWidth: 900))
            let drawing = try XCTUnwrap(SpatialRouteDrawing.make([.init(latitude: 0, longitude: 0), .init(latitude: 0, longitude: 1)], viewport: viewport))
            let arrow = try XCTUnwrap(drawing.arrows.first)
            XCTAssertLessThan(abs(width(arrow[1], arrow[3], scale: viewport.unitsPerPoint) - 23.2), 0.001)
            XCTAssertLessThan(abs(width(arrow[0], arrow[2], scale: viewport.unitsPerPoint) - 23.2 * 1.12 * 0.72), 0.001)
            XCTAssertGreaterThan(width(arrow[1], arrow[3], scale: viewport.unitsPerPoint), width(drawing.ribbon[0], drawing.ribbon[3], scale: viewport.unitsPerPoint))
        }
    }

    func testThinCrossRegionRouteStillHasAnArrowWiderThanItsShaft() throws {
        let viewport = try XCTUnwrap(SpatialRouteViewport(x: 0.5, y: 0.4995, width: 0.003, height: 0.002, screenWidth: 900))
        let line = try XCTUnwrap(SpatialRouteDrawing.make([.init(latitude: 0, longitude: 0), .init(latitude: 0, longitude: 1)], viewport: viewport, widthScale: 0.58))
        let head = try XCTUnwrap(line.arrows.first)
        XCTAssertLessThan(abs(width(head[1], head[3], scale: viewport.unitsPerPoint) - 15), 0.001)
        XCTAssertLessThan(width(line.ribbon[0], line.ribbon[3], scale: viewport.unitsPerPoint), 5)
    }
    func testDatelineAndCurvesPreserveWaypointsAndFiniteDrawingCoordinates() throws {
        let path = [SpatialCoordinate(latitude: 10, longitude: 179.8), .init(latitude: 10.1, longitude: 179.95), .init(latitude: 10, longitude: -179.8)]
        let original = path
        let viewport = try XCTUnwrap(SpatialRouteViewport(x: 0.9995, y: y(10) - 0.001, width: 0.001, height: 0.002, screenWidth: 800))
        let drawing = try XCTUnwrap(SpatialRouteDrawing.make(path, viewport: viewport))
        XCTAssertEqual(path, original)
        XCTAssertFalse(drawing.arrows.isEmpty)
        for p in drawing.ribbon + drawing.innerGlow + drawing.outerGlow + drawing.arrows.flatMap({ $0 }) {
            XCTAssertTrue(p.latitude.isFinite && p.longitude.isFinite)
            XCTAssertTrue((-90...90).contains(p.latitude) && (-180...180).contains(p.longitude))
        }
        XCTAssertGreaterThan(drawing.centerline.count, path.count)
    }
    func testInterpolatedDrawingIsBoundedButKeepsAllOriginalWaypoints() throws {
        let path = (0..<258).map { SpatialCoordinate(latitude: 10 + sin(Double($0) / 12), longitude: 20 + Double($0) / 100) }
        let viewport = try XCTUnwrap(SpatialRouteViewport(x: 0.55, y: 0.45, width: 0.05, height: 0.05, screenWidth: 800))
        let drawing = try XCTUnwrap(SpatialRouteDrawing.make(path, viewport: viewport))
        XCTAssertLessThanOrEqual(drawing.centerline.count, 520)
        XCTAssertLessThanOrEqual(drawing.ribbon.count, 1040)
        for point in path {
            XCTAssertTrue(drawing.centerline.contains { abs($0.latitude - point.latitude) < 0.00000001 && abs($0.longitude - point.longitude) < 0.00000001 })
        }
    }
    func testInvalidAndRepeatedCoordinatesDoNotProduceArrows() throws {
        XCTAssertNil(SpatialRouteViewport(x: 0, y: 0, width: 0, height: 1, screenWidth: 800))
        XCTAssertNil(SpatialRouteViewport(x: .nan, y: 0, width: 1, height: 1, screenWidth: 800))
        let viewport = try XCTUnwrap(SpatialRouteViewport(x: 0, y: 0, width: 1, height: 1, screenWidth: 800))
        XCTAssertNil(SpatialRouteDrawing.make([], viewport: viewport))
        XCTAssertNil(SpatialRouteDrawing.make([.init(latitude: 0, longitude: 0), .init(latitude: 0, longitude: 0)], viewport: viewport))
        XCTAssertNil(SpatialRouteDrawing.make([.init(latitude: .infinity, longitude: 0), .init(latitude: 0, longitude: 1)], viewport: viewport))
    }
}
