import XCTest
@testable import HouseholdNotes

@MainActor
final class SettingsTests: XCTestCase {
    func testNamesPersistIndependentlyAndMustBeNonblank() throws {
        let first = TestDisk()
        let second = TestDisk()
        let firstStore = try first.open()
        let secondStore = try second.open()
        try firstStore.setDisplayName(" Alice ")
        try secondStore.setDisplayName("Bob")
        XCTAssertThrowsError(try firstStore.setDisplayName("  "))
        XCTAssertEqual(try first.open().displayName, "Alice")
        XCTAssertEqual(try second.open().displayName, "Bob")
    }

    func testApprovalFailurePreservesDraftAndPausesSending() async throws {
        let disk = TestDisk()
        let store = try disk.open()
        let id = try XCTUnwrap(store.createNote())
        store.edit(id, text: "Saved locally")
        let rejected = expectation(description: "Approval denied")
        let coordinator = SyncCoordinator(store: store) { _, _ in
            rejected.fulfill()
            throw SyncFailure.approvalRequired
        }
        coordinator.setActive(true)
        await fulfillment(of: [rejected], timeout: 2)
        XCTAssertEqual(coordinator.status, .approvalRequired)
        XCTAssertEqual(try disk.open().text(for: id), "Saved locally")
        coordinator.setActive(false)
    }

    func testCredentialIsSeparateFromCheckpoint() throws {
        let service = "HouseholdNotesTests.\(UUID().uuidString)"
        let credential = InstallationCredential(service: service)
        defer { try? credential.remove() }
        let disk = TestDisk()
        let store = try disk.open()
        try credential.save("synthetic-staging-credential")
        try store.setDisplayName("Tester")
        XCTAssertEqual(try credential.read(), "synthetic-staging-credential")
        XCTAssertFalse(String(data: try XCTUnwrap(disk.data), encoding: .utf8)!.contains("synthetic-staging-credential"))
    }
}
