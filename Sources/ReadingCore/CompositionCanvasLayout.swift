import Foundation

extension CompositionDefinition {
    /// A direct map under an overlay can use the whole viewport. Nested rows
    /// and columns retain their document-scrolling behavior.
    public var canvasMapPart: CompositionPart? {
        guard let root = layout.first(where: { $0.id == rootID }), root.kind == .overlay,
              let first = root.children.first, let node = layout.first(where: { $0.id == first }), node.kind == .part,
              let part = parts.first(where: { $0.id == node.partID }), part.primitive == .map else { return nil }
        return part
    }

    /// A standalone excerpt bound to a whole reading range belongs to the
    /// canvas controls. A selection-bound excerpt or a tab still follows its
    /// own layout and selection rules.
    public var canvasRangeExcerptPanels: [CompositionLayoutNode] {
        guard let map = canvasMapPart, let root = layout.first(where: { $0.id == rootID }) else { return [] }
        return root.children.dropFirst().compactMap { id in
            guard let node = layout.first(where: { $0.id == id }), node.kind == .part,
                  let part = parts.first(where: { $0.id == node.partID && $0.primitive == .sourceExcerpt }),
                  part.selectionGroup == map.selectionGroup,
                  let source = sources.first(where: { $0.id == part.sourceID }), source.relation == .none else { return nil }
            return node
        }
    }
    public func parts(inLayout id: String) -> [CompositionPart] {
        var visited = Set<String>()
        func walk(_ id: String) -> [CompositionPart] {
            guard visited.count < 48, visited.insert(id).inserted, let node = layout.first(where: { $0.id == id }) else { return [] }
            if node.kind == .part { return parts.filter { $0.id == node.partID } }
            return node.children.flatMap(walk)
        }
        return walk(id)
    }
    /// Match the rendered branch, including nested tabs. An inactive tab may
    /// contain a valid detail renderer but cannot own content on screen.
    public func visibleParts(inLayout id: String, selectedTabs: [String: String] = [:]) -> [CompositionPart] {
        var visited = Set<String>()
        func walk(_ id: String) -> [CompositionPart] {
            guard visited.count < 48, visited.insert(id).inserted,
                  let node = layout.first(where: { $0.id == id }) else { return [] }
            if node.kind == .part { return parts.filter { $0.id == node.partID } }
            if node.kind == .tabs {
                let selected = selectedTabs[id].flatMap { node.children.contains($0) ? $0 : nil } ?? node.children.first
                return selected.map(walk) ?? []
            }
            return node.children.flatMap(walk)
        }
        return walk(id)
    }
}

/// Screen geometry only. Moving a card never rewrites map coordinates or facts.
public enum CompositionCanvasLayout {
    public enum TimelineShelf: Equatable, Sendable { case annotations, intervalDetails }

    public static func isCompact(_ viewport: CGSize) -> Bool {
        isNarrow(viewport.width) && viewport.height > 0 && viewport.height < 680
    }

    public static func isNarrow(_ width: CGFloat) -> Bool { width > 0 && width < 880 }
    public static func tabStripHeight(width: CGFloat) -> CGFloat { width < 420 ? 42 : 58 }
    public static func tabStripGap(width: CGFloat) -> CGFloat { width < 420 ? 4 : 14 }

    /// The vertical space above an ordinary, bottom-docked timeline.
    public static func spaceAboveTimeline(_ timelines: [CGRect], in viewport: CGSize, startingAt top: CGFloat? = nil) -> CGFloat? {
        let bounds = usable(viewport)
        let top = top ?? bounds.minY
        let space = timelines.filter { $0.maxY >= bounds.maxY - 1 }.map { $0.minY - top - 12 }.min()
        return space.flatMap { $0 >= 132 ? $0 : nil }
    }

