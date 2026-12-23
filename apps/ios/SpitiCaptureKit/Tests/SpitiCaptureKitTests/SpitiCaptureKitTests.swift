import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import SpitiCaptureKit

final class SpitiCaptureKitTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-capture-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testSnapshotRoundTrip() throws {
        let spool = CaptureSpool(containerURL: try makeTempDir())
        let personal = CaptureWorkspaceID(rawValue: "ws-personal")
        let snapshot = CaptureDirectorySnapshot(
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            workspaces: [
                CaptureWorkspaceSummary(
                    id: personal,
                    name: "Personal",
                    logicalFolderPaths: ["/", "/inbox", "/projects/spiti"]
                ),
            ],
            defaultQuickShare: CaptureDestination(workspaceID: personal, logicalFolderPath: "/inbox")
        )
        try spool.writeSnapshot(snapshot)
        XCTAssertEqual(spool.readSnapshot(), snapshot)
    }

    func testSpoolEnqueueOrdersByCapturedAtAndCopiesBlobs() throws {
        let container = try makeTempDir()
        let spool = CaptureSpool(containerURL: container)

        let stagedFile = try XCTUnwrap(
            ItemProviderFileStager.stageData(Data("hello-audio".utf8), filename: "memo.m4a", utTypeIdentifier: UTType.audio.identifier)
        )
        let draft1 = CaptureDraft(
            noteText: "Second chronologically",
            stagedAttachments: [stagedFile]
        )
        let draft2 = CaptureDraft(
            webContext: CaptureWebContext(
                url: URL(string: "https://example.com/article")!,
                title: "Great Article",
                selection: "Key quote"
            )
        )

        let id1 = try spool.enqueue(
            draft1,
            target: .quickShareDefault,
            capturedAt: Date(timeIntervalSince1970: 200)
        )
        let id2 = try spool.enqueue(
            draft2,
            target: .explicit(CaptureDestination(
                workspaceID: CaptureWorkspaceID(rawValue: "ws-1"),
                logicalFolderPath: "/reading"
            )),
            capturedAt: Date(timeIntervalSince1970: 100)
        )

        let pending = try spool.pendingEnvelopes()
        XCTAssertEqual(pending.map(\.envelope.id), [id2, id1])
        XCTAssertEqual(pending[0].envelope.target, .explicit(CaptureDestination(
            workspaceID: CaptureWorkspaceID(rawValue: "ws-1"),
            logicalFolderPath: "/reading"
        )))
        XCTAssertEqual(pending[1].envelope.target, .quickShareDefault)

        let blobRef = try XCTUnwrap(pending[1].envelope.attachments.first)
        let blobURL = pending[1].directoryURL.appendingPathComponent(blobRef.relativeFilename)
        XCTAssertEqual(try Data(contentsOf: blobURL), Data("hello-audio".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedFile.fileURL.path))

        try spool.removeEnvelope(at: pending[0].directoryURL)
        XCTAssertEqual(try spool.pendingEnvelopes().map(\.envelope.id), [id1])
    }

    func testFormatterBuildsWebAndAttachmentMarkdown() {
        let envelope = CaptureEnvelope(
            target: .quickShareDefault,
            noteText: "Worth revisiting",
            webContext: CaptureWebContext(
                url: URL(string: "https://example.com/post")!,
                title: "Deep Dive",
                selection: "Line 1\nLine 2"
            )
        )
        let formatted = CaptureNoteFormatter.format(
            envelope: envelope,
            attachmentMarkdowns: ["![Photo](photo.jpg)"]
        )
        XCTAssertEqual(formatted.title, "Deep Dive")
        XCTAssertEqual(formatted.sourceURL, URL(string: "https://example.com/post")!)
        XCTAssertEqual(
            formatted.markdownBody,
            """
            # Deep Dive

            Worth revisiting

            [Deep Dive](https://example.com/post)

            > Line 1
            > Line 2

            ![Photo](photo.jpg)

            """
        )
    }

    func testEmptyDraftThrows() throws {
        let spool = CaptureSpool(containerURL: try makeTempDir())
        XCTAssertThrowsError(try spool.enqueue(CaptureDraft(), target: .quickShareDefault)) { error in
            XCTAssertEqual(error as? CaptureSpoolError, .emptyCapture)
        }
    }

    func testCaptureFolderTreeBuildsAndFiltersHierarchy() {
        let nodes = CaptureFolderTree.build(from: [
            "/",
            "/projects/spiti/work",
            "/projects/spiti",
            "/inbox",
        ])
        XCTAssertEqual(nodes.map(\.logicalPath), ["/inbox", "/projects"])
        XCTAssertEqual(nodes[1].children?.map(\.logicalPath), ["/projects/spiti"])
        XCTAssertEqual(nodes[1].children?[0].children?.map(\.logicalPath), ["/projects/spiti/work"])

        let filtered = CaptureFolderTree.filtered(nodes, matching: "work")
        XCTAssertEqual(filtered.map(\.logicalPath), ["/projects"])
        XCTAssertEqual(filtered[0].children?[0].children?.map(\.logicalPath), ["/projects/spiti/work"])
    }
}
