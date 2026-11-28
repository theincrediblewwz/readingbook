import Foundation

/// Transient renderer geometry and interface labels. It carries no source text or persisted facts.
public struct ReadingPresentationLayout: Codable, Hashable, Sendable {
    public enum Placement: String, Codable, Sendable {
        case background, topLeading, topCenter, topTrailing, leading, center, trailing, bottomLeading, bottomCenter, bottomTrailing
    }
    public enum MapDetails: String, Codable, Sendable {
        case area, route, point

        var title: String {
            switch self {
            case .area: return "范围和出处"
            case .route: return "行动与原文依据"
            case .point: return "地图选中点详情"
            }
        }
    }
    public struct Part: Codable, Hashable, Sendable {
        public var partID: String
        public var primitive: CompositionPrimitive
        public var placement: Placement
        public var collapsed: Bool
        /// Size of the visible owning panel relative to the canvas, after
        /// renderer constraints. Nested leaves can share the same panel.
        public var panelWidthFraction: Double?
        public var panelHeightFraction: Double?
        public var mapDetails: MapDetails?
        public init(partID: String, primitive: CompositionPrimitive, placement: Placement, collapsed: Bool = false,
                    panelWidthFraction: Double? = nil, panelHeightFraction: Double? = nil, mapDetails: MapDetails? = nil) {
            self.partID = partID; self.primitive = primitive; self.placement = placement; self.collapsed = collapsed
            self.panelWidthFraction = panelWidthFraction; self.panelHeightFraction = panelHeightFraction
            self.mapDetails = mapDetails
        }
    }
    public var parts: [Part]
    public var partial: Bool
    public init(parts: [Part], partial: Bool = false) { self.parts = parts; self.partial = partial }
    public var isValid: Bool {
        parts.count <= 12 && Set(parts.map(\.partID)).count == parts.count
            && parts.allSatisfy {
                !$0.partID.isEmpty && $0.partID.utf8.count <= 128
                    && ($0.mapDetails == nil || $0.primitive == .objectDetail)
                    && [$0.panelWidthFraction, $0.panelHeightFraction].allSatisfy { value in
                        value.map { $0.isFinite && $0 > 0 && $0 <= 1 } ?? true
                    }
            }
    }
    public static func canvas(_ definition: CompositionDefinition, viewport: CGSize, frames: [String: CGRect],
                              collapsed: Set<String>, selectedTabs: [String: String]) -> Self? {
        guard viewport.width.isFinite, viewport.height.isFinite, viewport.width > 0, viewport.height > 0,
              let map = definition.canvasMapPart,
              let root = definition.layout.first(where: { $0.id == definition.rootID }) else { return nil }
        var parts = [Part(partID: map.id, primitive: .map, placement: .background,
                          panelWidthFraction: 1, panelHeightFraction: 1)]
        for id in root.children.dropFirst() {
            guard let frame = frames[id] else { continue }
            parts += definition.visibleParts(inLayout: id, selectedTabs: selectedTabs).compactMap {
                floatingPart(id: $0.id, primitive: $0.primitive, frame: frame, viewport: viewport, collapsed: collapsed.contains($0.id))
            }
        }
        return .init(parts: Array(parts.prefix(12)), partial: parts.count > 12)
    }
    /// Include application-rendered context cards as well as configured panels.
    public static func floatingPart(id: String, primitive: CompositionPrimitive, frame: CGRect, viewport: CGSize,
                                    collapsed: Bool = false, mapDetails: MapDetails? = nil) -> Part? {
        guard viewport.width.isFinite, viewport.height.isFinite, frame.width > 0, frame.height > 0,
              frame.width <= viewport.width, frame.height <= viewport.height,
              [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite) else { return nil }
        let x = frame.midX / viewport.width, y = frame.midY / viewport.height
        let left = frame.minX <= 40, right = viewport.width - frame.maxX <= 40
        let top = frame.minY <= 40, bottom = viewport.height - frame.maxY <= 40
        let horizontal = left != right ? (left ? -1 : 1) : x < 1.0 / 3 ? -1 : x > 2.0 / 3 ? 1 : 0
        let placement: Placement
        if top != bottom ? top : y < 1.0 / 3 { placement = horizontal < 0 ? .topLeading : horizontal > 0 ? .topTrailing : .topCenter }
        else if top != bottom ? bottom : y > 2.0 / 3 { placement = horizontal < 0 ? .bottomLeading : horizontal > 0 ? .bottomTrailing : .bottomCenter }
        else { placement = horizontal < 0 ? .leading : horizontal > 0 ? .trailing : .center }
        return Part(partID: id, primitive: primitive, placement: placement, collapsed: collapsed,
                    panelWidthFraction: Double(frame.width / viewport.width), panelHeightFraction: Double(frame.height / viewport.height), mapDetails: mapDetails)
    }
}

