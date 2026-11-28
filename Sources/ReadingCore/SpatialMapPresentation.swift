import Foundation

/// Display assets are independent of a book's schema. Unknown action kinds
/// remain valid shared knowledge and use the neutral asset.
public struct SpatialMarkerAsset: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    public let tint: String
    public let aliases: [String]
}
public enum SpatialMarkerAssets {
    public static let all: [SpatialMarkerAsset] = [
        .init(id: "fire", title: "火攻", symbol: "flame.fill", tint: "fire", aliases: ["火攻", "纵火", "縱火", "fire", "fire_attack"]),
        .init(id: "battle", title: "交战", symbol: "swords", tint: "battle", aliases: ["战斗", "戰鬥", "交战", "交戰", "进攻", "進攻", "battle", "attack", "伏击", "伏擊", "设伏", "設伏"]),
        .init(id: "retreat", title: "撤退", symbol: "arrow.uturn.backward", tint: "retreat", aliases: ["撤退", "退军", "退軍", "脱身", "脫身", "retreat", "withdrawal"]),
        .init(id: "march", title: "行军", symbol: "shoeprints.fill", tint: "march", aliases: ["行军", "行軍", "进兵", "進兵", "移兵", "调兵", "調兵", "movement", "march"]),
        .init(id: "water", title: "水上行程", symbol: "sailboat.fill", tint: "water", aliases: ["渡河", "密渡", "渡江", "航行", "water", "crossing", "naval", "voyage", "sailing"]),
        .init(id: "camp", title: "驻营", symbol: "tent.fill", tint: "camp", aliases: ["驻营", "駐營", "进驻", "進駐", "下寨", "驻扎", "駐紮", "camp"]),
        .init(id: "meeting", title: "会见", symbol: "person.2.fill", tint: "meeting", aliases: ["会盟", "會盟", "会见", "會見", "meeting", "alliance"]),
        .init(id: "arrival", title: "抵达", symbol: "flag.fill", tint: "march", aliases: ["抵达", "抵達", "arrival"]),
        .init(id: "transport", title: "运输", symbol: "shippingbox.fill", tint: "camp", aliases: ["运输", "運輸", "运粮", "運糧", "transport", "supply"]),
        .init(id: "observation", title: "观测", symbol: "binoculars.fill", tint: "water", aliases: ["observation", "观测", "觀測"]),
        .init(id: "measurement", title: "测量", symbol: "ruler", tint: "water", aliases: ["measurement", "测量", "測量"]),
        .init(id: "repair", title: "修复", symbol: "wrench.and.screwdriver.fill", tint: "camp", aliases: ["repair", "修复", "修復"]),
        .init(id: "warning", title: "警示", symbol: "exclamationmark.triangle.fill", tint: "fire", aliases: ["warning", "警示"]),
        .init(id: "sample", title: "采样", symbol: "leaf.fill", tint: "retreat", aliases: ["sample", "采样", "採樣"]),
        .init(id: "person", title: "人物", symbol: "person.fill", tint: "neutral", aliases: ["person", "presence"]),
        .init(id: "place", title: "地点", symbol: "smallcircle.filled.circle", tint: "neutral", aliases: ["place", "entityLocation"]),
        .init(id: "group", title: "一组记录", symbol: "rectangle.stack", tint: "neutral", aliases: []),
        .init(id: "event", title: "事件", symbol: "doc.text.fill", tint: "neutral", aliases: ["event", "eventLocation"])
    ]
    public static var selectable: [SpatialMarkerAsset] { all.filter { $0.id != "group" } }
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    private static let titleHints = all.filter { !["person", "place", "group", "event"].contains($0.id) }
    private static let byKind: [String: SpatialMarkerAsset] = {
        var result: [String: SpatialMarkerAsset] = [:]
        for asset in all { for key in [asset.id] + asset.aliases { if result[key.lowercased()] == nil { result[key.lowercased()] = asset } } }
        return result
    }()
    public static func asset(_ id: String) -> SpatialMarkerAsset { byID[id] ?? byID["event"]! }
    public static func validate(_ mappings: [String: String]) throws {
        guard mappings.count <= 32, mappings.allSatisfy({ kind, id in
            !kind.isEmpty && kind == kind.trimmingCharacters(in: .whitespacesAndNewlines) && kind.utf8.count <= 80 && byID[id] != nil && id != "group"
        }) else { throw ReadingError.invalid("地图markerAssets最多32项；键为实际kind（1至80字节），值须为素材目录中的ID。分组图标由显示器自动选择。") }
    }
    /// Title fallback chooses a visual hint, never writes an event category.
    public static func resolve(kind: String, title: String = "", fallback: String = "event", mappings: [String: String]? = nil) -> SpatialMarkerAsset {
        let key = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let id = mappings?[kind], let chosen = byID[id], id != "group" { return chosen }
        if let exact = byKind[key],
           !["event", "place", "group"].contains(exact.id) { return exact }
        if mappings == nil, fallback != "place", fallback != "person" {
            let text = String(title.prefix(160)).lowercased()
            if let hint = titleHints.first(where: { asset in asset.aliases.contains { $0.count >= 2 && text.contains($0.lowercased()) } }) { return hint }
        }
        return asset(fallback)
    }
}

