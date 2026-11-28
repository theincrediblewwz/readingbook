import Foundation

/// Reader labels and destinations come from the saved edit and its admitted
/// projection. Model prose alone cannot add a destination.
struct ReadingEditedWorkbenchReply {
    struct Original {
        let unitID: String
        let label: String
        let hasQuotation: Bool
        let markdown: String
    }

    let rendererID: String
    var displayNames: [String: String] = [:]
    var eventPanels: [String: String] = [:]
    var eventTitles: [String: String] = [:]
    var originals: [String: Original] = [:]

    var originalLinkFacts: [[String: String]] {
        originals.keys.sorted().compactMap { id in
            guard let item = originals[id], let part = eventPanels[id] else { return nil }
            return ["eventID": id, "partID": part, "unitID": item.unitID, "label": item.label,
                    "precision": item.hasQuotation ? "quotation" : "unit"]
        }
    }

    init?(receipt: [String: Any], session: ReadingQuerySession) {
        guard let id = receipt["viewID"] as? String, MarkdownReferenceLinks.isAnswerEventID(id),
              let changes = receipt["savedDisplayFields"] as? [String: Any],
              changes["basis"] as? String == "canonical_display_settings",
              let book = session.project else { return nil }
        rendererID = id
        let bindings = changes["bindings"] as? [[String: Any]] ?? []
        let layout = changes["layout"] as? [[String: Any]] ?? []
        var labels: [String: Set<String>] = [:]
        func label(_ id: String?, _ text: String) {
            guard let id, MarkdownReferenceLinks.isAnswerEventID(id), !text.isEmpty, id != text else { return }
            labels[id, default: []].insert(text)
        }
        for row in bindings {
            guard let title = row["title"] as? String, !title.isEmpty else { continue }
            let peer = (row["sameSourcePanels"] as? [String])?.first ?? title
            label(row["partID"] as? String, "「\(title)」")
            label(row["sourceID"] as? String, "「\(peer)」所用资料")
            label(row["routeSourceID"] as? String, "「\(title)」的路线资料")
            label(row["previousSourceID"] as? String, "原先的资料")
            for key in ["selectionGroup", "timeGroup"] { label(row[key] as? String, "同一组") }
        }
        for row in layout {
            guard let title = (row["panels"] as? [String])?.first else { continue }
            label(row["nodeID"] as? String, "「\(title)」")
            label(row["partID"] as? String, "「\(title)」")
        }
        let docks = ["topLeading": "左上", "topCenter": "上方中央", "topTrailing": "右上",
                     "bottomLeading": "左下", "bottomCenter": "下方中央", "bottomTrailing": "右下"]
        for row in layout {
            for value in [row["dock"] as? String, (row["before"] as? [String: Any])?["dock"] as? String] {
                if let value, let name = docks[value] { label(value, name) }
            }
        }
        displayNames = labels.compactMapValues {
            let name = $0.count == 1 ? $0.first! : "对应卡片的配置"
            return name.map { "\\`*[]_$<>".contains($0) ? "\\" + String($0) : String($0) }.joined()
        }

        let targets = Set((bindings + layout).compactMap { $0["partID"] as? String })
        let content = receipt["boundContent"] as? [String: Any]
        var choices: [String: Set<String>] = [:]
        var objects: [String: KnowledgeEvent] = [:]
        let events = Dictionary(book.events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for row in (content?["parts"] as? [[String: Any]] ?? []) where choices.count < 24 {
            guard let part = row["partID"] as? String, targets.contains(part) else { continue }
            for result in (row["filteredEvents"] as? [[String: String]] ?? []).prefix(6) {
                guard let id = result["eventID"], MarkdownReferenceLinks.isAnswerEventID(id),
                      let event = events[id], result["title"] == event.name, event.evidence.contains(where: session.snapshot.admits) else { continue }
                choices[id, default: []].insert(part)
                objects[id] = event
            }
        }
        eventPanels = choices.compactMapValues { $0.count == 1 ? $0.first : nil }
        let headings = Dictionary(grouping: eventPanels.keys.compactMap { objects[$0] }, by: \.name)
        eventTitles = headings.compactMapValues { $0.count == 1 ? $0.first?.id : nil }
        let units = Dictionary(book.units.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let recordedTimes = Dictionary((book.temporalKnowledge?.eventMetadata ?? []).compactMap { row -> (String, String)? in
            guard eventPanels[row.eventID] != nil, let phrase = row.extent?.sourceText, !phrase.isEmpty else { return nil }
            return (row.eventID, phrase)
        }, uniquingKeysWith: { first, _ in first })
        for id in eventPanels.keys {
            guard let event = objects[id] else { continue }
            let admitted = event.evidence.filter(session.snapshot.admits)
            // Some older analyses only save an entire page. Taking the first
            // few lines would create a precise link to an unrelated passage.
            let exact = ReadingEvidenceExcerpt.short(admitted, near: recordedTimes[id] ?? event.dateText) { units[$0]?.text }
            guard let evidence = exact ?? admitted.first, let unit = units[evidence.unitID] else { continue }
            let destination = ReadingEvidenceDestination.quotation(evidence)
            var url = URLComponents()
            url.scheme = "readingbook"; url.host = "book"
            url.path = "/\(book.id)/unit/\(unit.id)"
            if let exact, session.snapshot.admits(exact) {
                url.queryItems = [.init(name: "quote", value: exact.quote)]
            }
            if let link = url.string {
                let safe = link.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
                let label = destination.locators(in: unit).compact
                originals[id] = .init(unitID: unit.id, label: label, hasQuotation: url.queryItems != nil, markdown: "[\(label)](\(safe))")
            }
        }
    }
}

extension ReadingQuerySession {
    var editedWorkbenchReply: ReadingEditedWorkbenchReply? {
        for receipt in hostReceipts.reversed() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
                  row["tool"] as? String == "component_show", row["ok"] as? Bool == true else { continue }
            if let reply = ReadingEditedWorkbenchReply(receipt: row, session: self) { return reply }
        }
        return nil
    }
}
