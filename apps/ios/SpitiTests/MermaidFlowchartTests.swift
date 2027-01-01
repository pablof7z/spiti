import SwiftUI
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import XCTest
@testable import Spiti
@testable import SpitiCore

final class MermaidFlowchartTests: XCTestCase {
    func testParsesAndLaysOutMosaicoNorthStarFlowchart() throws {
        let source = """
        flowchart TD
            client["8. client (shared client_ops + thin CLI / MCP / Pi / Hook adapters)"]
            daemon["7. daemon (typed DaemonRequest/Response + thin RPC wiring + unified client)"]
            session["5. session (lifecycle, admission, delivery, unified Presence)"]
            awareness["6. awareness (read-only fabric_context, who_snapshot, agent_catalog)"]
            store["2. store (local SQLite repos ONLY — zero Nip29View)"]
            fabric["3. fabric (lock-free Nip29ViewStore, wire, NostrRuntime, Nip29Provider)"]
            execution["4. execution (PTY supervisor, ACP/RPC harness, owned AcpRegistry)"]
            domain["1. domain (pure types: Pubkey, ChannelId, ProfileKind, Session, Config, Identity)"]

            client --> daemon
            client --> domain
            daemon --> session
            daemon --> awareness
            daemon --> fabric
            daemon --> store
            session --> store
            session --> fabric
            session --> execution
            session --> domain
            awareness --> store
            awareness --> fabric
            execution --> domain
            fabric --> domain
            store --> domain
        """

        let spec = try XCTUnwrap(MermaidFlowchartParser.parse(source))
        XCTAssertEqual(spec.direction, .topToBottom)
        XCTAssertEqual(spec.nodes.count, 8)
        XCTAssertEqual(spec.edges.count, 15)
        XCTAssertEqual(
            spec.nodes.first(where: { $0.id == "client" })?.label,
            "8. client (shared client_ops + thin CLI / MCP / Pi / Hook adapters)"
        )

        let layout = MermaidFlowchartLayout.compute(for: spec)
        XCTAssertGreaterThan(layout.size.width, 200)
        XCTAssertGreaterThan(layout.size.height, 200)
        XCTAssertEqual(layout.nodes.count, 8)
        XCTAssertEqual(layout.edges.count, 15)

        // Verify strict top-down hierarchy: client above daemon, daemon above session, session above store, store above domain
        let byID = Dictionary(uniqueKeysWithValues: layout.nodes.map { ($0.id, $0) })
        XCTAssertLessThan(try XCTUnwrap(byID["client"]).rect.midY, try XCTUnwrap(byID["daemon"]).rect.midY)
        XCTAssertLessThan(try XCTUnwrap(byID["daemon"]).rect.midY, try XCTUnwrap(byID["session"]).rect.midY)
        XCTAssertLessThan(try XCTUnwrap(byID["session"]).rect.midY, try XCTUnwrap(byID["store"]).rect.midY)
        XCTAssertLessThan(try XCTUnwrap(byID["store"]).rect.midY, try XCTUnwrap(byID["domain"]).rect.midY)

        // Verify no two nodes overlap
        for i in 0..<layout.nodes.count {
            for j in (i + 1)..<layout.nodes.count {
                XCTAssertFalse(
                    layout.nodes[i].rect.intersects(layout.nodes[j].rect),
                    "Nodes \(layout.nodes[i].id) and \(layout.nodes[j].id) should not overlap"
                )
            }
        }
    }

