import Foundation

/// A display edit over the saved events of one timeline and a frozen reading scope.
public struct ReadingTimelineProgressUpdate: Sendable {
    let partID: String
    let groups: [TimelineProgressGroup]
    let snapshot: ReadingQuerySnapshot

    public init(partID: String, groups: [TimelineProgressGroup], snapshot: ReadingQuerySnapshot) {
        self.partID = partID; self.groups = groups; self.snapshot = snapshot
    }

    func applying(to view: ViewDefinition, in book: BookProject) throws -> CompositionDefinition {
        func issue(_ path: String, _ reason: String, value: String = "") -> [String: String] {
            ["kind": "component_reference", "pathBase": "tool_arguments", "path": path, "reason": reason, "currentValue": value]
        }
        guard var definition = view.composition,
              let index = definition.parts.firstIndex(where: { $0.id == partID && $0.primitive == .timeline }) else {
            throw ReadingToolArgumentError(issues: [issue("/timelinePartID", "请使用此工作台现有的时间轴元件ID。", value: partID)], rawArguments: nil)
        }
        let part = definition.parts[index]
        let projection = try ReadingTimelineProgressDirectory.projections(definition, in: book, snapshot: snapshot)[part.sourceID]
        let validIDs = Set((projection?.items ?? []).filter { $0.kind == "event" }.compactMap(\.objectID))
        let prior = part.progressGroups ?? []
        let issues = groups.enumerated().flatMap { groupIndex, group -> [[String: String]] in
            var rows = group.eventIDs.enumerated().compactMap { eventIndex, id in
                validIDs.contains(id) ? nil : issue("/progressGroups/\(groupIndex)/eventIDs/\(eventIndex)", "使用此时间轴在本次范围内实际投影的事件ID。", value: id)
            }
            if let old = prior.first(where: { $0.id == group.id }), !Set(old.eventIDs).isSubset(of: Set(group.eventIDs)) {
                rows.append(issue("/progressGroups/\(groupIndex)/id", "此阶段ID还关联其他事件。请为这组使用一个新ID，原组的其他事件会保留。", value: group.id))
            }
            return rows
        }
        guard issues.isEmpty else { throw ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: nil) }
        // Validate the submitted list on its own so feedback addresses its paths.
        definition.parts[index].progressGroups = groups
        try CompositionRuntime.validate(definition, in: book)
        let reassigned = Set(groups.flatMap(\.eventIDs))
        let retained = prior.compactMap { group -> TimelineProgressGroup? in
            var remaining = group
            remaining.eventIDs.removeAll { reassigned.contains($0) }
            return remaining.eventIDs.isEmpty ? nil : remaining
        }
        guard retained.count + groups.count <= 8 else {
            throw ReadingToolArgumentError(issues: [issue("/progressGroups", "此轴还有应保留的分组。调整本次分组数量，或在同一工作台新增一个有独立用途的时间轴。")], rawArguments: nil)
        }
        definition.parts[index].progressGroups = retained + groups
        return definition
    }
}

public enum ReadingTimelineProgressDirectory {
    static func projections(_ definition: CompositionDefinition, in book: BookProject, snapshot: ReadingQuerySnapshot) throws -> [String: CompositionProjection] {
        try CompositionRuntime.project(CompositionRuntime.prepare(definition, in: book, sourceSnapshot: snapshot))
    }

    public static func make(view: ViewDefinition, in book: BookProject, snapshot: ReadingQuerySnapshot, maximumBytes: Int = 6_000) throws -> [[String: Any]] {
        guard let definition = view.composition else { return [] }
        let axes = definition.parts.filter { $0.primitive == .timeline }
        guard !axes.isEmpty else { return [] }
        let projected = try projections(definition, in: book, snapshot: snapshot)
        let revision = try ReadingComponentLayout.revision(view)
        let pages = Dictionary(snapshot.sources.map { ($0.unitID, $0.locator) }, uniquingKeysWith: { first, _ in first })
        var rows: [[String: Any]] = []
        for axis in axes {
            guard let projection = projected[axis.sourceID] else { continue }
            let items = projection.items.filter { $0.kind == "event" && $0.objectID != nil }
            let available = Set(items.compactMap(\.objectID))
            let existing = (axis.progressGroups ?? []).compactMap { group -> [String: Any]? in
                let ids = group.eventIDs.filter(available.contains)
                return ids.isEmpty ? nil : ["id": group.id, "title": group.title, "eventIDs": ids, "partiallyInScope": ids.count < group.eventIDs.count]
            }
            var events = items.prefix(40).map { item -> [String: Any] in
                var row: [String: Any] = ["id": item.objectID!, "title": String(item.title.prefix(64))]
                if let locator = item.evidence.compactMap({ pages[$0.unitID] }).first { row["locator"] = String(locator.prefix(80)) }
                if let extent = item.extent, extent.hasCalendarDate {
                    row["date"] = String(TemporalDatePresentation.calendarLabel(extent).prefix(80))
                    row["calendar"] = extent.calendar
                    row["dateInferred"] = extent.isInferredDate
                }
                return row
            }
            guard !events.isEmpty else { continue }
            while !events.isEmpty {
                let entry: [String: Any] = ["arguments": ["viewID": view.id, "layoutRevision": revision, "timelinePartID": axis.id],
                    "events": events, "existingGroups": existing, "eventCount": items.count,
                    "partial": projection.partial || events.count < items.count]
                if try JSONSerialization.data(withJSONObject: rows + [entry]).count <= maximumBytes {
                    rows.append(entry); break
                }
                events.removeLast()
            }
        }
        return rows
    }
}
