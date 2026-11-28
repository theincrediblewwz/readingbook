import AppKit
import QuartzCore
import ReadingCore
import SwiftUI

/// Only changed groups borrow a temporary drawing surface. MapKit continues
/// to own fixed markers, routes, the camera and the final interactive frames.
struct SpatialMarkerMotion: Identifiable {
    static let duration: TimeInterval = 0.24
    let id = UUID()
    let start: TimeInterval
    let sprites: [Sprite]
    let arrivingIDs: Set<String>
    let resumedCount: Int

    struct Anchor {
        let coordinate: SpatialCoordinate
        var offset: CGPoint

        init(_ node: SpatialMarkerNode) {
            coordinate = node.coordinate
            offset = CGPoint(x: node.offsetX, y: node.offsetY)
        }

        @MainActor func point(in geometry: SpatialNativeMapGeometry) -> CGPoint? {
            geometry.point(coordinate.mapCoordinate).map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) }
        }
    }

    struct Pose {
        let point: CGPoint
        let contact: CGPoint
        let opacity: Double
        let scale: Double
    }

    struct Sprite {
        let node: SpatialMarkerNode
        let from: Anchor
        let to: Anchor
        let startOpacity: Double
        let startScale: Double
        let arriving: Bool

        @MainActor func pose(at progress: Double, in geometry: SpatialNativeMapGeometry) -> Pose? {
            guard let a = from.point(in: geometry), let b = to.point(in: geometry) else { return nil }
            let travel = SpatialMarkerMotion.ease(progress)
            let fade = SpatialMarkerMotion.ease(min(1, progress * 1.34))
            return Pose(point: CGPoint(x: a.x + (b.x - a.x) * travel, y: a.y + (b.y - a.y) * travel),
                        contact: arriving ? a : b, opacity: startOpacity + ((arriving ? 1 : 0) - startOpacity) * fade,
                        scale: startScale + ((arriving ? 1 : 0.62) - startScale) * travel)
        }
    }

    func progress(at time: TimeInterval) -> Double { min(1, max(0, (time - start) / Self.duration)) }

    private static func ease(_ value: Double) -> Double { value * value * (3 - 2 * value) }

    @MainActor static func make(from old: [SpatialMarkerNode], to new: [SpatialMarkerNode], previous: Self?,
                                geometry: SpatialNativeMapGeometry, size: CGSize) -> Self? {
        guard !old.isEmpty, !new.isEmpty, size.width > 0, size.height > 0 else { return nil }
        let time = CACurrentMediaTime()
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -64, dy: -64)
        func owners(_ nodes: [SpatialMarkerNode]) -> [String: SpatialMarkerNode] {
            var result: [String: SpatialMarkerNode] = [:]
            for node in nodes { for member in node.members { result[member.id] = node } }
            return result
        }
        func changing(_ node: SpatialMarkerNode, against owners: [String: SpatialMarkerNode]) -> SpatialMarkerNode? {
            guard let other = node.members.lazy.compactMap({ owners[$0.id] }).first,
                  node.id != other.id || node.members.map(\.id) != other.members.map(\.id)
                      || node.isExpandedMember != other.isExpandedMember else { return nil }
            return other
        }
        var current: [String: Pose] = [:]
        if let previous {
            let step = previous.progress(at: time)
            for sprite in previous.sprites {
                guard let pose = sprite.pose(at: step, in: geometry), pose.opacity > (current[sprite.node.id]?.opacity ?? 0) else { continue }
                current[sprite.node.id] = pose
            }
        }
        var resumed = 0
        func move(_ node: SpatialMarkerNode, related: SpatialMarkerNode, arriving: Bool) -> Sprite? {
            var start = Anchor(arriving ? related : node)
            let end = Anchor(arriving ? node : related)
            guard let initial = start.point(in: geometry), let last = end.point(in: geometry),
                  (bounds.contains(initial) || bounds.contains(last)), hypot(initial.x - last.x, initial.y - last.y) <= 260 else { return nil }
            let pose = current[node.id]
            if let pose {
                start.offset.x += pose.point.x - initial.x
                start.offset.y += pose.point.y - initial.y
                resumed += 1
            }
            return Sprite(node: node, from: start, to: end, startOpacity: pose?.opacity ?? (arriving ? 0 : 1),
                          startScale: pose?.scale ?? (arriving ? 0.66 : 1), arriving: arriving)
        }
        let oldOwners = owners(old), newOwners = owners(new)
        var arrivals: [Sprite] = []
        for node in new {
            if let other = changing(node, against: oldOwners), let sprite = move(node, related: other, arriving: true) {
                arrivals.append(sprite)
                if arrivals.count > 18 { return nil }
            }
        }
        let arriving = Set(arrivals.map(\.node.id))
        guard !arriving.isEmpty else { return nil }
        var departures: [Sprite] = []
        for node in old {
            if let other = changing(node, against: newOwners), arriving.contains(other.id),
               let sprite = move(node, related: other, arriving: false) {
                departures.append(sprite)
                if departures.count + arrivals.count > 32 { return nil }
            }
        }
        return Self(start: time, sprites: departures + arrivals, arrivingIDs: arriving, resumedCount: resumed)
    }
}

