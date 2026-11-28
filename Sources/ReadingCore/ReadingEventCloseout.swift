import Foundation

/// These fields describe a single confirmed rendering. A model can request
/// their insertion, but it cannot supply the values or certify the screen.
struct ReadingEventCloseout {
    static let marker = "[workbench:current]"
    static let instruction = "软件已核实定位。读者要从这一点开始读时保留当前时间窗；讲原书后续年月属于正文，只有明确要求改变界面时才另设筛选。后续按问题补读缺少的原文即可。最终答复第一行写\(marker)，软件会填写定位、当前时间窗和实际绘出的路线。换行后直接讲原书并保留实际出处[unit:ID]。若问题还要求比较不同画面或判断这些已核验字段之外的界面状态，按实际观察另答。"
    private static let sourceOnlyInstruction = "已成功定位。应用会填写读者看到的事件、当前时间窗和实际绘出的路线。请只提交解读小说的正文，第一句直接回答原文中的事，使用实际出处[unit:ID]。需要时按eventContext补读相邻原文。若读者还要分析画面之外的问题，仍可调用工具。"

    private struct Screen: Equatable {
        let owner: String
        let clock: ReadingViewTimeWindow
        let mapID: String
        let routes: [String: ReadingRouteScreenCoverage]
    }

    private let plan: ReadingEventPresentationPlan
    private let rendererID: String
    private let screen: Screen
    private let eventName: String
    private let rangeLabel: String
    private let routeLabels: [String: String]
    private let timeMembership: String
    private let receiptIndex: Int
    let usesSourceOnlyReply: Bool
    enum Outcome { case verified(String), needsReview, needsComparisonReview, needsSourceReview, changed }
    enum Observation { case current, changed, unconfirmed }

    init?(plan: ReadingEventPresentationPlan, workspace: ReadingWorkspaceSnapshot, session: ReadingQuerySession,
          eventName: String, usesSourceOnlyReply: Bool = false) throws {
        guard session.answerPreferences.interaction == .functional, session.answerPreferences.style == .mentor, session.proposalAccess == nil,
              !plan.timelineOnly, let rendererID = workspace.rendererID, !plan.sourceUnitIDs.isEmpty,
              plan.missing(in: workspace).isEmpty, let screen = Self.screen(workspace, rendererID: rendererID),
              let scoped = session.scopedKnowledgeProject() else { return nil }
        let boundary = KnowledgeReadBoundary(allowedUnitIDs: Set(session.snapshot.unitIDs))
        let relations = try TemporalKnowledgeRuntime.relations(in: scoped, boundary: boundary)
        let names = Dictionary(scoped.entities.map { ($0.id, Self.literal($0.name)) }, uniquingKeysWith: { first, _ in first })
        let labels = Dictionary(relations.filter { screen.routes[$0.relation.id] != nil }.map { record in
            let relation = record.relation
            let name = Self.literal(relation.label)
            if let start = names[relation.fromID], let end = names[relation.toID], !start.isEmpty, !end.isEmpty, start != end {
                return (relation.id, start + " → " + end + (name.isEmpty ? "" : " · " + name))
            }
            return (relation.id, name)
        }, uniquingKeysWith: { first, _ in first })
        guard labels.count == screen.routes.count, labels.values.allSatisfy({ !$0.isEmpty }),
              let window = TemporalAxis(screen.clock.axis).window(from: screen.clock.from, to: screen.clock.to) else { return nil }
        var counts = [String: Int]()
        for event in try TemporalKnowledgeRuntime.events(in: scoped, boundary: boundary) {
            counts[TemporalKnowledgeRuntime.match(event, within: window).rawValue, default: 0] += 1
        }
        let categories = [("matches", "确定落在时段"), ("possible", "可能落在时段"), ("unknown", "时间归属待定"), ("outside", "时段外")]
        self.timeMembership = categories.compactMap { key, label in
            counts[key].map { "\(label) \($0) 件" }
        }.joined(separator: "，")
        self.plan = plan
        self.rendererID = rendererID
        self.screen = screen
        self.eventName = Self.literal(eventName)
        self.rangeLabel = Self.literal(screen.clock.rangeLabel(units: scoped.units.filter { boundary.allowedUnitIDs?.contains($0.id) ?? true }))
        self.routeLabels = labels
        self.receiptIndex = session.hostReceipts.count
        self.usesSourceOnlyReply = usesSourceOnlyReply
    }

    private static func screen(_ value: ReadingWorkspaceSnapshot, rendererID: String) -> Screen? {
        guard value.rendererID == rendererID, value.observationStatus == .ready,
              value.visibleObjects?.rendererID == rendererID, let owner = value.visibleObjects?.contextID,
              !owner.isEmpty, let clocks = value.timeWindows, clocks.count == 1, let clock = clocks.first,
              let maps = value.mapViewports, maps.count == 1, let map = maps.first,
              map.fullyVisibleRouteIDs != nil, let measured = map.measuredRouteIDs else { return nil }
        let projected = Set(map.projectedRouteIDs)
        // Larger/multiple views still use the ordinary review. Never infer
        // coverage from the order, size or absence of a capped route list.
        guard projected.count <= 8, projected.isSubset(of: Set(measured)) else { return nil }
        let routes = Dictionary(uniqueKeysWithValues: projected.map { ($0, map.routeCoverage($0)) })
        return Screen(owner: owner, clock: clock, mapID: map.partID, routes: routes)
    }