public enum SpatialMarkerCategory: String, CaseIterable, Codable, Hashable, Sendable {
    case event, place, route, person, other

    public var title: String {
        switch self {
        case .event: "事件"
        case .place: "地点"
        case .route: "路线"
        case .person: "人物"
        case .other: "其他"
        }
    }
}

/// An annotation's geographic identity never changes when its screen layout
/// changes. These values are transient; no new facts or coordinates are saved.
public struct SpatialMarkerSeed: Identifiable, Hashable, Sendable {
    public var id: String
    public var objectID: String?
    public var routeID: String?
    public var title: String
    public var subtitle: String
    public var coordinate: SpatialCoordinate
    public var assetID: String
    public var affinityID: String?
    public var affinityTitle: String?
    public var routeProgress: SpatialRouteProgress?
    private let pointCategory: SpatialMarkerCategory
    public var category: SpatialMarkerCategory { routeID == nil ? pointCategory : .route }
    public init(id: String, objectID: String? = nil, routeID: String? = nil, title: String, subtitle: String = "",
                coordinate: SpatialCoordinate, assetID: String, affinityID: String? = nil, affinityTitle: String? = nil,
                pointCategory: SpatialMarkerCategory = .other, routeProgress: SpatialRouteProgress? = nil) {
        self.id = id; self.objectID = objectID; self.routeID = routeID; self.title = title; self.subtitle = subtitle
        self.coordinate = coordinate; self.assetID = assetID; self.affinityID = affinityID; self.affinityTitle = affinityTitle
        self.pointCategory = pointCategory
        self.routeProgress = routeProgress
    }
}
public struct SpatialMarkerScreenPoint: Sendable {
    public var seed: SpatialMarkerSeed
    public var x: Double
    public var y: Double
    public init(seed: SpatialMarkerSeed, x: Double, y: Double) { self.seed = seed; self.x = x; self.y = y }
}
public enum SpatialMarkerTitlePlacement: String, Hashable, Sendable {
    case trailing, leading, above, below
}
public struct SpatialMarkerNode: Identifiable, Hashable, Sendable {
    public var id: String
    public var members: [SpatialMarkerSeed]
    public var offsetX: Double = 0
    public var offsetY: Double = 0
    public var showsTitle: Bool = false
    /// Only the label changes position. The glyph stays at its real coordinate.
    public var titlePlacement: SpatialMarkerTitlePlacement = .trailing
    public var titleOnLeading: Bool { titlePlacement == .leading }
    public var isSelected: Bool = false
    /// A temporary screen fan. The member's geographic coordinate is unchanged.
    public var isExpandedMember: Bool = false
    public var coordinate: SpatialCoordinate { members[0].coordinate }
    public var isGroup: Bool { members.count > 1 }
    public var title: String { isGroup ? (members[0].affinityTitle ?? "同处记录") : members[0].title }
    public var assetID: String { isGroup ? "group" : members[0].assetID }
    private var verticalTitle: Bool { showsTitle && !isGroup && [.above, .below].contains(titlePlacement) }
    // Fanned members reserve a 44-point square when packing. Their own
    // horizontal label needs to start outside that square as well.
    private var fanTitleSpacing: Double { isExpandedMember ? 6 : 0 }
    public var annotationWidth: Double { isGroup ? 68 : showsTitle ? (verticalTitle ? 144 : 172 + fanTitleSpacing) : 32 }
    public var annotationHeight: Double { verticalTitle ? 76 : 44 }
    public var glyphCenterX: Double {
        showsTitle && !isGroup && !verticalTitle ? (titleOnLeading ? annotationWidth - 19 : 19) : annotationWidth / 2
    }
    public var glyphCenterY: Double { verticalTitle && titlePlacement == .above ? 54 : 22 }
    /// Label bounds in annotation space, shared by packing and native rendering.
    public var titleFrame: CGRect? {
        guard showsTitle, !isGroup else { return nil }
        if verticalTitle { return CGRect(x: 8, y: titlePlacement == .above ? 0 : 48, width: 128, height: 28) }
        return CGRect(x: titleOnLeading ? 6 : 38 + fanTitleSpacing, y: 8, width: 128, height: 28)
    }
}
public struct SpatialMarkerLayout: Sendable {
    public var nodes: [SpatialMarkerNode]
    public var candidateCount: Int
    public var distanceChecks: Int
    public var overlapChecks: Int = 0
}

