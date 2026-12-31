import cmark_gfm
import SpitiDesignSystem
import Foundation
import Markdown
import SpitiCore

enum SegmentedHeadingLevel: Equatable {
    case body
    case h1
    case h2
    case h3
}

struct SegmentedProseActiveState: Equatable {
    var heading: SegmentedHeadingLevel = .body
    var isBullet: Bool = false
    var hasSelection: Bool = false
}

enum SegmentedProseAction: Equatable {
    case none
    case setHeading(SegmentedHeadingLevel)
    case toggleBold
    case toggleBullet
    case convertLineToChecklist
    case createPageFromSelection
}

// MARK: - UTF-8 Byte Column to UTF-16 NSRange Mapper

struct UTF8ToUTF16SourceMapper {
    private struct LineMeta {
        let utf16Start: Int
        let lineLength: Int
        /// `nil` when the line is pure ASCII (UTF-8 byte column == UTF-16 offset).
        let utf8ToUTF16: [Int]?
    }

    private let lines: [LineMeta]
    let totalUTF16Length: Int

    init(source: String) {
        let utf16Count = source.utf16.count
        self.totalUTF16Length = utf16Count
        var result: [LineMeta] = []

        if source.utf8.count == utf16Count {
            var lineStart = 0
            var lineLength = 0
            var followsCarriageReturn = false
            for byte in source.utf8 {
                if byte == 13 || byte == 10 {
                    if !(byte == 10 && followsCarriageReturn) {
                        result.append(LineMeta(utf16Start: lineStart, lineLength: lineLength, utf8ToUTF16: nil))
                        lineStart += lineLength
                        lineLength = 0
                    }
                    lineStart += 1
                    followsCarriageReturn = byte == 13
                } else {
                    followsCarriageReturn = false
                    lineLength += 1
                }
            }
            result.append(LineMeta(utf16Start: lineStart, lineLength: lineLength, utf8ToUTF16: nil))
            self.lines = result
            return
        }

        var lineStart = 0
        var lineLength = 0
        var offsets: [Int]? = nil
        var followsCarriageReturn = false
        for scalar in source.unicodeScalars {
            if scalar == "\r" || scalar == "\n" {
                if !(scalar == "\n" && followsCarriageReturn) {
                    result.append(LineMeta(utf16Start: lineStart, lineLength: lineLength, utf8ToUTF16: offsets))
                    lineStart += lineLength
                    lineLength = 0
                    offsets = nil
                }
                lineStart += 1
                followsCarriageReturn = scalar == "\r"
            } else {
                followsCarriageReturn = false
                if scalar.value < 0x80 {
                    lineLength += 1
                    offsets?.append(lineLength)
                } else {
                    if offsets == nil {
                        offsets = Array(0...lineLength)
                    }
                    offsets!.append(contentsOf: repeatElement(lineLength, count: scalar.utf8.count - 1))
                    lineLength += scalar.utf16.count
                    offsets!.append(lineLength)
                }
            }
        }
        result.append(LineMeta(utf16Start: lineStart, lineLength: lineLength, utf8ToUTF16: offsets))
        self.lines = result
    }

    func utf16Offset(for location: SourceLocation) -> Int {
        let lineIdx = location.line - 1
        guard lineIdx >= 0 else { return 0 }
        guard lineIdx < lines.count else { return totalUTF16Length }
        let meta = lines[lineIdx]
        let byteCol = max(0, location.column - 1)
        if let table = meta.utf8ToUTF16 {
            let clampedCol = min(byteCol, table.count - 1)
            return min(totalUTF16Length, meta.utf16Start + table[clampedCol])
        } else {
            let clampedCol = min(byteCol, meta.lineLength)
            return min(totalUTF16Length, meta.utf16Start + clampedCol)
        }
    }

    func nsRange(for range: SourceRange) -> NSRange {
        let start = utf16Offset(for: range.lowerBound)
        let end = max(start, utf16Offset(for: range.upperBound))
        return NSRange(location: start, length: end - start)
    }
}

// MARK: - Code-Aware Wikilink Masking & Source Mapping

struct MaskedWikilink {
    let target: String
    let explicitAlias: String?
    let fallbackLabel: String
    let originalRange: NSRange
}

