import Foundation

/// A receipt-backed subset of one reader request. The original answer owns
/// this state, so reopening a book can resume without creating a new question.
public struct ReadingLayoutContinuation: Codable, Equatable, Sendable {
    let viewID: String
    private(set) var revision: String
    let questionDigest: String
    private(set) var questionID: String?
    private let edit: ReadingCompositionEdits.PartEdit?
    private let placement: ReadingCompositionEdits.Placement?
    private var partEdits: [ReadingCompositionEdits.PartEdit]?
    private var placements: [ReadingCompositionEdits.Placement]?
    private var basis: RebaseBasis?
    let confirmation: String
    public private(set) var items: [AILayoutSaveItem]

    var supportsRebase: Bool { basis != nil }

    private struct RebaseBasis: Codable, Equatable, Sendable {
        let viewTitle: String
        var observed: CompositionDefinition
        let partEdits: [ReadingCompositionEdits.PartEdit]
        let placements: [ReadingCompositionEdits.Placement]?
    }

    init(viewID: String, revision: String, question: String, items: [AILayoutSaveItem],
         remaining: ReadingCompositionEdits, observed: CompositionDefinition, requested: ReadingCompositionEdits,
         viewTitle: String, confirmation: String) throws {
        self.viewID = viewID; self.revision = revision
        questionDigest = try BookImporter.sha256(Data(question.utf8))
        self.items = items; self.confirmation = confirmation
        edit = nil; placement = nil
        partEdits = remaining.partEdits; placements = remaining.placements
        // Record just the identity, names and ancestry used by card conflict
        // checks, without a second copy of bindings or display data.
        let parts = observed.parts.map { CompositionPart(id: $0.id, primitive: $0.primitive, sourceID: "", title: $0.title) }
        let layout = observed.layout.map {
            CompositionLayoutNode(id: $0.id, kind: $0.kind, children: $0.children, partID: $0.partID, presentation: $0.presentation)
        }
        let projection = CompositionDefinition(sources: [], parts: parts, layout: layout, rootID: observed.rootID)
        basis = .init(viewTitle: viewTitle, observed: projection, partEdits: requested.partEdits ?? [], placements: requested.placements)
    }

    var partialAnswer: String {
        items.map { item in
            if item.keptByReader == true { return item.title + "。读者选择保留当前布局。" }
            if let conflict = item.conflict { return item.title + "，待确认。" + conflict }
            return item.title + (item.saved ? "，已保存。" : "，待保存。")
        }.joined(separator: "\n\n")
    }

    public func binding(to questionID: String) -> Self {
        var bound = self
        bound.questionID = questionID
        return bound
    }

    fileprivate var edits: ReadingCompositionEdits {
        ReadingCompositionEdits(partEdits: partEdits ?? edit.map { [$0] }, placements: placements ?? placement.map { [$0] })
    }

    fileprivate var editKeys: Set<String> {
        Set((edits.partEdits ?? []).flatMap { row in
            [row.title.map { _ in "title:" + row.partID }, row.anchorPartID.map { _ in "position:" + row.partID }].compactMap { $0 }
        })
    }

    private struct Field {
        let partID: String
        let edit: ReadingCompositionEdits.PartEdit
        let placement: ReadingCompositionEdits.Placement?
        var anchor: String? { edit.anchorPartID }
        var kind: String { anchor == nil ? "title" : "position" }
        var key: String { kind + ":" + partID }

        private func parent(of partID: String, in definition: CompositionDefinition) -> CompositionLayoutNode? {
            guard let leaf = definition.layout.first(where: { $0.partID == partID }) else { return nil }
            return definition.layout.first { $0.children.contains(leaf.id) }
        }

