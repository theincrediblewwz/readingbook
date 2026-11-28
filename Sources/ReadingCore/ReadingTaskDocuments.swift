import Foundation

extension ReadingQuerySession {
    /// Creation is established by BOTH this task's successful host operation and
    /// its canonical transaction receipt. Model IDs and pending drafts grant no access.
    mutating func refreshTaskDocuments(in fresh: BookProject) {
        let operations = Set(hostReceipts.compactMap { value -> String? in
            guard let row = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
                  row["applied"] as? Bool == true else { return nil }
            return row["operationID"] as? String
        })
        let receipts = (fresh.controlledChanges?.receipts ?? []).filter {
            $0.originBookID == snapshot.bookID && operations.contains($0.operationID) && $0.undoneAt == nil
        }.sorted { $0.createdAt < $1.createdAt }
        let created = receipts.reduce(into: Set<String>()) { $0.formUnion($1.createdDocumentIDs) }
            .subtracting(initialDocumentIDs).intersection(fresh.activeDocuments.map(\.id))
        var hashes: [String: String] = [:]
        for receipt in receipts {
            for document in receipt.documents where created.contains(document.documentID) {
                hashes[document.documentID] = document.afterHash
            }
        }
        for id in Set(taskDocumentHashes.keys).union(hashes.keys) where taskDocumentHashes[id] != hashes[id] {
            invalidateTaskDocument(id)
        }
        taskDocumentHashes = hashes
    }

    /// Return a small VERIFIED excerpt of this task's saved output in the save
    /// receipt. Reading it is not reading the book, and never increases coverage.
    /// A long output retains an exact hash and continuation offset for later reads.
    mutating func receiptWithSavedDocuments(_ receipt: String, maximumBytes: Int) async throws -> String {
        guard var result = try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any],
              result["applied"] as? Bool == true, let operationID = result["operationID"] as? String,
              let canonical = project?.controlledChanges?.receipts.first(where: {
                  $0.operationID == operationID && $0.originBookID == snapshot.bookID && $0.undoneAt == nil
              }) else { return receipt }
        var rows: [[String: Any]] = [], excerpts: [(String, String)] = []
        let targets = canonical.documents.filter { taskDocumentHashes[$0.documentID] == $0.afterHash }
        for target in targets.prefix(4) {
            guard let document = readableDocuments.first(where: { $0.id == target.documentID }),
                  maximumBytes - receipt.utf8.count > 1000 else { continue }
            do {
                let body = try await load(document)
                let slice = try readSlice(body, ["length": 1800], min(6500, maximumBytes - receipt.utf8.count - 300),
                    metadata: ["id": document.id, "title": document.title, "hash": target.afterHash,
                               "citation": "[doc:\(document.id)]", "basis": "task_saved_document"])
                let row = try JSONSerialization.jsonObject(with: Data(slice.result.utf8)) as! [String: Any]
                var candidate = result
                candidate["savedDocuments"] = rows + [row]
                candidate["savedDocumentsOmitted"] = targets.count - rows.count - 1
                guard try json(candidate).utf8.count <= maximumBytes else { continue }
                rows.append(row)
                if !slice.text.isEmpty { excerpts.append((document.id, slice.text)) }
            } catch {
                try QueryBudget.propagateControl(error)
                // The save already succeeded. A readback failure must not turn
                // it into a failed write or expose an unverified body.
                continue
            }
        }
        guard !rows.isEmpty else { return receipt }
        result["savedDocuments"] = rows
        result["savedDocumentsOmitted"] = targets.count - rows.count
        let value = try json(result)
        guard value.utf8.count <= maximumBytes else { return receipt }
        documentExcerpts.append(contentsOf: excerpts)
        return value
    }
}