struct ParserInput {
    struct Replacement {
        let range: NSRange
        let text: String
    }

    private struct Entry {
        let origEnd: Int
        let parsedStart: Int
        let parsedEnd: Int
        let deltaBefore: Int
        let deltaAfter: Int
    }

    let text: String
    private let entries: [Entry]

    init(_ source: String, replacements: [Replacement] = []) {
        let sorted = replacements.sorted { $0.range.location < $1.range.location }
        if sorted.isEmpty {
            self.text = source
            self.entries = []
        } else {
            var built: [Entry] = []
            built.reserveCapacity(sorted.count)
            var runningDelta = 0
            for edit in sorted {
                let textLen = edit.text.utf16.count
                let parsedStart = edit.range.location + runningDelta
                let parsedEnd = parsedStart + textLen
                let deltaBefore = runningDelta
                runningDelta += textLen - edit.range.length
                built.append(Entry(
                    origEnd: NSMaxRange(edit.range),
                    parsedStart: parsedStart,
                    parsedEnd: parsedEnd,
                    deltaBefore: deltaBefore,
                    deltaAfter: runningDelta
                ))
            }
            self.entries = built

            let mutable = NSMutableString(string: source)
            for edit in sorted.reversed() {
                mutable.replaceCharacters(in: edit.range, with: edit.text)
            }
            self.text = mutable as String
        }
    }

    var hasReplacements: Bool { !entries.isEmpty }

    func forward(_ range: NSRange) -> NSRange {
        guard !entries.isEmpty else { return range }
        var lo = 0
        var hi = entries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if entries[mid].origEnd > range.location {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        let delta = lo > 0 ? entries[lo - 1].deltaAfter : 0
        return NSRange(location: range.location + delta, length: range.length)
    }

    func restore(_ range: NSRange) -> NSRange? {
        guard !entries.isEmpty else { return range }
        func offset(_ parsedOffset: Int) -> Int? {
            var lo = 0
            var hi = entries.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                let entry = entries[mid]
                if parsedOffset <= entry.parsedStart || parsedOffset < entry.parsedEnd {
                    hi = mid
                } else {
                    lo = mid + 1
                }
            }
            if lo == entries.count {
                return parsedOffset - entries[entries.count - 1].deltaAfter
            }
            let entry = entries[lo]
            if parsedOffset <= entry.parsedStart {
                return parsedOffset - entry.deltaBefore
            }
            return nil
        }
        guard let start = offset(range.location), let end = offset(NSMaxRange(range)) else { return nil }
        return NSRange(location: start, length: end - start)
    }
}

struct PreparedMarkdown {
    let document: Document
    let parsedSource: String
    let mapper: UTF8ToUTF16SourceMapper
    let linksByToken: [String: MaskedWikilink]
    private let wikiInput: ParserInput
    private let normalizedInput: ParserInput

    init(
        wikiInput: ParserInput,
        normalizedInput: ParserInput,
        linksByToken: [String: MaskedWikilink]
    ) {
        self.wikiInput = wikiInput
        self.normalizedInput = normalizedInput
        self.linksByToken = linksByToken
        self.parsedSource = normalizedInput.text
        self.mapper = UTF8ToUTF16SourceMapper(source: normalizedInput.text)
        self.document = Document(parsing: normalizedInput.text, options: [.disableSmartOpts])
    }

    func originalRange(_ range: NSRange) -> NSRange? {
        normalizedInput.restore(range).flatMap(wikiInput.restore)
    }

    func originalRange(_ range: SourceRange?) -> NSRange? {
        range.flatMap { originalRange(mapper.nsRange(for: $0)) }
    }
}

/// One CommonMark link reference definition extracted directly from `cmark_gfm`'s `refmap`.
struct CommonMarkReferenceDefinition: Equatable, Hashable {
    /// Byte-exact normalized UTF-8 key matching `cmark_gfm`'s `refmap`
    /// (avoids Swift `String` NFC/NFD canonical equivalence folding).
    let labelKey: Data
    let label: String
    let url: String
    let title: String

    init(label: String, url: String, title: String, labelKey: Data? = nil) {
        self.label = label
        self.labelKey = labelKey ?? Data(label.utf8)
        self.url = url
        self.title = title
    }

