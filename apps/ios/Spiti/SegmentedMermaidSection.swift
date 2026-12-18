import SwiftUI
import UIKit

/// Native ` ```mermaid ` flowchart widget that renders flowcharts via SwiftUI `Canvas`
/// with a full-screen zoomable viewer and a live-preview source editor sheet.
struct SegmentedMermaidSection: View {
    let rawCode: String
    let appearance: AppearanceSettings
    let allowsEditing: Bool

    let onUpdateRawCode: (String) -> Void
    var onDelete: (() -> Void)? = nil

    @State private var showsEditorSheet = false
    @State private var showsExpandedSheet = false

    private var parsedSpec: MermaidFlowchartSpec? {
        MermaidFlowchartParser.parse(rawCode)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let spec = parsedSpec {
                let layout = MermaidFlowchartLayout.compute(for: spec)
                MermaidDiagramCard(layout: layout, spec: spec)
                    .contextMenu {
                        Button {
                            showsExpandedSheet = true
                        } label: {
                            Label("Expand Diagram", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        if allowsEditing {
                            Button {
                                showsEditorSheet = true
                            } label: {
                                Label("Edit Mermaid…", systemImage: "pencil")
                            }
                        }
                        Button {
                            UIPasteboard.general.string = rawCode
                        } label: {
                            Label("Copy Mermaid Source", systemImage: "doc.on.doc")
                        }
                        if allowsEditing, let onDelete {
                            Divider()
                            Button(role: .destructive) {
                                onDelete()
                            } label: {
                                Label("Delete Diagram", systemImage: "trash")
                            }
                        }
                    }
                    .sheet(isPresented: $showsExpandedSheet) {
                        MermaidExpandedSheet(layout: layout, spec: spec)
                    }
            }

            HStack(spacing: 12) {
                Button {
                    showsExpandedSheet = true
                } label: {
                    Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mermaid-expand-button")

                if allowsEditing {
                    Button {
                        showsEditorSheet = true
                    } label: {
                        Label("Edit Diagram", systemImage: "pencil")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mermaid-edit-button")
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .accessibilityIdentifier("segmented-mermaid")
        .sheet(isPresented: $showsEditorSheet) {
            MermaidBlockEditorSheet(
                initialRawCode: rawCode,
                onSave: onUpdateRawCode
            )
        }
    }
}

// MARK: - Diagram Card Container

private struct MermaidDiagramCard: View {
    let layout: MermaidFlowchartLayout
    let spec: MermaidFlowchartSpec

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            MermaidFlowchartCanvasView(layout: layout)
                .frame(width: layout.size.width, height: layout.size.height)
                .containerRelativeFrame(.horizontal, alignment: .center) { containerWidth, _ in
                    max(containerWidth, layout.size.width)
                }
        }
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(.separator).opacity(0.45), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        let nodeWord = spec.nodes.count == 1 ? "node" : "nodes"
        let edgeWord = spec.edges.count == 1 ? "connection" : "connections"
        return "Flowchart diagram with \(spec.nodes.count) \(nodeWord) and \(spec.edges.count) \(edgeWord)"
    }
}

// MARK: - Native Canvas Renderer

struct MermaidFlowchartCanvasView: View {
    let layout: MermaidFlowchartLayout

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = DiagramPalette(colorScheme: colorScheme)
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                // 1. Subgraph containers (outermost first)
                for subgraph in layout.subgraphs {
                    drawSubgraph(subgraph, in: &context, palette: palette)
                }

                // 2. Edges + arrowheads
                for edge in layout.edges where edge.style != .invisible {
                    drawEdge(edge, in: &context, palette: palette)
                }

                // 3. Node shapes (fill & border)
                for node in layout.nodes {
                    drawNodeShape(node, in: &context, palette: palette)
                }

                // 4. Edge label pills drawn above edges
                for edge in layout.edges where edge.style != .invisible {
                    if let label = edge.label, !label.isEmpty, let center = edge.labelCenter {
                        drawEdgeLabel(label, at: center, in: &context, palette: palette)
                    }
                }
            }

            // 5. Crisp native SwiftUI centered multi-line node labels
            ForEach(layout.nodes) { node in
                let textInsetX: CGFloat = (node.shape == .diamond || node.shape == .hexagon) ? 18 : 12
                let textInsetY: CGFloat = node.shape == .cylinder ? 14 : 8
                Text(node.label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(nodeTextColor(for: node, palette: palette))
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .frame(
                        width: max(20, node.rect.width - textInsetX * 2),
                        height: max(16, node.rect.height - textInsetY * 2),
                        alignment: .center
                    )
                    .position(x: node.rect.midX, y: node.rect.midY)
            }
        }
    }

    private func nodeTextColor(
        for node: MermaidFlowchartLayout.PlacedNode,
        palette: DiagramPalette
    ) -> Color {
        if let explicitText = node.style?.textColor {
            return explicitText.swiftUIColor
        } else if let explicitFill = node.style?.fill {
            return Color(uiColor: explicitFill.contrastingTextUIColor)
        } else {
            return palette.nodeText
        }
    }

    // MARK: - Drawing Primitives

    private struct DiagramPalette {
        let nodeFill: Color
        let nodeStroke: Color
        let nodeText: Color
        let edgeStroke: Color
        let edgeLabelFill: Color
        let edgeLabelStroke: Color
        let edgeLabelText: Color
        let subgraphFill: Color
        let subgraphStroke: Color
        let subgraphTitle: Color

        init(colorScheme: ColorScheme) {
            if colorScheme == .dark {
                nodeFill = Color(uiColor: .tertiarySystemBackground)
                nodeStroke = Color.white.opacity(0.24)
                nodeText = Color.primary
                edgeStroke = Color.white.opacity(0.48)
                edgeLabelFill = Color(uiColor: .secondarySystemGroupedBackground)
                edgeLabelStroke = Color.white.opacity(0.18)
                edgeLabelText = Color.secondary
                subgraphFill = Color.white.opacity(0.04)
                subgraphStroke = Color.white.opacity(0.16)
                subgraphTitle = Color.secondary
            } else {
                nodeFill = Color(uiColor: .systemBackground)
                nodeStroke = Color.black.opacity(0.18)
                nodeText = Color.primary
                edgeStroke = Color.black.opacity(0.42)
                edgeLabelFill = Color(uiColor: .secondarySystemGroupedBackground)
                edgeLabelStroke = Color.black.opacity(0.12)
                edgeLabelText = Color.secondary
                subgraphFill = Color.black.opacity(0.03)
                subgraphStroke = Color.black.opacity(0.14)
                subgraphTitle = Color.secondary
            }
        }
    }

    private func drawSubgraph(
        _ subgraph: MermaidFlowchartLayout.PlacedSubgraph,
        in context: inout GraphicsContext,
        palette: DiagramPalette
    ) {
        let path = Path(roundedRect: subgraph.rect, cornerRadius: 10, style: .continuous)
        context.fill(path, with: .color(palette.subgraphFill))
        context.stroke(
            path,
            with: .color(palette.subgraphStroke),
            style: StrokeStyle(lineWidth: 1, dash: [5, 4])
        )

        if !subgraph.title.isEmpty {
            let resolved = context.resolve(
                Text(subgraph.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(palette.subgraphTitle)
            )
            context.draw(
                resolved,
                at: CGPoint(x: subgraph.rect.minX + 12, y: subgraph.rect.minY + 14),
                anchor: .leading
            )
        }
    }

    private func drawEdge(
        _ edge: MermaidFlowchartLayout.PlacedEdge,
        in context: inout GraphicsContext,
        palette: DiagramPalette
    ) {
        guard edge.points.count >= 2 else { return }

        let (path, startTangentFrom, endTangentFrom) = smoothPathAndTangents(
            through: edge.points,
            isVerticalFlow: !layout.isHorizontal
        )
        let lineWidth: CGFloat = edge.style == .thick ? 2.4 : 1.4
        let dash: [CGFloat] = edge.style == .dashed ? [5, 4] : []
        let strokeStyle = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dash)

        context.stroke(path, with: .color(palette.edgeStroke), style: strokeStyle)

        if edge.arrowEnd != .none {
            let tip = edge.points[edge.points.count - 1]
            drawArrowHead(edge.arrowEnd, tip: tip, from: endTangentFrom, in: &context, color: palette.edgeStroke)
        }
        if edge.arrowStart != .none {
            let tip = edge.points[0]
            drawArrowHead(edge.arrowStart, tip: tip, from: startTangentFrom, in: &context, color: palette.edgeStroke)
        }
    }

    /// Builds a smooth hierarchical cubic Bézier path through `points`, returning exact tangent
    /// reference points for start and end arrowheads so arrowheads align flush with the curve.
    private func smoothPathAndTangents(through points: [CGPoint], isVerticalFlow: Bool) -> (Path, CGPoint, CGPoint) {
        var path = Path()
        guard let first = points.first, points.count >= 2 else {
            return (path, .zero, .zero)
        }
        path.move(to: first)

        var firstControl = points[1]
        var lastControl = points[points.count - 2]

        for i in 0..<(points.count - 1) {
            let p0 = points[i]
            let p1 = points[i + 1]
            let c1: CGPoint
            let c2: CGPoint
            if isVerticalFlow {
                let midY = (p0.y + p1.y) / 2
                c1 = CGPoint(x: p0.x, y: midY)
                c2 = CGPoint(x: p1.x, y: midY)
            } else {
                let midX = (p0.x + p1.x) / 2
                c1 = CGPoint(x: midX, y: p0.y)
                c2 = CGPoint(x: midX, y: p1.y)
            }
            path.addCurve(to: p1, control1: c1, control2: c2)
            if i == 0 { firstControl = c1 }
            if i == points.count - 2 { lastControl = c2 }
        }

        return (path, firstControl, lastControl)
    }

    private func drawArrowHead(
        _ kind: MermaidFlowchartSpec.ArrowEnd,
        tip: CGPoint,
        from prev: CGPoint,
        in context: inout GraphicsContext,
        color: Color
    ) {
        let angle = atan2(tip.y - prev.y, tip.x - prev.x)
        switch kind {
        case .none:
            return
        case .arrow:
            let length: CGFloat = 9
            let spread: CGFloat = 0.44
            let p1 = CGPoint(
                x: tip.x - length * cos(angle - spread),
                y: tip.y - length * sin(angle - spread)
            )
            let p2 = CGPoint(
                x: tip.x - length * cos(angle + spread),
                y: tip.y - length * sin(angle + spread)
            )
            var arrow = Path()
            arrow.move(to: tip)
            arrow.addLine(to: p1)
            arrow.addLine(to: p2)
            arrow.closeSubpath()
            context.fill(arrow, with: .color(color))
        case .circle:
            let r: CGFloat = 3.5
            let center = CGPoint(x: tip.x - r * cos(angle), y: tip.y - r * sin(angle))
            let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            context.fill(circle, with: .color(color))
        case .cross:
            let size: CGFloat = 4
            let c = CGPoint(x: tip.x - 4 * cos(angle), y: tip.y - 4 * sin(angle))
            var cross = Path()
            cross.move(to: CGPoint(x: c.x - size, y: c.y - size))
            cross.addLine(to: CGPoint(x: c.x + size, y: c.y + size))
            cross.move(to: CGPoint(x: c.x + size, y: c.y - size))
            cross.addLine(to: CGPoint(x: c.x - size, y: c.y + size))
            context.stroke(cross, with: .color(color), lineWidth: 1.5)
        }
    }

    private func drawEdgeLabel(
        _ label: String,
        at center: CGPoint,
        in context: inout GraphicsContext,
        palette: DiagramPalette
    ) {
        let text = Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(palette.edgeLabelText)
        let resolved = context.resolve(text)
        let textSize = resolved.measure(in: CGSize(width: 160, height: 60))
        let pillRect = CGRect(
            x: center.x - textSize.width / 2 - 7,
            y: center.y - textSize.height / 2 - 3,
            width: textSize.width + 14,
            height: textSize.height + 6
        )
        let pill = Path(roundedRect: pillRect, cornerRadius: 6, style: .continuous)
        context.fill(pill, with: .color(palette.edgeLabelFill))
        context.stroke(pill, with: .color(palette.edgeLabelStroke), lineWidth: 0.75)
        context.draw(resolved, at: center, anchor: .center)
    }

    private func drawNodeShape(
        _ node: MermaidFlowchartLayout.PlacedNode,
        in context: inout GraphicsContext,
        palette: DiagramPalette
    ) {
        let fill = node.style?.fill?.swiftUIColor ?? palette.nodeFill
        let stroke = node.style?.stroke?.swiftUIColor ?? palette.nodeStroke

        let rect = node.rect
        let shapePath = pathForNodeShape(node.shape, in: rect)

        context.fill(shapePath, with: .color(fill))
        context.stroke(shapePath, with: .color(stroke), lineWidth: 1.2)

        // Extra shape details
        if node.shape == .subroutine {
            let inset: CGFloat = 7
            var lines = Path()
            lines.move(to: CGPoint(x: rect.minX + inset, y: rect.minY))
            lines.addLine(to: CGPoint(x: rect.minX + inset, y: rect.maxY))
            lines.move(to: CGPoint(x: rect.maxX - inset, y: rect.minY))
            lines.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY))
            context.stroke(lines, with: .color(stroke), lineWidth: 1.1)
        } else if node.shape == .cylinder {
            let capH = min(10, rect.height * 0.22)
            let topEllipse = Path(ellipseIn: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: capH * 2))
            context.stroke(topEllipse, with: .color(stroke), lineWidth: 1.1)
        }
    }

    private func pathForNodeShape(_ shape: MermaidFlowchartSpec.NodeShape, in rect: CGRect) -> Path {
        switch shape {
        case .rectangle, .subroutine:
            return Path(roundedRect: rect, cornerRadius: 8, style: .continuous)
        case .rounded:
            return Path(roundedRect: rect, cornerRadius: 14, style: .continuous)
        case .stadium:
            return Path(roundedRect: rect, cornerRadius: rect.height / 2, style: .continuous)
        case .circle:
            return Path(ellipseIn: rect)
        case .diamond:
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.closeSubpath()
            return path
        case .hexagon:
            let cut = min(16, rect.width * 0.18)
            var path = Path()
            path.move(to: CGPoint(x: rect.minX + cut, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + cut, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.closeSubpath()
            return path
        case .parallelogram:
            let skew = min(14, rect.width * 0.16)
            var path = Path()
            path.move(to: CGPoint(x: rect.minX + skew, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - skew, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        case .cylinder:
            let capH = min(10, rect.height * 0.22)
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + capH))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY + capH),
                control: CGPoint(x: rect.midX, y: rect.minY - capH * 0.6)
            )
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - capH))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX, y: rect.maxY - capH),
                control: CGPoint(x: rect.midX, y: rect.maxY + capH * 0.6)
            )
            path.closeSubpath()
            return path
        }
    }
}

