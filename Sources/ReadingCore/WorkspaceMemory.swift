import Foundation

/// Presentation state and unfinished input. Original books and saved documents live separately.
public struct WorkspacePoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public var isValid: Bool { x.isFinite && y.isFinite && abs(x) <= 1e12 && abs(y) <= 1e12 }
}
public struct WorkspaceGraphCamera: Codable, Equatable, Sendable {
    public var center: WorkspacePoint
    public var scale: Double
    public init(center: WorkspacePoint, scale: Double) { self.center = center; self.scale = scale }
    public var isValid: Bool { center.isValid && scale.isFinite && (0.00001...4).contains(scale) }
}
public struct WorkspaceSize: Codable, Equatable, Sendable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
    public var isValid: Bool { width.isFinite && height.isFinite && width > 0 && height > 0 && width <= 100_000 && height <= 100_000 }
}
public struct WorkspacePanelMemory: Codable, Equatable, Sendable {
    public var origin: WorkspacePoint?
    public var isPresented: Bool
    public var collapsed: Bool
    public var size: WorkspaceSize?
    public var dock: String?
    public init(origin: WorkspacePoint? = nil, isPresented: Bool = true, collapsed: Bool = false, size: WorkspaceSize? = nil, dock: String? = nil) {
        self.origin = origin; self.isPresented = isPresented; self.collapsed = collapsed
        self.size = size; self.dock = dock
    }
}
public struct WorkspacePDFMemory: Codable, Equatable, Sendable {
    public var page: Int
    /// PDF page coordinates normalized to the unrotated crop box; PDFKit owns conversion.
    public var location: WorkspacePoint?
    public var scale: Double
    public var fitMode: String
    public var continuous: Bool
    public var thumbnails: Bool
    /// Missing in older workspaces; those books retain the original vertical direction.
    public var direction: PDFReadingDirection?
    public var paperBook: Bool?
    public init(page: Int, location: WorkspacePoint? = nil, scale: Double = 1, fitMode: String = "width", continuous: Bool = true, thumbnails: Bool = false, direction: PDFReadingDirection? = nil, paperBook: Bool? = nil) {
        self.page = page; self.location = location; self.scale = scale; self.fitMode = fitMode; self.continuous = continuous; self.thumbnails = thumbnails; self.direction = direction; self.paperBook = paperBook
    }
    private enum CodingKeys: String, CodingKey { case page, location, scale, fitMode, continuous, thumbnails, direction, paperBook }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(page: try values.decode(Int.self, forKey: .page),
                  location: try values.decodeIfPresent(WorkspacePoint.self, forKey: .location),
                  scale: try values.decode(Double.self, forKey: .scale),
                  fitMode: try values.decode(String.self, forKey: .fitMode),
                  continuous: try values.decode(Bool.self, forKey: .continuous),
                  thumbnails: try values.decode(Bool.self, forKey: .thumbnails),
                  direction: try? values.decodeIfPresent(PDFReadingDirection.self, forKey: .direction),
                  paperBook: try? values.decodeIfPresent(Bool.self, forKey: .paperBook))
    }
    public var isValid: Bool { page > 0 && page <= 1_000_000 && scale.isFinite && (0.05...12).contains(scale) && ["page", "width", "actual", "custom"].contains(fitMode) && (location == nil || location!.isValid) }
}
/// The actual viewpoint is stored alongside the legacy visible region. Feeding
/// that region back through MapKit's fitting step on every mount expands it.
public struct WorkspaceMapCameraMemory: Codable, Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var distance: Double
    public var heading: Double
    public var pitch: Double
    public init(latitude: Double, longitude: Double, distance: Double, heading: Double, pitch: Double) {
        self.latitude = latitude; self.longitude = longitude; self.distance = distance; self.heading = heading; self.pitch = pitch
    }
    public var isValid: Bool {
        [latitude, longitude, distance, heading, pitch].allSatisfy(\.isFinite)
            && (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && distance > 0 && distance <= 100_000_000 && (0...360).contains(heading) && (0...90).contains(pitch)
    }
}
public struct WorkspaceMapMemory: Codable, Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var latitudeDelta: Double
    public var longitudeDelta: Double
    public var camera: WorkspaceMapCameraMemory?
    public init(latitude: Double, longitude: Double, latitudeDelta: Double, longitudeDelta: Double, camera: WorkspaceMapCameraMemory? = nil) {
        self.latitude = latitude; self.longitude = longitude; self.latitudeDelta = latitudeDelta; self.longitudeDelta = longitudeDelta
        self.camera = camera
    }
    public var isValid: Bool { [latitude, longitude, latitudeDelta, longitudeDelta].allSatisfy(\.isFinite) && (-90...90).contains(latitude) && (-180...180).contains(longitude) && latitudeDelta > 0 && latitudeDelta <= 180 && longitudeDelta > 0 && longitudeDelta <= 360 }
}
public struct BookWorkspaceMemory: Codable, Equatable, Sendable {
    public var version = 1
    public var bookID = ""
    public var sourceHash = ""
    public var route = "reader"
    public var documentID: String?
    public var pdf: WorkspacePDFMemory?
    public var graphs: [String: WorkspaceGraphCamera] = [:]
    public var panels: [String: WorkspacePanelMemory] = [:]
    public var map: WorkspaceMapMemory?
    public var timeFrom: Double?
    public var timeTo: Double?
    public var timeCursor: Double?
    public var temporalAxis: String?
    public var temporalEntityID: String?
    public var showUndated = true
    public var timelineDock: String?
    public var readerShowsPDF = true
    public var readerOutline = false
    public var readingSourceMode = "original"
    /// Explicit per-component source choices; no text or projected facts.
    public var componentSources: [String: ReadingComponentSourceBookmark]?
    public var pendingWorkbenchReply: ReadingWorkbenchReplyCheckpoint?
    public var questionDraft: ReadingQuestionDraftBookmark?
    /// A hidden PDF must not override the last text/OCR unit or parallel-reading position.
    public var activePDFPage: Int? { readerShowsPDF && readingSourceMode == "original" ? pdf?.page : nil }
    public init(bookID: String = "", sourceHash: String = "") { self.bookID = bookID; self.sourceHash = sourceHash }
    public func sanitized(bookID: String, sourceHash: String) -> Self {
        guard version == 1, self.bookID == bookID, self.sourceHash == sourceHash else { return Self(bookID: bookID, sourceHash: sourceHash) }
        var value = self
        if route.count > 256 { value.route = "reader" }
        if documentID?.count ?? 0 > 256 { value.documentID = nil }
        if pdf?.isValid == false { value.pdf = nil }
        value.graphs = graphs.filter { $0.key.count <= 256 && $0.value.isValid }
        value.panels = panels.filter { $0.key.count <= 256 && ($0.value.origin == nil || $0.value.origin!.isValid) }.mapValues { panel in
            var panel = panel
            if panel.size?.isValid == false { panel.size = nil }
            if let dock = panel.dock, FloatingPanelDock(rawValue: dock) == nil && FloatingWindowEdge(rawValue: dock) == nil { panel.dock = nil }
            return panel
        }
        if let componentSources {
            var cost = 0
            let kept = componentSources.filter { $0.key.utf8.count <= 256 && $0.value.isValid && $0.value.bookID == bookID && $0.value.sourceHash == sourceHash }
                .sorted { $0.value.updatedAt == $1.value.updatedAt ? $0.key < $1.key : $0.value.updatedAt > $1.value.updatedAt }
                .prefix(32).filter { cost += $0.value.storageBytes; return cost <= 131_072 }
            value.componentSources = kept.isEmpty ? nil : Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        if let pendingWorkbenchReply, !pendingWorkbenchReply.isValid
            || pendingWorkbenchReply.source.bookID != bookID || pendingWorkbenchReply.source.sourceHash != sourceHash {
            value.pendingWorkbenchReply = nil
        }
        if questionDraft?.isValid == false { value.questionDraft = nil }
        if map?.isValid == false { value.map = nil }
        if let from = timeFrom, let to = timeTo, from.isFinite, to.isFinite, from <= to, abs(from) <= 1e9, abs(to) <= 1e9 {} else { value.timeFrom = nil; value.timeTo = nil }
        if let cursor = timeCursor, !cursor.isFinite || abs(cursor) > 1e9 { value.timeCursor = nil }
        if (temporalAxis?.count ?? 0) > 256 { value.temporalAxis = nil }
        if (temporalEntityID?.count ?? 0) > 256 { value.temporalEntityID = nil }
        if !["original", "stacked", "parallel", "layers"].contains(readingSourceMode) { value.readingSourceMode = "original" }
        return value
    }
    public mutating func resetLayout() {
        graphs = [:]; panels = [:]; map = nil; timelineDock = nil
        readerOutline = false
        if pdf != nil { pdf!.scale = 1; pdf!.fitMode = "width"; pdf!.continuous = true; pdf!.thumbnails = false; pdf!.direction = .vertical }
    }
}

