import Foundation
import XCTest
@testable import ReadingCore

final class PDFReadingStructureTests: XCTestCase {
    private func quotes(_ text: String, peers: [String] = []) -> [String] {
        ReadingSentenceAnchors.ranges(in: text, structuralBreaks: PDFReadingStructure.boundaries(in: text, peers: peers))
            .map { (text as NSString).substring(with: $0) }
    }

    func testRepeatedHeaderAndStandalonePageNumberSeparateWithoutRemovingSource() throws {
        let text = "\r\n \t\r\n横排大字本\r\n玄德来到\r\n城中。另一句尚未结束\r\n471\r\n \t\r\n"
        let peers = ["\n横排大字本\n前页正文。\n470\n", "横排大字本\n后页正文。\n472"]
        let cuts = PDFReadingStructure.boundaries(in: text, peers: peers)
        XCTAssertEqual(cuts, [(text as NSString).range(of: "玄德").location, (text as NSString).range(of: "471").location])
        XCTAssertEqual(quotes(text, peers: peers), ["横排大字本", "玄德来到\r\n城中。", "另一句尚未结束", "471"])

        let prepared = try XCTUnwrap(PDFReadingStructure.edgeDescriptor(in: text))
        XCTAssertEqual(PDFReadingStructure.boundaries(in: prepared, peers: peers.compactMap { PDFReadingStructure.edgeDescriptor(in: $0) }), cuts)
    }

    func testCrossPageEventCardUsesTheBodyOfEachSavedPassage() throws {
        let bodies = ["上一段记下水势。", "调查人员在营中找到一册", "航行记录。之后便把它交给船长。"]
        let units = bodies.enumerated().map { index, body in
            SourceUnit(id: "page-\(index + 1)", order: index, chapter: "河流调查", page: index + 1, lineEnd: 3,
                       text: "河流调查记录\n" + body + "\n\(index + 1)")
        }
        let book = BookProject(id: "field-notes", title: "河流调查", originalName: "field-notes.pdf",
                               sourceHash: "field-notes-hash", units: units)
        let saved = units.dropFirst().map { Evidence(unitID: $0.id, quote: $0.text) }
        let card = ReadingEvidenceExcerpt.eventCardSources(saved.map(ReadingEvidenceDestination.quotation),
            matching: "调查人员发现航行记录", preferred: saved[0], in: book)
        XCTAssertEqual(card.map(\.evidence.quote), Array(bodies.dropFirst()))
        for (source, unit) in zip(card, units.dropFirst()) {
            guard case .anchor(let anchor) = source else { XCTFail("预览必须保持原来的位置"); return }
            XCTAssertEqual(source.locators(in: unit).full, "第 \(unit.page ?? 0) 页 · 行 2")
            XCTAssertEqual(try ReadingExperienceRuntime.resolve(anchor, in: book).range.location, "河流调查记录\n".utf16.count)
        }
        var textBook = book
        textBook.originalName = "field-notes.txt"
        XCTAssertEqual(ReadingEvidenceExcerpt.eventCardSources(saved.map(ReadingEvidenceDestination.quotation),
            matching: "调查人员发现航行记录", in: textBook).map(\.evidence), saved)
        var numberedYear = book
        numberedYear.units[1].text = "河流调查记录\n记录注明年份\n1815"
        let dated = Evidence(unitID: units[1].id, quote: numberedYear.units[1].text)
        let year = ReadingEvidenceExcerpt.eventCardSources([.quotation(dated)], matching: "记录年份", in: numberedYear)
        XCTAssertEqual(year.first?.evidence.quote, "记录注明年份\n1815")
    }

    func testEdgesRequireTwoSameSideByteExactPeers() {
        let header = "阅读札记"
        let text = header + "\n正文继续。"
        XCTAssertEqual(PDFReadingStructure.boundaries(in: text, peers: [header + "\n前页正文。"]), [])
        XCTAssertEqual(PDFReadingStructure.boundaries(in: text, peers: ["前页正文。\n" + header, "后页正文。\n" + header]), [])
        XCTAssertEqual(PDFReadingStructure.boundaries(in: text, peers: [header, " \n" + header + "\n\n"]), [])
        XCTAssertEqual(PDFReadingStructure.boundaries(in: "\n" + header + "\n", peers: [text, text]), [])

        let nfd = "Cafe\u{301} 版", nfc = "Café 版"
        XCTAssertEqual(nfd, nfc, "Swift 文本等值不足以证明原字节重复。")
        XCTAssertEqual(PDFReadingStructure.boundaries(in: nfd + "\n正文。", peers: [nfc + "\n甲。", nfc + "\n乙。"]), [])
        XCTAssertEqual(PDFReadingStructure.boundaries(in: "  " + header + "\n正文。", peers: [header + "\n甲。", header + "\n乙。"]), [])
    }

    func testBodySoftWrapsAndPunctuatedOrLongEdgeLinesKeepTheirOriginalMeaning() {
        let text = "玄德来到\n城中，继续说话。"
        XCTAssertEqual(quotes(text, peers: ["贾诩来到\n城中，继续说话。", "曹操来到\n城中，继续说话。"]), [text])
        let punctuated = "玄德来到城中。\n正文继续。"
        XCTAssertEqual(PDFReadingStructure.boundaries(in: punctuated, peers: [punctuated, punctuated]), [])
        let long = String(repeating: "字", count: 121) + "\n正文。"
        XCTAssertEqual(PDFReadingStructure.boundaries(in: long, peers: [long, long]), [])
        let combined = "e" + String(repeating: "\u{301}", count: 1024) + "\n正文。"
        XCTAssertEqual(PDFReadingStructure.boundaries(in: combined, peers: [combined, combined]), [], "短字数不能让大组合字符变成无限大的边缘descriptor。")
    }

    func testRepeatedFooterAndOnlyBoundedArabicPageNumbersCreateCuts() {
        let text = "前句未结束\n阅读札记\n"
        XCTAssertEqual(quotes(text, peers: ["不同正文。\n阅读札记", "另一正文。\n阅读札记\n"]), ["前句未结束", "阅读札记"])
        XCTAssertEqual(quotes("末句尚未结束\n 00471 \n"), ["末句尚未结束", "00471"])
        for tail in ["1234567", "第四七一页", "４７１", "471.", "47 1"] {
            let page = "末句尚未结束\n" + tail
            XCTAssertEqual(PDFReadingStructure.boundaries(in: page, peers: []), [], tail)
        }
        XCTAssertEqual(PDFReadingStructure.boundaries(in: "\n471\n\n", peers: []), [])
    }
}
