import Foundation
import CoreFoundation

/// Diagnostics describe only the model's own bounded argument text. They do
/// not repair it, read book data, or grant permission to execute a tool.
struct ReadingToolArgumentError: LocalizedError {
    let issues: [[String: Any]]
    let rawArguments: Data?
    var errorDescription: String? { "工具参数有格式错误；请按位置局部修正，已保存成果保留。" }
}

enum ReadingToolArguments {
    static func parseReview(_ raw: String, maximumBytes: Int, repairClosingSuffix: Bool = false) throws -> [String: Any] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let data: Data
        if let first = text.firstIndex(where: \.isNewline), let last = text.lastIndex(where: \.isNewline), first < last,
           ["```", "```json"].contains(text[..<first].trimmingCharacters(in: .whitespaces).lowercased()),
           text[text.index(after: last)...] == "```" {
            data = Data(text[text.index(after: first)..<last].utf8)
        } else {
            data = Data(text.utf8)
        }
        do { return try parse(data, maximumBytes: maximumBytes) }
        catch let issue as ReadingToolArgumentError {
            // Read-only callers may reuse the proposed suffix edit. Check the
            // candidate with the same duplicate-key and size checks.
            guard repairClosingSuffix, let edit = (issue.issues.first?["suggestedTextEdits"] as? [[String: String]])?.first,
                  let before = edit["before"], let after = edit["after"],
                  data.suffix(before.utf8.count).elementsEqual(before.utf8) else { throw issue }
            var candidate = Data(data.dropLast(before.utf8.count))
            candidate.append(contentsOf: after.utf8)
            return try parse(candidate, maximumBytes: maximumBytes)
        }
    }

    static func parse(_ data: Data, maximumBytes: Int) throws -> [String: Any] {
        guard data.count <= maximumBytes else { throw ReadingError.invalid("工具参数超过大小上限，未执行。") }
        let value: Any
        do { value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
        catch {
            let text = String(decoding: data, as: UTF8.self)
            var issue: [String: Any] = ["kind": "json_syntax", "reason": "参数不是完整的JSON；只修正标点或受影响的短文字，不重做已保存资料。"]
            if let mismatch = delimiterMismatch(Array(data)) {
                let prefix = String(decoding: data.prefix(mismatch.offset), as: UTF8.self)
                issue["line"] = prefix.filter { $0 == "\n" }.count + 1
                issue["column"] = (prefix.split(separator: "\n", omittingEmptySubsequences: false).last?.unicodeScalars.count ?? 0) + 1
                issue["expected"] = mismatch.expected
                issue["actual"] = mismatch.offset < data.count ? String(UnicodeScalar(data[data.startIndex + mismatch.offset])) : "end_of_input"
                // String indices keep Unicode intact, including near an EOF.
                let end = text.index(text.startIndex, offsetBy: min(prefix.count, text.count))
                let start = text.index(end, offsetBy: -min(96, text.distance(from: text.startIndex, to: end)))
                issue["near"] = String(text[start...].prefix(160))
            } else {
                let reason = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
                issue["reason"] = String((reason ?? "JSON标点、引号或值不完整；请检查原始参数。").prefix(240))
                issue["near"] = String(text.suffix(160))
            }
            if let edit = closingTextEdit(data) { issue["suggestedTextEdits"] = [edit] }
            throw ReadingToolArgumentError(issues: [issue], rawArguments: data)
        }
        guard let object = value as? [String: Any] else {
            throw ReadingToolArgumentError(issues: [["kind": "root_type", "path": "", "expected": "object", "actualType": jsonType(value)]], rawArguments: data)
        }
        if let duplicate = duplicateKey(Array(data)) {
            let prefix = String(decoding: data.prefix(duplicate.offset), as: UTF8.self)
            let text = String(decoding: data, as: UTF8.self)
            let end = text.index(text.startIndex, offsetBy: prefix.count)
            let start = text.index(end, offsetBy: -min(96, prefix.count))
            throw ReadingToolArgumentError(issues: [["kind": "duplicate_key", "key": duplicate.key,
                "line": prefix.filter { $0 == "\n" }.count + 1,
                "column": (prefix.split(separator: "\n", omittingEmptySubsequences: false).last?.unicodeScalars.count ?? 0) + 1,
                "near": String(text[start...].prefix(160)),
                "reason": "同一对象出现重复键；未按最后一个值覆盖。请用textEdits只保留该键需要的一个值，其他内容保留。"]], rawArguments: data)
        }
        return object
    }

    /// Foundation validates the grammar first, but silently collapses duplicate
    /// keys. Scan the valid text before it can reach any host mutation. A
    /// string followed by ':' is a key; strings in values are never inspected.
    private static func duplicateKey(_ bytes: [UInt8]) -> (offset: Int, key: String)? {
        var frames: [Set<String>?] = [], index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 123 { frames.append(Set<String>()) }
            else if byte == 91 { frames.append(nil) }
            else if byte == 125 || byte == 93 { frames.removeLast() }
            else if byte == 34 {
                let start = index
                var escaped = false
                index += 1
                while index < bytes.count && bytes[index] != 34 {
                    if bytes[index] == 92 { escaped = true; index += 1 }
                    index += 1
                }
                var next = index + 1
                while next < bytes.count && [UInt8(32),9,10,13].contains(bytes[next]) { next += 1 }
                if next < bytes.count && bytes[next] == 58, let frame = frames.indices.last, var keys = frames[frame] {
                    let key: String
                    if escaped {
                        guard let decoded = try? JSONSerialization.jsonObject(with: Data(bytes[start...index]), options: [.fragmentsAllowed]) as? String else { return nil }
                        key = decoded
                    } else { key = String(decoding: bytes[(start + 1)..<index], as: UTF8.self) }
                    if !keys.insert(key).inserted { return (start, key) }
                    frames[frame] = keys
                }
            }
            index += 1
        }
        return nil
    }

    /// Offer only a closing-delimiter suffix replacement that Foundation can
    /// already parse. No keys, values, names, quotes or source text are added.
    /// Tools receive this only as a suggestion for an explicit repair call.
    private static func closingTextEdit(_ data: Data) -> [String: String]? {
        let bytes = Array(data)
        var tail = bytes.count
        while tail > 0, [UInt8(125),93,32,9,10,13].contains(bytes[tail-1]) { tail -= 1 }
        guard bytes.count - tail <= 128 else { return nil }
        var stack = [UInt8](), quoted = false, escaped = false
        for byte in bytes.prefix(tail) {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
            } else if byte == 34 { quoted = true }
            else if byte == 123 { stack.append(125) }
            else if byte == 91 { stack.append(93) }
            else if byte == 125 || byte == 93 {
                guard stack.popLast() == byte else { return nil }
            }
        }
        guard !quoted, !stack.isEmpty, stack.count <= 128 else { return nil }
        let prefix = String(decoding: bytes.prefix(tail), as: UTF8.self)
        let closing = String(decoding: stack.reversed(), as: UTF8.self)
        let candidate = prefix + closing
        guard let object = try? JSONSerialization.jsonObject(with: Data(candidate.utf8)), object is [String: Any] else { return nil }
        let original = String(decoding: data, as: UTF8.self), context = String(prefix.suffix(96))
        let before = context + String(decoding: bytes.dropFirst(tail), as: UTF8.self)
        guard !before.isEmpty, let match = original.range(of: before, options: .literal),
              original.range(of: before, options: .literal, range: original.index(after: match.lowerBound)..<original.endIndex) == nil else { return nil }
        return ["before": before, "after": context + closing]
    }

    /// A delimiter hint, not a second JSON parser. Foundation remains the
    /// authority for numbers, escapes, separators and all other grammar.
    private static func delimiterMismatch(_ bytes: [UInt8]) -> (offset: Int, expected: String)? {
        var stack: [UInt8] = [], quoted = false, escaped = false
        for (index, byte) in bytes.enumerated() {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            if byte == 34 { quoted = true; continue }
            if byte == 123 { stack.append(125) }
            else if byte == 91 { stack.append(93) }
            else if byte == 125 || byte == 93 {
                guard let next = stack.last else { return (index, "end_of_input") }
                guard next == byte else { return (index, String(UnicodeScalar(next))) }
                stack.removeLast()
            }
        }
        if quoted { return (bytes.count, "\"") }
        if let next = stack.last { return (bytes.count, String(UnicodeScalar(next))) }
        return nil
    }

    static func decoding(_ error: DecodingError, original: [String: Any], prefix: [String]) -> ReadingToolArgumentError {
        let keys: [CodingKey], expected: String, reason: String
        switch error {
        case let .typeMismatch(type, context): keys = context.codingPath; expected = String(describing: type); reason = context.debugDescription
        case let .valueNotFound(type, context): keys = context.codingPath; expected = String(describing: type); reason = context.debugDescription
        case let .keyNotFound(key, context): keys = context.codingPath + [key]; expected = "required field"; reason = context.debugDescription
        case let .dataCorrupted(context): keys = context.codingPath; expected = "valid declared value"; reason = context.debugDescription
        @unknown default: keys = []; expected = "valid declared value"; reason = "参数无法解码。"
        }
        let tokens = prefix + keys.map { $0.intValue.map(String.init) ?? $0.stringValue }
        var current: Any? = original
        for token in tokens {
            if let object = current as? [String: Any] { current = object[token] }
            else if let array = current as? [Any], let index = Int(token), array.indices.contains(index) { current = array[index] }
            else { current = nil; break }
        }
        let pointer = tokens.map { "/" + $0.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1") }.joined()
        return .init(issues: [["kind": "field_decode", "path": pointer, "expected": expected,
            "actualType": current.map(jsonType) ?? "missing", "reason": String(reason.prefix(300))]], rawArguments: nil)
    }

    private static func jsonType(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if value is [String: Any] { return "object" }
        if value is [Any] { return "array" }
        if value is String { return "string" }
        if let number = value as? NSNumber { return CFGetTypeID(number) == CFBooleanGetTypeID() ? "boolean" : "number" }
        return "unknown"
    }
}