struct SpatialMarkerMotionLayer: View {
    let motion: SpatialMarkerMotion
    let geometry: SpatialNativeMapGeometry
    let overImagery: Bool
    var didFinish: (UUID) -> Void

    var body: some View {
        SpatialMarkerLayerDrawing(motion: motion, geometry: geometry, overImagery: overImagery)
            .allowsHitTesting(false).accessibilityHidden(true)
            .task(id: motion.id) {
                let remaining = max(0, motion.start + SpatialMarkerMotion.duration - CACurrentMediaTime())
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                didFinish(motion.id)
            }
    }
}

/// Keeps the marker artwork in retained layers while the live map moves beneath it.
private struct SpatialMarkerLayerDrawing: NSViewRepresentable {
    let motion: SpatialMarkerMotion
    let geometry: SpatialNativeMapGeometry
    let overImagery: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.present(motion, geometry: geometry, overImagery: overImagery, scheme: scheme, scale: scale)
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stop() }

    final class Surface: NSView {
        private struct Artwork: Hashable {
            let assetID: String
            let count: Int
            let action: Bool
            let selected: Bool
            let title: String?
            let titleCategory: SpatialMarkerCategory?
            let placement: SpatialMarkerTitlePlacement
            let annotationWidth: Double

            init(_ node: SpatialMarkerNode) {
                assetID = node.assetID
                count = node.isGroup ? node.members.count : 0
                action = !node.isGroup && node.members[0].routeID != nil
                selected = node.isSelected
                title = node.titleFrame == nil ? nil : node.title
                titleCategory = title == nil ? nil : node.members[0].category
                placement = title == nil ? .trailing : node.titlePlacement
                annotationWidth = node.annotationWidth
            }
        }

        private let faces = CALayer()
        private let links = CALayer()
        private var sprites: [(face: CALayer, neck: CAShapeLayer)] = []
        private var images: [Artwork: CGImage] = [:]
        private var motion: SpatialMarkerMotion?
        private weak var geometry: SpatialNativeMapGeometry?
        private var link: CADisplayLink?
        private var overImagery = false
        private var scheme = ColorScheme.light
        private var scale: CGFloat = 1
        private let padding: CGFloat = 4

        init() {
            super.init(frame: .zero)
            let root = CALayer()
            root.isGeometryFlipped = true
            root.masksToBounds = true
            root.addSublayer(links)
            root.addSublayer(faces)
            layer = root
            wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            startIfVisible()
        }

        func present(_ motion: SpatialMarkerMotion, geometry: SpatialNativeMapGeometry, overImagery: Bool,
                     scheme: ColorScheme, scale: CGFloat) {
            let appearanceChanged = self.scheme != scheme || self.overImagery != overImagery || self.scale != scale
            guard self.motion?.id != motion.id || appearanceChanged else { return }
            self.geometry = geometry
            self.motion = motion
            self.scheme = scheme
            self.overImagery = overImagery
            self.scale = scale
            if appearanceChanged { images.removeAll(keepingCapacity: true) }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            while sprites.count < motion.sprites.count {
                let face = CALayer(), neck = CAShapeLayer()
                neck.strokeColor = CGColor(gray: 1, alpha: 0.68)
                neck.fillColor = CGColor(red: 0.80, green: 0.89, blue: 1, alpha: 0.88)
                neck.lineWidth = 3.2
                faces.addSublayer(face)
                links.addSublayer(neck)
                sprites.append((face, neck))
            }
            for (index, entry) in sprites.enumerated() {
                entry.neck.isHidden = true
                entry.face.isHidden = true
                guard index < motion.sprites.count else { entry.face.contents = nil; continue }
                let node = motion.sprites[index].node
                let width = node.annotationWidth + padding * 2, height = node.annotationHeight + padding * 2
                entry.face.bounds = CGRect(x: 0, y: 0, width: width, height: height)
                entry.face.anchorPoint = CGPoint(x: (node.glyphCenterX + padding) / width, y: (node.glyphCenterY + padding) / height)
                entry.face.contentsScale = scale
                entry.face.contents = image(for: node)
            }
            CATransaction.commit()
            displayMotion(at: CACurrentMediaTime())
            startIfVisible()
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        private func startIfVisible() {
            guard window != nil else { stop(); return }
            guard let motion, motion.progress(at: CACurrentMediaTime()) < 1, link == nil else { return }
            let display = displayLink(target: self, selector: #selector(onFrame(_:)))
            display.add(to: .main, forMode: .common)
            link = display
        }

        @objc private func onFrame(_ display: CADisplayLink) { displayMotion(at: CACurrentMediaTime()) }

        private func image(for node: SpatialMarkerNode) -> CGImage? {
            let key = Artwork(node)
            if let image = images[key] { return image }
            let renderer = ImageRenderer(content: SpatialMarkerFace(node: node, overImagery: overImagery)
                .padding(padding).environment(\.colorScheme, scheme))
            renderer.scale = scale
            guard let image = renderer.cgImage else { return nil }
            if images.count >= 64 { images.removeAll(keepingCapacity: true) }
            images[key] = image
            return image
        }

        private func displayMotion(at time: CFTimeInterval) {
            guard let motion, let geometry else { return }
            let progress = motion.progress(at: time)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, sprite) in motion.sprites.enumerated() {
                let (face, neck) = sprites[index]
                guard let pose = sprite.pose(at: progress, in: geometry) else {
                    face.isHidden = true; neck.isHidden = true; continue
                }
                face.isHidden = pose.opacity <= 0.01
                face.position = pose.point
                face.opacity = Float(pose.opacity)
                face.setAffineTransform(CGAffineTransform(scaleX: pose.scale, y: pose.scale))
                if let contact = Self.contactPath(pose, progress: progress) {
                    neck.path = contact.path
                    neck.opacity = Float(contact.opacity)
                    neck.isHidden = false
                } else { neck.isHidden = true }
            }
            CATransaction.commit()
            if progress >= 1 { stop() }
        }

        private static func contactPath(_ pose: SpatialMarkerMotion.Pose, progress: Double) -> (path: CGPath, opacity: Double)? {
            let start = pose.contact, end = pose.point
            let x = end.x - start.x, y = end.y - start.y, distance = hypot(x, y)
            guard (3...56).contains(distance), progress < 1 else { return nil }
            let adhesion = 1 - distance / 56
            let alpha = min(1, sin(progress * .pi) * 2) * sqrt(adhesion)
            guard alpha > 0.02 else { return nil }
            let width = max(2, 7 * sqrt(adhesion))
            let neck = width * adhesion * 0.22
            func point(_ along: Double, _ across: Double) -> CGPoint {
                CGPoint(x: start.x + x * along - y / distance * across, y: start.y + y * along + x / distance * across)
            }
            let path = CGMutablePath()
            path.move(to: point(0, width))
            path.addCurve(to: point(1, width), control1: point(0.4, neck), control2: point(0.6, neck))
            path.addQuadCurve(to: point(1, -width), control: point(1 + width / distance, 0))
            path.addCurve(to: point(0, -width), control1: point(0.6, -neck), control2: point(0.4, -neck))
            path.addQuadCurve(to: point(0, width), control: point(-width / distance, 0))
            path.closeSubpath()
            return (path, Double(alpha))
        }
    }
}