    func testParsesShapesEdgeStylesLabelsChainsAndAmpersand() throws {
        let source = """
        graph LR
            %% Comment should be ignored
            A([Start]) --> B{Is valid?}
            B -->|Yes| C[(Database)]
            B -- No --> D((End))
            C -.->|sync| E{{Cache}} & F[[Worker]]
            E ==> D
        """

        let spec = try XCTUnwrap(MermaidFlowchartParser.parse(source))
        XCTAssertEqual(spec.direction, .leftToRight)
        XCTAssertEqual(spec.nodes.count, 6)
        XCTAssertEqual(spec.nodes.first(where: { $0.id == "A" })?.shape, .stadium)
        XCTAssertEqual(spec.nodes.first(where: { $0.id == "B" })?.shape, .diamond)
        XCTAssertEqual(spec.nodes.first(where: { $0.id == "C" })?.shape, .cylinder)
        XCTAssertEqual(spec.nodes.first(where: { $0.id == "D" })?.shape, .circle)
        XCTAssertEqual(spec.nodes.first(where: { $0.id == "E" })?.shape, .hexagon)
        XCTAssertEqual(spec.nodes.first(where: { $0.id == "F" })?.shape, .subroutine)

        XCTAssertEqual(spec.edges.count, 6)
        XCTAssertEqual(spec.edges.first(where: { $0.from == "B" && $0.to == "C" })?.label, "Yes")
        XCTAssertEqual(spec.edges.first(where: { $0.from == "B" && $0.to == "D" })?.label, "No")
        XCTAssertEqual(spec.edges.first(where: { $0.from == "C" && $0.to == "E" })?.style, .dashed)
        XCTAssertEqual(spec.edges.first(where: { $0.from == "C" && $0.to == "F" })?.label, "sync")
        XCTAssertEqual(spec.edges.first(where: { $0.from == "E" && $0.to == "D" })?.style, .thick)

        let layout = MermaidFlowchartLayout.compute(for: spec)
        let byID = Dictionary(uniqueKeysWithValues: layout.nodes.map { ($0.id, $0) })
        XCTAssertLessThan(try XCTUnwrap(byID["A"]).rect.midX, try XCTUnwrap(byID["B"]).rect.midX)
        XCTAssertLessThan(try XCTUnwrap(byID["B"]).rect.midX, try XCTUnwrap(byID["C"]).rect.midX)
    }

    func testParsesSubgraphsCyclesAndStyles() throws {
        let source = """
        flowchart TD
            subgraph core [Core Layer]
                A[Parse] --> B[Layout]
                B --> A
            end
            B --> B
            classDef accent fill:#3b82f6,stroke:#1d4ed8,color:#ffffff
            class A accent
        """

        let spec = try XCTUnwrap(MermaidFlowchartParser.parse(source))
        XCTAssertEqual(spec.subgraphs.count, 1)
        XCTAssertEqual(spec.subgraphs[0].title, "Core Layer")
        XCTAssertEqual(spec.subgraphs[0].nodeIDs, ["A", "B"])
        XCTAssertNotNil(spec.nodes.first(where: { $0.id == "A" })?.style?.fill)

        let layout = MermaidFlowchartLayout.compute(for: spec)
        XCTAssertEqual(layout.subgraphs.count, 1)
        let sgRect = layout.subgraphs[0].rect
        for node in layout.nodes {
            XCTAssertTrue(sgRect.contains(node.rect), "Subgraph should enclose \(node.id)")
        }
        // Self-loop edge should have 4 curve points
        let selfLoop = try XCTUnwrap(layout.edges.first(where: { $0.from == "B" && $0.to == "B" }))
        XCTAssertEqual(selfLoop.points.count, 4)
    }

    func testRejectsNonFlowchartMermaidTypes() {
        let sequence = """
        sequenceDiagram
            Alice->>Bob: Hello Bob
        """
        XCTAssertNil(MermaidFlowchartParser.parse(sequence))
        XCTAssertNil(MermaidFlowchartParser.parse("flowchart TD\n"))
        XCTAssertNil(MermaidFlowchartParser.parse("not mermaid at all"))
    }

