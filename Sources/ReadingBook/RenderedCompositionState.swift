import ReadingCore
import Foundation
import MapKit
import SwiftUI

enum CompositionMapDetailIntent { case requested, dismissed }

/// A short visit to the original text can return to the same mounted context.
/// This is window state and never becomes part of a saved workbench.
struct CompositionReadingPosition {
    let selection: CompositionSelectionState
    let clocks: [String: CompositionClock]
    let cameras: [String: MapCameraPosition]
    let framing: [String: CompositionMapFramingState]
    let tabs: [String: String]
    let closed: Set<String>
    let collapsed: Set<String>
    let expandedTimelines: Set<String>
    let timelineBounds: [String: [String: ClosedRange<Double>]]
    private(set) var timelineBrowsing: TimelineBrowsingMemory
    private(set) var timelineIntervals: [String: TimelineIntervalInspection]
    private(set) var timelineEventLists: [String: TimelineEventListInspection]
    let inspectedRoutes: [String: String]
    let inspectedAreas: [String: String]
    let inspectedGraphEdges: [String: String]
    let mostRecentArrow: ReadingWorkbenchContents.OpenArrow?
    let relationLayouts: [String: CompositionRelationLayout]
    let mapDetailIntents: [String: CompositionMapDetailIntent]
    let canvasAnchors: [String: CGPoint]
    let nearbyReadingOrigin: String?
    let openedReadingPanels: Set<String>
    private(set) var pageScroll: ReadingScrollMemory

    @MainActor func capturingScroll() -> Self {
        var snapshot = self
        snapshot.timelineBrowsing = timelineBrowsing.snapshot()
        snapshot.timelineIntervals = timelineIntervals.mapValues { $0.capturingScroll() }
        snapshot.timelineEventLists = timelineEventLists.mapValues { $0.capturingScroll() }
        snapshot.pageScroll = pageScroll.snapshot()
        return snapshot
    }
}

/// Renderer-owned, transient, and deliberately not @Published: observing the
/// UI must not recursively render it or write a new project revision.
struct RenderedCompositionState {
    let contextID: String
    let projectionID: UUID?
    let selectedIDs: [String]
    let maps: [ReadingMapViewport]
    let clocks: [ReadingViewTimeWindow]
    var observationStatus: ReadingWorkspaceObservationStatus = .ready
    var presentation: ReadingPresentationLayout? = nil
    var readContents: (() -> ReadingWorkbenchContents)? = nil
    var readingPosition: CompositionReadingPosition? = nil
}

struct RenderedMapWorkbench: Equatable {
    let contextID: String
    let contents: ReadingWorkbenchContents
}

extension CompositionItem {
    var workbenchReference: ReadingWorkbenchContents.Record? {
        if let objectID { return .object(objectID) }
        if let documentID { return .document(documentID) }
        if let source = evidence.first { return .source(source) }
        return nil
    }
}
