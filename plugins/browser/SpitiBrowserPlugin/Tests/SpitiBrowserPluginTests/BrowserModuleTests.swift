import Foundation
import SpitiBrowserPlugin
import SpitiExtensionPoints
import XCTest

@MainActor
final class BrowserModuleTests: XCTestCase {
    func testBrowserPanePayloadRoundTrip() throws {
        let payload = BrowserPanePayload(url: "https://example.com/docs?q=1")
        let descriptor = try PaneDescriptor(payload: payload, title: "Example", systemImage: "globe")
        XCTAssertEqual(descriptor.kind, "browser")

        let decoded = try PaneCodec.decode(BrowserPanePayload.self, from: descriptor.payloadJSON)
        XCTAssertEqual(decoded, payload)
    }

    func testBrowserModuleRegistersPaneURLRoutesAndCommand() async throws {
        let host = ExtensionHost()
        var openedDescriptors: [PaneDescriptor] = []
        var openedDispositions: [Disposition?] = []
        host.registerScene(
            id: "test-scene",
            router: SceneRouter(
                openPane: { descriptor, _, disposition, _ in
                    openedDescriptors.append(descriptor)
                    openedDispositions.append(disposition)
                    return "pane-1"
                }
            )
        )
        host.register(BrowserModule())

        // Pane registration
        XCTAssertTrue(host.panes.canHandle(kind: BrowserPanePayload.paneKind))

        // HTTP/HTTPS URL routing
        let httpsURL = try XCTUnwrap(URL(string: "https://example.com/guide"))
        guard case .pane(let descriptor, let actionTitle, let capabilities) = host.urls.resolve(httpsURL) else {
            return XCTFail("Expected https URL to resolve to a browser pane")
        }
        XCTAssertEqual(descriptor.kind, "browser")
        XCTAssertEqual(descriptor.title, "example.com")
        XCTAssertEqual(actionTitle, "Open in Spiti+ Browser")
        XCTAssertEqual(capabilities.defaultDisposition, .newTab)
        let decoded = try PaneCodec.decode(BrowserPanePayload.self, from: descriptor.payloadJSON)
        XCTAssertEqual(decoded.url, httpsURL.absoluteString)

        // about:blank resolves; other about: URLs are invalid
        let blankURL = try XCTUnwrap(URL(string: "about:blank"))
        guard case .pane(let blankDesc, _, _) = host.urls.resolve(blankURL) else {
            return XCTFail("Expected about:blank to resolve to a browser pane")
        }
        XCTAssertEqual(blankDesc.title, "Browser")
        XCTAssertEqual(host.urls.resolve(URL(string: "about:settings")!), .invalid)

        // "New Browser Tab" command registration & invocation
        let commands = host.commands.allCommands()
        let newTab = try XCTUnwrap(commands.first { $0.canonicalCommandID == "browser.new-tab" })
        XCTAssertEqual(newTab.command.title, "New Browser Tab")

        let result = try await newTab.command.perform(CommandInvocation(arguments: [
            CommandParameterID.disposition: .string("split-right"),
        ]))
        XCTAssertNotNil(result)
        XCTAssertEqual(openedDescriptors.count, 1)
        XCTAssertEqual(openedDispositions.first ?? nil, .splitRight)
        let openedPayload = try PaneCodec.decode(BrowserPanePayload.self, from: openedDescriptors[0].payloadJSON)
        XCTAssertEqual(openedPayload.url, BrowserPanePayload.blankURLString)
    }

    func testOnPanesClosedEvictsFromProcessResourcePool() throws {
        let host = ExtensionHost()
        host.register(BrowserModule())

        let pool = try XCTUnwrap(host.processResources.existingResource(WorkspaceWebViewPool.self))
        let paneA = UUID()
        let paneB = UUID()
        let urlA = URL(string: "https://example.com/a")!
        let urlB = URL(string: "https://example.com/b")!

        #if canImport(UIKit)
        _ = pool.session(for: paneA, initialURL: urlA)
        _ = pool.session(for: paneB, initialURL: urlB)
        #else
        pool.registerSession(for: paneA, url: urlA)
        pool.registerSession(for: paneB, url: urlB)
        #endif
        XCTAssertEqual(pool.entries.count, 2)

        host.panes.notifyClosed([paneA])
        XCTAssertEqual(pool.entries.count, 1)
        XCTAssertNil(pool.entries[paneA])
        XCTAssertNotNil(pool.entries[paneB])

        host.processResources.teardownAll()
        XCTAssertTrue(pool.entries.isEmpty)
    }

    func testBrowserURLUtilsNormalization() {
        XCTAssertEqual(BrowserURLUtils.navigableWebURL(from: "example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(BrowserURLUtils.navigableWebURL(from: "localhost:3000/app")?.absoluteString, "http://localhost:3000/app")
        XCTAssertNil(BrowserURLUtils.navigableWebURL(from: "file:///etc/hosts"))
        XCTAssertNil(BrowserURLUtils.navigableWebURL(from: "javascript:alert(1)"))
        XCTAssertEqual(BrowserURLUtils.displayHost(for: URL(string: "https://www.apple.com/mac")!), "apple.com")
        XCTAssertEqual(BrowserURLUtils.displayHost(for: BrowserPanePayload.blankURL), "Browser")
    }

    func testWebFaviconStoreOriginKeyAndCandidateRanking() {
        XCTAssertEqual(
            WebFaviconStore.originKey(for: URL(string: "HTTPS://GitHub.com:443/pablof7z/spiti")!),
            "https://github.com"
        )
        XCTAssertEqual(
            WebFaviconStore.originKey(for: URL(string: "http://localhost:3000/dashboard")!),
            "http://localhost:3000"
        )
        XCTAssertNil(WebFaviconStore.originKey(for: BrowserPanePayload.blankURL))

        let pageURL = URL(string: "https://example.com/docs")!
        let candidates = [
            WebFaviconCandidate(url: URL(string: "https://example.com/icon.svg")!, rel: "icon", mimeType: "image/svg+xml", sizes: "any"),
            WebFaviconCandidate(url: URL(string: "https://example.com/icon-32.png")!, rel: "icon", mimeType: "image/png", sizes: "32x32"),
        ]
        let ranked = WebFaviconStore.rankedCandidateURLs(pageURL: pageURL, discovered: candidates)
        XCTAssertEqual(ranked.map(\.absoluteString), [
            "https://example.com/icon-32.png",
            "https://example.com/favicon.ico",
        ])
    }
}
