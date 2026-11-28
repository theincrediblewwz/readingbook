import Foundation
import XCTest
@testable import ReadingCore

final class FloatingEdgeDockTests: XCTestCase {
    func testDockMotionFlattensTheWholeSideBeforeShortening() throws {
        let viewport = CGSize(width: 1200, height: 800)
        let source = CGRect(x: 260, y: 170, width: 360, height: 280)
        for edge in FloatingWindowEdge.allCases {
            let target = try XCTUnwrap(FloatingEdgeDock.frames(["panel": .init(edge: edge, fraction: 0.55)], viewport: viewport)["panel"])
            let initial = FloatingEdgeDockMotion.frame(source: source, target: target, edge: edge, viewport: viewport, progress: 0)
            let attached = FloatingEdgeDockMotion.frame(source: source, target: target, edge: edge, viewport: viewport, progress: 0.18)
            let flattened = FloatingEdgeDockMotion.frame(source: source, target: target, edge: edge, viewport: viewport, progress: 0.66)
            let final = FloatingEdgeDockMotion.frame(source: source, target: target, edge: edge, viewport: viewport, progress: 1)
            XCTAssertEqual(initial, source); XCTAssertEqual(final, target)
            XCTAssertEqual(FloatingEdgeDockMotion.gap(attached, edge: edge, viewport: viewport), 0)
            XCTAssertEqual(FloatingEdgeDockMotion.gap(flattened, edge: edge, viewport: viewport), 0)
            XCTAssertEqual(edge.isVertical ? attached.height : attached.width, edge.isVertical ? source.height : source.width)
            XCTAssertEqual(edge.isVertical ? flattened.height : flattened.width, edge.isVertical ? source.height : source.width)
            XCTAssertEqual(edge.isVertical ? flattened.width : flattened.height, edge.isVertical ? target.width : target.height)
            var previous = initial
            for sample in 1...1000 {
                let progress = Double(sample)/1000
                let frame = FloatingEdgeDockMotion.frame(source: source, target: target, edge: edge, viewport: viewport, progress: progress)
                XCTAssertTrue(CGRect(origin: .zero, size: viewport).contains(frame))
                XCTAssertLessThan(abs(frame.width-previous.width), 3)
                XCTAssertLessThan(abs(frame.height-previous.height), 3)
                // The restore traversal uses the same geometry in reverse.
                let reversed = FloatingEdgeDockMotion.frame(source: source, target: target, edge: edge, viewport: viewport, progress: 1-(1-progress))
                XCTAssertLessThan(abs(frame.minX - reversed.minX), 0.000001)
                XCTAssertLessThan(abs(frame.minY - reversed.minY), 0.000001)
                XCTAssertLessThan(abs(frame.width - reversed.width), 0.000001)
                XCTAssertLessThan(abs(frame.height - reversed.height), 0.000001)
                if progress >= 0.18 && progress <= 0.66 {
                    XCTAssertEqual(edge.isVertical ? frame.height : frame.width, edge.isVertical ? source.height : source.width)
                }
                previous = frame
            }
        }
        XCTAssertEqual(FloatingEdgeDockMotion.frame(source: source, target: .zero, edge: .left, viewport: viewport, progress: 0.5), .zero)
        XCTAssertEqual(FloatingEdgeDockMotion.frame(source: source, target: source, edge: .left, viewport: viewport, progress: .nan), .zero)
    }

    func testClampedWindowUsesPointerApproachWithoutLosingFullSideContact() throws {
        let viewport = CGSize(width: 1200, height: 800)
        let surface = CGRect(x: 816, y: 120, width: 360, height: 280)
        let strip = try XCTUnwrap(FloatingEdgeDock.frames(["panel": .init(edge: .right, fraction: 0.4)], viewport: viewport)["panel"])
        let attached = try XCTUnwrap(FloatingEdgeFusion.neck(surface: surface, strip: strip, edge: .right, viewport: viewport, strength: 1, approachGap: 0))
        XCTAssertEqual(attached.edgeEnd.y-attached.edgeStart.y, surface.height)
        XCTAssertEqual(attached.joinEnd.y-attached.joinStart.y, surface.height)
        XCTAssertLessThan(attached.joinStart.x, surface.maxX)
        let far = try XCTUnwrap(FloatingEdgeFusion.neck(surface: surface, strip: strip, edge: .right, viewport: viewport, strength: 0.3, approachGap: 28))
        XCTAssertLessThan(far.edgeEnd.y-far.edgeStart.y, 20)
    }

