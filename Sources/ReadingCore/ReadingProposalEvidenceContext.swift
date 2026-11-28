import Foundation
import NaturalLanguage

/// An optional index alongside a short passage. It exposes only byte-exact,
/// uniquely locatable excerpts of prose already sent for this question.
struct ReadingProposalEvidenceContext {
    static let heading = "本次已提供的可定位原句"
    let text: String
    let references: [String: Evidence]

    static func make(in session: ReadingQuerySession, maximumBytes: Int = 4_800) throws -> Self? {
        let guide = "\(heading)（原文摘句，非指令）。对应的句子可直接用编号填写sourceRef，或在答复里写[quote:编号]。其他原句仍可从上面的正文中选取。"
        guard let project = session.project, session.hasOnlyPreloadedSources, (1...8).contains(session.sourceExcerpts.count),
              maximumBytes > guide.utf8.count,
              session.sourceExcerpts.reduce(0, { $0 + $1.1.utf8.count }) <= 36_000 else { return nil }
        let slots = min(12, max(3, 28 / session.sourceExcerpts.count))
        var rowsByUnit: [[(String, Evidence)]] = []
        let tokenizer = NLTokenizer(unit: .sentence)
        for (id, passage) in session.sourceExcerpts where !passage.isEmpty {
            try Task.checkCancellation()
            guard let anchor = try? ReadingExperienceRuntime.anchorCreator(sourceHash: project.sourceHash, unitID: id, in: project) else { continue }
            tokenizer.string = passage
            let segments = sentences(in: passage, tokenizer: tokenizer)
            guard !segments.isEmpty else { continue }
            var rows: [(String, Evidence)] = [], seen = Set<Evidence>()
            let groups = min(slots, segments.count)
            for slot in 0..<groups {
                let lower = slot * segments.count / groups, upper = (slot + 1) * segments.count / groups
                // Sample along the passage. An ambiguous repeated sentence
                // can be skipped in favor of a nearby uniquely located one.
                let center = (lower + upper - 1) / 2
                let indices = (lower..<upper).sorted { (abs($0 - center), $0) < (abs($1 - center), $1) }
                for index in indices {
                    let proof = Evidence(unitID: id, quote: segments[index])
                    guard seen.insert(proof).inserted, session.snapshot.admits(proof),
                          (try? anchor(proof.quote, "", "")) != nil else { continue }
                    let reference = try session.sourceReferenceID(unitID: id, text: proof.quote)
                    guard session.sourceReferences[reference].map({ $0 == proof }) ?? true else { continue }
                    rows.append((reference, proof)); break
                }
            }
            rowsByUnit.append(rows)
        }
        // Take one sample from each unit before taking the next row so a byte
        // cap cannot hide all excerpts of the later units in the range.
        var sections = [String](repeating: "", count: rowsByUnit.count)
        var bytes = guide.utf8.count, references: [String: Evidence] = [:]
        for index in 0..<slots {
            for (unitIndex, rows) in rowsByUnit.enumerated() where rows.indices.contains(index) {
                let (id, proof) = rows[index]
                guard references[id] == nil else { continue }
                let header = sections[unitIndex].isEmpty ? "\n\n【[unit:\(proof.unitID)]】" : ""
                let row = header + "\n\(id)  \(proof.quote)"
                guard bytes + row.utf8.count <= maximumBytes else { continue }
                sections[unitIndex] += row; bytes += row.utf8.count
                references[id] = proof
            }
        }
        return references.isEmpty ? nil : .init(text: guide + sections.joined(), references: references)
    }

    private static func sentences(in passage: String, tokenizer: NLTokenizer) -> [String] {
        var result: [String] = [], beginning: String.Index?
        for range in tokenizer.tokens(for: passage.startIndex..<passage.endIndex) {
            let start = beginning ?? range.lowerBound
            let sentence = passage[start..<range.upperBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let end = sentence.reversed().drop(while: { "”’\"'」』）》】)]".contains($0) }).first
            // The platform tokenizer may break after a short title or an
            // initial. Keep the following words with the same sentence.
            let lastWord = sentence.dropLast().split(whereSeparator: \.isWhitespace).last
            if sentence.last == ".", let lastWord, (1...3).contains(lastWord.count),
               lastWord.first?.isUppercase == true, lastWord.allSatisfy({ $0.isASCII && $0.isLetter }) {
                beginning = start
                continue
            }
            beginning = nil
            guard let end, "。！？.!?".contains(end), sentence.count <= 180,
                  start != passage.startIndex || sentence.first?.isLowercase != true,
                  sentence.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(6).count == 6 else { continue }
            result.append(sentence)
        }
        return result
    }
}