// MARK: - Full-Screen Zoomable Viewer Sheet

private struct MermaidExpandedSheet: View {
    let layout: MermaidFlowchartLayout
    let spec: MermaidFlowchartSpec

    @Environment(\.dismiss) private var dismiss
    @State private var zoomScale: CGFloat = 1.0

    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                MermaidFlowchartCanvasView(layout: layout)
                    .frame(width: layout.size.width, height: layout.size.height)
                    .scaleEffect(zoomScale, anchor: .topLeading)
                    .frame(
                        width: layout.size.width * zoomScale,
                        height: layout.size.height * zoomScale,
                        alignment: .topLeading
                    )
                    .padding(24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Flowchart")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        zoomScale = max(0.5, zoomScale - 0.25)
                    } label: {
                        Label("Zoom Out", systemImage: "minus.magnifyingglass")
                    }
                    Button {
                        zoomScale = 1.0
                    } label: {
                        Label("Reset Zoom", systemImage: "1.magnifyingglass")
                    }
                    Button {
                        zoomScale = min(2.5, zoomScale + 0.25)
                    } label: {
                        Label("Zoom In", systemImage: "plus.magnifyingglass")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
    }
}

// MARK: - Live-Preview Source Editor Sheet

struct MermaidBlockEditorSheet: View {
    let initialRawCode: String
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draftCode: String

    init(initialRawCode: String, onSave: @escaping (String) -> Void) {
        self.initialRawCode = initialRawCode
        self.onSave = onSave
        _draftCode = State(initialValue: initialRawCode)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let spec = MermaidFlowchartParser.parse(draftCode) {
                    let layout = MermaidFlowchartLayout.compute(for: spec)
                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        MermaidFlowchartCanvasView(layout: layout)
                            .frame(width: layout.size.width, height: layout.size.height)
                            .padding(12)
                    }
                    .frame(maxHeight: 260)
                    .background(Color(.secondarySystemGroupedBackground))
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text("Not a valid Mermaid flowchart — saving will keep this as a code block.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                }

                Divider()

                TextEditor(text: $draftCode)
                    .font(.system(.callout, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(12)
            }
            .navigationTitle("Edit Flowchart")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(draftCode)
                        dismiss()
                    }
                }
            }
        }
    }
}