    func testSegmentedDocumentCodecExtractsFlowchartAndPreservesNonFlowchartAsProse() throws {
        let body = """
        # Architecture

        Intro paragraph.

        ```mermaid
        flowchart TD
            A[Client] --> B[Daemon]
        ```

        ```mermaid
        sequenceDiagram
            Alice->>Bob: Hi
        ```
        """

        let doc = SegmentedDocumentCodec.parse(body)
        XCTAssertEqual(doc.title, "Architecture")

        let mermaidBlocks = doc.blocks.filter {
            if case .mermaid = $0 { return true }
            return false
        }
        XCTAssertEqual(mermaidBlocks.count, 1)

        if case .mermaid(_, let rawCode, _) = mermaidBlocks[0] {
            XCTAssertTrue(rawCode.contains("flowchart TD"))
            let serialized = SegmentedDocumentCodec.markdown(for: mermaidBlocks[0])
            XCTAssertTrue(serialized.hasPrefix("```mermaid\n"))
            XCTAssertTrue(serialized.hasSuffix("\n```"))
        } else {
            XCTFail("Expected mermaid block")
        }

        // The sequenceDiagram stays in prose so the user sees its syntax-highlighted code block
        let proseText = doc.blocks.compactMap { block -> String? in
            if case .prose(_, let text) = block { return text }
            return nil
        }.joined(separator: "\n")
        XCTAssertTrue(proseText.contains("sequenceDiagram"))
    }

    func testViewportCameraFitCentersAndScalesToViewport() {
        let fittedWide = MermaidViewportCamera.fit(
            contentSize: CGSize(width: 1000, height: 500),
            viewportSize: CGSize(width: 548, height: 448),
            padding: 24
        )
        // Available is 500 x 400 -> width constrains scale to 0.5
        XCTAssertEqual(fittedWide.scale, 0.5, accuracy: 0.0001)
        // Scaled content is 500 x 250 -> centered in 548 x 448 -> (24, 99)
        XCTAssertEqual(fittedWide.translation.x, 24, accuracy: 0.0001)
        XCTAssertEqual(fittedWide.translation.y, 99, accuracy: 0.0001)

        // Small diagram respects maxInitialScale (1.0) and centers without upscaling
        let fittedSmall = MermaidViewportCamera.fit(
            contentSize: CGSize(width: 200, height: 100),
            viewportSize: CGSize(width: 800, height: 600),
            padding: 24,
            maxInitialScale: 1.0
        )
        XCTAssertEqual(fittedSmall.scale, 1.0, accuracy: 0.0001)
        XCTAssertEqual(fittedSmall.translation.x, 300, accuracy: 0.0001)
        XCTAssertEqual(fittedSmall.translation.y, 250, accuracy: 0.0001)
    }

    func testViewportCameraZoomPreservesCursorAnchorAndClampsScale() {
        let initial = MermaidViewportCamera(translation: CGPoint(x: 40, y: -20), scale: 0.8)
        let anchor = CGPoint(x: 260, y: 180)
        let worldBefore = initial.worldPoint(for: anchor)

        let zoomedIn = initial.zooming(to: 2.2, anchoredAt: anchor)
        XCTAssertEqual(zoomedIn.scale, 2.2, accuracy: 0.0001)
        let worldAfter = zoomedIn.worldPoint(for: anchor)
        XCTAssertEqual(worldAfter.x, worldBefore.x, accuracy: 0.0001)
        XCTAssertEqual(worldAfter.y, worldBefore.y, accuracy: 0.0001)

        // Clamping at minScale and maxScale still preserves anchor
        let clampedMin = initial.zooming(to: 0.01, anchoredAt: anchor, minScale: 0.2, maxScale: 4.0)
        XCTAssertEqual(clampedMin.scale, 0.2, accuracy: 0.0001)
        XCTAssertEqual(clampedMin.worldPoint(for: anchor).x, worldBefore.x, accuracy: 0.0001)
        XCTAssertEqual(clampedMin.worldPoint(for: anchor).y, worldBefore.y, accuracy: 0.0001)

        let clampedMax = initial.zooming(to: 9.0, anchoredAt: anchor, minScale: 0.2, maxScale: 4.0)
        XCTAssertEqual(clampedMax.scale, 4.0, accuracy: 0.0001)
        XCTAssertEqual(clampedMax.worldPoint(for: anchor).x, worldBefore.x, accuracy: 0.0001)
        XCTAssertEqual(clampedMax.worldPoint(for: anchor).y, worldBefore.y, accuracy: 0.0001)
    }

