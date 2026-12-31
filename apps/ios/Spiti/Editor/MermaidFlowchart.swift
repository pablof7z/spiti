import CoreGraphics
import SpitiDesignSystem
import SpitiCore
import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Mermaid Flowchart AST

struct MermaidFlowchartSpec: Equatable {
    enum Direction: String, Equatable {
        case topToBottom = "TD"
        case bottomToTop = "BT"
        case leftToRight = "LR"
        case rightToLeft = "RL"

        var isHorizontal: Bool {
            self == .leftToRight || self == .rightToLeft
        }

        var isReversed: Bool {
            self == .bottomToTop || self == .rightToLeft
        }
    }

    enum NodeShape: Equatable {
        case rectangle
        case rounded
        case stadium
        case subroutine
        case cylinder
        case circle
        case diamond
        case hexagon
        case parallelogram
    }

    enum EdgeStyle: Equatable {
        case solid
        case dashed
        case thick
        case invisible
    }

    enum ArrowEnd: Equatable {
        case none
        case arrow
        case circle
        case cross
    }

    struct NodeStyle: Equatable {
        var fill: CardColorSpec?
        var stroke: CardColorSpec?
        var textColor: CardColorSpec?
    }

    struct Node: Equatable, Identifiable {
        let id: String
        var label: String
        var shape: NodeShape
        var subgraphID: String?
        var style: NodeStyle?
    }

    struct Edge: Equatable, Identifiable {
        let id: Int
        let from: String
        let to: String
        let label: String?
        let style: EdgeStyle
        let arrowStart: ArrowEnd
        let arrowEnd: ArrowEnd
    }

    struct Subgraph: Equatable, Identifiable {
        let id: String
        var title: String
        var parentID: String?
        var nodeIDs: [String]
    }

    var direction: Direction
    var nodes: [Node]
    var edges: [Edge]
    var subgraphs: [Subgraph]
}

// MARK: - Parser

enum MermaidFlowchartParser {
    static func parse(_ source: String) -> MermaidFlowchartSpec? {
        let normalized = source
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let rawLines = normalized.components(separatedBy: "\n")
        var cleanedLines: [String] = []
        cleanedLines.reserveCapacity(rawLines.count)

        for rawLine in rawLines {
            let withoutComment = stripComment(from: rawLine)
            let trimmed = withoutComment.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                cleanedLines.append(trimmed)
            }
        }

        guard let headerLine = cleanedLines.first,
              let direction = parseHeaderDirection(headerLine) else {
            return nil
        }

        var nodes: [MermaidFlowchartSpec.Node] = []
        var nodeIndexByID: [String: Int] = [:]
        var edges: [MermaidFlowchartSpec.Edge] = []
        var subgraphs: [MermaidFlowchartSpec.Subgraph] = []
        var subgraphIndexByID: [String: Int] = [:]
        var subgraphStack: [String] = []
        var autoSubgraphCounter = 0

        var classDefs: [String: MermaidFlowchartSpec.NodeStyle] = [:]
        var nodeClasses: [String: [String]] = [:]
        var inlineStyles: [String: MermaidFlowchartSpec.NodeStyle] = [:]

        func currentSubgraphID() -> String? {
            subgraphStack.last
        }

        func registerNode(
            id: String,
            label: String?,
            shape: MermaidFlowchartSpec.NodeShape?,
            className: String?
        ) {
            let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanID.isEmpty else { return }

            if let existingIdx = nodeIndexByID[cleanID] {
                if let label {
                    nodes[existingIdx].label = label
                }
                if let shape {
                    nodes[existingIdx].shape = shape
                }
                if nodes[existingIdx].subgraphID == nil, let sg = currentSubgraphID() {
                    nodes[existingIdx].subgraphID = sg
                    if let sgIdx = subgraphIndexByID[sg], !subgraphs[sgIdx].nodeIDs.contains(cleanID) {
                        subgraphs[sgIdx].nodeIDs.append(cleanID)
                    }
                }
            } else {
                let sg = currentSubgraphID()
                let node = MermaidFlowchartSpec.Node(
                    id: cleanID,
                    label: label ?? cleanID,
                    shape: shape ?? .rectangle,
                    subgraphID: sg,
                    style: nil
                )
                nodeIndexByID[cleanID] = nodes.count
                nodes.append(node)
                if let sg, let sgIdx = subgraphIndexByID[sg] {
                    subgraphs[sgIdx].nodeIDs.append(cleanID)
                }
            }

            if let className, !className.isEmpty {
                nodeClasses[cleanID, default: []].append(className)
            }
        }

        let bodyLines = cleanedLines.dropFirst()
        var statements: [String] = []
        for line in bodyLines {
            statements.append(contentsOf: splitStatements(line))
        }

        for stmt in statements {
            let trimmed = stmt.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            let lower = trimmed.lowercased()

            if lower == "end" {
                if !subgraphStack.isEmpty {
                    subgraphStack.removeLast()
                }
                continue
            }

            if lower.hasPrefix("subgraph ") || lower == "subgraph" {
                let rest = String(trimmed.dropFirst("subgraph".count)).trimmingCharacters(in: .whitespaces)
                autoSubgraphCounter += 1
                let (sgID, sgTitle) = parseSubgraphHeader(rest, fallbackIndex: autoSubgraphCounter)
                let parentID = currentSubgraphID()
                if subgraphIndexByID[sgID] == nil {
                    subgraphIndexByID[sgID] = subgraphs.count
                    subgraphs.append(
                        MermaidFlowchartSpec.Subgraph(
                            id: sgID,
                            title: sgTitle,
                            parentID: parentID,
                            nodeIDs: []
                        )
                    )
                }
                subgraphStack.append(sgID)
                continue
            }

            if lower.hasPrefix("direction ") {
                continue
            }

            if lower.hasPrefix("classdef ") {
                parseClassDef(trimmed, into: &classDefs)
                continue
            }

            if lower.hasPrefix("class ") {
                parseClassAssignment(trimmed, into: &nodeClasses)
                continue
            }

            if lower.hasPrefix("style ") {
                parseInlineStyle(trimmed, into: &inlineStyles)
                continue
            }

            if lower.hasPrefix("linkstyle ") || lower.hasPrefix("click ") || lower.hasPrefix("acc") {
                continue
            }

            parseChainStatement(
                trimmed,
                registerNode: registerNode,
                addEdge: { from, to, label, style, arrowStart, arrowEnd in
                    edges.append(
                        MermaidFlowchartSpec.Edge(
                            id: edges.count,
                            from: from,
                            to: to,
                            label: label,
                            style: style,
                            arrowStart: arrowStart,
                            arrowEnd: arrowEnd
                        )
                    )
                }
            )
        }

        guard !nodes.isEmpty else { return nil }

        // Resolve classDef + inline style overrides onto nodes
        for idx in nodes.indices {
            let id = nodes[idx].id
            var merged = MermaidFlowchartSpec.NodeStyle()
            var hasAny = false

            if let classes = nodeClasses[id] {
                for cls in classes {
                    if let def = classDefs[cls] {
                        if let fill = def.fill { merged.fill = fill; hasAny = true }
                        if let stroke = def.stroke { merged.stroke = stroke; hasAny = true }
                        if let text = def.textColor { merged.textColor = text; hasAny = true }
                    }
                }
            }
            if let inline = inlineStyles[id] {
                if let fill = inline.fill { merged.fill = fill; hasAny = true }
                if let stroke = inline.stroke { merged.stroke = stroke; hasAny = true }
                if let text = inline.textColor { merged.textColor = text; hasAny = true }
            }
            if hasAny {
                nodes[idx].style = merged
            }
        }