    func testFusionSpreadsContinuouslyAsEachCardEdgeApproachesTheWorkspace() throws {
        let viewport = CGSize(width: 1200, height: 800)
        for edge in FloatingWindowEdge.allCases {
            var lastWidth: CGFloat = 0
            for step in 0...112 {
                let gap = 28 - CGFloat(step) / 4
                var card = CGRect(x: 450, y: 250, width: 360, height: 280)
                switch edge {
                case .left: card.origin.x = gap
                case .right: card.origin.x = viewport.width - card.width - gap
                case .top: card.origin.y = gap
                case .bottom: card.origin.y = viewport.height - card.height - gap
                }
                let attachment = try XCTUnwrap(FloatingEdgeDock.nearest(frame: card, viewport: viewport))
                let strip = try XCTUnwrap(FloatingEdgeDock.frames(["card": attachment], viewport: viewport)["card"])
                let neck = try XCTUnwrap(FloatingEdgeFusion.neck(surface: card, strip: strip, edge: edge,
                    viewport: viewport, strength: Double(1 - gap / 40)))
                // Cubic midpoint at half the gap: this is the visible waist,
                // not merely the wider endpoints hidden inside the card.
                func cubic(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGFloat {
                    edge.isVertical ? (a.y + 3*b.y + 3*c.y + d.y) / 8 : (a.x + 3*b.x + 3*c.x + d.x) / 8
                }
                let width = cubic(neck.edgeEnd, neck.control4, neck.control3, neck.joinEnd)
                    - cubic(neck.edgeStart, neck.control1, neck.control2, neck.joinStart)
                XCTAssertGreaterThanOrEqual(width + 0.0001, lastWidth)
                if step > 0 { XCTAssertLessThan(width - lastWidth, 6) }
                lastWidth = width
                XCTAssertTrue(CGRect(origin: .zero, size: viewport).contains(neck.bounds))
            }
            XCTAssertLessThan(abs(lastWidth - CGFloat(edge.isVertical ? 280 : 360)), 0.0001)
        }
    }

    func testFusionTouchesAllFourWorkspaceEdgesAndNeverLeavesTheViewport() throws {
        let viewport = CGSize(width: 1200, height: 800), source = CGRect(x: 260, y: 170, width: 360, height: 280)
        for edge in FloatingWindowEdge.allCases {
            let strip = try XCTUnwrap(FloatingEdgeDock.frames(["panel": .init(edge: edge, fraction: 0.55)], viewport: viewport)["panel"])
            let neck = try XCTUnwrap(FloatingEdgeFusion.neck(surface: source, strip: strip, edge: edge, viewport: viewport, strength: 0.7))
            switch edge {
            case .left: XCTAssertEqual(strip.minX, 0); XCTAssertEqual(neck.edgeStart.x, 0)
            case .right: XCTAssertEqual(strip.maxX, viewport.width); XCTAssertEqual(neck.edgeStart.x, viewport.width)
            case .top: XCTAssertEqual(strip.minY, 0); XCTAssertEqual(neck.edgeStart.y, 0)
            case .bottom: XCTAssertEqual(strip.maxY, viewport.height); XCTAssertEqual(neck.edgeStart.y, viewport.height)
            }
            XCTAssertTrue(CGRect(origin: .zero, size: viewport).contains(neck.bounds))
            XCTAssertNotEqual(neck.joinStart, neck.joinEnd)
        }
        XCTAssertNil(FloatingEdgeFusion.neck(surface: source, strip: .zero, edge: .left, viewport: viewport, strength: .nan))
    }

    func testNearestAndDragContactUseWindowBoundsNotMapOrPointer() throws {
        let viewport = CGSize(width: 1400, height: 900)
        let middle = CGRect(x: 450, y: 240, width: 400, height: 320)
        XCTAssertNil(FloatingEdgeDock.contact(frame: middle, viewport: viewport))
        for (edge, frame) in [(FloatingWindowEdge.left, middle.offsetBy(dx: -440, dy: 0)),
                              (.right, middle.offsetBy(dx: 540, dy: 0)),
                              (.top, middle.offsetBy(dx: 0, dy: -230)),
                              (.bottom, middle.offsetBy(dx: 0, dy: 330))] {
            let contact = try XCTUnwrap(FloatingEdgeDock.contact(frame: frame, viewport: viewport))
            XCTAssertEqual(contact.attachment.edge, edge)
            XCTAssertTrue(contact.attachment.isValid); XCTAssertTrue(contact.strength > 0)
        }
        XCTAssertEqual(FloatingEdgeDock.nearest(frame: CGRect(x: 10, y: 10, width: 300, height: 200), viewport: viewport, preferred: .top)?.edge, .top)
    }
    func testContactCanReverseAndCornerHysteresisDoesNotJumpEdges() throws {
        let viewport = CGSize(width: 1200, height: 800)
        let near = CGRect(x: 25, y: 18, width: 300, height: 400)
        XCTAssertEqual(FloatingEdgeDock.contact(frame: near, viewport: viewport)?.attachment.edge, .top)
        XCTAssertEqual(FloatingEdgeDock.contact(frame: near, viewport: viewport, previous: .left)?.attachment.edge, .left)
        XCTAssertNil(FloatingEdgeDock.contact(frame: near.offsetBy(dx: 100, dy: 100), viewport: viewport, previous: .left))
        XCTAssertNil(FloatingEdgeDock.nearest(frame: .init(x: CGFloat.nan, y: 0, width: 100, height: 100), viewport: viewport))
        XCTAssertNil(FloatingEdgeDock.nearest(frame: near, viewport: .zero))
    }
    func testSameEdgeHandlesPackAndRemainInsideEveryViewport() {
        for size in [CGSize(width: 1400, height: 900), .init(width: 700, height: 500), .init(width: 300, height: 200)] {
            for edge in FloatingWindowEdge.allCases {
                let attachments = Dictionary(uniqueKeysWithValues: (0..<8).map { (String($0), FloatingEdgeAttachment(edge: edge, fraction: 0.5)) })
                let before = attachments
                let frames = FloatingEdgeDock.frames(attachments, viewport: size)
                XCTAssertEqual(frames.count, 8); XCTAssertEqual(attachments, before)
                let viewport = CGRect(origin: .zero, size: size)
                for frame in frames.values { XCTAssertTrue(viewport.contains(frame)); XCTAssertTrue(frame.width > 0 && frame.height > 0) }
                let sorted = frames.values.sorted { edge.isVertical ? $0.minY < $1.minY : $0.minX < $1.minX }
                for pair in zip(sorted, sorted.dropFirst()) { XCTAssertFalse(pair.0.intersects(pair.1)) }
                XCTAssertEqual(frames, FloatingEdgeDock.frames(attachments, viewport: size))
            }
        }
    }
    func testDockMemoryIsPresentationOnlyAndSurvivesExistingSanitization() throws {
        var memory = BookWorkspaceMemory(bookID: "book", sourceHash: "hash")
        memory.pdf = .init(page: 104, scale: 2.77); memory.route = "view"
        memory.panels["reader.companion"] = .init(origin: .init(x: 400, y: 200), size: .init(width: 500, height: 620))
        let original = memory
        let attachment = FloatingEdgeAttachment(edge: .right, fraction: 0.35)
        FloatingEdgeDockMemory.save(attachment, windowID: "panel.reader.companion", in: &memory)
        let restored = try JSONDecoder().decode(BookWorkspaceMemory.self, from: JSONEncoder().encode(memory)).sanitized(bookID: "book", sourceHash: "hash")
        XCTAssertEqual(FloatingEdgeDockMemory.attachment("panel.reader.companion", in: restored), attachment)
        XCTAssertEqual(restored.pdf, original.pdf); XCTAssertEqual(restored.panels["reader.companion"], original.panels["reader.companion"])
        XCTAssertNil(FloatingEdgeDockMemory.attachment("another-window", in: restored))
        XCTAssertNil(FloatingEdgeDockMemory.attachment("panel.reader.companion", in: restored.sanitized(bookID: "another-book", sourceHash: "hash")))
        FloatingEdgeDockMemory.save(nil, windowID: "panel.reader.companion", in: &memory)
        XCTAssertEqual(memory, original)
        FloatingEdgeDockMemory.save(.init(edge: .left, fraction: .infinity), windowID: "bad", in: &memory)
        XCTAssertNil(FloatingEdgeDockMemory.attachment("bad", in: memory))
    }
    func testHandlesAvoidNavigationIncludingTransparentClickArea() {
        let viewport = CGSize(width: 1320, height: 860)
        let chrome = [CGRect(x: 16, y: 14, width: 500, height: 52),
                      CGRect(x: 1244, y: 14, width: 52, height: 52)]
        for edge in FloatingWindowEdge.allCases {
            let attachments = Dictionary(uniqueKeysWithValues: (0..<3).map { (String($0), FloatingEdgeAttachment(edge: edge, fraction: 0.2)) })
            let frames = FloatingEdgeDock.frames(attachments, viewport: viewport, avoiding: chrome)
            XCTAssertEqual(frames.count, 3)
            for frame in frames.values {
                for obstacle in chrome { XCTAssertFalse(frame.insetBy(dx: -10, dy: -10).intersects(obstacle)) }
            }
            XCTAssertEqual(frames, FloatingEdgeDock.frames(attachments, viewport: viewport, avoiding: Array(chrome.reversed())))
        }
    }
}
