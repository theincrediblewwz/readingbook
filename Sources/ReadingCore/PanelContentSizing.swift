import Foundation

/// Presentation policy shared by floating and native panels. A manual height
/// is an explicit reader choice; measuring new content must not overwrite it.
public enum PanelContentSizing {
    public static func height(natural: CGFloat?, manual: CGFloat? = nil, fallback: CGFloat,
                              minimum: CGFloat = 0, maximum: CGFloat) -> CGFloat {
        let upper = finiteNonnegative(maximum)
        let lower = min(upper, finiteNonnegative(minimum))
        let requested = valid(manual) ?? valid(natural) ?? valid(fallback) ?? lower
        return min(upper, max(lower, ceil(requested)))
    }

    public static func changed(from old: CGFloat?, to next: CGFloat) -> Bool {
        guard next.isFinite, next >= 0 else { return false }
        return old.map { !$0.isFinite || abs($0 - ceil(next)) > 0.5 } ?? true
    }

    private static func valid(_ value: CGFloat?) -> CGFloat? {
        value.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
    private static func finiteNonnegative(_ value: CGFloat) -> CGFloat { valid(value) ?? 0 }
}
