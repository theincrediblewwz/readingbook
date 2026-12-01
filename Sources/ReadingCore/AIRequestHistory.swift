import Foundation

/// Request counters, timing, and bounded labels for dates kept by the host.
public struct AIRequestHistoryRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var number: Int
    public var startedAt: Date
    public var finishedAt: Date
    public var status: String
    public var reasoningCharacters: Int
    public var answerCharacters: Int
    public var purpose: AITaskRequestPurpose?
    public var taskTiming: AITaskTimingReport?
    public var requestTiming: AIRequestTimingReport?
    public var reusedDates: [AICalendarDateReuse]?
    public var calendarReviewItems: [AICalendarReviewItem]?
    public var readerMemory: ReaderMemoryRequestReceipt?
    public init(id: String, title: String, number: Int, startedAt: Date, finishedAt: Date, status: String,
                reasoningCharacters: Int, answerCharacters: Int, purpose: AITaskRequestPurpose? = nil,
                taskTiming: AITaskTimingReport? = nil, requestTiming: AIRequestTimingReport? = nil,
                reusedDates: [AICalendarDateReuse]? = nil, calendarReviewItems: [AICalendarReviewItem]? = nil,
                readerMemory: ReaderMemoryRequestReceipt? = nil) {
        self.id = id; self.title = String(title.prefix(160)); self.number = number
        self.startedAt = startedAt; self.finishedAt = finishedAt; self.status = status
        self.reasoningCharacters = reasoningCharacters; self.answerCharacters = answerCharacters
        self.purpose = purpose; self.taskTiming = taskTiming
        self.requestTiming = requestTiming
        self.reusedDates = reusedDates
        self.calendarReviewItems = calendarReviewItems
        self.readerMemory = readerMemory
    }
}

enum AIRequestHistoryMerge {
    static func merge(proposed: [AIRequestHistoryRecord]?, canonical: [AIRequestHistoryRecord]?) throws -> [AIRequestHistoryRecord]? {
        guard proposed != nil || canonical != nil else { return nil }
        let proposed = proposed ?? [], canonical = canonical ?? []
        guard proposed.count <= 1000, canonical.count <= 1000,
              Set(proposed.map(\.id)).count == proposed.count, Set(canonical.map(\.id)).count == canonical.count else {
            throw ReadingError.invalid("请求历史数量或身份无效。")
        }
        var combined = canonical, known = Set(canonical.map(\.id))
        for record in proposed where known.insert(record.id).inserted { combined.append(record) }
        // Old windows can carry records already evicted from the bounded log.
        // Retain chronological recency, rather than appending stale IDs at the tail.
        return Array(combined.sorted {
            if $0.startedAt != $1.startedAt { return $0.startedAt < $1.startedAt }
            if $0.finishedAt != $1.finishedAt { return $0.finishedAt < $1.finishedAt }
            return $0.id < $1.id
        }.suffix(1000))
    }
}

extension LibraryRepository {
    public func aiRequestHistory(bookID: String) throws -> [AIRequestHistoryRecord] {
        let directory = try bookDirectory(bookID, mustExist: true)
        return try readProject(in: directory).aiRequestHistory ?? []
    }
    public func recordAIRequestHistory(bookID: String, sourceHash: String, records: [AIRequestHistoryRecord]) throws {
        guard records.count <= 300 else { throw ReadingError.invalid("请求记录数量无效。") }
        let directory = try bookDirectory(bookID, mustExist: true)
        var canonical = try readProject(in: directory)
        guard canonical.sourceHash == sourceHash else { return }
        var all = canonical.aiRequestHistory ?? [], known = Set((canonical.aiRequestHistory ?? []).map(\.id))
        for record in records where known.insert(record.id).inserted { all.append(record) }
        canonical.aiRequestHistory = Array(all.suffix(1000))
        try save(canonical)
    }
}
