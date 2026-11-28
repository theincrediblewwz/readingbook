import SwiftUI
import ReadingCore

/// All spatial components ask the same canonical objects for a time snapshot.
@MainActor extension AppStore {
    var temporalBoundary: KnowledgeReadBoundary {
        if activeComponentView?.snapshot != nil { return .all }
        guard let book, book.temporalKnowledge?.profile?.avoidsSpoilers ?? true, let unit = selectedUnit else { return .all }
        // A PDF page can span several imported units. The reader can see all
        // of that page, even though PDF navigation selects its first unit.
        let cursor = unit.page.flatMap { page in book.units.filter { $0.page == page }.max { $0.order < $1.order } } ?? unit
        guard let boundary = try? KnowledgeReadBoundary.throughSourceUnit(cursor.id, in: book) else { return .all }
        return boundary
    }
    var temporalPoint: TemporalQueryPoint? { TemporalAxis(temporalAxis).point(timeCursor) }
    var availableTemporalAxes: [String] { TemporalAxis.available(availableTemporalExtents) }
    var temporalCalendars: [String] {
        Array(Set(availableTemporalExtents.compactMap(\.calendar))).sorted()
    }
    var hasNarrativeTime: Bool {
        availableTemporalExtents.contains { $0.narrativeStart != nil }
    }
    var availableTemporalExtents: [TemporalExtent] {
        guard let book = componentDataBook, book.temporalKnowledge != nil else { return [] }
        return temporalAxisExtents(in: book, boundary: temporalBoundary)
    }

    func temporalAxisExtents(in book: BookProject, boundary: KnowledgeReadBoundary,
                             admitsAnchor: ((SourceAnchor) -> Bool)? = nil) -> [TemporalExtent] {
        let state = book.temporalKnowledge
        let allowedUnitIDs = boundary.allowedUnitIDs
        let anchors = Dictionary(((book.readingExperience?.anchors ?? []) + (state?.anchors ?? [])).map { ($0.id, $0) },
                                 uniquingKeysWith: { first, _ in first })
        func admits(_ ids: [String]) -> Bool {
            guard allowedUnitIDs != nil || admitsAnchor != nil else { return true }
            return !ids.isEmpty && ids.allSatisfy { id in
                guard let anchor = anchors[id] else { return false }
                return (allowedUnitIDs?.contains(anchor.unitID) ?? true) && (admitsAnchor?(anchor) ?? true)
            }
        }
        let events = (state?.eventMetadata ?? []).filter { admits($0.sourceAnchorIDs) }
        let inferred = events.compactMap { event -> TemporalExtent? in
            guard event.extent?.hasCalendarDate != true, let date = event.inferredDate, date.extent.isInferredDate,
                  !date.sourceAnchorIDs.isEmpty, date.sourceAnchorIDs.allSatisfy({ anchors[$0] != nil }),
                  admits(date.sourceAnchorIDs) else { return nil }
            return date.extent
        }
        var extents = (state?.presences ?? []).filter { admits($0.sourceAnchorIDs) }.map(\.extent)
        extents += (state?.participations ?? []).filter { admits($0.sourceAnchorIDs) }.compactMap(\.extent)
        extents += events.compactMap(\.extent)
        extents += inferred
        extents += (state?.relationMetadata ?? []).filter { admits($0.sourceAnchorIDs) }.map(\.validity)
        extents += TemporalKnowledgeRuntime.eventSourceExtents(in: book, boundary: boundary)
        return extents
    }
    func temporalSnapshot(_ id: String, at point: TemporalQueryPoint? = nil) -> EntityTimeSnapshot? {
        guard let book = componentDataBook else { return nil }
        return try? TemporalKnowledgeRuntime.entitySnapshot(entityID: id, in: book, at: point ?? temporalPoint, boundary: temporalBoundary)
    }
    var temporalEvents: [TemporalEventSnapshot] {
        guard let book = componentDataBook else { return [] }
        return (try? TemporalKnowledgeRuntime.events(in: book, entityID: selectedTemporalEntityID,
            at: selectedTemporalEntityID == nil ? nil : temporalPoint, boundary: temporalBoundary)) ?? []
    }
    var temporalValueLabel: String {
        temporalAxis == "legacy" ? TimelineRangeControl.yearLabel(Int(timeCursor)) : TemporalAxis(temporalAxis).label(timeCursor, units: componentDataBook?.units ?? [])
    }
}