    func testViewportCameraPanAndWorldPointRoundTrip() {
        let camera = MermaidViewportCamera(translation: CGPoint(x: 10, y: 20), scale: 2.0)
        let panned = camera.panning(by: CGSize(width: 30, height: -10))
        XCTAssertEqual(panned.translation.x, 40, accuracy: 0.0001)
        XCTAssertEqual(panned.translation.y, 10, accuracy: 0.0001)
        XCTAssertEqual(panned.scale, 2.0, accuracy: 0.0001)

        let screenPt = CGPoint(x: 140, y: 90)
        let worldPt = panned.worldPoint(for: screenPt)
        XCTAssertEqual(worldPt.x, 50, accuracy: 0.0001)
        XCTAssertEqual(worldPt.y, 40, accuracy: 0.0001)
    }

    func testViewportCameraSmartZoomToggle() {
        let viewport = CGSize(width: 600, height: 400)
        let anchor = CGPoint(x: 350, y: 220)

        // Large content: fit scale < 0.9 -> toggles to 1.0 anchored at tap, then back to fit
        let largeContent = CGSize(width: 1200, height: 800)
        let fittedLarge = MermaidViewportCamera.fit(contentSize: largeContent, viewportSize: viewport, padding: 24)
        XCTAssertLessThan(fittedLarge.scale, 0.9)
        let worldAtAnchor = fittedLarge.worldPoint(for: anchor)

        let zoomedLarge = fittedLarge.smartZoomToggle(at: anchor, contentSize: largeContent, viewportSize: viewport, padding: 24)
        XCTAssertEqual(zoomedLarge.scale, 1.0, accuracy: 0.0001)
        XCTAssertEqual(zoomedLarge.worldPoint(for: anchor).x, worldAtAnchor.x, accuracy: 0.0001)
        XCTAssertEqual(zoomedLarge.worldPoint(for: anchor).y, worldAtAnchor.y, accuracy: 0.0001)

        let backToFitLarge = zoomedLarge.smartZoomToggle(at: anchor, contentSize: largeContent, viewportSize: viewport, padding: 24)
        XCTAssertEqual(backToFitLarge.scale, fittedLarge.scale, accuracy: 0.0001)
        XCTAssertEqual(backToFitLarge.translation.x, fittedLarge.translation.x, accuracy: 0.0001)
        XCTAssertEqual(backToFitLarge.translation.y, fittedLarge.translation.y, accuracy: 0.0001)

        // Compact content: fit scale >= 0.9 -> toggles to 1.6 anchored at tap, then back to fit
        let compactContent = CGSize(width: 300, height: 200)
        let fittedCompact = MermaidViewportCamera.fit(contentSize: compactContent, viewportSize: viewport, padding: 24)
        XCTAssertGreaterThanOrEqual(fittedCompact.scale, 0.9)
        let compactWorldAtAnchor = fittedCompact.worldPoint(for: anchor)

        let zoomedCompact = fittedCompact.smartZoomToggle(at: anchor, contentSize: compactContent, viewportSize: viewport, padding: 24)
        XCTAssertEqual(zoomedCompact.scale, 1.6, accuracy: 0.0001)
        XCTAssertEqual(zoomedCompact.worldPoint(for: anchor).x, compactWorldAtAnchor.x, accuracy: 0.0001)
        XCTAssertEqual(zoomedCompact.worldPoint(for: anchor).y, compactWorldAtAnchor.y, accuracy: 0.0001)

        let backToFitCompact = zoomedCompact.smartZoomToggle(at: anchor, contentSize: compactContent, viewportSize: viewport, padding: 24)
        XCTAssertEqual(backToFitCompact, fittedCompact)
    }

