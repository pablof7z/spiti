#if targetEnvironment(macCatalyst) || os(macOS)
import Foundation
import SpitiExtensionPoints
import SwiftUI
import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import SpitiTTS29Plugin

@MainActor
final class TTS29PluginTests: XCTestCase {
    func testResolveURLAddressesIndependentItemsAndLeavesAppRoutesToTheSystem() throws {
        let resources = ModuleProcessResources()
        let host = ExtensionHost(processResources: resources)
        host.register(TTS29Module())

        let state = try XCTUnwrap(resources.existingResource(TTS29BridgeState.self))
        state.cachedTitlesByItemID["abc-123"] = "Known title"

        let first = try XCTUnwrap(URL(string: "tts29://abc-123"))
        let second = try XCTUnwrap(URL(string: "tts29://xyz-789"))
        let tripleSlash = try XCTUnwrap(URL(string: "tts29:///triple-42"))
        let appRoute = try XCTUnwrap(URL(string: "tts29://app/open"))

        #if canImport(TTS29PlaybackUI)
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        for (url, itemID) in [(first, "abc-123"), (second, "xyz-789")] {
            guard case .pane(let descriptor, _, let capabilities, _, _) = host.urls.resolve(url) else {
                return XCTFail("Expected a pane for \(url)")
            }
            XCTAssertEqual(descriptor.kind, TTS29PanePayload.paneKind)
            XCTAssertEqual(capabilities, .allPaneTargets(default: .newTab))
            let payload = try descriptor.decodePayload(TTS29PanePayload.self)
            XCTAssertEqual(payload.itemID, itemID)
            if itemID == "abc-123" { XCTAssertEqual(descriptor.title, "Known title") }
        }
        #else
        XCTAssertEqual(host.urls.resolve(first), .system)
        XCTAssertEqual(host.urls.resolve(second), .system)
        #endif
        XCTAssertEqual(host.urls.resolve(tripleSlash), .invalid)
        let invalid = try XCTUnwrap(URL(string: "tts29://abc-123/unrecognized"))
        XCTAssertEqual(host.urls.resolve(invalid), .invalid)
        let invalidTripleSlash = try XCTUnwrap(URL(string: "tts29:///abc-123@other"))
        XCTAssertEqual(host.urls.resolve(invalidTripleSlash), .invalid)
        XCTAssertEqual(host.urls.resolve(appRoute), .system)
        #else
        XCTAssertEqual(host.urls.resolve(first), .unhandled)
        XCTAssertEqual(host.urls.resolve(second), .unhandled)
        XCTAssertEqual(host.urls.resolve(tripleSlash), .unhandled)
        XCTAssertEqual(host.urls.resolve(appRoute), .unhandled)
        #endif

        let webURL = try XCTUnwrap(URL(string: "https://example.com"))
        XCTAssertEqual(host.urls.resolve(webURL), .unhandled)
        #if canImport(TTS29PlaybackUI)
        let presentation = try XCTUnwrap(host.urls.linkPresentation(for: first))
        XCTAssertEqual(presentation.icon, TTS29Module.brandIcon)
        XCTAssertEqual(presentation.title, "Known title")
        XCTAssertNil(host.urls.linkPresentation(for: tripleSlash))
        #else
        XCTAssertNil(host.urls.linkPresentation(for: first))
        #endif
        XCTAssertNil(host.urls.linkPresentation(for: appRoute))
        XCTAssertNil(host.urls.linkPresentation(for: webURL))
    }

    func testDuplicateDescriptorPreservesPinnedItemID() throws {
        let host = ExtensionHost()
        host.register(TTS29Module())
        let original = try PaneDescriptor(
            payload: TTS29PanePayload(itemID: "pinned-42"),
            title: "Pinned Update",
            systemImage: "waveform"
        )

        let duplicated = try XCTUnwrap(
            host.panes.duplicateForSplit(sourcePaneID: UUID(), descriptor: original)
        )
        XCTAssertEqual(duplicated, original)
    }

    #if targetEnvironment(macCatalyst) && canImport(TTS29PlaybackUI) && canImport(TTS29PlayerBridge)
    func testLiveBridgeConnectsTwoPinnedTabsAndRendersEmbeddedPane() async throws {
        let resources = ModuleProcessResources()
        let host = ExtensionHost(processResources: resources)
        host.register(TTS29Module())
        let state = try XCTUnwrap(resources.existingResource(TTS29BridgeState.self))
        guard state.isBridgeAvailable else {
            throw XCTSkip("TTS29Mac bridge is not running")
        }

        let paneA = UUID()
        let paneB = UUID()
        let descA = try PaneDescriptor(
            payload: TTS29PanePayload(itemID: "transport-first"),
            title: "TTS29",
            systemImage: "waveform"
        )
        let descB = try PaneDescriptor(
            payload: TTS29PanePayload(itemID: "transport-next"),
            title: "TTS29",
            systemImage: "waveform"
        )

        let viewA = try XCTUnwrap(host.panes.makeView(descriptor: descA, rawContext: RawPaneContext(paneID: paneA, isActive: true)))
        _ = try XCTUnwrap(host.panes.makeView(descriptor: descB, rawContext: RawPaneContext(paneID: paneB, isActive: false)))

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

        let hostVC = UIHostingController(rootView: viewA)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 720, height: 540))
        window.rootViewController = hostVC
        window.makeKeyAndVisible()
        hostVC.view.frame = window.bounds
        hostVC.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let renderer = UIGraphicsImageRenderer(bounds: hostVC.view.bounds)
        let png = renderer.pngData { _ in
            hostVC.view.drawHierarchy(in: hostVC.view.bounds, afterScreenUpdates: true)
        }
        try png.write(to: URL(fileURLWithPath: "/tmp/spiti-tts29-e2e-pane.png"))

        host.panes.notifyClosed([paneA, paneB])
        XCTAssertNil(state.clientSnapshot(for: paneA))
        XCTAssertNil(state.clientSnapshot(for: paneB))
    }
    #endif
}
#endif
