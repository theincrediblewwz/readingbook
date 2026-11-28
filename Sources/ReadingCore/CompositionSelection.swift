import Foundation

/// Session-only interaction state. A related result can become the detail
/// focus without replacing the objects that produced the result list.
public struct CompositionSelectionState: Equatable, Sendable {
    public var focus: [String: Set<String>] = [:]
    public private(set) var contexts: [String: Set<String>] = [:]
    public private(set) var contextSources: [String: String] = [:]
    public init() {}

    public mutating func select(_ id: String, group: String, sourceID: String,
                                preservingContext: Bool = false, extending: Bool = false) {
        var next = extending ? (focus[group] ?? []) : []
        if extending, next.contains(id) { next.remove(id) } else { next.insert(id) }
        focus[group] = next
        if !preservingContext || contexts[group] == nil {
            contexts[group] = next
            contextSources[group] = sourceID
        }
    }

    public mutating func clear(_ group: String) {
        focus[group] = nil; contexts[group] = nil; contextSources[group] = nil
    }
}