extension ReadingQuerySession {
    /// Classify admitted shared events on the renderer's actual filter. These
    /// are membership receipts, not source excerpts or screen visibility.
    func displayContext(_ workspace: ReadingWorkspaceSnapshot, scoped: BookProject, boundary: KnowledgeReadBoundary,
                        maximumBytes: Int = 6_000, includeTimeSummaries: Bool = false) throws -> [String: Any]? {
        guard workspace.observationStatus?.permitsVisibility == true else { return nil }
        var result: [String: Any] = ["basis": "actual_renderer_and_scoped_saved_events"]
        if let layout = workspace.presentation {
            let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(layout)) as? [String: Any] ?? [:]
            result["layout"] = ReadingTaskCompletionReview.namedLayout(fields, manifest: [:])
        }
        let clocks = workspace.timeWindows ?? []
        if !clocks.isEmpty {
            // Resolve evidence admission only once for all linked clocks.
            let events = try TemporalKnowledgeRuntime.events(in: scoped, boundary: boundary)
            let labelUnits = scoped.units.filter { boundary.allowedUnitIDs?.contains($0.id) ?? true }
            let participantNames = includeTimeSummaries
                ? Dictionary(scoped.entities.map { ($0.id, String($0.name.prefix(60))) }, uniquingKeysWith: { first, _ in first })
                : [:]
            var windows = [[String: Any]]()
            for clock in clocks.prefix(4) {
                try Task.checkCancellation()
                guard let window = TemporalAxis(clock.axis).window(from: clock.from, to: clock.to) else { continue }
                let sourceOrder = TemporalSourceOrder.isSource(window)
                var members = [[String: Any]](), counts: [String: Int] = [:]
                for event in events {
                    try Task.checkCancellation()
                    let match = TemporalKnowledgeRuntime.match(event, within: window).rawValue
                    counts[match, default: 0] += 1
                    let extent = sourceOrder ? event.sourceExtent ?? event.extent : event.extent
                    let recordAssertion = sourceOrder ? extent.assertion : event.metadata?.assertion
                    let assertion: KnowledgeAssertion? = extent.assertion == .unknown || recordAssertion == .unknown ? .unknown
                        : extent.assertion == .inferred || recordAssertion == .inferred ? .inferred : recordAssertion ?? extent.assertion
                    var member: [String: Any] = ["id": event.object.id, "name": String(event.object.name.prefix(80)),
                        "windowMatch": match, "timeUncertainty": extent.uncertainty.rawValue]
                    if let assertion { member["timeAssertion"] = assertion.rawValue }
                    if includeTimeSummaries {
                        member["timeSummary"] = TemporalDatePresentation.summary(event.extent.precision == .monthDay ? event.extent : extent)
                        let ids = event.object.references["participants"] ?? []
                        let names = ids.prefix(8).compactMap { participantNames[$0] }
                        if !names.isEmpty { member["participants"] = names }
                        if names.count < ids.count || event.object.withheldReferenceCount > 0 { member["participantsPartial"] = true }
                    }
                    members.append(member)
                }
                let selected = Set(workspace.selectedObjectIDs)
                members.sort {
                    let a = $0["id"] as? String ?? "", b = $1["id"] as? String ?? ""
                    return (selected.contains(a) ? 0 : 1, a) < (selected.contains(b) ? 0 : 1, b)
                }
                windows.append(["groupID": clock.groupID, "axis": clock.axis, "from": clock.from, "to": clock.to,
                    "rangeLabel": clock.rangeLabel(units: labelUnits),
                    "membershipBasis": sourceOrder ? "source-order" : "recorded-calendar", "usesCalendarDates": !sourceOrder,
                    "timeMatchSummary": "已共享事件\(events.count)条参与时间核对：确定匹配\(counts["matches", default: 0])条，可能匹配\(counts["possible", default: 0])条，无法判定\(counts["unknown", default: 0])条，范围外\(counts["outside", default: 0])条。这不是地图可见事件数。",
                    "eventCount": events.count, "matchCounts": counts, "events": Array(members.prefix(24)), "eventsPartial": members.count > 24])
            }
            result["eventWindows"] = windows
            result["windowListPartial"] = windows.count < clocks.count
        }
        result["note"] = "layout为实际浮卡方位和尺寸，嵌套组件共用所属浮卡，不是配置fraction。rangeLabel是读者看到的范围；from/to是内部坐标，不能当页码。timeMatchSummary核对全部已共享事件的时间归属，不是屏幕可见性；possible仅可能匹配，unknown无法判定。timeAssertion/timeUncertainty来自所用时间记录，勿另猜原因；原文轴不使用日历日期。省略名单不等于范围外。"
        // Keep counts even when the bounded list must be shortened. Omission
        // never turns an admitted event into an excluded event.
        var windows = result["eventWindows"] as? [[String: Any]] ?? []
        while try json(result).utf8.count > maximumBytes {
            guard let index = windows.indices.max(by: {
                let a = (windows[$0]["events"] as? [Any])?.count ?? 0
                let b = (windows[$1]["events"] as? [Any])?.count ?? 0
                return a < b
            }), var rows = windows[index]["events"] as? [[String: Any]], !rows.isEmpty else { return nil }
            rows.removeLast(); windows[index]["events"] = rows; windows[index]["eventsPartial"] = true
            result["eventWindows"] = windows
        }
        return result
    }
}
