import Foundation
import XCTest
@testable import Spiti

/// Layer 1 Cross-Platform Golden Corpus Verification (Swift side).
/// Loads the exact same JSON fixtures under `tests/fixtures/` executed by
/// Kotlin `:core-domain:testDebugUnitTest` so iOS and Android cannot drift.
final class CrossPlatformFixturesTests: XCTestCase {

    private var fixturesRoot: URL {
        // apps/ios/SpitiTests/CrossPlatformFixturesTests.swift -> repo root -> tests/fixtures
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("tests/fixtures", isDirectory: true)
    }

    private func loadJSONObject(_ relativePath: String) throws -> [String: Any] {
        let url = fixturesRoot.appendingPathComponent(relativePath)
        let data = try Data(contentsOf: url)
        let raw = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(raw as? [String: Any], "Expected JSON object at \(relativePath)")
    }

    func testSharedFixturesDirectoryExistsWithAllSuites() {
        let required = [
            "frontmatter/yaml-roundtrip.json",
            "frontmatter/dates-and-ranges.json",
            "frontmatter/lock-and-roster.json",
            "frontmatter/inline-promotion.json",
            "markdown/hashtags.json",
            "markdown/segmented-codec.json",
            "markdown/checklist-mutations.json",
            "markdown/smart-url-paste-and-links.json",
            "markdown/live-collaboration.json",
            "settings/settings-roundtrip.json",
            "settings/layered-settings-cases.json",
            "settings/saved-view-eval-corpus.json",
            "views/seen-changes-cases.json",
            "views/todos-views-cases.json",
            "views/calendar-ics-cases.json",
            "views/contacts-cases.json",
            "views/workspace-path-and-tree-cases.json",
            "views/invites-links-cases.json",
            "agent/signing-cases.json",
            "agent/sse-stream-sample.txt",
            "agent/sse-expected.json",
        ]
        for path in required {
            let url = fixturesRoot.appendingPathComponent(path)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Missing shared fixture: \(path)")
        }
    }

    func testSettingsSavedViewFixturesDecodeInSwift() throws {
        let obj = try loadJSONObject("settings/settings-roundtrip.json")
        guard let rootSettings = obj["rootSettingsJson"] as? [String: Any] else {
            XCTFail("Expected rootSettingsJson object in settings/settings-roundtrip.json")
            return
        }
        let data = try JSONSerialization.data(withJSONObject: rootSettings)
        let node = try JSONDecoder().decode(SettingsNode.self, from: data)
        let reencoded = try JSONEncoder().encode(node)
        let reparsed = try JSONDecoder().decode(SettingsNode.self, from: reencoded)
        guard case .object(let legacyViews) = node.raw["saved_views"] else {
            return XCTFail("Missing legacy view data in fixture")
        }
        XCTAssertFalse(legacyViews.isEmpty)
        XCTAssertEqual(reparsed.raw, node.raw)
        XCTAssertEqual(reparsed.appearanceFont, node.appearanceFont)
        XCTAssertEqual(reparsed.appearanceHeadingFont, node.appearanceHeadingFont)
        XCTAssertEqual(reparsed.appearanceFontSize, node.appearanceFontSize)
    }

    func testHashtagFixturesMatchWorkspaceHashtags() throws {
        let obj = try loadJSONObject("markdown/hashtags.json")
        guard let cases = obj["spanCases"] as? [[String: Any]] else {
            XCTFail("Expected spanCases array in markdown/hashtags.json")
            return
        }
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            guard let text = item["text"] as? String,
                  let expectedTags = item["expectedExtracted"] as? [String] else { continue }
            XCTAssertEqual(WorkspaceHashtags.extract(from: text), expectedTags, "Mismatch for hashtag case: \(item["name"] ?? "")")
        }
    }

    func testLockAndRosterFixturesMatchNoteDocument() throws {
        let obj = try loadJSONObject("frontmatter/lock-and-roster.json")
        guard let cases = obj["lockCases"] as? [[String: Any]] else {
            XCTFail("Expected lockCases array in frontmatter/lock-and-roster.json")
            return
        }
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            guard let expectedOutput = item["expectedOutput"] as? String,
                  let expectedLocked = item["expectedLocked"] as? Bool else { continue }
            let doc = NoteDocument(expectedOutput)
            XCTAssertEqual(doc.isLocked, expectedLocked, "Lock mismatch for case: \(item["name"] ?? "")")
            if let expectedLockedBy = item["expectedLockedBy"] as? String {
                XCTAssertEqual(doc.lockedBy, expectedLockedBy, "lockedBy mismatch for case: \(item["name"] ?? "")")
            }
        }
    }
}