        func matches(_ definition: CompositionDefinition, relativeTo original: CompositionDefinition) -> Bool {
            guard let old = original.parts.first(where: { $0.id == partID }),
                  let current = definition.parts.first(where: { $0.id == partID }), old.primitive == current.primitive else { return false }
            if let title = edit.title { return current.title == title }
            guard let anchor,
                  let oldAnchor = original.parts.first(where: { $0.id == anchor }),
                  let currentAnchor = definition.parts.first(where: { $0.id == anchor }), oldAnchor.primitive == currentAnchor.primitive,
                  let originalParent = self.parent(of: anchor, in: original),
                  let parent = parent(of: anchor, in: definition),
                  parent.id == (placement?.parentID ?? originalParent.id), parent.kind == originalParent.kind,
                  let leaf = definition.layout.first(where: { $0.partID == partID }),
                  let reference = definition.layout.first(where: { $0.partID == anchor }),
                  let index = parent.children.firstIndex(of: leaf.id),
                  let neighbor = parent.children.firstIndex(of: reference.id),
                  parent.kind != .overlay || min(index, neighbor) > 0 else { return false }
            return index - neighbor == (edit.beforePartID == nil ? 1 : -1)
        }

        func conflict(in view: ViewDefinition, base: ViewDefinition, protection: ReadingComponentEditProtection,
                      types: [EntityType]) -> String? {
            guard let before = base.composition, let after = view.composition,
                  let old = before.parts.first(where: { $0.id == partID }),
                  let current = after.parts.first(where: { $0.id == partID }), old.primitive == current.primitive else {
                return "原卡片已移除或更换。"
            }
            guard let anchor else { return current.title == old.title ? nil : "读者改过卡名，已保留当前名称。" }
            guard let oldAnchor = before.parts.first(where: { $0.id == anchor }),
                  let currentAnchor = after.parts.first(where: { $0.id == anchor }), oldAnchor.primitive == currentAnchor.primitive else {
                return "参照卡片已移除或更换。"
            }
            if oldAnchor.title != currentAnchor.title { return "参照卡片已改名，换位前需要确认。" }
            if old.title != current.title { return "要移动的卡片已改名，换位前需要确认。" }
            let patch = ReadingCompositionEdits(partEdits: [edit], placements: placement.map { [$0] })
            if !protection.issues(for: patch, current: view, types: types).isEmpty {
                return "读者改过这张卡片的位置，已保留当前排列。"
            }
            if !protection.staleCardReads(patch, base: base, current: view).isEmpty {
                return "卡片或参照位置所属的分组已改变。"
            }
            return nil
        }
    }

    private var fields: [Field] {
        guard let basis else { return [] }
        return basis.partEdits.flatMap { row in
            var result: [Field] = []
            if let title = row.title {
                result.append(.init(partID: row.partID, edit: .init(partID: row.partID, title: title, beforePartID: nil, afterPartID: nil), placement: nil))
            }
            if row.anchorPartID != nil {
                result.append(.init(partID: row.partID, edit: .init(partID: row.partID, title: nil, beforePartID: row.beforePartID, afterPartID: row.afterPartID),
                    placement: basis.placements?.first { $0.partID == row.partID }))
            }
            return result
        }
    }

    private func itemID(_ field: Field) -> String {
        items.contains { $0.id == field.key } ? field.key : field.kind
    }

    private func unresolvedField(_ itemID: String) -> Field? {
        guard items.contains(where: { $0.id == itemID && !$0.isResolved }) else { return nil }
        return fields.first { self.itemID($0) == itemID }
    }

    private func currentPart(for field: Field, in definition: CompositionDefinition) -> CompositionPart? {
        guard let original = basis?.observed.parts.first(where: { $0.id == field.partID }) else { return nil }
        return definition.parts.first { $0.id == original.id && $0.primitive == original.primitive }
    }

    public func targetPartID(for itemID: String, in definition: CompositionDefinition) -> String? {
        guard let field = unresolvedField(itemID), let part = currentPart(for: field, in: definition),
              (try? CompositionPanelTarget.resolve(part.id, in: definition)) != nil else { return nil }
        return part.id
    }

    public struct ConflictComparison: Equatable, Sendable {
        public let heading: String
        public let current: String
        public let requested: String
    }

