import Foundation

/// Initial positions for a projected relation graph. Stored document positions
/// and the source graph's edges are independent of this arrangement.
public struct CompositionRelationLayout {
    public private(set) var positions: [String: CGPoint]
    public let primaryNodes: [String]
    private let connections: Set<Connection>

    public init(nodeIDs: [String], edges: [CompositionEdge], nodeSize: CGSize, extending previous: Self? = nil) {
        var order: [String: Int] = [:]
        let ids = nodeIDs.filter { id in
            guard order[id] == nil else { return false }
            order[id] = order.count
            return true
        }
        var neighbors: [String: Set<String>] = [:]
        var outgoing: [String: Set<String>] = [:]
        let visibleEdges = edges.filter { order[$0.fromID] != nil && order[$0.toID] != nil }
        let connections = Set(visibleEdges.map { Connection(id: $0.id, from: $0.fromID, to: $0.toID) })
        if let previous, previous.positions.count == ids.count,
           ids.allSatisfy({ previous.positions[$0] != nil }), previous.connections == connections {
            self = previous
            return
        }
        self.connections = connections
        for edge in visibleEdges where edge.fromID != edge.toID {
            neighbors[edge.fromID, default: []].insert(edge.toID)
            neighbors[edge.toID, default: []].insert(edge.fromID)
            outgoing[edge.fromID, default: []].insert(edge.toID)
        }
        let seeds = ids.sorted {
            let lhs = neighbors[$0]?.count ?? 0, rhs = neighbors[$1]?.count ?? 0
            return lhs == rhs ? order[$0]! < order[$1]! : lhs > rhs
        }
        let columns = nodeSize.width + 148, rows = nodeSize.height + 42
        var assigned = Set<String>()
        var groups: [Group] = []
        for seed in seeds where assigned.insert(seed).inserted {
            var queue = [(id: seed, column: 0)]
            var index = 0
            while index < queue.count {
                let entry = queue[index]
                index += 1
                let adjacent = (neighbors[entry.id] ?? []).sorted { order[$0]! < order[$1]! }
                for id in adjacent where assigned.insert(id).inserted {
                    let step = outgoing[entry.id]?.contains(id) == true ? 1 : -1
                    queue.append((id, entry.column + step))
                }
            }
            let ranks = Dictionary(grouping: queue, by: \.column)
            let first = ranks.keys.min() ?? 0, last = ranks.keys.max() ?? 0
            let rowCount = ranks.values.map(\.count).max() ?? 1
            var points: [String: CGPoint] = [:]
            for (column, items) in ranks {
                // Center each rank beside its neighbors. Breadth-first order
                // keeps each parent's branches beside one another.
                let top = CGFloat(rowCount - items.count) * rows / 2
                for (row, item) in items.enumerated() {
                    points[item.id] = CGPoint(x: CGFloat(column - first) * columns, y: top + CGFloat(row) * rows)
                }
            }
            groups.append(Group(ids: queue.map(\.id), points: points, size: CGSize(
                width: CGFloat(last - first) * columns + nodeSize.width,
                height: CGFloat(rowCount - 1) * rows + nodeSize.height)))
        }
        groups.sort {
            $0.ids.count == $1.ids.count ? order[$0.ids[0]]! < order[$1.ids[0]]! : $0.ids.count > $1.ids.count
        }
        self.primaryNodes = groups.first?.ids ?? []
        let packed = Self.pack(groups)
        if let previous, !previous.positions.isEmpty,
           previous.positions.keys.allSatisfy({ order[$0] != nil }), previous.connections.isSubset(of: connections),
           let bottom = previous.positions.values.map(\.y).max() {
            // Appending edges can change the entire breadth-first arrangement.
            // Keep the visible graph still and place new cards in a clear row below it.
            let incoming = packed.filter { previous.positions[$0.key] == nil }
            let top = incoming.values.map(\.y).min() ?? 0
            let offset = bottom + nodeSize.height + 54 - top
            self.positions = previous.positions.merging(incoming.mapValues { CGPoint(x: $0.x, y: $0.y + offset) }) { saved, _ in saved }
        } else {
            self.positions = packed
        }
    }

    @discardableResult public mutating func moveNode(_ id: String, to position: CGPoint) -> Bool {
        guard positions[id] != nil, position.x.isFinite, position.y.isFinite else { return false }
        positions[id] = position
        return true
    }

    private struct Connection: Hashable {
        let id: String
        let from: String
        let to: String
    }

    private struct Group {
        let ids: [String]
        let points: [String: CGPoint]
        let size: CGSize
    }

    private static func pack(_ groups: [Group]) -> [String: CGPoint] {
        let horizontalGap: CGFloat = 76, verticalGap: CGFloat = 54
        let area = groups.reduce(CGFloat.zero) { $0 + ($1.size.width + horizontalGap) * ($1.size.height + verticalGap) }
        let lineWidth = max(groups.map(\.size.width).max() ?? 0, sqrt(area * 1.85))
        var shelves: [[Group]] = [[]]
        var width: CGFloat = 0
        for group in groups {
            if width > 0, width + horizontalGap + group.size.width > lineWidth {
                shelves.append([])
                width = 0
            }
            shelves[shelves.count - 1].append(group)
            width += (width == 0 ? 0 : horizontalGap) + group.size.width
        }
        var top: CGFloat = 0
        var positions: [String: CGPoint] = [:]
        for shelf in shelves {
            let height = shelf.map(\.size.height).max() ?? 0
            let width = shelf.reduce(CGFloat.zero) { $0 + $1.size.width } + CGFloat(max(0, shelf.count - 1)) * horizontalGap
            var left = -width / 2
            for group in shelf {
                let y = top + (height - group.size.height) / 2
                for (id, point) in group.points {
                    positions[id] = CGPoint(x: left + point.x, y: y + point.y)
                }
                left += group.size.width + horizontalGap
            }
            top += height + verticalGap
        }
        return positions
    }
}
