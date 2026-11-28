import Foundation

/// The local record of a single adjudication. Evidence locators carry no
/// duplicate book text. The host reconstructs exact anchors from the book.
public struct AICalendarReviewItem: Codable, Identifiable, Hashable, Sendable {
    public enum Decision: String, Codable, Sendable {
        case recordedDate, recordedAgreement, inferredDate, needsCorrection, insufficientEvidence
    }

    public struct Source: Codable, Hashable, Sendable {
        public enum Role: String, Codable, Sendable { case event, date }

        struct Locator: Codable, Hashable, Sendable {
            let anchorID: String
            let location: Int
            let length: Int

            var isValid: Bool {
                anchorID.hasPrefix("anchor.") && anchorID.utf8.count == 71 && location >= 0 && (1...32_768).contains(length)
            }
        }

        public let unitID: String
        public let role: Role
        let locator: Locator?

        init(unitID: String, role: Role, anchor: SourceAnchor?) {
            self.unitID = unitID
            self.role = role
            if let anchor, anchor.unitID == unitID, let location = anchor.utf16Location, let length = anchor.utf16Length {
                let value = Locator(anchorID: anchor.id, location: location, length: length)
                locator = value.isValid ? value : nil
            } else { locator = nil }
        }

        public func resolve(in book: BookProject) -> SourceAnchor? {
            guard let locator, locator.isValid else { return nil }
            return ReadingExperienceRuntime.restoreAnchor(id: locator.anchorID, unitID: unitID,
                location: locator.location, length: locator.length, in: book)
        }

        fileprivate func covers(_ other: Self) -> Bool {
            guard unitID == other.unitID, let here = locator, let there = other.locator,
                  there.location >= here.location else { return false }
            let offset = there.location - here.location
            return offset <= here.length && there.length <= here.length - offset
        }

        var isValid: Bool { !unitID.isEmpty && unitID.utf8.count <= 400 && locator?.isValid != false }
    }

    public let id: String
    public let eventID: String
    public let title: String
    public let date: String
    public let decision: Decision
    public let reason: String
    public let sources: [Source]

    static let maximumPerRequest = 64

    static func distinctSourceIndices(in sources: [Source], decision: Decision) -> [Int] {
        sources.indices.filter { index in
            let source = sources[index]
            if sources[..<index].contains(where: { $0.unitID == source.unitID && $0.locator == source.locator }) { return false }
            // For a directly cited date, the precise witness already carries
            // both the action and its date. Overlapping copies add no link.
            if (decision == .recordedDate || decision == .recordedAgreement) && source.role == .date {
                return !sources.contains { $0.role == .event && (source.covers($0) || $0.covers(source)) }
            }
            return true
        }
    }

    public var distinctSourceIndices: [Int] { Self.distinctSourceIndices(in: sources, decision: decision) }

    var isValid: Bool {
        !id.isEmpty && id.utf8.count <= 64 && !eventID.isEmpty && eventID.utf8.count <= 128
            && !title.isEmpty && title.count <= 120 && !date.isEmpty && date.count <= 200
            && reason.count <= 400 && sources.count <= 4 && Set(sources).count == sources.count
            && sources.allSatisfy(\.isValid)
    }
}