        return MermaidFlowchartSpec(
            direction: direction,
            nodes: nodes,
            edges: edges,
            subgraphs: subgraphs
        )
    }

    // MARK: - Header & Line Utilities

    private static func parseHeaderDirection(_ line: String) -> MermaidFlowchartSpec.Direction? {
        let cleaned = line.trimmingCharacters(in: CharacterSet(charactersIn: "; \t"))
        let tokens = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let keyword = tokens.first?.lowercased(),
              keyword == "flowchart" || keyword == "graph" else {
            return nil
        }
        guard tokens.count >= 2 else {
            return .topToBottom
        }
        switch tokens[1].uppercased() {
        case "TD", "TB": return .topToBottom
        case "BT": return .bottomToTop
        case "LR": return .leftToRight
        case "RL": return .rightToLeft
        default: return nil
        }
    }

    private static func stripComment(from line: String) -> String {
        var inQuotes = false
        var escaped = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if escaped {
                escaped = false
                i += 1
                continue
            }
            if ch == "\\" && inQuotes {
                escaped = true
                i += 1
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                i += 1
                continue
            }
            if !inQuotes && ch == "%" && i + 1 < chars.count && chars[i + 1] == "%" {
                return String(chars[0..<i])
            }
            i += 1
        }
        return line
    }

    private static func splitStatements(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        var bracketDepth = 0
        var parenDepth = 0
        var braceDepth = 0

        for ch in line {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inQuotes {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
                continue
            }
            if !inQuotes {
                switch ch {
                case "[": bracketDepth += 1
                case "]": bracketDepth = max(0, bracketDepth - 1)
                case "(": parenDepth += 1
                case ")": parenDepth = max(0, parenDepth - 1)
                case "{": braceDepth += 1
                case "}": braceDepth = max(0, braceDepth - 1)
                case ";" where bracketDepth == 0 && parenDepth == 0 && braceDepth == 0:
                    result.append(current)
                    current = ""
                    continue
                default:
                    break
                }
            }
            current.append(ch)
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func parseSubgraphHeader(_ rest: String, fallbackIndex: Int) -> (id: String, title: String) {
        let trimmed = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ("subgraph_\(fallbackIndex)", "")
        }

        // Pattern: id [Title] or id ["Title"]
        if let openBracket = trimmed.firstIndex(of: "["),
           trimmed.hasSuffix("]") {
            let idPart = String(trimmed[..<openBracket]).trimmingCharacters(in: .whitespaces)
            let inner = String(trimmed[trimmed.index(after: openBracket)..<trimmed.index(before: trimmed.endIndex)])
            let title = cleanLabel(inner)
            let id = idPart.isEmpty ? "subgraph_\(fallbackIndex)" : idPart
            return (id, title)
        }

        // Pattern: "Title"
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2 {
            let title = cleanLabel(trimmed)
            return ("subgraph_\(fallbackIndex)", title)
        }

        // Pattern: plain id or multi-word title
        if trimmed.contains(where: \.isWhitespace) {
            return ("subgraph_\(fallbackIndex)", cleanLabel(trimmed))
        }
        return (trimmed, trimmed)
    }

    // MARK: - Style & Class Parsing

    private static func parseClassDef(_ stmt: String, into classDefs: inout [String: MermaidFlowchartSpec.NodeStyle]) {
        let rest = String(stmt.dropFirst("classDef".count)).trimmingCharacters(in: .whitespaces)
        guard let spaceIdx = rest.firstIndex(where: \.isWhitespace) else { return }
        let name = String(rest[..<spaceIdx]).trimmingCharacters(in: .whitespaces)
        let styleText = String(rest[spaceIdx...]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        classDefs[name] = parseStyleProperties(styleText)
    }

    private static func parseClassAssignment(_ stmt: String, into nodeClasses: inout [String: [String]]) {
        let rest = String(stmt.dropFirst("class".count)).trimmingCharacters(in: .whitespaces)
        let parts = rest.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count >= 2 else { return }
        let className = parts.last ?? ""
        let nodeList = parts.dropLast().joined(separator: ",")
        for rawID in nodeList.split(separator: ",") {
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty && !className.isEmpty {
                nodeClasses[id, default: []].append(className)
            }
        }
    }

    private static func parseInlineStyle(_ stmt: String, into inlineStyles: inout [String: MermaidFlowchartSpec.NodeStyle]) {
        let rest = String(stmt.dropFirst("style".count)).trimmingCharacters(in: .whitespaces)
        guard let spaceIdx = rest.firstIndex(where: \.isWhitespace) else { return }
        let nodeID = String(rest[..<spaceIdx]).trimmingCharacters(in: .whitespaces)
        let styleText = String(rest[spaceIdx...]).trimmingCharacters(in: .whitespaces)
        guard !nodeID.isEmpty else { return }
        inlineStyles[nodeID] = parseStyleProperties(styleText)
    }

    private static func parseStyleProperties(_ raw: String) -> MermaidFlowchartSpec.NodeStyle {
        var style = MermaidFlowchartSpec.NodeStyle()
        for pair in raw.split(separator: ",") {
            let kv = pair.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard kv.count == 2 else { continue }
            let key = kv[0].lowercased()
            let val = kv[1]
            switch key {
            case "fill":
                style.fill = CardColorSpec.parse(val)
            case "stroke":
                style.stroke = CardColorSpec.parse(val)
            case "color":
                style.textColor = CardColorSpec.parse(val)
            default:
                break
            }
        }
        return style
    }

    // MARK: - Chain & Node Scanner

    private struct ParsedEdgeToken {
        let style: MermaidFlowchartSpec.EdgeStyle
        let arrowStart: MermaidFlowchartSpec.ArrowEnd
        let arrowEnd: MermaidFlowchartSpec.ArrowEnd
        let label: String?
    }

    private struct ParsedNodeRef {
        let id: String
        let label: String?
        let shape: MermaidFlowchartSpec.NodeShape?
        let className: String?
    }

    private static func parseChainStatement(
        _ statement: String,
        registerNode: (String, String?, MermaidFlowchartSpec.NodeShape?, String?) -> Void,
        addEdge: (String, String, String?, MermaidFlowchartSpec.EdgeStyle, MermaidFlowchartSpec.ArrowEnd, MermaidFlowchartSpec.ArrowEnd) -> Void
    ) {
        let chars = Array(statement)
        var idx = 0

        func skipWhitespace() {
            while idx < chars.count && chars[idx].isWhitespace {
                idx += 1
            }
        }

        func parseNodeGroup() -> [ParsedNodeRef] {
            var group: [ParsedNodeRef] = []
            while true {
                skipWhitespace()
                guard let node = parseNodeRef(chars, index: &idx) else { break }
                registerNode(node.id, node.label, node.shape, node.className)
                group.append(node)
                skipWhitespace()
                if idx < chars.count && chars[idx] == "&" {
                    idx += 1
                    continue
                }
                break
            }
            return group
        }

        var leftGroup = parseNodeGroup()
        guard !leftGroup.isEmpty else { return }

        while true {
            skipWhitespace()
            guard idx < chars.count,
                  let edge = parseEdgeOperator(chars, index: &idx) else {
                break
            }
            let rightGroup = parseNodeGroup()
            guard !rightGroup.isEmpty else { break }

            for src in leftGroup {
                for dst in rightGroup {
                    addEdge(src.id, dst.id, edge.label, edge.style, edge.arrowStart, edge.arrowEnd)
                }
            }
            leftGroup = rightGroup
        }
    }

    private static func isNodeIDChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "."
    }

    private static func parseNodeRef(_ chars: [Character], index idx: inout Int) -> ParsedNodeRef? {
        let start = idx
        while idx < chars.count && isNodeIDChar(chars[idx]) {
            // Stop before an edge operator starting with `--`, `-.`, or `-` followed by space/arrow
            if chars[idx] == "-" {
                if idx + 1 < chars.count && (chars[idx + 1] == "-" || chars[idx + 1] == "." || chars[idx + 1] == ">") {
                    break
                }
            }
            idx += 1
        }
        guard idx > start else { return nil }
        let id = String(chars[start..<idx])

        var label: String?
        var shape: MermaidFlowchartSpec.NodeShape?

        if idx < chars.count {
            if let parsedShape = parseShapeAndLabel(chars, index: &idx) {
                shape = parsedShape.shape
                label = parsedShape.label
            }
        }

        var className: String?
        if idx + 2 < chars.count && chars[idx] == ":" && chars[idx + 1] == ":" && chars[idx + 2] == ":" {
            idx += 3
            let clsStart = idx
            while idx < chars.count && (chars[idx].isLetter || chars[idx].isNumber || chars[idx] == "_" || chars[idx] == "-") {
                idx += 1
            }
            if idx > clsStart {
                className = String(chars[clsStart..<idx])
            }
        }

        return ParsedNodeRef(id: id, label: label, shape: shape, className: className)
    }

    private static func parseShapeAndLabel(
        _ chars: [Character],
        index idx: inout Int
    ) -> (shape: MermaidFlowchartSpec.NodeShape, label: String)? {
        // Order matters: match multi-char openers before single-char openers.
        let patterns: [(open: String, close: String, shape: MermaidFlowchartSpec.NodeShape)] = [
            ("([", "])", .stadium),
            ("[[", "]]", .subroutine),
            ("[(", ")]", .cylinder),
            ("((", "))", .circle),
            ("{{", "}}", .hexagon),
            ("[/", "/]", .parallelogram),
            ("[\\", "\\]", .parallelogram),
            ("[", "]", .rectangle),
            ("(", ")", .rounded),
            ("{", "}", .diamond)
        ]

        for pattern in patterns {
            if matchesPrefix(chars, at: idx, prefix: pattern.open) {
                let openLen = pattern.open.count
                let closeChars = Array(pattern.close)
                var scan = idx + openLen
                var inQuotes = false
                var escaped = false

                while scan < chars.count {
                    let ch = chars[scan]
                    if escaped {
                        escaped = false
                        scan += 1
                        continue
                    }
                    if ch == "\\" && inQuotes {
                        escaped = true
                        scan += 1
                        continue
                    }
                    if ch == "\"" {
                        inQuotes.toggle()
                        scan += 1
                        continue
                    }
                    if !inQuotes && matchesPrefix(chars, at: scan, prefix: pattern.close) {
                        let rawLabel = String(chars[(idx + openLen)..<scan])
                        idx = scan + closeChars.count
                        return (pattern.shape, cleanLabel(rawLabel))
                    }
                    scan += 1
                }
            }
        }
        return nil
    }

    private static func parseEdgeOperator(_ chars: [Character], index idx: inout Int) -> ParsedEdgeToken? {
        let saved = idx

        // 1. Check inline-labeled edges first:
        //    -- text -->  |  -- text ---  |  -. text .->  |  -. text .-  |  == text ==>  |  == text ===
        if matchesPrefix(chars, at: idx, prefix: "-- ") {
            if let result = scanInlineLabeledEdge(
                chars,
                from: idx + 3,
                endings: [("-->", .solid, .arrow), ("---", .solid, .none), ("--o", .solid, .circle), ("--x", .solid, .cross)],
                index: &idx
            ) {
                return result
            }
        }
        if matchesPrefix(chars, at: idx, prefix: "-. ") {
            if let result = scanInlineLabeledEdge(
                chars,
                from: idx + 3,
                endings: [(".->", .dashed, .arrow), (".-", .dashed, .none)],
                index: &idx
            ) {
                return result
            }
        }
        if matchesPrefix(chars, at: idx, prefix: "== ") {
            if let result = scanInlineLabeledEdge(
                chars,
                from: idx + 3,
                endings: [("==>", .thick, .arrow), ("===", .thick, .none)],
                index: &idx
            ) {
                return result
            }
        }

        // 2. Standard edge operators (longest-match, also supporting stretched dashes like ---> or ===>)
        let start = idx
        var arrowStart: MermaidFlowchartSpec.ArrowEnd = .none
        var arrowEnd: MermaidFlowchartSpec.ArrowEnd = .none
        var style: MermaidFlowchartSpec.EdgeStyle = .solid

        if idx < chars.count {
            if chars[idx] == "<" {
                arrowStart = .arrow
                idx += 1
            } else if chars[idx] == "o" && idx + 2 < chars.count && chars[idx + 1] == "-" && chars[idx + 2] == "-" {
                arrowStart = .circle
                idx += 1
            } else if chars[idx] == "x" && idx + 2 < chars.count && chars[idx + 1] == "-" && chars[idx + 2] == "-" {
                arrowStart = .cross
                idx += 1
            }
        }

        if matchesPrefix(chars, at: idx, prefix: "~~~") {
            while idx < chars.count && chars[idx] == "~" { idx += 1 }
            style = .invisible
            return ParsedEdgeToken(style: style, arrowStart: .none, arrowEnd: .none, label: nil)
        }

        if idx + 1 < chars.count && chars[idx] == "=" && chars[idx + 1] == "=" {
            style = .thick
            while idx < chars.count && chars[idx] == "=" { idx += 1 }
            if idx < chars.count && chars[idx] == ">" {
                arrowEnd = .arrow
                idx += 1
            } else if idx - start < 3 && arrowStart == .none {
                idx = saved
                return nil
            }
        } else if matchesPrefix(chars, at: idx, prefix: "-.") {
            style = .dashed
            idx += 2
            while idx < chars.count && (chars[idx] == "." || chars[idx] == "-") { idx += 1 }
            if idx < chars.count && chars[idx] == ">" {
                arrowEnd = .arrow
                idx += 1
            }
        } else if idx + 1 < chars.count && chars[idx] == "-" && chars[idx + 1] == "-" {
            style = .solid
            let dashStart = idx
            while idx < chars.count && chars[idx] == "-" { idx += 1 }
            let dashCount = idx - dashStart
            if idx < chars.count && chars[idx] == ">" {
                arrowEnd = .arrow
                idx += 1
            } else if idx < chars.count && chars[idx] == "o" {
                arrowEnd = .circle
                idx += 1
            } else if idx < chars.count && chars[idx] == "x" {
                arrowEnd = .cross
                idx += 1
            } else if dashCount < 3 && arrowStart == .none {
                idx = saved
                return nil
            }
        } else {
            idx = saved
            return nil
        }

        // Optional pipe label: |some label|
        var label: String?
        var probe = idx
        while probe < chars.count && chars[probe].isWhitespace { probe += 1 }
        if probe < chars.count && chars[probe] == "|" {
            probe += 1
            let labelStart = probe
            while probe < chars.count && chars[probe] != "|" {
                probe += 1
            }
            if probe < chars.count && chars[probe] == "|" {
                label = cleanLabel(String(chars[labelStart..<probe]))
                idx = probe + 1
            }
        }

        return ParsedEdgeToken(style: style, arrowStart: arrowStart, arrowEnd: arrowEnd, label: label)
    }

    private static func scanInlineLabeledEdge(
        _ chars: [Character],
        from start: Int,
        endings: [(token: String, style: MermaidFlowchartSpec.EdgeStyle, end: MermaidFlowchartSpec.ArrowEnd)],
        index idx: inout Int
    ) -> ParsedEdgeToken? {
        var scan = start
        while scan < chars.count {
            for ending in endings {
                if matchesPrefix(chars, at: scan, prefix: ending.token) {
                    let rawLabel = String(chars[start..<scan])
                    let label = cleanLabel(rawLabel)
                    idx = scan + ending.token.count
                    return ParsedEdgeToken(
                        style: ending.style,
                        arrowStart: .none,
                        arrowEnd: ending.end,
                        label: label.isEmpty ? nil : label
                    )
                }
            }
            scan += 1
        }
        return nil
    }

    private static func matchesPrefix(_ chars: [Character], at idx: Int, prefix: String) -> Bool {
        let pChars = Array(prefix)
        guard idx + pChars.count <= chars.count else { return false }
        for offset in 0..<pChars.count where chars[idx + offset] != pChars[offset] {
            return false
        }
        return true
    }

    private static func cleanLabel(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\"") && text.hasSuffix("\"") && text.count >= 2 {
            text = String(text.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
        }
        text = text
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "\\n", with: "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Sugiyama Layered DAG Layout Engine

struct MermaidFlowchartLayout: Equatable {
    struct PlacedNode: Equatable, Identifiable {
        let id: String
        let label: String
        let shape: MermaidFlowchartSpec.NodeShape
        let style: MermaidFlowchartSpec.NodeStyle?
        let rect: CGRect
    }

    struct PlacedEdge: Equatable, Identifiable {
        let id: Int
        let from: String
        let to: String
        let label: String?
        let style: MermaidFlowchartSpec.EdgeStyle
        let arrowStart: MermaidFlowchartSpec.ArrowEnd
        let arrowEnd: MermaidFlowchartSpec.ArrowEnd
        let points: [CGPoint]
        let labelCenter: CGPoint?
    }

    struct PlacedSubgraph: Equatable, Identifiable {
        let id: String
        let title: String
        let rect: CGRect
        let depth: Int
    }

    let size: CGSize
    let isHorizontal: Bool
    let nodes: [PlacedNode]
    let edges: [PlacedEdge]
    let subgraphs: [PlacedSubgraph]

    static func compute(
        for spec: MermaidFlowchartSpec,
        maxNodeWidth: CGFloat = 240,
        fontSize: CGFloat = 13
    ) -> MermaidFlowchartLayout {
        let nodeByID = Dictionary(uniqueKeysWithValues: spec.nodes.map { ($0.id, $0) })
        let nodeIDs = spec.nodes.map(\.id)
        let orderIndex = Dictionary(uniqueKeysWithValues: nodeIDs.enumerated().map { ($1, $0) })

        // 1. Measure real node sizes
        var nodeSizes: [String: CGSize] = [:]
        for node in spec.nodes {
            nodeSizes[node.id] = measureNodeSize(node: node, maxTextWidth: maxNodeWidth, fontSize: fontSize)
        }

        // 2. Break cycles via DFS to get a DAG for layering
        var outgoing: [String: [Int]] = [:]
        for edge in spec.edges where edge.from != edge.to {
            outgoing[edge.from, default: []].append(edge.id)
        }

        var visitState: [String: Int] = [:] // 0 = unvisited, 1 = visiting, 2 = visited
        var reversedEdgeIDs = Set<Int>()

        func dfs(_ u: String) {
            visitState[u] = 1
            for edgeID in outgoing[u] ?? [] {
                let v = spec.edges[edgeID].to
                let state = visitState[v] ?? 0
                if state == 1 {
                    reversedEdgeIDs.insert(edgeID)
                } else if state == 0 {
                    dfs(v)
                }
            }
            visitState[u] = 2
        }
        for id in nodeIDs where (visitState[id] ?? 0) == 0 {
            dfs(id)
        }

        // Build DAG adjacency (using reversed direction for back edges)
        var dagSucc: [String: [String]] = [:]
        var dagPred: [String: [String]] = [:]
        var inDegree: [String: Int] = Dictionary(uniqueKeysWithValues: nodeIDs.map { ($0, 0) })

        for edge in spec.edges where edge.from != edge.to {
            let u = reversedEdgeIDs.contains(edge.id) ? edge.to : edge.from
            let v = reversedEdgeIDs.contains(edge.id) ? edge.from : edge.to
            dagSucc[u, default: []].append(v)
            dagPred[v, default: []].append(u)
            inDegree[v, default: 0] += 1
        }

        // 3. Longest-path topological layering
        var queue = nodeIDs.filter { (inDegree[$0] ?? 0) == 0 }
        var topoOrder: [String] = []
        var remainingIn = inDegree
        var head = 0
        while head < queue.count {
            let u = queue[head]
            head += 1
            topoOrder.append(u)
            for v in dagSucc[u] ?? [] {
                remainingIn[v, default: 0] -= 1
                if remainingIn[v] == 0 {
                    queue.append(v)
                }
            }
        }
        // Fallback if anything remained
        for id in nodeIDs where !topoOrder.contains(id) {
            topoOrder.append(id)
        }

        var layerOf: [String: Int] = Dictionary(uniqueKeysWithValues: nodeIDs.map { ($0, 0) })
        for u in topoOrder {
            let uLayer = layerOf[u] ?? 0
            for v in dagSucc[u] ?? [] {
                if (layerOf[v] ?? 0) < uLayer + 1 {
                    layerOf[v] = uLayer + 1
                }
            }
        }

        // Pull root nodes with successors closer to their first successor to avoid long vertical drops
        for u in topoOrder.reversed() {
            if (dagPred[u] ?? []).isEmpty, let succs = dagSucc[u], !succs.isEmpty {
                let minSuccLayer = succs.compactMap { layerOf[$0] }.min() ?? 0
                if minSuccLayer > 1 {
                    layerOf[u] = minSuccLayer - 1
                }
            }
        }

        let maxLayer = layerOf.values.max() ?? 0

        // 4. Insert dummy waypoint nodes for edges spanning > 1 layer
        struct LayoutNode {
            let id: String
            let isDummy: Bool
            let size: CGSize
        }

        var layers: [[LayoutNode]] = Array(repeating: [], count: maxLayer + 1)
        for id in nodeIDs {
            let l = layerOf[id] ?? 0
            let sz = nodeSizes[id] ?? CGSize(width: 120, height: 44)
            layers[l].append(LayoutNode(id: id, isDummy: false, size: sz))
        }

        // Track edge chains (from -> [dummy1, dummy2, ...] -> to) in DAG orientation
        var edgeChains: [Int: [String]] = [:]
        var adjUp: [String: [String]] = [:]
        var adjDown: [String: [String]] = [:]

        for edge in spec.edges where edge.from != edge.to {
            let isRev = reversedEdgeIDs.contains(edge.id)
            let u = isRev ? edge.to : edge.from
            let v = isRev ? edge.from : edge.to
            let lU = layerOf[u] ?? 0
            let lV = layerOf[v] ?? 0

            if lV - lU <= 1 {
                edgeChains[edge.id] = [u, v]
                adjDown[u, default: []].append(v)
                adjUp[v, default: []].append(u)
            } else {
                var chain: [String] = [u]
                var prev = u
                for l in (lU + 1)..<lV {
                    let dummyID = "__dummy_\(edge.id)_\(l)"
                    layers[l].append(LayoutNode(id: dummyID, isDummy: true, size: CGSize(width: 16, height: 16)))
                    chain.append(dummyID)
                    adjDown[prev, default: []].append(dummyID)
                    adjUp[dummyID, default: []].append(prev)
                    prev = dummyID
                }
                chain.append(v)
                adjDown[prev, default: []].append(v)
                adjUp[v, default: []].append(prev)
                edgeChains[edge.id] = chain
            }
        }

        // 5. Barycenter crossing reduction (4 forward/backward sweeps)
        for _ in 0..<4 {
            // Downward sweep
            for l in 1..<layers.count {
                let prevPos = Dictionary(uniqueKeysWithValues: layers[l - 1].enumerated().map { ($1.id, Double($0)) })
                layers[l].sort { a, b in
                    let scoreA = barycenter(of: a.id, neighbors: adjUp[a.id], positions: prevPos, fallback: Double(orderIndex[a.id] ?? 999))
                    let scoreB = barycenter(of: b.id, neighbors: adjUp[b.id], positions: prevPos, fallback: Double(orderIndex[b.id] ?? 999))
                    if abs(scoreA - scoreB) > 0.001 { return scoreA < scoreB }
                    return (orderIndex[a.id] ?? 999) < (orderIndex[b.id] ?? 999)
                }
            }
            // Upward sweep
            if layers.count >= 2 {
                for l in stride(from: layers.count - 2, through: 0, by: -1) {
                    let nextPos = Dictionary(uniqueKeysWithValues: layers[l + 1].enumerated().map { ($1.id, Double($0)) })
                    layers[l].sort { a, b in
                        let scoreA = barycenter(of: a.id, neighbors: adjDown[a.id], positions: nextPos, fallback: Double(orderIndex[a.id] ?? 999))
                        let scoreB = barycenter(of: b.id, neighbors: adjDown[b.id], positions: nextPos, fallback: Double(orderIndex[b.id] ?? 999))
                        if abs(scoreA - scoreB) > 0.001 { return scoreA < scoreB }
                        return (orderIndex[a.id] ?? 999) < (orderIndex[b.id] ?? 999)
                    }
                }
            }
        }

        // 6. Coordinate assignment in canonical top-down space (primary = Y, cross = X)
        let isHorizontal = spec.direction.isHorizontal
        let crossSpacing: CGFloat = isHorizontal ? 24 : 26
        let layerSpacing: CGFloat = isHorizontal ? 62 : 50
        let outerPadding: CGFloat = 24

        // Cross-axis dimension of each node in canonical space
        func crossExtent(_ sz: CGSize) -> CGFloat { isHorizontal ? sz.height : sz.width }
        func primaryExtent(_ sz: CGSize) -> CGFloat { isHorizontal ? sz.width : sz.height }

        var layerPrimarySizes: [CGFloat] = []
        var layerCrossWidths: [CGFloat] = []

        for layer in layers {
            let maxPrimary = layer.map { primaryExtent($0.size) }.max() ?? 44
            let totalCross = layer.reduce(CGFloat(0)) { $0 + crossExtent($1.size) }
                + CGFloat(max(0, layer.count - 1)) * crossSpacing
            layerPrimarySizes.append(maxPrimary)
            layerCrossWidths.append(totalCross)
        }

        let maxCrossSpan = layerCrossWidths.max() ?? 120
        var canonicalCenters: [String: CGPoint] = [:]
        var canonicalSizes: [String: CGSize] = [:]

        var currentPrimary: CGFloat = outerPadding
        for (l, layer) in layers.enumerated() {
            let layerPrimary = layerPrimarySizes[l]
            let layerCross = layerCrossWidths[l]
            var currentCross = outerPadding + (maxCrossSpan - layerCross) / 2

            for item in layer {
                let cw = crossExtent(item.size)
                let center = CGPoint(
                    x: currentCross + cw / 2,
                    y: currentPrimary + layerPrimary / 2
                )
                canonicalCenters[item.id] = center
                canonicalSizes[item.id] = item.size
                currentCross += cw + crossSpacing
            }
            currentPrimary += layerPrimary + layerSpacing
        }

        // Light alignment refinement: nudge real nodes toward real/connected neighbors while keeping single-node layers centered
        for _ in 0..<2 {
            for l in 0..<layers.count {
                let layer = layers[l]
                guard !layer.isEmpty else { continue }
                var desiredX: [CGFloat] = []
                for item in layer {
                    let neighbors = (adjUp[item.id] ?? []) + (adjDown[item.id] ?? [])
                    let realNeighbors = neighbors.filter { !$0.hasPrefix("__dummy_") }
                    let preferred = realNeighbors.isEmpty ? neighbors : realNeighbors
                    let xs = preferred.compactMap { canonicalCenters[$0]?.x }
                    if !xs.isEmpty {
                        desiredX.append(xs.reduce(0, +) / CGFloat(xs.count))
                    } else {
                        desiredX.append(canonicalCenters[item.id]?.x ?? outerPadding)
                    }
                }
                // Enforce minimum spacing left-to-right
                var placedX = desiredX
                for i in 1..<layer.count {
                    let prevHalf = crossExtent(layer[i - 1].size) / 2
                    let currHalf = crossExtent(layer[i].size) / 2
                    let gap: CGFloat = (layer[i - 1].isDummy || layer[i].isDummy) ? 14 : crossSpacing
                    let minX = placedX[i - 1] + prevHalf + gap + currHalf
                    if placedX[i] < minX {
                        placedX[i] = minX
                    }
                }
                // Re-center layer around desired mean if shifted right by packing
                let desiredMean = desiredX.reduce(0, +) / CGFloat(desiredX.count)
                let placedMean = placedX.reduce(0, +) / CGFloat(placedX.count)
                let recenterShift = desiredMean - placedMean
                for i in placedX.indices {
                    placedX[i] += recenterShift
                }
                for (i, item) in layer.enumerated() {
                    if var c = canonicalCenters[item.id] {
                        c.x = placedX[i]
                        canonicalCenters[item.id] = c
                    }
                }
            }
        }

        // Normalize canonical centers so min coordinate starts at outerPadding
        let minCanonicalX = canonicalCenters.values.enumerated().map { _, pt in pt.x }.min() ?? outerPadding
        var minBoxX = CGFloat.greatestFiniteMagnitude
        var minBoxY = CGFloat.greatestFiniteMagnitude
        var maxBoxX = CGFloat.leastNormalMagnitude
        var maxBoxY = CGFloat.leastNormalMagnitude

        for (id, center) in canonicalCenters {
            let sz = canonicalSizes[id] ?? .zero
            let cw = crossExtent(sz)
            let ph = primaryExtent(sz)
            minBoxX = min(minBoxX, center.x - cw / 2)
            maxBoxX = max(maxBoxX, center.x + cw / 2)
            minBoxY = min(minBoxY, center.y - ph / 2)
            maxBoxY = max(maxBoxY, center.y + ph / 2)
        }
        _ = minCanonicalX
        if !minBoxX.isFinite { minBoxX = outerPadding; maxBoxX = 200 }
        if !minBoxY.isFinite { minBoxY = outerPadding; maxBoxY = 100 }

        let shiftX = outerPadding - minBoxX
        let shiftY = outerPadding - minBoxY
        for id in canonicalCenters.keys {
            canonicalCenters[id] = CGPoint(
                x: canonicalCenters[id]!.x + shiftX,
                y: canonicalCenters[id]!.y + shiftY
            )
        }

        let canonicalWidth = (maxBoxX - minBoxX) + outerPadding * 2
        let canonicalHeight = (maxBoxY - minBoxY) + outerPadding * 2

        // 7. Transform canonical coordinates into final direction space
        func transformPoint(_ pt: CGPoint) -> CGPoint {
            switch spec.direction {
            case .topToBottom:
                return pt
            case .bottomToTop:
                return CGPoint(x: pt.x, y: canonicalHeight - pt.y)
            case .leftToRight:
                return CGPoint(x: pt.y, y: pt.x)
            case .rightToLeft:
                return CGPoint(x: canonicalHeight - pt.y, y: pt.x)
            }
        }

        let finalSize = isHorizontal
            ? CGSize(width: canonicalHeight, height: canonicalWidth)
            : CGSize(width: canonicalWidth, height: canonicalHeight)

        var placedNodes: [PlacedNode] = []
        var placedNodeByID: [String: PlacedNode] = [:]
        var allPointsByID: [String: CGPoint] = [:]

        for (id, cPt) in canonicalCenters {
            allPointsByID[id] = transformPoint(cPt)
        }

        for node in spec.nodes {
            let center = allPointsByID[node.id] ?? CGPoint(x: outerPadding, y: outerPadding)
            let sz = nodeSizes[node.id] ?? CGSize(width: 120, height: 44)
            let rect = CGRect(
                x: center.x - sz.width / 2,
                y: center.y - sz.height / 2,
                width: sz.width,
                height: sz.height
            )
            let placed = PlacedNode(
                id: node.id,
                label: node.label,
                shape: node.shape,
                style: node.style,
                rect: rect
            )
            placedNodes.append(placed)
            placedNodeByID[node.id] = placed
        }

        // 8. Compute Subgraph bounding rectangles (nested bottom-up)
        let placedSubgraphs = computeSubgraphs(spec.subgraphs, nodeRects: placedNodeByID.mapValues(\.rect))

        // Adjust overall canvas bounds if subgraphs extend beyond outerPadding
        var contentBounds = CGRect(origin: .zero, size: finalSize)
        for sg in placedSubgraphs {
            contentBounds = contentBounds.union(sg.rect.insetBy(dx: -16, dy: -16))
        }
        let offsetX = contentBounds.minX < 0 ? -contentBounds.minX : 0
        let offsetY = contentBounds.minY < 0 ? -contentBounds.minY : 0

        if offsetX > 0 || offsetY > 0 {
            placedNodes = placedNodes.map {
                PlacedNode(
                    id: $0.id,
                    label: $0.label,
                    shape: $0.shape,
                    style: $0.style,
                    rect: $0.rect.offsetBy(dx: offsetX, dy: offsetY)
                )
            }
            placedNodeByID = Dictionary(uniqueKeysWithValues: placedNodes.map { ($0.id, $0) })
            for key in allPointsByID.keys {
                allPointsByID[key] = CGPoint(x: allPointsByID[key]!.x + offsetX, y: allPointsByID[key]!.y + offsetY)
            }
        }
        let shiftedSubgraphs = placedSubgraphs.map {
            PlacedSubgraph(
                id: $0.id,
                title: $0.title,
                rect: $0.rect.offsetBy(dx: offsetX, dy: offsetY),
                depth: $0.depth
            )
        }
        let adjustedSize = CGSize(
            width: max(finalSize.width + offsetX, contentBounds.width),
            height: max(finalSize.height + offsetY, contentBounds.height)
        )

        // 9. Route edges through dummy waypoints with distributed hierarchical port attachment
        // Pre-sort outgoing/incoming edges per node by neighbor cross-position so ports don't cross
        var outgoingOrder: [String: [Int]] = [:]
        var incomingOrder: [String: [Int]] = [:]
        for edge in spec.edges where edge.from != edge.to {
            outgoingOrder[edge.from, default: []].append(edge.id)
            incomingOrder[edge.to, default: []].append(edge.id)
        }
        func crossCoord(_ pt: CGPoint) -> CGFloat { isHorizontal ? pt.y : pt.x }
        for (nodeID, ids) in outgoingOrder {
            outgoingOrder[nodeID] = ids.sorted { a, b in
                let chainA = edgeChains[a] ?? [spec.edges[a].from, spec.edges[a].to]
                let chainB = edgeChains[b] ?? [spec.edges[b].from, spec.edges[b].to]
                let nextA = reversedEdgeIDs.contains(a) ? chainA[max(0, chainA.count - 2)] : chainA[min(1, chainA.count - 1)]
                let nextB = reversedEdgeIDs.contains(b) ? chainB[max(0, chainB.count - 2)] : chainB[min(1, chainB.count - 1)]
                return crossCoord(allPointsByID[nextA] ?? .zero) < crossCoord(allPointsByID[nextB] ?? .zero)
            }
        }
        for (nodeID, ids) in incomingOrder {
            incomingOrder[nodeID] = ids.sorted { a, b in
                let chainA = edgeChains[a] ?? [spec.edges[a].from, spec.edges[a].to]
                let chainB = edgeChains[b] ?? [spec.edges[b].from, spec.edges[b].to]
                let prevA = reversedEdgeIDs.contains(a) ? chainA[min(1, chainA.count - 1)] : chainA[max(0, chainA.count - 2)]
                let prevB = reversedEdgeIDs.contains(b) ? chainB[min(1, chainB.count - 1)] : chainB[max(0, chainB.count - 2)]
                return crossCoord(allPointsByID[prevA] ?? .zero) < crossCoord(allPointsByID[prevB] ?? .zero)
            }
        }

        func portPoint(
            on node: PlacedNode,
            isSource: Bool,
            isReversedEdge: Bool,
            slotIndex: Int,
            slotCount: Int
        ) -> CGPoint {
            let r = node.rect
            let fraction: CGFloat = slotCount <= 1
                ? 0.5
                : 0.22 + (0.56 * CGFloat(slotIndex) / CGFloat(slotCount - 1))

            // Determine which side of the node this port sits on
            let goingForward = isSource ? !isReversedEdge : isReversedEdge
            switch spec.direction {
            case .topToBottom:
                if node.shape == .diamond || node.shape == .circle {
                    return CGPoint(x: r.midX, y: goingForward ? r.maxY : r.minY)
                }
                return CGPoint(x: r.minX + r.width * fraction, y: goingForward ? r.maxY : r.minY)
            case .bottomToTop:
                if node.shape == .diamond || node.shape == .circle {
                    return CGPoint(x: r.midX, y: goingForward ? r.minY : r.maxY)
                }
                return CGPoint(x: r.minX + r.width * fraction, y: goingForward ? r.minY : r.maxY)
            case .leftToRight:
                if node.shape == .diamond || node.shape == .circle {
                    return CGPoint(x: goingForward ? r.maxX : r.minX, y: r.midY)
                }
                return CGPoint(x: goingForward ? r.maxX : r.minX, y: r.minY + r.height * fraction)
            case .rightToLeft:
                if node.shape == .diamond || node.shape == .circle {
                    return CGPoint(x: goingForward ? r.minX : r.maxX, y: r.midY)
                }
                return CGPoint(x: goingForward ? r.minX : r.maxX, y: r.minY + r.height * fraction)
            }
        }

        var placedEdges: [PlacedEdge] = []
        for edge in spec.edges {
            guard let fromNode = placedNodeByID[edge.from],
                  let toNode = placedNodeByID[edge.to] else { continue }

            if edge.from == edge.to {
                // Self-loop on the right side
                let r = fromNode.rect
                let p1 = CGPoint(x: r.maxX, y: r.midY - 8)
                let p2 = CGPoint(x: r.maxX + 28, y: r.midY - 22)
                let p3 = CGPoint(x: r.maxX + 28, y: r.midY + 22)
                let p4 = CGPoint(x: r.maxX, y: r.midY + 8)
                placedEdges.append(
                    PlacedEdge(
                        id: edge.id,
                        from: edge.from,
                        to: edge.to,
                        label: edge.label,
                        style: edge.style,
                        arrowStart: edge.arrowStart,
                        arrowEnd: edge.arrowEnd,
                        points: [p1, p2, p3, p4],
                        labelCenter: edge.label != nil ? CGPoint(x: r.maxX + 32, y: r.midY) : nil
                    )
                )
                continue
            }

            let isRev = reversedEdgeIDs.contains(edge.id)
            var chain = edgeChains[edge.id] ?? [edge.from, edge.to]
            if isRev {
                chain.reverse()
            }

            var pts: [CGPoint] = chain.compactMap { allPointsByID[$0] }
            guard pts.count >= 2 else { continue }

            let outList = outgoingOrder[edge.from] ?? [edge.id]
            let inList = incomingOrder[edge.to] ?? [edge.id]
            let outSlot = outList.firstIndex(of: edge.id) ?? 0
            let inSlot = inList.firstIndex(of: edge.id) ?? 0

            pts[0] = portPoint(
                on: fromNode,
                isSource: true,
                isReversedEdge: isRev,
                slotIndex: outSlot,
                slotCount: outList.count
            )
            pts[pts.count - 1] = portPoint(
                on: toNode,
                isSource: false,
                isReversedEdge: isRev,
                slotIndex: inSlot,
                slotCount: inList.count
            )

            let labelCenter = edge.label != nil ? midpointAlongPolyline(pts) : nil
            placedEdges.append(
                PlacedEdge(
                    id: edge.id,
                    from: edge.from,
                    to: edge.to,
                    label: edge.label,
                    style: edge.style,
                    arrowStart: edge.arrowStart,
                    arrowEnd: edge.arrowEnd,
                    points: pts,
                    labelCenter: labelCenter
                )
            )
        }

        return MermaidFlowchartLayout(
            size: adjustedSize,
            isHorizontal: isHorizontal,
            nodes: placedNodes,
            edges: placedEdges,
            subgraphs: shiftedSubgraphs
        )
    }

    // MARK: - Helpers

    private static func barycenter(
        of id: String,
        neighbors: [String]?,
        positions: [String: Double],
        fallback: Double
    ) -> Double {
        guard let neighbors, !neighbors.isEmpty else { return fallback }
        let vals = neighbors.compactMap { positions[$0] }
        guard !vals.isEmpty else { return fallback }
        return vals.reduce(0, +) / Double(vals.count)
    }

    private static func measureNodeSize(
        node: MermaidFlowchartSpec.Node,
        maxTextWidth: CGFloat,
        fontSize: CGFloat
    ) -> CGSize {
        let text = node.label.isEmpty ? node.id : node.label
        let measured: CGSize

        #if canImport(UIKit)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 2
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph
        ]
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs,
            context: nil
        )
        measured = CGSize(width: ceil(rect.width), height: ceil(rect.height))
        #else
        let lines = text.components(separatedBy: "\n")
        let longest = lines.map(\.count).max() ?? 1
        let estW = min(maxTextWidth, CGFloat(longest) * fontSize * 0.58)
        let lineCount = max(lines.count, Int(ceil(CGFloat(text.count) * fontSize * 0.58 / max(1, estW))))
        measured = CGSize(width: estW, height: CGFloat(lineCount) * (fontSize + 5))
        #endif

        switch node.shape {
        case .diamond:
            // Diamond needs extra space so text stays inside the sloped edges
            let w = max(92, measured.width * 1.48 + 32)
            let h = max(62, measured.height * 1.48 + 26)
            return CGSize(width: w, height: h)
        case .circle:
            let diameter = max(56, hypot(measured.width, measured.height) + 22)
            return CGSize(width: diameter, height: diameter)
        case .hexagon:
            return CGSize(width: max(84, measured.width + 44), height: max(42, measured.height + 22))
        case .stadium:
            return CGSize(width: max(84, measured.width + 36), height: max(40, measured.height + 20))
        case .cylinder:
            return CGSize(width: max(84, measured.width + 28), height: max(48, measured.height + 30))
        case .subroutine:
            return CGSize(width: max(88, measured.width + 38), height: max(40, measured.height + 20))
        case .parallelogram:
            return CGSize(width: max(88, measured.width + 40), height: max(40, measured.height + 20))
        case .rectangle, .rounded:
            return CGSize(width: max(76, measured.width + 28), height: max(40, measured.height + 20))
        }
    }

    private static func computeSubgraphs(
        _ subgraphs: [MermaidFlowchartSpec.Subgraph],
        nodeRects: [String: CGRect]
    ) -> [PlacedSubgraph] {
        guard !subgraphs.isEmpty else { return [] }

        let byID = Dictionary(uniqueKeysWithValues: subgraphs.map { ($0.id, $0) })
        func depth(of id: String) -> Int {
            var d = 0
            var cur = byID[id]?.parentID
            var seen = Set<String>([id])
            while let p = cur, !seen.contains(p) {
                seen.insert(p)
                d += 1
                cur = byID[p]?.parentID
            }
            return d
        }

        // Compute bottom-up (deepest first) so parent subgraphs enclose children
        let sorted = subgraphs.sorted { depth(of: $0.id) > depth(of: $1.id) }
        var rectByID: [String: CGRect] = [:]

        for sg in sorted {
            var box: CGRect?
            for nodeID in sg.nodeIDs {
                if let nr = nodeRects[nodeID] {
                    box = box.map { $0.union(nr) } ?? nr
                }
            }
            for child in subgraphs where child.parentID == sg.id {
                if let cr = rectByID[child.id] {
                    box = box.map { $0.union(cr) } ?? cr
                }
            }
            guard let inner = box else { continue }
            let headerHeight: CGFloat = sg.title.isEmpty ? 14 : 30
            let padX: CGFloat = 16
            let padBottom: CGFloat = 14
            rectByID[sg.id] = CGRect(
                x: inner.minX - padX,
                y: inner.minY - headerHeight,
                width: inner.width + padX * 2,
                height: inner.height + headerHeight + padBottom
            )
        }

        return subgraphs.compactMap { sg in
            guard let rect = rectByID[sg.id] else { return nil }
            return PlacedSubgraph(id: sg.id, title: sg.title, rect: rect, depth: depth(of: sg.id))
        }.sorted { $0.depth < $1.depth }
    }

    private static func borderPoint(of node: PlacedNode, toward target: CGPoint) -> CGPoint {
        let r = node.rect
        let cx = r.midX
        let cy = r.midY
        let dx = target.x - cx
        let dy = target.y - cy
        if abs(dx) < 0.001 && abs(dy) < 0.001 {
            return CGPoint(x: cx, y: cy)
        }

        switch node.shape {
        case .circle:
            let radius = min(r.width, r.height) / 2
            let len = hypot(dx, dy)
            return CGPoint(x: cx + dx / len * radius, y: cy + dy / len * radius)

        case .diamond:
            let hw = r.width / 2
            let hh = r.height / 2
            let t = 1.0 / (abs(dx) / max(1, hw) + abs(dy) / max(1, hh))
            return CGPoint(x: cx + dx * t, y: cy + dy * t)

        default:
            let hw = r.width / 2
            let hh = r.height / 2
            let sx = abs(dx) > 0.001 ? hw / abs(dx) : .greatestFiniteMagnitude
            let sy = abs(dy) > 0.001 ? hh / abs(dy) : .greatestFiniteMagnitude
            let scale = min(sx, sy)
            return CGPoint(x: cx + dx * scale, y: cy + dy * scale)
        }
    }

    private static func midpointAlongPolyline(_ pts: [CGPoint]) -> CGPoint {
        guard pts.count >= 2 else { return pts.first ?? .zero }
        var totalLen: CGFloat = 0
        var segLens: [CGFloat] = []
        for i in 0..<(pts.count - 1) {
            let l = hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
            segLens.append(l)
            totalLen += l
        }
        let target = totalLen / 2
        var accum: CGFloat = 0
        for i in 0..<segLens.count {
            let l = segLens[i]
            if accum + l >= target && l > 0.001 {
                let frac = (target - accum) / l
                return CGPoint(
                    x: pts[i].x + (pts[i + 1].x - pts[i].x) * frac,
                    y: pts[i].y + (pts[i + 1].y - pts[i].y) * frac
                )
            }
            accum += l
        }
        return pts[pts.count / 2]
    }

    // MARK: - Interactive Hit-Testing & Focus

    /// Returns the topmost placed node whose bounding box contains `worldPoint`, if any.
    func nodeID(at worldPoint: CGPoint) -> String? {
        nodes.reversed().first { $0.rect.contains(worldPoint) }?.id
    }

    /// Returns the closed 1-hop neighborhood of `nodeID`: the node itself, all directly
    /// connected neighbor nodes, and all visible incident edge IDs.
    func closedNeighborhood(of nodeID: String) -> (nodeIDs: Set<String>, edgeIDs: Set<Int>) {
        var neighborNodes: Set<String> = [nodeID]
        var incidentEdges: Set<Int> = []
        for edge in edges where edge.style != .invisible {
            if edge.from == nodeID || edge.to == nodeID {
                incidentEdges.insert(edge.id)
                neighborNodes.insert(edge.from)
                neighborNodes.insert(edge.to)
            }
        }
        return (nodeIDs: neighborNodes, edgeIDs: incidentEdges)
    }
}

