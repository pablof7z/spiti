import Foundation
import SpitiPluginKit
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
            "frontmatter/roster.json",
            "frontmatter/inline-promotion.json",
            "markdown/hashtags.json",
            "markdown/segmented-codec.json",
            "markdown/checklist-mutations.json",
            "markdown/smart-url-paste-and-links.json",
            "markdown/live-collaboration.json",
            "settings/settings-roundtrip.json",
            "settings/layered-settings-cases.json",
            "settings/view-eval-corpus.json",
            "views/seen-changes-cases.json",
            "views/todos-views-cases.json",
            "views/calendar-ics-cases.json",
            "views/contacts-cases.json",
            "views/workspace-path-and-tree-cases.json",
            "views/invites-links-cases.json",
            "views/file-backed-kanban.md",
            "views/attached-views.md",
            "agent/signing-cases.json",
            "agent/sse-stream-sample.txt",
            "agent/sse-expected.json",
        ]
        for path in required {
            let url = fixturesRoot.appendingPathComponent(path)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Missing shared fixture: \(path)")
        }
    }

    func testSettingsUnknownKeysRoundtripInSwift() throws {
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

    func testFileBackedViewsAndAttachmentsUseTheSharedWire() throws {
        let source = try String(contentsOf: fixturesRoot.appendingPathComponent("views/file-backed-kanban.md"),
                                encoding: .utf8)
        let path = "views/work.md"
        let view = try XCTUnwrap(ViewDocument.parse(path: path, markdown: source))
        XCTAssertEqual(view.title, "Projects")
        XCTAssertEqual(view.icon, "rectangle.split.3x1")
        XCTAssertEqual(view.viewAs, .kanban)
        XCTAssertEqual(view.sort, .defaultRecent)
        XCTAssertEqual(view.effectiveKanbanConfig.columns.map(\.id), ["not-now", "__maybe__", "done"])
        XCTAssertTrue(view.effectiveKanbanConfig.columns[1].startsFolded)
        XCTAssertEqual(view.filter.ruleCount, 2)
        let serialized = ViewDocument.serialize(view, existingMarkdown: source)
        XCTAssertEqual(NoteDocument(serialized).propertyValue(forKey: "color"), "mint")
        let decoded = try XCTUnwrap(ViewDocument.parse(path: path, markdown: serialized))
        XCTAssertEqual(decoded.effectiveKanbanConfig, view.effectiveKanbanConfig)
        XCTAssertEqual(decoded.filter.ruleCount, view.filter.ruleCount)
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
            let name = item["name"] as? String ?? ""
            XCTAssertEqual(WorkspaceHashtags.extract(from: text), expectedTags, "Mismatch for hashtag case: \(name)")
            if let expectedSpans = item["expectedSpans"] as? [[String: Any]] {
                let actualSpans = WorkspaceHashtags.spans(in: text)
                let ns = text as NSString
                XCTAssertEqual(actualSpans.count, expectedSpans.count, "Span count mismatch for: \(name)")
                for (actual, expected) in zip(actualSpans, expectedSpans) {
                    if let matchedText = expected["matchedText"] as? String {
                        XCTAssertEqual(ns.substring(with: actual.range), matchedText, "Span text mismatch for: \(name)")
                    }
                    if let tag = expected["tag"] as? String {
                        XCTAssertEqual(actual.tag, tag, "Span tag mismatch for: \(name)")
                    }
                    if let start = expected["start"] as? Int {
                        XCTAssertEqual(actual.range.location, start, "Span start mismatch for: \(name)")
                    }
                    if let endExclusive = expected["endExclusive"] as? Int {
                        XCTAssertEqual(NSMaxRange(actual.range), endExclusive, "Span end mismatch for: \(name)")
                    }
                }
            }
        }
    }

    func testInvitesAndLinksConformanceFixtureInSwift() throws {
        let obj = try loadJSONObject("views/invites-links-cases.json")

        for item in (obj["inviteAndPairCases"] as? [[String: Any]]) ?? [] {
            let raw = try XCTUnwrap(item["raw"] as? String)
            let url = try XCTUnwrap(URL(string: raw))
            let expectedKind = item["expectedKind"] as? String
            let owned = WorkspaceOwnedURI(url: url)
            switch expectedKind {
            case "groupInvite":
                let token = try XCTUnwrap(item["expectedToken"] as? String)
                guard case .groupInvite(let invite) = owned else {
                    return XCTFail("Expected .groupInvite for \(raw), got \(String(describing: owned))")
                }
                XCTAssertEqual(invite.token, token)
                XCTAssertEqual(invite.link.absoluteString, item["expectedHttps"] as? String)
                XCTAssertEqual(invite.deepLink.absoluteString, item["expectedDeepLink"] as? String)
            case "devicePairing":
                let token = try XCTUnwrap(item["expectedToken"] as? String)
                guard case .devicePairing(let pair) = owned else {
                    return XCTFail("Expected .devicePairing for \(raw), got \(String(describing: owned))")
                }
                XCTAssertEqual(pair.token, token)
                XCTAssertEqual(pair.link.absoluteString, item["expectedHttps"] as? String)
                XCTAssertEqual(pair.deepLink.absoluteString, item["expectedDeepLink"] as? String)
            case nil:
                XCTAssertNil(owned, "Expected nil for \(raw)")
            default:
                XCTFail("Unexpected expectedKind \(expectedKind ?? "")")
            }
        }

        for item in (obj["clipboardExtractCases"] as? [[String: Any]]) ?? [] {
            let text = try XCTUnwrap(item["text"] as? String)
            let expected = item["expectedUrl"] as? String
            XCTAssertEqual(NotesInvite.extract(from: text)?.absoluteString, expected, "Clipboard mismatch for \(text)")
        }

        for item in (obj["noteDeepLinkCases"] as? [[String: Any]]) ?? [] {
            if let rawUrl = item["rawUrl"] as? String, let url = URL(string: rawUrl) {
                XCTAssertNil(SpitiNoteDeepLink(url: url), "Expected rejection for \(rawUrl)")
            } else {
                let groupID = (item["groupId"] as? String).flatMap(UUID.init(uuidString:))
                let path = try XCTUnwrap(item["path"] as? String)
                let itemID = item["itemId"] as? String
                let expected = try XCTUnwrap(item["expectedUrl"] as? String)
                let built = try XCTUnwrap(SpitiNoteDeepLink(groupID: groupID, path: path, itemID: itemID))
                XCTAssertEqual(built.uri.absoluteString, expected)
                XCTAssertEqual(SpitiNoteDeepLink(url: built.uri), built)
            }
        }

        for item in (obj["folderDeepLinkCases"] as? [[String: Any]]) ?? [] {
            if let rawUrl = item["rawUrl"] as? String, let url = URL(string: rawUrl) {
                XCTAssertNil(SpitiFolderDeepLink(url: url), "Expected rejection for \(rawUrl)")
            } else {
                let folderPath = try XCTUnwrap(item["folderPath"] as? String)
                let relativePath = item["relativePath"] as? String
                let createIfMissing = item["createIfMissing"] as? Bool ?? false
                let disp = (item["disposition"] as? String).flatMap(OpenDisposition.init(wireValue:))
                let size = SplitPaneSize.parse(item["splitSize"] as? String)
                let placement = disp.map { PanePlacement(disposition: $0, splitSize: size) }
                let expected = try XCTUnwrap(item["expectedUrl"] as? String)
                let built = SpitiFolderDeepLink(
                    folderPath: folderPath,
                    relativePath: relativePath,
                    createIfMissing: createIfMissing,
                    placement: placement
                )
                let formatted = try XCTUnwrap(built.url)
                XCTAssertEqual(formatted.absoluteString, expected)
                XCTAssertEqual(SpitiFolderDeepLink(url: formatted), built)
            }
        }
    }
}
