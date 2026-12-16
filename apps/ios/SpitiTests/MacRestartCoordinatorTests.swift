import Foundation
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

        if case .countdown = coordinator.state {
            // expected
        } else {
            XCTFail("Expected .countdown, got \(coordinator.state)")
        }

        await fulfillment(of: [exitExp], timeout: 2.0)
        XCTAssertTrue(flushed)
        XCTAssertTrue(requestedRestart)
        XCTAssertTrue(exited)
        XCTAssertEqual(coordinator.state, .restarting)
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
}