    /// Formats this already-normalized/decoded `cmark_reference` entry so re-ingesting it
    /// through `cmark_gfm` reproduces the exact same normalized label, URL, and title without
    /// mangling escaped brackets or double-decoding HTML entities.
    func formattedForCmark() -> String {
        let safeURL = url
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "%0A")
        if title.isEmpty {
            return "[\(label)]: <\(safeURL)>"
        }
        let safeTitle = title
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        return "[\(label)]: <\(safeURL)> \"\(safeTitle)\""
    }
}

/// First-definition-wins entry in a prose block's shared reference table.
struct ResolvedProseReference: Equatable, Hashable {
    let sliceIndex: Int
    let definition: CommonMarkReferenceDefinition
}

/// Shared O(D) reference-definition context for rendering one slice of a split `.prose` block.
/// All slices share the same `resolvedReferences` dictionary via Swift CoW (zero O(S²) string
/// concatenation); `MarkdownProseStyler` injects only the definitions actually referenced by
/// the current slice, preserving exact CommonMark first-definition-wins precedence.
struct MarkdownProseSliceContext: Equatable {
    let sliceIndex: Int
    let resolvedReferences: [Data: ResolvedProseReference]
}

/// Single CommonMark AST source of truth for top-level prose block boundaries,
/// shared by `MarkdownProseParser` and `ProseParagraphSplitter`.
enum MarkdownProseBlockBoundaries {
    static func topLevelBlockRanges(in source: String) -> [NSRange] {
        guard !source.isEmpty else { return [] }
        let prepared = MarkdownProseParser.prepare(source)
        var ranges: [NSRange] = []
        for child in prepared.document.children {
            if let range = prepared.originalRange(child.range), range.length > 0 {
                ranges.append(range)
            }
        }
        return ranges.sorted { $0.location < $1.location }
    }

    /// CommonMark-exact link reference definitions in `text`, read directly from `cmark_gfm`'s
    /// authoritative `cmark_parser.refmap` in a single O(N) block-phase pass.
    static func referenceDefinitions(in text: String) -> [CommonMarkReferenceDefinition] {
        guard text.contains("]:") else { return [] }
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return [] }
        defer { cmark_parser_free(parser) }