public enum SpatialMarkerPacking {
    public static let maximumMarkers = 2048
    public static func isCoincident(_ members: [SpatialMarkerSeed]) -> Bool {
        guard members.count > 1, let first = members.first else { return false }
        return members.allSatisfy {
            abs($0.coordinate.latitude - first.coordinate.latitude) < 0.0000001
                && abs($0.coordinate.longitude - first.coordinate.longitude) < 0.0000001
        }
    }
    /// A presentation ceiling is not a book-data ceiling. Keep selected records
    /// first; callers disclose the partial display and can narrow their scope.
    public static func boundedSeeds(_ seeds: [SpatialMarkerSeed], selectedObjectIDs: Set<String> = [], selectedRouteID: String? = nil) -> [SpatialMarkerSeed] {
        guard seeds.count > maximumMarkers else { return seeds }
        let selected: (SpatialMarkerSeed) -> Bool = { $0.objectID.map(selectedObjectIDs.contains) == true || ($0.routeID != nil && $0.routeID == selectedRouteID) }
        let priority = Array(seeds.lazy.filter(selected).prefix(maximumMarkers))
        return priority + seeds.lazy.filter { !selected($0) }.prefix(maximumMarkers - priority.count)
    }
    /// Distance decisions use actual projected points. Buckets only accelerate
    /// neighbour lookup: moving across a bucket edge cannot change a decision.
    /// Each group is bounded around a stable leader, never a transitive chain
    /// that could turn nearby records into a continent-sized "battle".
    public static func layout(_ input: [SpatialMarkerScreenPoint], width: Double, height: Double,
                              selectedObjectIDs: Set<String> = [], selectedRouteID: String? = nil,
                              radius: Double = 42, showTitles: Bool = false, retainOffscreen: Bool = false,
                              revealCoincident: Bool = false, previousNodes: [SpatialMarkerNode] = []) -> SpatialMarkerLayout {
        guard width.isFinite, height.isFinite, width > 0, height > 0, width <= 10_000_000, height <= 10_000_000,
              radius.isFinite, radius >= 24, radius <= 100,
              input.count <= maximumMarkers else { return .init(nodes: [], candidateCount: 0, distanceChecks: 0) }
        struct Cell: Hashable { let x: Int; let y: Int; let affinity: String }
        struct Group { var leader: SpatialMarkerScreenPoint; var members: [SpatialMarkerSeed] }
        var previousLeaders: [String: String] = [:]
        for node in previousNodes where node.isGroup {
            for member in node.members.dropFirst() { previousLeaders[member.id] = node.members[0].id }
        }
        // Existing neighbors have a little room before splitting. A quick
        // reversal near the threshold cannot repeatedly rebuild both badges.
        let releaseRadius = radius + min(8, radius * 0.2)
        let cellSize = previousLeaders.isEmpty ? radius : releaseRadius
        let points = input.filter { $0.x.isFinite && $0.y.isFinite && $0.seed.coordinate.latitude.isFinite && $0.seed.coordinate.longitude.isFinite
            && abs($0.seed.coordinate.latitude) <= 90 && abs($0.seed.coordinate.longitude) <= 180
            && !$0.seed.id.isEmpty && abs($0.x) <= 10_000_000 && abs($0.y) <= 10_000_000
            && (retainOffscreen || ($0.x >= -radius && $0.x <= width + radius && $0.y >= -radius && $0.y <= height + radius)) }
            .sorted { $0.seed.id < $1.seed.id }
        var seen = Set<String>(), groups: [Group] = [], cells: [Cell: [Int]] = [:], selected: [SpatialMarkerScreenPoint] = [], checks = 0
        func isSelected(_ seed: SpatialMarkerSeed) -> Bool { seed.objectID.map(selectedObjectIDs.contains) == true || (seed.routeID != nil && seed.routeID == selectedRouteID) }
        for point in points where seen.insert(point.seed.id).inserted {
            if isSelected(point.seed) { selected.append(point); continue }
            let x = Int(floor(point.x / cellSize)), y = Int(floor(point.y / cellSize)), affinity = point.seed.affinityID ?? ""
            var best: Int?, distance = Double.infinity, keepsGroup = false
            for dx in -1...1 { for dy in -1...1 {
                for index in cells[Cell(x: x + dx, y: y + dy, affinity: affinity)] ?? [] {
                    checks += 1
                    let leader = groups[index].leader, dx = point.x - leader.x, dy = point.y - leader.y, value = dx * dx + dy * dy
                    let sameGroup = previousLeaders[point.seed.id] == leader.seed.id
                    let limit = sameGroup ? releaseRadius : radius
                    guard value <= limit * limit, !keepsGroup || sameGroup else { continue }
                    if sameGroup && !keepsGroup || value < distance || (value == distance && index < (best ?? .max)) {
                        best = index
                        distance = value
                        keepsGroup = sameGroup
                    }
                }
            } }
            if let best { groups[best].members.append(point.seed) }
            else { let index = groups.count; groups.append(.init(leader: point, members: [point.seed])); cells[Cell(x: x, y: y, affinity: affinity), default: []].append(index) }
        }
        var occupied = MarkerRectIndex(), nodes: [SpatialMarkerNode] = []
        // Reserve every fixed glyph before any badge or label, including
        // neighbors that appear later in ID order. Ordinary geography is fixed.
        for point in selected + groups.filter({ $0.members.count == 1 }).map(\.leader) {
            occupied.insert(CGRect(x: point.x - 16, y: point.y - 22, width: 32, height: 44))
        }
        for point in selected {
            nodes.append(SpatialMarkerNode(id: point.seed.id, members: [point.seed], isSelected: true))
        }
        for group in groups {
            // Co-located records cannot separate geographically at any zoom.
            // At a detail scale, fan out small groups in screen space and keep
            // a tether to their real anchor. Dense or constrained fans retain
            // their complete count/list instead of dropping hidden members.
            if revealCoincident, (2...16).contains(group.members.count), isCoincident(group.members),
               group.leader.x >= 0, group.leader.x <= width, group.leader.y >= 0, group.leader.y <= height {
                let minimumRadius = max(64.0, Double(group.members.count) * 8)
                var expanded: [SpatialMarkerNode]?
                for fanRadius in [minimumRadius, minimumRadius + 40, minimumRadius + 80] {
                    guard width >= 2 * fanRadius + 48, height >= 2 * fanRadius + 48 else { continue }
                    let centerX = min(max(group.leader.x, fanRadius + 24), width - fanRadius - 24)
                    let centerY = min(max(group.leader.y, fanRadius + 24), height - fanRadius - 24)
                    var candidate = occupied, fan: [SpatialMarkerNode] = [], clear = true
                    for (index, member) in group.members.enumerated() {
                        let angle = Double(index) / Double(group.members.count) * 2 * .pi - .pi / 2
                        let x = centerX + cos(angle) * fanRadius, y = centerY + sin(angle) * fanRadius
                        let frame = CGRect(x: x - 22, y: y - 22, width: 44, height: 44)
                        if candidate.intersects(frame) { clear = false; break }
                        candidate.insert(frame)
                        fan.append(SpatialMarkerNode(id: member.id, members: [member],
                            offsetX: x - group.leader.x, offsetY: y - group.leader.y, isExpandedMember: true))
                    }
                    if clear { expanded = fan; occupied = candidate; break }
                }
                if let expanded { nodes.append(contentsOf: expanded); continue }
            }
            var node = SpatialMarkerNode(id: (group.members.count > 1 ? "group:" : "") + group.leader.seed.id, members: group.members)
            let x = group.leader.x, y = group.leader.y, size = group.members.count > 1 ? 68.0 : 32.0
            var frame = CGRect(x: x - size / 2, y: y - 22, width: size, height: 44)
            if node.isGroup {
                for offset in [0.0, -48, 48, -96, 96] {
                    let candidate = frame.offsetBy(dx: 0, dy: offset)
                    if candidate.minY >= 0, candidate.maxY <= height, !occupied.intersects(candidate) { node.offsetY = offset; frame = candidate; break }
                }
            }
            if node.isGroup { occupied.insert(frame) }
            nodes.append(node)
        }
        guard showTitles || !selected.isEmpty else {
            return .init(nodes: nodes, candidateCount: seen.count, distanceChecks: checks, overlapChecks: occupied.checks)
        }
        let positions = Dictionary(points.map { ($0.seed.id, CGPoint(x: $0.x, y: $0.y)) }, uniquingKeysWith: { first, _ in first })
        // Reuse the occupied glyph/badge/fan index rather than rebuilding the
        // same spatial buckets for labels. Fans keep their existing hit padding.
        var labels = MarkerRectIndex()
        // Selected records get first choice of four compact positions. Ordinary
        // labels use horizontal space only. If none fits, the full title remains
        // in the existing tooltip/accessibility/details instead of hiding a glyph.
        for index in nodes.indices where !nodes[index].isGroup && (nodes[index].isSelected || showTitles) {
            guard let point = positions[nodes[index].members[0].id] else { continue }
            let canUseVerticalSpace = nodes[index].isSelected || nodes[index].isExpandedMember
            let placements: [SpatialMarkerTitlePlacement] = canUseVerticalSpace ? [.trailing, .leading, .above, .below] : [.trailing, .leading]
            for placement in placements {
                var candidate = nodes[index]
                candidate.showsTitle = true; candidate.titlePlacement = placement
                guard let local = candidate.titleFrame else { continue }
                let frame = local.offsetBy(dx: point.x + candidate.offsetX - candidate.glyphCenterX,
                                           dy: point.y + candidate.offsetY - candidate.glyphCenterY)
                guard frame.minX >= 4, frame.maxX <= width - 4, frame.minY >= 4, frame.maxY <= height - 4,
                      !occupied.intersects(frame), !labels.intersects(frame) else { continue }
                labels.insert(frame); nodes[index] = candidate; break
            }
        }
        return .init(nodes: nodes, candidateCount: seen.count, distanceChecks: checks,
                     overlapChecks: occupied.checks + labels.checks)
    }
    public static func bootstrap(_ seeds: [SpatialMarkerSeed], selectedObjectIDs: Set<String> = [], selectedRouteID: String? = nil) -> [SpatialMarkerNode] {
        boundedSeeds(seeds, selectedObjectIDs: selectedObjectIDs, selectedRouteID: selectedRouteID).map { seed in
            let chosen = seed.objectID.map(selectedObjectIDs.contains) == true || (seed.routeID != nil && seed.routeID == selectedRouteID)
            return .init(id: seed.id, members: [seed], showsTitle: chosen, isSelected: chosen)
        }
    }
}

