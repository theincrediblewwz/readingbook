import Foundation

/// Counts plus bounded, transient request/tool text for the local details view.
/// Credentials, image bytes and private reasoning never cross this boundary.
public enum AIProgressPhase: String, Equatable, Sendable {
    case preparing, waitingForSlot, waitingForResponse, receiving, reasoning, answering, receivingTools
    case requestCompleted, performingTool, toolCompleted, saving, presenting, awaitingReader
}

public enum AICalendarReviewProgress: Equatable, Sendable {
    case started, verified, needsAttention
}

public struct AILayoutSaveItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let saved: Bool
    public let conflict: String?
    public let keptByReader: Bool?
    public var isResolved: Bool { saved || keptByReader == true }

    init(id: String, title: String, saved: Bool, conflict: String? = nil, keptByReader: Bool? = nil) {
        self.id = id; self.title = title; self.saved = saved
        self.conflict = conflict
        self.keptByReader = keptByReader
    }
}

public struct AICalendarDateReuse: Codable, Hashable, Sendable {
    public enum Basis: String, Codable, Sendable {
        case saved, reviewed, approvedBounds
    }

    public let eventID: String
    public let title: String
    public let date: String
    public let basis: Basis
    public let reviewRequestID: UUID?
    public let reviewItemID: String?

    public init(eventID: String, title: String, date: String, basis: Basis, reviewRequestID: UUID? = nil, reviewItemID: String? = nil) {
        self.eventID = eventID
        self.title = title
        self.date = date
        self.basis = basis
        self.reviewRequestID = reviewRequestID
        self.reviewItemID = reviewItemID
    }

    var isValid: Bool {
        !eventID.isEmpty && eventID.utf8.count <= 128 && !title.isEmpty && title.count <= 120 && !date.isEmpty && date.count <= 200
            && (reviewItemID.map { reviewRequestID != nil && !$0.isEmpty && $0.utf8.count <= 64 } ?? true)
    }
}

public struct AIProgressEvent: Equatable, Sendable {
    public var phase: AIProgressPhase
    public var requestID: UUID?
    public var requestNumber: Int?
    public var reasoningCharacters: Int?
    public var answerCharacters: Int?
    public var receivedBytes: Int?
    public var toolName: String?
    public var toolIndex: Int?
    public var toolTotal: Int?
    public var toolSucceeded: Bool?
    public var toolStatus: String?
    public var toolSummary: String?
    public var requestTrace: AIRequestTrace?
    public var requestInterruption: String?
    public var responseTrace: AIResponseTrace?
    public var toolTrace: AIToolTrace?
    public var requestPurpose: AITaskRequestPurpose?
    public var calendarReview: AICalendarReviewProgress?
    public var reusedDates: [AICalendarDateReuse]
    public var calendarReviewItems: [AICalendarReviewItem]
    public var workbenchReply: ReadingWorkbenchReply?
    public var layoutSaveItems: [AILayoutSaveItem]?
    public var citationCheckSeconds: TimeInterval?
    public var monotonicTime: TimeInterval

    public init(_ phase: AIProgressPhase, requestID: UUID? = nil, requestNumber: Int? = nil,
                reasoningCharacters: Int? = nil, answerCharacters: Int? = nil, receivedBytes: Int? = nil,
                toolName: String? = nil, toolIndex: Int? = nil, toolTotal: Int? = nil, toolSucceeded: Bool? = nil, toolStatus: String? = nil, toolSummary: String? = nil,
                requestTrace: AIRequestTrace? = nil, requestInterruption: String? = nil,
                responseTrace: AIResponseTrace? = nil, toolTrace: AIToolTrace? = nil,
                requestPurpose: AITaskRequestPurpose? = nil, calendarReview: AICalendarReviewProgress? = nil,
                reusedDates: [AICalendarDateReuse] = [],
                calendarReviewItems: [AICalendarReviewItem] = [],
                workbenchReply: ReadingWorkbenchReply? = nil,
                layoutSaveItems: [AILayoutSaveItem]? = nil,
                citationCheckSeconds: TimeInterval? = nil,
                monotonicTime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.phase = phase; self.requestID = requestID; self.requestNumber = requestNumber
        self.reasoningCharacters = reasoningCharacters; self.answerCharacters = answerCharacters; self.receivedBytes = receivedBytes
        self.toolName = toolName.map { String($0.prefix(80)) }; self.toolIndex = toolIndex; self.toolTotal = toolTotal
        self.toolSucceeded = toolSucceeded
        self.toolSummary = toolSummary.map { String($0.prefix(1200)) }
        self.requestTrace = requestTrace; self.responseTrace = responseTrace; self.toolTrace = toolTrace
        self.requestInterruption = requestInterruption.map { String($0.prefix(240)) }
        self.requestPurpose = requestPurpose; self.calendarReview = calendarReview; self.workbenchReply = workbenchReply; self.monotonicTime = monotonicTime
        self.citationCheckSeconds = citationCheckSeconds
        self.layoutSaveItems = layoutSaveItems
        self.reusedDates = Array(reusedDates.prefix(64))
        self.calendarReviewItems = Array(calendarReviewItems.prefix(AICalendarReviewItem.maximumPerRequest))
        self.toolStatus = toolStatus.flatMap { ["success", "failed", "needs_confirmation", "busy", "unsupported"].contains($0) ? $0 : nil }
    }
}

public typealias AIProgressHandler = @Sendable (AIProgressEvent) -> Void

struct ProviderStreamSnapshot: Equatable, Sendable {
    var phase: AIProgressPhase = .receiving
    var reasoningCharacters = 0
    var answerCharacters = 0
    var receivedBytes = 0
}

/// A serial URLSession delegate invokes this at most ten times a second, plus
/// real phase boundaries and the final count. Counts are Unicode scalars, not
/// provider tokens; UTF-8 bytes split across network chunks are parsed first.
final class ProviderProgressReporter: @unchecked Sendable {
    private let handler: @Sendable (ProviderStreamSnapshot) -> Void
    private let lock = NSLock()
    private var last: ProviderStreamSnapshot?
    private var lastTime: TimeInterval = 0
    private var stopped = false
    init(_ handler: @escaping @Sendable (ProviderStreamSnapshot) -> Void) { self.handler = handler }
    func emit(_ value: ProviderStreamSnapshot, force: Bool = false) {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        guard !stopped, force || last?.phase != value.phase || now - lastTime >= 0.1 else { lock.unlock(); return }
        guard force || last != value else { lock.unlock(); return }
        last = value; lastTime = now
        lock.unlock()
        handler(value)
    }
    func stop() { lock.lock(); stopped = true; lock.unlock() }
}
