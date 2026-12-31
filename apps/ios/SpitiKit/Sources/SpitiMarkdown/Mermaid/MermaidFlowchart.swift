import CoreGraphics
import SpitiDesignSystem
import SpitiCore
import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Mermaid Flowchart AST

public struct MermaidFlowchartSpec: Equatable {
    public enum Direction: String, Equatable {
        case topToBottom = "TD"
        case bottomToTop = "BT"
        case leftToRight = "LR"
        case rightToLeft = "RL"

        public var isHorizontal: Bool {
            self == .leftToRight || self == .rightToLeft
        }

        public var isReversed: Bool {
            self == .bottomToTop || self == .rightToLeft
        }
    }

    public enum NodeShape: Equatable {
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

    public enum EdgeStyle: Equatable {
        case solid
        case dashed
        case thick
        case invisible
    }

    public enum ArrowEnd: Equatable {
        case none
        case arrow
        case circle
        case cross
    }

    public struct NodeStyle: Equatable {
        public var fill: CardColorSpec?
        public var stroke: CardColorSpec?
        public var textColor: CardColorSpec?

        public init(
            fill: CardColorSpec? = nil,
            stroke: CardColorSpec? = nil,
            textColor: CardColorSpec? = nil
        ) {
            self.fill = fill
            self.stroke = stroke
            self.textColor = textColor
        }
    }

    public struct Node: Equatable, Identifiable {
        public let id: String
        public var label: String
        public var shape: NodeShape
        public var subgraphID: String?
        public var style: NodeStyle?

        public init(
            id: String,
            label: String,
            shape: NodeShape,
            subgraphID: String? = nil,
            style: NodeStyle? = nil
        ) {
            self.id = id
            self.label = label
            self.shape = shape
            self.subgraphID = subgraphID
            self.style = style
        }
    }

    public struct Edge: Equatable, Identifiable {
        public let id: Int
        public let from: String
        public let to: String
        public let label: String?
        public let style: EdgeStyle
        public let arrowStart: ArrowEnd
        public let arrowEnd: ArrowEnd

        public init(
            id: Int,
            from: String,
            to: String,
            label: String?,
            style: EdgeStyle,
            arrowStart: ArrowEnd,
            arrowEnd: ArrowEnd
        ) {
            self.id = id
            self.from = from
            self.to = to
            self.label = label
            self.style = style
            self.arrowStart = arrowStart
            self.arrowEnd = arrowEnd
        }
    }

    public struct Subgraph: Equatable, Identifiable {
        public let id: String
        public var title: String
        public var parentID: String?
        public var nodeIDs: [String]

        public init(
            id: String,
            title: String,
            parentID: String? = nil,
            nodeIDs: [String]
        ) {
            self.id = id
            self.title = title
            self.parentID = parentID
            self.nodeIDs = nodeIDs
        }
    }

    public var direction: Direction
    public var nodes: [Node]
    public var edges: [Edge]
    public var subgraphs: [Subgraph]

    public init(
        direction: Direction,
        nodes: [Node],
        edges: [Edge],
        subgraphs: [Subgraph]
    ) {
        self.direction = direction
        self.nodes = nodes
        self.edges = edges
        self.subgraphs = subgraphs
    }
}

// MARK: - Parser

public enum MermaidFlowchartParser {
    public static func parse(_ source: String) -> MermaidFlowchartSpec? {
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