    /// Initial packing is a suggestion. Retain each shown card's screen origin
    /// before a pointer move or map camera update can run the packer again.
    /// Existing positions win; adding or hiding a card must not move its peers.
    public static func retainingPositions(_ positions: [String: CGPoint], frames: [String: CGRect], viewport: CGSize) -> [String: CGPoint] {
        guard viewport.width.isFinite, viewport.height.isFinite, viewport.width > 0, viewport.height > 0 else { return positions }
        var result = positions
        for (id, frame) in frames where result[id] == nil {
            guard !frame.isNull, !frame.isInfinite, frame.width > 0, frame.height > 0,
                  frame.minX.isFinite, frame.minY.isFinite else { continue }
            result[id] = CGPoint(x: min(1, max(0, frame.minX / viewport.width)),
                                 y: min(1, max(0, frame.minY / viewport.height)))
        }
        return result
    }

    /// Compute once for drawing, hit testing and map occlusion. At most seven
    /// direct cards; candidate positions depend on cards, never on map nodes.
    public static func frames(in definition: CompositionDefinition, viewport: CGSize,
                              collapsed: Set<String> = [], visible: Set<String>? = nil,
                              anchors: [String: CGPoint] = [:], selectedTabs: [String: String] = [:], avoiding fixedControls: [CGRect] = [],
                              positions: [String: CGPoint] = [:], sizes: [String: CGSize] = [:], expandedTimelines: Set<String> = [],
                              timelineShelves: [String: TimelineShelf] = [:], automaticPositions: [String: CGPoint] = [:]) -> [String: CGRect] {
        guard definition.canvasMapPart != nil,
              let root = definition.layout.first(where: { $0.id == definition.rootID }) else { return [:] }
        let nodes = root.children.dropFirst().compactMap { id in definition.layout.first { $0.id == id } }
            .filter { visible?.contains($0.id) ?? true }
        let compact = isCompact(viewport)
        let activeParts = Dictionary(nodes.map { ($0.id, definition.visibleParts(inLayout: $0.id, selectedTabs: selectedTabs)) }, uniquingKeysWith: { first, _ in first })
        let axes = nodes.compactMap { node -> (String, CompositionPart)? in
            guard let parts = activeParts[node.id], parts.count == 1, let part = parts.first, part.primitive == .timeline,
                  !collapsed.contains(part.id), !expandedTimelines.contains(part.id) else { return nil }
            return (node.id, part)
        }
        func anchor(_ node: CompositionLayoutNode) -> CGPoint? {
            activeParts[node.id]?.compactMap { anchors[$0.selectionGroup] }.first { $0.x.isFinite && $0.y.isFinite }
        }
        func arrange(reservingDetail: Bool) -> [String: CGRect] {
            var result: [String: CGRect] = [:], obstacles = fixedControls
            func position(_ node: CompositionLayoutNode) -> CGPoint? {
                (positions[node.id] ?? automaticPositions[node.id]).flatMap { point in
                    point.x.isFinite && point.y.isFinite && (0...1).contains(point.x) && (0...1).contains(point.y) ? point : nil
                }
            }
            func rank(_ node: CompositionLayoutNode) -> Int {
                if position(node) != nil { return -1 }
                if node.presentation == .contextual { return reservingDetail && anchor(node) == nil ? 1 : 3 }
                let parts = activeParts[node.id] ?? []
                return reservingDetail && parts.count == 1 && parts[0].primitive == .timeline ? 2 : 0
            }
            for priority in -1...3 {
                for node in nodes where rank(node) == priority {
                    let contextual = node.presentation == .contextual
                    let parts = activeParts[node.id] ?? []
                    let primitive = parts.count == 1 ? parts[0].primitive : nil
                    let timeline = primitive == .timeline
                    let expanded = timeline && parts.contains { expandedTimelines.contains($0.id) }
                    let trackCount = timeline ? (parts.first?.timelineTracks?.count ?? 0) : 0
                    let defaultHeight: CGFloat = timeline ? min(600, 340 + CGFloat(trackCount) * 52) : (primitive == .objectList ? 304 : 336)
                    let savedSize = sizes[node.id].flatMap { size in
                        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0 ? size : nil
                    }
                    let width = savedSize?.width ?? min(contextual ? 430 : (timeline ? 760 : 680),
                        max(timeline ? 520 : 260, viewport.width * (node.fraction ?? 0.4)))
                    let collapsedHeight = collapsedHeight(in: definition, layoutID: node.id,
                        width: min(width, usable(viewport).width), collapsed: collapsed, selectedTabs: selectedTabs)
                    let heightLimit: CGFloat
                    if expanded { heightLimit = usable(viewport).height }
                    else if timeline, let part = parts.first, timelineShelves[part.id] == .intervalDetails {
                        heightLimit = max(372, viewport.height * 0.65)
                    } else if compact && timeline {
                        // One additional lane fits above the pinned axis in an annotated card.
                        heightLimit = max(parts.first.flatMap { timelineShelves[$0.id] } == .annotations ? 312 : 260, viewport.height * 0.43)
                    } else { heightLimit = viewport.height * 0.65 }
                    let size = CGSize(width: width,
                        height: collapsedHeight ?? savedSize?.height ?? min(max(120, CGFloat(node.preferredHeight ?? Double(defaultHeight))), max(120, heightLimit)))
                    let frame: CGRect
                    if let position = position(node) {
                        frame = positioned(size: size, origin: CGPoint(x: position.x * viewport.width, y: position.y * viewport.height), in: viewport)
                    } else if contextual {
                        if reservingDetail, anchor(node) == nil {
                            frame = docked(size: size, in: viewport, dock: .topLeading, avoiding: obstacles)
                        } else { frame = self.contextual(size: size, near: anchor(node), in: viewport, avoiding: obstacles) }
                    } else { frame = docked(size: size, in: viewport, dock: node.dock ?? .bottomLeading, avoiding: obstacles) }
                    result[node.id] = frame; obstacles.append(frame)
                }
            }
            return result
        }
        // Tops and manually chosen dimensions remain stable. Scrollable cards
        // can use less height while the bottom axis is open.
        func fitAboveTimeline(_ frames: [String: CGRect]) -> [String: CGRect] {
            let bounds = usable(viewport)
            let narrow = isNarrow(viewport.width)
            var fitted = frames
            for node in nodes where sizes[node.id] == nil {
                guard let parts = activeParts[node.id], let card = parts.first,
                      !parts.contains(where: { $0.primitive == .timeline }),
                      let cardFrame = frames[node.id] else { continue }
                let isContextual = node.presentation == .contextual
                let detail = isContextual && [.objectDetail, .sourceExcerpt].contains(card.primitive)
                let scrollableList = !isContextual && parts.count == 1 && [.objectList, .table].contains(card.primitive)
                if narrow && detail && positions[node.id] != nil { continue }
                if narrow && positions[node.id] == nil && (detail || scrollableList) {
                    let minimum: CGFloat = detail ? (node.kind == .tabs ? 154 : 124) : 152
                    let available = axes.compactMap { id, axis -> CGFloat? in
                        // The axis can keep its origin as content reflows, so
                        // its lower edge need not touch the viewport anymore.
                        guard (detail ? axis.timeGroup == card.timeGroup : positions[id] == nil), let timeline = frames[id],
                              timeline.intersects(cardFrame) else { return nil }
                        let height = timeline.minY - cardFrame.minY - 12
                        return height >= minimum ? height : nil
                    }.min()
                    if let available { fitted[node.id]?.size.height = min(cardFrame.height, available) }
                    continue
                }
                guard cardFrame.minY <= bounds.minY + 1,
                      compact || (!isContextual && card.primitive == .objectList) else { continue }
                let timelines = axes.compactMap { id, axis -> CGRect? in
                    guard compact || (axis.sourceID == card.sourceID && axis.timeGroup == card.timeGroup),
                          let frame = frames[id], frame.intersects(cardFrame) else { return nil }
                    return frame
                }
                if let height = spaceAboveTimeline(timelines, in: viewport, startingAt: cardFrame.minY),
                   height >= (compact ? 132 : 152) { fitted[node.id]?.size.height = min(cardFrame.height, height) }
            }
            return fitted
        }
        let original = fitAboveTimeline(arrange(reservingDetail: false))
        guard nodes.contains(where: { $0.presentation == .contextual && anchor($0) == nil }) else { return original }
        let alternative = fitAboveTimeline(arrange(reservingDetail: true))
        func obstacles(_ frames: [String: CGRect]) -> [CGRect] { fixedControls + Array(frames.values) }
        func overlap(_ frames: [String: CGRect]) -> CGFloat {
            let rects = obstacles(frames)
            var area: CGFloat = 0
            for i in rects.indices { for j in rects.indices where i < j {
                let rect = rects[i].intersection(rects[j])
                if !rect.isNull { area += rect.width * rect.height }
            } }
            return area
        }
        // Do not trade readable cards for a larger nominal map. Small windows
        // often cannot fit the compact stack; retain the existing arrangement.
        guard overlap(alternative) <= overlap(original) + 0.001 else { return original }
        let bounds = CGRect(origin: .zero, size: viewport)
        func clearArea(_ frames: [String: CGRect]) -> CGFloat {
            SpatialViewportVisibility.availableRect(in: bounds, excluding: obstacles(frames), padding: 28).map { $0.width * $0.height } ?? 0
        }
        return clearArea(alternative) > clearArea(original) ? alternative : original
    }

