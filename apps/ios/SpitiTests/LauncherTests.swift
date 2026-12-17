import SwiftUI
import UIKit
import XCTest
@testable import Spiti

final class LauncherTests: XCTestCase {
    private func makeEntry(
        path: String,
        title: String? = nil,
        icon: String? = nil,
        updatedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
        isPinned: Bool = false
    ) -> WorkspaceEntrySummary {
        WorkspaceEntrySummary(
            path: path,
            title: title ?? QuickOpenPathFormatting.initialTitle(forNotePath: path),
            preview: nil,
            updatedAt: updatedAt,
            dueDateString: nil,
            dueDate: nil,
            tags: [],
            isContact: false,
            phone: nil,
            email: nil,
            role: nil,
            directoryLabel: nil,
            icon: icon,
            isPinned: isPinned
        )
    }

    private func makeSampleGlobalCommands() -> [LauncherCommandDescriptor] {
        [
            LauncherCommandDescriptor(
                id: "copy-relative-path",
                title: "Copy Relative File Path",
                subtitle: nil,
                category: .clipboard,
                systemImage: "doc.on.doc",
                keywords: ["copy", "path", "relative", "file"]
            ),
            LauncherCommandDescriptor(
                id: "copy-full-path",
                title: "Copy Full File Path",
                subtitle: nil,
                category: .clipboard,
                systemImage: "doc.on.clipboard",
                keywords: ["copy", "full", "absolute", "mirror", "disk"]
            ),
            LauncherCommandDescriptor(
                id: "delete-note",
                title: "Delete Note",
                subtitle: nil,
                category: .note,
                systemImage: "trash",
                keywords: ["remove", "trash"],
                isDestructive: true
            ),
            LauncherCommandDescriptor(
                id: "split-right",
                title: "Split Right",
                subtitle: "Split vertically",
                category: .window,
                systemImage: "rectangle.split.2x1",
                keywords: ["vertical", "pane"],
                hotkeyAction: .splitVertically
            ),
            LauncherCommandDescriptor(
                id: "open-settings",
                title: "Open Settings",
                category: .settings,
                systemImage: "gearshape",
                keywords: ["preferences", "hotkeys"],
                hotkeyAction: .settings
            ),
        ]
    }

    // MARK: - Tab 1: Pinned (LauncherPinStore)

