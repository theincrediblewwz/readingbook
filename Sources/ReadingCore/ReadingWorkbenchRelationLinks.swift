import Foundation

public struct ReadingAnswerRelationNavigation: Codable, Sendable {
    public let rendererID: String
    public let source: ReadingComponentSourceBookmark
    public let graphParts: [String: String]

    func link(relationID: String, answerID: String) -> String? {
        Self.link(bookID: source.bookID, relationID: relationID, answerID: answerID)
    }

    fileprivate static func link(bookID: String, relationID: String, answerID: String) -> String? {
        var target = URLComponents()
        target.scheme = "readingbook"
        target.host = "book"
        target.path = "/\(bookID)/relation/\(relationID)"
        target.queryItems = [.init(name: "answer", value: answerID)]
        return target.string?.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }
}

struct ReadingAnswerGraphTarget {
    let partID: String
    let title: String
}

extension ReadingQuerySession {
    static func graphTarget(partID: String, from: String, to: String, label: String) -> ReadingAnswerGraphTarget {
        let direction = "\(workbenchLabel(from, limit: 26)) → \(workbenchLabel(to, limit: 26))"
        let detail = workbenchLabel(label, limit: 54)
        return .init(partID: partID, title: detail.isEmpty ? direction : direction + " · " + detail)
    }

    /// Only rows that actually fit in the host's returned page become
    /// destinations. A catalogue, a route, or unread rows grant no links.
    mutating func retainGraphTargets(from page: [String: Any]) {
        guard page["ok"] as? Bool == true, let renderer = page["graphRendererID"] as? String,
              let part = page["partID"] as? String, let rows = page["items"] as? [[String: Any]] else { return }
        var retained = graphTargetsRead[renderer] ?? [:]
        for row in rows {
            guard retained.count < 128, row["kind"] as? String == "connection", let id = row["id"] as? String,
                  MarkdownReferenceLinks.isAnswerEventID(id), retained[id] == nil, let from = row["fromName"] as? String,
                  let to = row["toName"] as? String, let title = row["label"] as? String else { continue }
            retained[id] = Self.graphTarget(partID: part, from: from, to: to, label: title)
        }
        if !retained.isEmpty { graphTargetsRead[renderer] = retained }
    }

    func bindRelationLinks(to message: inout ChatMessage, context: ReadingContext?,
                           observed: ReadingWorkbenchAnswerContext? = nil, savedRendererID: String? = nil,
                           permitsSelectedFallback: Bool = false) throws {
        let additions = try savedRelationTargets(context: context, preferredRendererID: savedRendererID)
        let renderer = additions?.rendererID ?? observed?.rendererID ?? workspace?.rendererID
        var offered = renderer.flatMap { graphTargetsRead[$0] } ?? [:]
        if let observed, observed.rendererID == renderer {
            offered.merge(observed.graphTargets) { _, original in original }
        }
        offered.merge(Dictionary(uniqueKeysWithValues: (additions?.entries ?? []))) { observed, _ in observed }
        let view = project?.views.first { $0.id == renderer }?.composition
        let currentParts = Set(view?.parts.filter { $0.primitive == .relations }.map(\.id) ?? [])
        let source = offered.isEmpty ? nil : try? ReadingComponentSourceBookmark(snapshot: snapshot, context: context)
        let answerID = message.id
        var bound: [String: String] = [:]
        func resolve(_ id: String) -> (title: String, url: String)? {
            guard let source, let edge = offered[id], currentParts.contains(edge.partID),
                  bound.count < 64 || bound[id] != nil,
                  let url = ReadingAnswerRelationNavigation.link(bookID: source.bookID, relationID: id, answerID: answerID) else { return nil }
            bound[id] = edge.partID
            return (edge.title, url)
        }
        message.content = MarkdownReferenceLinks.bindAnswerRelationLinks(message.content, destination: resolve)
        if bound.isEmpty, permitsSelectedFallback, observed?.selectedRelationOnly == true,
           observed?.rendererID == renderer, observed?.graphTargets.count == 1,
           let id = observed?.graphTargets.keys.first, let link = resolve(id) {
            message.content += "\n\n[定位到这条箭头](\(link.url))"
        }
        let savedLinks = (additions?.entries ?? []).compactMap { id, _ -> String? in
            guard bound[id] == nil, let link = resolve(id) else { return nil }
            return "- [\(MarkdownReferenceLinks.escapedLabel(link.title))](\(link.url))"
        }
        if !savedLinks.isEmpty { message.content += "\n\n在关系图中查看\n\n" + savedLinks.joined(separator: "\n") }
        if let renderer, let source, !bound.isEmpty {
            message.relationNavigation = .init(rendererID: renderer, source: source, graphParts: bound)
        }
    }

    /// Expose the current transaction's additions after projecting the actual
    /// persisted declaration against the frozen source, as for other saves.
    private func savedRelationTargets(context: ReadingContext?, preferredRendererID: String?) throws
        -> (rendererID: String, entries: [(String, ReadingAnswerGraphTarget)])? {
        guard !hostReceipts.isEmpty, let project, let receipts = project.controlledChanges?.receipts, !receipts.isEmpty else { return nil }
        let hostRows = hostReceipts.compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
        let applied = Set(hostRows.compactMap { row -> String? in
            guard row["tool"] as? String == "knowledge_changes_propose", row["status"] as? String == "success",
                  row["applied"] as? Bool == true, row["replayed"] as? Bool != true else { return nil }
            return row["operationID"] as? String
        })
        guard !applied.isEmpty else { return nil }
        let additions = Set(receipts.lazy.filter {
            applied.contains($0.operationID) && $0.originBookID == snapshot.bookID && $0.undoneAt == nil
        }.flatMap { receipt in
            receipt.patches.compactMap { patch in
                patch.collection == .relations && patch.before == nil && patch.after != nil ? patch.id : nil
            }
        })
        guard !additions.isEmpty else { return nil }
        let lastOpened = hostRows.last { row in
            ["component_show", "view_select"].contains(row["tool"] as? String ?? "") && row["opened"] as? Bool == true
                && row["ok"] as? Bool != false
        }
        guard let rendererID = preferredRendererID ?? lastOpened?["viewID"] as? String ?? workbenchAtStart?.id,
              let definition = project.views.first(where: { $0.id == rendererID })?.composition else { return nil }
        let graphParts = definition.parts.filter {
            $0.primitive == .relations && (try? CompositionPanelTarget.resolve($0.id, in: definition)) != nil
        }
        guard !graphParts.isEmpty else { return nil }
        let projections: [String: CompositionProjection]
        do {
            let input = try CompositionRuntime.prepare(definition, in: project, context: context, sourceSnapshot: snapshot)
            projections = try CompositionRuntime.project(input)
        } catch {
            try QueryBudget.propagateControl(error)
            return nil
        }
        var seen = Set<String>(), links: [(String, ReadingAnswerGraphTarget)] = []
        for part in graphParts {
            guard let graph = projections[part.sourceID] else { continue }
            let names = Dictionary(graph.items.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            for edge in graph.edges where additions.contains(edge.id) && links.count < 12 {
                guard let from = names[edge.fromID], let to = names[edge.toID], seen.insert(edge.id).inserted else { continue }
                links.append((edge.id, Self.graphTarget(partID: part.id, from: from, to: to, label: edge.label)))
            }
        }
        return links.isEmpty ? nil : (rendererID, links)
    }
}
