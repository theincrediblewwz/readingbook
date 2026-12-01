import Foundation

/// Expands the reader's shorthand citations without changing literal code,
/// mathematics or ordinary Markdown links. Explicit doc/unit/message URL aliases
/// are normalized through the same protected scanner. This is presentation-only.
public enum MarkdownReferenceLinks {
    /// A note may end inside a fenced code block. Close it at the old end of the document so the
    /// reader's code keeps its formatting and newly appended text and citations remain readable.
    static func appendSeparator(after markdown: String) -> String {
        guard !markdown.isEmpty else { return "" }
        let separator = markdown.hasSuffix("\n") ? "\n" : "\n\n"
        guard markdown.contains("```") || markdown.contains("~~~") else { return separator }
        var open: (marker: UInt8, count: Int)?
        for line in markdown.split(whereSeparator: \.isNewline) {
            _ = consumeFence(line, open: &open)
        }
        guard let open else { return separator }
        return (markdown.hasSuffix("\n") ? "" : "\n") + String(decoding: Array(repeating: open.marker, count: open.count), as: UTF8.self) + "\n\n"
    }

    /// Consume a delimiter or a line inside a top-level fenced block.
    static func consumeFence(_ line: Substring, open: inout (marker: UInt8, count: Int)?) -> Bool {
        let inside = open != nil
        let indent = line.prefix(while: { $0 == " " }).count
        guard indent <= 3, let first = line.dropFirst(indent).first, first == "`" || first == "~" else { return inside }
        let bytes = Array(line.utf8)
        guard let fence = fenceMarker(bytes, start: indent) else { return inside }
        let rest = bytes[fence.end...]
        if let current = open {
            if fence.marker == current.marker, fence.count >= current.count, rest.allSatisfy({ $0 == 9 || $0 == 32 }) { open = nil }
        } else if fence.marker != 96 || !rest.contains(96) {
            open = (fence.marker, fence.count)
        }
        return inside || open != nil
    }

    static func sourceQuotationURL(bookID: String, unitID: String, quote: String, anchor: SourceAnchor?) -> URL? {
        var url = URLComponents()
        url.scheme = "readingbook"; url.host = "book"; url.path = "/\(bookID)/unit/\(unitID)"
        var fields: [URLQueryItem] = [.init(name: "quote", value: quote)]
        if let anchor, let location = anchor.utf16Location, let length = anchor.utf16Length {
            fields += [.init(name: "anchor", value: anchor.id), .init(name: "location", value: String(location)),
                       .init(name: "length", value: String(length))]
        }
        url.queryItems = fields
        return url.url
    }

    static func markdownDestination(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }

    public static func render(_ source: String, bookID: String, compact: Bool = false, labelForReference: ((String, String) -> String?)? = nil) -> String {
        guard !bookID.isEmpty else { return source }
        return transform(normalizedCitationURLs(source), bookID: bookID, compact: compact, labelForReference: labelForReference)
    }

    /// Accept explicit citation aliases, preserving IDs byte for byte.
    /// Reuse the Markdown scanner so code, math and ordinary links stay literal.
    public static func normalizedCitationURLs(_ source: String) -> String {
        normalizedCitationURLs(source, includingCopiedPageLabels: false)
    }

    static func normalizedCitationURLs(_ source: String, includingCopiedPageLabels: Bool) -> String {
        guard ["](doc:", "](unit:", "](message:"].contains(where: source.contains)
            || includingCopiedPageLabels && source.contains(" · unit:") else { return source }
        return transform(source, bookID: nil, compact: false, labelForReference: nil, normalizeCopiedPageLabels: includingCopiedPageLabels)
    }

    /// Resolve model event markers through the host's allowlist. Unavailable
    /// destinations keep their readable label and never turn into a link.
    static func bindAnswerEventLinks(_ source: String, titles: [String: String] = [:],
                                     dateDestination: ((String) -> (label: String, url: String)?)? = nil,
                                     editedTitles: [String: String] = [:], displayNames: [String: String] = [:],
                                     originalForEvent: ((String) -> String?)? = nil, destination: (String) -> String?) -> String {
        guard source.contains("](event:") || source.contains("](date:") || (!titles.isEmpty && source.contains("**"))
            || !editedTitles.isEmpty || !displayNames.isEmpty else { return source }
        return withoutActuallyEscaping(destination) { resolve in
            transform(source, bookID: nil, compact: false, labelForReference: nil, eventDestination: resolve,
                      eventTitles: titles, dateDestination: dateDestination, editedTitles: editedTitles,
                      displayNames: displayNames, originalForEvent: originalForEvent)
        }
    }

    /// If review kept the host-confirmed title but dropped its link, restore
    /// just the first ordinary-text occurrence. Other titles stay as written.
    static func bindFirstEventTitle(_ source: String, title: String, destination: String) -> String {
        guard title.count >= 4, source.contains(title), !title.utf8.contains(96),
              !title.contains(where: { "[]\\*_$<>".contains($0) }) else { return source }
        return transform(source, bookID: nil, compact: false, labelForReference: nil, plainEventLink: (Array(title.utf8), destination))
    }