    func testPinnedTabShowsExclusivelyLauncherPinnedItemsIncludingBoundActionsWithoutRawPaths() {
        let suiteName = "spiti.launcherPinTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let pinStore = LauncherPinStore(namespace: "test-workspace", defaults: defaults)
        let entries = [
            makeEntry(path: "projects/README.md", title: "Projects", icon: "🛠️"),
            makeEntry(path: "projects/pod0/README.md", title: "Pod0", icon: "🎙️"),
            makeEntry(path: "projects/pod0/ideas/agent.md", title: "Agent", icon: "🤖"),
            makeEntry(path: "groceries.md", title: "Groceries", isPinned: true), // sidebar-pinned, NOT launcher-pinned
        ]

        let pod0Target = LauncherRanker.resolveTarget(forDirectory: "projects/pod0", entries: entries)
        XCTAssertEqual(pod0Target.title, "Pod0")
        XCTAssertEqual(pod0Target.icon, "🎙️")

        let qaKey = LauncherItemKey.quickAction(
            definedAtScopePath: "/projects",
            actionID: "new-item",
            anchorScopePath: "/projects/pod0"
        )
        let qaDescriptor = LauncherCommandDescriptor(
            id: "quick-action./projects.new-item",
            pinKey: qaKey,
            title: "New Item",
            subtitle: nil,
            category: .quickActions,
            systemImage: "plus.circle",
            keywords: ["new", "item", "pod0"],
            acceptsTypedTitle: true,
            boundTarget: pod0Target
        )

        let agentTarget = LauncherRanker.resolveTarget(forDirectory: "projects/pod0/ideas/agent", entries: entries)
        let scopedCmdKey = LauncherItemKey.boundCommand(id: "open-new-window", scopeDirectory: "projects/pod0/ideas/agent")
        let scopedCmdDescriptor = LauncherCommandDescriptor(
            id: "open-new-window",
            pinKey: scopedCmdKey,
            title: "Open in New Window",
            subtitle: nil,
            category: .window,
            systemImage: "macwindow.badge.plus",
            keywords: ["window", "open"],
            boundTarget: agentTarget
        )

        let noteKey = LauncherItemKey.notePath("projects/pod0/README.md")
        let globalCmdKey = LauncherItemKey.globalCommand(id: "open-settings")

        pinStore.togglePin(noteKey)
        pinStore.togglePin(globalCmdKey)
        pinStore.togglePin(qaKey)
        pinStore.togglePin(scopedCmdKey)

        // Reload from UserDefaults to verify persistence
        let reloaded = LauncherPinStore(namespace: "test-workspace", defaults: defaults)
        XCTAssertTrue(reloaded.isPinned(noteKey))
        XCTAssertTrue(reloaded.isPinned(globalCmdKey))
        XCTAssertTrue(reloaded.isPinned(qaKey))
        XCTAssertTrue(reloaded.isPinned(scopedCmdKey))

        let pinnedItems = LauncherRanker.rank(
            tab: .pinned,
            query: "",
            entries: entries,
            pinnedKeys: reloaded.pinnedKeys(),
            globalCommands: makeSampleGlobalCommands(),
            resolvedKeyCommands: [
                qaKey: qaDescriptor,
                scopedCmdKey: scopedCmdDescriptor,
            ]
        )

        // Sidebar-pinned groceries.md is NOT in launcher Pinned tab
        XCTAssertFalse(pinnedItems.contains(where: { $0.notePath == "groceries.md" }))
        XCTAssertEqual(pinnedItems.count, 4)
        XCTAssertTrue(pinnedItems.allSatisfy(\.isLauncherPinned))

        // Verify bound action renders without raw path subtitle and exposes boundTarget
        let pinnedQA = pinnedItems.first(where: { $0.pinKey == qaKey })
        XCTAssertNotNil(pinnedQA)
        XCTAssertNil(pinnedQA?.commandDescriptor?.subtitle)
        XCTAssertEqual(pinnedQA?.boundTarget?.title, "Pod0")
        XCTAssertEqual(pinnedQA?.boundTarget?.icon, "🎙️")
        XCTAssertEqual(pinnedQA?.footerTargetLabel, "New Item on Pod0")
        XCTAssertFalse(pinnedQA?.footerTargetLabel.contains("/") ?? true)

        // Filtering inside Pinned tab matches by action or bound target title
        let filteredPinned = LauncherRanker.rank(
            tab: .pinned,
            query: "New Item Pod0",
            entries: entries,
            pinnedKeys: reloaded.pinnedKeys(),
            globalCommands: makeSampleGlobalCommands(),
            resolvedKeyCommands: [
                qaKey: qaDescriptor,
                scopedCmdKey: scopedCmdDescriptor,
            ]
        )
        XCTAssertEqual(filteredPinned.first?.pinKey, qaKey)

        // Unpinning removes item from Pinned tab
        reloaded.togglePin(qaKey)
        XCTAssertFalse(reloaded.isPinned(qaKey))
    }

    // MARK: - Tab 2: Recent (Unified MRU + Cold Start Fallback + Unified Search)

    func testRecentTabMixesPathsCommandsAndBoundActionsByRecencyWithColdStartFallback() {
        let suiteName = "spiti.launcherHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let entries = [
            makeEntry(path: "archive/old.md", title: "Old", updatedAt: now.addingTimeInterval(-1000)),
            makeEntry(path: "projects/pod0/README.md", title: "Pod0", icon: "🎙️", updatedAt: now.addingTimeInterval(-500)),
            makeEntry(path: "trips/crete.md", title: "Crete", updatedAt: now.addingTimeInterval(-100), isPinned: true),
        ]

        // Cold start (empty history) falls back to workspace-pinned/recent notes so it's never blank
        let coldStart = LauncherRanker.rank(
            tab: .recent,
            query: "",
            entries: entries,
            history: [:]
        )
        XCTAssertEqual(coldStart.compactMap(\.notePath), [
            "trips/crete.md",
            "projects/pod0/README.md",
            "archive/old.md",
        ])

        // Record mixed MRU: note (t1), global command (t2), bound quick action (t3)
        let historyStore = LauncherHistoryStore(namespace: "test-workspace", defaults: defaults)
        let noteKey = LauncherItemKey.notePath("archive/old.md")
        let cmdKey = LauncherItemKey.globalCommand(id: "open-settings")
        let qaKey = LauncherItemKey.quickAction(
            definedAtScopePath: "/projects",
            actionID: "new-item",
            anchorScopePath: "/projects/pod0"
        )
        historyStore.recordUse(key: noteKey, at: now.addingTimeInterval(-300))
        historyStore.recordUse(key: cmdKey, at: now.addingTimeInterval(-100))
        historyStore.recordUse(key: qaKey, at: now)