/// Annotation labels also use local buckets; avoiding an all-pairs label scan
/// matters just as much as accelerating geographic clustering.
private struct MarkerRectIndex {
    private struct Cell: Hashable { let x: Int; let y: Int }
    private var buckets: [Cell: [Int]] = [:]
    private var rects: [CGRect] = []
    var checks = 0
    private func cells(_ rect: CGRect) -> [Cell] {
        (Int(floor(rect.minX / 64))...Int(floor(rect.maxX / 64))).flatMap { x in
            (Int(floor(rect.minY / 64))...Int(floor(rect.maxY / 64))).map { Cell(x: x, y: $0) }
        }
    }
    mutating func insert(_ rect: CGRect) {
        let index = rects.count; rects.append(rect)
        for cell in cells(rect) { buckets[cell, default: []].append(index) }
    }
    mutating func intersects(_ rect: CGRect) -> Bool {
        var seen = Set<Int>()
        for cell in cells(rect) { for index in buckets[cell] ?? [] where seen.insert(index).inserted {
            checks += 1
            if rects[index].intersects(rect) { return true }
        } }
        return false
    }
}

public enum SpatialMarkerSeeds {
    /// A group can contain location and route markers as well as event
    /// markers. Find events by existing identities and the displayed places.
    public static func events(in members: [SpatialMarkerSeed], routes: [SpatialRoute], timeline: [CompositionItem]) -> [CompositionItem] {
        let routeIDs = Set(members.compactMap(\.routeID))
        let actions = routes.filter { routeIDs.contains($0.relationID) }
        let objectIDs = Set(members.compactMap(\.objectID))
        let eventIDs = objectIDs.union(actions.compactMap(\.eventID))
        let placeIDs = objectIDs.union(actions.compactMap { $0.placeIDs.dropFirst().first })
        var seen = Set<String>()
        return timeline.filter { event in
            let id = event.objectID ?? event.id
            return event.kind == "event" && (eventIDs.contains(id) || event.references["places"]?.contains(where: placeIDs.contains) == true)
                && seen.insert(id).inserted
        }.sorted { lhs, rhs in
            let a = lhs.sourceOrder ?? .max, b = rhs.sourceOrder ?? .max
            return a == b ? lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending : a < b
        }
    }

