import Foundation

public struct ReadingAnswerRouteNavigation: Codable, Sendable {
    public struct Target: Codable, Hashable, Sendable {
        public let partID: String
        public let relationID: String
        public let versionID: String
    }

    public let rendererID: String
    public let source: ReadingComponentSourceBookmark
    public let routes: [String: Target]
}

struct ReadingAnswerRouteTarget {
    let key: String
    let target: ReadingAnswerRouteNavigation.Target
    let title: String

    static func make(partID: String, route: SpatialRoute) -> Self? {
        guard SpatialRouteDrawing.Centerline(route.coordinates) != nil else { return nil }
        return make(partID: partID, relationID: route.relationID, versionID: route.id, name: route.title, places: route.placeNames)
    }

    static func make(partID: String, relationID: String, versionID: String, name: String, places: [String]) -> Self? {
        guard [partID, relationID, versionID].allSatisfy(MarkdownReferenceLinks.isAnswerEventID),
              let hash = try? BookImporter.sha256(Data("\(partID)\u{1F}\(versionID)".utf8)) else { return nil }
        let direction = places.prefix(2).map { ReadingQuerySession.workbenchLabel($0, limit: 26) }
            + (places.count > 3 ? ["…"] : []) + places.dropFirst(2).suffix(1).map { ReadingQuerySession.workbenchLabel($0, limit: 26) }
        let title = ReadingQuerySession.workbenchLabel(name, limit: 68)
        return .init(key: String(hash.prefix(24)), target: .init(partID: partID, relationID: relationID, versionID: versionID),
                     title: title.isEmpty ? direction.joined(separator: " → ") : title)
    }
}

extension ReadingQuerySession {
    mutating func retainRouteTargets(from page: [String: Any]) {
        guard page["ok"] as? Bool == true, let renderer = page["routeRendererID"] as? String,
              let part = page["partID"] as? String, let rows = page["items"] as? [[String: Any]] else { return }
        var retained = routeTargetsRead[renderer] ?? [:]
        for row in rows {
            guard retained.count < 128, row["kind"] as? String == "route", let id = row["id"] as? String,
                  let version = row["routeVersionID"] as? String, let title = row["name"] as? String,
                  let target = ReadingAnswerRouteTarget.make(partID: part, relationID: id, versionID: version,
                                                             name: title, places: row["places"] as? [String] ?? []),
                  row["routeLinkID"] as? String == target.key else { continue }
            retained[target.key] = target
        }
        if !retained.isEmpty { routeTargetsRead[renderer] = retained }
    }

    func bindRouteLinks(to message: inout ChatMessage, context: ReadingContext?, observed: ReadingWorkbenchAnswerContext?,
                        permitsSelectedFallback: Bool) {
        let renderer = observed?.rendererID ?? workspace?.rendererID
        var offered = renderer.flatMap { routeTargetsRead[$0] } ?? [:]
        if let observed { offered.merge(observed.routeTargets) { _, initial in initial } }
        let view = project?.views.first { $0.id == renderer }
        let maps = Set(view?.composition?.parts.filter { $0.primitive == .map }.map(\.id)
            ?? (view.map { $0.kind == .map || $0.kind == .timeline } == true ? ["map"] : []))
        let versions = Dictionary((project?.temporalKnowledge?.relationMetadata ?? []).compactMap { row -> (String, String)? in
            row.spatial == nil ? nil : (row.id, row.relationID)
        }, uniquingKeysWith: { first, _ in first })
        let source = offered.isEmpty ? nil : try? ReadingComponentSourceBookmark(snapshot: snapshot, context: context)
        let messageID = message.id
        var bound: [String: ReadingAnswerRouteNavigation.Target] = [:]
        func resolve(_ id: String) -> (title: String, url: String)? {
            guard let source, let item = offered[id], maps.contains(item.target.partID),
                  versions[item.target.versionID] == item.target.relationID,
                  bound.count < 64 || bound[id] != nil else { return nil }
            var link = URLComponents()
            link.scheme = "readingbook"; link.host = "book"; link.path = "/\(source.bookID)/route/\(id)"
            link.queryItems = [.init(name: "answer", value: messageID)]
            guard let url = link.string else { return nil }
            bound[id] = item.target
            return (item.title, url.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29"))
        }
        message.content = MarkdownReferenceLinks.bindAnswerArrowLinks(message.content, kind: "route", destination: resolve)
        if bound.isEmpty, permitsSelectedFallback, let id = observed?.focusedRouteLinkID, let link = resolve(id) {
            message.content += "\n\n[在地图上定位这条路线](\(link.url))"
        }
        if let renderer, let source, !bound.isEmpty {
            message.routeNavigation = .init(rendererID: renderer, source: source, routes: bound)
        }
    }
}
