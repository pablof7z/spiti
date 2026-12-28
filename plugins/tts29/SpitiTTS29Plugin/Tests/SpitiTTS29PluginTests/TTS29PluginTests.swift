#if targetEnvironment(macCatalyst) || os(macOS)
import Foundation
import SpitiPluginKit
import SwiftUI
import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import SpitiTTS29Plugin

@MainActor
final class TTS29PluginTests: XCTestCase {
    private final class StubHostContext: PluginHostContext {
        func mountPoints(for pluginID: String) -> [PluginMountPoint] { [] }
        func noteProperties(for logicalPath: String) -> [String: String] { [:] }
        func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> PluginVirtualPage {
            PluginVirtualPage(nodes: [])
        }
        func readVirtualResource(at logicalPath: String) async throws -> PluginArtifactPayload {
            PluginArtifactPayload(resourceKind: "note", contentType: "text/plain", bytes: Data())
        }
        func invokeVirtualAction(at logicalPath: String, actionID: String, payloadJSON: String) async throws -> PluginActionResult {
            PluginActionResult(ok: false)
        }
        func pollVirtualDelta(at logicalPath: String, sinceCursor: String?, timeoutMs: UInt32) async throws -> PluginProviderDelta? {
            nil
        }
        func openPath(_ logicalPath: String) {}
    }

    func testResolveURLAddressesIndependentItemsAndLeavesAppRoutesToTheSystem() throws {
        let state = TTS29UIPlugin.ProcessState()
        state.cachedTitlesByItemID["abc-123"] = "Known title"
        let plugin = TTS29UIPlugin(processState: state)
        let first = try XCTUnwrap(URL(string: "tts29://abc-123"))
        let second = try XCTUnwrap(URL(string: "tts29://xyz-789"))
        let tripleSlash = try XCTUnwrap(URL(string: "tts29:///triple-42"))
        let appRoute = try XCTUnwrap(URL(string: "tts29://app/open"))

        #if canImport(TTS29PlaybackUI)
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        for (url, itemID) in [(first, "abc-123"), (second, "xyz-789")] {
            guard case .pane(let pane) = plugin.resolveURL(url) else {
                return XCTFail("Expected a pane for \(url)")
            }
            XCTAssertEqual(pane.descriptor.pluginID, TTS29UIPlugin.id)
            XCTAssertEqual(pane.descriptor.paneKind, TTS29UIPlugin.paneKind)
            XCTAssertEqual(pane.capabilities, .allPaneTargets(default: .newTab))
            let payload = try XCTUnwrap(TTS29PanePayload.decode(from: pane.descriptor.payloadJSON))
            XCTAssertEqual(payload.itemID, itemID)
            if itemID == "abc-123" { XCTAssertEqual(pane.descriptor.title, "Known title") }
        }
        #else
        XCTAssertEqual(plugin.resolveURL(first), .system)
        XCTAssertEqual(plugin.resolveURL(second), .system)
        #endif
        XCTAssertEqual(plugin.resolveURL(tripleSlash), .invalid)
        let invalid = try XCTUnwrap(URL(string: "tts29://abc-123/unrecognized"))
        XCTAssertEqual(plugin.resolveURL(invalid), .invalid)
        let invalidTripleSlash = try XCTUnwrap(URL(string: "tts29:///abc-123@other"))
        XCTAssertEqual(plugin.resolveURL(invalidTripleSlash), .invalid)
        XCTAssertEqual(plugin.resolveURL(appRoute), .system)
        #else
        XCTAssertEqual(plugin.resolveURL(first), .unhandled)
        XCTAssertEqual(plugin.resolveURL(second), .unhandled)
        XCTAssertEqual(plugin.resolveURL(tripleSlash), .unhandled)
        XCTAssertEqual(plugin.resolveURL(appRoute), .unhandled)
        #endif

        let webURL = try XCTUnwrap(URL(string: "https://example.com"))
        XCTAssertEqual(plugin.resolveURL(webURL), .unhandled)
        let context = StubHostContext()
        #if canImport(TTS29PlaybackUI)
        let presentation = try XCTUnwrap(plugin.linkPresentation(for: first, context: context))
        XCTAssertEqual(presentation.icon, TTS29UIPlugin.brandIcon)
        XCTAssertEqual(presentation.title, "Known title")
        XCTAssertNil(plugin.linkPresentation(for: tripleSlash, context: context))
        #else
        XCTAssertNil(plugin.linkPresentation(for: first, context: context))
        #endif
        XCTAssertNil(plugin.linkPresentation(for: appRoute, context: context))
        XCTAssertNil(plugin.linkPresentation(for: webURL, context: context))
    }

