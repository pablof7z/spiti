import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SpitiCaptureKit
import UniformTypeIdentifiers
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class CaptureIngestionTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-capture-host-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testDrainerIngestsQuickShareAndExplicitCapturesIdempotently() async throws {
        let storageDir = try makeTempDir()
        let spoolDir = try makeTempDir()
        let suiteName = "CaptureIngestionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }

        let pool = WorkspacePool(storageDirectory: storageDir, preferences: defaults, sharingEnabled: false)
        let rootLocation = pool.lastActiveLocation
        let session = try await pool.openSession(for: rootLocation)
        _ = session.store.createNote(inDirectory: "Inbox", title: "Seed", body: "# Seed\n")

        let preferences = QuickCapturePreferences(defaults: defaults)
        let rootWorkspaceID = CaptureWorkspaceID(rawValue: rootLocation.storageIdentifier)
        preferences.defaultDestination = CaptureDestination(
            workspaceID: rootWorkspaceID,
            logicalFolderPath: "/inbox"
        )

        let spool = CaptureSpool(containerURL: spoolDir)
        let stagedBlob = try XCTUnwrap(
            ItemProviderFileStager.stageData(
                Data("voice-memo-bytes".utf8),
                filename: "idea.m4a",
                utTypeIdentifier: UTType.audio.identifier
            )
        )
        let draft = CaptureDraft(
            noteText: "Follow up on this",
            webContext: CaptureWebContext(
                url: URL(string: "https://example.com/article")!,
                title: "Interesting Read",
                selection: "Highlighted sentence"
            ),
            stagedAttachments: [stagedBlob]
        )

        let envelopeID = try spool.enqueue(draft, target: .quickShareDefault)
        let drainer = CaptureSpoolDrainer()
        let drained = await drainer.drain(into: pool, preferences: preferences, spool: spool)
        XCTAssertEqual(drained, 1)
        XCTAssertTrue(try spool.pendingEnvelopes().isEmpty)

        // Verify case-preserved storage directory ("Inbox") was resolved via LogicalPathCatalog.
        let ingestedPath = try XCTUnwrap(
            session.store.paths.first { $0.hasPrefix("Inbox/") && $0 != "Inbox/seed.md" }
        )
        let content = session.store.text(for: ingestedPath)
        XCTAssertTrue(content.contains("source: https://example.com/article"))
        XCTAssertFalse(content.contains("captured_at"))
        XCTAssertFalse(content.contains(envelopeID.uuidString))
        XCTAssertTrue(content.contains("# Interesting Read"))
        XCTAssertTrue(content.contains("> Highlighted sentence"))
        XCTAssertTrue(content.contains("idea.m4a"))

        // Re-enqueuing the same envelope ID must be skipped by CaptureDrainLedger.
        let duplicateID = try spool.enqueue(
            CaptureDraft(noteText: "Duplicate"),
            target: .quickShareDefault,
            id: envelopeID
        )
        XCTAssertEqual(duplicateID, envelopeID)
        let drainedAgain = await drainer.drain(into: pool, preferences: preferences, spool: spool)
        XCTAssertEqual(drainedAgain, 0)
        XCTAssertTrue(try spool.pendingEnvelopes().isEmpty)
    }

    func testIndexPublisherPreservesFoldersForUnloadedWorkspaces() throws {
        let storageDir = try makeTempDir()
        let spoolDir = try makeTempDir()
        let suiteName = "CapturePublisherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }

        let unloadedLocation = WorkspaceLocation.workspace(UUID())
        let unloadedID = CaptureWorkspaceID(rawValue: unloadedLocation.storageIdentifier)
        var registry = GroupRegistry()
        _ = registry.upsert(
            location: unloadedLocation,
            groupID: UUID(),
            name: "Family",
            memberCount: 2
        )
        try GroupRegistryStore(storageDirectory: storageDir).save(registry)

        let spool = CaptureSpool(containerURL: spoolDir)
        try spool.writeSnapshot(CaptureDirectorySnapshot(
            workspaces: [
                CaptureWorkspaceSummary(
                    id: unloadedID,
                    name: "Family",
                    logicalFolderPaths: ["/", "/groceries", "/trips"]
                ),
            ],
            defaultQuickShare: nil
        ))

        let pool = WorkspacePool(storageDirectory: storageDir, preferences: defaults, sharingEnabled: false)
        let preferences = QuickCapturePreferences(defaults: defaults)
        CaptureIndexPublisher.publish(from: pool, preferences: preferences, spool: spool)

        let published = try XCTUnwrap(spool.readSnapshot())
        let family = try XCTUnwrap(published.workspaces.first { $0.id == unloadedID })
        XCTAssertEqual(family.logicalFolderPaths, ["/", "/groceries", "/trips"])
    }
}