    /// The request stays anchored to the original recorded intent. Only the
    /// current side follows later saved edits, without rewriting the checkpoint.
    public func conflictComparison(for itemID: String, in view: ViewDefinition?, types: [EntityType]) -> ConflictComparison? {
        guard let item = items.first(where: { $0.id == itemID && $0.conflict != nil }),
              let field = unresolvedField(itemID) else { return nil }
        let isMove = field.anchor != nil
        let requested = field.edit.title ?? item.title
        let heading = isMove ? "卡片位置待确认" : "卡片名称待确认"
        guard let view, view.id == viewID, let definition = view.composition else {
            return .init(heading: heading, current: "工作台当前不可用", requested: requested)
        }
        guard let part = currentPart(for: field, in: definition) else {
            return .init(heading: heading, current: "原卡片已移除或更换", requested: requested)
        }
        guard let target = try? CompositionPanelTarget.resolve(part.id, in: definition) else {
            return .init(heading: heading, current: "当前布局里无法定位这张卡片", requested: requested)
        }
        let name = CompositionLabels.title(for: part, in: definition, types: types)
        if !isMove { return .init(heading: heading, current: name, requested: requested) }
        return .init(heading: "「\(name)」的位置待确认",
            current: Self.currentPosition(target, in: definition, types: types), requested: requested)
    }

