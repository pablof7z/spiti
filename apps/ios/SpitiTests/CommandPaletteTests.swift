import Foundation
import XCTest
@testable import Spiti

@MainActor
final class CommandPaletteTests: XCTestCase {
    private func makeSampleItems() -> [WorkspaceCommandItem] {
        [
            WorkspaceCommandItem(
                id: "copy-relative-path",
                title: "Copy Relative File Path",
                subtitle: "projects/spiti/ideas/command-palette.md",
                category: .clipboard,
                systemImage: "doc.on.doc",
                keywords: ["copy", "path", "relative", "file"],
                perform: {}
            ),
            WorkspaceCommandItem(
                id: "copy-full-path",
                title: "Copy Full File Path",
                subtitle: "/Users/pablo/Mirror/projects/spiti/ideas/command-palette.md",
                category: .clipboard,
                systemImage: "doc.on.clipboard",
                keywords: ["copy", "full", "absolute", "mirror", "disk"],
                perform: {}
            ),
            WorkspaceCommandItem(
                id: "delete-note",
                title: "Delete Note",
                subtitle: "projects/spiti/ideas/command-palette.md",
                category: .note,
                systemImage: "trash",
                keywords: ["remove", "trash"],
                isDestructive: true,
                perform: {}
            ),
            WorkspaceCommandItem(
                id: "split-right",
                title: "Split Right",
                subtitle: "Split vertically",
                category: .window,
                systemImage: "rectangle.split.2x1",
                keywords: ["vertical", "pane"],
                hotkeyAction: .splitVertically,
                perform: {}
            ),
            WorkspaceCommandItem(
                id: "open-settings",
                title: "Open Settings",
                category: .settings,
                systemImage: "gearshape",
                keywords: ["preferences", "hotkeys"],
                hotkeyAction: .settings,
                perform: {}
            ),
        ]
    }

    func testEmptyQueryOrdersRecentFirstThenPreservesOriginalOrder() {
        let items = makeSampleItems()
        let matches = CommandPaletteFilter.filter(
            items: items,
            query: "",
            recentIDs: ["open-settings", "copy-full-path", "nonexistent-id"]
        )

        XCTAssertEqual(
            matches.map(\.id),
            ["open-settings", "copy-full-path", "copy-relative-path", "delete-note", "split-right"]
        )
        XCTAssertTrue(matches[0].isRecent)
        XCTAssertTrue(matches[1].isRecent)
        XCTAssertFalse(matches[2].isRecent)
        XCTAssertFalse(matches[3].isRecent)
        XCTAssertFalse(matches[4].isRecent)
    }

    func testFuzzyMatchingTitleAndHighlights() {
        let items = makeSampleItems()
        let matches = CommandPaletteFilter.filter(items: items, query: "copy path")

        XCTAssertEqual(matches.count, 2)
        XCTAssertTrue(matches.allSatisfy { $0.id == "copy-relative-path" || $0.id == "copy-full-path" })
        XCTAssertFalse(matches[0].matchedTitleIndices.isEmpty)
    }

    func testKeywordAndCategoryMatching() {
        let items = makeSampleItems()

        let mirrorMatches = CommandPaletteFilter.filter(items: items, query: "mirror")
        XCTAssertEqual(mirrorMatches.map(\.id), ["copy-full-path"])

        let hotkeysMatches = CommandPaletteFilter.filter(items: items, query: "hotkeys")
        XCTAssertEqual(hotkeysMatches.map(\.id), ["open-settings"])

        let reorderedTokens = CommandPaletteFilter.filter(items: items, query: "note trash")
        XCTAssertEqual(reorderedTokens.map(\.id), ["delete-note"])

        let noMatches = CommandPaletteFilter.filter(items: items, query: "zzzz-no-match")
        XCTAssertTrue(noMatches.isEmpty)
    }

