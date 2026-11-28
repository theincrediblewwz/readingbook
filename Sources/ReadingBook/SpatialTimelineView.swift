import SwiftUI
import MapKit
import ReadingCore

private struct ReadingMapPoint: Identifiable, Equatable {
    var id: String
    var targetID: String
    var title: String
    var subtitle: String
    var coordinate: CLLocationCoordinate2D
    var markerKind = "event"
    var affinityID: String? = nil
    var affinityTitle: String? = nil
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.targetID.utf8.elementsEqual(rhs.targetID.utf8)
            && lhs.title.utf8.elementsEqual(rhs.title.utf8) && lhs.subtitle.utf8.elementsEqual(rhs.subtitle.utf8)
            && lhs.coordinate.latitude == rhs.coordinate.latitude && lhs.coordinate.longitude == rhs.coordinate.longitude
            && lhs.markerKind == rhs.markerKind && lhs.affinityID == rhs.affinityID && lhs.affinityTitle == rhs.affinityTitle
    }
}

/// One floating time card over a full viewport map. Details stay below the
/// existing axis; changing a filter never inserts a second timeline.
struct SpatialTimelineView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.readingReduceMotion) private var reduceMotion
    @Environment(\.workspaceDockedWindowIDs) private var dockedWindows
    @Environment(\.workspaceDockCoordinator) private var dockCoordinator
    @State private var camera: MapCameraPosition = .automatic
    @State private var mapSelection: ReadingMapSelection?
    @State private var observedCamera: ReadingMapCameraSnapshot?
    @State private var selectionCameraCenter: CLLocationCoordinate2D?
    @State private var showingEvents = false
    @State private var inspectedRoute: SpatialRoute?
    @State private var inspectedArea: String?
    @State private var editingRange = false
    @State private var expandedEventID: String?
    @State private var progressList: TimelineEventListInspection?
    @State private var focusedTimelineDate: String?
    @State private var timelineBrowsing = TimelineBrowsingMemory()
    @State private var inspectedObjectID: String?
    @State private var fromText = ""
    @State private var toText = ""
    @State private var rangeError = ""
    @State private var eventQuery = ""
    @State private var eventListHeight: CGFloat?
    @State private var selectorRowsHeight: CGFloat?
    @State private var showsTimeline = true
    @State private var timelineCollapsed = false
    @State private var timelineExpanded = false
    @State private var showsMapSettings = false
    @State private var showsTimelineOptions = false
    @State private var showsPanelPositions = false
    @State private var mapObjectQuery = ""
    @State private var viewport = CGSize(width: 900, height: 650)
    @AppStorage("readingbook.timelinePanelDock") private var dockRaw = FloatingPanelDock.bottomLeading.rawValue
    @AppStorage(ModernMapBasemap.preferenceKey) private var mapBasemap = ModernMapBasemap.street
    @AppStorage(ModernMapLabelDetail.preferenceKey) private var mapLabelDetail = ModernMapLabelDetail.standard
    @State private var measuredPanelSize = CGSize(width: 740, height: 214)
    @State private var measuredEventHeight: CGFloat?
    @State private var personFrame = CGRect.zero
    @State private var dragOrigin: CGPoint?
    @State private var dragCenter: CGPoint?
    @State private var timelineOrigin: CGPoint?
    @State private var timelinePreferredSize: CGSize?
    @State private var timelineResizeStart: CGRect?
    @State private var timelineResizeFrame: CGRect?
    @State private var pointerEpoch = 0
    @State private var memoryScope: String?
    @State private var selectionLayoutToken: UUID?
    @State private var selectionWithoutCamera: String?
    @State private var showsPerson = true
    @State private var showsFootprintSequence = false
    @State private var mapMemorySaveTask: Task<Void, Never>?

    private var temporalMode: Bool { store.temporalAxis != "legacy" }
    private var visibleEvents: [KnowledgeEvent] {
        guard let book = store.componentDataBook else { return [] }
        // A snapshot can traverse all temporal records. Resolve it once, rather
        // than once per event while a reader drags the current-time pointer.
        let snapshots = store.temporalEvents
        let byID = Dictionary(snapshots.map { ($0.object.id, $0) }, uniquingKeysWith: { first, _ in first })
        let scoped = (store.componentUsesCurrentContext ? store.readingContextItems.events : book.events).compactMap { event -> KnowledgeEvent? in
            guard let object = byID[event.id]?.object else { return nil }
            var safe = event; safe.summary = object.summary
            safe.participantIDs = object.references["participants"] ?? []; safe.placeIDs = object.references["places"] ?? []
            return safe
        }
        if !temporalMode { return scoped.filter { event in
            guard let year = event.startYear else { return store.showUndated }
            return Double(event.endYear ?? year) >= store.timeFrom && Double(year) <= store.timeTo
        } }
        return scoped.filter { event in
            guard let item = byID[event.id] else { return false }
            // Use the displayed axis for both the list and dots, including a
            // selected person's associated events. A known source position is
            // still known when the book never supplies a calendar date.
            let start = axisValue(displayExtent(item)), end = axisEnd(displayExtent(item))
            guard let start else { return store.showUndated }
            return (end ?? start) >= store.timeFrom && start <= store.timeTo
        }
    }
    private var axisEvents: [KnowledgeEvent] {
        guard temporalMode else {
            let ids = Set(store.temporalEvents.map(\.object.id))
            return (store.componentUsesCurrentContext ? store.readingContextItems.events : (store.componentDataBook?.events ?? [])).filter { ids.contains($0.id) }
        }
        let eventsByID = Dictionary((store.componentDataBook?.events ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return store.temporalEvents.compactMap { item in
            guard var event = eventsByID[item.object.id], let value = axisValue(displayExtent(item)) else { return nil }
            event.startYear = Int(value); event.endYear = axisEnd(displayExtent(item)).map(Int.init); return event
        }
    }
    private func axisValue(_ extent: TemporalExtent) -> Double? { TemporalAxis(store.temporalAxis).value(extent) }
    private var axisHierarchy: [TimelineHierarchy.Band] {
        guard temporalMode else { return [] }
        let admitted = Set(axisEvents.map(\.id))
        return TimelineHierarchy.bands(store.temporalEvents.filter { admitted.contains($0.object.id) }.map { item in
            .init(id: item.object.id, title: item.object.name, parentID: item.object.references["parentEvent"]?.first,
                start: axisValue(displayExtent(item)), end: axisEnd(displayExtent(item)))
        })
    }
    private func displayExtent(_ event: TemporalEventSnapshot) -> TemporalExtent {
        store.temporalAxis == "narrative-domain:source-order" ? event.sourceExtent ?? event.extent : event.extent
    }
    private func axisEnd(_ extent: TemporalExtent) -> Double? { TemporalAxis(store.temporalAxis).value(extent, end: true) }
    private func axisLabel(_ value: Double) -> String {
        let allowed = store.temporalBoundary.allowedUnitIDs
        let units = (store.componentDataBook?.units ?? []).filter { allowed?.contains($0.id) ?? true }
        return temporalMode ? TemporalAxis(store.temporalAxis).label(value, units: units) : TimelineRangeControl.yearLabel(Int(value))
    }
    private var hasAxisValues: Bool {
        axisEvents.contains { $0.startYear != nil } || store.temporalEvents.contains {
            TemporalAxis(store.temporalAxis).boundaryCoordinate(for: $0.extent) != nil
        }
    }
    private var actionRoutes: [SpatialRoute] {
        guard let book = store.componentDataBook else { return [] }
        let window = temporalMode ? TemporalAxis(store.temporalAxis).window(from: store.timeFrom, to: store.timeTo) : nil
        return (try? SpatialKnowledgeRuntime.routes(in: book, boundary: store.temporalBoundary, within: window,
            actorID: store.selectedTemporalEntityID,
            relevantObjectIDs: store.componentUsesCurrentContext ? Set(visibleEvents.flatMap { [$0.id] + $0.placeIDs + $0.participantIDs }) : nil)) ?? []
    }
    private var mapAreas: [SpatialArea] {
        guard let book = store.componentDataBook,
              book.temporalKnowledge?.eventMetadata.contains(where: { $0.area != nil }) == true else { return [] }
        let window = temporalMode ? TemporalAxis(store.temporalAxis).window(from: store.timeFrom, to: store.timeTo) : nil
        return (try? SpatialKnowledgeRuntime.areas(in: book, boundary: store.temporalBoundary,
            eventIDs: Set(visibleEvents.map(\.id)), within: window)) ?? []
    }

    private var filteredEvents: [KnowledgeEvent] {
        visibleEvents.filter { eventQuery.isEmpty || $0.name.localizedCaseInsensitiveContains(eventQuery) || $0.dateText.localizedCaseInsensitiveContains(eventQuery) || $0.participantIDs.contains(where: { store.objectTitle($0).localizedCaseInsensitiveContains(eventQuery) }) }
    }
    private var expandedEvent: (event: KnowledgeEvent, sources: [ReadingEvidenceDestination])? {
        guard let book = store.componentDataBook, var event = book.events.first(where: { $0.id == expandedEventID }),
              let original = store.book,
              let object = try? TemporalKnowledgeRuntime.object(id: event.id, in: book, boundary: store.temporalBoundary) else { return nil }
        event.summary = object.summary; event.participantIDs = object.references["participants"] ?? []; event.placeIDs = object.references["places"] ?? []
        let ids = Set(object.sourceAnchorIDs)
        let anchors = ((book.temporalKnowledge?.anchors ?? []) + (book.readingExperience?.anchors ?? [])).filter { ids.contains($0.id) }
        let units = Set(event.evidence.map(\.unitID) + anchors.map(\.unitID))
        let order = Dictionary(original.units.filter { units.contains($0.id) }.map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
        let sources = ReadingEvidenceDestination.ordered(evidence: event.evidence, anchors: anchors, unitOrder: order)
        return (event, ReadingEvidenceExcerpt.eventCardSources(sources, matching: event.name, in: original))
    }
    private var admittedEntities: [KnowledgeEntity] {
        guard let book = store.componentDataBook else { return [] }
        let ids = (try? TemporalKnowledgeRuntime.entityIDs(in: book, boundary: store.temporalBoundary)) ?? []
        return book.entities.filter { ids.contains($0.id) }
    }
    private var expandedEventIsVisible: Bool {
        guard let expandedEventID else { return false }
        return visibleEvents.contains { $0.id == expandedEventID }
    }
    private var points: [ReadingMapPoint] {
        guard let book = store.componentDataBook else { return [] }
        let places = Dictionary(uniqueKeysWithValues: book.entities.map { ($0.id, $0) })
        if temporalMode, let id = store.selectedTemporalEntityID {
            return (store.temporalSnapshot(id)?.footprints ?? []).compactMap { presence in
                guard let placeID = presence.placeID, let place = places[placeID], let lat = place.latitude, let lon = place.longitude else { return nil }
                return ReadingMapPoint(id: presence.id, targetID: presence.eventID ?? id, title: store.objectTitle(id), subtitle: presence.action + " · " + place.name, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), markerKind: "person")
            }
        }
        var result: [ReadingMapPoint] = []
        let snapshots = Dictionary(store.temporalEvents.map { ($0.object.id, $0) }, uniquingKeysWith: { first, _ in first })
        let families = SpatialMarkerSeeds.familyRoots(eventIDs: Set(snapshots.keys), parents: Dictionary(snapshots.values.compactMap { snapshot in
            snapshot.metadata?.parentEventID.map { (snapshot.object.id, $0) }
        }, uniquingKeysWith: { first, _ in first }))
        for event in visibleEvents {
            let metadata = snapshots[event.id]?.metadata
            let parentID = families[event.id]
            for id in event.placeIDs {
                if let place = places[id], let lat = place.latitude, let lon = place.longitude {
                    result.append(ReadingMapPoint(id: "\(event.id)|\(place.id)", targetID: event.id, title: event.name, subtitle: "\(event.dateText) · \(place.name)", coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), markerKind: metadata?.kind ?? "event", affinityID: parentID, affinityTitle: parentID.flatMap { snapshots[$0]?.object.name }))
                }
            }
        }
        if book.events.isEmpty {
            let admitted = Set(admittedEntities.map(\.id))
            result = (store.componentUsesCurrentContext ? store.readingContextItems.entities : book.entities).filter { admitted.contains($0.id) }.compactMap { place in
                guard let lat = place.latitude, let lon = place.longitude else { return nil }
                return ReadingMapPoint(id: place.id, targetID: place.id, title: place.name, subtitle: place.locationNote ?? "书中地点", coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), markerKind: "place")
            }
        }
        return result
    }
    /// A selected place is a canonical location. A person's location needs an
    /// independent presence in the current clock; event participation alone is
    /// never used as a substitute. These pins are view state, not new facts.
    private var displayPoints: [ReadingMapPoint] {
        let base = points
        guard let id = store.selectedObjectID, !base.contains(where: { $0.targetID == id }),
              let entity = admittedEntities.first(where: { $0.id == id }) else { return base }
        if let lat = entity.latitude, let lon = entity.longitude, lat.isFinite, lon.isFinite {
            return base + [.init(id: "selected-place:" + id, targetID: id, title: entity.name,
                subtitle: entity.locationNote ?? "书中地点", coordinate: .init(latitude: lat, longitude: lon), markerKind: "place")]
        }
        guard temporalMode, let snapshot = store.temporalSnapshot(id), let book = store.componentDataBook else { return base }
        let places = Dictionary(book.entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let current = snapshot.presences.compactMap { presence -> ReadingMapPoint? in
            guard let placeID = presence.placeID, let place = places[placeID], let lat = place.latitude, let lon = place.longitude,
                  lat.isFinite, lon.isFinite else { return nil }
            return .init(id: presence.id, targetID: id, title: entity.name,
                subtitle: presence.action + " · " + place.name, coordinate: .init(latitude: lat, longitude: lon), markerKind: "person")
        }
        let selectedByPresence = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let existing = Set(base.map(\.id))
        return base.map { selectedByPresence[$0.id] ?? $0 } + current.filter { !existing.contains($0.id) }
    }
    private var timelineRecords: [TimelineEventLayout.Record] {
        let axis = TemporalAxis(store.temporalAxis)
        let metadata=Dictionary(store.temporalEvents.compactMap { item in item.metadata.map { (item.object.id,$0) } },uniquingKeysWith:{first,_ in first})
        return axisEvents.map { event in
            .init(id: event.id, title: event.name, value: event.startYear.map(Double.init),
                endValue: axis.narrativeDomain == "source-order" || axis.calendar != nil ? event.endYear.map(Double.init) : nil,
                parentID: metadata[event.id]?.parentEventID, phaseOrder: metadata[event.id]?.phaseOrder)
        }
    }
    private func recordedTime(_ id: String) -> String? {
        let sourceText = store.temporalEvents.first { $0.object.id == id }?.extent.sourceText
        return sourceText.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
    private func calendarStageEvidence(_ events: [TemporalEventSnapshot], inferenceOnly: Bool = false) -> [String: [ReadingEvidenceDestination]] {
        guard let book = store.componentDataBook else { return [:] }
        let unitOrder = Dictionary(book.units.map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
        let sources = (book.readingExperience?.anchors ?? []) + (book.temporalKnowledge?.anchors ?? [])
        let anchors = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Dictionary(events.map { event in
            let ids = inferenceOnly ? event.metadata?.dateSourceAnchorIDs ?? event.object.sourceAnchorIDs : event.object.sourceAnchorIDs
            return (event.object.id, ReadingEvidenceDestination.ordered(evidence: inferenceOnly ? [] : event.object.evidence,
                anchors: ids.compactMap { anchors[$0] }, unitOrder: unitOrder))
        }, uniquingKeysWith: { first, _ in first })
    }
    private func timelineDates(_ events: [TemporalEventSnapshot], evidence: [String: [ReadingEvidenceDestination]]) -> [String: TimelineDateEvidence] {
        let datesWithPremises = events.filter { $0.extent.isInferredDate || $0.extent.precision == .monthDay }
        let sources = datesWithPremises.isEmpty ? [:] : calendarStageEvidence(datesWithPremises, inferenceOnly: true)
        let missing = datesWithPremises.filter { evidence[$0.object.id] == nil }
        let eventSources = missing.isEmpty ? evidence : evidence.merging(calendarStageEvidence(missing)) { known, _ in known }
        return Dictionary(events.compactMap { event in
            TimelineDateEvidence(id: event.object.id, title: event.object.name, extent: event.extent,
                sources: sources[event.object.id] ?? [], eventSources: eventSources[event.object.id] ?? [], eventEvidence: event.object.evidence)
                .map { ($0.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }
    private var recordBounds: ClosedRange<Double>? {
        let values: [Double]
        if temporalMode {
            let axis = TemporalAxis(store.temporalAxis)
            values = store.availableTemporalExtents.flatMap {
                [axisValue($0), axisEnd($0), axis.boundaryCoordinate(for: $0)].compactMap { $0 }
            }.filter(\.isFinite)
        } else { values=axisEvents.flatMap{[$0.startYear,$0.endYear].compactMap{$0}.map(Double.init)} }
        guard let first=values.min(),let last=values.max() else{return nil}
        return first...last
    }
    private var bounds: ClosedRange<Double> {
        guard let range=recordBounds else{return temporalMode ? 0...1 : -5000...3000}
        let axis = TemporalAxis(store.temporalAxis)
        // Source positions already have visual end insets. Padding by a unit
        // creates ticks outside the admitted pages, exposing internal indices.
        if axis.hasMonthFields || axis.narrativeDomain == "source-order" {return range}
        let padding=temporalMode ? 1.0:5.0
        return (range.lowerBound-padding)...(range.upperBound+padding)
    }
    private var footprintSequence: [CLLocationCoordinate2D] {
        guard showsFootprintSequence, temporalMode, let book = store.componentDataBook, let id = store.selectedTemporalEntityID,
              let snapshot = try? TemporalKnowledgeRuntime.entitySnapshot(entityID: id, in: book, boundary: store.temporalBoundary) else { return [] }
        let candidates = snapshot.footprints.filter { item in
            guard let value = axisValue(item.extent) else { return false }
            return item.extent.uncertainty == .exact && item.extent.kind == .point && value >= store.timeFrom && value <= min(store.timeCursor, store.timeTo)
        }
        // The visible axis is year/narrative precision. Tied or uncertain times
        // do not establish an order, so never invent a segment between them.
        let grouped = Dictionary(grouping: candidates, by: { axisValue($0.extent) ?? 0 })
        let ordered = candidates.filter { grouped[axisValue($0.extent) ?? 0]?.count == 1 }
            .sorted { (axisValue($0.extent) ?? 0) < (axisValue($1.extent) ?? 0) }
        guard !ordered.isEmpty else { return [] }
        let entitiesByID = Dictionary(book.entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ordered.compactMap { item in
            guard let id = item.placeID, let place = entitiesByID[id], let lat = place.latitude, let lon = place.longitude else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }
    // Keep distinct upper-corner targets even while reserving MapKit's controls.
    private var topReserve: CGFloat { 96 }
    private var workingViewport: CGSize { CGSize(width: viewport.width, height: max(0, viewport.height - topReserve)) }
    private var panelWidth: CGFloat { min(timelineCollapsed ? 480 : (timelineResizeFrame?.width ?? timelinePreferredSize?.width ?? 740), max(0, viewport.width - 48)) }
    private let timelineHeaderHeight = TimelinePanelMetrics.headerHeight
    private var detailHeight: CGFloat { PanelContentSizing.height(natural: measuredEventHeight, fallback: 150, minimum: 80, maximum: max(80, min(360, viewport.height * 0.45))) }
    private var dock: FloatingPanelDock { FloatingPanelDock(rawValue: dockRaw) ?? .bottomLeading }
    private var maximumTimelineHeight: CGFloat {
        max(timelineHeaderHeight, workingViewport.height - 48)
    }
    private var panelSize: CGSize {
        let height = max(timelineHeaderHeight, timelineResizeFrame?.height ?? timelinePreferredSize?.height ?? measuredPanelSize.height)
        let limit = timelineExpanded || timelinePreferredSize != nil || timelineResizeFrame != nil ? maximumTimelineHeight : min(maximumTimelineHeight, timelineHeaderHeight + TimelinePanelMetrics.compactContentHeight)
        return CGSize(width: panelWidth, height: PanelContentSizing.height(natural: timelineCollapsed ? timelineHeaderHeight : height, fallback: timelineHeaderHeight, maximum: limit))
    }
    private func dockFrame(_ position: FloatingPanelDock) -> CGRect {
        let frame = FloatingPanelGeometry.frame(at: position, viewport: workingViewport, panel: panelSize, margin: 24).offsetBy(dx: 0, dy: topReserve)
        return frame
    }
    private func clampedPanelCenter(_ center: CGPoint) -> CGPoint {
        let local = FloatingPanelGeometry.clampedCenter(CGPoint(x: center.x, y: center.y - topReserve), viewport: workingViewport, panel: panelSize, margin: 24)
        return CGPoint(x: local.x, y: local.y + topReserve)
    }
    private var panelFrame: CGRect {
        if let timelineResizeFrame { return timelineResizeFrame }
        if let dragCenter {
            let center = clampedPanelCenter(dragCenter)
            return CGRect(x: center.x - panelSize.width / 2, y: center.y - panelSize.height / 2, width: panelSize.width, height: panelSize.height)
        }
        if let timelineOrigin {
            let center = clampedPanelCenter(CGPoint(x: timelineOrigin.x + panelSize.width / 2, y: timelineOrigin.y + panelSize.height / 2))
            return CGRect(x: center.x - panelSize.width / 2, y: center.y - panelSize.height / 2, width: panelSize.width, height: panelSize.height)
        }
        return dockFrame(dock)
    }
    private var timelineRestoreFrame: CGRect { CGRect(x: max(24, viewport.width / 2 - 122), y: max(topReserve + 12, viewport.height - 76), width: 244, height: 52) }
    private var settledTimelineFrame: CGRect {
        guard showsTimeline else { return timelineRestoreFrame }
        if let dragOrigin {
            return CGRect(x: dragOrigin.x - panelSize.width / 2, y: dragOrigin.y - panelSize.height / 2, width: panelSize.width, height: panelSize.height)
        }
        return panelFrame
    }
    private var mapControlsFrame: CGRect { CGRect(x: max(0, viewport.width - 70), y: 88, width: 56, height: 150) }
    private func chromeFrames(in geometry: GeometryProxy) -> [String: CGRect] {
        let origin = geometry.frame(in: .global).origin
        var frames = ["map-controls": mapControlsFrame.offsetBy(dx: origin.x, dy: origin.y)]
        if !dockedWindows.contains("map.timeline") { frames["map-timeline"] = settledTimelineFrame.offsetBy(dx: origin.x, dy: origin.y) }
        if store.selectedTemporalEntityID != nil, !personFrame.isEmpty {
            frames["map-person"] = personFrame.offsetBy(dx: origin.x, dy: origin.y)
        }
        return frames
    }

    private var mapWorkspace: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                bookMap
                if let id = store.selectedTemporalEntityID {
                    ReaderFloatingPanel(title: store.objectTitle(id), icon: "person.crop.rectangle", width: 340, height: 490,
                        isPresented: $showsPerson, viewport: geometry.size, memoryIDOverride: "map.person", bottomReserve: 24,
                        avoidRects: [settledTimelineFrame, mapControlsFrame], restoreNearTop: true, resizable: true,
                        onFrameChange: { frame in if personFrame != frame { personFrame = frame } }) {
                        TemporalPersonContents(entityID: id)
                    }
                }
                if showsTimeline {
                timelineCard.frame(width: panelWidth, height: panelSize.height, alignment: .top)
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                    .overlay { if !timelineCollapsed {
                        FloatingPanelResizeHandles(title: "时间轴", epoch: pointerEpoch,
                            begin: { timelineResizeStart = panelFrame }, resize: resizePanel, cancel: cancelPanelDrag)
                    } }
                    .workspaceFloatingWindow("map.timeline", size: CGSize(width: panelWidth, height: panelSize.height), title: "时间与地图", icon: "clock")
                    .position(x: panelFrame.midX, y: panelFrame.midY)
                    .transition(.opacity)
                } else {
                    ReadingDockSurface {
                        Button { restoreTimeline() } label: { Label("时间轴", systemImage: "clock").frame(minHeight: 44) }
                            .buttonStyle(ReadingToolbarButtonStyle()).help("显示时间轴与事件")
                        DockDivider()
                        DockIconButton(title: "显示全部地图标记", icon: "arrow.up.left.and.arrow.down.right") { camera = .automatic }
                    }.frame(width: timelineRestoreFrame.width, height: timelineRestoreFrame.height)
                        .workspaceFloatingWindow("map.timeline.restore", size: timelineRestoreFrame.size)
                        .position(x: timelineRestoreFrame.midX, y: timelineRestoreFrame.midY).transition(.opacity)
                }
            }
            // Only settled rectangles are shared. Dragging the time card does
            // not make the person card or the global progress follow each frame.
            .preference(key: WorkspaceChromeBoundsPreference.self, value: chromeFrames(in: geometry))
            .onAppear {
                viewport = geometry.size
                if geometry.size.width < 900 || geometry.size.height < 700 { timelineCollapsed = true }
            }
            .onChange(of: geometry.size) { old, next in
                cancelPanelDrag(); viewport = next
                if (old.width >= 900 && next.width < 900) || (old.height >= 700 && next.height < 700) {
                    withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { timelineCollapsed = true }
                }
            }
        }
    }

    private var observedWorkspace: some View {
        mapWorkspace.onAppear {
            if FloatingPanelDock(rawValue: dockRaw) == nil { dockRaw = FloatingPanelDock.bottomLeading.rawValue }
            normalizeRange()
            restoreMapMemory()
            chooseAvailableAxisIfNeeded()
            if let id = store.selectedObjectID, store.componentDataBook?.events.contains(where: { $0.id == id }) == true { expandedEventID = id }
            if let position = store.takeSpatialEvidencePosition() {
                if let browsing = position.browsing { timelineBrowsing = browsing }
                switch position.card {
                case .route(let id): inspectedRoute = actionRoutes.first { $0.id == id }
                case .area(let id): if mapAreas.contains(where: { $0.id == id }) { inspectedArea = id }
                case .event(let id):
                    if store.componentDataBook?.events.contains(where: { $0.id == id }) == true {
                        store.selectedObjectID = id
                        expand(id)
                    }
                case .timeline: break
                }
            }
        }
        .onDisappear { selectionLayoutToken = nil; saveMapPanelMemory(); cancelPanelDrag() }
        .onChange(of: store.workspaceMemoryRevision) { _, _ in restoreMapMemory() }
        .onChange(of: store.componentDataScopeID) { _, _ in timelineBrowsing = .init() }
        .onChange(of: store.workspaceMemoryKey) { _, _ in timelineBrowsing = .init() }
        .onChange(of: showsTimeline) { _, _ in saveMapPanelMemory() }
        .onChange(of: timelineCollapsed) { _, _ in saveMapPanelMemory() }
        .onChange(of: store.timeFrom) { _, _ in clampCursor(); scheduleMapPanelMemory() }
        .onChange(of: store.timeTo) { _, _ in clampCursor(); scheduleMapPanelMemory() }
        .onChange(of: store.timeCursor) { _, _ in scheduleMapPanelMemory() }
        .onChange(of: store.temporalAxis) { _, _ in saveMapPanelMemory() }
        .onChange(of: store.selectedTemporalEntityID) { _, id in if id != nil { showsPerson = true }; saveMapPanelMemory() }
        .onChange(of: store.showUndated) { _, _ in saveMapPanelMemory() }
    }

    var body: some View {
        observedWorkspace
        .onChange(of: store.workspaceAICommand, initial: true) { _, command in handleViewCommand(command) }
        .onExitCommand { cancelPanelDrag() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ReadingBookCaptureWorkspaceMemory"))) { _ in saveMapPanelMemory() }
        .onChange(of: measuredPanelSize) { _, _ in
            // Only settle a newly selected event's expanding detail card.
            // Resizing or moving chrome after manual navigation preserves the map.
            if selectionLayoutToken != nil, !camera.positionedByUser, let id = store.selectedObjectID { locate(id) }
        }
        .onChange(of: dockRaw) { _, _ in saveMapPanelMemory() }
        .popover(isPresented: Binding(get: { inspectedObjectID != nil }, set: { if !$0 { inspectedObjectID = nil } })) {
            if let id = inspectedObjectID { ObjectInspector(id: id, onClose: { inspectedObjectID = nil }).environmentObject(store).frame(width: 330).readingFittedHeight(minimum: 220, maximum: 500) }
        }
        .onChange(of: mapScope) { _, _ in
            observedCamera = nil; selectionLayoutToken = nil; selectionCameraCenter = nil; selectionWithoutCamera = nil
        }
        .onChange(of: store.selectedObjectID) { _, id in
            let suppressCamera = id != nil && id == selectionWithoutCamera
            selectionWithoutCamera = nil
            if !suppressCamera { handleObjectSelection(id) }
        }
        .onChange(of: store.selectedUnitID) { _, _ in
            if let id = store.selectedTemporalEntityID, !admittedEntities.contains(where: { $0.id == id }) { store.selectedTemporalEntityID = nil }
        }
        .onChange(of: store.bookID) { _, _ in
            cancelPanelDrag()
            selectionLayoutToken = nil
            normalizeRange(); chooseAvailableAxisIfNeeded(); showingEvents = false; progressList = nil; editingRange = false; eventQuery = ""; expandedEventID = nil; inspectedObjectID = nil; camera = .automatic; showsTimeline = true; timelineCollapsed = false
        }
        .onChange(of: showsTimeline) { _, shows in if !shows { progressList = nil } }
        .onChange(of: timelineCollapsed) { _, collapsed in if collapsed { progressList = nil } }
        .onChange(of: store.temporalAxis) { _, _ in progressList = nil }
        .onChange(of: store.componentDataBook?.events.map(\.id) ?? []) { _, ids in
            if let id = expandedEventID, !ids.contains(id) { expandedEventID = nil }
            chooseAvailableAxisIfNeeded()
        }
        .onChange(of: store.availableTemporalAxes) { _, _ in
            // The same saved event IDs can become readable when the source
            // boundary changes. Observe that capability as well as the IDs.
            chooseAvailableAxisIfNeeded()
        }
        .onChange(of: bounds) { previous, _ in
            if store.timeFrom == previous.lowerBound, store.timeTo == previous.upperBound { fitTime() }
            else { normalizeRange() }
        }
    }

    private func handleObjectSelection(_ selectedID: String?) {
        guard let id = selectedID else { return }
        if store.componentDataBook?.events.contains(where: { $0.id == id }) == true {
            expand(id)
        } else if let entity = admittedEntities.first(where: { $0.id == id }),
                  entity.latitude == nil, entity.longitude == nil {
            store.selectedTemporalEntityID = id
            showsPerson = true
            if store.temporalAxis == "legacy" {
                if let axis = store.availableTemporalAxes.first { selectAxis(axis) }
                else if store.hasNarrativeTime { selectAxis("narrative") }
            }
        }
        locateSelection(id)
    }

    private var mapScope: ReadingMapScope {
        ReadingMapScope(root: store.libraryRootURL, key: store.workspaceMemoryKey)
    }
    private var bookMap: some View {
        let expectedKey = store.workspaceMemoryKey
        let expectedRoot = store.libraryRootURL
        let points = displayPoints, routes = actionRoutes, areas = mapAreas
        let workbench = mapWorkbench(points: points, routes: routes, areas: areas)
        return ReadingMapRenderer(points: points, routes: routes, areas: areas, sequence: footprintSequence,
                                  selectedID: store.selectedObjectID, scope: mapScope,
                                  cameraValue: camera, camera: $camera, selection: $mapSelection, inspectedRoute: $inspectedRoute, inspectedArea: $inspectedArea,
                                  basemapValue: mapBasemap, basemap: $mapBasemap,
                                  labelDetailValue: mapLabelDetail, labelDetail: $mapLabelDetail, controlsTopReserve: topReserve,
                                  followEvidence: { source, areaID in
                                      openMapEvidence(source, from: .area(areaID))
                                  })
        .equatable()
        .onChange(of: workbench, initial: true) { _, value in
            if value?.contextID == store.readingVisibilityContextID { store.renderedMapWorkbench = value }
        }
        .onDisappear {
            if store.renderedMapWorkbench?.contextID == workbench?.contextID { store.renderedMapWorkbench = nil }
        }
        .popover(item: $inspectedRoute) { route in
            SpatialRouteDetails(route: route, openSource: { openMapEvidence($0, from: .route(route.id)) })
        }
        .onChange(of: mapSelection) { _, value in
            guard let value, value.scope == mapScope else { return }
            selectEvent(value.targetID)
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            let region = context.region
            let viewpoint = context.camera
            let saved = WorkspaceMapMemory(latitude: region.center.latitude, longitude: region.center.longitude,
                latitudeDelta: region.span.latitudeDelta, longitudeDelta: region.span.longitudeDelta,
                camera: WorkspaceMapCameraMemory(latitude: viewpoint.centerCoordinate.latitude, longitude: viewpoint.centerCoordinate.longitude,
                    distance: viewpoint.distance, heading: viewpoint.heading, pitch: viewpoint.pitch))
            guard mapScope == ReadingMapScope(root: expectedRoot, key: expectedKey), saved.isValid else { return }
            let actual = ReadingMapCameraSnapshot(context.camera)
            if observedCamera?.matches(actual) != true {
                observedCamera = actual
                // A native macOS pan can leave the position binding at its last
                // explicit region. Adopt actual geometry once, so locating the
                // same marker again sends a different position to MapKit.
                if !camera.positionedByUser, camera.region != nil || camera.camera != nil || camera.rect != nil {
                    camera = .camera(context.camera)
                }
                // Do not let the delayed panel-layout adjustment undo a pan.
                if let center = selectionCameraCenter, !actual.matchesCenter(center) {
                    selectionLayoutToken = nil; selectionCameraCenter = nil
                }
            }
            guard memoryScope == expectedKey else { return }
            store.updateWorkspaceMemory({ $0.map = saved }, expectedKey: expectedKey)
        }
    }
    private func openMapEvidence(_ source: ReadingEvidenceDestination, from card: SpatialEvidenceCard) {
        saveMapPanelMemory()
        store.followReadingEvidence(source, from: card, browsing: timelineBrowsing)
    }
    private func openTimelineEvidence(_ source: ReadingEvidenceDestination) { openMapEvidence(source, from: .timeline) }

    private func mapWorkbench(points: [ReadingMapPoint], routes: [SpatialRoute], areas: [SpatialArea]) -> RenderedMapWorkbench? {
        guard store.readingCompanionVisible || store.isQueryBusy, let book = store.book else { return nil }
        let kind = store.enabledViews.first { $0.id == store.route }?.kind ?? ComponentKind(rawValue: store.route)
        guard kind == .map || kind == .timeline else { return nil }
        var panels: [ReadingWorkbenchContents.Part] = [
            .init(id: "map", title: "地图", primitive: .map,
                  records: points.map { .object($0.targetID) } + routes.map { .route($0.relationID, $0.timeMatch, versionID: $0.id) }
                    + areas.map { .area($0.eventID, $0.timeMatch) })
        ]
        if showsTimeline && !timelineCollapsed && !dockedWindows.contains("map.timeline") {
            let axis = store.temporalAxis, ids = axisEvents.map(\.id)
            let openList = showingEvents
                ? TimelineEventListInspection.Panel.all.readback(sections: [], allEventIDs: filteredEvents.map(\.id), label: axisLabel)
                : progressList?.panel.readback(sections: TimelineEventLayout.sections(timelineRecords, on: TemporalAxis(axis)),
                                                allEventIDs: ids, label: axisLabel)
            panels.append(.init(id: "map.timeline", title: "时间轴", primitive: .timeline, records: ids.map { .object($0) },
                timelineFocus: .init(axis: hasAxisValues ? axis : nil,
                                     selectedEventIDs: ids.filter { $0 == store.selectedObjectID }, openList: openList)))
            if let (event, sources) = expandedEvent {
                let visible = expandedEventIsVisible
                panels.append(.init(id: "event", title: "事件详情", primitive: .objectDetail,
                    records: visible ? [.object(event.id)] : [],
                    openEventCard: .init(eventID: event.id, sources: visible ? sources : [], outsideTimeFilter: !visible)))
            }
        }
        if showingEvents {
            panels.append(.init(id: "events", title: "事件清单", primitive: .objectList, records: filteredEvents.map { .object($0.id) }))
        }
        if let id = inspectedRoute?.id, let route = routes.first(where: { $0.id == id }) {
            panels.append(.init(id: "action", title: "行动与原文依据", primitive: .objectDetail,
                records: [.route(route.relationID, route.timeMatch, versionID: route.id)] + route.evidence.map { .source($0) },
                openMapCard: .route(relationID: route.relationID, versionID: route.id)))
        }
        if let id = inspectedArea, let area = areas.first(where: { $0.id == id }) {
            panels.append(.init(id: "area", title: "范围和出处", primitive: .objectDetail,
                records: [.area(area.eventID, area.timeMatch)] + area.evidence.map { .source($0) },
                openMapCard: .area(eventID: area.eventID)))
        }
        if showsPerson, !dockedWindows.contains("panel.map.person"), let id = store.selectedTemporalEntityID {
            panels.append(.init(id: "person", title: "人物位置", primitive: .objectDetail, records: [.object(id)]))
        }
        let navigable = store.temporalEvents.compactMap { $0.sourceExtent == nil ? nil : $0.object.id }
        return .init(contextID: store.readingVisibilityContextID,
                     contents: .init(bookID: book.id, sourceHash: book.sourceHash, rendererID: store.route, parts: panels,
                                     navigableEventIDs: navigable, timelineDateEventIDs: navigable, observesReadingFocus: true,
                                     mostRecentArrow: inspectedRoute.flatMap { current in
                                         routes.contains { $0.id == current.id } ? .mapRoute(partID: "map", versionID: current.id) : nil
                                     }))
    }
    private func restoreMapMemory() {
        observedCamera = nil; selectionCameraCenter = nil
        selectionLayoutToken = nil
        focusedTimelineDate = nil
        memoryScope = store.workspaceMemoryKey
        let saved = store.workspaceMemory
        if let map = saved.map, map.isValid {
            if let viewpoint = map.camera, viewpoint.isValid {
                camera = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: viewpoint.latitude, longitude: viewpoint.longitude),
                    distance: viewpoint.distance, heading: viewpoint.heading, pitch: viewpoint.pitch))
            } else {
                // Existing libraries acquire an exact viewpoint after their
                // first settled display. Their saved span remains compatible.
                camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: map.latitude, longitude: map.longitude), span: MKCoordinateSpan(latitudeDelta: map.latitudeDelta, longitudeDelta: map.longitudeDelta)))
            }
        } else { camera = .automatic }
        let panel = saved.panels["map.timeline"]
        timelinePreferredSize = panel?.size.flatMap { $0.isValid ? CGSize(width: $0.width, height: $0.height) : nil }
        timelineOrigin = panel?.origin.flatMap { $0.isValid ? CGPoint(x: $0.x, y: $0.y) : nil }
        showsTimeline = panel?.isPresented ?? true; timelineCollapsed = panel?.collapsed ?? (viewport.width < 900 || viewport.height < 700)
        dockRaw = saved.timelineDock.flatMap { FloatingPanelDock(rawValue: $0)?.rawValue } ?? FloatingPanelDock.bottomLeading.rawValue
        store.temporalAxis = TemporalAxis(saved.temporalAxis ?? "legacy").id
        store.timeCursor = saved.timeCursor ?? store.timeFrom
        store.selectedTemporalEntityID = saved.temporalEntityID.flatMap { id in store.componentDataBook?.entities.contains(where: { $0.id == id }) == true ? id : nil }
    }
    private func saveMapPanelMemory() {
        mapMemorySaveTask?.cancel(); mapMemorySaveTask = nil
        guard let memoryScope else { return }
        store.updateWorkspaceMemory({ memory in
            memory.panels["map.timeline"] = WorkspacePanelMemory(origin: timelineOrigin.map { WorkspacePoint(x: $0.x, y: $0.y) }, isPresented: showsTimeline, collapsed: timelineCollapsed, size: timelinePreferredSize.map { WorkspaceSize(width: $0.width, height: $0.height) })
            memory.timelineDock = dockRaw; memory.timeFrom = store.timeFrom; memory.timeTo = store.timeTo; memory.showUndated = store.showUndated
            memory.temporalAxis = store.temporalAxis; memory.timeCursor = store.timeCursor; memory.temporalEntityID = store.selectedTemporalEntityID
        }, expectedKey: memoryScope)
    }

    private func clampCursor() {
        let next = min(store.timeTo, max(store.timeFrom, store.timeCursor))
        if next != store.timeCursor { store.timeCursor = next }
    }
    private func scheduleMapPanelMemory() {
        mapMemorySaveTask?.cancel()
        let expectedKey = store.workspaceMemoryKey
        mapMemorySaveTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
            guard !Task.isCancelled, expectedKey == store.workspaceMemoryKey, memoryScope == expectedKey else { return }
            saveMapPanelMemory()
        }
    }
    @ViewBuilder private var timelineCard: some View {
        if timelineCollapsed {
            timelineHeader.frame(width: panelWidth).readingGlass(radius: TimelinePanelMetrics.radius, prominent: true)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                // Keep dismissal in the draggable title, outside the body scroll.
                timelineHeader
                Divider().opacity(0.4)
                if hasAxisValues {
                    timelineContents.padding(.horizontal, 16).padding(.bottom, 12)
                } else {
                    ScrollView { timelineContents }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                            if timelinePreferredSize == nil { withAnimation(ReadingPanelMotion.sizing(reduce: reduceMotion)) { measuredPanelSize.height = timelineHeaderHeight + 76 } }
                        }
                }

            }.readingGlass(radius: TimelinePanelMetrics.radius, prominent: true)
        }
    }
    @ViewBuilder private var timelineContents: some View {
        if !hasAxisValues { TimelineNoRecords(hasEvents: !store.temporalEvents.isEmpty) }
        else {
                let sections = TimelineEventLayout.sections(timelineRecords, on: TemporalAxis(store.temporalAxis))
                let calendarStages = TemporalAxis(store.temporalAxis).calendar != nil
                let records = store.temporalEvents
                let evidencePages = timelineEvidencePageLabels(records.map { ($0.object.id, $0.sourceExtent) },
                    units: store.componentDataBook?.units ?? [], includesSinglePages: calendarStages)
                let evidence = calendarStages ? calendarStageEvidence(records) : [:]
                let dateEvidence = timelineDates(records, evidence: evidence)
                TimelineRangeControl(lower: Binding(get: { store.timeFrom }, set: { store.timeFrom = TemporalAxis(store.temporalAxis).snapped($0, among: store.availableTemporalExtents) }),
                                   upper: Binding(get: { store.timeTo }, set: { store.timeTo = TemporalAxis(store.temporalAxis).snapped($0, among: store.availableTemporalExtents) }),
                                   storedViewport: timelineBrowsing.binding(part: "map.timeline", axis: store.temporalAxis), bounds: bounds,
                                   events: axisEvents, selectedID: store.selectedObjectID, select: selectEvent,
                                   cursor: temporalMode ? Binding(get: { store.timeCursor }, set: { store.timeCursor = TemporalAxis(store.temporalAxis).snapped($0, among: store.availableTemporalExtents) }) : nil,
                                   label: axisLabel, usesRecordedDateTicks: TemporalAxis(store.temporalAxis).hasMonthFields,
                                   monthSpacing: TemporalAxis(store.temporalAxis).monthSpacing(for: store.availableTemporalExtents,
                                       including: [store.timeFrom, store.timeTo, store.timeCursor]), hierarchy: axisHierarchy,
                                   dateEvidence: calendarStages ? dateEvidence : dateEvidence.filter { $0.value.yearUnrecorded },
                                   summary: temporalMode ? TemporalAxis(store.temporalAxis).rangeLabel(from: store.timeFrom, to: store.timeTo,
                                       units: store.componentDataBook?.units ?? []) : "\(axisLabel(store.timeFrom)) — \(axisLabel(store.timeTo))",
                                   eventCount: visibleEvents.count, showEvents: { showingEvents = true },
                                   editRange: openRangeEditor, followObject: { mapObjectQuery = ""; showsMapSettings = true },
                                   annotationSourceUnit: { id in store.componentDataBook?.units.first { $0.id == id } },
                                   openAnnotationSource: openTimelineEvidence,
                                   panelHeight: max(0, panelSize.height - timelineHeaderHeight - 12),
                                   leadingContent: AnyView(VStack(alignment: .leading, spacing: 6) {
                                     if !sections.isEmpty {
                                       TimelineProgressOverview(sections: sections,
                                       selectedIDs: Set([store.selectedObjectID].compactMap { $0 }), label: axisLabel,
                                       recordedTime: recordedTime, evidencePageLabels: evidencePages, usesCalendarStages: calendarStages,
                                       evidence: evidence, dateEvidence: dateEvidence, sourceUnit: { id in store.componentDataBook?.units.first { $0.id == id } },
                                       openSource: openTimelineEvidence,
                                       eventListInspection: $progressList, select: selectEvent)
                                     }
                                     TimelineInferenceRanges(dates: records.compactMap { dateEvidence[$0.object.id] },
                                       axis: TemporalAxis(store.temporalAxis), sourceUnit: { id in store.componentDataBook?.units.first { $0.id == id } },
                                       openSource: openTimelineEvidence, focusedDate: $focusedTimelineDate)
                                   }),
                                   trailingContent: AnyView(timelineTrailing),
                                   naturalHeightChanged: { height in
                                       let next = CGSize(width: panelWidth, height: height + timelineHeaderHeight + 12)
                                       if next.height > 0, abs(next.height - measuredPanelSize.height) > 0.5 {
                                           withAnimation(dragOrigin == nil && timelineResizeStart == nil ? ReadingPanelMotion.sizing(reduce: reduceMotion) : nil) { measuredPanelSize = next }
                                       }
                                   })
                .popover(isPresented: $showingEvents) { eventList }
                .popover(isPresented: $editingRange) { rangeEditor }
                .popover(isPresented: $showsMapSettings) { personSelector }
                .id((store.bookID ?? "") + store.temporalAxis)
        }
    }
    @ViewBuilder private var timelineTrailing: some View {
            if let (event, sources) = expandedEvent {
                Divider().opacity(0.5)
                // Keep this region's height stable when filtering the selected
                // event out, so a held endpoint never shifts under the pointer.
                eventDetails(event, sources: sources).frame(height: detailHeight)
                    .readingPanelSizing("map.timeline-event") { value in
                        withAnimation(ReadingPanelMotion.sizing(reduce: reduceMotion)) { measuredEventHeight = value }
                    }.transition(.opacity)
            } else if hasAxisValues && points.isEmpty {
                Text(visibleEvents.isEmpty ? "当前范围没有事件；可调整端点或取消时间筛选。" : "暂无可定位坐标，事件详情仍可从清单阅读。")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(height: 18, alignment: .leading)
                    .padding(.horizontal, 7).padding(.bottom, 3)
            }
    }

    private var timelineHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                TimelinePanelTitle(title: "时间与地图", subtitle: timelineCollapsed ? (hasAxisValues ? "\(axisLabel(store.timeFrom)) — \(axisLabel(store.timeTo))" : "当前范围暂无时间事件") : nil)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                .overlay {
                    FloatingPanelPointerInput(epoch: pointerEpoch, docksWindow: true, begin: beginPanelDrag, drag: dragPanel, cancel: cancelPanelDrag)
                        .accessibilityHidden(true)
                }
                .help("拖动此处移动时间卡片；松手后保留位置，Esc 取消；可从选项菜单重新停靠。")
                .accessibilityLabel("时间与地图，可在选项菜单更改停靠位置")
            if !timelineCollapsed, expandedEventIsVisible, let detail = expandedEvent {
                if detail.sources.count > 1 {
                    TimelineEvidenceLinks(destinations: detail.sources, sourceUnit: { id in
                        store.book?.units.first { $0.id == id }
                    }, identifier: "map-event-source", usesMenu: true) {
                        openMapEvidence($0, from: .event(detail.event.id))
                    }.fixedSize()
                } else if let source = detail.sources.first {
                    Button { openMapEvidence(source, from: .event(detail.event.id)) } label: { Label("原句", systemImage: "book") }
                        .buttonStyle(ReadingToolbarButtonStyle()).foregroundStyle(Palette.accent)
                        .help("回到这条事件的原文依据").accessibilityLabel("回到原句")
                        .accessibilityIdentifier("map-event-source")
                }
            }
            if !timelineCollapsed && (!store.availableTemporalAxes.isEmpty || hasAxisValues) {
                Picker("时间轴", selection: Binding(get: { store.temporalAxis }, set: selectAxis)) {
                    Text("原书纪年").tag("legacy")
                    ForEach(store.availableTemporalAxes, id: \.self) { axis in Text(TemporalAxis(axis).title).tag(axis) }
                }.labelsHidden().pickerStyle(.menu).fixedSize().frame(minHeight: 36)
                    .accessibilityIdentifier("timeline-axis-mode")
                    .help("切换已保存的时间体系；原书纪年只保留原标签，不表示历法已统一。")
            }
            if !timelineCollapsed && !hasAxisValues && !store.temporalEvents.isEmpty {
                Button { showingEvents = true } label: { Image(systemName: "magnifyingglass").frame(width: 36, height: 44) }
                    .buttonStyle(ReadingQuietButtonStyle()).help("查找没有时间位置的已有事件").accessibilityLabel("查找事件")
                    .popover(isPresented: $showingEvents) { eventList }
            }
            Button { showsPanelPositions = false; showsTimelineOptions = true } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(ReadingQuietButtonStyle()).help("更多地图与时间选项").accessibilityLabel("时间与地图选项")
                .popover(isPresented: $showsTimelineOptions) { timelineOptions }
            if !timelineCollapsed && hasAxisValues {
                Button { cancelPanelDrag(); withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { timelineExpanded.toggle(); timelinePreferredSize = timelinePreferredSize.map { CGSize(width: $0.width, height: min(measuredPanelSize.height, timelineExpanded ? maximumTimelineHeight : timelineHeaderHeight + TimelinePanelMetrics.compactContentHeight)) }; saveMapPanelMemory() } } label: {
                    Label(timelineExpanded ? "紧凑" : "展开", systemImage: timelineExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").font(.system(size: 13)).frame(minHeight: 44)
                }.buttonStyle(ReadingQuietButtonStyle()).help(timelineExpanded ? "恢复紧凑时间轴" : "延展时间轴，为区间和附加信息留出空间；不改变筛选")
                    .accessibilityLabel(timelineExpanded ? "恢复紧凑时间轴" : "延展时间轴")
            }
            if timelineCollapsed {
                Button { timelineCollapsed = false } label: { Image(systemName: "plus") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("展开时间卡片内容").accessibilityLabel("展开时间卡片")
            } else {
                WorkspaceWindowMinimizeButton(title: "时间与地图") { cancelPanelDrag(); timelineCollapsed = true }
            }
            Button { cancelPanelDrag(); withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { showsTimeline = false } } label: {
                Image(systemName: "xmark")
            }.buttonStyle(ReadingToolbarButtonStyle()).help("关闭时间卡片，可从底部工具栏恢复").accessibilityLabel("关闭时间卡片")
        }.padding(.leading, TimelinePanelMetrics.leading).padding(.trailing, TimelinePanelMetrics.trailing).frame(height: timelineHeaderHeight)
    }

    private func openRangeEditor() {
        let axis = TemporalAxis(store.temporalAxis)
        fromText = temporalMode ? axis.input(store.timeFrom, units: rangeUnits) : String(Int(store.timeFrom))
        toText = temporalMode ? axis.input(store.timeTo, units: rangeUnits, end: true) : String(Int(store.timeTo)); rangeError = ""; editingRange = true
    }

    private var personSelector: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("跟随对象").font(.headline); Spacer(); Button { showsMapSettings = false } label: { Image(systemName:"xmark").frame(width:32,height:32) }.buttonStyle(ReadingQuietButtonStyle()).help("关闭跟随对象") }
            TextField("查找人物或地点",text:$mapObjectQuery).textFieldStyle(.roundedBorder)
            Button {
                store.selectedTemporalEntityID = nil; store.selectedObjectID = nil; showsPerson = false; showsMapSettings = false
            } label: { Label("停止跟随",systemImage:"person.crop.circle.badge.xmark").frame(maxWidth:.infinity,minHeight:40,alignment:.leading) }
                .buttonStyle(ReadingQuietButtonStyle()).help("取消人物筛选，保留当前地图位置和时间范围")
            Divider().opacity(0.4)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:4) {
                    ForEach(admittedEntities.filter { mapObjectQuery.isEmpty || $0.name.localizedCaseInsensitiveContains(mapObjectQuery) }) { entity in
                        Button {
                            selectMapObject(entity.id,person:entity.latitude == nil && entity.longitude == nil); showsMapSettings = false
                        } label: {
                            HStack(spacing:12) {
                                Image(systemName:entity.latitude != nil ? "mappin.and.ellipse":"person.crop.circle").foregroundStyle(Palette.accent).frame(width:24)
                                Text(entity.name).font(.system(size:14)).frame(maxWidth:.infinity,alignment:.leading)
                                if store.selectedObjectID == entity.id { Image(systemName:"checkmark").foregroundStyle(Palette.accent) }
                            }.padding(.horizontal,8).frame(minHeight:44).contentShape(RoundedRectangle(cornerRadius:10))
                        }.buttonStyle(ReadingQuietButtonStyle()).help("选中并定位此对象有据的位置；没有位置时不猜测")
                    }
                }.readingPanelHeight()
            }.frame(height: PanelContentSizing.height(natural: selectorRowsHeight, fallback: 180, minimum: 44, maximum: 260))
                .readingPanelSizing("map.follow-list") { value in
                    withAnimation(ReadingPanelMotion.sizing(reduce: reduceMotion)) { selectorRowsHeight = value }
                }
            Toggle("连接有据的出现点",isOn:$showsFootprintSequence).disabled(store.selectedTemporalEntityID == nil || !temporalMode)
                .help("虚线连接有出处的出现点，表示这些地点出现的先后。")
        }.padding(18).frame(width:340)
    }
    private var timelineOptions: some View {
        Group {
            if showsPanelPositions {
                ManagementActionPopover(title:"时间卡片放哪儿",options:FloatingPanelDock.allCases.map { position in
                    .init(id:position.rawValue,title:dockTitle(position),detail:position == dock ? "当前位置":"移动后也可拖动标题再调整",icon:position == dock ? "checkmark.circle":"rectangle")
                },close:{showsTimelineOptions=false}) { raw in
                    if let position=FloatingPanelDock(rawValue:raw) {movePanel(to:position)};showsTimelineOptions=false
                }
            } else {
                ManagementActionPopover(title:"地图与时间选项",options:[
                    .init(id:"map",title:"看见所有地点",detail:"缩放地图，让当前资料里的地点都进入画面。",icon:"map",enabled:!displayPoints.isEmpty || !actionRoutes.isEmpty),
                    .init(id:"time",title:"取消起止时间筛选",detail:"恢复当前资料的完整时段；不载入以前的对话。",icon:"arrow.left.and.right",enabled:hasAxisValues),
                    .init(id:"unknown",title:store.showUndated ? "隐藏无时间位置的事件":"包括无时间位置的事件",detail:"按当前轴判断；原文顺序看原文位置，日期轴看日期。不补造时间。",icon:"clock.badge.questionmark"),
                    .init(id:"scope",title:store.activeComponentView?.snapshot != nil ? "切换原文查看范围" : store.readingScopeCurrent ? "查看当前资料的所有事件":"只看眼前原文相关事件",detail:"更换可见资料范围；不重新分析。",icon:"text.alignleft"),
                    .init(id:"dock",title:"调整卡片位置",detail:"选择一个角落，也可以直接拖动卡片标题。",icon:"rectangle.inset.filled")
                ],width:360,close:{showsTimelineOptions=false}) { id in
                    if id == "dock" {showsPanelPositions=true;return}
                    showsTimelineOptions=false
                    switch id {
                    case "map":camera = .automatic
                    case "time":fitTime()
                    case "unknown":store.showUndated.toggle()
                    case "scope":if store.activeComponentView?.snapshot != nil {store.toggleComponentWholeBook()} else {store.readingScopeCurrent.toggle()}
                    default:break
                    }
                }
            }
        }
    }
    private func eventDetails(_ event: KnowledgeEvent, sources: [ReadingEvidenceDestination]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(event.name).font(.system(size: 16, weight: .semibold)).lineLimit(2).textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                Button { collapseDetails() } label: { Image(systemName: "xmark") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("收起事件详情，保留时间范围").accessibilityLabel("收起事件详情")
            }.padding(.horizontal, 5).readingPanelHeight("header", extra: 16)
            if expandedEventIsVisible {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let snapshot = store.temporalEvents.first(where: { $0.object.id == event.id }) {
                            if let date = timelineDates([snapshot], evidence: calendarStageEvidence([snapshot]))[event.id] {
                                TimelineDateBadge(date: date, sourceUnit: { id in store.componentDataBook?.units.first { $0.id == id } }, openSource: {
                                    openMapEvidence($0, from: .event(event.id))
                                })
                            } else if axisValue(displayExtent(snapshot)) == nil {
                                Label("时间尚待核对", systemImage: "clock.badge.questionmark").font(.caption).foregroundStyle(Palette.copper)
                                    .help("这条记录在当前时间轴上还没有可定位的位置。可以从选项中暂时隐藏它；不会用它推断人物位置。")
                            }
                        }
                        if !event.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { MarkdownText(markdown: event.summary) }
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                objectLinks(event.placeIDs, title: "地点", symbol: "mappin.and.ellipse")
                                objectLinks(event.participantIDs, title: "参与者", symbol: "person.2")
                            }
                        }.scrollIndicators(.hidden).frame(height: 44)
                        if !event.placeIDs.isEmpty, !points.contains(where: { $0.targetID == event.id }) {
                            Text("此事件还没有可定位的地点坐标；详情与原文依据仍可阅读。").font(.caption).foregroundStyle(.secondary)
                        }
                        if !event.evidence.isEmpty {
                            DisclosureGroup("原文依据 · \(event.evidence.count)") { EvidenceList(evidence: event.evidence) }.font(.system(size: 13))
                        }
                    }.padding(.horizontal, 5).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight()
                }.id(event.id)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Label("此事件不在当前时间范围内", systemImage: "line.3.horizontal.decrease.circle").font(.subheadline.weight(.medium))
                    Text("当前筛选不包含这条事件。可重新显示它，或继续调整时间范围。").font(.caption).foregroundStyle(.secondary)
                    Button("显示并定位此事件") { selectEvent(event.id) }.buttonStyle(ReadingToolbarButtonStyle())
                }.padding(6).readingPanelHeight().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if expandedEventIsVisible {
                let caption = sources.isEmpty ? [event.dateText, "暂未登记原文依据"].filter { !$0.isEmpty }.joined(separator: " · ") : event.dateText
                if !caption.isEmpty {
                    Text(caption).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                        .padding(.horizontal, 5).frame(minHeight: 24).readingPanelHeight("footer")
                }
            }
        }
    }
    private func objectLinks(_ ids: [String], title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
                ForEach(ids, id: \.self) { id in
                    Button {
                        selectMapObject(id, person: title == "参与者")
                    } label: {
                        Label(store.objectTitle(id), systemImage: symbol).font(.system(size: 13)).lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false).frame(minHeight: 36)
                    }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
                        .help(title == "参与者" ? "选中人物并定位此时有据的位置；没有位置记录时不猜测。" : "定位并突出此地点，查看原文依据")
                        .accessibilityLabel(title + "：" + store.objectTitle(id))
                }
        }
    }
    private var rangeUnits: [SourceUnit] {
        let allowed=store.temporalBoundary.allowedUnitIDs
        return (store.componentDataBook?.units ?? []).filter{allowed?.contains($0.id) ?? true}
    }
    private var rangeEditor: some View {
        let axis = TemporalAxis(store.temporalAxis)
        let hint: String
        if axis.narrativeDomain == "source-order" {
            if rangeUnits.allSatisfy({ $0.page != nil }) { hint = "输入起止页码" }
            else if axis.usesSourceLineNumbers(rangeUnits) { hint = "输入起止行号" }
            else { hint = "按原文位置输入" }
        } else if axis.hasMonthFields {
            hint = "按所选历法输入" + (axis.isMonthOrder ? "年/月" : "年/月/日")
        } else { hint = "公元前年份输入负数" }
        return VStack(alignment: .leading, spacing: 12) {
            Text(axis.narrativeDomain == "source-order" ? "设置原文范围" : "设置时间范围").font(.headline)
            Text(hint + "，也可拖动时间轴两端。").font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("起点", text: $fromText).textFieldStyle(.roundedBorder)
                Text("至").foregroundStyle(.secondary)
                TextField("终点", text: $toText).textFieldStyle(.roundedBorder)
            }
            if !rangeError.isEmpty { Text(rangeError).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("取消") { editingRange = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("应用") {
                    let axis = TemporalAxis(store.temporalAxis)
                    let from = temporalMode ? axis.parse(fromText, units: rangeUnits) : Double(fromText.trimmingCharacters(in: .whitespaces))
                    let to = temporalMode ? axis.parse(toText, units: rangeUnits, end: true) : Double(toText.trimmingCharacters(in: .whitespaces))
                    guard let from, let to, from.isFinite, to.isFinite, from <= to, bounds.contains(from), bounds.contains(to) else {
                        rangeError = "请选择轴内的范围，起点应在终点之前或与它相同。"; return
                    }
                    store.timeFrom = from; store.timeTo = to; editingRange = false
                }.keyboardShortcut(.defaultAction)
            }.buttonStyle(ReadingToolbarButtonStyle())
        }.padding(18).frame(width: 320)
    }
    private var eventList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("当前范围的事件").font(.headline)
                Spacer()
                Button { showingEvents = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("关闭事件清单").accessibilityLabel("关闭事件清单")
            }
            TextField("查找事件、时间或参与者", text: $eventQuery).textFieldStyle(.roundedBorder)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(filteredEvents) { event in
                            Button { selectEvent(event.id); showingEvents = false } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    SpatialMarkerGlyph(assetID: SpatialMarkerAssets.resolve(kind: "event", title: event.name).id)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(event.name).font(.subheadline.weight(.medium))
                                        Text(event.dateText).font(.caption).foregroundStyle(.secondary)
                                        if !event.participantIDs.isEmpty { Text(event.participantIDs.map { store.objectTitle($0) }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                    }
                                    Spacer(minLength: 0)
                                }.padding(10).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .background(store.selectedObjectID == event.id ? Palette.accent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 10))
                                    .readingSelectionGlint(selected: store.selectedObjectID == event.id, radius: 10)
                                    .contentShape(Rectangle())
                            }.buttonStyle(ReadingQuietButtonStyle()).id(event.id)
                        }
                        if visibleEvents.isEmpty { Text(hasAxisValues ? "当前时间范围没有事件。可调整端点或取消时间筛选。" : "当前查看范围还没有已整理的事件。").font(.caption).foregroundStyle(.secondary).padding(16) }
                        else if filteredEvents.isEmpty { Text("没有匹配的事件。请调整搜索词。").font(.caption).foregroundStyle(.secondary).padding(16) }
                    }.frame(maxWidth: .infinity).readingPanelHeight()
                }.onAppear { if let id = store.selectedObjectID { proxy.scrollTo(id, anchor: .center) } }
                    .onChange(of: store.selectedObjectID) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
            }.frame(height: PanelContentSizing.height(natural: eventListHeight, fallback: 180, minimum: 44, maximum: 320))
                .readingPanelSizing("map.event-list") { value in
                    withAnimation(ReadingPanelMotion.sizing(reduce: reduceMotion)) { eventListHeight = value }
                }
        }.padding(14).frame(width: 350)
    }

    private func normalizeRange() {
        store.timeFrom = min(bounds.upperBound, max(bounds.lowerBound, store.timeFrom))
        store.timeTo = max(store.timeFrom, min(bounds.upperBound, max(bounds.lowerBound, store.timeTo)))
        store.timeCursor = min(store.timeTo, max(store.timeFrom, store.timeCursor))
    }
    private func chooseAvailableAxisIfNeeded() {
        // An unavailable legacy year scale is not a useful default when the
        // same admitted records already have source order or another calendar.
        // Explicit choices still remain selectable; no dates are synthesized.
        guard store.temporalAxis == "legacy", !hasAxisValues,
              let axis = TemporalAxis.preferred(for: store.temporalEvents.map { [$0.extent, $0.sourceExtent].compactMap { $0 } }) else { return }
        selectAxis(axis)
    }
    private func handleViewCommand(_ command: WorkspaceAICommand?) {
        guard let command, let args = try? JSONSerialization.jsonObject(with: command.arguments) as? [String: Any] else { return }
        guard dragOrigin == nil else { store.acknowledgeViewCommand(command, status: "busy", message: "时间面板正在拖动。"); return }
        if let arrow = command.revealRoute {
            guard arrow.partID == "map", let route = actionRoutes.first(where: { $0.id == arrow.versionID && $0.relationID == arrow.relationID }),
                  let first = route.coordinates.first else {
                store.acknowledgeViewCommand(command, status: "unsupported", message: "当前原文范围或时间筛选里没有这条路线，可以点答复里的出处。")
                return
            }
            // Center on the exact version, taking the shorter longitude span across the date line.
            let longitudes = route.coordinates.map { point in
                first.longitude + (point.longitude - first.longitude).remainder(dividingBy: 360)
            }
            guard let west = longitudes.min(), let east = longitudes.max(),
                  let south = route.coordinates.map(\.latitude).min(), let north = route.coordinates.map(\.latitude).max() else { return }
            selectionLayoutToken = nil; selectionCameraCenter = nil
            inspectedArea = nil; inspectedRoute = route
            camera = .region(.init(center: .init(latitude: (south + north) / 2, longitude: ((west + east) / 2).remainder(dividingBy: 360)),
                span: .init(latitudeDelta: min(170, max(0.3, (north - south) * 1.6)), longitudeDelta: min(350, max(0.3, (east - west) * 1.6)))))
            store.acknowledgeViewCommand(command, message: "已选中这条地图路线和它的原文依据。", extra: ["routeVersionID": route.id])
        } else if command.name == "view_show_event", command.revealEventPanels, let id = command.eventID, let window = command.timeWindow {
            guard let event = store.temporalEvents.first(where: { $0.object.id == id }),
                  (command.focusDate ? ReadingEventPresentationPlan.dateWindow(event.extent, source: event.sourceExtent, preferredAxis: window.axis)
                    : ReadingEventPresentationPlan.presentationWindow(recorded: event.extent, source: event.sourceExtent, preferredAxis: window.axis)) == window else {
                store.acknowledgeViewCommand(command, status: "unsupported", message: "此阶段不在当前时间轴范围内。")
                return
            }
            if command.timelineOnly {
                selectionLayoutToken = nil
                selectionCameraCenter = nil
                if store.selectedObjectID != id { selectionWithoutCamera = id }
            }
            store.temporalAxis = window.axis; store.timeFrom = window.from; store.timeTo = window.to; store.timeCursor = window.cursor
            store.selectedObjectID = id
            focusedTimelineDate = command.focusDate && event.extent.isInferredDate ? id : nil
            if command.timelineOnly {
                restoreTimeline()
                if expandedEventID != nil { expandedEventID = id }
                store.acknowledgeViewCommand(command, message: command.focusDate ? "时间轴已定位对应日期。" : "时间轴已选中事件。",
                    extra: ["standaloneTimeline": true, "rendererID": store.route, "timelineOnly": true,
                        "timelineAxis": window.axis, "timelineTimeGroup": "map.timeline", "cameraStatus": "not_requested"])
                return
            }
            expand(id)
            let points = displayPoints
            let places = Set(event.object.references["places"] ?? [])
            let location = points.first(where: { $0.targetID == id }) ?? points.first(where: { places.contains($0.targetID) })
            if let location {
                if location.targetID == id { locateSelection(id) } else { locate(location.targetID) }
            }
            store.acknowledgeViewCommand(command, message: "时间轴已选中阶段。", extra: ["standaloneTimeline": true,
                "cameraStatus": location == nil ? "unsupported" : "success"])
        } else if command.name == "panel_present", args["panelID"] as? String == "map.timeline" {
            switch args["state"] as? String {
            case "open": restoreTimeline()
            case "collapse": showsTimeline = true; timelineCollapsed = true
            case "close": showsTimeline = false
            default: store.acknowledgeViewCommand(command, status: "unsupported", message: "面板状态无效。"); return
            }
            store.acknowledgeViewCommand(command, message: "时间面板状态已更新。")
        } else if command.name == "map_fit_objects" {
            let ids = Set(args["objectIDs"] as? [String] ?? [])
            let matches = points.filter { ids.contains($0.targetID) }
            guard !matches.isEmpty else { store.acknowledgeViewCommand(command, status: "unsupported", message: "当前快照没有这些对象的可靠坐标。"); return }
            let latitudes = matches.map { $0.coordinate.latitude }, longitudes = matches.map { $0.coordinate.longitude }
            guard let south = latitudes.min(), let north = latitudes.max(), let west = longitudes.min(), let east = longitudes.max() else { return }
            camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: (north + south) / 2, longitude: (west + east) / 2),
                span: MKCoordinateSpan(latitudeDelta: min(170, max(0.3, (north - south) * 1.5)), longitudeDelta: min(350, max(0.3, (east - west) * 1.5)))))
            store.acknowledgeViewCommand(command, message: "已按有证据的位置调整地图；没有创建坐标。")
        }
    }
    private func selectAxis(_ axis: String) {
        store.temporalAxis = axis; fitTime(); store.timeCursor = store.timeFrom
        if let first = axisEvents.compactMap(\.startYear).min() { store.timeCursor = Double(first) }
    }
    private func expand(_ id: String) {
        restoreTimeline()
        if expandedEventID == nil {
            withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { expandedEventID = id }
        } else { expandedEventID = id }
    }
    private func collapseDetails() {
        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { expandedEventID = nil }
    }
    private func selectEvent(_ id: String) {
        if let event = store.componentDataBook?.events.first(where: { $0.id == id }) {
            if event.startYear == nil { store.showUndated = true }
            if let value=axisEvents.first(where:{$0.id==id})?.startYear.map(Double.init), value>=store.timeFrom,value<=store.timeTo {store.timeCursor=value}
            store.focus(id); expand(id)
        } else { store.focus(id); inspectedObjectID = id }
        // Repeat even for the same selected ID, whose onChange will not fire.
        locateSelection(id)
    }
    private func selectMapObject(_ id: String, person: Bool) {
        if person { store.selectedTemporalEntityID = id; showsPerson = true }
        else { inspectedObjectID = id }
        store.focus(id)
        // A repeated click after panning still requests a fresh camera command.
        if person { handleObjectSelection(id) } else { locateSelection(id) }
    }
    private func locateSelection(_ id: String) {
        locate(id)
        let token = UUID(), scope = mapScope
        selectionLayoutToken = token
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard selectionLayoutToken == token else { return }
            defer { selectionLayoutToken = nil; selectionCameraCenter = nil }
            guard scope == mapScope, store.selectedObjectID == id, !camera.positionedByUser else { return }
            locate(id)
        }
    }
    private func locate(_ id: String) {
        guard let point = displayPoints.first(where: { $0.targetID == id }) else { return }
        // Use the actual dock/size, including expanded details. A bottom card
        // leaves the point above it; a top card or side card chooses its free area.
        let free = showsTimeline
            ? FloatingPanelGeometry.unobscuredMapRect(viewport: workingViewport, panel: panelFrame.offsetBy(dx: 0, dy: -topReserve)).offsetBy(dx: 0, dy: topReserve)
            : CGRect(x: 0, y: topReserve, width: viewport.width, height: workingViewport.height)
        // Degree offsets ignore MapKit's aspect-fit and the reserved chrome.
        // Fit a Mercator rect to the same padded viewport instead, so a tall
        // card cannot cover the marker after selection or a repeated locate.
        let usable = CGRect(x: 0, y: topReserve, width: max(1, viewport.width - 16), height: max(1, workingViewport.height))
        let destination = free.intersection(usable)
        let target = destination.isNull || destination.isEmpty ? usable : destination
        let latitude = min(85, max(-85, point.coordinate.latitude))
        let anchor = MKMapPoint(CLLocationCoordinate2D(latitude: latitude, longitude: point.coordinate.longitude))
        let north = MKMapPoint(CLLocationCoordinate2D(latitude: min(85, latitude + 2), longitude: point.coordinate.longitude))
        let south = MKMapPoint(CLLocationCoordinate2D(latitude: max(-85, latitude - 2), longitude: point.coordinate.longitude))
        let aspect = usable.width / usable.height
        let width = max(MKMapRect.world.size.width * 4 / 360, abs(south.y - north.y) * aspect)
        let height = width / aspect
        let x = anchor.x - (target.midX - usable.minX) / usable.width * width
        let y = anchor.y - (target.midY - usable.minY) / usable.height * height
        var center = MKMapPoint(x: x + width / 2, y: y + height / 2).coordinate
        center.latitude = min(85, max(-85, center.latitude))
        center.longitude = center.longitude.truncatingRemainder(dividingBy: 360)
        if center.longitude < -180 { center.longitude += 360 }
        if center.longitude > 180 { center.longitude -= 360 }
        let normalized = MKMapPoint(center)
        let rect = MKMapRect(x: normalized.x - width / 2, y: normalized.y - height / 2, width: width, height: height)
        selectionCameraCenter = center
        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) {
            camera = .rect(rect)
        }
    }
    private func resizePanel(_ delta: CGSize, _ direction: FloatingPanelResizeDirection, _ ended: Bool) {
        guard let start = timelineResizeStart else { return }
        let bounds = CGRect(x: 24, y: topReserve + 24, width: max(0, viewport.width - 48), height: max(0, workingViewport.height - 48))
        let frame = FloatingPanelResizeGeometry.resizedFrame(from: start, delta: delta, direction: direction,
            in: bounds, minimum: CGSize(width: 420, height: timelineHeaderHeight + 100))
        var transaction = Transaction(); transaction.animation = nil
        withTransaction(transaction) {
            if ended {
                timelinePreferredSize = frame.size; timelineOrigin = frame.origin
                timelineResizeStart = nil; timelineResizeFrame = nil; saveMapPanelMemory()
            } else { timelineResizeFrame = frame }
        }
    }
    private func beginPanelDrag() {
        let frame = panelFrame
        dragOrigin = CGPoint(x: frame.midX, y: frame.midY)
        dragCenter = nil
    }
    private func dragPanel(by delta: CGSize, ended: Bool) {
        guard let dragOrigin else { return }
        let center = clampedPanelCenter(CGPoint(x: dragOrigin.x + delta.width, y: dragOrigin.y + delta.height))
        if ended {
            var transaction = Transaction(); transaction.animation = nil
            withTransaction(transaction) {
                timelineOrigin = CGPoint(x: center.x - panelSize.width / 2, y: center.y - panelSize.height / 2)
                self.dragOrigin = nil; dragCenter = nil
            }
            saveMapPanelMemory()
        } else {
            var transaction = Transaction(); transaction.animation = nil
            withTransaction(transaction) { dragCenter = center }
        }
    }
    private func cancelPanelDrag() {
        var transaction = Transaction(); transaction.animation = nil
        withTransaction(transaction) { dragOrigin = nil; dragCenter = nil; timelineResizeStart = nil; timelineResizeFrame = nil; pointerEpoch += 1 }
    }
    private func movePanel(to target: FloatingPanelDock) {
        cancelPanelDrag()
        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { timelineOrigin = nil; dockRaw = target.rawValue }
        saveMapPanelMemory()
    }
    private func restoreTimeline() {
        cancelPanelDrag()
        _ = dockCoordinator?.restore("map.timeline")
        withAnimation(ReadingMotion.animation(reduce: reduceMotion)) { showsTimeline = true; timelineCollapsed = false }
    }
    private func dockTitle(_ position: FloatingPanelDock) -> String {
        switch position {
        case .topLeading: return "左上角"
        case .topTrailing: return "右上角"
        case .bottomLeading: return "左下角"
        case .bottomCenter: return "下方居中"
        case .bottomTrailing: return "右下角"
        }
    }
    private func fitTime() { let range=recordBounds ?? bounds;store.timeFrom=range.lowerBound;store.timeTo=range.upperBound }
}