        let pod0Target = LauncherRanker.resolveTarget(forDirectory: "projects/pod0", entries: entries)
        let qaDescriptor = LauncherCommandDescriptor(
            id: "quick-action./projects.new-item",
            pinKey: qaKey,
            title: "New Item",
            category: .quickActions,
            systemImage: "plus.circle",
            boundTarget: pod0Target
        )

        let mixed = LauncherRanker.rank(
            tab: .recent,
            query: "",
            entries: entries,
            history: historyStore.allEntries(),
            globalCommands: makeSampleGlobalCommands(),
            resolvedKeyCommands: [qaKey: qaDescriptor]
        )

        XCTAssertEqual(mixed.prefix(3).compactMap(\.pinKey), [qaKey, cmdKey, noteKey])
        // Remaining unseen notes appended as fallback below MRU items
        XCTAssertEqual(mixed.count, 5)

        // Typing in Recent tab searches both paths and commands
        let searchSettings = LauncherRanker.rank(
            tab: .recent,
            query: "settings",
            entries: entries,
            globalCommands: makeSampleGlobalCommands()
        )
        XCTAssertEqual(searchSettings.first?.commandDescriptor?.id, "open-settings")

        let searchCrete = LauncherRanker.rank(
            tab: .recent,
            query: "crete",
            entries: entries,
            globalCommands: makeSampleGlobalCommands()
        )
        XCTAssertEqual(searchCrete.first?.notePath, "trips/crete.md")
    }

    // MARK: - Tab 3: Commands & Leading `>` Prefix

    func testCommandsTabAndLeadingGreaterThanPrefixFilterCommandsOnly() {
        let entries = [
            makeEntry(path: "settings-notes.md", title: "Settings Notes"),
            makeEntry(path: "trash-schedule.md", title: "Trash Schedule"),
        ]
        let commands = makeSampleGlobalCommands()
        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let history: [LauncherItemKey: LauncherHistoryEntry] = [
            .globalCommand(id: "open-settings"): LauncherHistoryEntry(key: .globalCommand(id: "open-settings"), useCount: 1, lastUsedAt: now),
            .globalCommand(id: "copy-full-path"): LauncherHistoryEntry(key: .globalCommand(id: "copy-full-path"), useCount: 1, lastUsedAt: now.addingTimeInterval(-60)),
        ]

        // Empty query in Commands tab orders recent commands first, then remaining in canonical order
        let emptyCommands = LauncherRanker.rank(
            tab: .commands,
            query: "",
            entries: entries,
            history: history,
            globalCommands: commands
        )
        XCTAssertTrue(emptyCommands.allSatisfy(\.isCommand))
        XCTAssertEqual(
            emptyCommands.compactMap { $0.commandDescriptor?.id },
            ["open-settings", "copy-full-path", "copy-relative-path", "delete-note", "split-right"]
        )

        // Fuzzy, keyword, and multi-token matching
        let copyPath = LauncherRanker.rank(tab: .commands, query: "copy path", entries: entries, globalCommands: commands)
        XCTAssertEqual(Set(copyPath.compactMap { $0.commandDescriptor?.id }), ["copy-relative-path", "copy-full-path"])
        XCTAssertFalse(copyPath[0].matchedTitleIndices.isEmpty)

        let mirror = LauncherRanker.rank(tab: .commands, query: "mirror", entries: entries, globalCommands: commands)
        XCTAssertEqual(mirror.compactMap { $0.commandDescriptor?.id }, ["copy-full-path"])

        let hotkeys = LauncherRanker.rank(tab: .commands, query: "hotkeys", entries: entries, globalCommands: commands)
        XCTAssertEqual(hotkeys.compactMap { $0.commandDescriptor?.id }, ["open-settings"])

        let reordered = LauncherRanker.rank(tab: .commands, query: "note trash", entries: entries, globalCommands: commands)
        XCTAssertEqual(reordered.compactMap { $0.commandDescriptor?.id }, ["delete-note"])

        // Leading `>` from Recent or Paths tab switches to commands-only (excludes settings-notes.md!)
        for tab in [LauncherTab.recent, .paths, .pinned] {
            let prefixed = LauncherRanker.rank(
                tab: tab,
                query: "> settings",
                entries: entries,
                globalCommands: commands
            )
            XCTAssertTrue(prefixed.allSatisfy(\.isCommand))
            XCTAssertEqual(prefixed.compactMap { $0.commandDescriptor?.id }, ["open-settings"])
        }
    }

    // MARK: - Tab 4: Paths Only at Root & Scoped Drill-Down (`Projects > Pod0 > Ideas > Agent > open`)

    func testPathsTabIsPathsOnlyAtRootAndShowsChildrenCommandsQuickActionsAndNewNoteInScope() {
        let entries = [
            makeEntry(path: "projects/README.md", title: "Projects", icon: "🛠️"),
            makeEntry(path: "projects/pod0/README.md", title: "Pod0", icon: "🎙️"),
            makeEntry(path: "projects/pod0/ideas/README.md", title: "Ideas", icon: "💡"),
            makeEntry(path: "projects/pod0/ideas/agent/README.md", title: "Agent", icon: "🤖"),
            makeEntry(path: "projects/pod0/ideas/agent/open-questions.md", title: "Open Questions"),
            makeEntry(path: "projects/pod0/ideas/other.md", title: "Other Idea"),
        ]

        // At root in Paths tab, global commands (e.g. "Open Settings") must NOT appear
        let rootPaths = LauncherRanker.rank(
            tab: .paths,
            query: "open",
            entries: entries,
            globalCommands: makeSampleGlobalCommands()
        )
        XCTAssertFalse(rootPaths.contains(where: \.isCommand))
        XCTAssertTrue(rootPaths.contains(where: { $0.notePath == "projects/pod0/ideas/agent/open-questions.md" }))

        // Drill into Projects > Pod0 > Ideas > Agent via Tab
        let agentSearch = LauncherRanker.rank(tab: .paths, query: "Agent", entries: entries)
        let agentItem = agentSearch.first(where: { $0.notePath == "projects/pod0/ideas/agent/README.md" })!
        let scope = LauncherRanker.scopeForTab(item: agentItem, entries: entries)!
        XCTAssertEqual(scope.directoryPath, "projects/pod0/ideas/agent")
        XCTAssertEqual(scope.breadcrumbs.map(\.title), ["Projects", "Pod0", "Ideas", "Agent"])
        XCTAssertEqual(scope.breadcrumbs.map(\.icon), ["🛠️", "🎙️", "💡", "🤖"])

        let agentTarget = LauncherRanker.resolveTarget(forDirectory: scope.directoryPath, entries: entries)
        let scopedCommands: [LauncherCommandDescriptor] = [
            LauncherCommandDescriptor(
                id: "quick-action./projects.open-issue",
                pinKey: .quickAction(definedAtScopePath: "/projects", actionID: "open-issue", anchorScopePath: "/projects/pod0/ideas/agent"),
                title: "Open Issue",
                category: .quickActions,
                systemImage: "ant",
                keywords: ["issue", "open", "bug"],
                acceptsTypedTitle: true,
                boundTarget: agentTarget
            ),
            LauncherCommandDescriptor(
                id: "open-new-window",
                pinKey: .boundCommand(id: "open-new-window", scopeDirectory: scope.directoryPath),
                title: "Open in New Window",
                category: .window,
                systemImage: "macwindow.badge.plus",
                keywords: ["window", "detached", "open"],
                boundTarget: agentTarget,
                footerVerb: "open"
            ),
            LauncherCommandDescriptor(
                id: "open-split-right",
                pinKey: .boundCommand(id: "open-split-right", scopeDirectory: scope.directoryPath),
                title: "Open in Split Right",
                category: .window,
                systemImage: "rectangle.split.2x1",
                keywords: ["split", "right", "vertical", "open"],
                boundTarget: agentTarget,
                footerVerb: "open"
            ),
            LauncherCommandDescriptor(
                id: "create-view",
                pinKey: .boundCommand(id: "create-view", scopeDirectory: scope.directoryPath),
                title: "New View",
                category: .create,
                systemImage: "rectangle.grid.1x2",
                keywords: ["view", "create"],
                acceptsTypedTitle: true,
                boundTarget: agentTarget,
                footerVerb: "create"
            ),
        ]

        // Typing "open" inside Projects > Pod0 > Ideas > Agent > returns:
        // 1. Matching child path ("Open Questions")
        // 2. Matching path commands ("Open in New Window", "Open in Split Right")
        // 3. Matching PathQuickAction ("Open Issue")
        // 4. New Note named "open"
        let scopedOpen = LauncherRanker.rank(
            tab: .paths,
            query: "open",
            entries: entries,
            scopedCommands: scopedCommands,
            scopeDirectory: scope.directoryPath
        )

        XCTAssertTrue(scopedOpen.contains(where: { $0.notePath == "projects/pod0/ideas/agent/open-questions.md" }))
        XCTAssertTrue(scopedOpen.contains(where: { $0.commandDescriptor?.id == "open-new-window" }))
        XCTAssertTrue(scopedOpen.contains(where: { $0.commandDescriptor?.id == "open-split-right" }))
        XCTAssertTrue(scopedOpen.contains(where: { $0.commandDescriptor?.id == "quick-action./projects.open-issue" }))
        let createOpen = scopedOpen.first(where: \.isCreate)
        XCTAssertNotNil(createOpen)
        XCTAssertEqual(createOpen?.createPath, "projects/pod0/ideas/agent/open.md")
        XCTAssertEqual(createOpen?.displayTitle, "open")
        XCTAssertEqual(createOpen?.breadcrumbs.map(\.title), ["Projects", "Pod0", "Ideas", "Agent"])
        XCTAssertFalse(createOpen?.footerTargetLabel.contains("/") ?? true)

        // Sibling outside scope is excluded
        XCTAssertFalse(scopedOpen.contains(where: { $0.notePath == "projects/pod0/ideas/other.md" }))

        // Relative breadcrumbs strip active scope prefix
        let openQuestionsItem = scopedOpen.first(where: { $0.notePath == "projects/pod0/ideas/agent/open-questions.md" })!
        XCTAssertEqual(LauncherRanker.relativeBreadcrumbs(for: openQuestionsItem, in: scope), [])

        // Popping scope walks back one level at a time
        XCTAssertEqual(scope.popped()?.directoryPath, "projects/pod0/ideas")
        XCTAssertEqual(scope.popped()?.popped()?.directoryPath, "projects/pod0")
        XCTAssertEqual(scope.popped()?.popped()?.popped()?.directoryPath, "projects")
        XCTAssertNil(scope.popped()?.popped()?.popped()?.popped())
    }

    // MARK: - Fuzzy Ranking & Path Formatting Regressions

    func testExactFilenameBeatsLongerPrefixAndTightFuzzySpanWins() {
        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let entries = [
            makeEntry(path: "archive/plan-draft.md", updatedAt: now),
            makeEntry(path: "projects/plan.md", updatedAt: now.addingTimeInterval(-5000)),
        ]
        let ranked = LauncherRanker.rank(tab: .paths, query: "plan", entries: entries)
        XCTAssertEqual(ranked.first?.notePath, "projects/plan.md")

        let spanEntries = [
            makeEntry(path: "archive/PxxLxxNx.md", updatedAt: now),
            makeEntry(path: "projects/PLxN.md", updatedAt: now.addingTimeInterval(-5000)),
        ]
        let spanRanked = LauncherRanker.rank(tab: .paths, query: "pln", entries: spanEntries)
        XCTAssertEqual(spanRanked.first?.notePath, "projects/PLxN.md")
    }

    func testFolderWithReadmeIsNotDuplicatedAndFolderLeafPrefixBeatsChildNote() {
        let readmeEntries = [
            makeEntry(path: "projects/README.md", title: "Projects"),
            makeEntry(path: "projects/spiti/README.md", title: "Spiti+", icon: "icon.png"),
        ]
        let spitiRanked = LauncherRanker.rank(tab: .paths, query: "spiti", entries: readmeEntries)
        XCTAssertFalse(spitiRanked.contains(where: \.isFolder))
        XCTAssertEqual(spitiRanked.first?.notePath, "projects/spiti/README.md")

        let readmeQuery = LauncherRanker.rank(tab: .paths, query: "readme", entries: readmeEntries)
        XCTAssertTrue(readmeQuery.compactMap(\.notePath).isEmpty)

        let folderEntries = [
            makeEntry(path: "Archive/Former Contacts/_a.md", title: "_a"),
            makeEntry(path: "Archive/Former Contacts/n.md", title: "n"),
        ]
        let formerRanked = LauncherRanker.rank(tab: .paths, query: "former", entries: folderEntries)
        XCTAssertEqual(formerRanked.first?.isFolder, true)
        XCTAssertEqual(formerRanked.first?.displayTitle, "Former Contacts")
    }

    func testSelectionWrapAndResolve() {
        let entries = [
            makeEntry(path: "a.md"),
            makeEntry(path: "b.md"),
            makeEntry(path: "c.md"),
        ]
        let items = LauncherRanker.rank(tab: .paths, query: "", entries: entries)
        let ids = items.map(\.id)

        XCTAssertEqual(LauncherSelection.resolve(currentID: ids[2], in: items), ids[2])
        XCTAssertEqual(LauncherSelection.resolve(currentID: "missing", in: items), ids[0])
        XCTAssertNil(LauncherSelection.resolve(currentID: ids[0], in: []))

        XCTAssertEqual(LauncherSelection.moved(from: ids.last, by: 1, in: items), ids.first)
        XCTAssertEqual(LauncherSelection.moved(from: ids.first, by: -1, in: items), ids.last)
        XCTAssertEqual(LauncherSelection.moved(from: ids[1], by: 1, in: items), ids[2])
    }

    func testPathFormattingAndCommandPalettePathFormatter() {
        XCTAssertEqual(QuickOpenPathFormatting.normalizedFilterPath("/Projects/Workout.md"), "/projects/workout.md")
        XCTAssertEqual(QuickOpenPathFormatting.normalizedCreatePath(from: "projects/Kitchen Plan"), "projects/Kitchen-Plan.md")
        XCTAssertEqual(QuickOpenPathFormatting.normalizedCreatePath(from: "projects > alpha"), "projects/alpha.md")
        XCTAssertNil(QuickOpenPathFormatting.normalizedCreatePath(from: "../escape"))

        let mirrorURL = URL(fileURLWithPath: "/Users/pablo/SpitiMirror", isDirectory: true)
        let rawPath = "/projects/spiti/ideas/launcher.md"
        XCTAssertEqual(CommandPalettePathFormatter.relativePath(for: rawPath), "projects/spiti/ideas/launcher.md")
        XCTAssertEqual(
            CommandPalettePathFormatter.fullFilePath(for: rawPath, mirrorFolderURL: mirrorURL),
            "/Users/pablo/SpitiMirror/projects/spiti/ideas/launcher.md"
        )
        XCTAssertEqual(CommandPalettePathFormatter.wikilink(for: rawPath), "[[projects/spiti/ideas/launcher]]")

        let groupID = UUID()
        let deepLinkStr = CommandPalettePathFormatter.spitiLink(for: rawPath, groupID: groupID)
        let parsed = URL(string: deepLinkStr).flatMap { SpitiNoteDeepLink(url: $0) }
        XCTAssertEqual(parsed?.groupID, groupID)
        XCTAssertEqual(parsed?.path, "projects/spiti/ideas/launcher.md")
    }

    // MARK: - Key Commands (Esc, Cmd+1..4, Option+P) & Hotkey Defaults

    @MainActor
    func testKeyCommandTextFieldHandlesEscapeTabShortcutsAndOptionPin() {
        var cancelCount = 0
        var pinCount = 0
        var selectedTabs: [LauncherTab] = []
        var query = ""

        let textField = QuickOpenTextField(
            text: Binding(get: { query }, set: { query = $0 }),
            placeholder: "Search…",
            onMoveUp: {},
            onMoveDown: {},
            onSubmit: {},
            onTogglePin: { pinCount += 1 },
            onSelectTab: { selectedTabs.append($0) },
            onCancel: { cancelCount += 1 }
        )
        let coordinator = textField.makeCoordinator()
        let uiTextField = QuickOpenTextField.KeyCommandTextField()
        uiTextField.handlers = coordinator

        let commands = uiTextField.keyCommands ?? []

        // Escape commands with priority
        let escapeCommands = commands.filter { $0.input == UIKeyCommand.inputEscape }
        XCTAssertEqual(escapeCommands.count, 2)
        XCTAssertTrue(escapeCommands.allSatisfy(\.wantsPriorityOverSystemBehavior))
        if let bareEscape = escapeCommands.first(where: { $0.modifierFlags == [] }),
           let action = bareEscape.action {
            uiTextField.perform(action)
        }
        XCTAssertEqual(cancelCount, 1)

        #if targetEnvironment(macCatalyst)
        uiTextField.cancelOperation(nil)
        XCTAssertEqual(cancelCount, 2)
        #endif

        // Cmd+1..4 intercept tab switching with priority
        for digit in ["1", "2", "3", "4"] {
            let cmd = commands.first(where: { $0.input == digit && $0.modifierFlags == .command })
            XCTAssertNotNil(cmd, "Expected Cmd+\(digit) key command")
            XCTAssertEqual(cmd?.wantsPriorityOverSystemBehavior, true)
            if let action = cmd?.action {
                uiTextField.perform(action)
            }
        }
        XCTAssertEqual(selectedTabs, [.pinned, .recent, .commands, .paths])

        // Option+P triggers pin toggle
        let pinCmd = commands.first(where: { $0.input == "p" && $0.modifierFlags == .alternate })
        XCTAssertNotNil(pinCmd, "Expected Option+P pin key command")
        if let action = pinCmd?.action {
            uiTextField.perform(action)
        }
        XCTAssertEqual(pinCount, 1)
    }

    @MainActor
    func testLauncherAndPinHotkeyDefaultsHaveNoConflicts() {
        let suiteName = "LauncherHotkeysTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let expectedLauncher = HotkeyBinding(key: .character("p"), modifiers: .command)
        let expectedPin = HotkeyBinding(key: .character("p"), modifiers: .option)

        XCTAssertEqual(HotkeyAction.launcher.scope, .global)
        XCTAssertEqual(HotkeyAction.launcher.category, .search)
        XCTAssertFalse(HotkeyAction.launcher.isMacOnly)

        XCTAssertEqual(HotkeyAction.launcherTogglePin.scope, .launcher)
        XCTAssertEqual(HotkeyAction.launcherTogglePin.category, .search)
        XCTAssertFalse(HotkeyAction.launcherTogglePin.isMacOnly)

        for isMac in [true, false] {
            let store = HotkeysStore(defaults: defaults, isMac: isMac)
            XCTAssertEqual(store.binding(for: .launcher), expectedLauncher)
            XCTAssertNil(store.conflictingAction(for: expectedLauncher, excluding: .launcher))
            XCTAssertEqual(store.binding(for: .launcherTogglePin), expectedPin)
            XCTAssertNil(store.conflictingAction(for: expectedPin, excluding: .launcherTogglePin))
        }
    }

    @MainActor
    func testFloatingPaletteOverlayRegistersEscapeKeyCommand() {
        var dismissCount = 0
        let host = UIHostingController(
            rootView: FloatingPaletteOverlay(
                idealWidth: 500,
                idealHeight: 400,
                onDismiss: { dismissCount += 1 }
            ) {
                Text("Launcher Body")
            }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        var responder: UIResponder? = host.view
        var pairs: [(UIResponder, UIKeyCommand)] = []
        while let current = responder {
            for command in current.keyCommands ?? [] {
                pairs.append((current, command))
            }
            responder = current.next
        }
        func collectSubviewCommands(_ view: UIView) {
            for command in view.keyCommands ?? [] {
                pairs.append((view, command))
            }
            for subview in view.subviews {
                collectSubviewCommands(subview)
            }
        }
        collectSubviewCommands(host.view)

        let match = pairs.first(where: { $0.1.input == UIKeyCommand.inputEscape && $0.1.modifierFlags.isEmpty })
        XCTAssertNotNil(match, "FloatingPaletteOverlay should expose an Escape key command even without text field focus")
        if let (owner, escapeCommand) = match, let action = escapeCommand.action {
            let target = (owner.target(forAction: action, withSender: escapeCommand) as? NSObject)
                ?? (host.view.target(forAction: action, withSender: escapeCommand) as? NSObject)
                ?? (host.target(forAction: action, withSender: escapeCommand) as? NSObject)
            XCTAssertNotNil(target, "Escape key command should resolve a responder target")
            target?.perform(action, with: escapeCommand)
        }
        XCTAssertEqual(dismissCount, 1)
    }

    @MainActor
    func testWorkspaceStoreCreateNoteAtExplicitPath() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try WorkspaceStore(rootDirectory: tempDir)
        let created = store.createNote(atPath: "projects/Kitchen-Plan.md")
        XCTAssertEqual(created, "projects/Kitchen-Plan.md")
        XCTAssertTrue(store.exists("projects/Kitchen-Plan.md"))
        XCTAssertTrue(store.text(for: "projects/Kitchen-Plan.md").contains("# Kitchen Plan"))
    }
}