    public static func familyRoots(objects: [TypedObject]) -> [String: String] {
        let events = objects.filter { $0.kind == .event }
        return familyRoots(eventIDs: Set(events.map(\.id)), parents: Dictionary(events.compactMap { event in
            guard let parents = event.references["parentEvent"], parents.count == 1 else { return nil }
            return (event.id, parents[0])
        }, uniquingKeysWith: { first, _ in first }))
    }
    /// Shared parent facts define a display family, independently of title or
    /// subject. Only admitted event IDs may contribute ancestors or labels.
    /// Resolve each chain once; invalid cycles do not become named families.
    public static func familyRoots(eventIDs: Set<String>, parents: [String: String]) -> [String: String] {
        var resolved: [String: String] = [:], invalid = Set<String>()
        for id in eventIDs.sorted() where resolved[id] == nil && !invalid.contains(id) {
            var path = [String](), visited = Set<String>(), cursor = id, root: String?
            while true {
                if let known = resolved[cursor] { root = known; break }
                if invalid.contains(cursor) || !visited.insert(cursor).inserted { break }
                path.append(cursor)
                guard let parent = parents[cursor], eventIDs.contains(parent) else { root = cursor; break }
                cursor = parent
            }
            for member in path {
                if let root { resolved[member] = root }
                else { invalid.insert(member) }
            }
        }
        let linkedRoots = Set(parents.compactMap { child, parent -> String? in
            guard eventIDs.contains(child), eventIDs.contains(parent), child != parent else { return nil }
            return resolved[child]
        })
        return resolved.filter { linkedRoots.contains($0.value) }
    }