// MARK: - Viewport Camera

/// Pure 2D camera mapping diagram world coordinates to screen coordinates via
/// `screenPoint = worldPoint * scale + translation`.
struct MermaidViewportCamera: Equatable {
    var translation: CGPoint
    var scale: CGFloat

    static let identity = MermaidViewportCamera(translation: .zero, scale: 1.0)

    static func fit(
        contentSize: CGSize,
        viewportSize: CGSize,
        padding: CGFloat = 24,
        maxInitialScale: CGFloat = 1.0
    ) -> MermaidViewportCamera {
        guard viewportSize.width > 0, viewportSize.height > 0 else {
            return MermaidViewportCamera(translation: .zero, scale: max(0.0001, min(1.0, maxInitialScale)))
        }
        let safeContentW = max(1, contentSize.width)
        let safeContentH = max(1, contentSize.height)
        let availableW = max(1, viewportSize.width - padding * 2)
        let availableH = max(1, viewportSize.height - padding * 2)
        let scale = min(maxInitialScale, min(availableW / safeContentW, availableH / safeContentH))
        let tx = (viewportSize.width - contentSize.width * scale) / 2
        let ty = (viewportSize.height - contentSize.height * scale) / 2
        return MermaidViewportCamera(translation: CGPoint(x: tx, y: ty), scale: scale)
    }

