import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class MacRestartCoordinatorTests: XCTestCase {
    func testCountdownStartsOnStagedUpdateAndAutoRestartsWithFlush() async {
        var flushed = false
        var requestedRestart = false
        var exited = false
        let flushObserver = NotificationCenter.default.addObserver(
            forName: .spitiFlushBeforeRestart,
            object: nil,
            queue: nil
        ) { _ in
            flushed = true
        }
        defer { NotificationCenter.default.removeObserver(flushObserver) }

        let exitExp = expectation(description: "performFlushAndExit called")
        let coordinator = MacRestartCoordinator(
            countdownDuration: 0.05,
            snoozeDuration: 1.0,
            requestRestartNowAction: {
                requestedRestart = true
                return true
            },
            performFlushAndExitAction: {
                exited = true
                exitExp.fulfill()
            }
        )

        coordinator.applyStatus(
            MacRestartStatusPayload(
                generation: 1,
                changes: [MacRestartChangeEntry(title: "Quick actions")],
                staged: true
            )
        )

        if case .countdown(let startedAt, let deadline) = coordinator.state {
            XCTAssertGreaterThan(deadline, startedAt)
        } else {
            XCTFail("Expected .countdown, got \(coordinator.state)")
        }

        await fulfillment(of: [exitExp], timeout: 2.0)
        XCTAssertTrue(flushed)
        XCTAssertTrue(requestedRestart)
        XCTAssertTrue(exited)
        XCTAssertEqual(coordinator.state, .restarting)
    }

    func testCountdownProgressClampsAndAdvancesSmoothly() {
        let start = Date(timeIntervalSince1970: 1_000)
        let deadline = start.addingTimeInterval(15)

        XCTAssertEqual(MacRestartCoordinator.countdownProgress(startedAt: start, deadline: deadline, at: start.addingTimeInterval(-1)), 0, accuracy: 0.0001)
        XCTAssertEqual(MacRestartCoordinator.countdownProgress(startedAt: start, deadline: deadline, at: start), 0, accuracy: 0.0001)
        XCTAssertEqual(MacRestartCoordinator.countdownProgress(startedAt: start, deadline: deadline, at: start.addingTimeInterval(7.5)), 0.5, accuracy: 0.0001)
        XCTAssertEqual(MacRestartCoordinator.countdownProgress(startedAt: start, deadline: deadline, at: deadline), 1, accuracy: 0.0001)
        XCTAssertEqual(MacRestartCoordinator.countdownProgress(startedAt: start, deadline: deadline, at: deadline.addingTimeInterval(5)), 1, accuracy: 0.0001)
    }

    func testPauseCountdownForReviewCancelsCountdownAndPreservesChanges() {
        let coordinator = MacRestartCoordinator(
            countdownDuration: 15,
            snoozeDuration: 300,
            requestRestartNowAction: { true },
            performFlushAndExitAction: {}
        )
        let entry = MacRestartChangeEntry(id: "1", title: "Toolbar update", notes: "Check top right")
        coordinator.applyStatus(MacRestartStatusPayload(generation: 1, changes: [entry], staged: true))

        coordinator.pauseCountdownForReview()

        XCTAssertEqual(coordinator.state, .cancelled)
        XCTAssertEqual(coordinator.changes, [entry])
    }

    func testRenderPendingChangesMarkdownFormatsSingleAndMultipleEntries() {
        let empty = MacRestartCoordinator.renderPendingChangesMarkdown([])
        XCTAssertTrue(empty.contains("# Pending Updates"))
        XCTAssertTrue(empty.contains("No pending updates."))

        let single = MacRestartCoordinator.renderPendingChangesMarkdown([
            MacRestartChangeEntry(id: "1", title: "Toolbar pill", notes: "- Smooth progress bar", timestamp: "2026-12-16")
        ])
        XCTAssertTrue(single.contains("# Pending Update\n"))
        XCTAssertTrue(single.contains("## Toolbar pill"))
        XCTAssertTrue(single.contains("*2026-12-16*"))
        XCTAssertTrue(single.contains("- Smooth progress bar"))

        let multiple = MacRestartCoordinator.renderPendingChangesMarkdown([
            MacRestartChangeEntry(id: "1", title: "First", notes: "Note one"),
            MacRestartChangeEntry(id: "2", title: "Second", notes: "Note two"),
        ])
        XCTAssertTrue(multiple.contains("# Pending Updates (2)"))
        XCTAssertTrue(multiple.contains("## First"))
        XCTAssertTrue(multiple.contains("## Second"))
    }

    func testCancelThenNewGenerationRestartsCountdownAndAccumulatesChanges() {
        let coordinator = MacRestartCoordinator(
            countdownDuration: 15,
            snoozeDuration: 300,
            requestRestartNowAction: { true },
            performFlushAndExitAction: {}
        )

        let first = MacRestartChangeEntry(id: "1", title: "Quick actions feature", notes: "Press Cmd+Shift+A")
        coordinator.applyStatus(MacRestartStatusPayload(generation: 1, changes: [first], staged: true))
        coordinator.cancel()
        XCTAssertEqual(coordinator.state, .cancelled)
        XCTAssertEqual(coordinator.changes, [first])

        // Re-applying the same generation keeps it cancelled.
        coordinator.applyStatus(MacRestartStatusPayload(generation: 1, changes: [first], staged: true))
        XCTAssertEqual(coordinator.state, .cancelled)

        // A new agent deploy (generation 2) restarts the countdown and accumulates both changes.
        let second = MacRestartChangeEntry(id: "2", title: "Fix typing lag", notes: "Type fast in a large note")
        coordinator.applyStatus(MacRestartStatusPayload(generation: 2, changes: [first, second], staged: true))
        if case .countdown = coordinator.state {
            // expected
        } else {
            XCTFail("Expected .countdown on new generation, got \(coordinator.state)")
        }
        XCTAssertEqual(coordinator.changes, [first, second])
    }

    func testSnoozePausesAndResumesCountdown() async {
        let coordinator = MacRestartCoordinator(
            countdownDuration: 15,
            snoozeDuration: 0.05,
            requestRestartNowAction: { true },
            performFlushAndExitAction: {}
        )

        coordinator.applyStatus(
            MacRestartStatusPayload(
                generation: 1,
                changes: [MacRestartChangeEntry(title: "Fix typing lag")],
                staged: true
            )
        )
        coordinator.snooze()
        if case .snoozed = coordinator.state {
            // expected
        } else {
            XCTFail("Expected .snoozed, got \(coordinator.state)")
        }

        try? await Task.sleep(nanoseconds: 120_000_000)
        if case .countdown = coordinator.state {
            // expected
        } else {
            XCTFail("Expected .countdown after snooze expires, got \(coordinator.state)")
        }
        coordinator.cancel()
    }

    func testTakePendingWhatsNewConsumesOnce() async {
        let coordinator = MacRestartCoordinator(
            consumeAppliedChangesAction: { "# What Changed\n\n## Fix typing lag\n" },
            requestRestartNowAction: { true },
            performFlushAndExitAction: {}
        )

        await coordinator.loadAppliedChangesIfNeeded()
        let first = coordinator.takePendingWhatsNew()
        let second = coordinator.takePendingWhatsNew()
        XCTAssertEqual(first, "# What Changed\n\n## Fix typing lag\n")
        XCTAssertNil(second)
    }

    func testTransientWhatsNewTabIsExcludedFromPersistedLayoutSnapshot() {
        let controller = WorkspaceLayoutController(layoutStore: nil, initialSelection: .home)
        let homeTabID = controller.activeTabID

        controller.createTab(opening: .whatsNew(markdown: "# What Changed\n\n## Test"))
        XCTAssertEqual(controller.tabs.count, 2)
        XCTAssertTrue(controller.activeSelection.isTransientWhatsNew)

        let snapshot = controller.currentSnapshot()
        XCTAssertEqual(snapshot.tabs.count, 1)
        XCTAssertEqual(snapshot.activeTabID, homeTabID)
        XCTAssertEqual(snapshot.tabs[0].id, homeTabID)
    }

    func testSplitPendingUpdatesPaneIsStrippedFromPersistedLayoutSnapshot() {
        let controller = WorkspaceLayoutController(layoutStore: nil, initialSelection: .note(path: "projects/spiti.md"))
        let notePaneID = controller.activePaneID

        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .pendingUpdates))
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activeSelection, .pendingUpdates)

        let snapshot = controller.currentSnapshot()
        XCTAssertEqual(snapshot.tabs.count, 1)
        let restored = snapshot.tabs[0].toWorkspaceTab()
        XCTAssertEqual(restored.paneCount, 1)
        XCTAssertEqual(restored.activePaneID, notePaneID)
        XCTAssertEqual(restored.activePane.selection, .note(path: "projects/spiti.md"))
    }

    func testClosingSinglePendingUpdatesPaneResetsToHome() {
        let controller = WorkspaceLayoutController(layoutStore: nil, initialSelection: .pendingUpdates)
        XCTAssertTrue(controller.canClosePaneOrTab)

        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertEqual(controller.activeSelection, .home)
    }

    #if targetEnvironment(macCatalyst)
    func testMacRestartToolbarControlAndPendingUpdatesPaneRenderCleanly() throws {
        let baseNow = Date().addingTimeInterval(-6)
        let sampleChanges = [
            MacRestartChangeEntry(
                id: "1",
                title: "Native toolbar restart indicator",
                notes: "- Lives in the top-right window chrome toolbar.\n- Smooth progress bar during countdown.\n- Pending changes open in a read-only pane.",
                timestamp: "2026-12-16T22:45:00+02:00"
            ),
            MacRestartChangeEntry(
                id: "2",
                title: "Image drag-and-drop improvements",
                notes: "Fixed relative asset links and positional image insertion.",
                timestamp: "2026-12-16T22:30:00+02:00"
            ),
        ]

        let states: [(String, (MacRestartCoordinator) -> Void)] = [
            ("countdown", { coord in
                coord.applyStatus(MacRestartStatusPayload(generation: 1, changes: sampleChanges, staged: true))
            }),
            ("snoozed", { coord in
                coord.applyStatus(MacRestartStatusPayload(generation: 1, changes: sampleChanges, staged: true))
                coord.snooze()
            }),
            ("cancelled", { coord in
                coord.applyStatus(MacRestartStatusPayload(generation: 1, changes: sampleChanges, staged: true))
                coord.cancel()
            }),
        ]

        let shouldCapture = ProcessInfo.processInfo.environment["SPITI_CAPTURE_RESTART_PREVIEW"] == "1"
        let activeScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first

        for (name, configure) in states {
            let coordinator = MacRestartCoordinator(
                countdownDuration: 15,
                snoozeDuration: 300,
                nowProvider: { baseNow },
                requestRestartNowAction: { true },
                performFlushAndExitAction: {}
            )
            configure(coordinator)
            defer { coordinator.cancel() }

            for (schemeName, style) in [("dark", UIUserInterfaceStyle.dark), ("light", UIUserInterfaceStyle.light)] {
                let preview = VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Spacer()
                        MacRestartToolbarControl(
                            coordinator: coordinator,
                            onOpenPendingChanges: {}
                        )
                        .padding(.horizontal, 4)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(.secondarySystemFill))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.75)
                        )

                        Text("Done")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(style == .dark ? .black : .white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.primary))

                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Color(.secondarySystemFill)))

                        Image(systemName: "sidebar.right")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Color(.secondarySystemFill)))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemBackground))
                    Divider()
                    Spacer()
                }
                .background(Color(.systemBackground))

                let host = UIHostingController(rootView: preview)
                host.overrideUserInterfaceStyle = style
                let window: UIWindow
                if let activeScene {
                    window = UIWindow(windowScene: activeScene)
                    window.frame = CGRect(x: 0, y: 0, width: 680, height: 100)
                } else {
                    window = UIWindow(frame: CGRect(x: 0, y: 0, width: 680, height: 100))
                }
                window.overrideUserInterfaceStyle = style
                window.rootViewController = host
                window.makeKeyAndVisible()
                host.view.frame = window.bounds
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))

                XCTAssertGreaterThan(host.view.bounds.width, 400)

                if shouldCapture {
                    let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
                    let img = renderer.image { ctx in
                        if !window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) {
                            window.layer.render(in: ctx.cgContext)
                        }
                    }
                    let attachment = XCTAttachment(image: img)
                    attachment.name = "toolbar-\(name)-\(schemeName)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
                window.isHidden = true
            }
        }

        // Also render the read-only Pending Updates pane.
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = try WorkspaceStore(rootDirectory: tempDir)
        let coordinator = MacRestartCoordinator(
            countdownDuration: 15,
            snoozeDuration: 300,
            nowProvider: { baseNow },
            requestRestartNowAction: { true },
            performFlushAndExitAction: {}
        )
        coordinator.applyStatus(MacRestartStatusPayload(generation: 1, changes: sampleChanges, staged: true))
        coordinator.cancel()

        let paneHost = UIHostingController(rootView: MacPendingUpdatesPaneView(coordinator: coordinator, store: store))
        paneHost.overrideUserInterfaceStyle = .dark
        let paneWindow: UIWindow
        if let activeScene {
            paneWindow = UIWindow(windowScene: activeScene)
            paneWindow.frame = CGRect(x: 0, y: 0, width: 640, height: 420)
        } else {
            paneWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 420))
        }
        paneWindow.overrideUserInterfaceStyle = .dark
        paneWindow.rootViewController = paneHost
        paneWindow.makeKeyAndVisible()
        paneHost.view.frame = paneWindow.bounds
        paneHost.view.setNeedsLayout()
        paneHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        if shouldCapture {
            let renderer = UIGraphicsImageRenderer(bounds: paneWindow.bounds)
            let img = renderer.image { ctx in
                if !paneWindow.drawHierarchy(in: paneWindow.bounds, afterScreenUpdates: true) {
                    paneWindow.layer.render(in: ctx.cgContext)
                }
            }
            let attachment = XCTAttachment(image: img)
            attachment.name = "pending-updates-pane-dark"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        paneWindow.isHidden = true
    }
    #endif
}