    private static func currentPosition(_ target: CompositionPanelTarget, in definition: CompositionDefinition, types: [EntityType]) -> String {
        let nodes = Dictionary(definition.layout.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let containers = target.path.dropLast().compactMap { nodes[$0] }
        guard let parent = containers.last, let index = parent.children.firstIndex(of: target.layoutID) else { return "工作台主卡" }
        func groupName(_ kind: CompositionLayoutKind) -> String {
            switch kind {
            case .row: "横排分组"
            case .column: "纵排分组"
            case .tabs: "页签组"
            case .overlay: "叠放分组"
            case .part: "工作台"
            }
        }
        let nested = zip(containers, containers.dropFirst()).compactMap { outer, group -> String? in
            let peers = outer.children.filter { nodes[$0]?.kind == group.kind }
            guard let place = peers.firstIndex(of: group.id) else { return nil }
            return peers.count == 1 ? groupName(group.kind) : "第 \(place + 1) 个\(groupName(group.kind))"
        }
        let path = nested.isEmpty ? groupName(parent.kind) : nested.joined(separator: " › ")
        let order = parent.kind == .tabs ? "第 \(index + 1) 个页签" : "第 \(index + 1) 项"
        let location = path + " · " + order
        guard let neighbors = ReadingCompositionEdits.cardPosition(target.requestedID, in: definition, types: types) else { return location }
        if let previous = neighbors["previousCardTitle"] { return location + "\n在「\(previous)」之后" }
        if let next = neighbors["nextCardTitle"] { return location + "\n在「\(next)」之前" }
        return location
    }

    private static func patch(_ fields: [Field]) -> ReadingCompositionEdits {
        let grouped = Dictionary(grouping: fields, by: \.partID)
        let rows = fields.reduce(into: [String]()) { if !$0.contains($1.partID) { $0.append($1.partID) } }.map { id in
            let fields = grouped[id] ?? []
            let move = fields.first { $0.anchor != nil }?.edit
            return ReadingCompositionEdits.PartEdit(partID: id, title: fields.compactMap(\.edit.title).first,
                beforePartID: move?.beforePartID, afterPartID: move?.afterPartID)
        }
        let placements = fields.compactMap(\.placement)
        return ReadingCompositionEdits(partEdits: rows.isEmpty ? nil : rows, placements: placements.isEmpty ? nil : placements)
    }

    private static func moveGroups(_ fields: [Field]) -> [[Field]] {
        fields.reduce(into: [[Field]]()) { groups, field in
            func connected(_ group: [Field]) -> Bool {
                group.contains { $0.anchor == field.partID || field.anchor == $0.partID }
            }
            let related = groups.filter(connected).flatMap { $0 }
            groups.removeAll(where: connected)
            groups.append(related + [field])
        }
    }

    func plan(on view: ViewDefinition, in book: BookProject, permitted: Set<String>? = nil) throws -> Self {
        let latest = try ReadingComponentLayout.revision(view)
        guard let basis else {
            guard latest == revision else { throw ReadingError.invalid("工作台布局在上次保存后有变化。旧待办请按当前布局重新提问。") }
            return self
        }
        guard let definition = view.composition, view.title == basis.viewTitle else {
            throw ReadingError.invalid("工作台名称或组合方式已改变。请在当前工作台重新提出调整。")
        }
        let fields = self.fields
        guard fields.count == items.count, Set(fields.map(itemID)) == Set(items.map(\.id)) else {
            throw ReadingError.invalid("原待办的卡片字段无法对应，请在当前工作台重新提出调整。")
        }
        var base = view; base.composition = basis.observed
        let protection = ReadingComponentEditProtection(base)
        let kept = Set(items.filter { $0.keptByReader == true }.map(\.id))
        let remaining = fields.filter { !kept.contains(itemID($0)) }
        let matched = remaining.filter { $0.matches(definition, relativeTo: basis.observed) }
        let matchedKeys = Set(matched.map(\.key))
        let pending = remaining.filter { !matchedKeys.contains($0.key) }
        let writable = editKeys
        var conflicts: [String: String] = [:]
        for field in pending {
            if !writable.contains(field.key) {
                conflicts[field.key] = field.kind == "title" ? "这个名称此前已保存，保留读者之后的改动。"
                    : "这个位置此前已保存，保留读者之后的改动。"
            } else {
                conflicts[field.key] = field.conflict(in: view, base: base, protection: protection, types: book.types)
            }
        }
        func maySubmit(_ field: Field) -> Bool { conflicts[field.key] == nil && permitted?.contains(field.key) != false }
        let names = Set(pending.filter { $0.anchor == nil && maySubmit($0) }.map(\.key))
        var groups: [Set<String>] = []
        for group in Self.moveGroups(pending.filter { $0.anchor != nil }) {
            if group.contains(where: { conflicts[$0.key] != nil }) {
                for field in group where conflicts[field.key] == nil { conflicts[field.key] = "换位依赖同组的另一项待确认位置。" }
            } else if group.allSatisfy(maySubmit) { groups.append(Set(group.map(\.key))) }
        }
        func verified(_ keys: Set<String>) -> Bool {
            guard !keys.isEmpty else { return true }
            let changes = fields.filter { keys.contains($0.key) }
            guard let result = try? Self.patch(changes).applying(to: definition),
                  (matched + changes).allSatisfy({ $0.matches(result, relativeTo: basis.observed) }) else { return false }
            return (try? CompositionRuntime.validate(result, in: book)) != nil
        }
        var accepted = groups.reduce(names) { $0.union($1) }
        if !verified(accepted) {
            guard verified(names) else { throw ReadingError.invalid("当前组合无法安全保存，请先检查工作台。") }
            accepted = names
            for group in groups {
                let combined = accepted.union(group)
                if verified(combined) { accepted = combined }
                else { for key in group { conflicts[key] = "此换位会改变已经满足的排列，或使现有分组无法显示。" } }
            }
        }
        let patch = Self.patch(fields.filter { accepted.contains($0.key) })
        var result = self
        result.revision = latest
        result.partEdits = patch.partEdits; result.placements = patch.placements
        result.items = fields.compactMap { field in
            items.first { $0.id == itemID(field) }.map {
                $0.keptByReader == true ? $0 : .init(id: $0.id, title: $0.title, saved: matchedKeys.contains(field.key), conflict: conflicts[field.key])
            }
        }
        return result
    }

    fileprivate func resolving(_ plan: Self, revision: String, keeping itemID: String? = nil) -> Self {
        var result = self
        result.revision = revision
        let applied = itemID == nil ? plan.editKeys : []
        let appliedIDs = Set(fields.filter { applied.contains($0.key) }.map(self.itemID))
        result.items = plan.items.map { item in
            if item.keptByReader == true { return item }
            if item.id == itemID && !item.saved {
                return .init(id: item.id, title: item.title, saved: false, keptByReader: true)
            }
            return .init(id: item.id, title: item.title, saved: basis == nil || appliedIDs.contains(item.id) || item.saved, conflict: item.conflict)
        }
        let resolvedIDs = Set(result.items.filter(\.isResolved).map(\.id))
        let pending = Self.patch(fields.filter { editKeys.contains($0.key) && !resolvedIDs.contains(self.itemID($0)) })
        result.partEdits = pending.partEdits; result.placements = pending.placements
        if !applied.isEmpty, let basis, let changed = try? plan.edits.applying(to: basis.observed) {
            result.basis?.observed = changed
        }
        return result
    }

    func submission(_ arguments: String) throws -> ReadingCompositionEdits {
        let data = Data(arguments.utf8)
        guard data.count <= 32_768,
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(fields.keys) == ["viewID", "layoutRevision", "saveOnly", "compositionEdits"] else {
            throw ReadingError.invalid("只填写 /viewID、/layoutRevision、/saveOnly 和 /compositionEdits。")
        }
        guard fields["viewID"] as? String == viewID else { throw ReadingError.invalid("/viewID 必须是原工作台。") }
        guard fields["layoutRevision"] as? String == revision else { throw ReadingError.invalid("/layoutRevision 必须沿用软件给出的最新版本。") }
        guard fields["saveOnly"] as? Bool == true else { throw ReadingError.invalid("/saveOnly 须为 true，保持当前阅读位置。") }
        let proposed = fields["compositionEdits"] as? [String: Any]
        let expected = edits
        guard let proposed, Set(proposed.keys) == (expected.placements == nil ? ["partEdits"] : ["partEdits", "placements"]),
              let submitted = try? ReadingComponentRequest.decode(data).compositionEdits,
              let parts = submitted.partEdits, !parts.isEmpty,
              parts.sorted(by: { $0.partID < $1.partID }) == expected.partEdits?.sorted(by: { $0.partID < $1.partID }) else {
            throw ReadingError.invalid("/compositionEdits/partEdits 只提交待办里的卡片与字段，沿用已保存的值。")
        }
        if let placements = expected.placements {
            guard let rows = submitted.placements, rows.count == placements.count,
                  Set(rows.map(\.partID)) == Set(placements.map(\.partID)),
                  rows.allSatisfy({ move in
                      placements.contains { $0.partID == move.partID && $0.parentID == move.parentID && (move.nodeID == nil || move.nodeID == $0.nodeID) }
                  }) else {
                throw ReadingError.invalid("/compositionEdits/placements 只填写待办中的 partID 和目标 parentID。")
            }
        }
        // The admitted part edit sets the final adjacency after placement.
        // Reuse the saved node and derive the provisional insertion locally.
        return expected
    }

    static var tool: [String: Any] {
        ReadingQueryToolCatalog.function("component_show", "在同一工作台保存尚缺的卡片调整。", [
            "viewID": ReadingProposalSchemas.id,
            "layoutRevision": ["type": "string"],
            "saveOnly": ["type": "boolean"],
            "compositionEdits": ReadingProposalSchemas.object([
                "partEdits": ReadingCompositionEdits.partEditsSchema,
                "placements": ReadingProposalSchemas.array(ReadingProposalSchemas.object([
                    "partID": ReadingProposalSchemas.id, "parentID": ReadingProposalSchemas.id
                ], required: ["partID", "parentID"]), maximum: 24)
            ], required: ["partEdits"])
        ], required: ["viewID", "layoutRevision", "saveOnly", "compositionEdits"])
    }

    func arguments(preserveNodeIdentity: Bool = true) throws -> [String: Any] {
        let placements = preserveNodeIdentity ? edits.placements : edits.placements?.map {
            ReadingCompositionEdits.Placement(partID: $0.partID, parentID: $0.parentID, nodeID: nil, afterNodeID: nil)
        }
        let encoded = try JSONEncoder().encode(ReadingCompositionEdits(partEdits: edits.partEdits, placements: placements))
        return ["viewID": viewID, "layoutRevision": revision, "saveOnly": true, "compositionEdits": try JSONSerialization.jsonObject(with: encoded)]
    }

    func modelState() throws -> String {
        let state = try arguments(preserveNodeIdentity: false)
        let arguments = String(decoding: try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]), as: UTF8.self)
        return "上次保存结果如下。\n" + partialAnswer
            + "\n\n软件按当前保存版本生成的待办参数为\n" + arguments
            + "\n换位的前后关系在 partEdits。placements 只填元件和目标容器。只提交这里的参数，尊重读者已选择保留的布局。调用 component_show 后，答复由软件根据回执更新。"
    }
}

