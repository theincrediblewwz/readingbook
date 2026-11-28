import Foundation

public enum AITaskTimingStage: String, Codable, Hashable, Sendable, CaseIterable {
    case preparation, queue, waiting, streamedReasoning, receivingAnswer, receivingOperations
    case checking, tools, saving, presentation, awaitingReader

    init(_ phase: AIProgressPhase) {
        switch phase {
        case .preparing: self = .preparation
        case .waitingForSlot: self = .queue
        case .waitingForResponse, .receiving: self = .waiting
        case .reasoning: self = .streamedReasoning
        case .answering: self = .receivingAnswer
        case .receivingTools: self = .receivingOperations
        case .requestCompleted, .toolCompleted: self = .checking
        case .performingTool: self = .tools
        case .saving: self = .saving
        case .presenting: self = .presentation
        case .awaitingReader: self = .awaitingReader
        }
    }

    var isTransport: Bool {
        [.waiting, .streamedReasoning, .receivingAnswer, .receivingOperations].contains(self)
    }
}

public enum AITaskRequestPurpose: String, Codable, Hashable, Sendable, CaseIterable {
    case primary, review, correction, contextSummary
    @TaskLocal static var current: Self = .primary
}

public struct AIRequestTimingReport: Codable, Hashable, Sendable {
    /// Request start to the first content, reasoning, or tool fragment.
    public let firstOutputSeconds: TimeInterval?
    /// Elapsed time in the observable reasoning phase.
    public let reasoningSeconds: TimeInterval?
    public let transportSeconds: TimeInterval

    var isValid: Bool {
        transportSeconds.isFinite && transportSeconds >= 0
            && [firstOutputSeconds, reasoningSeconds].compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= transportSeconds + 0.001 }
    }
}

public struct AITaskTimingReport: Codable, Hashable, Sendable {
    public let stages: [AITaskTimingStage: TimeInterval]
    /// Subtotals of service and response stages. These are not added to the stage totals.
    public let requestTime: [AITaskRequestPurpose: TimeInterval]
    public var firstWorkbenchReadySeconds: TimeInterval? = nil
    public var citationCheckSeconds: TimeInterval? = nil
    public var total: TimeInterval { AITaskTimingStage.allCases.reduce(0) { $0 + (stages[$1] ?? 0) } }
    public var transportSeconds: TimeInterval { AITaskTimingStage.allCases.filter(\.isTransport).reduce(0) { $0 + stages[$1, default: 0] } }
    public var localProcessingSeconds: TimeInterval {
        [AITaskTimingStage.preparation, .checking, .tools, .saving, .presentation].reduce(0) { $0 + stages[$1, default: 0] }
    }

    private enum CodingKeys: String, CodingKey { case stages, requestTime, firstWorkbenchReadySeconds, citationCheckSeconds }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Preserve the alternating key/value array used by older books.
        // A decode must not change the byte sequence in a save journal.
        var stageEntries = container.nestedUnkeyedContainer(forKey: .stages)
        for stage in AITaskTimingStage.allCases {
            guard let duration = stages[stage] else { continue }
            try stageEntries.encode(stage)
            try stageEntries.encode(duration)
        }
        var requestEntries = container.nestedUnkeyedContainer(forKey: .requestTime)
        for purpose in AITaskRequestPurpose.allCases {
            guard let duration = requestTime[purpose] else { continue }
            try requestEntries.encode(purpose)
            try requestEntries.encode(duration)
        }
        try container.encodeIfPresent(firstWorkbenchReadySeconds, forKey: .firstWorkbenchReadySeconds)
        try container.encodeIfPresent(citationCheckSeconds, forKey: .citationCheckSeconds)
    }

    public func percent(_ duration: TimeInterval) -> Double { total > 0 ? 100 * duration / total : 0 }

    var isValid: Bool {
        stages.values.allSatisfy { $0.isFinite && $0 >= 0 } && total.isFinite
            && requestTime.values.allSatisfy { $0.isFinite && $0 >= 0 }
            && requestTime.values.reduce(0, +) <= total + 0.001
            && [firstWorkbenchReadySeconds, citationCheckSeconds].compactMap { $0 }.allSatisfy {
                $0.isFinite && $0 >= 0 && $0 <= total + 0.001
            }
    }
}

