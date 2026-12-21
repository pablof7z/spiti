#if targetEnvironment(macCatalyst)
import Foundation
import SpitiPluginKit
import XCTest
@testable import SpitiTerminalPlugin

@MainActor
final class TerminalPluginTests: XCTestCase {
    func testCwdResolverWalksAncestorsForFrontmatterAndLocalRepositoryBody() {
        let props: [String: [String: String]] = [
            "/projects/spiti/work/plugins/terminal-panes": ["status": "in-progress"],
            "/projects/spiti/work/plugins": [:],
            "/projects/spiti": ["short-description": "Household"],
        ]
        let bodies: [String: String] = [
            "/projects/spiti": "A shared workspace. Local repository: `~/Work/household`.",
        ]
        let resolved = TerminalCwdResolver.resolve(
            selectedLogicalPath: "/projects/spiti/work/plugins/terminal-panes",
            propertiesProvider: { props[$0] ?? [:] },
            bodyProvider: { bodies[$0] },
            fallbackDirectory: "~",
            homeDirectory: "/Users/test",
            directoryExists: { $0 == "/Users/test/Work/household" || $0 == "/Users/test" }
        )
        XCTAssertEqual(resolved, "/Users/test/Work/household")
    }

    func testCwdResolverPrefersExplicitFrontmatterPropertyOverAncestorBody() {
        let props: [String: [String: String]] = [
            "/projects/spiti/work/plugins/terminal-panes": ["cwd": "~/Work/custom-repo"],
        ]
        let bodies: [String: String] = [
            "/projects/spiti": "Local repository: `~/Work/household`.",
        ]
        let resolved = TerminalCwdResolver.resolve(
            selectedLogicalPath: "/projects/spiti/work/plugins/terminal-panes",
            propertiesProvider: { props[$0] ?? [:] },
            bodyProvider: { bodies[$0] },
            fallbackDirectory: "~",
            homeDirectory: "/Users/test",
            directoryExists: { $0 == "/Users/test/Work/custom-repo" || $0 == "/Users/test/Work/household" }
        )
        XCTAssertEqual(resolved, "/Users/test/Work/custom-repo")
    }

    func testCwdResolverFallsBackToConfiguredDirectoryWhenNoNoteContextMatches() {
        let resolved = TerminalCwdResolver.resolve(
            selectedLogicalPath: "/notes/random",
            propertiesProvider: { _ in [:] },
            bodyProvider: { _ in "Just a note" },
            fallbackDirectory: "~/Work",
            homeDirectory: "/Users/test",
            directoryExists: { $0 == "/Users/test/Work" || $0 == "/Users/test" }
        )
        XCTAssertEqual(resolved, "/Users/test/Work")
    }

    func testLauncherCommandsOpenTabAndSplitsWithDistinctSessions() {
        let suiteName = "TerminalPluginTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let plugin = TerminalUIPlugin(
            processState: TerminalUIPlugin.ProcessState(),
            preferences: TerminalPreferences(defaults: defaults)
        )
        let context = FakeTerminalHostContext()

        let commands = plugin.launcherCommands(context: context)
        XCTAssertEqual(commands.map(\.id), ["new-tab", "split-right", "split-below"])

        XCTAssertEqual(commands[0].perform(nil), .handled)
        XCTAssertEqual(commands[1].perform(nil), .handled)
        XCTAssertEqual(commands[2].perform(nil), .handled)

