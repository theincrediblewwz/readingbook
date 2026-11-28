import Foundation

/// Only names and positions that can be resolved against the original layout
/// enter this plan. The calculated definition is used for comparison only.
struct ReadingExplicitCardEdit {
    let view: ViewDefinition
    let expected: CompositionDefinition
    private let cards: [Card]

    private struct Position {
        let parentID: String
        let parentName: String
        let nodeID: String
        let anchorID: String
        let anchorNodeID: String
        let anchorName: String
        let before: Bool
        let changesGroup: Bool

        var wording: String { before ? "之前" : "之后" }

        func matches(_ definition: CompositionDefinition) -> Bool {
            guard let parent = definition.layout.first(where: { $0.id == parentID }),
                  let node = parent.children.firstIndex(of: nodeID),
                  let anchor = parent.children.firstIndex(of: anchorNodeID) else { return false }
            return node - anchor == (before ? -1 : 1)
        }
    }

    private struct Card {
        let id: String
        let title: String
        let newTitle: String?
        let position: Position?

        func matches(_ definition: CompositionDefinition) -> Bool {
            (newTitle == nil || definition.parts.first(where: { $0.id == id })?.title == newTitle)
                && (position?.matches(definition) ?? true)
        }

        func patch(missingFrom definition: CompositionDefinition?) -> (ReadingCompositionEdits.PartEdit, ReadingCompositionEdits.Placement?)? {
            let currentTitle = definition?.parts.first(where: { $0.id == id })?.title
            let rename = newTitle != currentTitle ? newTitle : nil
            let move = position.flatMap { (definition.map($0.matches) == true) ? nil : $0 }
            guard rename != nil || move != nil else { return nil }
            let edit = ReadingCompositionEdits.PartEdit(partID: id, title: rename,
                beforePartID: move?.before == true ? move?.anchorID : nil,
                afterPartID: move?.before == false ? move?.anchorID : nil)
            let placement = move.flatMap { move -> ReadingCompositionEdits.Placement? in
                guard move.changesGroup,
                      definition?.layout.first(where: { $0.id == move.parentID })?.children.contains(move.nodeID) != true else { return nil }
                return .init(partID: id, parentID: move.parentID, nodeID: move.nodeID, afterNodeID: nil)
            }
            return (edit, placement)
        }

        func items(in definition: CompositionDefinition?, distinctIDs: Bool) -> [AILayoutSaveItem] {
            let suffix = distinctIDs ? ":" + id : ""
            var items: [AILayoutSaveItem] = []
            if let newTitle {
                items.append(.init(id: "title" + suffix, title: "「\(title)」改名为「\(newTitle)」",
                    saved: definition?.parts.first(where: { $0.id == id })?.title == newTitle))
            }
            if let position {
                let group = position.changesGroup ? "移到「\(position.anchorName)」所在\(position.parentName)，" : ""
                items.append(.init(id: "position" + suffix,
                    title: "「\(title)」\(group)排在「\(position.anchorName)」\(position.wording)",
                    saved: definition.map(position.matches) ?? false))
            }
            return items
        }
    }

    private struct Move {
        let anchor: String
        let group: String
        let direction: String
    }

