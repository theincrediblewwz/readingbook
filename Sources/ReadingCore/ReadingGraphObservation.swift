import Foundation

enum ReadingGraphQuestion {
    enum Focus { case graph, map }
    // This choice only narrows the initial context. The reader can still ask
    // for other edges, original text, or an additional workspace operation.
    private static let relation = try! NSRegularExpression(pattern:
        #"(?i)連線|连线|箭頭|箭头|關係|关系|\b(?:edge|link|arrow|connection|relation)\b"#)
    private static let selectedOnly = try! NSRegularExpression(pattern:
        #"(?i)(?:只|僅|仅)(?:想)?\s*(?:看|講|讲|談|谈|解釋|解释|說|说|問|问|核對|核对|分析|討論|讨论|回答)[^，。！？,;\r\n]{0,14}(?:[這这此]一?[條条]|(?:當前|当前|所選|所选|點開|点开|選中|选中)的?\s*(?:連線|连线|箭頭|箭头|關係|关系))|\b(?:only|just)\s+(?:(?:explain|describe|discuss|look at|check|answer about)\s+)?(?:this\s+|(?:the\s+)?(?:currently\s+)?(?:selected|opened|current)\s+)(?:edge|link|arrow|connection|relation)\b"#)
    private static let selectedReference = try! NSRegularExpression(pattern:
        #"(?i)(?:[這这此]一?[條条]\s*|(?:當前|当前|所選|所选|點開|点开|選中|选中)的?\s*)(?:線|线|連線|连线|箭頭|箭头|關係|关系)|\b(?:this|(?:the\s+)?(?:currently\s+)?(?:selected|opened))\s+(?:edge|arrow|connection|relation)\b"#)
    private static let widerQuestion = try! NSRegularExpression(pattern:
        #"(?i)比較|比较|對比|对比|整[張张幅個个]|(?:上|前|後|后|另|兩|两)一?[條条]|(?:全部|所有)(?:的)?\s*(?:線|线|連線|连线|箭頭|箭头|關係|关系)|\b(?:compare|contrast)\b|\b(?:previous|other|all|both)\s+(?:edges?|links?|arrows?|connections?|relations?)\b"#)
    private static let mapName = try! NSRegularExpression(pattern: #"(?i)地图|地圖|路[線线]|\b(?:map|route)\b"#)
    private static let graphName = try! NSRegularExpression(pattern: #"(?i)[關关]係圖|关系[圖图]|\b(?:relationship graph|relation graph|graph)\b"#)
    private static let timelineName = try! NSRegularExpression(pattern: #"(?i)[時时][間间][軸轴]|\btimeline\b"#)
    private static let comparison = try! NSRegularExpression(pattern: #"(?i)比較|比较|對比|对比|有何不同|有什么不同|有何區別|有何区别|\b(?:compare|contrast|difference)\b"#)

    static func comparesRelations(_ question: String) -> Bool {
        let span = NSRange(question.startIndex..., in: question)
        return comparison.firstMatch(in: question, range: span) != nil
            && (relation.firstMatch(in: question, range: span) != nil || graphName.firstMatch(in: question, range: span) != nil)
            && !(mapName.firstMatch(in: question, range: span) != nil && graphName.firstMatch(in: question, range: span) == nil)
    }

    static func limitsToSelection(_ question: String) -> Bool {
        focus(question, mostRecent: nil) == .graph
    }

    static func focus(_ question: String, mostRecent: ReadingWorkbenchContents.OpenArrow?) -> Focus? {
        let span = NSRange(question.startIndex..., in: question)
        guard widerQuestion.firstMatch(in: question, range: span) == nil, comparison.firstMatch(in: question, range: span) == nil,
              timelineName.firstMatch(in: question, range: span) == nil else { return nil }
        let deictic = selectedReference.firstMatch(in: question, range: span) != nil
            || relation.firstMatch(in: question, range: span) != nil && selectedOnly.firstMatch(in: question, range: span) != nil
        guard deictic else { return nil }
        let namesMap = mapName.firstMatch(in: question, range: span) != nil
        let namesGraph = graphName.firstMatch(in: question, range: span) != nil
        if namesMap { return namesGraph ? nil : .map }
        if namesGraph { return .graph }
        if case .mapRoute = mostRecent { return .map }
        return .graph
    }

    static func asksAboutAttribution(_ question: String) -> Bool {
        let markers = ["谁说", "誰說", "谁的说法", "誰的說法", "说话人", "說話人", "叙述者", "敘述者",
                       "who said", "who wrote", "speaker", "narrator", "attribution"]
        return markers.contains { question.localizedCaseInsensitiveContains($0) }
    }
}

struct ReadingGraphObservation {
    var brief: [String] = []
    var cards: [ReadingWorkbenchCard] = []
    var targets: [String: ReadingAnswerGraphTarget] = [:]
    var focused = false
}

extension ReadingQuerySession {
    mutating func initialRelationAttributionContext(_ proof: Evidence, maximumBytes: Int) -> String? {
        guard let slice = snapshot.sourceSlice(id: proof.unitID),
              let found = NativeQuoteRangeMatcher.range(of: proof.quote, in: slice.text as NSString),
              let span = Range(found, in: slice.text) else { return nil }
        let start = slice.text.index(span.lowerBound, offsetBy: -420, limitedBy: slice.text.startIndex) ?? slice.text.startIndex
        let end = slice.text.index(span.upperBound, offsetBy: 120, limitedBy: slice.text.endIndex) ?? slice.text.endIndex
        guard start < span.lowerBound || end > span.upperBound else { return nil }
        let context = String(slice.text[start..<end])
        let heading = "辨认卡内原句归属的同处上下文（[unit:\(proof.unitID)]，节选）。用这段判断说话人或叙述位置。答复的引文用已有卡内编号：\n"
        guard heading.utf8.count + context.utf8.count <= maximumBytes, snapshot.admits(.init(unitID: proof.unitID, quote: context)) else { return nil }
        sourceExcerpts.removeAll { $0.0 == proof.unitID && SourceTextLiteral.contains($0.1, in: context) }
        sourceExcerpts.append((proof.unitID, context))
        checksContextualQuotations = true
        return heading + context
    }

    func matchesWorkbench(_ contents: ReadingWorkbenchContents) -> Bool {
        guard let workspace, workspace.bookID == snapshot.bookID, workspace.sourceHash == snapshot.sourceHash,
              contents.bookID == workspace.bookID, contents.sourceHash == workspace.sourceHash,
              contents.rendererID == workspace.rendererID, workspace.observationStatus?.permitsVisibility != false else { return false }
        return contents.parts.count <= 32 && Set(contents.parts.map(\.id)).count == contents.parts.count
    }

    func workbenchConnectionNames(in scoped: BookProject) -> [String: String] {
        Dictionary(scoped.entities.map { ($0.id, $0.name) } + scoped.events.map { ($0.id, $0.name) }
            + readableDocuments.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    func admitsWorkbenchConnection(_ edge: CompositionEdge, names: [String: String], admitsEvidence: (Evidence) -> Bool) -> Bool {
        names[edge.fromID] != nil && names[edge.toID] != nil && !edge.evidence.isEmpty
            && edge.evidence.allSatisfy { snapshot.admits($0) && admitsEvidence($0) }
    }

    func observeGraphs(_ contents: ReadingWorkbenchContents, scoped: BookProject, selectedOnly: Bool = false,
                       comparisonQuestion: String? = nil, maximumBytes: Int = 4_500) throws -> ReadingGraphObservation {
        let parts = contents.parts.filter { $0.primitive == .relations }
        guard !parts.isEmpty, matchesWorkbench(contents) else { return .init() }
        let names = workbenchConnectionNames(in: scoped)
        let admits = savedKnowledgeEvidenceAdmitter(in: scoped)
        var lines = ["提问时已展开的关系图。以下连线是当前筛选后交给画布的有向连线，可能有一部分在视窗外。连通组编号由软件计算，表示忽略箭头方向时相连。解释路径时逐条核对箭头。只解释图时可直接引用这份画面，解释原文时另附正文出处。"]
        var cards: [ReadingWorkbenchCard] = []
        var compared: [ReadingWorkbenchExcerpts.Edge] = []
        var focusedLines: [String] = []
        var targets: [String: ReadingAnswerGraphTarget] = [:], focusedTargets: [String: ReadingAnswerGraphTarget] = [:]
        func target(_ edge: CompositionEdge, partID: String) -> ReadingAnswerGraphTarget {
            Self.graphTarget(partID: partID, from: names[edge.fromID] ?? "", to: names[edge.toID] ?? "", label: edge.label)
        }
        let paging = "更多图上连线用 workspace_content_read，填面板的 partID 和 recordKind=connection。"
        var remaining = maximumBytes - lines[0].utf8.count - paging.utf8.count - 2
        var omitted = parts.count > 3
        for part in parts.prefix(3) {
            try Task.checkCancellation()
            let edges = part.records.compactMap { record -> CompositionEdge? in
                guard case .connection(let edge) = record else { return nil }
                return edge
            }
            let readable = edges.filter { admitsWorkbenchConnection($0, names: names, admitsEvidence: admits) }
            let groups = Self.graphGroups(readable)
            let title = Self.workbenchLabel(part.title, limit: 60)
            let partial = part.partial || readable.count != edges.count
            var header = "「\(title)」（partID: \(part.id)）可核实 \(readable.count) 条连线，连线端点分为 \(groups.values.max() ?? 0) 组。"
            if partial { header += "本轮只核实获准或已展开的部分。" }
            guard header.utf8.count < remaining else { omitted = true; break }
            lines.append(header); remaining -= header.utf8.count + 1
            if let inspection = contents.parts.first(where: { $0.id == "relation-details-" + part.id && $0.primitive == .objectDetail }),
               let selected = readable.first(where: { inspection.records.contains(.connection($0)) }) {
                let direction = Self.connectionDescription(selected, names: names)
                let focus = "当前点开的连线｜\(direction)（partID: \(inspection.id)；连线ID: \(selected.id)）"
                if focus.utf8.count < remaining {
                    lines.append(focus); remaining -= focus.utf8.count + 1
                    let evidence = inspection.records.compactMap { record -> Evidence? in
                        guard case .source(let proof) = record, snapshot.admits(proof),
                              selected.evidence.contains(where: {
                                  $0.unitID == proof.unitID && SourceTextLiteral.contains(proof.quote, in: $0.quote)
                              }) else { return nil }
                        return proof
                    }
                    let from = Self.workbenchLabel(names[selected.fromID] ?? "", limit: 80)
                    let to = Self.workbenchLabel(names[selected.toID] ?? "", limit: 80)
                    let label = Self.workbenchLabel(selected.label, limit: 280)
                    let explanation = "已保存的画面方向：\(from) → \(to)\n工作台整理的连线说明：\(label)"
                    focusedLines.append("当前点开的连线｜连线ID: \(selected.id)\n" + explanation)
                    focusedTargets[selected.id] = target(selected, partID: part.id)
                    targets[selected.id] = focusedTargets[selected.id]
                    cards.append(.init(partID: inspection.id, title: Self.workbenchLabel(inspection.title, limit: 50),
                                       reference: .connection(selected.id), summary: explanation, evidence: evidence))
                }
            }
            for edge in readable.prefix(20) {
                let line = "- 第 \(groups[edge.fromID] ?? 0) 组｜" + Self.connectionDescription(edge, names: names) + "｜连线ID: \(edge.id)"
                guard line.utf8.count < remaining else { omitted = true; break }
                lines.append(line); remaining -= line.utf8.count + 1
                if targets[edge.id] == nil { targets[edge.id] = target(edge, partID: part.id) }
                if comparisonQuestion != nil, let from = names[edge.fromID], let to = names[edge.toID] {
                    compared.append(.init(edge: edge, partID: part.id, from: from, to: to))
                }
            }
            omitted = omitted || readable.count > 20
        }
        if selectedOnly, focusedLines.count == 1, let card = cards.first, !card.evidence.isEmpty {
            let narrow = ["提问时已核实的所选关系。读者只问这一条，以下是工作台记录，原句依据单独附上。"] + focusedLines
            if narrow.joined(separator: "\n").utf8.count <= maximumBytes {
                return .init(brief: narrow, cards: cards, targets: focusedTargets, focused: true)
            }
        }
        if omitted { lines.append(paging) }
        if let comparisonQuestion {
            let reusable = try ReadingWorkbenchExcerpts.comparisonCards(for: comparisonQuestion, edges: compared)
            if !reusable.isEmpty { cards = reusable }
        }
        return .init(brief: lines, cards: cards, targets: targets)
    }

    private static func connectionDescription(_ edge: CompositionEdge, names: [String: String]) -> String {
        let from = workbenchLabel(names[edge.fromID] ?? "", limit: 80)
        let to = workbenchLabel(names[edge.toID] ?? "", limit: 80)
        return "\(from) 〔\(workbenchLabel(edge.label, limit: 64))〕→ \(to)"
    }

    private static func graphGroups(_ edges: [CompositionEdge]) -> [String: Int] {
        var neighbors: [String: [String]] = [:]
        for edge in edges {
            neighbors[edge.fromID, default: []].append(edge.toID)
            neighbors[edge.toID, default: []].append(edge.fromID)
        }
        var groups: [String: Int] = [:], group = 0
        for id in neighbors.keys.sorted() where groups[id] == nil {
            group += 1
            var queue = [id]
            while let next = queue.popLast() {
                guard groups[next] == nil else { continue }
                groups[next] = group
                queue.append(contentsOf: neighbors[next] ?? [])
            }
        }
        return groups
    }
}
