import Foundation

extension ReadingQuerySession {
    func sourceReadTarget(_ requested: String) throws -> QuerySourceSlice {
        if let exact = snapshot.sourceSlice(id: requested) { return exact }
        if requested.hasPrefix("[unit:"), requested.hasSuffix("]"),
           let exact = snapshot.sourceSlice(id: String(requested.dropFirst(6).dropLast())) { return exact }
        var label = requested.trimmingCharacters(in: .whitespaces)
        if label.hasPrefix("PDF "), snapshot.sourceIsPDF {
            label = label.dropFirst(4).trimmingCharacters(in: .whitespaces)
        }
        let digits = label.hasPrefix("第") && label.hasSuffix("页")
            ? String(label.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) : label
        if !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }), let page = Int(digits), page > 0 {
            let matches = snapshot.sources.filter { $0.page == page }
            if matches.count == 1 { return matches[0] }
            if !matches.isEmpty {
                let ids = matches.prefix(4).map { "[unit:\($0.unitID)]" }.joined(separator: "、")
                throw invalid("第\(page)页在本次范围包含多个原文单元，请使用具体ID：" + ids)
            }
        }
        throw invalid("原文ID不在本次冻结范围内。可用已提供原文标题中的完整ID；仍不清楚时再查当前目录。")
    }

    func sourceReadLength(_ arguments: [String: Any], fallback: Int) throws -> (value: Int, limited: Bool) {
        let requested = try number(arguments, "length", fallback: fallback, maximum: Int.max - 4096, minimum: 1)
        return (min(requested, 12_000), requested > 12_000)
    }

    func sourceReuseMessage(_ ids: [String]) -> String {
        "已在本次实际发送的上下文中提供完整的获准原文：" + ids.map { "[unit:\($0)]" }.joined(separator: "、")
            + "。请直接引用已有正文，缺少其他原文时再读。"
    }

    /// All requested identities must resolve inside the frozen scope. Newly
    /// delivered pages share a byte/character budget and retain real offsets.
    mutating func readSourceBatch(_ arguments: [String: Any], maximumBytes cap: Int) throws -> String {
        guard let ids = arguments["ids"] as? [String], (1...8).contains(ids.count),
              Set(ids).count == ids.count, ids.allSatisfy({ !$0.isEmpty && $0.count <= 400 && !$0.contains("\n") && !$0.contains("\r") }),
              Set(arguments.keys).isSubset(of: ["ids", "length"]) else {
            throw invalid("批量原文需1至8个不重复的ids，与id二选一；从各页开头读，局部续读或核hash用单个id/offset。")
        }
        let length = try sourceReadLength(arguments, fallback: 12_000)
        var remainingCharacters = length.value
        let targets = try ids.map(sourceReadTarget)
        guard Set(targets.map(\.unitID)).count == targets.count else { throw invalid("批量原文含指向同一单元的页码与ID，请保留一个。") }
        let reused = targets.map(\.unitID).filter(completeSourcesOnWire.contains)
        let sources = targets.filter { !completeSourcesOnWire.contains($0.unitID) }
        let remainingIDs = sources.map(\.unitID)
        var reuse: [String: Any] = [:]
        if !reused.isEmpty { reuse = ["reusedIDs": reused, "message": sourceReuseMessage(reused)] }
        if length.limited { reuse["appliedLength"] = length.value }
        var items = [[String: Any]](), fragments = [(String, String)](), consumed = 0, truncated = false
        func envelope(_ items: [[String: Any]], consumed: Int, partial: Bool) -> [String: Any] {
            ["ok": true, "items": items, "remainingIDs": Array(remainingIDs.dropFirst(consumed)),
             "partial": partial || consumed < sources.count, "bodyProvided": !items.isEmpty,
             "budgetLimited": items.isEmpty && reused.isEmpty && consumed < sources.count]
                .merging(reuse) { _, value in value }
        }
        for (offset, source) in sources.enumerated() {
            try Task.checkCancellation()
            guard remainingCharacters > 0 else { break }
            // Complete metadata and the still-unread ID list are inside the
            // budget. Two safety bytes cover the comma and true -> false when
            // the final row completes the whole requested batch.
            let overhead = try json(envelope(items, consumed: offset + 1, partial: true)).utf8.count
            let available = cap - overhead - 2
            guard available > 0 else { break }
            let slice: (text: String, result: String)
            do {
                slice = try readSlice(source.text, ["length": remainingCharacters], available,
                    metadata: ["ok": true, "id": source.unitID, "citation": "[unit:\(source.unitID)]",
                               "locator": source.locator, "hash": source.textHash, "scope": snapshot.scope.rawValue])
            } catch let error as ReadingError {
                // Input length and every ID were already validated. At this
                // point readSlice can fail only to fit a whole character plus
                // its metadata. Leave the unit unread, rather than discarding
                // preceding actual fragments or granting this page.
                if items.isEmpty { throw error }
                break
            }
            let row = try JSONSerialization.jsonObject(with: Data(slice.result.utf8)) as! [String: Any]
            let partial = row["nextOffset"] is Int
            let candidate = items + [row]
            guard try json(envelope(candidate, consumed: offset + 1, partial: partial)).utf8.count <= cap else { break }
            items = candidate; consumed = offset + 1; truncated = partial
            remainingCharacters -= slice.text.count
            if !slice.text.isEmpty { fragments.append((source.unitID, slice.text)) }
            if partial { break }
        }
        let result = try json(envelope(items, consumed: consumed, partial: truncated))
        guard result.utf8.count <= cap else {
            return try json(["ok": false, "budgetLimited": true, "message": "剩余空间不足以返回批读的单元定位；请缩短ids列表。"])
        }
        for id in reused { markToolSourceReference(id) }
        for (id, text) in fragments { recordSourceExcerpt(id, text: text) }
        return result
    }
}