        // Append two newlines so cmark-gfm finalizes any open trailing paragraph/blockquote/list
        // into `parser.pointee.refmap` during block parsing (before `cmark_parser_finish` resets
        // `refmap`), avoiding unnecessary inline parsing as well.
        let utf8 = Array((text + "\n\n").utf8)
        utf8.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            base.withMemoryRebound(to: CChar.self, capacity: buf.count) { cStr in
                cmark_parser_feed(parser, cStr, buf.count)
            }
        }

        guard let refmap = parser.pointee.refmap else { return [] }
        var entries: [(age: Int, def: CommonMarkReferenceDefinition)] = []
        var cursor = refmap.pointee.refs
        while let entryPtr = cursor {
            cursor = entryPtr.pointee.next
            let ref = entryPtr.withMemoryRebound(to: cmark_reference.self, capacity: 1) { $0.pointee }
            guard !ref.is_attributes_reference,
                  let labelPtr = entryPtr.pointee.label else { continue }
            let labelLen = Int(strlen(UnsafeRawPointer(labelPtr).assumingMemoryBound(to: CChar.self)))
            let labelKey = Data(bytes: labelPtr, count: labelLen)
            let label = String(decoding: labelKey, as: UTF8.self)
            let url: String
            if let data = ref.url.data, ref.url.len > 0 {
                url = String(decoding: UnsafeBufferPointer(start: data, count: Int(ref.url.len)), as: UTF8.self)
            } else {
                url = ""
            }
            let title: String
            if let data = ref.title.data, ref.title.len > 0 {
                title = String(decoding: UnsafeBufferPointer(start: data, count: Int(ref.title.len)), as: UTF8.self)
            } else {
                title = ""
            }
            entries.append((
                age: Int(entryPtr.pointee.age),
                def: CommonMarkReferenceDefinition(label: label, url: url, title: title, labelKey: labelKey)
            ))
        }
        guard !entries.isEmpty else { return [] }
        entries.sort { $0.age < $1.age }
        return entries.map(\.def)
    }

    /// Normalizes a raw CommonMark link label using `cmark_gfm`'s exact `normalize_map_label`,
    /// returning the byte-exact UTF-8 key (no Swift `String` NFC/NFD canonical equivalence).
    static func normalizeReferenceLabel(_ rawLabel: String) -> Data? {
        let utf8 = Array(rawLabel.utf8)
        return normalizeReferenceLabel(utf8[...])
    }

    static func normalizeReferenceLabel(_ utf8Bytes: ArraySlice<UInt8>) -> Data? {
        guard !utf8Bytes.isEmpty else { return nil }
        return utf8Bytes.withUnsafeBufferPointer { buf -> Data? in
            guard let base = buf.baseAddress else { return nil }
            var chunk = cmark_chunk(data: UnsafeMutablePointer(mutating: base), len: bufsize_t(buf.count), alloc: 0)
            let mem = cmark_get_default_mem_allocator()
            guard let normalized = normalize_map_label(mem, &chunk) else { return nil }
            defer { mem?.pointee.free?(normalized) }
            let len = Int(strlen(UnsafeRawPointer(normalized).assumingMemoryBound(to: CChar.self)))
            return Data(bytes: normalized, count: len)
        }
    }

    /// Scans `sliceMarkdown` in O(slice_length) for candidate `[...]` reference labels and invokes
    /// `body` with each byte-exact normalized key. Stops early if `body` returns `false`.
    private static func forEachCandidateReferenceKey(
        in sliceMarkdown: String,
        _ body: (Data) -> Bool
    ) {
        guard sliceMarkdown.contains("[") else { return }
        let bytes = Array(sliceMarkdown.utf8)
        let count = bytes.count
        var i = 0
        while i < count {
            if bytes[i] == 0x5C { // '\'
                i += 2
                continue
            }
            if bytes[i] == 0x5B { // '['
                var j = i + 1
                var escaped = false
                while j < count {
                    let b = bytes[j]
                    if escaped {
                        escaped = false
                    } else if b == 0x5C {
                        escaped = true
                    } else if b == 0x5D { // ']'
                        break
                    } else if b == 0x5B { // nested '[' -> restart from inner '[' on next outer step
                        break
                    }
                    j += 1
                }
                if j < count && bytes[j] == 0x5D && j > i + 1,
                   let normalized = normalizeReferenceLabel(bytes[(i + 1)..<j]),
                   !body(normalized) {
                    return
                }
            }
            i += 1
        }
    }

    /// Returns `true` iff `sliceMarkdown` contains any candidate `[...]` label whose byte-exact
    /// normalized key is in `keys`.
    static func sliceReferencesAnyKey(in sliceMarkdown: String, keys: Set<Data>) -> Bool {
        guard !keys.isEmpty, sliceMarkdown.contains("[") else { return false }
        var matched = false
        forEachCandidateReferenceKey(in: sliceMarkdown) { key in
            if keys.contains(key) {
                matched = true
                return false
            }
            return true
        }
        return matched
    }

    /// Scans `sliceMarkdown` in O(slice_length) for candidate `[...]` reference labels and returns
    /// ONLY the sibling definitions actually referenced by this slice, partitioned into
    /// `(preceding, following)` to preserve exact CommonMark first-definition-wins precedence.
    static func referencedSiblingDefinitions(
        in sliceMarkdown: String,
        context: MarkdownProseSliceContext
    ) -> (preceding: String, following: String) {
        guard !context.resolvedReferences.isEmpty, sliceMarkdown.contains("[") else {
            return ("", "")
        }
        var seenKeys = Set<Data>()
        var preceding: [String] = []
        var following: [String] = []
        forEachCandidateReferenceKey(in: sliceMarkdown) { normalized in
            if seenKeys.insert(normalized).inserted,
               let resolved = context.resolvedReferences[normalized],
               resolved.sliceIndex != context.sliceIndex {
                if resolved.sliceIndex < context.sliceIndex {
                    preceding.append(resolved.definition.formattedForCmark())
                } else {
                    following.append(resolved.definition.formattedForCmark())
                }
            }
            return true
        }
        return (preceding.joined(separator: "\n"), following.joined(separator: "\n"))
    }
}