    /// Match the visible SwiftUI branch and its header/spacing. Inactive tabs
    /// must not keep an otherwise collapsed floating container full-height.
    /// nil means at least one visible leaf still needs its normal content area.
    public static func collapsedHeight(in definition: CompositionDefinition, layoutID: String, width: CGFloat,
                                       collapsed: Set<String>, selectedTabs: [String: String] = [:]) -> CGFloat? {
        var visited = Set<String>()
        func walk(_ id: String, width: CGFloat) -> CGFloat? {
            guard visited.count < 48, visited.insert(id).inserted,
                  let node = definition.layout.first(where: { $0.id == id }) else { return nil }
            if node.kind == .part {
                guard let part = node.partID, collapsed.contains(part) else { return nil }
                return 60
            }
            if node.kind == .tabs {
                guard let selected = selectedTabs[id].flatMap({ node.children.contains($0) ? $0 : nil }) ?? node.children.first,
                      let height = walk(selected, width: width) else { return nil }
                return tabStripHeight(width: width) + tabStripGap(width: width) + height
            }
            guard !node.children.isEmpty else { return nil }
            let available = max(1, width - CGFloat(node.children.count - 1) * 18)
            let weights = node.children.map { child in definition.layout.first { $0.id == child }?.fraction ?? 1 }
            let total = max(0.001, weights.reduce(0, +))
            let horizontal = node.kind == .row && width >= 740 && weights.allSatisfy { available * CGFloat($0 / total) >= 260 }
            var heights: [CGFloat] = []
            for (index, child) in node.children.enumerated() {
                guard let height = walk(child, width: horizontal ? available * CGFloat(weights[index] / total) : width) else { return nil }
                heights.append(height)
            }
            if node.kind == .overlay, width >= 740 { return max(440, heights.max() ?? 0) }
            if horizontal { return heights.max() }
            return heights.reduce(0, +) + CGFloat(heights.count - 1) * 18
        }
        return walk(layoutID, width: width)
    }

