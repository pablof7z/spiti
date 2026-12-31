#if targetEnvironment(macCatalyst) || os(macOS)
import Foundation
import SpitiExtensionPoints
import XCTest
@testable import SpitiTerminalPlugin
#if targetEnvironment(macCatalyst)
import SwiftTerm
import UIKit
import UniformTypeIdentifiers
#endif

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

    func testLauncherCommandSupportsDefaultAndExplicitDispositionsWithDistinctSessions() async throws {
        let suiteName = "TerminalPluginTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let resources = ModuleProcessResources()
        let host = ExtensionHost(processResources: resources)
        var openedPanes: [(descriptor: PaneDescriptor, disposition: Disposition?)] = []
        host.registerScene(id: "test-scene", router: SceneRouter(
            openPane: { descriptor, _, disposition, _ in
                openedPanes.append((descriptor, disposition))
                return "pane:test"
            }
        ))
        host.register(TerminalModule(preferences: TerminalPreferences(defaults: defaults)))

        let registered = try host.commands.validatedCommands()
        XCTAssertEqual(registered.map(\.canonicalCommandID), ["terminal.new"])
        XCTAssertEqual(registered[0].displayTitle, "Terminal: New Terminal")
        let dispParam = try XCTUnwrap(registered[0].command.parameters.first(where: { $0.semanticType == .disposition }))
        XCTAssertEqual(dispParam.defaultValue, .string(Disposition.newTab.wireValue))

        _ = try await registered[0].command.perform(CommandInvocation())
        _ = try await registered[0].command.perform(CommandInvocation(arguments: [CommandParameterID.disposition: .string(Disposition.splitRight.wireValue)]))
        _ = try await registered[0].command.perform(CommandInvocation(arguments: [CommandParameterID.disposition: .string(Disposition.splitDown.wireValue)]))
        _ = try await registered[0].command.perform(CommandInvocation(arguments: [CommandParameterID.disposition: .string(Disposition.newWindow.wireValue)]))

        XCTAssertEqual(openedPanes.count, 4)
        let payloads = openedPanes.compactMap { try? $0.descriptor.decodePayload(TerminalPanePayload.self) }
        XCTAssertEqual(payloads.count, 4)
        XCTAssertEqual(Set(payloads.map(\.sessionName)).count, 4)
    }

    func testDuplicateDescriptorForSplitCreatesFreshSessionInSameDirectory() throws {
        let suiteName = "TerminalSplitTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let host = ExtensionHost()
        host.register(TerminalModule(preferences: TerminalPreferences(defaults: defaults)))
        let originalPayload = TerminalPanePayload(sessionName: "spiti-11111111", workingDirectory: "/Users/test/Work/household")
        let original = try PaneDescriptor(
            payload: originalPayload,
            title: "household",
            systemImage: "terminal"
        )

        let duplicated = host.panes.duplicateForSplit(
            sourcePaneID: UUID(),
            descriptor: original
        )
        XCTAssertNotNil(duplicated)
        let dupPayload = duplicated.flatMap { try? $0.decodePayload(TerminalPanePayload.self) }
        XCTAssertEqual(dupPayload?.workingDirectory, "/Users/test/Work/household")
        XCTAssertNotEqual(dupPayload?.sessionName, originalPayload.sessionName)
    }

    func testAppSettingsEntryRegistersCleanly() {
        let suiteName = "TerminalSettingsTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let host = ExtensionHost()
        host.register(TerminalModule(preferences: TerminalPreferences(defaults: defaults)))
        let entries = host.chrome.appSettingsEntries()
        XCTAssertEqual(entries.map(\.id), ["terminal"])
        XCTAssertEqual(entries.map(\.title), ["Terminal"])
    }

    #if targetEnvironment(macCatalyst)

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
            preferences: prefs,
            autoStart: true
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

        // Verify isolated server options actually persisted (no exit-empty drop after start-server).
        XCTAssertEqual(tmuxGlobalOption(tmuxBinary: tmuxBinary, name: "status"), "off")
        XCTAssertEqual(tmuxGlobalOption(tmuxBinary: tmuxBinary, name: "mouse"), "on")
        XCTAssertEqual(tmuxGlobalOption(tmuxBinary: tmuxBinary, name: "set-clipboard"), "on")
        XCTAssertEqual(tmuxGlobalOption(tmuxBinary: tmuxBinary, name: "prefix"), "None")
        XCTAssertEqual(tmuxGlobalOption(tmuxBinary: tmuxBinary, name: "extended-keys"), "always")
        XCTAssertEqual(tmuxGlobalOption(tmuxBinary: tmuxBinary, name: "extended-keys-format"), "csi-u")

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

    func testContainerIgnoresTinyTransientFramesAndSurvivesTabSwitchReparenting() {
        let suiteName = "TerminalLayoutTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let payload = TerminalPanePayload(sessionName: "spiti-layout-test", workingDirectory: "/tmp")
        let session = TerminalPaneSession(
            paneID: UUID(),
            payload: payload,
            preferences: TerminalPreferences(defaults: defaults),
            autoStart: false
        )

        let container1 = TerminalContainerUIView(terminalView: session.terminalView)
        // Transient tiny frame must be ignored.
        container1.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        container1.layoutIfNeeded()
        XCTAssertEqual(session.terminalView.frame, .zero)

        // Full layout applies inset padding and real column count.
        container1.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        container1.layoutIfNeeded()
        XCTAssertEqual(session.terminalView.frame.origin.x, 14)
        XCTAssertEqual(session.terminalView.frame.origin.y, 10)
        XCTAssertEqual(session.terminalView.frame.width, 872)
        XCTAssertEqual(session.terminalView.frame.height, 580)
        let colsBeforeSwitch = session.terminalColumns
        XCTAssertGreaterThan(colsBeforeSwitch, 80)

        // Simulate switching tabs and coming back (new container, transient tiny frame, then full frame).
        let container2 = TerminalContainerUIView(terminalView: session.terminalView)
        container2.frame = CGRect(x: 0, y: 0, width: 16, height: 16)
        container2.layoutIfNeeded()
        XCTAssertGreaterThan(session.terminalColumns, 80, "Transient frame on tab switch must not collapse terminal columns")

        container2.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        container2.layoutIfNeeded()
        XCTAssertEqual(session.terminalView.superview, container2)
        XCTAssertEqual(session.terminalView.frame.width, 872)
        XCTAssertEqual(session.terminalColumns, colsBeforeSwitch)
    }

    func testControlKeyChordMapping() {
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "c"), 0x03)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "C"), 0x03)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "d"), 0x04)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "z"), 0x1a)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "a"), 0x01)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "l"), 0x0c)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "r"), 0x12)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "["), 0x1b)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: " "), 0x00)
    }

    func testTerminalViewEnablesControlKeyCommandsAndSuppressesMacCatalystChrome() {
        let view = SpitiTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))

        // Focus ring, Writing Tools pill, and UIScrollView bounce/indicators must all be off.
        XCTAssertNil(view.focusEffect)
        XCTAssertFalse(view.isScrollEnabled)
        XCTAssertFalse(view.showsHorizontalScrollIndicator)
        XCTAssertFalse(view.showsVerticalScrollIndicator)
        XCTAssertNil(view.inputAccessoryView)
        XCTAssertEqual(view.inlinePredictionType, .no)
        if #available(macCatalyst 18.0, *) {
            XCTAssertEqual(view.writingToolsBehavior, .none)
        }

        // Control keys and modified terminal keys live on TerminalContainerUIView so they bypass
        // SwiftTerm.TerminalView's non-open canPerformAction whitelist and resolve via the
        // responder chain from SpitiTerminalView -> TerminalContainerUIView.
        let container = TerminalContainerUIView(terminalView: view)
        let commands = container.keyCommands ?? []
        let ctrlC = commands.first { $0.input == "c" && $0.modifierFlags == [.control] }
        let ctrlD = commands.first { $0.input == "d" && $0.modifierFlags == [.control] }
        let shiftReturn = commands.first { $0.input == "\r" && $0.modifierFlags == [.shift] }
        let optionReturn = commands.first { $0.input == "\r" && $0.modifierFlags == [.alternate] }
        let shiftTab = commands.first { $0.input == "\t" && $0.modifierFlags == [.shift] }
        let optionBackspace = commands.first { $0.input == "\u{8}" && $0.modifierFlags == [.alternate] }
        XCTAssertNotNil(ctrlC)
        XCTAssertNotNil(ctrlD)
        XCTAssertNotNil(shiftReturn)
        XCTAssertNotNil(optionReturn)
        XCTAssertNotNil(shiftTab)
        XCTAssertNotNil(optionBackspace)
        for cmd in [ctrlC, ctrlD, shiftReturn, optionReturn, shiftTab, optionBackspace].compactMap({ $0 }) {
            XCTAssertTrue(cmd.wantsPriorityOverSystemBehavior)
            if let action = cmd.action {
                XCTAssertTrue(
                    container.canPerformAction(action, withSender: cmd),
                    "TerminalContainerUIView.canPerformAction must accept \(action)"
                )
                XCTAssertTrue(
                    view.target(forAction: action, withSender: cmd) as AnyObject === container,
                    "Responder chain from SpitiTerminalView must resolve \(action) to TerminalContainerUIView"
                )
            }
        }
    }

    func testKeySequenceEncodesControlShiftReturnAndModifiedKeys() {
        XCTAssertEqual(
            SpitiTerminalView.keySequence(keyCode: .keyboardC, charactersIgnoringModifiers: "c", modifierFlags: [.control]),
            [0x03]
        )
        XCTAssertEqual(
            SpitiTerminalView.keySequence(keyCode: .keyboardD, charactersIgnoringModifiers: "d", modifierFlags: [.control]),
            [0x04]
        )
        XCTAssertEqual(
            SpitiTerminalView.keySequence(keyCode: .keyboardReturn, charactersIgnoringModifiers: "\r", modifierFlags: [.shift]),
            Array("\u{1b}[13;2u".utf8)
        )
        XCTAssertEqual(
            SpitiTerminalView.keySequence(keyCode: .keyboardReturn, charactersIgnoringModifiers: "\r", modifierFlags: [.alternate]),
            [0x1b, 0x0d]
        )
        XCTAssertEqual(
            SpitiTerminalView.keySequence(keyCode: .keyboardReturn, charactersIgnoringModifiers: "\r", modifierFlags: [.control]),
            Array("\u{1b}[13;5u".utf8)
        )
        XCTAssertNil(
            SpitiTerminalView.keySequence(keyCode: .keyboardReturn, charactersIgnoringModifiers: "\r", modifierFlags: [])
        )
        XCTAssertEqual(
            SpitiTerminalView.keySequence(keyCode: .keyboardTab, charactersIgnoringModifiers: "\t", modifierFlags: [.shift]),
            [0x1b, 0x5b, 0x5a]
        )
        XCTAssertEqual(
            SpitiTerminalView.keySequence(keyCode: .keyboardDeleteOrBackspace, charactersIgnoringModifiers: "\u{8}", modifierFlags: [.alternate]),
            [0x1b, 0x7f]
        )
        XCTAssertEqual(
            SpitiTerminalView.keySequence(keyCode: .keyboardDeleteOrBackspace, charactersIgnoringModifiers: "\u{8}", modifierFlags: [.command]),
            [0x15]
        )
        XCTAssertEqual(
            SpitiTerminalView.keySequence(keyCode: .keyboardUpArrow, charactersIgnoringModifiers: "", modifierFlags: [.shift]),
            Array("\u{1b}[1;2A".utf8)
        )
        // App shortcuts with Command+Control (e.g. Cmd+Ctrl+T) must not be swallowed.
        XCTAssertNil(
            SpitiTerminalView.keySequence(keyCode: .keyboardT, charactersIgnoringModifiers: "t", modifierFlags: [.command, .control])
        )
    }

    func testScrollWheelSendsMouseWheelEventsWhenMouseReportingIsActive() {
        final class CapturingDelegate: NSObject, TerminalViewDelegate {
            var sent: [[UInt8]] = []
            func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
            func setTerminalTitle(source: TerminalView, title: String) {}
            func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
            func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(Array(data)) }
            func scrolled(source: TerminalView, position: Double) {}
            func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
            func bell(source: TerminalView) {}
            func clipboardCopy(source: TerminalView, content: Data) {}
            func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
            func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        }

        let view = SpitiTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 480))
        let delegate = CapturingDelegate()
        view.terminalDelegate = delegate
        // Enable SGR mouse reporting (the same escape sequence tmux sends with `mouse on`).
        view.feed(text: "\u{1b}[?1000h\u{1b}[?1006h")

        view.sendWheelStep(up: true, at: CGPoint(x: 100, y: 100))
        view.sendWheelStep(up: false, at: CGPoint(x: 100, y: 100))

        XCTAssertEqual(delegate.sent.count, 2)
        let upSeq = String(bytes: delegate.sent[0], encoding: .utf8) ?? ""
        let downSeq = String(bytes: delegate.sent[1], encoding: .utf8) ?? ""
        XCTAssertTrue(upSeq.hasPrefix("\u{1b}[<64;"), "Expected SGR wheel-up (button 64), got \(upSeq.debugDescription)")
        XCTAssertTrue(downSeq.hasPrefix("\u{1b}[<65;"), "Expected SGR wheel-down (button 65), got \(downSeq.debugDescription)")
    }

    func testSessionExitClosesPluginPaneWithoutShowingSessionEndedOverlay() throws {
        let suiteName = "TerminalExitCloseTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let resources = ModuleProcessResources()
        let host = ExtensionHost(processResources: resources)
        host.register(TerminalModule(preferences: TerminalPreferences(defaults: defaults)))

        var closedPaneIDs: [UUID] = []
        let paneID = UUID()
        let descriptor = try PaneDescriptor(
            payload: TerminalPanePayload(sessionName: "spiti-exit-test", workingDirectory: "/tmp"),
            title: "tmp",
            systemImage: "terminal"
        )

        _ = host.panes.makeView(
            descriptor: descriptor,
            rawContext: RawPaneContext(
                paneID: paneID,
                isActive: true,
                close: { closedPaneIDs.append(paneID) }
            )
        )
        let pool = try XCTUnwrap(resources.existingResource(TerminalSessionPool.self))
        let session = try XCTUnwrap(pool.sessions[paneID])

        session.handleProcessEOF()

        XCTAssertEqual(closedPaneIDs, [paneID])
        XCTAssertNil(pool.sessions[paneID])
        XCTAssertNil(session.exitMessage)
    }

    func testTransferFormatterShellEscapesPaths() {
        XCTAssertEqual(
            TerminalTransferFormatter.shellEscapePath("/tmp/screenshot_01-a.png"),
            "/tmp/screenshot_01-a.png"
        )
        XCTAssertEqual(
            TerminalTransferFormatter.shellEscapePath("/Users/test/My Screenshots/shot 1.png"),
            "'/Users/test/My Screenshots/shot 1.png'"
        )
        XCTAssertEqual(
            TerminalTransferFormatter.shellEscapePath("/tmp/it's here.txt"),
            "'/tmp/it'\\''s here.txt'"
        )
        XCTAssertEqual(
            TerminalTransferFormatter.shellEscapePath("/tmp/$(whoami);$HOME"),
            "'/tmp/$(whoami);$HOME'"
        )
        XCTAssertEqual(
            TerminalTransferFormatter.shellEscapePath(""),
            "''"
        )
    }

    func testTransferFormatterBracketedPasteAndSanitization() {
        XCTAssertEqual(
            TerminalTransferFormatter.wrapBracketedPaste("hello world", enabled: false),
            Array("hello world".utf8)
        )
        XCTAssertEqual(
            TerminalTransferFormatter.wrapBracketedPaste("hello world", enabled: true),
            Array("\u{1b}[200~hello world\u{1b}[201~".utf8)
        )
        XCTAssertEqual(
            TerminalTransferFormatter.wrapBracketedPaste(
                "safe\u{1b}[201~injected\u{1b}[200~tail",
                enabled: true
            ),
            Array("\u{1b}[200~safeinjectedtail\u{1b}[201~".utf8)
        )
        XCTAssertEqual(TerminalTransferFormatter.wrapBracketedPaste("", enabled: true), [])
        XCTAssertEqual(TerminalTransferFormatter.wrapBracketedPaste("", enabled: false), [])

        XCTAssertEqual(
            TerminalTransferFormatter.formatPaths(
                ["/tmp/a.png", "", "/tmp/my file.png"],
                bracketedPaste: true
            ),
            Array("\u{1b}[200~/tmp/a.png '/tmp/my file.png'\u{1b}[201~".utf8)
        )
    }

    func testTempImageStoreMaterializesAndPrunesExpiredFiles() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-terminal-store-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let store = TerminalTempImageStore(
            baseDirectory: tempDir,
            now: { fixedNow },
            maxAge: 3600
        )

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let expiredURL = tempDir.appendingPathComponent("paste-old.png")
        let freshURL = tempDir.appendingPathComponent("paste-fresh.png")
        try Data([0x01]).write(to: expiredURL)
        try Data([0x02]).write(to: freshURL)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedNow.addingTimeInterval(-7200)],
            ofItemAtPath: expiredURL.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: fixedNow.addingTimeInterval(-600)],
            ofItemAtPath: freshURL.path
        )

        let pngBytes = try XCTUnwrap(makeTestPNGData())
        let writtenURL = try store.materialize(imageData: pngBytes, preferredExtension: "png", prefix: "paste")

        XCTAssertTrue(FileManager.default.fileExists(atPath: writtenURL.path))
        XCTAssertEqual(try Data(contentsOf: writtenURL), pngBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expiredURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshURL.path))
    }

    func testHandlePasteTextFileURLsAndPNGImageWithBracketedPasteMode() throws {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-terminal-paste-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = TerminalTempImageStore(baseDirectory: tempDir)

        let view = SpitiTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 480))
        let delegate = CapturingTerminalDelegate()
        view.terminalDelegate = delegate

        // 1. Plain text without DECSET 2004.
        pasteboard.items = []
        pasteboard.string = "echo hi"
        view.handlePaste(from: pasteboard, imageStore: store)
        XCTAssertEqual(delegate.lastSentString, "echo hi")

        // Enable DECSET 2004 bracketed paste mode on Terminal.
        view.feed(text: "\u{1b}[?2004h")
        XCTAssertTrue(view.getTerminal().bracketedPasteMode)

        // 2. Plain text with DECSET 2004.
        delegate.sent.removeAll()
        pasteboard.items = []
        pasteboard.string = "line1\nline2"
        view.handlePaste(from: pasteboard, imageStore: store)
        XCTAssertEqual(delegate.lastSentString, "\u{1b}[200~line1\nline2\u{1b}[201~")

        // 3. Local file URLs take precedence over bare filename string and are shell-escaped.
        delegate.sent.removeAll()
        let file1 = URL(fileURLWithPath: "/tmp/my folder/shot 1.png")
        let file2 = URL(fileURLWithPath: "/tmp/plain.txt")
        pasteboard.urls = [file1, file2]
        view.handlePaste(from: pasteboard, imageStore: store)
        XCTAssertEqual(
            delegate.lastSentString,
            "\u{1b}[200~'/tmp/my folder/shot 1.png' /tmp/plain.txt\u{1b}[201~"
        )

        // 4. PNG image materializes to temp PNG file and sends its bracketed path.
        delegate.sent.removeAll()
        let pngData = try XCTUnwrap(makeTestPNGData())
        pasteboard.items = [[UTType.png.identifier: pngData]]
        view.handlePaste(from: pasteboard, imageStore: store)

        let pasted = try XCTUnwrap(delegate.lastSentString)
        XCTAssertTrue(pasted.hasPrefix("\u{1b}[200~"), "Expected bracketed paste prefix, got \(pasted.debugDescription)")
        XCTAssertTrue(pasted.hasSuffix("\u{1b}[201~"), "Expected bracketed paste suffix, got \(pasted.debugDescription)")
        let innerPath = String(pasted.dropFirst("\u{1b}[200~".count).dropLast("\u{1b}[201~".count))
        let unquotedPath = innerPath.hasPrefix("'") && innerPath.hasSuffix("'")
            ? String(innerPath.dropFirst().dropLast())
            : innerPath
        XCTAssertTrue(unquotedPath.hasSuffix(".png"), "Expected .png path, got \(unquotedPath)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unquotedPath))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: unquotedPath)), pngData)
    }

    func testContainerHandlesDroppedFileURLsAndTransientPNGImage() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-terminal-drop-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = TerminalTempImageStore(baseDirectory: tempDir)

        let view = SpitiTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 480))
        let delegate = CapturingTerminalDelegate()
        view.terminalDelegate = delegate
        let container = TerminalContainerUIView(terminalView: view)

        XCTAssertTrue(
            container.interactions.contains(where: { $0 is UIDropInteraction }),
            "TerminalContainerUIView must install UIDropInteraction"
        )
        container.setDropHighlight(active: true)
        XCTAssertEqual(container.layer.borderWidth, 2)
        container.setDropHighlight(active: false)
        XCTAssertEqual(container.layer.borderWidth, 0)

        // 1. Dropped local file URLs (including spaces).
        let spacedURL = URL(fileURLWithPath: "/tmp/drop folder/report 2026.pdf")
        let simpleURL = URL(fileURLWithPath: "/tmp/notes.md")
        let fileProvider1 = NSItemProvider()
        fileProvider1.registerDataRepresentation(
            forTypeIdentifier: UTType.fileURL.identifier,
            visibility: .all
        ) { handler in
            handler(spacedURL.dataRepresentation, nil)
            return nil
        }
        let fileProvider2 = NSItemProvider()
        fileProvider2.registerDataRepresentation(
            forTypeIdentifier: UTType.fileURL.identifier,
            visibility: .all
        ) { handler in
            handler(simpleURL.dataRepresentation, nil)
            return nil
        }

        let filesDone = expectation(description: "Dropped file URLs sent")
        container.handleDroppedItemProviders([fileProvider1, fileProvider2], imageStore: store) {
            filesDone.fulfill()
        }
        wait(for: [filesDone], timeout: 3.0)
        XCTAssertEqual(
            delegate.lastSentString,
            "'/tmp/drop folder/report 2026.pdf' /tmp/notes.md"
        )

        // 2. Dropped transient PNG image with bracketed paste enabled.
        delegate.sent.removeAll()
        view.feed(text: "\u{1b}[?2004h")
        let pngData = try XCTUnwrap(makeTestPNGData())
        let imageProvider = NSItemProvider()
        imageProvider.registerDataRepresentation(
            forTypeIdentifier: UTType.png.identifier,
            visibility: .all
        ) { handler in
            handler(pngData, nil)
            return nil
        }

        let imageDone = expectation(description: "Dropped PNG image materialized and sent")
        container.handleDroppedItemProviders([imageProvider], imageStore: store) {
            imageDone.fulfill()
        }
        wait(for: [imageDone], timeout: 3.0)

        let dropped = try XCTUnwrap(delegate.lastSentString)
        XCTAssertTrue(dropped.hasPrefix("\u{1b}[200~"))
        XCTAssertTrue(dropped.hasSuffix("\u{1b}[201~"))
        let innerPath = String(dropped.dropFirst("\u{1b}[200~".count).dropLast("\u{1b}[201~".count))
        let unquotedPath = innerPath.hasPrefix("'") && innerPath.hasSuffix("'")
            ? String(innerPath.dropFirst().dropLast())
            : innerPath
        XCTAssertTrue(unquotedPath.hasSuffix(".png"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unquotedPath))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: unquotedPath)), pngData)
    }

    private func makeTestPNGData() -> Data? {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
        let image = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        return image.pngData()
    }

    private func tmuxGlobalOption(tmuxBinary: String, name: String) -> String? {
        let pipe = Pipe()
        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_adddup2(&fileActions, pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)

        var pid: pid_t = 0
        let args = [tmuxBinary, "-L", SpitiTmuxServer.socketName, "show-option", "-gv", name]
        let cArgs = args.map { strdup($0) } + [nil]
        defer { for ptr in cArgs where ptr != nil { free(ptr) } }
        guard posix_spawn(&pid, tmuxBinary, &fileActions, nil, cArgs, environ) == 0, pid > 0 else {
            return nil
        }
        try? pipe.fileHandleForWriting.close()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        guard (status & 0x7f) == 0 && ((status >> 8) & 0xff) == 0 else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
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
    #endif
}

#if targetEnvironment(macCatalyst)
private final class CapturingTerminalDelegate: NSObject, TerminalViewDelegate {
    var sent: [[UInt8]] = []
    var lastSentString: String? {
        sent.last.flatMap { String(bytes: $0, encoding: .utf8) }
    }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(Array(data)) }
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
#endif
#endif