public struct PreparedLayoutContinuation: Sendable {
    let answer: ChatMessage
    let question: ChatMessage
    let checkpoint: ReadingLayoutContinuation
    let submittedVersion: ReadingLayoutContinuation
    let navigation: ReadingAnswerWorkbenchNavigation
    public var items: [AILayoutSaveItem] { submittedVersion.items }
    public var requiresModel: Bool { !submittedVersion.editKeys.isEmpty }
    public var preferences: ReadingAnswerPreferences {
        .init(interaction: .functional, style: question.answerStyle ?? .mentor, avoidsSpoilers: question.readingContext?.avoidsSpoilers ?? true)
    }
}

extension LibraryRepository {
    public func prepareLayoutContinuation(bookID: String, answerID: String) throws -> PreparedLayoutContinuation {
        try Task.checkCancellation()
        let directory = try bookDirectory(bookID, mustExist: true)
        try recoverDocument(in: directory)
        let book = try readProject(in: directory)
        return try prepareLayoutContinuation(in: book, answerID: answerID)
    }

    /// A reader can close one conflicted field while keeping the canonical
    /// view untouched. Read the latest checkpoint and persist the decision in
    /// the same actor turn so an earlier model reply cannot reopen that field.
    public func keepCurrentWorkbenchLayout(bookID: String, answerID: String, itemID: String) throws
        -> (project: BookProject, items: [AILayoutSaveItem]) {
        try Task.checkCancellation()
        let directory = try bookDirectory(bookID, mustExist: true)
        try recoverDocument(in: directory)
        var book = try readProject(in: directory)
        let current = try prepareLayoutContinuation(in: book, answerID: answerID)
        let plan = current.submittedVersion
        guard current.checkpoint.supportsRebase,
              let item = current.checkpoint.items.first(where: { $0.id == itemID }), !item.isResolved,
              let latest = plan.items.first(where: { $0.id == itemID }),
              item.conflict != nil || latest.conflict != nil else {
            throw ReadingError.invalid("这项布局已经处理或发生了变化，请查看当前答复。")
        }
        let next = current.checkpoint.resolving(plan, revision: plan.revision, keeping: itemID)
        writeLayoutAnswer(in: &book, current: current, next: next)
        try Task.checkCancellation()
        return (try saveCanonicalProject(book), next.items)
    }

