import Foundation
import XCTest
@testable import ReadingCore

final class PanelContentSizingTests: XCTestCase {
    func testShortAndLongContentRespectCapacity() {
        XCTAssertEqual(PanelContentSizing.height(natural: 142.1, fallback: 520, minimum: 80, maximum: 640), 143)
        XCTAssertEqual(PanelContentSizing.height(natural: 1200, fallback: 520, minimum: 80, maximum: 640), 640)
        XCTAssertEqual(PanelContentSizing.height(natural: 0, fallback: 520, minimum: 80, maximum: 640), 80)
    }
    func testManualSizeWinsWithoutLosingContentMeasurement() {
        for natural: CGFloat in [0, 120, 900] {
            XCTAssertEqual(PanelContentSizing.height(natural: natural, manual: 410, fallback: 520, minimum: 80, maximum: 640), 410)
        }
        XCTAssertEqual(PanelContentSizing.height(natural: 180, manual: nil, fallback: 520, minimum: 80, maximum: 640), 180)
    }
    func testTinyOrInvalidViewportNeverProducesNegativeDimensions() {
        for maximum: CGFloat in [-10, 0, 12, .nan, .infinity] {
            let height = PanelContentSizing.height(natural: 600, manual: 410, fallback: 520, minimum: 80, maximum: maximum)
            XCTAssertTrue(height.isFinite && height >= 0)
            if maximum.isFinite { XCTAssertLessThanOrEqual(height, max(0, maximum)) }
        }
    }
    func testInvalidMeasurementsAndManualValuesFallBackSafely() {
        XCTAssertEqual(PanelContentSizing.height(natural: .nan, manual: -1, fallback: 250, minimum: 80, maximum: 640), 250)
        XCTAssertEqual(PanelContentSizing.height(natural: 180, manual: .infinity, fallback: 250, minimum: 80, maximum: 640), 180)
        XCTAssertEqual(PanelContentSizing.height(natural: nil, fallback: .nan, minimum: 80, maximum: 640), 80)
        XCTAssertFalse(PanelContentSizing.changed(from: 180, to: .nan))
        XCTAssertFalse(PanelContentSizing.changed(from: 180, to: 179.8))
        XCTAssertTrue(PanelContentSizing.changed(from: 180, to: 181))
    }
}