    static func draftBody(_ draft: String) -> String? {
        guard let newline = draft.firstIndex(where: \.isNewline),
              draft[..<newline].trimmingCharacters(in: .whitespaces) == marker else { return nil }
        return draft[draft.index(after: newline)...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var presentationReceiptCount: Int { receiptIndex + 1 }

    /// The full receipt remains available to diagnostics and independent review.
    /// An opted-in model gets the source context and a clear handoff instead of
    /// geometry it has already delegated. Other screen tools remain available.
    func receiptForSourceExplanation(_ fullReceipt: String) throws -> String {
        guard var receipt = try JSONSerialization.jsonObject(with: Data(fullReceipt.utf8)) as? [String: Any],
              receipt["complete"] as? Bool == true else { return fullReceipt }
        receipt.removeValue(forKey: "actualView")
        receipt["nextStep"] = Self.sourceOnlyInstruction
        return String(decoding: try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]), as: UTF8.self)
    }

    static func hasDisplayClaims(_ body: String) -> Bool {
        // This lane is for source explanation with host-written presentation.
        // A reader's question about other screen claims still uses review.
        let terms = ["地图", "时间轴", "工作台", "画面", "镜头", "屏幕", "界面", "浮卡", "筛选", "已定位", "已选中",
                     "标记", "图上", "取景", "已绘", "未绘", "完整可见", "整条线可见", "只露出一段", "当前可见", "确定匹配", "可能匹配"]
        return terms.contains(where: body.contains)
    }

    var eventSourceIDs: Set<String> { Set(plan.sourceUnitIDs) }

    func observe(in session: ReadingQuerySession) async throws -> Observation {
        let observations = ["components_list", "workspace_context_get", "visible_objects_list"]
        guard session.hostReceipts.count >= presentationReceiptCount,
              session.hostReceipts.dropFirst(presentationReceiptCount).allSatisfy({ receipt in
                  let row = (try? JSONSerialization.jsonObject(with: Data(receipt.utf8))) as? [String: Any]
                  return observations.contains(row?["tool"] as? String ?? "")
              }), let refresh = session.hostTools?.readWorkspace else { return .unconfirmed }
        do {
            guard let latest = try await refresh() else { return .changed }
            try Task.checkCancellation()
            try session.validateWorkspace(latest)
            guard Self.screen(latest, rendererID: rendererID) == screen, plan.missing(in: latest).isEmpty else { return .changed }
        } catch {
            try QueryBudget.propagateControl(error)
            return .changed
        }
        return .current
    }

    func close(_ body: String, session: ReadingQuerySession) async throws -> Outcome {
        switch try await observe(in: session) {
        case .changed: return .changed
        case .unconfirmed: return .needsReview
        case .current: break
        }
        let correction: Outcome = usesSourceOnlyReply ? .needsSourceReview : .needsReview
        guard !body.isEmpty, !body.contains(Self.marker) else { return correction }
        if Self.hasDisplayClaims(body) { return usesSourceOnlyReply ? .needsSourceReview : .needsComparisonReview }
        do {
            let citations = try ReadingAnswerEngine.citations(body, session: session)
            guard !Set(citations.map(\.unitID)).isDisjoint(with: plan.sourceUnitIDs) else { return correction }
        } catch {
            try QueryBudget.propagateControl(error)
            return correction
        }
        return .verified(screenExplanation + "\n\n" + body)
    }

    var screenExplanation: String {
        let inferred = plan.usesInferredDate ? "（推测时间）" : ""
        let axis = Self.literal(TemporalAxis(screen.clock.axis).title)
        var lines = ["已定位到 **\(eventName)**。\(axis)当前筛选为 **\(rangeLabel)**\(inferred)。"]
        if !timeMembership.isEmpty { lines.append("本次阅读范围内，\(timeMembership)。") }
        if screen.routes.isEmpty { lines.append("当前地图在本次阅读范围内绘制了 0 条路线。") }
        else {
            let routes = screen.routes.keys.sorted().compactMap { id in
                routeLabels[id].flatMap { label in screen.routes[id].map { "\(label)（\($0.label)）" } }
            }
            lines.append("本次阅读范围内，地图已绘 \(routes.count) 条路线。\(routes.joined(separator: "、"))。")
        }
        return lines.joined()
    }

    private static func literal(_ label: String) -> String {
        let value = String(label.prefix(100)).components(separatedBy: .newlines).joined(separator: " ")
        return value.replacingOccurrences(of: "[", with: "［").replacingOccurrences(of: "]", with: "］")
            .replacingOccurrences(of: "<", with: "〈").replacingOccurrences(of: ">", with: "〉")
            .replacingOccurrences(of: "*", with: "＊").replacingOccurrences(of: "`", with: "｀")
    }
}