    private func prepareLayoutContinuation(in book: BookProject, answerID: String, permitted: Set<String>? = nil) throws -> PreparedLayoutContinuation {
        let archived = book.readerCollections?.archivedChatIDs ?? []
        guard let index = book.chats.firstIndex(where: { $0.id == answerID && $0.role == "assistant" }),
              let pending = book.chats[index].pendingLayoutContinuation, let navigation = book.chats[index].pendingWorkbench,
              navigation.rendererID == pending.viewID, !archived.contains(answerID),
              let question = book.chats[..<index].last(where: { $0.role == "user" && (pending.questionID == nil || $0.id == pending.questionID) }),
              !archived.contains(question.id), question.conversationMode == .functional,
              try BookImporter.sha256(Data(question.content.utf8)) == pending.questionDigest,
              let context = question.readingContext, book.chats[index].readingContext == context else {
            throw ReadingError.invalid("原问题或这条答复已更新，这次布局没有继续保存。")
        }
        guard let view = book.views.first(where: { $0.id == pending.viewID && $0.rendererID == "reading.composition"
                  && $0.configuration?["presentation"] != "inline" }),
              !PluginEngine.disabledViewIDs(in: book).contains(view.id) else {
            throw ReadingError.invalid("工作台布局在上次保存后有变化。已保留当前布局，请按现在的布局重新提出要改的部分。")
        }
        let snapshot = try navigation.source.restore(in: book)
        guard try ReadingChatContext(snapshot: snapshot, avoidsSpoilers: context.avoidsSpoilers) == context else {
            throw ReadingError.invalid("原问题的阅读范围或已分享资料有变化，请从当前范围重新提问。")
        }
        let submittedVersion = try pending.plan(on: view, in: book, permitted: permitted)
        return .init(answer: book.chats[index], question: question, checkpoint: pending, submittedVersion: submittedVersion, navigation: navigation)
    }

