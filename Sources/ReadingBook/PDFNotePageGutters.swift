import AppKit
import PDFKit
import ObjectiveC

/// One display value belongs to the UI document. Updating a margin must not
/// call setBounds on every page of a long book, especially during animation.
final class PDFNotePageGutters: @unchecked Sendable {
    private let lock = NSLock()
    private var ratio: CGFloat = 0
    var widthRatio: CGFloat { lock.lock(); defer { lock.unlock() }; return ratio }
    @discardableResult func update(widthRatio: CGFloat) -> Bool {
        let next = widthRatio.isFinite && widthRatio > 0 ? widthRatio : 0
        lock.lock(); defer { lock.unlock() }
        guard ratio != next else { return false }
        ratio = next; return true
    }
    func restore() { update(widthRatio: 0) }
    static func expanded(_ crop: CGRect, rotation: Int, width: CGFloat) -> CGRect {
        switch ((rotation % 360) + 360) % 360 {
        case 90: return CGRect(x: crop.minX, y: crop.minY, width: crop.width, height: crop.height + width)
        case 180: return CGRect(x: crop.minX - width, y: crop.minY, width: crop.width + width, height: crop.height)
        case 270: return CGRect(x: crop.minX, y: crop.minY - width, width: crop.width, height: crop.height + width)
        default: return CGRect(x: crop.minX, y: crop.minY, width: crop.width + width, height: crop.height)
        }
    }
}

/// PDFKit's public page factory creates every lazily loaded page with the same
/// display policy. The imported PDF boxes and serialized source stay intact.
final class PDFNoteGutterDocument: PDFDocument {
    let notePageGutters = PDFNotePageGutters()
    override var pageClass: AnyClass { PDFNoteGutterPage.self }
}
private var sourceBoxOverridesKey: UInt8 = 0
private final class PDFSourceBoxOverrides: NSObject {
    let lock = NSLock()
    var values: [PDFDisplayBox: CGRect] = [:]
    func snapshot() -> [PDFDisplayBox: CGRect] { lock.lock(); defer { lock.unlock() }; return values }
    func set(_ value: CGRect, for box: PDFDisplayBox) { lock.lock(); defer { lock.unlock() }; values[box] = value }
}
final class PDFNoteGutterPage: PDFPage {
    func sourceBounds(for box: PDFDisplayBox) -> CGRect {
        // Read imported boxes directly. Calling super.bounds(cropBox) can
        // reenter our media-box override; PDFKit also copies page objects, so
        // per-page Swift recursion counters are not a safe geometry policy.
        guard let source = pageRef else { return super.bounds(for: box) }
        let overrides = (objc_getAssociatedObject(self, &sourceBoxOverridesKey) as? PDFSourceBoxOverrides)?.snapshot() ?? [:]
        let media = overrides[.mediaBox] ?? source.getBoxRect(.mediaBox)
        if box == .mediaBox { return media }
        let nativeBox: CGPDFBox
        switch box {
        case .cropBox: nativeBox = .cropBox
        case .bleedBox: nativeBox = .bleedBox
        case .trimBox: nativeBox = .trimBox
        case .artBox: nativeBox = .artBox
        default: return super.bounds(for: box)
        }
        return (overrides[box] ?? source.getBoxRect(nativeBox)).intersection(media)
    }
    override func setBounds(_ bounds: CGRect, for box: PDFDisplayBox) {
        // Preserve an explicit native crop edit too. Normal note display never
        // invokes this setter or writes any bounds to the source document.
        objc_sync_enter(self)
        let state = (objc_getAssociatedObject(self, &sourceBoxOverridesKey) as? PDFSourceBoxOverrides) ?? PDFSourceBoxOverrides()
        objc_setAssociatedObject(self, &sourceBoxOverridesKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        state.set(bounds, for: box)
        objc_sync_exit(self)
        super.setBounds(bounds, for: box)
    }
    override func bounds(for box: PDFDisplayBox) -> CGRect {
        let original = sourceBounds(for: box)
        guard box == .cropBox || box == .mediaBox,
              let owner = document as? PDFNoteGutterDocument else { return original }
        let ratio = owner.notePageGutters.widthRatio
        guard ratio > 0 else { return original }
        let crop = sourceBounds(for: .cropBox), angle = ((rotation % 360) + 360) % 360
        let width = (angle == 90 || angle == 270 ? crop.height : crop.width) * ratio
        guard width.isFinite, width > 0, width < 10_000_000 else { return original }
        let expanded = PDFNotePageGutters.expanded(crop, rotation: angle, width: width)
        return box == .cropBox ? expanded : original.union(expanded)
    }
}

@MainActor extension PDFPage {
    /// Source anchors, annotation quads and preparation proofs always refer to
    /// original page coordinates, regardless of the display-only note gutter.
    func readingSourceBounds(for box: PDFDisplayBox) -> CGRect {
        (self as? PDFNoteGutterPage)?.sourceBounds(for: box) ?? bounds(for: box)
    }
}