    public static func docked(size: CGSize, in viewport: CGSize, dock: FloatingPanelDock, avoiding: [CGRect] = []) -> CGRect {
        let bounds = usable(viewport), size = fitted(size, in: bounds)
        let x: CGFloat, y: CGFloat
        switch dock {
        case .topLeading: x = bounds.minX; y = bounds.minY
        case .topTrailing: x = bounds.maxX - size.width; y = bounds.minY
        case .bottomLeading: x = bounds.minX; y = bounds.maxY - size.height
        case .bottomTrailing: x = bounds.maxX - size.width; y = bounds.maxY - size.height
        case .bottomCenter: x = bounds.midX - size.width / 2; y = bounds.maxY - size.height
        }
        let origin = CGPoint(x: x, y: y)
        return best(size: size, bounds: bounds, origins: [origin], avoiding: avoiding, reference: origin, anchor: nil)
    }
    /// User placement wins over automatic packing. Keep its title on screen;
    /// other automatically positioned cards can still avoid this rectangle.
    public static func positioned(size: CGSize, origin: CGPoint, in viewport: CGSize) -> CGRect {
        let bounds = usable(viewport), size = fitted(size, in: bounds)
        let x = origin.x.isFinite ? origin.x : bounds.minX, y = origin.y.isFinite ? origin.y : bounds.minY
        return CGRect(x: min(max(bounds.minX, x), bounds.maxX - size.width),
                      y: min(max(bounds.minY, y), bounds.maxY - size.height), width: size.width, height: size.height)
    }
    public static func contextual(size: CGSize, near anchor: CGPoint?, in viewport: CGSize, avoiding: [CGRect] = []) -> CGRect {
        let bounds = usable(viewport), size = fitted(size, in: bounds)
        let point = anchor.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil } ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let gap: CGFloat = 28
        let origins = [CGPoint(x: point.x + gap, y: point.y - size.height / 2),
                       CGPoint(x: point.x - gap - size.width, y: point.y - size.height / 2),
                       CGPoint(x: point.x - size.width / 2, y: point.y - gap - size.height),
                       CGPoint(x: point.x - size.width / 2, y: point.y + gap)]
        return best(size: size, bounds: bounds, origins: origins, avoiding: avoiding,
                    reference: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), anchor: point)
    }
    private static func best(size: CGSize, bounds: CGRect, origins: [CGPoint], avoiding: [CGRect], reference: CGPoint, anchor: CGPoint?) -> CGRect {
        let obstacles = avoiding.filter { !$0.isNull && !$0.isInfinite && $0.minX.isFinite && $0.minY.isFinite && $0.width.isFinite && $0.height.isFinite }
        // Obstacle edges make usable space below the toolbar and beside other
        // cards discoverable even when the anchor is near a viewport corner.
        var xs = [bounds.minX, bounds.maxX - size.width] + origins.map(\.x)
        var ys = [bounds.minY, bounds.maxY - size.height] + origins.map(\.y)
        for rect in obstacles.prefix(8) {
            xs += [rect.minX - size.width - 12, rect.maxX + 12]
            ys += [rect.minY - size.height - 12, rect.maxY + 12]
        }
        xs = Array(Set(xs.map { min(bounds.maxX - size.width, max(bounds.minX, $0)) })).sorted()
        ys = Array(Set(ys.map { min(bounds.maxY - size.height, max(bounds.minY, $0)) })).sorted()
        var winner = CGRect(origin: bounds.origin, size: size), minimum = CGFloat.infinity
        for x in xs { for y in ys {
            let rect = CGRect(x: x, y: y, width: size.width, height: size.height)
            let overlap = obstacles.reduce(CGFloat.zero) { total, other in
                let intersection = rect.intersection(other)
                return total + (intersection.isNull ? 0 : intersection.width * intersection.height)
            }
            let coversAnchor: CGFloat = anchor.map { rect.insetBy(dx: -12, dy: -12).contains($0) } == true ? size.width * size.height : 0
            let score = overlap * 100 + coversAnchor * 4 + hypot(rect.minX - reference.x, rect.minY - reference.y)
            if score < minimum { winner = rect; minimum = score }
        } }
        return winner
    }
    public static func resizeBounds(in viewport: CGSize) -> CGRect { usable(viewport) }
    private static func usable(_ viewport: CGSize) -> CGRect {
        let width = viewport.width.isFinite ? max(1, viewport.width) : 1
        let height = viewport.height.isFinite ? max(1, viewport.height) : 1
        let inset = min(12, width / 10, height / 10, max(0, width - 1) / 2, max(0, height - 1) / 2)
        // The map reaches every edge, while its cards leave the main window's
        // navigation and companion launchers clear. Drawing and camera fitting
        // use these same frames, rather than a padding applied only to the view.
        let top = min(76, max(inset, (height - 1) / 2))
        return CGRect(x: inset, y: top, width: max(1, width - 2 * inset), height: max(1, height - top - inset))
    }
    private static func fitted(_ size: CGSize, in bounds: CGRect) -> CGSize {
        CGSize(width: min(bounds.width, size.width.isFinite ? max(1, size.width) : bounds.width),
               height: min(bounds.height, size.height.isFinite ? max(1, size.height) : bounds.height))
    }
}
