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

    // MARK: - Interrogate Regression Tests

    func testSwitchingTabClearsScopeForPinnedAndRecentOnly() {
        let scope = LauncherScope(
            directoryPath: "Projects/Pod0",
            breadcrumbs: [
                QuickOpenBreadcrumb(directoryPath: "Projects", title: "Projects", icon: "🛠"),
                QuickOpenBreadcrumb(directoryPath: "Projects/Pod0", title: "Pod0", icon: "🟣"),
            ]
        )

        XCTAssertNil(LauncherScope.resolvedScope(forSwitchingTo: .pinned, current: scope))
        XCTAssertNil(LauncherScope.resolvedScope(forSwitchingTo: .recent, current: scope))
        XCTAssertEqual(LauncherScope.resolvedScope(forSwitchingTo: .commands, current: scope), scope)
        XCTAssertEqual(LauncherScope.resolvedScope(forSwitchingTo: .paths, current: scope), scope)
    }

    func testCanonicalDirectoryPathPreservesMixedCasingForPinnedAndMRUKeys() {
        let entries = [
            makeEntry(path: "Projects/Pod0/README.md", title: "Pod0", icon: "🟣"),
            makeEntry(path: "Projects/Pod0/Ideas/Agent/README.md", title: "Agent", icon: "🤖"),
            makeEntry(path: "Archive/Former Contacts/n.md", title: "n"),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))

        XCTAssertEqual(
            LauncherRanker.canonicalDirectoryPath(for: "projects/pod0", entries: entries, pathCatalog: catalog),
            "Projects/Pod0"
        )
        XCTAssertEqual(
            LauncherRanker.canonicalDirectoryPath(for: "/projects/pod0/ideas/agent", entries: entries, pathCatalog: catalog),
            "Projects/Pod0/Ideas/Agent"
        )
        XCTAssertEqual(
            LauncherRanker.canonicalDirectoryPath(for: "archive/former contacts", entries: entries, pathCatalog: catalog),
            "Archive/Former Contacts"
        )
        XCTAssertEqual(
            LauncherRanker.canonicalDirectoryPath(for: "/", entries: entries, pathCatalog: catalog),
            ""
        )
    }

    @MainActor
    func testOptionPPressesBeganTogglesPinWithoutInsertingPi() {
        final class SyntheticUIKey: UIKey {
            private let _keyCode: UIKeyboardHIDUsage
            private let _characters: String
            private let _charactersIgnoringModifiers: String
            private let _modifierFlags: UIKeyModifierFlags

            init(
                keyCode: UIKeyboardHIDUsage,
                characters: String,
                charactersIgnoringModifiers: String,
                modifierFlags: UIKeyModifierFlags
            ) {
                self._keyCode = keyCode
                self._characters = characters
                self._charactersIgnoringModifiers = charactersIgnoringModifiers
                self._modifierFlags = modifierFlags
                super.init()
            }

            required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }
            override var keyCode: UIKeyboardHIDUsage { _keyCode }
            override var characters: String { _characters }
            override var charactersIgnoringModifiers: String { _charactersIgnoringModifiers }
            override var modifierFlags: UIKeyModifierFlags { _modifierFlags }
        }

        final class SyntheticUIPress: UIPress {
            private let _key: UIKey?
            init(key: UIKey?) {
                self._key = key
                super.init()
            }
            override var key: UIKey? { _key }
        }

        var pinCount = 0
        var query = ""
        let textField = QuickOpenTextField(
            text: Binding(get: { query }, set: { query = $0 }),
            placeholder: "Search…",
            onMoveUp: {},
            onMoveDown: {},
            onSubmit: {},
            onTogglePin: { pinCount += 1 },
            onCancel: {}
        )
        let coordinator = textField.makeCoordinator()
        let uiTextField = QuickOpenTextField.KeyCommandTextField()
        uiTextField.handlers = coordinator

        let optionPKey = SyntheticUIKey(
            keyCode: .keyboardP,
            characters: "π",
            charactersIgnoringModifiers: "p",
            modifierFlags: .alternate
        )
        uiTextField.pressesBegan([SyntheticUIPress(key: optionPKey)], with: nil)

        XCTAssertEqual(pinCount, 1)
        XCTAssertEqual(uiTextField.text ?? "", "")
    }

    func testGreaterThanPrefixMatchesViewOpenCommands() {
        let entries = [
            makeEntry(path: "projects/board-notes.md", title: "Board Notes"),
        ]
        var commands = makeSampleGlobalCommands()
        commands.append(LauncherCommandDescriptor(
            id: "view-open.projects/board.md",
            title: "Open Board",
            subtitle: "Kanban view",
            category: .views,
            systemImage: "rectangle.grid.1x2",
            keywords: ["view", "open", "board"]
        ))

        let parsed = LauncherRanker.parseCommandPrefix("> board")
        XCTAssertTrue(parsed.isCommandMode)
        XCTAssertEqual(parsed.query, "board")

        let results = LauncherRanker.rank(
            tab: .recent,
            query: "> board",
            entries: entries,
            globalCommands: commands
        )
        XCTAssertTrue(results.allSatisfy(\.isCommand))
        XCTAssertEqual(results.first?.commandDescriptor?.id, "view-open.projects/board.md")
    }

    func testFolderBreadcrumbsExcludeOwnFolderName() {
        let entries = [
            makeEntry(path: "Archive/README.md", title: "Archive"),
            makeEntry(path: "Archive/Former Contacts/_a.md", title: "_a"),
            makeEntry(path: "Archive/Former Contacts/n.md", title: "n"),
            makeEntry(path: "LooseFolder/item.md", title: "Item"),
        ]

        // Search result folder breadcrumbs should only contain parent ("Archive"), not "Former Contacts"
        let searchRanked = LauncherRanker.rank(tab: .paths, query: "former", entries: entries)
        let folderResult = searchRanked.first(where: \.isFolder)
        XCTAssertEqual(folderResult?.displayTitle, "Former Contacts")
        XCTAssertEqual(folderResult?.breadcrumbs.map(\.title), ["Archive"])

        // Top-level folder without parent has empty breadcrumbs
        let topFolderRanked = LauncherRanker.rank(tab: .paths, query: "loose", entries: entries)
        let topFolder = topFolderRanked.first(where: \.isFolder)
        XCTAssertEqual(topFolder?.displayTitle, "LooseFolder")
        XCTAssertEqual(topFolder?.breadcrumbs, [])

        // Pinned folder resolved via resolveKey also excludes own folder name
        let pinnedRanked = LauncherRanker.rank(
            tab: .pinned,
            query: "",
            entries: entries,
            pinnedKeys: [.folderDirectory("Archive/Former Contacts")]
        )
        XCTAssertEqual(pinnedRanked.first?.displayTitle, "Former Contacts")
        XCTAssertEqual(pinnedRanked.first?.breadcrumbs.map(\.title), ["Archive"])
    }

    func testUnpinningFolderThatLaterGainedReadmeRemovesFolderPinKey() {
        let suiteName = "spiti.launcherFolderReadmePin.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let pinStore = LauncherPinStore(namespace: "test-folder-readme", defaults: defaults)
        let folderKey = LauncherItemKey.folderDirectory("Projects/Pod0")
        pinStore.togglePin(folderKey)
        XCTAssertTrue(pinStore.isPinned(folderKey))

        // Folder later gains a README.md owning note
        let entries = [
            makeEntry(path: "Projects/README.md", title: "Projects", icon: "🛠"),
            makeEntry(path: "Projects/Pod0/README.md", title: "Pod0", icon: "🟣"),
            makeEntry(path: "Projects/Pod0/notes.md", title: "Notes"),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))

        let pinnedBefore = LauncherRanker.rank(
            tab: .pinned,
            query: "",
            entries: entries,
            pinnedKeys: pinStore.pinnedKeys(),
            pathCatalog: catalog
        )
        XCTAssertEqual(pinnedBefore.count, 1)
        XCTAssertEqual(pinnedBefore.first?.notePath, "Projects/Pod0/README.md")
        XCTAssertEqual(pinnedBefore.first?.isLauncherPinned, true)
        XCTAssertTrue(
            LauncherRanker.isPinnedNote(
                path: "Projects/Pod0/README.md",
                in: pinStore.pinnedKeySet(),
                pathCatalog: catalog
            )
        )

        // Toggling pin on the resolved note item removes the underlying .folder pin key
        let notePath = pinnedBefore[0].notePath!
        let companionDir = catalog.companionDirectory(forStorage: notePath)
        let didPin = pinStore.togglePin(
            primaryKey: .notePath(notePath),
            aliasKeys: companionDir.isEmpty ? [] : [.folderDirectory(companionDir)]
        )
        XCTAssertFalse(didPin)
        XCTAssertFalse(pinStore.isPinned(folderKey))
        XCTAssertFalse(pinStore.isPinned(.notePath(notePath)))
        XCTAssertTrue(pinStore.pinnedKeys().isEmpty)

        let pinnedAfter = LauncherRanker.rank(
            tab: .pinned,
            query: "",
            entries: entries,
            pinnedKeys: pinStore.pinnedKeys(),
            pathCatalog: catalog
        )
        XCTAssertTrue(pinnedAfter.isEmpty)
    }

    // MARK: - Opt-in Real Rendered Screenshot Capture

    @MainActor
    func testCaptureRealLauncherScreenshotsWhenEnabled() throws {
        guard let rawDir = ProcessInfo.processInfo.environment["SPITI_CAPTURE_LAUNCHER_SHOTS"],
              !rawDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        let outputDir = URL(fileURLWithPath: rawDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-shots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try WorkspaceStore(rootDirectory: tempDir)
        let seedNotes: [(path: String, content: String)] = [
            ("Projects/README.md", "---\nicon: 🛠\n---\n# Projects\n"),
            ("Projects/Pod0/README.md", "---\nicon: 🟣\n---\n# Pod0\n"),
            ("Projects/Pod0/Ideas/README.md", "---\nicon: 💡\n---\n# Ideas\n"),
            ("Projects/Pod0/Ideas/Agent/README.md", "---\nicon: 🤖\n---\n# Agent\n"),
            ("Projects/Pod0/Ideas/Agent/Open-Questions.md", "# Open Questions\n\n- How should scoped actions rank?\n"),
            ("Projects/Spiti/Unified-Launcher.md", "---\nicon: ⚡\n---\n# Unified Launcher\n"),
            ("Finance/Monthly-Budget.md", "---\nicon: 💰\n---\n# Monthly Budget\n"),
        ]
        for note in seedNotes {
            store.edit(note.path, text: note.content)
        }
        try store.reload()

        let newItemAction = PathQuickAction(
            id: "new-item",
            name: "New Item",
            icon: "plus.circle",
            scope: .descendants,
            targetPath: ""
        )
        let projectsTarget = SettingsPathTarget(scopePath: "/Projects", isDirectory: true, displayTitle: "Projects")
        let settingsUpdate = LayeredSettingsResolver.updatedSharedDirectoryNodeForQuickActions(
            [newItemAction],
            target: projectsTarget,
            shared: store.sharedPathSettings
        )
        try store.notes.setPathSettings(
            path: settingsUpdate.directoryPath,
            settingsJson: settingsUpdate.node?.jsonString()
        )
        try store.reload()

        let pod0ResolvedQA = try XCTUnwrap(
            store.resolvedQuickActions(forScopePath: "/Projects/Pod0", surface: .commandPalette).first
        )
        let pod0Target = LauncherRanker.resolveTarget(
            forDirectory: "Projects/Pod0",
            entries: store.index.entries,
            pathCatalog: store.index.pathCatalog
        )
        let pod0QACommand = LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                id: "quick-action.\(pod0ResolvedQA.definedAtScopePath).\(pod0ResolvedQA.action.id)",
                pinKey: .quickAction(resolved: pod0ResolvedQA),
                title: pod0ResolvedQA.action.name,
                subtitle: nil,
                category: .quickActions,
                systemImage: pod0ResolvedQA.action.icon,
                keywords: ["new", "item", "pod0", "quick action"],
                acceptsTypedTitle: true,
                boundTarget: pod0Target,
                footerVerb: "create"
            )
        ) { _ in }

        let globalCommands: [LauncherCommand] = [
            LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    id: "open-settings",
                    title: "Open Settings",
                    subtitle: "Preferences, sync, and hotkeys",
                    category: .settings,
                    systemImage: "gearshape",
                    keywords: ["preferences", "hotkeys"],
                    hotkeyAction: .settings
                )
            ) { _ in },
            LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    id: "split-right",
                    title: "Split Right",
                    subtitle: "Open active note in a vertical split",
                    category: .window,
                    systemImage: "rectangle.split.2x1",
                    keywords: ["vertical", "pane"],
                    hotkeyAction: .splitVertically
                )
            ) { _ in },
            LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    id: "copy-relative-path",
                    title: "Copy Relative File Path",
                    subtitle: "Copy workspace-relative path to clipboard",
                    category: .clipboard,
                    systemImage: "doc.on.doc",
                    keywords: ["copy", "path"]
                )
            ) { _ in },
            LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    id: "toggle-hidden-paths",
                    title: "Show Hidden Paths",
                    subtitle: "Toggle visibility of hidden folders and notes",
                    category: .navigation,
                    systemImage: "eye",
                    keywords: ["hidden", "paths"],
                    hotkeyAction: .toggleHiddenPaths
                )
            ) { _ in },
        ]

        func scopedCommands(for dir: String) -> [LauncherCommand] {
            let target = LauncherRanker.resolveTarget(
                forDirectory: dir,
                entries: store.index.entries,
                pathCatalog: store.index.pathCatalog
            )
            var list: [LauncherCommand] = []
            for resolved in store.resolvedQuickActions(forScopePath: "/\(dir)", surface: .commandPalette) {
                list.append(LauncherCommand(
                    descriptor: LauncherCommandDescriptor(
                        id: "quick-action.\(resolved.definedAtScopePath).\(resolved.action.id)",
                        pinKey: .quickAction(resolved: resolved),
                        title: resolved.action.name,
                        subtitle: nil,
                        category: .quickActions,
                        systemImage: resolved.action.icon,
                        keywords: ["new", "item", "open", "quick action"],
                        acceptsTypedTitle: true,
                        boundTarget: target,
                        footerVerb: "create"
                    )
                ) { _ in })
            }
            list.append(LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    id: "open-new-window",
                    pinKey: .boundCommand(id: "open-new-window", scopeDirectory: dir),
                    title: "Open in New Window",
                    subtitle: nil,
                    category: .window,
                    systemImage: "macwindow.badge.plus",
                    keywords: ["open", "window"],
                    boundTarget: target,
                    footerVerb: "open"
                )
            ) { _ in })
            list.append(LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    id: "open-split-right",
                    pinKey: .boundCommand(id: "open-split-right", scopeDirectory: dir),
                    title: "Open in Split Right",
                    subtitle: nil,
                    category: .window,
                    systemImage: "rectangle.split.2x1",
                    keywords: ["open", "split", "right"],
                    boundTarget: target,
                    footerVerb: "open"
                )
            ) { _ in })
            return list
        }

        let suiteName = "spiti.launcherRealShots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let pinStore = LauncherPinStore(namespace: "shots", defaults: defaults)
        pinStore.togglePin(.globalCommand(id: "open-settings"))
        pinStore.togglePin(.notePath("Projects/Spiti/Unified-Launcher.md"))
        pinStore.togglePin(pod0QACommand.pinKey)

        let now = Date()
        let historyStore = LauncherHistoryStore(namespace: "shots", defaults: defaults)
        historyStore.recordUse(key: .notePath("Projects/Pod0/Ideas/Agent/README.md"), at: now.addingTimeInterval(-240))
        historyStore.recordUse(key: .notePath("Projects/Spiti/Unified-Launcher.md"), at: now.addingTimeInterval(-180))
        historyStore.recordUse(key: .globalCommand(id: "open-settings"), at: now.addingTimeInterval(-120))
        historyStore.recordUse(key: .notePath("Finance/Monthly-Budget.md"), at: now.addingTimeInterval(-60))
        historyStore.recordUse(key: pod0QACommand.pinKey, at: now)

        func makeLauncherView(
            tab: LauncherTab,
            query: String = "",
            scope: LauncherScope? = nil
        ) -> LauncherView {
            LauncherView(
                store: store,
                pinStore: pinStore,
                historyStore: historyStore,
                activeFolder: "Projects/Pod0",
                initialTab: tab,
                initialQuery: query,
                initialScope: scope,
                onOpenNote: { _ in },
                onCreateNote: { _ in },
                globalCommandsProvider: { _ in globalCommands },
                scopedCommandsProvider: { dir, _ in scopedCommands(for: dir) },
                resolveCommandForKey: { key in
                    if key == pod0QACommand.pinKey { return pod0QACommand }
                    return globalCommands.first(where: { $0.pinKey == key })
                },
                onRunCommand: { _, _ in },
                onDismiss: {}
            )
        }

        func capture<V: View>(
            _ rootView: V,
            size: CGSize,
            compact: Bool = false,
            filename: String
        ) throws {
            let host = UIHostingController(rootView: rootView)
            host.overrideUserInterfaceStyle = .dark
            host.traitOverrides.horizontalSizeClass = compact ? .compact : .regular

            let activeScene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
            let targetWindow: UIWindow
            let container = UIView(frame: CGRect(origin: .zero, size: size))
            container.overrideUserInterfaceStyle = .dark
            container.backgroundColor = .systemBackground
            container.clipsToBounds = true

            if let existingWindow = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first,
               let parentVC = existingWindow.rootViewController {
                targetWindow = existingWindow
                parentVC.view.addSubview(container)
                parentVC.addChild(host)
                host.view.frame = container.bounds
                host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                container.addSubview(host.view)
                host.didMove(toParent: parentVC)
            } else {
                let fallbackWindow = UIWindow(frame: CGRect(origin: .zero, size: size))
                fallbackWindow.overrideUserInterfaceStyle = .dark
                fallbackWindow.backgroundColor = .systemBackground
                fallbackWindow.rootViewController = host
                fallbackWindow.makeKeyAndVisible()
                targetWindow = fallbackWindow
            }

            container.setNeedsLayout()
            container.layoutIfNeeded()
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))

            let format = UIGraphicsImageRendererFormat()
            format.scale = 2.0
            let renderer = UIGraphicsImageRenderer(size: size, format: format)
            let image = renderer.image { ctx in
                if !container.drawHierarchy(in: container.bounds, afterScreenUpdates: true) {
                    container.layer.render(in: ctx.cgContext)
                }
            }
            let png = try XCTUnwrap(image.pngData())
            let url = outputDir.appendingPathComponent(filename)
            try png.write(to: url)
            XCTAssertGreaterThan(png.count, 1024, "Expected non-empty PNG for \(filename)")

            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            container.removeFromSuperview()
            if targetWindow.rootViewController === host {
                targetWindow.isHidden = true
            }
        }

        let macSize = CGSize(width: 900, height: 640)
        func macOverlay(tab: LauncherTab, query: String = "", scope: LauncherScope? = nil) -> some View {
            ZStack {
                Color(uiColor: .secondarySystemBackground).ignoresSafeArea()
                FloatingPaletteOverlay(idealWidth: 600, idealHeight: 480, onDismiss: {}) {
                    makeLauncherView(tab: tab, query: query, scope: scope)
                }
            }
            .environment(\.colorScheme, .dark)
            .environment(\.horizontalSizeClass, .regular)
        }

        let agentEntry = try XCTUnwrap(
            store.index.entries.first(where: { $0.path == "Projects/Pod0/Ideas/Agent/README.md" })
        )
        let agentItem = LauncherItem(kind: .note(path: agentEntry.path, title: agentEntry.title, icon: agentEntry.icon, openCount: 0))
        let agentScope = try XCTUnwrap(
            LauncherRanker.scopeForTab(item: agentItem, entries: store.index.entries, pathCatalog: store.index.pathCatalog)
        )

        try capture(macOverlay(tab: .pinned), size: macSize, filename: "01-mac-cmd1-pinned.png")
        try capture(macOverlay(tab: .recent), size: macSize, filename: "02-mac-cmd2-recent.png")
        try capture(macOverlay(tab: .commands), size: macSize, filename: "03-mac-cmd3-commands.png")
        try capture(macOverlay(tab: .paths, query: "open", scope: agentScope), size: macSize, filename: "04-mac-cmd4-scoped-agent-open.png")

        let compactView = makeLauncherView(tab: .recent)
            .environment(\.colorScheme, .dark)
            .environment(\.horizontalSizeClass, .compact)
        try capture(compactView, size: CGSize(width: 393, height: 760), compact: true, filename: "05-iphone-recent.png")
    }
}