    init?(question: String, view: ViewDefinition, types: [EntityType]) {
        guard let initial = view.composition, let input = Self.clauses(in: question) else { return nil }
        let titles = Dictionary(grouping: initial.parts, by: { CompositionLabels.title(for: $0, in: initial, types: types) })
        func name(_ token: String) -> String? { Int(token).flatMap { input.names.indices.contains($0) ? input.names[$0] : nil } }
        var renames: [String: String] = [:]
        var moves: [String: Move] = [:]
        var order: [String] = []
        var keepGroup = false
        var saveWithoutOpening = false
        for clause in input.text {
            if let row = Self.match(#"(?:请)?在(?:已有的|现有的|原有的|同一个)?§(\d+)§(?:工作台)?(?:里|内|中|上)?"#, clause) {
                guard name(row[0]) == view.title else { return nil }
            } else if let row = Self.match(#"(?:请|再|并|然后)?把§(\d+)§(?:这张卡片?|卡片)?(?:改名为|改为|改叫|重命名为)§(\d+)§"#, clause) {
                guard let card = name(row[0]), renames[card] == nil, let title = name(row[1]),
                      !title.isEmpty, title.utf8.count <= 400 else { return nil }
                renames[card] = title
                if !order.contains(card) { order.append(card) }
            } else if let row = Self.match(#"(?:请|再|并|然后)?把§(\d+)§(?:这张卡片?|卡片)?(?:放在|放到|移到|移至|挪到|排在)§(\d+)§(?:所在(?:的)?(页签组|组|列|行|容器)(?:内|里)?(?:并)?紧接(?:其)?)?(?:紧接(?:的)?)?(之前|之后|前面|后面|上方|下方|上面|下面|左侧|右侧|左边|右边)"#, clause) {
                guard let card = name(row[0]), moves[card] == nil, let anchor = name(row[1]), card != anchor else { return nil }
                moves[card] = Move(anchor: anchor, group: row[2], direction: row[3])
                if !order.contains(card) { order.append(card) }
            } else if Self.match(#"只保存|(?:先不|不要|不用|无需)打开(?:工作台)?"#, clause) != nil {
                saveWithoutOpening = true
            } else if Self.match(#"保持(?:同一个|原有的?|原来的?)?(?:页签组|组|容器)(?:和资料)?"#, clause) != nil {
                keepGroup = true
            } else if Self.match(#"我(?:正在|在)读第\d+页|保留我?(?:当前的?|正在读的)(?:原文第\d+页|第\d+页|阅读位置)|保持(?:原有|原来的)?资料(?:不变)?|(?:保存|写回)(?:到)?同一(?:个)?工作台|(?:请)?保存|(?:请)?告诉我(?:两张卡片?|卡片)现在的顺序"#, clause) == nil {
                return nil
            }
        }
        let labels = [view.title] + order + Array(renames.values) + moves.values.map(\.anchor)
        guard saveWithoutOpening, (1...24).contains(order.count),
              labels.allSatisfy({ !$0.contains(where: { "[]<>`*\\\r\n".contains($0) }) }) else { return nil }

        var cards: [Card] = []
        for title in order {
            guard let candidates = titles[title], candidates.count == 1, let part = candidates.first else { return nil }
            var position: Position?
            if let move = moves[title] {
                guard let candidates = titles[move.anchor], candidates.count == 1, let anchor = candidates.first,
                      let resolved = Self.position(for: part.id, anchor: anchor.id, move: move, in: initial, keepGroup: keepGroup) else { return nil }
                position = resolved
            }
            cards.append(Card(id: part.id, title: title, newTitle: renames[title], position: position))
        }
        let patch = Self.patch(for: cards, missingFrom: nil)
        guard let checked = try? patch.applying(to: initial),
              cards.allSatisfy({ $0.matches(checked) }) else { return nil }
        self.view = view; self.cards = cards; self.expected = checked
    }

    private static func position(for partID: String, anchor: String, move: Move,
                                 in initial: CompositionDefinition, keepGroup: Bool) -> Position? {
        guard let leaf = initial.layout.first(where: { $0.partID == partID }),
              let anchorLeaf = initial.layout.first(where: { $0.partID == anchor }),
              let origin = initial.layout.first(where: { $0.children.contains(leaf.id) }),
              let destination = initial.layout.first(where: { $0.children.contains(anchorLeaf.id) }),
              origin.kind != .overlay || origin.children.first != leaf.id,
              destination.kind != .overlay || destination.children.first != anchorLeaf.id else { return nil }
        let changesGroup = origin.id != destination.id
        let group = switch destination.kind {
            case .tabs: "页签组"
            case .column: "列"
            case .row: "行"
            default: "容器"
        }
        guard !changesGroup || (!keepGroup && !move.group.isEmpty),
              move.group.isEmpty || [group, "组", "容器"].contains(move.group) else { return nil }
        let before = ["之前", "前面"].contains(move.direction)
            || (destination.kind == .column && ["上方", "上面"].contains(move.direction))
            || (destination.kind == .row && ["左侧", "左边"].contains(move.direction))
        let after = ["之后", "后面"].contains(move.direction)
            || (destination.kind == .column && ["下方", "下面"].contains(move.direction))
            || (destination.kind == .row && ["右侧", "右边"].contains(move.direction))
        guard before || after else { return nil }
        return Position(parentID: destination.id, parentName: group, nodeID: leaf.id, anchorID: anchor,
            anchorNodeID: anchorLeaf.id, anchorName: move.anchor, before: before, changesGroup: changesGroup)
    }

    func items(in definition: CompositionDefinition?) -> [AILayoutSaveItem] {
        cards.flatMap { $0.items(in: definition, distinctIDs: cards.count > 1) }
    }