    func testLayoutHitTestAndClosedNeighborhood() throws {
        let source = """
        flowchart TD
            A[Alpha] --> B[Beta]
            B --> C[Gamma]
            C --> D[Delta]
            A ~~~ D
        """
        let spec = try XCTUnwrap(MermaidFlowchartParser.parse(source))
        let layout = MermaidFlowchartLayout.compute(for: spec)
        let nodeB = try XCTUnwrap(layout.nodes.first(where: { $0.id == "B" }))

        // Hit-test inside node B returns "B", outside diagram returns nil
        XCTAssertEqual(layout.nodeID(at: CGPoint(x: nodeB.rect.midX, y: nodeB.rect.midY)), "B")
        XCTAssertNil(layout.nodeID(at: CGPoint(x: -50, y: -50)))

        // Closed neighborhood of B includes A, B, C and their 2 connecting edges, excluding D and C->D
        let neighborhoodB = layout.closedNeighborhood(of: "B")
        XCTAssertEqual(neighborhoodB.nodeIDs, Set(["A", "B", "C"]))
        XCTAssertEqual(neighborhoodB.edgeIDs.count, 2)

        // Invisible link A ~~~ D is excluded from A's visible neighborhood
        let neighborhoodA = layout.closedNeighborhood(of: "A")
        XCTAssertEqual(neighborhoodA.nodeIDs, Set(["A", "B"]))
        XCTAssertEqual(neighborhoodA.edgeIDs.count, 1)
    }

    @MainActor
    func testRendersDiagramSnapshotWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["SPITI_MERMAID_SNAPSHOT"] == "1" else {
            return
        }
        let dirURL = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-mermaid-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let northStar = """
        flowchart TD
            client["8. client (shared client_ops + thin CLI / MCP / Pi / Hook adapters)"]
            daemon["7. daemon (typed DaemonRequest/Response + thin RPC wiring + unified client)"]
            session["5. session (lifecycle, admission, delivery, unified Presence)"]
            awareness["6. awareness (read-only fabric_context, who_snapshot, agent_catalog)"]
            store["2. store (local SQLite repos ONLY — zero Nip29View)"]
            fabric["3. fabric (lock-free Nip29ViewStore, wire, NostrRuntime, Nip29Provider)"]
            execution["4. execution (PTY supervisor, ACP/RPC harness, owned AcpRegistry)"]
            domain["1. domain (pure types: Pubkey, ChannelId, ProfileKind, Session, Config, Identity)"]

            client --> daemon
            client --> domain
            daemon --> session
            daemon --> awareness
            daemon --> fabric
            daemon --> store
            session --> store
            session --> fabric
            session --> execution
            session --> domain
            awareness --> store
            awareness --> fabric
            execution --> domain
            fabric --> domain
            store --> domain
        """
        let spec = try XCTUnwrap(MermaidFlowchartParser.parse(northStar))
        let layout = MermaidFlowchartLayout.compute(for: spec)

        for (name, scheme, bg) in [
            ("north-star-dark.png", ColorScheme.dark, Color(red: 0.11, green: 0.11, blue: 0.12)),
            ("north-star-light.png", ColorScheme.light, Color(red: 0.96, green: 0.96, blue: 0.97))
        ] {
            let view = MermaidFlowchartCanvasView(layout: layout)
                .frame(width: layout.size.width, height: layout.size.height)
                .background(bg)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2.0
            let image = try XCTUnwrap(renderer.uiImage)
            let data = try XCTUnwrap(image.pngData())
            let fileURL = dirURL.appendingPathComponent(name)
            try data.write(to: fileURL)
            print("MERMAID_SNAPSHOT_PATH: \(fileURL.path)")
        }
    }
}