    func worldPoint(for screenPoint: CGPoint) -> CGPoint {
        let safeScale = max(0.0001, scale)
        return CGPoint(
            x: (screenPoint.x - translation.x) / safeScale,
            y: (screenPoint.y - translation.y) / safeScale
        )
    }

    func zooming(
        to newScale: CGFloat,
        anchoredAt screenPoint: CGPoint,
        minScale: CGFloat = 0.2,
        maxScale: CGFloat = 4.0
    ) -> MermaidViewportCamera {
        let clamped = min(maxScale, max(minScale, newScale))
        let world = worldPoint(for: screenPoint)
        let newTx = screenPoint.x - world.x * clamped
        let newTy = screenPoint.y - world.y * clamped
        return MermaidViewportCamera(translation: CGPoint(x: newTx, y: newTy), scale: clamped)
    }

    func panning(by delta: CGSize) -> MermaidViewportCamera {
        MermaidViewportCamera(
            translation: CGPoint(x: translation.x + delta.width, y: translation.y + delta.height),
            scale: scale
        )
    }

    func smartZoomToggle(
        at screenPoint: CGPoint,
        contentSize: CGSize,
        viewportSize: CGSize,
        padding: CGFloat = 24
    ) -> MermaidViewportCamera {
        let fitted = Self.fit(contentSize: contentSize, viewportSize: viewportSize, padding: padding)
        if abs(scale - fitted.scale) <= 0.05 {
            let targetScale: CGFloat = fitted.scale >= 0.9 ? 1.6 : 1.0
            return zooming(to: targetScale, anchoredAt: screenPoint)
        }
        return fitted
    }
}