    public static func make(points: [CompositionMapPoint], routes: [SpatialRoute], mappings: [String: String]? = nil, overrides: SpatialMarkerOverrides? = nil) -> [SpatialMarkerSeed] {
        let byObject = Dictionary(points.map { ($0.targetID, $0) }, uniquingKeysWith: { first, _ in first })
        let objects = points.map { point in
            let category: SpatialMarkerCategory = switch point.kind {
            case "eventLocation": .event
            case "entityLocation": .place
            case "presence": .person
            default: .other
            }
            let fallback = category == .other ? "event" : category.rawValue
            return SpatialMarkerSeed(id: point.id, objectID: point.targetID, title: point.title, subtitle: point.subtitle,
                coordinate: .init(latitude: point.latitude, longitude: point.longitude),
                assetID: overrides?.objects[point.targetID] ?? SpatialMarkerAssets.resolve(kind: point.markerKind ?? point.kind, title: point.title, fallback: fallback, mappings: mappings).id,
                affinityID: point.affinityID, affinityTitle: point.affinityTitle, pointCategory: category)
        }
        return objects + routes.compactMap { route in
            guard let coordinate = route.coordinates.dropFirst().first else { return nil }
            let event = route.eventID.flatMap { byObject[$0] }
            let subtitle = [route.progress?.title, route.actorNames.isEmpty ? nil : route.actorNames.joined(separator: "、"),
                            route.placeNames.joined(separator: " → ")].compactMap { $0 }.joined(separator: " · ")
            return SpatialMarkerSeed(id: "route:" + route.id, routeID: route.relationID, title: route.title, subtitle: subtitle,
                coordinate: coordinate, assetID: overrides?.actions[route.relationID] ?? SpatialMarkerAssets.resolve(kind: route.kind, title: route.title, mappings: mappings).id,
                affinityID: route.affinityID ?? event?.affinityID, affinityTitle: route.affinityTitle ?? event?.affinityTitle,
                routeProgress: route.progress)
        }
    }
}