    func testSelectionWrapAndResolve() {
        let matches = CommandPaletteFilter.filter(items: makeSampleItems(), query: "")
        let ids = matches.map(\.id)

        XCTAssertEqual(CommandPaletteSelection.resolve(currentID: ids[2], in: matches), ids[2])
        XCTAssertEqual(CommandPaletteSelection.resolve(currentID: "missing", in: matches), ids[0])
        XCTAssertNil(CommandPaletteSelection.resolve(currentID: ids[0], in: []))

        XCTAssertEqual(CommandPaletteSelection.moved(from: ids.last, by: 1, in: matches), ids.first)
        XCTAssertEqual(CommandPaletteSelection.moved(from: ids.first, by: -1, in: matches), ids.last)
        XCTAssertEqual(CommandPaletteSelection.moved(from: ids[1], by: 1, in: matches), ids[2])
    }

    func testHistoryStoreMRUDeduplicationCapAndPersistence() {
        let suiteName = "CommandPaletteTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CommandPaletteHistoryStore(defaults: defaults, storageKey: "recent.test")
        for i in 1...15 {
            store.recordExecution(id: "cmd-\(i)")
        }

        let capped = store.recentIDs()
        XCTAssertEqual(capped.count, CommandPaletteHistoryStore.maxEntries)
        XCTAssertEqual(capped.first, "cmd-15")
        XCTAssertEqual(capped.last, "cmd-4")

        // Recording an existing command moves it to the front without duplicating.
        store.recordExecution(id: "cmd-6")
        let updated = store.recentIDs()
        XCTAssertEqual(updated.count, CommandPaletteHistoryStore.maxEntries)
        XCTAssertEqual(updated.first, "cmd-6")
        XCTAssertEqual(updated.filter { $0 == "cmd-6" }.count, 1)

        // Reloading from the same defaults preserves order.
        let reloaded = CommandPaletteHistoryStore(defaults: defaults, storageKey: "recent.test")
        XCTAssertEqual(reloaded.recentIDs(), updated)
    }

    func testPathFormatterRelativeFullWikilinkAndSpitiLink() {
        let mirrorURL = URL(fileURLWithPath: "/Users/pablo/SpitiMirror", isDirectory: true)
        let rawPath = "/projects/spiti/ideas/command-palette.md"

        XCTAssertEqual(
            CommandPalettePathFormatter.relativePath(for: rawPath),
            "projects/spiti/ideas/command-palette.md"
        )
        XCTAssertEqual(
            CommandPalettePathFormatter.fullFilePath(for: rawPath, mirrorFolderURL: mirrorURL),
            "/Users/pablo/SpitiMirror/projects/spiti/ideas/command-palette.md"
        )
        XCTAssertEqual(
            CommandPalettePathFormatter.wikilink(for: rawPath),
            "[[projects/spiti/ideas/command-palette]]"
        )

        let groupID = UUID()
        let deepLinkStr = CommandPalettePathFormatter.spitiLink(for: rawPath, groupID: groupID)
        let parsedURL = URL(string: deepLinkStr)
        XCTAssertNotNil(parsedURL)
        let parsed = parsedURL.flatMap { SpitiNoteDeepLink(url: $0) }
        XCTAssertEqual(parsed?.groupID, groupID)
        XCTAssertEqual(parsed?.path, "projects/spiti/ideas/command-palette.md")

        let localLinkStr = CommandPalettePathFormatter.spitiLink(for: rawPath, groupID: nil)
        let parsedLocal = URL(string: localLinkStr).flatMap { SpitiNoteDeepLink(url: $0) }
        XCTAssertNil(parsedLocal?.groupID)
        XCTAssertEqual(parsedLocal?.path, "projects/spiti/ideas/command-palette.md")
    }

    func testCommandPaletteHotkeyDefaultBindingAndNoGlobalConflict() {
        let suiteName = "CommandPaletteHotkeysTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let expected = HotkeyBinding(key: .character("p"), modifiers: .command)
        XCTAssertEqual(HotkeyAction.commandPalette.scope, .global)
        XCTAssertEqual(HotkeyAction.commandPalette.category, .navigation)
        XCTAssertFalse(HotkeyAction.commandPalette.isMacOnly)

        for isMac in [true, false] {
            let store = HotkeysStore(defaults: defaults, isMac: isMac)
            XCTAssertEqual(store.binding(for: .commandPalette), expected)
            XCTAssertNil(store.conflictingAction(for: expected, excluding: .commandPalette))
        }
    }
}
