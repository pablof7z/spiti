@testable import SpitiDesignSystem
@testable import SpitiPlatform
@testable import SpitiMarkdown
#if targetEnvironment(macCatalyst) || os(macOS)
import Foundation
import SpitiExtensionPoints
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
private final class MockLifecycleHost: MacAppLifecycleControlling {
    var isLiveAppSession: Bool = true
    var isHeadlessBackground: Bool = false
    var exitCount: Int = 0
    var openedNotes: [(group: String, path: String, disposition: Disposition?)] = []

    func requestGracefulExit() {
        exitCount += 1
    }

    func openNote(inGroup groupIdentifier: String, logicalPath: String, disposition: Disposition?) {
        openedNotes.append((groupIdentifier, logicalPath, disposition))
    }
}

@MainActor
final class MacRelauncherTests: XCTestCase {
    func testTargetPathsOpensDirectlyForOneOrTwoAndViewForMoreThanTwo() {
        XCTAssertEqual(
            MacRelauncherCoordinator.targetPathsToOpen(
                changelogPaths: ["/projects/spiti/changelog/2026-12/28-one"],
                multiFallbackPath: "/projects/spiti/changelog/since-last-launch"
            ),
            ["/projects/spiti/changelog/2026-12/28-one"]
        )
        XCTAssertEqual(
            MacRelauncherCoordinator.targetPathsToOpen(
                changelogPaths: ["/projects/spiti/changelog/2026-12/28-one", "/projects/spiti/changelog/2026-12/28-two"],
                multiFallbackPath: "/projects/spiti/changelog/since-last-launch"
            ),
            ["/projects/spiti/changelog/2026-12/28-one", "/projects/spiti/changelog/2026-12/28-two"]
        )
        XCTAssertEqual(
            MacRelauncherCoordinator.targetPathsToOpen(
                changelogPaths: [
                    "/projects/spiti/changelog/2026-12/28-one",
                    "/projects/spiti/changelog/2026-12/28-two",
                    "/projects/spiti/changelog/2026-12/28-three"
                ],
                multiFallbackPath: "/projects/spiti/changelog/since-last-launch"
            ),
            ["/projects/spiti/changelog/since-last-launch"]
        )
    }

    func testConsumeAppliedChangesOpensSingleNoteInTargetGroup() async {
        let lifecycle = MockLifecycleHost()
        let coordinator = MacRelauncherCoordinator(
            consumeAppliedChangesAction: {
                MacRelauncherAppliedChangesPayload(
                    group: "personal",
                    changelogPaths: ["/projects/spiti/changelog/2026-12/28-plugin-refactor"],
                    sinceLastLaunchPath: "/projects/spiti/changelog/since-last-launch"
                )
            }
        )
        coordinator.bind(lifecycle: lifecycle, onStateChanged: {})

        await coordinator.consumeAndOpenAppliedChangesIfNeeded()

        XCTAssertEqual(lifecycle.openedNotes.count, 1)
        XCTAssertEqual(lifecycle.openedNotes.first?.group, "personal")
        XCTAssertEqual(lifecycle.openedNotes.first?.path, "/projects/spiti/changelog/2026-12/28-plugin-refactor")
        XCTAssertEqual(lifecycle.openedNotes.first?.disposition, .newTab)
    }

    func testConsumeAppliedChangesSkipsWhenHeadless() async {
        let lifecycle = MockLifecycleHost()
        lifecycle.isHeadlessBackground = true
        var consumed = false
        let coordinator = MacRelauncherCoordinator(
            consumeAppliedChangesAction: {
                consumed = true
                return MacRelauncherAppliedChangesPayload(
                    group: "personal",
                    changelogPaths: ["/projects/spiti/changelog/2026-12/28-a"]
                )
            }
        )
        coordinator.bind(lifecycle: lifecycle, onStateChanged: {})

        await coordinator.consumeAndOpenAppliedChangesIfNeeded()

        XCTAssertFalse(consumed)
        XCTAssertTrue(lifecycle.openedNotes.isEmpty)
    }

    func testSnoozeCancelAndGenerationBumpRestartCountdown() {
        let lifecycle = MockLifecycleHost()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        var stateChanges = 0
        let coordinator = MacRelauncherCoordinator(
            countdownDuration: 60,
            snoozeDuration: 300,
            nowProvider: { fixedNow }
        )
        coordinator.bind(lifecycle: lifecycle) { stateChanges += 1 }

        coordinator.applyStatus(
            MacRelauncherStatusPayload(
                generation: 1,
                group: "personal",
                changelogPaths: ["/projects/spiti/changelog/2026-12/28-a"],
                staged: true
            )
        )
        guard case .countdown(let startedAt, let deadline) = coordinator.state else {
            return XCTFail("Expected countdown state")
        }
        XCTAssertEqual(startedAt, fixedNow)
        XCTAssertEqual(deadline, fixedNow.addingTimeInterval(60))

        coordinator.snooze()
        guard case .snoozed(let until) = coordinator.state else {
            return XCTFail("Expected snoozed state")
        }
        XCTAssertEqual(until, fixedNow.addingTimeInterval(300))

        coordinator.openPendingChangelog()
        XCTAssertEqual(lifecycle.openedNotes.map(\.path), ["/projects/spiti/changelog/2026-12/28-a"])

        coordinator.cancel()
        XCTAssertEqual(coordinator.state, .cancelled)

        // New generation resets countdown even after cancel.
        coordinator.applyStatus(
            MacRelauncherStatusPayload(
                generation: 2,
                group: "personal",
                changelogPaths: ["/projects/spiti/changelog/2026-12/28-a", "/projects/spiti/changelog/2026-12/28-b"],
                staged: true
            )
        )
        guard case .countdown = coordinator.state else {
            return XCTFail("Expected generation bump to restart countdown")
        }
        XCTAssertGreaterThan(stateChanges, 0)
    }

    func testRestartNowPostsRestartAndInvokesGracefulExit() async {
        let lifecycle = MockLifecycleHost()
        let restartExpectation = expectation(description: "restart-now posted")
        var receivedHeadless: Bool?
        let coordinator = MacRelauncherCoordinator(
            requestRestartNowAction: { headless in
                receivedHeadless = headless
                restartExpectation.fulfill()
                return true
            }
        )
        coordinator.bind(lifecycle: lifecycle, onStateChanged: {})

        coordinator.restartNow()
        await fulfillment(of: [restartExpectation], timeout: 1.0)
        await Task.yield()

        XCTAssertEqual(coordinator.state, .restarting)
        XCTAssertEqual(receivedHeadless, false)
        XCTAssertEqual(lifecycle.exitCount, 1)
    }
}
#endif