struct TemporalPersonContents: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject private var typography: ReadingTypographySettings
    let entityID: String
    var body: some View {
        let snapshot = store.temporalSnapshot(entityID)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(store.temporalValueLabel, systemImage: "clock").font(.system(size: 15)).foregroundStyle(Palette.accent)
                if let object = snapshot?.object {
                    Text(object.name).font(.system(size: 16, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    if !object.summary.isEmpty { MarkdownText(markdown: object.summary) }
                }
                if store.temporalPoint == nil {
                    Text("当前使用原书纪年标签，尚未统一历法。请在时间轴选择明确历法或叙事顺序后，查看此时的行动。")
                        .font(.system(size: 15)).foregroundStyle(.secondary)
                } else if let snapshot {
                    if snapshot.presences.isEmpty && snapshot.participations.isEmpty {
                        Text("此时没有已记录的行动或位置。不会沿用其他时期的位置。")
                            .font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                    ForEach(snapshot.presences) { presence in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(presence.action).font(typography.font(for: .knowledge, weight: .medium))
                            if let place = presence.placeID { Label(store.objectTitle(place), systemImage: "mappin.and.ellipse").font(.caption) }
                            anchorEvidence(presence.sourceAnchorIDs)
                        }.padding(.vertical, 8)
                    }
                    ForEach(snapshot.events.filter { $0.match == .matches }, id: \.object.id) { event in
                        Button { store.focus(event.object.id) } label: {
                            Label(event.object.name, systemImage: "flag").font(.system(size: 15)).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(ReadingQuietButtonStyle())
                    }
                    if !snapshot.relations.isEmpty {
                        Text("此时关系").font(.system(size: 16, weight: .semibold))
                        ForEach(snapshot.relations.filter { $0.match == .matches }, id: \.relation.id) { item in
                            Text("\(store.objectTitle(item.relation.fromID)) · \(item.relation.label) · \(store.objectTitle(item.relation.toID))").font(typography.font(for: .knowledge))
                        }
                    }
                    if !snapshot.uncertainPresences.isEmpty || !snapshot.uncertainParticipations.isEmpty {
                        DisclosureGroup("时间或位置尚待核对") {
                            ForEach(snapshot.uncertainPresences) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.action).font(typography.font(for: .knowledge))
                                    Text(item.extent.sourceText.isEmpty ? (item.extent.narrativeDomain == "source-order" ? "按原文先后" : "时间未明") : item.extent.sourceText).font(.caption).foregroundStyle(.secondary)
                                    anchorEvidence(item.sourceAnchorIDs)
                                }.padding(.vertical, 6)
                            }
                            ForEach(snapshot.uncertainParticipations) { item in
                                Text("\(store.objectTitle(item.eventID)) · \(item.role)").font(typography.font(for: .knowledge))
                            }
                        }.font(.caption)
                    }
                }
                Text("地图仅标出有独立出处的出现记录；参与某事件不自动等于到过它的所有地点。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight()
        }
    }
    @ViewBuilder private func anchorEvidence(_ ids: [String]) -> some View {
        let anchors = store.componentDataBook?.temporalKnowledge?.anchors.filter { ids.contains($0.id) } ?? []
        if !anchors.isEmpty { EvidenceDisclosure(evidence: anchors.map { Evidence(unitID: $0.unitID, quote: $0.quote) }) }
    }
}
