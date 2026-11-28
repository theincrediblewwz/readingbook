import Foundation
import CryptoKit
import XCTest
@testable import ReadingCore

final class BookDigestTests: XCTestCase {
    private func legacy(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func testStandardSHA256VectorsKeepLeadingZerosAndLowercase() throws {
        for (data, expected) in [
            (Data(), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            (Data("abc".utf8), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
            (Data(repeating: 97, count: 1_000_000), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        ] {
            XCTAssertEqual(try BookImporter.sha256(data), expected)
        }
    }

    func testDigestSpellingMatchesLegacyForBinaryAndLiteralUnicodeBytes() throws {
        let allBytes = Data((0...255).map(UInt8.init))
        var values = [allBytes, Data("原文/\\\"\n\t🙂é".utf8), Data("原文/\\\"\n\t🙂e\u{301}".utf8)]
        for length in [0, 1, 31, 32, 55, 56, 63, 64, 65, 127, 255, 256, 4096, 65536] {
            values.append(Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 73 &+ length) }))
        }
        for data in values {
            let digest = try BookImporter.sha256(data)
            XCTAssertEqual(digest, legacy(data))
            XCTAssertEqual(digest.utf8.count, 64)
            XCTAssertTrue(digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) })
        }
        XCTAssertNotEqual(try BookImporter.sha256(values[1]), try BookImporter.sha256(values[2]), "Literal source bytes must not be Unicode-normalized")
    }

    func testChatScopeIdentityStillMatchesSavedLegacyJSONWithNotesAndSlices() throws {
        var book = BookProject(id: "书/\\\"🙂", title: "范围", originalName: "书.txt", sourceHash: "原始hash", units: [
            .init(id: "u/é", order: 0, chapter: "章", page: 1, text: "刘备与关羽同行。\n原句🙂"),
            .init(id: "u2", order: 1, chapter: "章二", page: 2, text: "后来曹操出现。")])
        var note = DocumentRecord(id: "note/🙂", title: "笔记", relativePath: "docs/n.md")
        note.updatedAt = Date(timeIntervalSince1970: 1700000000.125); book.documents = [note]
        for scope in [ReadingQueryScope.book, .page, .selection, .readSoFar, .notes] {
            let context = ReadingContext(unitID: "u/é", selectedText: "刘备与关羽同行。", page: 1)
            let snapshot = try ReadingQuerySnapshot.freeze(scope: scope, in: book, context: context, appendedDocumentIDs: [note.id])
            let current = try ReadingChatContext(snapshot: snapshot, avoidsSpoilers: true)
            var payload: [String: Any] = ["scope": (scope == .readSoFar ? ReadingQueryScope.book : scope).rawValue,
                "sourceHash": snapshot.sourceHash, "sources": snapshot.sources.map { ["id": $0.unitID, "hash": legacy(Data($0.text.utf8))] },
                "documents": snapshot.documents.map { ["id": $0.id, "updatedAt": $0.updatedAt.timeIntervalSince1970] as [String: Any] }]
            if scope == .selection { payload["sourceRanges"] = snapshot.sources.compactMap(\.sourceRange).map { ["id": $0.unitID, "start": $0.startUTF16, "end": $0.endUTF16] as [String: Any] } }
            XCTAssertEqual(current.scopeFingerprint, legacy(try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])))
            let decoded = try JSONDecoder().decode(ReadingChatContext.self, from: JSONEncoder().encode(current))
            XCTAssertEqual(decoded, current)
        }
    }
}