/// One monotonically timed lane. Adjacent equal phases may be coalesced,
/// provided the first timestamp at each phase boundary is retained.
public struct AITaskTiming: Equatable, Sendable {
    private struct Request: Equatable, Sendable {
        let startedAt: TimeInterval
        var firstOutputSeconds: TimeInterval?
        var sawReasoning = false
        var reasoningSeconds: TimeInterval = 0
        var transportSeconds: TimeInterval = 0

        mutating func accrue(_ elapsed: TimeInterval, stage: AITaskTimingStage) {
            guard stage.isTransport else { return }
            transportSeconds += elapsed
            if stage == .streamedReasoning { reasoningSeconds += elapsed }
        }
    }

    private var stage: AITaskTimingStage = .preparation
    private var purpose: AITaskRequestPurpose = .primary
    private var since: TimeInterval
    private var stages: [AITaskTimingStage: TimeInterval] = [:]
    private var requestTime: [AITaskRequestPurpose: TimeInterval] = [:]
    private var activeRequest: UUID?
    private var requests: [UUID: Request] = [:]
    private var requestOrder: [UUID] = []
    private var finished = false
    private var firstWorkbenchReady: TimeInterval?
    private var citationChecks: TimeInterval?

    public init(startedAt: TimeInterval) { since = startedAt }

    public mutating func receive(_ event: AIProgressEvent) {
        guard !finished else { return }
        if let duration = event.citationCheckSeconds {
            if duration.isFinite && duration >= 0 { citationChecks = (citationChecks ?? 0) + duration }
            return
        }
        let next = AITaskTimingStage(event.phase)
        let nextPurpose = event.phase == .waitingForResponse ? event.requestPurpose ?? .primary : purpose
        let began = event.phase == .waitingForResponse && event.requestID != nil && event.requestID != activeRequest
        guard stage != next || purpose != nextPurpose || began else { return }
        advance(to: event.monotonicTime)
        if began, let id = event.requestID {
            activeRequest = id
            requests[id] = Request(startedAt: since)
            requestOrder.append(id)
            if requestOrder.count > 300 { requests.removeValue(forKey: requestOrder.removeFirst()) }
        }
        if next == .streamedReasoning || next == .receivingAnswer || next == .receivingOperations,
           let id = activeRequest, event.requestID == id, var request = requests[id] {
            if request.firstOutputSeconds == nil { request.firstOutputSeconds = since - request.startedAt }
            request.sawReasoning = request.sawReasoning || next == .streamedReasoning
            requests[id] = request
        }
        stage = next; purpose = nextPurpose
    }

    public mutating func finish(at time: TimeInterval) {
        guard !finished else { return }
        advance(to: time); finished = true
    }

    public func report(at time: TimeInterval) -> AITaskTimingReport {
        var snapshot = self
        snapshot.finish(at: time)
        return AITaskTimingReport(stages: snapshot.stages, requestTime: snapshot.requestTime,
            firstWorkbenchReadySeconds: firstWorkbenchReady, citationCheckSeconds: citationChecks)
    }

    public mutating func markFirstWorkbenchReady(at time: TimeInterval) {
        guard firstWorkbenchReady == nil, !finished else { return }
        firstWorkbenchReady = report(at: time).total
    }

    public func requestReport(_ id: UUID, at time: TimeInterval) -> AIRequestTimingReport? {
        guard var request = requests[id] else { return nil }
        if !finished && id == activeRequest { request.accrue(max(0, time - since), stage: stage) }
        return AIRequestTimingReport(firstOutputSeconds: request.firstOutputSeconds,
            reasoningSeconds: request.sawReasoning ? request.reasoningSeconds : nil, transportSeconds: request.transportSeconds)
    }

    private mutating func advance(to time: TimeInterval) {
        let elapsed = max(0, time - since)
        if elapsed > 0 {
            stages[stage, default: 0] += elapsed
            if stage.isTransport {
                requestTime[purpose, default: 0] += elapsed
                if let activeRequest { requests[activeRequest]?.accrue(elapsed, stage: stage) }
            }
        }
        since = max(since, time)
    }
}
