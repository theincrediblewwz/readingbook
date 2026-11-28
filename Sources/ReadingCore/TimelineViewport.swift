import Foundation

/// A named calendar's saved coordinates reserve room for nonstandard months.
/// Collapse unused slots in the drawing only, while keeping pointer positions
/// invertible and preserving additional months actually used on the axis.
public struct TimelineMonthSpacing: Equatable, Sendable {
    let storageStride: Double
    let months: Double

    public func display(_ raw: Double) -> Double {
        let year = floor(raw / storageStride)
        let offset = raw - year * storageStride
        let last = months - 1
        return year * months + min(offset, last) + max(0, offset - last) / (storageStride - last)
    }

    public func stored(_ position: Double) -> Double {
        let year = floor(position / months)
        let offset = position - year * months
        let last = months - 1
        return year * storageStride + min(offset, last) + max(0, offset - last) * (storageStride - last)
    }
}

/// Browsing geometry, not a temporal query. Panning and zooming this value
/// never changes the selected time window or asks the knowledge layer to read.
public struct TimelineViewport: Equatable, Sendable {
    /// Display the complete active filter even when the current track has no
    /// record at one endpoint. This extends geometry, never source authority.
    public static func covering(_ values: [Double], selection: ClosedRange<Double>? = nil,
                                previous: ClosedRange<Double>? = nil) -> ClosedRange<Double> {
        let finite = values.filter(\.isFinite)
        var lower = finite.min() ?? 0, upper = finite.max() ?? 1
        var hasBounds = !finite.isEmpty
        for range in [selection, previous].compactMap({ $0 }) where range.lowerBound.isFinite && range.upperBound.isFinite {
            lower = hasBounds ? min(lower, range.lowerBound) : range.lowerBound
            upper = hasBounds ? max(upper, range.upperBound) : range.upperBound
            hasBounds = true
        }
        return lower...max(lower, upper)
    }
    public let bounds: ClosedRange<Double>
    public let range: ClosedRange<Double>
    public init(bounds: ClosedRange<Double>, range: ClosedRange<Double>? = nil) {
        self.bounds = bounds
        guard let range, bounds.lowerBound.isFinite, bounds.upperBound.isFinite,
              range.lowerBound.isFinite, range.upperBound.isFinite else { self.range = bounds; return }
        let span = min(bounds.upperBound - bounds.lowerBound, max(min(1, bounds.upperBound - bounds.lowerBound), range.upperBound - range.lowerBound))
        let start = min(max(bounds.lowerBound, range.lowerBound), bounds.upperBound - span)
        self.range = start...(start + span)
    }
    public var span: Double { range.upperBound - range.lowerBound }
    public var isFull: Bool { range == bounds }
    public func panned(by delta: Double) -> Self {
        guard delta.isFinite else { return self }
        let start = min(max(bounds.lowerBound, range.lowerBound + delta), bounds.upperBound - span)
        return .init(bounds: bounds, range: start...(start + span))
    }
    public func zoomed(by factor: Double, anchor: Double = 0.5) -> Self {
        guard factor.isFinite, factor > 0, anchor.isFinite else { return self }
        let fraction = min(1, max(0, anchor)), pivot = range.lowerBound + span * fraction
        let width = min(bounds.upperBound - bounds.lowerBound, max(min(1, bounds.upperBound - bounds.lowerBound), span * factor))
        return .init(bounds: bounds, range: (pivot - width * fraction)...(pivot + width * (1 - fraction)))
    }
    public func showing(_ selection: ClosedRange<Double>) -> Self {
        let lo = max(bounds.lowerBound, min(bounds.upperBound, selection.lowerBound))
        let hi = max(lo, min(bounds.upperBound, selection.upperBound))
        let width = max(min(1, bounds.upperBound - bounds.lowerBound), hi - lo)
        return .init(bounds: bounds, range: (lo - width * 0.15)...(hi + width * 0.15))
    }
}
