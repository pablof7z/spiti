import SwiftUI
import XCTest
@testable import Spiti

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
