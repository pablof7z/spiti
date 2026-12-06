import XCTest
@testable import HouseholdNotes

@MainActor
final class SettingsTests: XCTestCase {
    func testNamesPersistIndependentlyAndMustBeNonblank() throws {
        let first = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let second = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let firstStore = try WorkspaceStore(rootDirectory: first)
        let secondStore = try WorkspaceStore(rootDirectory: second)
        try firstStore.setDisplayName(" Alice ")
        try secondStore.setDisplayName("Bob")
        XCTAssertThrowsError(try firstStore.setDisplayName("  "))
        XCTAssertEqual(try WorkspaceStore(rootDirectory: first).displayName, "Alice")
        XCTAssertEqual(try WorkspaceStore(rootDirectory: second).displayName, "Bob")
    }
}