        XCTAssertEqual(context.openedPanes.map(\.disposition), [.newTab, .splitRight, .splitBelow])
        let payloads = context.openedPanes.compactMap { TerminalPanePayload.decode(from: $0.descriptor.payloadJSON) }
        XCTAssertEqual(payloads.count, 3)
        XCTAssertEqual(Set(payloads.map(\.sessionName)).count, 3)
    }

    func testDuplicateDescriptorForSplitCreatesFreshSessionInSameDirectory() {
        let plugin = TerminalUIPlugin()
        let context = FakeTerminalHostContext()
        let originalPayload = TerminalPanePayload(sessionName: "spiti-11111111", workingDirectory: "/Users/test/Work/household")
        let original = PluginPaneDescriptor(
            pluginID: TerminalUIPlugin.id,
            paneKind: TerminalUIPlugin.paneKind,
            payloadJSON: originalPayload.encodedJSON(),
            title: "household",
            systemImage: "terminal"
        )

        let duplicated = plugin.duplicateDescriptorForSplit(
            sourcePaneID: UUID(),
            descriptor: original,
            context: context
        )
        XCTAssertNotNil(duplicated)
        let dupPayload = duplicated.flatMap { TerminalPanePayload.decode(from: $0.payloadJSON) }
        XCTAssertEqual(dupPayload?.workingDirectory, "/Users/test/Work/household")
        XCTAssertNotEqual(dupPayload?.sessionName, originalPayload.sessionName)
    }

    func testLiveTmuxSessionPersistsAcrossDetachAndTerminatesOnClose() throws {
        let suiteName = "TerminalLiveTmuxTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = TerminalPreferences(defaults: defaults)
        guard let tmuxBinary = prefs.resolvedTmuxBinary else {
            throw XCTSkip("tmux not installed on this Mac")
        }

        let sessionName = "spiti-test-\(UUID().uuidString.prefix(8).lowercased())"
        let payload = TerminalPanePayload(
            sessionName: sessionName,
            workingDirectory: FileManager.default.temporaryDirectory.path
        )
        let session = TerminalPaneSession(
            paneID: UUID(),
            payload: payload,
            preferences: prefs
        )
        defer { session.closeAndKillSession() }

        // Wait up to 3 seconds for tmux session to appear on the isolated server.
        let deadline = Date().addingTimeInterval(3.0)
        var sessionExists = false
        while Date() < deadline {
            if tmuxHasSession(tmuxBinary: tmuxBinary, sessionName: sessionName) {
                sessionExists = true
                break
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(sessionExists, "Expected tmux session '\(sessionName)' on socket '\(SpitiTmuxServer.socketName)'")

        // Detaching (app quit) MUST leave the tmux session running so restart reattaches.
        session.detachClient()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(
            tmuxHasSession(tmuxBinary: tmuxBinary, sessionName: sessionName),
            "Detaching client must preserve tmux session across app restarts"
        )

        // Explicit close (⌘W / Close Tab) MUST kill the tmux session.
        session.closeAndKillSession()
        let killDeadline = Date().addingTimeInterval(2.0)
        var sessionKilled = false
        while Date() < killDeadline {
            if !tmuxHasSession(tmuxBinary: tmuxBinary, sessionName: sessionName) {
                sessionKilled = true
                break
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(sessionKilled, "Closing pane must terminate its backing tmux session")
    }

    private func tmuxHasSession(tmuxBinary: String, sessionName: String) -> Bool {
        var pid: pid_t = 0
        let args = [tmuxBinary, "-L", SpitiTmuxServer.socketName, "has-session", "-t", sessionName]
        let cArgs = args.map { strdup($0) } + [nil]
        defer { for ptr in cArgs where ptr != nil { free(ptr) } }
        guard posix_spawn(&pid, tmuxBinary, nil, nil, cArgs, environ) == 0, pid > 0 else {
            return false
        }
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        return (status & 0x7f) == 0 && ((status >> 8) & 0xff) == 0
    }
}

@MainActor
private final class FakeTerminalHostContext: PluginHostContext {
    var openedPanes: [(descriptor: PluginPaneDescriptor, disposition: PluginPaneOpenDisposition)] = []

    func mountPoints(for pluginID: String) -> [PluginMountPoint] { [] }
    func noteProperties(for logicalPath: String) -> [String: String] { [:] }
    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> PluginVirtualPage {
        PluginVirtualPage(nodes: [])
    }
    func readVirtualResource(at logicalPath: String) async throws -> PluginArtifactPayload {
        PluginArtifactPayload(resourceKind: "note", contentType: "text/plain", bytes: Data())
    }
    func invokeVirtualAction(at logicalPath: String, actionID: String, payloadJSON: String) async throws -> PluginActionResult {
        PluginActionResult(ok: true)
    }
    func pollVirtualDelta(at logicalPath: String, sinceCursor: String?, timeoutMs: UInt32) async throws -> PluginProviderDelta? {
        nil
    }
    func openPath(_ logicalPath: String) {}
    func openPluginPane(_ descriptor: PluginPaneDescriptor, disposition: PluginPaneOpenDisposition) {
        openedPanes.append((descriptor, disposition))
    }
}
#endif