private struct ReadingMapScope: Equatable {
    let root: URL
    let key: String?
}
private struct ReadingMapSelection: Equatable {
    let targetID: String
    let scope: ReadingMapScope
    let token = UUID()
}
/// The time card can update without rebuilding unchanged MapKit annotations.
/// Bindings deliver camera commands and clicks; actions are handled by the current
/// parent view, so this equality never retains an old action closure.
private struct ReadingMapRenderer: View, Equatable {
    @Environment(\.readingReduceMotion) private var reduceMotion
    let points: [ReadingMapPoint]
    let routes: [SpatialRoute]
    let areas: [SpatialArea]
    let sequence: [CLLocationCoordinate2D]
    let selectedID: String?
    let scope: ReadingMapScope
    let cameraValue: MapCameraPosition
    @Binding var camera: MapCameraPosition
    @Binding var selection: ReadingMapSelection?
    @Binding var inspectedRoute: SpatialRoute?
    @Binding var inspectedArea: String?
    let basemapValue: ModernMapBasemap
    @Binding var basemap: ModernMapBasemap
    let labelDetailValue: ModernMapLabelDetail
    @Binding var labelDetail: ModernMapLabelDetail
    var controlsTopReserve: CGFloat = 0
    let followEvidence: (ReadingEvidenceDestination, String) -> Void
    @State private var markerNodes: [SpatialMarkerNode] = []
    @State private var markerSeeds: [SpatialMarkerSeed] = []
    @State private var markerMotion: SpatialMarkerMotion?
    @State private var markerGroup: [SpatialMarkerSeed]?
    @State private var modernPlaces: [ModernMapLabelPlacement] = []
    @State private var mapToolsSize: CGSize = .zero
    @State private var moving = false
    @State private var cameraRegion: MKCoordinateRegion?
    @StateObject private var routeLayer = SpatialRouteLayer()
    @StateObject private var markerRefresh = SpatialMapProjectionRefresh()
    @StateObject private var mapGeometry = SpatialNativeMapGeometry()
    private var mapToolsTopInset: CGFloat { controlsTopReserve > 0 ? ReadingLayout.workspaceToolbarClearance : 12 }
    private var seeds: [SpatialMarkerSeed] {
        SpatialMarkerSeeds.make(points: points.map { point in
            CompositionMapPoint(id: point.id, targetID: point.targetID, title: point.title, subtitle: point.subtitle,
                latitude: point.coordinate.latitude, longitude: point.coordinate.longitude, evidence: [],
                kind: point.markerKind == "person" ? "presence" : point.markerKind == "place" ? "entityLocation" : "eventLocation", markerKind: point.markerKind,
                affinityID: point.affinityID, affinityTitle: point.affinityTitle)
        }, routes: routes)
    }
    private var nodes: [SpatialMarkerNode] { markerSeeds == seeds ? markerNodes : SpatialMarkerPacking.bootstrap(seeds, selectedObjectIDs: Set(selectedID.map { [$0] } ?? []), selectedRouteID: inspectedRoute?.relationID) }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope && lhs.selectedID == rhs.selectedID && lhs.cameraValue == rhs.cameraValue && lhs.routes == rhs.routes
            && lhs.areas == rhs.areas
            && lhs.controlsTopReserve == rhs.controlsTopReserve && lhs.basemapValue == rhs.basemapValue
            && lhs.labelDetailValue == rhs.labelDetailValue
            && lhs.points == rhs.points && lhs.sequence.count == rhs.sequence.count
            && zip(lhs.sequence, rhs.sequence).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
    }
    var body: some View {
        GeometryReader { geometry in
        let routeSource = SpatialRouteLayer.Source(routes: routes)
        Map(position: $camera) {
            SpatialMapAreas(areas: areas, selection: Set(selectedID.map { [$0] } ?? []), inspected: $inspectedArea, select: { id in
                markerGroup = nil; inspectedRoute = nil; selection = ReadingMapSelection(targetID: id, scope: scope)
            }, follow: followEvidence)
            SpatialMapRoutes(lines: routeLayer.lines(for: routeSource), highlightedID: inspectedRoute?.id)
            // Keep the changing trajectory at one content identity when marker
            // counts cross the reuse threshold. Only annotations are reusable.
            if sequence.count > 1 {
                MapPolyline(coordinates: sequence).stroke(Palette.copper.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [5, 5]))
            }
            SpatialMapAnnotations(nodes: nodes, overImagery: basemapValue == .satellite,
                                  transitioningIDs: markerMotion?.arrivingIDs ?? []) { node in
                inspectedArea = nil
                if node.isGroup { markerGroup = node.members }
                else if let seed = node.members.first { activate(seed) }
            }
        }
        .mapStyle(basemapValue.mapStyle(labelDetail: labelDetailValue))
        .mapControls { MapZoomStepper(); MapCompass(); MapScaleView() }
        // Reserve controls inside the reader, not around its GeometryReader.
        // MapKit draws under safe-area padding; using the smaller outer proposal
        // as the map bounds used to prune markers still visible on the map.
        .safeAreaPadding(.top, controlsTopReserve).safeAreaPadding(.trailing, 16)
        .overlay {
            SpatialNativeMapGeometryReader(geometry: mapGeometry) {
                markerRefresh.request { rebuildMarkers(size: geometry.size) }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .overlay {
            if let markerMotion {
                SpatialMarkerMotionLayer(motion: markerMotion, geometry: mapGeometry, overImagery: basemapValue == .satellite) { id in
                    if self.markerMotion?.id == id { self.markerMotion = nil }
                }
            }
        }
        .overlay {
            if labelDetailValue == .majorPlaces && !moving { ModernMapPlaceLayer(labels: modernPlaces) }
        }
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    SpatialMarkerLegend(seeds: seeds)
                    ModernMapLabelControl(basemap: $basemap, detail: $labelDetail)
                }.padding(.leading, 16)
                SpatialRouteTimeNotice(routes: routes)
            }.background(GeometryReader { tools in
                Color.clear.preference(key: SpatialMapToolsSize.self, value: tools.size)
            }).padding(.top, mapToolsTopInset)
        }
        .onPreferenceChange(SpatialMapToolsSize.self) { size in
            guard mapToolsSize != size else { return }
            mapToolsSize = size
            markerRefresh.request { rebuildMarkers(size: geometry.size) }
        }
        .overlay(alignment: .topTrailing) {
            if let group = markerGroup {
                SpatialMarkerGroupCard(members: group, width: min(330, max(160, geometry.size.width - 24)),
                    height: min(350, max(132, geometry.size.height - controlsTopReserve - 24)), select: activate, zoom: {
                    markerGroup = nil
                    if let region = spatialMarkerGroupRegion(group) { camera = .region(region) }
                }, close: { markerGroup = nil }).id(group.first?.id).padding(.top, controlsTopReserve + 12).padding(.trailing, 12)
            }
        }
        .onMapCameraChange(frequency: .continuous) { context in
            routeLayer.update(context.rect, size: geometry.size)
            if !moving { moving = true }
            markerRefresh.refreshDuringZoom(width: context.rect.width) {
                guard moving else { return true }
                return rebuildMarkers(size: geometry.size, zoomSpan: context.region.span.longitudeDelta)
            }
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            cameraRegion = context.region
            moving = false
            routeLayer.update(context.rect, size: geometry.size, settled: true)
            markerRefresh.settleZoom(at: context.rect.width)
            if camera == .automatic { camera = .camera(context.camera) }
            markerRefresh.request { rebuildMarkers(size: geometry.size, animate: true) }
        }
        .onChange(of: labelDetailValue) { _, _ in markerRefresh.request { rebuildMarkers(size: geometry.size) } }
        .onChange(of: basemapValue) { _, _ in markerRefresh.request { rebuildMarkers(size: geometry.size) } }
        .onChange(of: seeds) { _, _ in markerGroup = nil; markerRefresh.request { rebuildMarkers(size: geometry.size) } }
        .onChange(of: areas) { _, values in
            if let inspectedArea, !values.contains(where: { $0.id == inspectedArea }) { self.inspectedArea = nil }
        }
        .onChange(of: selectedID) { _, _ in markerRefresh.request { rebuildMarkers(size: geometry.size) } }
        .onChange(of: inspectedRoute) { _, _ in markerRefresh.request { rebuildMarkers(size: geometry.size) } }
        .onChange(of: geometry.size) { _, size in
            routeLayer.resize(size)
            markerRefresh.request { rebuildMarkers(size: size) }
        }
        .onChange(of: routeSource, initial: true) { _, source in routeLayer.setSource(source) }
        .onChange(of: reduceMotion) { _, reduced in if reduced { markerMotion = nil } }
        .onChange(of: scope) { _, _ in
            markerGroup = nil; markerSeeds = []; markerNodes = []; markerMotion = nil
            markerRefresh.request { rebuildMarkers(size: geometry.size) }
        }
        .onDisappear { markerRefresh.cancel() }
        }
    }
    private func activate(_ seed: SpatialMarkerSeed) {
        markerGroup = nil
        if seed.routeID != nil, let route = routes.first(where: { "route:" + $0.id == seed.id }) {
            inspectedRoute = route
            if let id = route.eventID { selection = ReadingMapSelection(targetID: id, scope: scope) }
        } else if let id = seed.objectID { selection = ReadingMapSelection(targetID: id, scope: scope) }
    }
    @discardableResult private func rebuildMarkers(size: CGSize, zoomSpan: Double? = nil, animate: Bool = false) -> Bool {
        guard !moving || zoomSpan != nil, let region = cameraRegion else { return false }
        let values = seeds
        let previous = markerSeeds == values ? markerNodes : []
        guard let layout = spatialMarkerLayout(seeds: values, size: size, selected: Set(selectedID.map { [$0] } ?? []),
            routeID: inspectedRoute?.relationID, longitudeSpan: zoomSpan ?? region.span.longitudeDelta,
            previousNodes: previous, project: mapGeometry.point) else { return false }
        if markerNodes != layout {
            if !reduceMotion, (animate || zoomSpan != nil), let motion = SpatialMarkerMotion.make(from: previous, to: layout,
                       previous: markerMotion, geometry: mapGeometry, size: size) {
                markerMotion = motion
            } else if previous.isEmpty || markerMotion?.arrivingIDs.isSubset(of: Set(layout.map(\.id))) == false {
                markerMotion = nil
            }
            markerNodes = layout
        }
        if markerSeeds != values { markerSeeds = values }
        let currentGroup = spatialMarkerGroupAfterRebuild(markerGroup, nodes: layout)
        if markerGroup != currentGroup { markerGroup = currentGroup }
        if labelDetailValue == .majorPlaces && !moving {
            let projected = layout.compactMap { node -> (SpatialMarkerNode, CGPoint)? in
                mapGeometry.point(node.coordinate.mapCoordinate).map { point in
                    (node, CGPoint(x: point.x + node.offsetX, y: point.y + node.offsetY))
                }
            }
            let tools = mapToolsSize == .zero ? CGSize(width: 216, height: 76) : mapToolsSize
            let controls = CGRect(origin: CGPoint(x: 0, y: mapToolsTopInset), size: tools).insetBy(dx: -4, dy: -4)
            let labels = ModernMapReferences.visible(on: basemapValue, in: region, size: size, avoiding: [controls],
                                                    markers: projected, project: mapGeometry.point)
            if modernPlaces != labels { modernPlaces = labels }
        }
        return true
    }
}

private struct ReadingMapCameraSnapshot {
    let latitude: Double
    let longitude: Double
    let distance: Double
    let heading: Double
    let pitch: Double
    init(_ camera: MapCamera) {
        latitude = camera.centerCoordinate.latitude; longitude = camera.centerCoordinate.longitude
        distance = camera.distance; heading = camera.heading; pitch = camera.pitch
    }
    private func angle(_ a: Double, _ b: Double) -> Double {
        let difference = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(difference, 360 - difference)
    }
    func matchesCenter(_ center: CLLocationCoordinate2D) -> Bool {
        abs(latitude - center.latitude) < 1e-7 && angle(longitude, center.longitude) < 1e-7
    }
    func matches(_ other: Self) -> Bool {
        return abs(latitude - other.latitude) < 1e-8 && angle(longitude, other.longitude) < 1e-8
            && abs(distance - other.distance) < max(0.001, max(abs(distance), abs(other.distance)) * 1e-9)
            && angle(heading, other.heading) < 1e-6 && abs(pitch - other.pitch) < 1e-6
    }
}
