import AppKit
import PDFKit
@testable import ReadingBook
@testable import ReadingCore

/// Exercises the shipped PDF container, including pages with no saved note.
@MainActor final class UniformNoteMarginHost: NSObject, NSApplicationDelegate {
    let output: URL
    let controller = PDFReaderController()
    let reader = PDFReaderContainerView()
    var window: NSWindow!
    var checks: [String: Bool] = [:]
    var observations: [String: Any] = [:]
    init(_ output: URL) { self.output = output }
    func applicationDidFinishLaunching(_ notification: Notification) { Task { await run() } }
    func descendants<T: NSView>(_ root: NSView, _ type: T.Type) -> [T] {
        (root as? T).map { [$0] } ?? root.subviews.flatMap { descendants($0, type) }
    }
    func settle(_ ms: Int = 450) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func check(_ name: String, _ value: Bool) throws {
        checks[name] = value
        if !value { throw ReadingError.invalid(name) }
    }
    func json(_ value: Any, _ name: String) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent(name), options: .atomic)
    }
    func record(_ name: String, pdf: PDFView) {
        observations[name] = ["page": controller.page, "scale": pdf.scaleFactor,
            "visiblePages": pdf.visiblePages.map { pdf.document!.index(for: $0) + 1 },
            "margin": controller.notePositions.marginWidth,
            "surfaces": controller.notePositions.surfaces.map { ["page": $0.id, "frame": NSStringFromRect($0.frame), "notes": $0.noteIDs.sorted()] }]
    }
    func visiblePrintedPages(_ pdf: PDFView) -> [PDFPage] {
        pdf.visiblePages.filter { page in
            let frame = reader.convert(pdf.convert(page.readingSourceBounds(for: .cropBox), from: page), from: pdf)
            let visible = frame.intersection(reader.bounds)
            return !visible.isNull && visible.width > 0 && visible.height > 0
        }
    }
    func run() async {
        var error: String?
        do {
            UserDefaults.standard.setVolatileDomain(["service-profiles": Data("[]".utf8), "reader.hoverAutoTranslation": false], forName: UserDefaults.argumentDomain)
            let source = output.appendingPathComponent("fixture.pdf")
            var bounds = CGRect(x: 0, y: 0, width: 600, height: 800)
            let graphics = CGContext(source as CFURL, mediaBox: &bounds, nil)!
            for page in 1...5 {
                graphics.beginPDFPage(nil)
                NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: graphics, flipped: false)
                NSString(string: "第\(page)页；只有第2页有便签").draw(at: CGPoint(x: 40, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 22)])
                NSGraphicsContext.restoreGraphicsState(); graphics.endPDFPage()
            }
            graphics.closePDF()
            let bytes = try Data(contentsOf: source), hash = try BookImporter.sha256(bytes)
            window = NSWindow(contentRect: .init(x: 90, y: 80, width: 1100, height: 780), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "ReadingBook 全页便签留白 · 原生隔离回归"
            reader.frame = CGRect(origin: .zero, size: window.contentLayoutRect.size)
            reader.autoresizingMask = [.width, .height]; window.contentView = reader
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            var input = PDFReaderView(controller: controller, url: source, sourceHash: hash,
                notePlacements: ["only-note": .init(sourceHash: hash, unitID: "page-2", page: 2, x: 0.6, y: 0.65)], notePlacementOwner: "uniform-test")
            reader.update(from: input)
            for _ in 0..<200 { if controller.isReady { break }; await settle(20) }
            guard controller.isReady, let pdf = descendants(reader, PDFView.self).first, let document = pdf.document else { throw ReadingError.invalid("PDF not ready") }
            let originals = (0..<document.pageCount).map { document.page(at: $0)!.bounds(for: .cropBox) }
            for direction in [PDFReadingDirection.vertical, .horizontal] {
                let name = direction == .vertical ? "Vertical" : "Horizontal"
                controller.command(.setDirection(direction)); controller.command(.setContinuous(true)); controller.command(.fitWidth); await settle()
                let closedScale = pdf.scaleFactor
                input.noteMarginVisible = true; reader.update(from: input); await settle(650)
                var widths: [CGFloat] = []
                for page in 1...5 {
                    controller.command(.jump(page)); await settle(180)
                    guard let surface = controller.notePositions.surfaces.first(where: { $0.id == page }) else { throw ReadingError.invalid("\(name) missing margin for page \(page)") }
                    widths.append(surface.frame.width)
                    try check(name + "Page\(page)ReservesMargin", surface.frame.width > 250)
                    try check(name + "Page\(page)KeepsNoteMembership", surface.noteIDs == (page == 2 ? ["only-note"] : []))
                    record(name + "Page\(page)", pdf: pdf)
                }
                try check(name + "AllPagesHaveEqualMargin", (widths.max()! - widths.min()!) < 1)
                try check(name + "FitWidthPreserved", controller.fitMode == "width" && pdf.scaleFactor < closedScale)
                try check(name + "SourceBoundsUnchanged", (0..<5).allSatisfy { document.page(at: $0)!.readingSourceBounds(for: .cropBox) == originals[$0] })
                controller.command(.jump(2)); controller.command(.fitPage); await settle()
                for _ in 0..<50 {
                    if visiblePrintedPages(pdf).allSatisfy({ page in controller.notePositions.surfaces.contains { $0.id == document.index(for: page) + 1 && $0.frame.width > 0 } }) { break }
                    await settle(20)
                }
                record(name + "FitPage", pdf: pdf)
                // PDFKit also returns prefetched sheets several screens away;
                // the assertion concerns sheets actually intersecting the UI.
                try check(name + "AdjacentVisiblePagesAlsoHaveMargins", !visiblePrintedPages(pdf).isEmpty && visiblePrintedPages(pdf).allSatisfy { page in controller.notePositions.surfaces.contains { $0.id == document.index(for: page) + 1 && $0.frame.width > 0 } })
                controller.command(.zoomIn); await settle()
                try check(name + "ZoomKeepsNoteAnchor", controller.notePositions.points["only-note"] != nil && controller.notePositions.marginWidth > 0)
                input.noteMarginVisible = false; reader.update(from: input); await settle(650)
                try check(name + "ClosingRestoresAllPageBounds", (0..<5).allSatisfy { document.page(at: $0)!.bounds(for: .cropBox) == originals[$0] })
                try check(name + "ClosingClearsAllMargins", controller.notePositions.marginWidth == 0 && controller.notePositions.surfaces.isEmpty)
            }
            // Rotation is display geometry, not an excuse to move source anchors.
            for angle in [0, 90, 180, 270] {
                let page = document.page(at: 3)!; page.rotation = angle
                controller.command(.setDirection(.horizontal)); controller.command(.jump(4)); await settle(300); controller.command(.fitWidth); await settle(100)
                try check("Rotation\(angle)NavigationCompleted", controller.page == 4 && pdf.currentPage === page)
                input.noteMarginVisible = true; reader.update(from: input); await settle(650)
                record("Rotation\(angle)", pdf: pdf)
                observations["Rotation\(angle)SourceBounds"] = ["source": NSStringFromRect(page.readingSourceBounds(for: .cropBox)), "expected": NSStringFromRect(originals[3]), "display": NSStringFromRect(page.bounds(for: .cropBox))]
                try check("Rotation\(angle)KeepsSourceAndEmptyMargin", page.readingSourceBounds(for: .cropBox) == originals[3] && controller.notePositions.surfaces.contains { $0.id == 4 && $0.frame.width > 0 && $0.noteIDs.isEmpty })
                input.noteMarginVisible = false; reader.update(from: input); await settle(650)
                try check("Rotation\(angle)RestoresNativeBox", page.bounds(for: .cropBox) == originals[3])
            }
            try check("SourceFileBytesUnchanged", try Data(contentsOf: source) == bytes)
            if CommandLine.arguments.count > 2 {
                let longSource = URL(fileURLWithPath: CommandLine.arguments[2])
                let longBytes = try Data(contentsOf: longSource), longHash = try BookImporter.sha256(longBytes)
                var longInput = PDFReaderView(controller: controller, url: longSource, sourceHash: longHash,
                    notePlacements: ["long-note": .init(sourceHash: longHash, unitID: "page-104", page: 104, x: 0.5, y: 0.5)], notePlacementOwner: "uniform-long-book")
                reader.update(from: longInput)
                for _ in 0..<200 { if controller.isReady && controller.pageCount > 100 { break }; await settle(20) }
                guard let longPDF = descendants(reader, PDFView.self).first, let longDocument = longPDF.document else { throw ReadingError.invalid("Long book not ready") }
                observations["LongBookPageCount"] = longDocument.pageCount
                for direction in [PDFReadingDirection.vertical, .horizontal] {
                    let name = direction == .vertical ? "LongVertical" : "LongHorizontal"
                    controller.command(.setDirection(direction)); controller.command(.setContinuous(true)); controller.command(.jump(104)); controller.command(.fitWidth); await settle()
                    let began = ProcessInfo.processInfo.systemUptime
                    longInput.noteMarginVisible = true; reader.update(from: longInput)
                    var previous = began, gaps = [Double]()
                    for _ in 0..<40 {
                        await settle(16)
                        let now = ProcessInfo.processInfo.systemUptime; gaps.append((now - previous) * 1000); previous = now
                    }
                    observations[name + "OpenSchedulingGapsMilliseconds"] = gaps
                    try check(name + "MarginOpens", controller.notePositions.marginWidth > 250)
                    for page in [103, 104, 105, longDocument.pageCount] {
                        controller.command(.jump(page)); await settle(250)
                        try check(name + "Page\(page)HasMargin", controller.notePositions.surfaces.contains { $0.id == page && $0.frame.width > 250 && $0.noteIDs == (page == 104 ? ["long-note"] : []) })
                        record(name + "Page\(page)", pdf: longPDF)
                    }
                    longInput.noteMarginVisible = false; reader.update(from: longInput); await settle(650)
                    try check(name + "CloseClearsMargin", controller.notePositions.surfaces.isEmpty && controller.notePositions.marginWidth == 0)
                }
                try check("LongBookSourceBytesUnchanged", try Data(contentsOf: longSource) == longBytes)
            }
            reader.shutdown()
        } catch let failure {
            error = failure.localizedDescription
            if let pdf = descendants(reader, PDFView.self).first, let document = pdf.document {
                record("Failure", pdf: pdf)
                observations["FailureNativePages"] = (0..<min(5, document.pageCount)).map { index in
                    let page = document.page(at: index)!
                    return ["page": index + 1, "class": NSStringFromClass(type(of: page)), "documentClass": page.document.map { NSStringFromClass(type(of: $0)) } ?? "nil", "ownerMatches": page.document === document, "ratio": (page.document as? PDFNoteGutterDocument)?.notePageGutters.widthRatio ?? -1, "source": NSStringFromRect(page.readingSourceBounds(for: .cropBox)), "display": NSStringFromRect(page.bounds(for: .cropBox)), "screen": NSStringFromRect(reader.convert(pdf.convert(page.bounds(for: .cropBox), from: page), from: pdf))] as [String: Any]
                }
            }
        }
        try? json(observations, "observations.json")
        try? json(["status": error == nil ? "passed" : "failed", "checks": checks, "error": error ?? "", "realNetworkRequests": 0, "originalLibraryUsed": false], "result.json")
        if let view = window?.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("final-window.png"))
        }
        NSApp.terminate(nil)
    }
}
@main struct Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        let runner = UniformNoteMarginHost(URL(fileURLWithPath: CommandLine.arguments[1]))
        app.setActivationPolicy(.regular); app.delegate = runner; app.run()
    }
}
