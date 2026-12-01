import Foundation

/// Rank short passages inside already admitted evidence. A lexical match
/// prioritizes an excerpt for reading; it makes no claim about what it proves.
enum ReadingWorkbenchExcerpts {
    struct Edge {
        let edge: CompositionEdge
        let partID: String
        let from: String
        let to: String
    }

    static func comparisonCards(for question: String, edges: [Edge]) throws -> [ReadingWorkbenchCard] {
        let query = normalized(String(question.prefix(1_200)))
        let queryTerms = terms(query)
        var seen = Set<String>()
        let unique = edges.filter { seen.insert($0.edge.id).inserted }
        let namedEndpoints = unique.filter {
            let from = normalized($0.from), to = normalized($0.to)
            return !from.isEmpty && !to.isEmpty && query.contains(from) && query.contains(to)
        }
        let candidates = namedEndpoints.count >= 2 ? namedEndpoints : unique
        var ranked: [(index: Int, hits: Int)] = []
        for (index, candidate) in candidates.enumerated() {
            let hits = terms(normalized(candidate.edge.label)).intersection(queryTerms).count
            if hits > 0 { ranked.append((index, hits)) }
        }
        ranked.sort { $0.hits == $1.hits ? $0.index < $1.index : $0.hits > $1.hits }
        let selected: [Edge]
        if (2...3).contains(namedEndpoints.count) { selected = namedEndpoints }
        else if ranked.count >= 2 { selected = ranked.prefix(3).map { candidates[$0.index] } }
        else if (2...3).contains(unique.count) { selected = unique }
        else { return [] }

        let sharedTerms = selected.reduce(into: queryTerms) { $0.formUnion(terms(normalized($1.edge.label))) }
        return try selected.compactMap { candidate -> ReadingWorkbenchCard? in
            try Task.checkCancellation()
            let edge = candidate.edge
            let proofs = passages(from: edge.evidence, matching: edge.label, relatedTerms: sharedTerms, limit: selected.count > 2 ? 2 : 3)
            guard !proofs.isEmpty else { return nil }
            let target = ReadingQuerySession.graphTarget(partID: candidate.partID, from: candidate.from, to: candidate.to, label: edge.label)
            return .init(partID: candidate.partID, title: "\(target.title)｜连线ID: \(edge.id)", reference: .connection(edge.id),
                         summary: edge.label, evidence: proofs)
        }
    }

    static func passages(from evidence: [Evidence], matching title: String, relatedTerms: Set<String> = [], limit: Int = 2) -> [Evidence] {
        var units = Set<String>()
        return rankedPassages(from: evidence, matching: title, relatedTerms: relatedTerms)
            .filter { units.insert($0.proof.unitID).inserted }.prefix(limit).map(\.proof)
    }

    static func rankedPassages(from evidence: [Evidence], matching title: String, relatedTerms: Set<String> = [], maximumCandidates: Int = 16)
        -> [(index: Int, proof: Evidence, score: Int)] {
        let labelTerms = passageTerms(in: title)
        var passages: [(index: Int, proof: Evidence, score: Int)] = []
        for (index, proof) in evidence.prefix(maximumCandidates).enumerated() {
            if let (fragment, score) = excerpt(of: proof, labelTerms: labelTerms, queryTerms: relatedTerms) {
                passages.append((index, fragment, score))
            }
        }
        passages.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        return passages
    }

    private static func excerpt(of proof: Evidence, labelTerms: Set<String>, queryTerms: Set<String>) -> (Evidence, Int)? {
        let text = String(proof.quote.prefix(12_000))
        guard !text.isEmpty else { return nil }
        func score(_ text: String) -> Int {
            let words = passageTerms(in: text)
            return 3 * words.intersection(labelTerms).count + words.intersection(queryTerms).count
        }
        if text.count <= 180 { return (proof, score(text)) }
        var starts = [text.startIndex], index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            text.formIndex(after: &index)
            if "。！？；!?;".contains(character) || character == "." && (index == text.endIndex || text[index].isWhitespace) {
                while index < text.endIndex, text[index].isWhitespace || "”’」』）)\"".contains(text[index]) { text.formIndex(after: &index) }
                if index < text.endIndex { starts.append(index) }
            }
        }
        var best = "", bestScore = -1
        for (index, start) in starts.enumerated() {
            let cap = text.index(start, offsetBy: 160, limitedBy: text.endIndex) ?? text.endIndex
            for end in (starts.dropFirst(index + 1).prefix(4) + [text.endIndex]).filter({ $0 <= cap }).prefix(4) {
                consider(String(text[start..<end]))
            }
            if index + 1 == starts.count || starts[index + 1] > cap { consider(String(text[start..<cap])) }
        }
        func consider(_ candidate: String) {
            let fragment = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fragment.isEmpty else { return }
            let rank = score(fragment)
            if rank > bestScore || rank == bestScore && fragment.count < best.count { best = fragment; bestScore = rank }
        }
        return best.isEmpty ? nil : (.init(unitID: proof.unitID, quote: best), bestScore)
    }

    static func passageTerms(in text: String) -> Set<String> {
        terms(normalized(text))
    }

    private static func normalized(_ text: String) -> String {
        (text.applyingTransform(.init("Traditional-Simplified"), reverse: false) ?? text)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func terms(_ text: String) -> Set<String> {
        var words = Set<String>(), latin = "", previous: Character?
        for character in text {
            if character.unicodeScalars.contains(where: { (0x3400...0x9FFF).contains($0.value) }) {
                if latin.count > 2 { words.insert(latin) }
                latin = ""
                if let previous { words.insert(String([previous, character])) }
                previous = character
            } else if !character.isNewline || previous == nil {
                if character.isLetter || character.isNumber { latin.append(character) }
                else { if latin.count > 2 { words.insert(latin) }; latin = "" }
                previous = nil
            }
        }
        if latin.count > 2 { words.insert(latin) }
        return words
    }
}
