import Foundation

extension ReadingComponentManifest {
    /// Give the independent reviewer bounded pages from the table's saved
    /// projection. Statistics still cover the entire projection when the
    /// pages cannot include all cell text.
    static func longTableReviews(_ definition: CompositionDefinition, project: BookProject,
                                 snapshot: ReadingQuerySnapshot, partIDs: Set<String>) throws -> [[String: Any]] {
        let parts = definition.parts.filter { partIDs.contains($0.id) && $0.primitive == .table }.prefix(2)
        guard !parts.isEmpty else { return [] }
        let projections = try CompositionRuntime.project(CompositionRuntime.prepare(definition, in: project, sourceSnapshot: snapshot))
        let types = Dictionary(project.types.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return try parts.compactMap { part in
            guard let projection = projections[part.sourceID], !projection.items.isEmpty else { return nil }
            return try longTableReview(part, projection: projection, definition: definition, types: types, limit: 9_000 / parts.count)
        }
    }

    private static func longTableReview(_ part: CompositionPart, projection: CompositionProjection, definition: CompositionDefinition,
                                        types: [String: EntityType], limit: Int) throws -> [String: Any] {
        let columns = tableColumns(part, projection: projection).visible
        let items = projection.items
        let evidenceCounts = items.map { $0.evidence.count }
        let firstType = items.first?.typeID.flatMap { types[$0] }
        let groups = Dictionary(grouping: items, by: { $0.kind + ":" + ($0.typeID ?? "") })
        let headings = columns.map { column in
            ["field": column.field, "title": String(CompositionLabels.title(for: column, type: firstType).prefix(64))]
        }
        func cells(_ item: CompositionItem) -> [String?] {
            columns.map { CompositionRuntime.tableDisplayValue($0.field, in: item, typeName: item.typeID.flatMap { types[$0]?.name }) }
        }
        var columnFill = Array(repeating: 0, count: columns.count)
        for item in items {
            try Task.checkCancellation()
            for (index, cell) in cells(item).enumerated() where cell != nil { columnFill[index] += 1 }
        }
        let groupKeys = groups.keys.sorted { groups[$0]!.count == groups[$1]!.count ? $0 < $1 : groups[$0]!.count > groups[$1]!.count }
        let typeCounts: [[String: Any]] = groupKeys.prefix(8).map { key in
            let records = groups[key]!, item = records[0]
            let typeName = CompositionRuntime.tableDisplayValue("typeID", in: item, typeName: item.typeID.flatMap { types[$0]?.name })
                ?? CompositionRuntime.tableDisplayValue("kind", in: item) ?? item.kind
            return ["type": String(typeName.prefix(64)), "kind": item.kind, "rows": records.count,
                    "withEvidence": records.count(where: { !$0.evidence.isEmpty })]
        }
        var review: [String: Any] = [
            "partID": part.id, "title": String(CompositionLabels.title(for: part, in: definition, types: Array(types.values)).prefix(80)),
            "columns": headings, "columnNonemptyCounts": columnFill,
            "typeCounts": typeCounts, "typeCountsPartial": groupKeys.count > typeCounts.count,
            "projectedRows": items.count, "totalBeforeLimit": projection.total, "projectionPartial": projection.partial,
            "rowsWithEvidence": evidenceCounts.count(where: { $0 > 0 }),
            "evidenceCountRange": [evidenceCounts.min() ?? 0, evidenceCounts.max() ?? 0]]
        var pages = [[String: Any]](), offset = 0, shortened = 0
        // Reserve room for the page list and its completeness counters.
        var remaining = limit - (try JSONSerialization.data(withJSONObject: review).count) - 180
        while offset < items.count, remaining > 100 {
            try Task.checkCancellation()
            var rows = [[Any]](), shortenedOnPage = 0
            var sources = [Int]()
            var pageBytes = 0
            for item in items.dropFirst(offset).prefix(12) {
                let values = cells(item)
                let row: [Any] = values.map { value in value.map { String($0.prefix(120)) as Any } ?? NSNull() }
                let candidate = rows + [row]
                let candidateSources = sources + [item.evidence.count]
                let size = try JSONSerialization.data(withJSONObject: ["firstRow": offset + 1, "cells": candidate, "evidenceCounts": candidateSources]).count
                guard size + 1 <= remaining else { break }
                rows = candidate; sources = candidateSources; pageBytes = size + 1
                shortenedOnPage += values.count(where: { ($0?.count ?? 0) > 120 })
            }
            guard !rows.isEmpty else { break }
            pages.append(["firstRow": offset + 1, "cells": rows, "evidenceCounts": sources])
            remaining -= pageBytes; offset += rows.count; shortened += shortenedOnPage
        }
        review["rowPages"] = pages
        review["omittedProjectedRows"] = items.count - offset
        review["shortenedCells"] = shortened
        return review
    }
}
