import CoreGraphics
import Foundation
import SpitiCore
import SpitiDesignSystem
import UIKit

// MARK: - Sugiyama Layered DAG Layout Engine

public struct MermaidFlowchartLayout: Equatable {
    public struct PlacedNode: Equatable, Identifiable {
        public let id: String
        public let label: String
        public let shape: MermaidFlowchartSpec.NodeShape
        public let style: MermaidFlowchartSpec.NodeStyle?
        public let rect: CGRect
    }

    public struct PlacedEdge: Equatable, Identifiable {
        public let id: Int
        public let from: String
        public let to: String
        public let label: String?
        public let style: MermaidFlowchartSpec.EdgeStyle
        public let arrowStart: MermaidFlowchartSpec.ArrowEnd
        public let arrowEnd: MermaidFlowchartSpec.ArrowEnd
        public let points: [CGPoint]
        public let labelCenter: CGPoint?
    }

    public struct PlacedSubgraph: Equatable, Identifiable {
        public let id: String
        public let title: String
        public let rect: CGRect
        public let depth: Int
    }

    public let size: CGSize
    public let isHorizontal: Bool
    public let nodes: [PlacedNode]
    public let edges: [PlacedEdge]
    public let subgraphs: [PlacedSubgraph]

    public static func compute(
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
public struct MermaidViewportCamera: Equatable {
    public var translation: CGPoint
    public var scale: CGFloat

    public init(translation: CGPoint, scale: CGFloat) {
        self.translation = translation
        self.scale = scale
    }

    public static let identity = MermaidViewportCamera(translation: .zero, scale: 1.0)

    public static func fit(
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

    public func worldPoint(for screenPoint: CGPoint) -> CGPoint {
        let safeScale = max(0.0001, scale)
        return CGPoint(
            x: (screenPoint.x - translation.x) / safeScale,
            y: (screenPoint.y - translation.y) / safeScale
        )
    }

    public func zooming(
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

    public func panning(by delta: CGSize) -> MermaidViewportCamera {
        MermaidViewportCamera(
            translation: CGPoint(x: translation.x + delta.width, y: translation.y + delta.height),
            scale: scale
        )
    }

    public func smartZoomToggle(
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