    var confirmedAnswer: String {
        var lines = ["已保存到「\(view.title)」。"]
        let finalNames = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0.newTitle ?? $0.title) })
        for card in cards {
            if let title = card.newTitle { lines.append("「\(card.title)」现名为「\(title)」。") }
            if let position = card.position {
                let anchor = finalNames[position.anchorID] ?? position.anchorName
                lines.append("在「\(anchor)」所在的\(position.parentName)里，「\(card.newTitle ?? card.title)」紧接在「\(anchor)」\(position.wording)。")
            }
        }
        return lines.joined()
    }

    var requested: ReadingCompositionEdits { Self.patch(for: cards, missingFrom: nil) }

    func remainingEdit(in definition: CompositionDefinition) -> ReadingCompositionEdits? {
        let items = items(in: definition)
        guard items.contains(where: \.saved), items.contains(where: { !$0.saved }) else { return nil }
        let patch = Self.patch(for: cards, missingFrom: definition)
        // The remaining fields alone must reproduce the intended layout.
        return (try? patch.applying(to: definition)) == expected ? patch : nil
    }

    private static func patch(for cards: [Card], missingFrom definition: CompositionDefinition?) -> ReadingCompositionEdits {
        let pairs = cards.compactMap { $0.patch(missingFrom: definition) }
        let placements = pairs.compactMap(\.1)
        return ReadingCompositionEdits(partEdits: pairs.map(\.0), placements: placements.isEmpty ? nil : placements)
    }

    private static func clauses(in question: String) -> (text: [String], names: [String])? {
        guard !question.contains("§"), let quoted = try? NSRegularExpression(pattern: #"「[^」\r\n]+」|『[^』\r\n]+』|“[^”\r\n]+”|"[^"\r\n]+""#) else { return nil }
        var names = [String](), pattern = question
        for match in quoted.matches(in: question, range: NSRange(question.startIndex..., in: question)).reversed() {
            guard let old = Range(match.range, in: question), let range = Range(match.range, in: pattern) else { return nil }
            let title = question[old].dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            pattern.replaceSubrange(range, with: "§\(names.count)§"); names.append(title)
        }
        let text = pattern.split(whereSeparator: { "，,。；;\n\r".contains($0) }).map { $0.filter { !$0.isWhitespace } }.filter { !$0.isEmpty }
        return (text, names)
    }

    private static func match(_ expression: String, _ text: String) -> [String]? {
        let full = NSRange(text.startIndex..., in: text)
        guard let match = try? NSRegularExpression(pattern: "^(?:" + expression + ")$").firstMatch(in: text, range: full) else { return nil }
        return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }
}

extension ReadingQuerySession {
    var hasUnstoredLayoutDraft: Bool {
        guard let draft = rejectedComponentDraft,
              let fields = try? JSONSerialization.jsonObject(with: draft.arguments) as? [String: Any] else { return false }
        return ReadingComponentRequest.layoutMutationKeys.contains { fields[$0] != nil }
    }

    func observedCardEdit(_ edit: ReadingExplicitCardEdit, permitLocalClose: Bool, question: String? = nil)
        async throws -> (items: [AILayoutSaveItem], locallyComplete: Bool, continuation: ReadingLayoutContinuation?)? {
        guard let receipt = lastLayoutSave(for: edit.view.id), let revision = receipt["layoutRevision"] as? String,
              let readCurrent = proposalAccess?.currentProject else { return nil }
        let current: BookProject?
        do { current = try await readCurrent() }
        catch { try QueryBudget.propagateControl(error); return nil }
        try Task.checkCancellation()
        guard let current, current.id == snapshot.bookID, current.sourceHash == snapshot.sourceHash,
              let saved = current.views.first(where: { $0.id == edit.view.id }),
              try ReadingComponentLayout.revision(saved) == revision else { return nil }
        let items = edit.items(in: saved.composition)
        var expected = edit.view
        expected.composition = edit.expected
        expected.previousLayout = saved.previousLayout
        let onlyLayout = hostReceipts.allSatisfy { receipt in
            guard let row = try? JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any] else { return false }
            if row["tool"] as? String == "components_list" { return true }
            return row["tool"] as? String == "component_show" && row["opened"] as? Bool != true
                && (row["viewID"] as? String == edit.view.id || row["ok"] as? Bool == false && row["viewID"] == nil)
        }
        let saveOnly = receipt["openStatus"] as? String == "not_requested" && ReadingTaskCompletionReview.isSavedLayout(receipt)
        let backgroundSave = receipt["layoutSaved"] as? Bool == true && isSavedBackgroundWorkbench(receipt)
        let isolated = onlyLayout && receipt["opened"] as? Bool == false
            && current.views.filter { $0.id != saved.id } == project?.views.filter { $0.id != saved.id }
        let complete = permitLocalClose && isolated && saveOnly && items.allSatisfy(\.saved) && saved == expected
        var continuation: ReadingLayoutContinuation?
        if isolated, saveOnly || backgroundSave, !requestedNewReading, let question, let definition = saved.composition,
           let edits = edit.remainingEdit(in: definition) {
            expected.composition = definition
            if expected == saved {
                continuation = try .init(viewID: saved.id, revision: revision, question: question, items: items,
                    remaining: edits, observed: definition, requested: edit.requested, viewTitle: saved.title, confirmation: edit.confirmedAnswer)
            }
        }
        return (items, complete, continuation)
    }
}