    static func isAnswerEventID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy(isIdentifier)
    }

    /// Use the renderer's own Markdown boundaries for quotation checks.
    static func unitCitationSpans(_ source: String) -> [(range: Range<Int>, id: String)] {
        var marks: [(Range<Int>, String)] = []
        _ = transform(source, bookID: nil, compact: false, labelForReference: { _, _ in "" },
                      recordUnitCitation: { marks.append(($0, $1)) })
        return marks
    }

    static func contextCitationIDs(_ source: String) -> (documents: Set<String>, messages: Set<String>, directLinks: Bool) {
        var documents = Set<String>(), messages = Set<String>()
        var direct = false
        let mayHaveDirectLink = source.range(of: "readingbook:", options: .caseInsensitive) != nil
        guard source.contains("[doc:") || source.contains("[message:") || mayHaveDirectLink else { return (documents, messages, false) }
        _ = transform(source, bookID: nil, compact: false, labelForReference: { _, _ in "" },
                      recordContextCitation: { kind, id in
            if kind == "document" { documents.insert(id) } else { messages.insert(id) }
        }, recordLink: mayHaveDirectLink ? { _, _, destination in
            guard let target = destination.split(whereSeparator: \.isWhitespace).first,
                  let url = URLComponents(string: target.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))),
                  url.scheme?.lowercased() == "readingbook" else { return }
            let kind = url.host == "book" ? url.path.split(separator: "/").dropFirst().first.map(String.init) : url.host
            if kind == "document" || kind == "message" { direct = true }
        } : nil)
        return (documents, messages, direct)
    }

    static func answerQuoteSpans(_ source: String, prefix: String = "quote:") -> [(range: Range<Int>, id: String)] {
        guard source.contains("[" + prefix) else { return [] }
        var marks: [(Range<Int>, String)] = []
        _ = transform(source, bookID: nil, compact: false, labelForReference: { _, _ in "" },
                      recordAnswerQuote: { marks.append(($0, $1)) }, answerQuotePrefix: prefix)
        return marks
    }

    struct UnitLink {
        let range: Range<Int>
        let label: Range<Int>
        let unitID: String
        let quote: String?
        let url: URL
    }

    static func bookLinks(_ source: String, bookID: String? = nil, kind: String? = nil) -> [(range: Range<Int>, label: Range<Int>, id: String, url: URL)] {
        guard source.contains("readingbook://book/") else { return [] }
        var links: [(Range<Int>, Range<Int>, String, URL)] = []
        let bytes = Array(source.utf8)
        _ = transform(source, bookID: nil, compact: false, labelForReference: nil, recordLink: { range, label, destination in
            guard bytes[range.lowerBound] == 91, range.lowerBound == 0 || bytes[range.lowerBound - 1] != 33,
                  destination.hasPrefix("readingbook://book/"), let url = URLComponents(string: destination),
                  let source = url.url else { return }
            let path = url.path.split(separator: "/")
            guard path.count == 3, bookID.map({ path[0] == $0 }) != false, kind.map({ path[1] == $0 }) != false else { return }
            links.append((range, label, String(path[2]), source))
        })
        return links
    }

    static func unitLinks(_ source: String, bookID: String) -> [UnitLink] {
        bookLinks(source, bookID: bookID, kind: "unit").map { link in
            let quote = URLComponents(url: link.url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "quote" })?.value
            return .init(range: link.range, label: link.label, unitID: link.id, quote: quote, url: link.url)
        }
    }

    static func normalizedQuoteAliases(_ source: String) -> String {
        guard source.contains(":quote:source-") || source.contains("[quote:") && source.contains("[unit:") else { return source }
        return transform(source, bookID: nil, compact: false, labelForReference: nil, normalizeQuoteAliases: true)
    }

    /// The published answer keeps its exact reader link. In subsequent model
    /// context the visible quotation and short page mark are sufficient.
    static func modelQuoteLinkText(_ source: String) -> String {
        guard source.contains("](readingbook://book/"), source.contains("?quote=") else { return source }
        return transform(source, bookID: nil, compact: false, labelForReference: nil, compactQuoteLinksForModel: true)
    }

    /// A model can describe a saved workbench, but its clickable destination
    /// is attached by the host after validating this turn's receipt.
    static func withoutWorkbenchLinks(_ source: String) -> String {
        withoutNavigationLinks(source, kind: "workbench")
    }

    static func withoutNavigationLinks(_ source: String, kind: String) -> String {
        guard source.range(of: "readingbook:", options: .caseInsensitive) != nil else { return source }
        return transform(source, bookID: nil, compact: false, labelForReference: nil, strippedNavigationKind: kind)
    }

    static func bindAnswerRelationLinks(_ source: String, destination: (String) -> (title: String, url: String)?) -> String {
        bindAnswerArrowLinks(source, kind: "relation", destination: destination)
    }

    static func bindAnswerArrowLinks(_ source: String, kind: String, destination: (String) -> (title: String, url: String)?) -> String {
        guard source.contains("](\(kind):") else { return source }
        return withoutActuallyEscaping(destination) { resolve in
            transform(source, bookID: nil, compact: false, labelForReference: nil, arrowPrefix: Array((kind + ":").utf8), arrowDestination: resolve)
        }
    }

    private static func isNavigationLink(_ destination: ArraySlice<UInt8>, kind: String) -> Bool {
        let prefix = "readingbook:"
        guard destination.count >= prefix.utf8.count else { return false }
        let text = String(decoding: destination, as: UTF8.self)
        guard let target = text.split(whereSeparator: \.isWhitespace).first,
              let url = URLComponents(string: target.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))),
              url.scheme?.lowercased() == "readingbook", url.host?.lowercased() == "book" else { return false }
        let path = url.path.split(separator: "/")
        return path.count >= 2 && path[1] == kind
    }

    private static func transform(_ source: String, bookID: String?, compact: Bool,
                                  labelForReference: ((String, String) -> String?)?, eventDestination: ((String) -> String?)? = nil,
                                  eventTitles: [String: String] = [:],
                                  dateDestination: ((String) -> (label: String, url: String)?)? = nil,
                                  plainEventLink: (title: [UInt8], destination: String)? = nil,
                                  recordUnitCitation: ((Range<Int>, String) -> Void)? = nil,
                                  recordContextCitation: ((String, String) -> Void)? = nil,
                                  recordLink: ((Range<Int>, Range<Int>, String) -> Void)? = nil,
                                  recordAnswerQuote: ((Range<Int>, String) -> Void)? = nil,
                                  answerQuotePrefix: String = "quote:", normalizeCopiedPageLabels: Bool = false,
                                  normalizeQuoteAliases: Bool = false,
                                  compactQuoteLinksForModel: Bool = false, strippedNavigationKind: String? = nil, editedTitles: [String: String] = [:],
                                  displayNames: [String: String] = [:], originalForEvent: ((String) -> String?)? = nil,
                                  arrowPrefix: [UInt8] = [], arrowDestination: ((String) -> (title: String, url: String)?)? = nil,
                                  updatePDFLocator: ((String, String) -> String?)? = nil) -> String {
        let bytes = Array(source.utf8)
        let mathClosers = MathCloserIndex(bytes)
        let backtickClosers = BacktickCloserIndex(bytes)
        var output: [UInt8] = []; output.reserveCapacity(bytes.count)
        var referenceNumbers: [String: Int] = [:]
        var bracketEnds: [Int: Int] = [:], brackets: [Int] = []
        var parenthesisEnds: [Int: Int] = [:], parentheses: [Int] = []
        var referenceLabels = Set<String>()
        func isKnownHostReference(_ label: ArraySlice<UInt8>) -> Bool {
            let kind: String, prefix: Int
            if label.starts(with: Array("unit:".utf8)) { kind = "unit"; prefix = 5 }
            else if label.starts(with: Array("doc:".utf8)) { kind = "document"; prefix = 4 }
            else if label.starts(with: Array("message:".utf8)) { kind = "message"; prefix = 8 }
            else if recordAnswerQuote != nil, label.starts(with: answerQuotePrefix.utf8) { kind = "quote"; prefix = answerQuotePrefix.utf8.count }
            else { return false }
            let id = label.dropFirst(prefix)
            return !id.isEmpty && id.allSatisfy(isIdentifier) && labelForReference?(kind, String(decoding: id, as: UTF8.self)) != nil
        }
        var scanningFence: (marker: UInt8, count: Int)?
        var offset = 0
        while offset < bytes.count {
            if offset == 0 || bytes[offset - 1] == 10 {
                let lineEnd = bytes[offset...].firstIndex(of: 10).map { $0 + 1 } ?? bytes.count
                let line = Array(bytes[offset..<lineEnd]), prefix = blockPrefix(line)
                if let active = scanningFence {
                    if let found = fenceMarker(line, start: prefix), found.marker == active.marker, found.count >= active.count,
                       line.dropFirst(found.end).allSatisfy({ [9, 10, 13, 32].contains($0) }) { scanningFence = nil }
                    offset = lineEnd; continue
                }
                if let found = fenceMarker(line, start: prefix), found.marker != 96 || !line.dropFirst(found.end).contains(96) {
                    scanningFence = (found.marker, found.count); offset = lineEnd; continue
                }
                if let label = definitionLabel(line, prefix: prefix) { referenceLabels.insert(label); offset = lineEnd; continue }
                if isIndented(line) { offset = lineEnd; continue }
            }
            if bytes[offset] == 96 {
                let length = run(bytes, from: offset, marker: 96)
                if let end = backtickClosers.end(from: offset + length, count: length) { offset = end; continue }
                offset += length; continue
            }
            if bytes[offset] == 36 {
                let length = run(bytes, from: offset, marker: 36)
                if length <= 2, let end = closingRun(bytes, from: offset + length, marker: 36, count: length) { offset = end; continue }
                offset += length; continue
            }
            if bytes[offset] == 92, offset + 1 < bytes.count, bytes[offset + 1] == 40 || bytes[offset + 1] == 91,
               let end = mathClosers.end(from: offset + 2, opener: bytes[offset + 1]) { offset = end; continue }
            if bytes[offset] == 92 { offset += 2; continue }
            if bytes[offset] == 91 { brackets.append(offset) }
            else if bytes[offset] == 93, let start = brackets.popLast() { bracketEnds[start] = offset }
            if bytes[offset] == 40 { parentheses.append(offset) }
            else if bytes[offset] == 41, let start = parentheses.popLast() { parenthesisEnds[start] = offset }
            offset += 1
        }
        var fence: (marker: UInt8, count: Int)?
        var noAngleCloser = false
        var boundPlainEvent = false
        var quotedLine = false
        var annotatedEvents = Set<String>()
        var linkedEditedTitles = Set<String>()
        let editableTitlePrefixes = Dictionary(grouping: editedTitles.keys.sorted { $0.utf8.count > $1.utf8.count }.compactMap { title -> (UInt8, [UInt8], String)? in
            guard title.count >= 4, !title.contains(where: { "[]\\*_$<>".contains($0) }), let start = title.utf8.first,
                  let id = editedTitles[title] else { return nil }
            return (start, Array(title.utf8), id)
        }, by: { $0.0 })
        func appendOriginal(_ id: String) {
            linkedEditedTitles.insert(id)
            if annotatedEvents.insert(id).inserted, let link = originalForEvent?(id) {
                output.append(contentsOf: " · \(link)".utf8)
            }
        }
        offset = 0
        while offset < bytes.count {
            if offset == 0 || bytes[offset - 1] == 10 {
                let lineEnd = bytes[offset...].firstIndex(of: 10).map { $0 + 1 } ?? bytes.count
                let line = Array(bytes[offset..<lineEnd])
                let prefix = blockPrefix(line)
                quotedLine = line.drop(while: { $0 == 9 || $0 == 32 }).first == 62
                if let active = fence {
                    output.append(contentsOf: line)
                    if let found = fenceMarker(line, start: prefix), found.marker == active.marker, found.count >= active.count,
                       line.dropFirst(found.end).allSatisfy({ [9, 10, 13, 32].contains($0) }) { fence = nil }
                    offset = lineEnd; continue
                }
                if let found = fenceMarker(line, start: prefix), found.marker != 96 || !line.dropFirst(found.end).contains(96) {
                    fence = (found.marker, found.count); output.append(contentsOf: line); offset = lineEnd; continue
                }
                if isIndented(line) || definitionLabel(line, prefix: prefix) != nil { output.append(contentsOf: line); offset = lineEnd; continue }
            }
            let value = bytes[offset]
            if value == 92 {
                if offset + 1 < bytes.count, bytes[offset + 1] == 40 || bytes[offset + 1] == 91,
                   let end = mathClosers.end(from: offset + 2, opener: bytes[offset + 1]) {
                    output.append(contentsOf: bytes[offset..<end]); offset = end; continue
                }
                let end = min(bytes.count, offset + 2); output.append(contentsOf: bytes[offset..<end]); offset = end; continue
            }
            if value == 96 {
                let length = run(bytes, from: offset, marker: 96)
                if let end = backtickClosers.end(from: offset + length, count: length) {
                    if !quotedLine, !displayNames.isEmpty, let name = displayNames[String(decoding: bytes[(offset + length)..<(end - length)], as: UTF8.self)] {
                        output.append(contentsOf: name.utf8); offset = end; continue
                    }
                    output.append(contentsOf: bytes[offset..<end]); offset = end; continue
                }
                output.append(contentsOf: bytes[offset..<(offset + length)]); offset += length; continue
            }
            if value == 36 {
                let length = run(bytes, from: offset, marker: 36)
                if length <= 2, let end = closingRun(bytes, from: offset + length, marker: 36, count: length) {
                    output.append(contentsOf: bytes[offset..<end]); offset = end; continue
                }
                output.append(contentsOf: bytes[offset..<(offset + length)]); offset += length; continue
            }
            if value == 60, !noAngleCloser {
                if let end = bytes[(offset + 1)...].firstIndex(of: 62) {
                    if let recordLink {
                        let target = (offset + 1)..<end
                        recordLink(offset..<(end + 1), target, String(decoding: bytes[target], as: UTF8.self))
                    }
                    output.append(contentsOf: bytes[offset...end]); offset = end + 1; continue
                }
                noAngleCloser = true
            }
            if let link = plainEventLink, !boundPlainEvent, !quotedLine, bytes[offset] == link.title.first,
               offset + link.title.count <= bytes.count, bytes[offset..<(offset + link.title.count)].elementsEqual(link.title) {
                output.append(91); output.append(contentsOf: link.title)
                output.append(contentsOf: "](\(link.destination))".utf8)
                offset += link.title.count; boundPlainEvent = true; continue
            }
            // A model sometimes bolds the exact event title it was asked to
            // link. Resolve only a uniquely offered title in a plain span.
            if value == 42, !eventTitles.isEmpty, let eventDestination,
               offset + 3 < bytes.count, bytes[offset + 1] == 42, (offset == 0 || bytes[offset - 1] != 42),
               let close = bytes[(offset + 2)..<min(bytes.count, offset + 243)].firstIndex(where: { [10, 13, 36, 42, 91, 92, 93, 96].contains($0) }),
               close > offset + 2, bytes[close] == 42, close + 1 < bytes.count, bytes[close + 1] == 42,
               close + 2 == bytes.count || bytes[close + 2] != 42,
               let id = eventTitles[String(decoding: bytes[(offset + 2)..<close], as: UTF8.self)], let url = eventDestination(id) {
                output.append(91); output.append(contentsOf: bytes[offset..<(close + 2)])
                output.append(contentsOf: "](\(url))".utf8)
                if originalForEvent != nil { appendOriginal(id) }
                offset = close + 2; continue
            }
            if !quotedLine, let eventDestination, let candidates = editableTitlePrefixes[value],
               let (_, title, id) = candidates.first(where: { _, title, id in
                   let end = offset + title.count
                   return !linkedEditedTitles.contains(id) && end <= bytes.count && bytes[offset..<end].elementsEqual(title)
                       && (offset == 0 || !isIdentifier(value) || !isIdentifier(bytes[offset - 1]))
                       && (end == bytes.count || !isIdentifier(title.last!) || !isIdentifier(bytes[end]))
               }), let url = eventDestination(id) {
                output.append(91); output.append(contentsOf: title)
                output.append(contentsOf: "](\(url))".utf8); appendOriginal(id)
                offset += title.count; continue
            }
            if !quotedLine, !displayNames.isEmpty, isIdentifier(value), offset == 0 || !isIdentifier(bytes[offset - 1]) {
                let end = bytes[offset...].firstIndex(where: { !isIdentifier($0) }) ?? bytes.count
                if let name = displayNames[String(decoding: bytes[offset..<end], as: UTF8.self)] {
                    output.append(contentsOf: name.utf8); offset = end; continue
                }
            }
            if normalizeQuoteAliases, value == 58, !quotedLine,
               let end = unbracketedQuoteEnd(bytes, from: offset) {
                output.append(91)
                output.append(contentsOf: bytes[(offset + 1)..<end])
                output.append(93)
                offset = end; continue
            }
            if value == 91, let close = bracketEnds[offset] {
                let after = close + 1
                if normalizeQuoteAliases, bytes[(offset + 1)..<close].starts(with: "quote:".utf8),
                   offset == 0 || bytes[offset - 1] != 33,
                   let start = bytes[after...].firstIndex(where: { $0 != 9 && $0 != 32 }),
                   let end = bracketEnds[start], bytes[(start + 1)..<end].starts(with: "unit:".utf8),
                   end + 1 == bytes.count || bytes[end + 1] != 40 {
                    let body = bytes[(offset + 7)..<close]
                    let unit = String(decoding: bytes[(start + 6)..<end], as: UTF8.self)
                    // A literal followed by an explicit unit goes through the ordinary
                    // exact quote verifier. Issued IDs and Markdown references stay intact.
                    if body.count <= 1_440, !body.allSatisfy(isIdentifier), isAnswerEventID(unit),
                       !body.contains(where: { [10, 13, 91, 93, 96].contains($0) }) {
                        let literal = String(decoding: body, as: UTF8.self)
                        let quoteLabel = String(decoding: bytes[(offset + 1)..<close], as: UTF8.self)
                        let unitLabel = "unit:" + unit
                        if literal.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(6).count == 6,
                           !referenceLabels.contains(normalizeLabel(quoteLabel)), !referenceLabels.contains(normalizeLabel(unitLabel)),
                           let pair = [("「", "」"), ("“", "”"), ("『", "』")].first(where: { !literal.contains($0.0) && !literal.contains($0.1) }) {
                            output.append(contentsOf: (pair.0 + literal + pair.1 + " ").utf8)
                            offset = start; continue
                        }
                    }
                }
                if after < bytes.count, bytes[after] == 40, let end = parenthesisEnds[after] {
                    let destination = bytes[(after + 1)..<end]
                    if let recordLink {
                        recordLink(offset..<(end + 1), (offset + 1)..<close, String(decoding: destination, as: UTF8.self))
                    }
                    if let strippedNavigationKind, isNavigationLink(destination, kind: strippedNavigationKind) {
                        output.append(contentsOf: bytes[(offset + 1)..<close])
                        offset = end + 1; continue
                    }
                    if let updatePDFLocator, let bookID, !(offset > 0 && bytes[offset - 1] == 33),
                       destination.starts(with: "readingbook://book/".utf8),
                       let url = URLComponents(string: String(decoding: destination, as: UTF8.self)) {
                        let path = url.path.split(separator: "/")
                        if path.count == 3, path[0] == bookID, path[1] == "unit",
                           let label = updatePDFLocator(String(path[2]), String(decoding: bytes[(offset + 1)..<close], as: UTF8.self)) {
                            output.append(contentsOf: "[\(escapedLabel(label))](".utf8)
                            output.append(contentsOf: destination); output.append(41)
                            offset = end + 1; continue
                        }
                    }
                    if compactQuoteLinksForModel, !(offset > 0 && bytes[offset - 1] == 33),
                       destination.starts(with: "readingbook://book/".utf8),
                       let components = URLComponents(string: String(decoding: destination, as: UTF8.self)),
                       components.queryItems?.first(where: { $0.name == "quote" })?.value?.isEmpty == false {
                        let path = components.path.split(separator: "/")
                        if path.count == 3, path[1] == "unit", isAnswerEventID(String(path[2])) {
                            output.append(contentsOf: "[unit:\(path[2])]".utf8)
                            offset = end + 1; continue
                        }
                    }
                    if let eventDestination, !(offset > 0 && bytes[offset - 1] == 33), destination.starts(with: "event:".utf8) {
                        let id = String(decoding: destination.dropFirst(6), as: UTF8.self)
                        let label = String(decoding: bytes[(offset + 1)..<close], as: UTF8.self)
                        let matched = isAnswerEventID(id) ? eventDestination(id).map { (id, $0) }
                            ?? eventTitles[label].flatMap { offered in eventDestination(offered).map { (offered, $0) } } : nil
                        if let (resolvedID, url) = matched {
                            output.append(contentsOf: bytes[offset...after]); output.append(contentsOf: url.utf8); output.append(41)
                            if originalForEvent != nil { appendOriginal(resolvedID) }
                        } else { output.append(contentsOf: bytes[(offset + 1)..<close]) }
                        offset = end + 1; continue
                    }
                    if eventDestination != nil, !(offset > 0 && bytes[offset - 1] == 33), destination.starts(with: "date:".utf8) {
                        let id = String(decoding: destination.dropFirst(5), as: UTF8.self)
                        if isAnswerEventID(id), let link = dateDestination?(id) {
                            let marker = "推测 · "
                            if link.label.hasPrefix(marker), output.suffix(marker.utf8.count).elementsEqual(marker.utf8) {
                                output.removeLast(marker.utf8.count)
                            }
                            let label = link.label.replacingOccurrences(of: "\\", with: "\\\\")
                                .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
                            output.append(contentsOf: "[\(label)](\(link.url))".utf8)
                        } else { output.append(contentsOf: bytes[(offset + 1)..<close]) }
                        offset = end + 1; continue
                    }
                    if let arrowDestination, !(offset > 0 && bytes[offset - 1] == 33), destination.starts(with: arrowPrefix) {
                        let id = String(decoding: destination.dropFirst(arrowPrefix.count), as: UTF8.self)
                        if isAnswerEventID(id), let link = arrowDestination(id) {
                            output.append(contentsOf: "[\(escapedLabel(link.title))](\(link.url))".utf8)
                        } else { output.append(contentsOf: bytes[(offset + 1)..<close]) }
                        offset = end + 1; continue
                    }
                    if !(offset > 0 && bytes[offset - 1] == 33), let kind = ["doc", "unit", "message"].first(where: { destination.starts(with: Array(($0 + ":").utf8)) }) {
                        let identifier = destination.dropFirst(kind.utf8.count + 1)
                        if !identifier.isEmpty, identifier.allSatisfy(isIdentifier) {
                            let label = String(decoding: bytes[(offset + 1)..<close], as: UTF8.self)
                            let normalized = label + " [" + kind + ":" + String(decoding: identifier, as: UTF8.self) + "]"
                            output.append(contentsOf: normalized.utf8); offset = end + 1; continue
                        }
                    }
                    output.append(contentsOf: bytes[offset...end]); offset = end + 1; continue
                }
                if after < bytes.count, bytes[after] == 91, let end = bracketEnds[after] {
                    let first = bytes[(offset + 1)..<close], second = bytes[(after + 1)..<end]
                    // Adjacent host citations render separately. An undefined
                    // label before a known citation uses the host's readable label.
                    if !isKnownHostReference(second) || (offset > 0 && bytes[offset - 1] == 33)
                        || (end + 1 < bytes.count && bytes[end + 1] == 40 && parenthesisEnds[end + 1] != nil)
                        || referenceLabels.contains(normalizeLabel(String(decoding: first, as: UTF8.self)))
                        || referenceLabels.contains(normalizeLabel(String(decoding: second, as: UTF8.self))) {
                        output.append(contentsOf: bytes[offset...end]); offset = end + 1; continue
                    }
                    if !isKnownHostReference(first) { offset = after; continue }
                }
                let inside = bytes[(offset + 1)..<close]
                if !referenceLabels.isEmpty, referenceLabels.contains(normalizeLabel(String(decoding: inside, as: UTF8.self))) {
                    output.append(contentsOf: bytes[offset...close]); offset = close + 1; continue
                }
                if normalizeCopiedPageLabels, inside.count <= 400, inside.starts(with: "第".utf8) {
                    let label = String(decoding: inside, as: UTF8.self)
                    if let marker = label.range(of: " · unit:", options: .backwards),
                       !label.contains(where: \.isNewline),
                       label[..<marker.lowerBound].contains(where: { $0 == "页" || $0 == "頁" }),
                       isAnswerEventID(String(label[marker.upperBound...])) {
                        // The visible locator is generated from the admitted
                        // ID at render time. A copied label grants no source.
                        let normalized = "[unit:" + label[marker.upperBound...] + "]"
                        output.append(contentsOf: normalized.utf8); offset = close + 1; continue
                    }
                }
                if let recordAnswerQuote, inside.starts(with: answerQuotePrefix.utf8) {
                    let id = String(decoding: inside.dropFirst(answerQuotePrefix.utf8.count), as: UTF8.self)
                    if !id.isEmpty { recordAnswerQuote(offset..<(close + 1), id) }
                    output.append(contentsOf: bytes[offset...close]); offset = close + 1; continue
                }
                let kind: String, idStart: Int
                if inside.starts(with: Array("unit:".utf8)) { kind = "unit"; idStart = 5 }
                else if inside.starts(with: Array("doc:".utf8)) { kind = "document"; idStart = 4 }
                else if inside.starts(with: Array("message:".utf8)) { kind = "message"; idStart = 8 }
                else { output.append(value); offset += 1; continue }
                let idBytes = inside.dropFirst(idStart)
                if !idBytes.isEmpty, idBytes.allSatisfy(isIdentifier) {
                    let id = String(decoding: idBytes, as: UTF8.self)
                    if kind == "unit", let recordUnitCitation {
                        recordUnitCitation(offset..<(close + 1), id)
                    } else if kind != "unit" { recordContextCitation?(kind, id) }
                    guard let bookID else {
                        output.append(contentsOf: bytes[offset...close]); offset = close + 1; continue
                    }
                    var url = URLComponents(); url.scheme = "readingbook"; url.host = "book"; url.path = "/\(bookID)/\(kind)/\(id)"
                    if let destination = url.string {
                        let fallback = kind == "unit" ? "原文" : kind == "message" ? "历史对话" : "笔记"
                        let label = labelForReference?(kind, id)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let readable = label?.isEmpty == false ? label! : fallback
                        if compact, kind == "document" || kind == "message" {
                            let key = kind + ":" + id
                            let number = referenceNumbers[key] ?? (referenceNumbers.count + 1)
                            referenceNumbers[key] = number
                            let title = "readingbook-citation:" + (kind == "document" ? "笔记：" : "历史对话：") + readable
                            output.append(contentsOf: "[\(number)](\(destination) \"\(escapedTitle(title))\")".utf8)
                        } else {
                            output.append(contentsOf: "[\(escapedLabel(readable))](\(destination))".utf8)
                        }
                        offset = close + 1; continue
                    }
                }
            }
            output.append(value); offset += 1
        }
        return String(decoding: output, as: UTF8.self)
    }

    public static func render(_ source: String, bookID: String, project: BookProject?, compact: Bool = false) -> String {
        guard !bookID.isEmpty else { return source }
        // Build only an index that this answer actually needs. Repeated source
        // citations no longer linearly search the whole book for every label.
        var units: [String: SourceUnit]?, pdfPages: PDFCitationPages?, messageLabels: [String: String]?, documentLabels: [String: String]?
        let isPDF = project.map { URL(fileURLWithPath: $0.originalName).pathExtension.lowercased() == "pdf" } ?? false
        func findUnit(_ id: String) -> SourceUnit? {
            if units == nil {
                units = Dictionary((project?.units ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
            return units?[id]
        }
        func pdfLabel(_ page: Int) -> String? {
            if pdfPages == nil { pdfPages = PDFCitationPages(units: project?.units ?? []) }
            return pdfPages?.label(for: page)
        }
        func labelForReference(_ kind: String, _ id: String) -> String? {
            if kind == "unit" {
                guard let unit = findUnit(id) else { return nil }
                if let page = unit.page {
                    return isPDF ? pdfLabel(page) : "第 \(page) 页"
                }
                return unit.chapter.isEmpty ? "原文" : unit.chapter
            }
            if kind == "message" {
                if messageLabels == nil {
                    messageLabels = Dictionary((project?.chats ?? []).map { ($0.id, $0.role == "user" ? "先前的问题" : "先前的回答") }, uniquingKeysWith: { first, _ in first })
                }
                return messageLabels?[id]
            }
            if kind == "document" {
                if documentLabels == nil {
                    documentLabels = Dictionary((project?.documents ?? []).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
                }
                return documentLabels?[id]
            }
            return nil
        }
        func updatePDFLocator(_ id: String, _ original: String) -> String? {
            // Only relabel the app's old, plain page/line captions. Keep
            // handwritten captions, other books, and the exact URL unchanged.
            guard original.hasPrefix("第 "), let page = findUnit(id)?.page else { return nil }
            let prefix = "第 \(page) 页"
            let linePrefix = prefix + " · 行 "
            if original != prefix {
                guard original.hasPrefix(linePrefix) else { return nil }
                let lines = original.dropFirst(linePrefix.count)
                guard (1...20).contains(lines.count), lines.utf8.count <= 22,
                      lines.allSatisfy({ "0123456789–".contains($0) }) else { return nil }
            }
            return pdfLabel(page).map { PDFCitationPages.updating(original, page: page, with: $0) }
        }
        return transform(normalizedCitationURLs(source), bookID: bookID, compact: compact, labelForReference: labelForReference,
                         updatePDFLocator: isPDF ? updatePDFLocator : nil)
    }

    static func escapedLabel(_ value: String) -> String {
        let punctuation = Set("\\`*_{}[]()#+-.!<>|")
        return value.prefix(120).map { character in
            if character.isWhitespace { return " " }
            return punctuation.contains(character) ? "\\" + String(character) : String(character)
        }.joined()
    }

    private static func escapedTitle(_ value: String) -> String {
        value.map { character in
            if character.isWhitespace { return " " }
            return character == "\\" || character == "\"" ? "\\" + String(character) : String(character)
        }.joined()
    }

    private static func isIdentifier(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || [45, 46, 95].contains(byte) }

    private static func unbracketedQuoteEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        // An issued source reference has a fixed digest. Convert just that
        // shape in prose, then let the existing citation check admit the ID.
        let prefix = ":quote:source-".utf8
        let hashStart = start + prefix.count
        let end = hashStart + 32
        guard end <= bytes.count,
              start == 0 || bytes[start - 1] >= 128 || [9, 10, 13, 32, 41, 44, 59, 93].contains(bytes[start - 1]),
              bytes[start..<hashStart].elementsEqual(prefix),
              bytes[hashStart..<end].allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              end == bytes.count || !isIdentifier(bytes[end]) || bytes[end] == 46 else { return nil }
        return end
    }

    private static func run(_ bytes: [UInt8], from start: Int, marker: UInt8) -> Int {
        var end = start; while end < bytes.count, bytes[end] == marker { end += 1 }; return end - start
    }
    private static func closingRun(_ bytes: [UInt8], from start: Int, marker: UInt8, count: Int) -> Int? {
        var index = start
        while index < bytes.count {
            // Backslashes are literal inside a Markdown code span; they do not
            // escape its closing backtick. Dollar math still honors escapes.
            if marker != 96, bytes[index] == 92 { index += 2; continue }
            if bytes[index] == marker {
                let length = run(bytes, from: index, marker: marker)
                if length == count { return index + length }; index += length
            } else { index += 1 }
        }
        return nil
    }
    /// This disposable index deliberately includes runs in fences, math and
    /// after backslashes: the old code-closer search treats all of them as
    /// literal bytes, irrespective of what the outer scanner skips.
    struct BacktickCloserIndex {
        private let startsByLength: [Int: [Int]]

        init(_ bytes: [UInt8]) {
            var starts: [Int: [Int]] = [:], cursor = 0
            while cursor < bytes.count {
                if bytes[cursor] == 96 {
                    let first = cursor
                    while cursor < bytes.count, bytes[cursor] == 96 { cursor += 1 }
                    starts[cursor - first, default: []].append(first)
                } else { cursor += 1 }
            }
            startsByLength = starts
        }

        /// Call only at a maximal run boundary or outside a run. Both renderer
        /// callers start after run(...); even an escaped first tick leaves an
        /// opener suffix whose consumed end is still the maximal run's end.
        /// One O(N) index replaces repeated suffix scans with O(log M) lookup.
        func end(from start: Int, count: Int) -> Int? {
            guard let positions = startsByLength[count] else { return nil }
            var lower = 0, upper = positions.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if positions[middle] < start { lower = middle + 1 } else { upper = middle }
            }
            return lower < positions.count ? positions[lower] + count : nil
        }
    }
    private struct MathCloserIndex {
        private let round: [Int]
        private let square: [Int]
        init(_ bytes: [UInt8]) {
            var round: [Int] = [], square: [Int] = [], index = 0
            while index + 1 < bytes.count {
                if bytes[index] == 92 {
                    if bytes[index + 1] == 41 { round.append(index) }
                    else if bytes[index + 1] == 93 { square.append(index) }
                    index += 2
                } else { index += 1 }
            }
            self.round = round; self.square = square
        }
        func end(from start: Int, opener: UInt8) -> Int? {
            // Each search starts after '(' or '[', never inside a backslash
            // run, so escape-pair alignment matches the old suffix scan.
            // Index once in O(N); malformed repeated openers now query in
            // O(log N) rather than scanning the same missing suffix O(N²).
            let positions = opener == 40 ? round : square
            var lower = 0, upper = positions.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if positions[middle] < start { lower = middle + 1 } else { upper = middle }
            }
            return lower < positions.count ? positions[lower] + 2 : nil
        }
    }
    private static func blockPrefix(_ line: [UInt8]) -> Int {
        var index = 0, spaces = 0
        while index < line.count {
            if line[index] == 32, spaces < 3 { index += 1; spaces += 1 }
            else if line[index] == 62 { index += 1; spaces = 0; if index < line.count, line[index] == 32 { index += 1 } }
            else if [42, 43, 45].contains(line[index]), index + 1 < line.count, [9, 32].contains(line[index + 1]) {
                index += 2; spaces = 0
            }
            else if (48...57).contains(line[index]) {
                var end = index
                while end < line.count, end - index < 9, (48...57).contains(line[end]) { end += 1 }
                guard end + 1 < line.count, [41, 46].contains(line[end]), [9, 32].contains(line[end + 1]) else { break }
                index = end + 2; spaces = 0
            }
            else { break }
        }
        return index
    }
    private static func isIndented(_ line: [UInt8]) -> Bool {
        line.count >= 4 && line.prefix(4).allSatisfy { $0 == 32 } || line.first == 9
    }
    private static func definitionLabel(_ line: [UInt8], prefix: Int) -> String? {
        guard prefix < line.count, line[prefix] == 91, let end = line[(prefix + 1)...].firstIndex(of: 93),
              end + 1 < line.count, line[end + 1] == 58 else { return nil }
        return normalizeLabel(String(decoding: line[(prefix + 1)..<end], as: UTF8.self))
    }
    private static func normalizeLabel(_ value: String) -> String {
        let bytes = Array(value.utf8); var result: [UInt8] = []; var index = 0
        while index < bytes.count {
            if bytes[index] == 92, index + 1 < bytes.count,
               (33...47).contains(bytes[index + 1]) || (58...64).contains(bytes[index + 1]) || (91...96).contains(bytes[index + 1]) || (123...126).contains(bytes[index + 1]) { index += 1 }
            result.append(bytes[index]); index += 1
        }
        return String(decoding: result, as: UTF8.self).split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
    private static func fenceMarker(_ line: [UInt8], start: Int) -> (marker: UInt8, count: Int, end: Int)? {
        guard start < line.count, line[start] == 96 || line[start] == 126 else { return nil }
        let count = run(line, from: start, marker: line[start]); guard count >= 3 else { return nil }
        return (line[start], count, start + count)
    }
}