    func testDuplicateDescriptorPreservesPinnedItemID() throws {
        let plugin = TTS29UIPlugin()
        let context = StubHostContext()
        let original = PluginPaneDescriptor(
            pluginID: TTS29UIPlugin.id,
            paneKind: TTS29UIPlugin.paneKind,
            payloadJSON: TTS29PanePayload(itemID: "pinned-42").encodedJSON(),
            title: "Pinned Update",
            systemImage: "waveform"
        )

        let duplicated = try XCTUnwrap(
            plugin.duplicateDescriptorForSplit(
                sourcePaneID: UUID(),
                descriptor: original,
                context: context
            )
        )
        XCTAssertEqual(duplicated, original)
    }

    #if targetEnvironment(macCatalyst) && canImport(TTS29PlaybackUI) && canImport(TTS29PlayerBridge)
    func testLiveBridgeConnectsTwoPinnedTabsAndRendersEmbeddedPane() async throws {
        let state = TTS29UIPlugin.ProcessState()
        guard state.isBridgeAvailable else {
            throw XCTSkip("TTS29Mac bridge is not running")
        }

        let plugin = TTS29UIPlugin(processState: state)
        let context = StubHostContext()

        let paneA = UUID()
        let paneB = UUID()
        let descA = PluginPaneDescriptor(
            pluginID: TTS29UIPlugin.id,
            paneKind: TTS29UIPlugin.paneKind,
            payloadJSON: TTS29PanePayload(itemID: "transport-first").encodedJSON(),
            title: "TTS29",
            systemImage: "waveform"
        )
        let descB = PluginPaneDescriptor(
            pluginID: TTS29UIPlugin.id,
            paneKind: TTS29UIPlugin.paneKind,
            payloadJSON: TTS29PanePayload(itemID: "transport-next").encodedJSON(),
            title: "TTS29",
            systemImage: "waveform"
        )

        let viewA = try XCTUnwrap(plugin.makePaneView(paneID: paneA, descriptor: descA, isActive: true, context: context))
        _ = try XCTUnwrap(plugin.makePaneView(paneID: paneB, descriptor: descB, isActive: false, context: context))

        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if state.clientSnapshot(for: paneA)?.rootItemID == "transport-first",
               state.clientSnapshot(for: paneB)?.rootItemID == "transport-next" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        let snapA = try XCTUnwrap(state.clientSnapshot(for: paneA))
        let snapB = try XCTUnwrap(state.clientSnapshot(for: paneB))
        XCTAssertTrue(snapA.connected)
        XCTAssertTrue(snapB.connected)
        XCTAssertEqual(snapA.rootItemID, "transport-first")
        XCTAssertEqual(snapA.rootSubject, "Refined transport proof")
        XCTAssertEqual(snapB.rootItemID, "transport-next")
        XCTAssertEqual(snapB.rootSubject, "Up next preview")

        // Trigger playback on tab A and confirm tab B stays pinned to transport-next.
        state.sendPlay(paneID: paneA, itemID: "transport-first")
        let playDeadline = Date().addingTimeInterval(3.0)
        while Date() < playDeadline {
            if state.clientSnapshot(for: paneA)?.activePlaybackItemID == "transport-first" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(state.clientSnapshot(for: paneA)?.activePlaybackItemID, "transport-first")
        XCTAssertEqual(state.clientSnapshot(for: paneB)?.rootItemID, "transport-next")
        state.sendPause(paneID: paneA)

        // Render the embedded Mac Catalyst pane to a PNG to prove real UI layout.
        let host = UIHostingController(rootView: viewA)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 720, height: 540))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let renderer = UIGraphicsImageRenderer(bounds: host.view.bounds)
        let png = renderer.pngData { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        try png.write(to: URL(fileURLWithPath: "/tmp/spiti-tts29-e2e-pane.png"))

        plugin.onPanesClosed([paneA, paneB])
        XCTAssertNil(state.clientSnapshot(for: paneA))
        XCTAssertNil(state.clientSnapshot(for: paneB))
    }
    #endif
}
#endif