    /// Apply exactly the admitted edit and update the existing conversation
    /// answer together. A stale or cancelled request leaves the prior save.
    public func commitLayoutContinuation(_ arguments: String?, prepared: PreparedLayoutContinuation) throws -> (project: BookProject, items: [AILayoutSaveItem]) {
        try Task.checkCancellation()
        if prepared.requiresModel {
            guard let arguments else { throw ReadingError.invalid("待办还没有可核对的模型返回。") }
            _ = try prepared.submittedVersion.submission(arguments)
        }
        let directory = try bookDirectory(prepared.navigation.source.bookID, mustExist: true)
        try recoverDocument(in: directory)
        var book = try readProject(in: directory)
        let current = try prepareLayoutContinuation(in: book, answerID: prepared.answer.id, permitted: prepared.submittedVersion.editKeys)
        guard current.checkpoint == prepared.checkpoint, current.question.id == prepared.question.id,
              current.answer.content == prepared.answer.content,
              let index = book.views.firstIndex(where: { $0.id == current.checkpoint.viewID }),
              let definition = book.views[index].composition else {
            throw ReadingError.invalid("工作台或答复已在另一处更新，本次保存没有覆盖它。")
        }
        // Compare the reply with the version actually sent. Preparation just
        // rechecked the same fields against the latest layout before applying.
        let plan = current.submittedVersion
        if current.requiresModel {
            let composition = try plan.edits.applying(to: definition)
            book.views[index] = try ReadingComponentLayout.changed(book.views[index], expectedRevision: plan.revision,
                layout: nil, rootID: nil, restore: false, composition: composition, in: book)
        }
        let next = current.checkpoint.resolving(plan, revision: try ReadingComponentLayout.revision(book.views[index]))
        if !current.requiresModel, !next.items.allSatisfy(\.isResolved), current.checkpoint == next { return (book, next.items) }
        writeLayoutAnswer(in: &book, current: current, next: next)
        try Task.checkCancellation()
        return (try saveCanonicalProject(book), next.items)
    }

    private func writeLayoutAnswer(in book: inout BookProject, current: PreparedLayoutContinuation, next: ReadingLayoutContinuation) {
        guard let answerIndex = book.chats.firstIndex(where: { $0.id == current.answer.id }) else { return }
        var answer = current.answer
        answer.content = next.items.allSatisfy(\.saved) ? current.checkpoint.confirmation : next.partialAnswer
        answer.pendingLayoutContinuation = next.items.allSatisfy(\.isResolved) ? nil : next
        answer.pendingWorkbenchReview = nil
        current.navigation.attach(to: &answer, savedInBackground: false)
        book.chats[answerIndex] = answer
    }
}
