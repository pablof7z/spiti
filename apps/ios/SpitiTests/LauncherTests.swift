import SQLite3
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SpitiExtensionPoints
import SwiftUI
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

final class LauncherTests: XCTestCase {
    private func makeEntry(
        path: String,
        title: String? = nil,
        icon: String? = nil,
        updatedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
        isPinned: Bool = false,
        isDiscoveryAdmitted: Bool = true,
        isHidden: Bool = false
    ) -> WorkspaceEntrySummary {
        WorkspaceEntrySummary(
            path: path,
            title: title ?? QuickOpenPathFormatting.initialTitle(forNotePath: path),
            preview: nil,
            updatedAt: updatedAt,
            tags: [],
            documentKind: .note,
            directoryLabel: nil,
            icon: icon,
            isPinned: isPinned,
            isDiscoveryAdmitted: isDiscoveryAdmitted,
            isHidden: isHidden
        )
    }

    private func makeSampleGlobalCommands() -> [LauncherCommandDescriptor] {
        [
            LauncherCommandDescriptor(
                target: .globalCommand("copy-uri"),
                title: "Copy URI",
                subtitle: nil,
                category: .clipboard,
                systemImage: "link",
                keywords: ["copy", "uri", "url", "link", "spiti", "path", "relative"]
            ),
            LauncherCommandDescriptor(
                target: .globalCommand("copy-full-path"),
                title: "Copy Absolute Path",
                subtitle: nil,
                category: .clipboard,
                systemImage: "doc.on.clipboard",
                keywords: ["copy", "absolute", "full", "path", "mirror", "disk"]
            ),
            LauncherCommandDescriptor(
                target: .globalCommand("delete-note"),
                title: "Delete Note",
                subtitle: nil,
                category: .note,
                systemImage: "trash",
                keywords: ["remove", "trash"],
                isDestructive: true
            ),
            LauncherCommandDescriptor(
                target: .globalCommand("split-right"),
                title: "Split Right",
                subtitle: "Split vertically",
                category: .window,
                systemImage: "rectangle.split.2x1",
                keywords: ["vertical", "pane"]
            ),
            LauncherCommandDescriptor(
                target: .globalCommand("open-settings"),
                title: "Open Settings",
                category: .settings,
                systemImage: "gearshape",
                keywords: ["preferences", "hotkeys"]
            ),
        ]
    }

    func testLauncherPreferencesObserveWritesFromAnotherStore() {
        let suiteName = "spiti.launcherSharedStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let target = CommandTarget.globalCommand("open-settings")
        let firstPins = LauncherPinStore(namespace: "shared", defaults: defaults)
        let secondPins = LauncherPinStore(namespace: "shared", defaults: defaults)
        XCTAssertTrue(firstPins.togglePin(target))
        XCTAssertTrue(secondPins.isPinned(target))
        XCTAssertFalse(firstPins.togglePin(target))
        XCTAssertFalse(secondPins.isPinned(target))

        let firstHistory = LauncherHistoryStore(namespace: "shared", defaults: defaults)
        let secondHistory = LauncherHistoryStore(namespace: "shared", defaults: defaults)
        firstHistory.recordUse(target: target)
        XCTAssertEqual(secondHistory.allEntries()[target]?.useCount, 1)
        firstHistory.recordUse(target: target)
        secondHistory.recordUse(target: target)
        XCTAssertEqual(firstHistory.allEntries()[target]?.useCount, 3)
    }

    // MARK: - Tab 1: Pinned (LauncherPinStore)

    func testPinnedTabShowsExclusivelyLauncherPinnedItemsIncludingBoundActionsWithoutRawPaths() {
        let suiteName = "spiti.launcherPinTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let pinStore = LauncherPinStore(namespace: "test-workspace", defaults: defaults)
        let entries = [
            makeEntry(path: "projects.md", title: "Projects", icon: "🛠️"),
            makeEntry(path: "projects/pod0.md", title: "Pod0", icon: "🎙️"),
            makeEntry(path: "projects/pod0/ideas/agent.md", title: "Agent", icon: "🤖"),
            makeEntry(path: "groceries.md", title: "Groceries", isPinned: true), // sidebar-pinned, NOT launcher-pinned
        ]

        let pod0Target = LauncherRanker.resolveTarget(forScope: CanonicalLogicalPath("/projects/pod0"), entries: entries)
        XCTAssertEqual(pod0Target?.title, "Pod0")
        XCTAssertEqual(pod0Target?.icon, "🎙️")

        let qaKey = CommandTarget.command(
            id: CommandID.newNote,
            boundArguments: [NewNoteCommandArgs.directory: .string("/projects/pod0")]
        )
        let qaDescriptor = LauncherCommandDescriptor(
            target: qaKey,
            title: "New Item",
            subtitle: nil,
            category: .pinned,
            systemImage: "plus.circle",
            keywords: ["new", "item", "pod0"],
            launcherTextParameterID: NewNoteCommandArgs.title,
            boundTarget: pod0Target
        )

        let agentTarget = LauncherRanker.resolveTarget(forScope: CanonicalLogicalPath("/projects/pod0/ideas/agent"), entries: entries)
        let scopedCmdKey = CommandTarget.command(id: CommandID.pageSettings, boundArguments: [PathActionCommandArgs.path: .string("/projects/pod0/ideas/agent")])
        let scopedCmdDescriptor = LauncherCommandDescriptor(
            target: scopedCmdKey,
            title: "Page Settings",
            subtitle: nil,
            category: .note,
            systemImage: "slider.horizontal.3",
            keywords: ["settings", "page"],
            boundTarget: agentTarget
        )

        let noteKey = CommandTarget.openPath(CanonicalLogicalPath("/projects/pod0"))
        let globalCmdKey = CommandTarget.globalCommand("open-settings")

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
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            pinnedTargets: reloaded.pinnedTargets(),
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
        let pinnedQA = pinnedItems.first(where: { $0.target == qaKey })
        XCTAssertNotNil(pinnedQA)
        XCTAssertNil(pinnedQA?.commandDescriptor?.subtitle)
        XCTAssertEqual(pinnedQA?.boundTarget?.title, "Pod0")
        XCTAssertEqual(pinnedQA?.boundTarget?.icon, "🎙️")
        XCTAssertEqual(pinnedQA?.footerTargetLabel, "New Item on Pod0")
        XCTAssertFalse(pinnedQA?.footerTargetLabel.contains("/") ?? true)

        // Filtering inside Pinned tab matches by action or bound target title
        let filteredPinned = LauncherRanker.rank(
            tab: .pinned,
            input: LauncherRanker.resolveInput("New Item Pod0"),
            entries: entries,
            pinnedTargets: reloaded.pinnedTargets(),
            globalCommands: makeSampleGlobalCommands(),
            resolvedKeyCommands: [
                qaKey: qaDescriptor,
                scopedCmdKey: scopedCmdDescriptor,
            ]
        )
        XCTAssertEqual(filteredPinned.first?.target, qaKey)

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
            makeEntry(path: "projects/pod0.md", title: "Pod0", icon: "🎙️", updatedAt: now.addingTimeInterval(-500)),
            makeEntry(path: "trips/crete.md", title: "Crete", updatedAt: now.addingTimeInterval(-100), isPinned: true),
        ]

        // Cold start (empty history) falls back to workspace-pinned/recent notes so it's never blank
        let coldStart = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            history: [:]
        )
        XCTAssertEqual(coldStart.compactMap(\.notePath), [
            "trips/crete.md",
            "projects/pod0.md",
            "archive/old.md",
        ])

        // Record mixed MRU: note (t1), global command (t2), pinned command (t3)
        let historyStore = LauncherHistoryStore(namespace: "test-workspace", defaults: defaults)
        let noteKey = CommandTarget.openPath(CanonicalLogicalPath("/archive/old"))
        let cmdKey = CommandTarget.globalCommand("open-settings")
        let qaKey = CommandTarget.command(
            id: CommandID.newNote,
            boundArguments: [NewNoteCommandArgs.directory: .string("/projects/pod0")]
        )
        historyStore.recordUse(target: noteKey, at: now.addingTimeInterval(-300))
        historyStore.recordUse(target: cmdKey, at: now.addingTimeInterval(-100))
        historyStore.recordUse(target: qaKey, at: now)

        let pod0Target = LauncherRanker.resolveTarget(forScope: CanonicalLogicalPath("/projects/pod0"), entries: entries)
        let qaDescriptor = LauncherCommandDescriptor(
            target: qaKey,
            title: "New Item",
            category: .pinned,
            systemImage: "plus.circle",
            boundTarget: pod0Target
        )

        let mixed = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            history: historyStore.allEntries(),
            globalCommands: makeSampleGlobalCommands(),
            resolvedKeyCommands: [qaKey: qaDescriptor]
        )

        XCTAssertEqual(mixed.prefix(3).compactMap(\.target), [qaKey, cmdKey, noteKey])
        // Remaining unseen notes appended as fallback below MRU items
        XCTAssertEqual(mixed.count, 5)

        // Typing in Recent tab searches both paths and commands
        let searchSettings = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput("settings"),
            entries: entries,
            globalCommands: makeSampleGlobalCommands()
        )
        XCTAssertEqual(searchSettings.first?.commandDescriptor?.target, .globalCommand("open-settings"))

        let searchCrete = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput("crete"),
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
        let history: [CommandTarget: LauncherHistoryEntry] = [
            .globalCommand("open-settings"): LauncherHistoryEntry(target: .globalCommand("open-settings"), useCount: 1, lastUsedAt: now),
            .globalCommand("copy-full-path"): LauncherHistoryEntry(target: .globalCommand("copy-full-path"), useCount: 1, lastUsedAt: now.addingTimeInterval(-60)),
        ]

        // Empty query in Commands tab orders recent commands first, then remaining in canonical order
        let emptyCommands = LauncherRanker.rank(
            tab: .commands,
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            history: history,
            globalCommands: commands
        )
        XCTAssertTrue(emptyCommands.allSatisfy(\.isCommand))
        XCTAssertEqual(
            emptyCommands.compactMap { $0.commandDescriptor?.target },
            ["open-settings", "copy-full-path", "copy-uri", "delete-note", "split-right"].map(CommandTarget.globalCommand)
        )

        // Fuzzy, keyword, and multi-token matching
        let copyPath = LauncherRanker.rank(tab: .commands, input: LauncherRanker.resolveInput("copy path"), entries: entries, globalCommands: commands)
        XCTAssertEqual(Set(copyPath.compactMap { $0.commandDescriptor?.target }), [.globalCommand("copy-uri"), .globalCommand("copy-full-path")])
        XCTAssertFalse(copyPath[0].matchedTitleIndices.isEmpty)

        let mirror = LauncherRanker.rank(tab: .commands, input: LauncherRanker.resolveInput("mirror"), entries: entries, globalCommands: commands)
        XCTAssertEqual(mirror.compactMap { $0.commandDescriptor?.target }, [.globalCommand("copy-full-path")])

        let hotkeys = LauncherRanker.rank(tab: .commands, input: LauncherRanker.resolveInput("hotkeys"), entries: entries, globalCommands: commands)
        XCTAssertEqual(hotkeys.compactMap { $0.commandDescriptor?.target }, [.globalCommand("open-settings")])

        let reordered = LauncherRanker.rank(tab: .commands, input: LauncherRanker.resolveInput("note trash"), entries: entries, globalCommands: commands)
        XCTAssertEqual(reordered.compactMap { $0.commandDescriptor?.target }, [.globalCommand("delete-note")])

        // Leading `>` from Recent or Paths tab switches to commands-only (excludes settings-notes.md!)
        for tab in [LauncherTab.recent, .paths, .pinned] {
            let prefixed = LauncherRanker.rank(
                tab: tab,
                input: LauncherRanker.resolveInput("> settings"),
                entries: entries,
                globalCommands: commands
            )
            XCTAssertTrue(prefixed.allSatisfy(\.isCommand))
            XCTAssertEqual(prefixed.compactMap { $0.commandDescriptor?.target }, [.globalCommand("open-settings")])
        }
    }

    // MARK: - Tab 4: Paths Only at Root & Scoped Drill-Down (`Projects > Pod0 > Ideas > Agent > open`)

    func testPathActionsKeepsTheSavedPinOrderAfterRecentUse() {
        let scope = CanonicalLogicalPath("/Projects/Trip")
        let open = LauncherCommandDescriptor(
            target: .openURI(scope.authoredPath), title: "Open", category: .navigation, systemImage: "doc"
        )
        let newView = LauncherCommandDescriptor(
            target: .command(id: CommandID.newView), title: "New View", category: .pinned, systemImage: "pin"
        )
        let layout = LauncherCommandDescriptor(
            target: .command(id: CommandID.layoutSwitch), title: "Focus Layout",
            category: .pinned, systemImage: "pin"
        )
        let settings = LauncherCommandDescriptor(
            target: .command(id: CommandID.pageSettings), title: "Page Settings",
            category: .settings, systemImage: "gear"
        )
        let history = [layout, settings].reduce(into: [CommandTarget: LauncherHistoryEntry]()) { entries, command in
            entries[command.target] = LauncherHistoryEntry(target: command.target, useCount: 1, lastUsedAt: .now)
        }

        let rows = LauncherRanker.rank(
            tab: .commands, input: LauncherRanker.resolveInput(""), entries: [],
            history: history, scopedCommands: [open, newView, layout, settings], scope: scope
        )

        XCTAssertEqual(rows.map(\.target), [open.target, newView.target, layout.target, settings.target])
    }

    func testPathsTabIsPathsOnlyAtRootAndShowsChildrenCommandsPinnedCommandsAndNewNoteInScope() {
        let entries = [
            makeEntry(path: "projects.md", title: "Projects", icon: "🛠️"),
            makeEntry(path: "projects/pod0.md", title: "Pod0", icon: "🎙️"),
            makeEntry(path: "projects/pod0/ideas.md", title: "Ideas", icon: "💡"),
            makeEntry(path: "projects/pod0/ideas/agent.md", title: "Agent", icon: "🤖"),
            makeEntry(path: "projects/pod0/ideas/agent/open-questions.md", title: "Open Questions"),
            makeEntry(path: "projects/pod0/ideas/other.md", title: "Other Idea"),
        ]

        // At root in Paths tab, global commands (e.g. "Open Settings") must NOT appear
        let globalCommands = makeSampleGlobalCommands()
        let globalTargets = Set(globalCommands.map(\.target))
        let rootPaths = LauncherRanker.rank(
            tab: .paths,
            input: LauncherRanker.resolveInput("open"),
            entries: entries,
            globalCommands: globalCommands
        )
        XCTAssertFalse(rootPaths.contains(where: { item in item.target.map(globalTargets.contains) == true }))
        XCTAssertTrue(rootPaths.contains(where: { $0.notePath == "projects/pod0/ideas/agent/open-questions.md" }))

        // Drill into Projects > Pod0 > Ideas > Agent via Tab
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))
        let visibleParents = LauncherRanker.visibleParentScopes(from: entries, includeHidden: false, pathCatalog: catalog)
        let agentSearch = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("Agent"), entries: entries, pathCatalog: catalog)
        let agentItem = agentSearch.first(where: { $0.notePath == "projects/pod0/ideas/agent.md" })!
        let transition = LauncherRanker.tabTransition(
            for: agentItem,
            currentScope: nil,
            isParameterizedCommand: false,
            visibleParentScopes: visibleParents,
            pathCatalog: catalog
        )
        XCTAssertEqual(transition, .enterSubtree(CanonicalLogicalPath("/projects/pod0/ideas/agent")))
        let scope = LauncherRanker.scope(
            for: CanonicalLogicalPath("/projects/pod0/ideas/agent"),
            entries: entries,
            pathCatalog: catalog
        )!
        XCTAssertEqual(scope.directoryPath, "projects/pod0/ideas/agent")
        XCTAssertEqual(scope.breadcrumbs.map(\.title), ["Projects", "Pod0", "Ideas", "Agent"])
        XCTAssertEqual(scope.breadcrumbs.map(\.icon), ["🛠️", "🎙️", "💡", "🤖"])

        let agentTarget = LauncherRanker.resolveTarget(forScope: CanonicalLogicalPath(scope.directoryPath), entries: entries)
        let actionTarget = CommandTarget.command(
            id: CommandID.newNote,
            boundArguments: [NewNoteCommandArgs.directory: .string("/projects/pod0/ideas/agent")]
        )
        let scopedCommands: [LauncherCommandDescriptor] = [
            LauncherCommandDescriptor(
                target: actionTarget,
                title: "Open Issue",
                category: .pinned,
                systemImage: "ant",
                keywords: ["issue", "open", "bug"],
                launcherTextParameterID: NewNoteCommandArgs.title,
                boundTarget: agentTarget
            ),
            LauncherCommandDescriptor(
                target: .command(id: CommandID.pageSettings, boundArguments: [PathActionCommandArgs.path: .string(CanonicalLogicalPath(scope.directoryPath).authoredPath)]),
                title: "Page Settings",
                category: .note,
                systemImage: "slider.horizontal.3",
                keywords: ["settings", "page", "open"],
                boundTarget: agentTarget,
                footerVerb: "open"
            ),
            LauncherCommandDescriptor(
                target: .command(id: CommandID.copyURI, boundArguments: [PathActionCommandArgs.path: .string(CanonicalLogicalPath(scope.directoryPath).authoredPath)]),
                title: "Copy URI",
                category: .clipboard,
                systemImage: "link",
                keywords: ["copy", "uri", "open"],
                boundTarget: agentTarget,
                footerVerb: "copy"
            ),
            LauncherCommandDescriptor(
                target: .command(id: CommandID.newView, boundArguments: [NewNoteCommandArgs.directory: .string(CanonicalLogicalPath(scope.directoryPath).authoredPath)]),
                title: "New View",
                category: .create,
                systemImage: "rectangle.grid.1x2",
                keywords: ["view", "create"],
                launcherTextParameterID: NewNoteCommandArgs.title,
                boundTarget: agentTarget,
                footerVerb: "create"
            ),
        ]

        // Typing "open" inside Projects > Pod0 > Ideas > Agent > returns:
        // 1. Matching child path ("Open Questions")
        // 2. Matching path commands ("Page Settings", "Copy URI")
        // 3. Matching pinned command ("Open Issue")
        // 4. New Note named "open"
        let scopedOpen = LauncherRanker.rank(
            tab: .paths,
            input: LauncherRanker.resolveInput("open"),
            entries: entries,
            scopedCommands: scopedCommands,
            scope: scope.logicalPath
        )

        XCTAssertTrue(scopedOpen.contains(where: { $0.notePath == "projects/pod0/ideas/agent/open-questions.md" }))
        XCTAssertTrue(scopedOpen.contains(where: { $0.commandDescriptor?.target == .command(id: CommandID.pageSettings, boundArguments: [PathActionCommandArgs.path: .string(CanonicalLogicalPath(scope.directoryPath).authoredPath)]) }))
        XCTAssertTrue(scopedOpen.contains(where: { $0.commandDescriptor?.target == .command(id: CommandID.copyURI, boundArguments: [PathActionCommandArgs.path: .string(CanonicalLogicalPath(scope.directoryPath).authoredPath)]) }))
        XCTAssertTrue(scopedOpen.contains(where: { $0.commandDescriptor?.target == actionTarget }))
        let expectedCreateTarget = CommandTarget.openPath(CanonicalLogicalPath("/projects/pod0/ideas/agent/open"))
        let createOpen = scopedOpen.first(where: { $0.target == expectedCreateTarget })
        XCTAssertNotNil(createOpen)
        XCTAssertEqual(createOpen?.footerVerb, "create")
        XCTAssertEqual(createOpen?.displayTitle, "open")
        XCTAssertEqual(createOpen?.breadcrumbs.map(\.title), ["Projects", "Pod0", "Ideas", "Agent"])
        XCTAssertFalse(createOpen?.footerTargetLabel.contains("/") ?? true)

        // Sibling outside scope is excluded
        XCTAssertFalse(scopedOpen.contains(where: { $0.notePath == "projects/pod0/ideas/other.md" }))

        // Relative breadcrumbs strip active scope prefix
        let openQuestionsItem = scopedOpen.first(where: { $0.notePath == "projects/pod0/ideas/agent/open-questions.md" })!
        XCTAssertEqual(LauncherRanker.relativeBreadcrumbs(for: openQuestionsItem, in: scope), [])

        // Popping scope walks back one level at a time
        let pop1 = scope.popped(tab: .paths, hasVisibleDescendants: true).scope
        XCTAssertEqual(pop1?.directoryPath, "projects/pod0/ideas")
        let pop2 = pop1?.popped(tab: .paths, hasVisibleDescendants: true).scope
        XCTAssertEqual(pop2?.directoryPath, "projects/pod0")
        let pop3 = pop2?.popped(tab: .paths, hasVisibleDescendants: true).scope
        XCTAssertEqual(pop3?.directoryPath, "projects")
        XCTAssertNil(pop3?.popped(tab: .paths, hasVisibleDescendants: true).scope)
    }

    // MARK: - Fuzzy Ranking & Path Formatting Regressions

    func testExactFilenameBeatsLongerPrefixAndTightFuzzySpanWins() {
        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let entries = [
            makeEntry(path: "archive/plan-draft.md", updatedAt: now),
            makeEntry(path: "projects/plan.md", updatedAt: now.addingTimeInterval(-5000)),
        ]
        let ranked = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("plan"), entries: entries)
        XCTAssertEqual(ranked.first?.notePath, "projects/plan.md")

        let spanEntries = [
            makeEntry(path: "archive/PxxLxxNx.md", updatedAt: now),
            makeEntry(path: "projects/PLxN.md", updatedAt: now.addingTimeInterval(-5000)),
        ]
        let spanRanked = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("pln"), entries: spanEntries)
        XCTAssertEqual(spanRanked.first?.notePath, "projects/PLxN.md")
    }

    func testFolderWithReadmeIsNotDuplicatedAndFolderLeafPrefixBeatsChildNote() {
        let readmeEntries = [
            makeEntry(path: "projects.md", title: "Projects"),
            makeEntry(path: "projects/spiti.md", title: "Spiti+", icon: "icon.png"),
        ]
        let spitiRanked = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("spiti"), entries: readmeEntries)
        XCTAssertFalse(spitiRanked.contains(where: \.isFolder))
        XCTAssertEqual(spitiRanked.first?.notePath, "projects/spiti.md")

        let readmeQuery = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("readme"), entries: readmeEntries)
        XCTAssertTrue(readmeQuery.compactMap(\.notePath).isEmpty)

        let folderEntries = [
            makeEntry(path: "Archive/Former Contacts/_a.md", title: "_a"),
            makeEntry(path: "Archive/Former Contacts/n.md", title: "n"),
        ]
        let formerRanked = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("former"), entries: folderEntries)
        XCTAssertEqual(formerRanked.first?.isFolder, true)
        XCTAssertEqual(formerRanked.first?.displayTitle, "Former Contacts")
    }

    func testSelectionWrapAndResolve() {
        let entries = [
            makeEntry(path: "a.md"),
            makeEntry(path: "b.md"),
            makeEntry(path: "c.md"),
        ]
        let items = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput(""), entries: entries)
        let ids = items.map(\.id)

        XCTAssertEqual(LauncherSelection.resolve(currentID: ids[2], in: items), ids[2])
        XCTAssertEqual(LauncherSelection.resolve(currentID: .note("missing"), in: items), ids[0])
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

        let uri = CommandPalettePathFormatter.uri(for: rawPath, workspaceName: "Personal")
        XCTAssertEqual(uri, "spiti://personal/projects/spiti/ideas/launcher")
        let parsed = uri.flatMap(URL.init(string:)).flatMap { SpitiNoteDeepLink(url: $0) }
        XCTAssertTrue(parsed?.matches(workspaceName: "Personal") == true)
        XCTAssertEqual(parsed?.path, "/projects/spiti/ideas/launcher")

        XCTAssertEqual(
            CommandPalettePathFormatter.uri(for: "home.md", workspaceName: "Family"),
            "spiti://family/home"
        )
        XCTAssertEqual(
            CommandPalettePathFormatter.uri(for: rawPath, workspaceName: nil),
            "spiti://local/projects/spiti/ideas/launcher"
        )
    }

    // MARK: - Key Commands (Esc, Cmd+1..4, Option+P) & Hotkey Defaults

    @MainActor
    func testKeyCommandTextFieldHandlesEscapeTabShortcutsAndOptionPin() {
        var cancelCount = 0
        var pinCount = 0
        var selectedTabs: [LauncherTab] = []
        var query = ""

        var isFocused = true
        let textField = QuickOpenTextField(
            text: Binding(get: { query }, set: { query = $0 }),
            placeholder: "Search…",
            isFocused: Binding(get: { isFocused }, set: { isFocused = $0 }),
            onMoveUp: {},
            onMoveDown: {},
            onSubmit: {},
            onLauncherCommand: { id in
                if id == CommandID.launcherTogglePin { pinCount += 1 }
            },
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
        if let pinCmd, let action = pinCmd.action {
            uiTextField.perform(action, with: pinCmd)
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
        let expectedRecord = HotkeyBinding(key: .character("k"), modifiers: [.command, .shift])

        let launcherDef = CommandRegistry.definition(for: .command(id: CommandID.launcher))
        let pinDef = CommandRegistry.definition(for: .command(id: CommandID.launcherTogglePin))
        let recordDef = CommandRegistry.definition(for: .command(id: CommandID.launcherRecordHotkey))

        XCTAssertEqual(launcherDef?.scope, .global)
        XCTAssertEqual(launcherDef?.isMacOnly, false)

        XCTAssertEqual(pinDef?.scope, .launcher)
        XCTAssertEqual(pinDef?.isMacOnly, false)

        XCTAssertEqual(recordDef?.scope, .launcher)
        XCTAssertEqual(recordDef?.isMacOnly, false)

        for isMac in [true, false] {
            let store = KeymapStore(defaults: defaults, isMac: isMac)
            XCTAssertEqual(store.binding(forCommandID: CommandID.launcher), expectedLauncher)
            XCTAssertNil(store.conflict(for: expectedLauncher, assigningTo: .command(id: CommandID.launcher)))
            XCTAssertEqual(store.binding(forCommandID: CommandID.launcherTogglePin), expectedPin)
            XCTAssertNil(store.conflict(for: expectedPin, assigningTo: .command(id: CommandID.launcherTogglePin)))
            XCTAssertEqual(store.binding(forCommandID: CommandID.launcherRecordHotkey), expectedRecord)
            XCTAssertNil(store.conflict(for: expectedRecord, assigningTo: .command(id: CommandID.launcherRecordHotkey)))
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
        let created = try store.createNote(atLogicalPath: "/projects/Kitchen-Plan", content: "# Kitchen Plan\n")
        XCTAssertEqual(created, "/projects/Kitchen-Plan")
        XCTAssertTrue(store.exists("projects/Kitchen-Plan.md"))
        XCTAssertTrue(store.text(for: "projects/Kitchen-Plan.md").contains("# Kitchen Plan"))
    }

    // MARK: - Interrogate Regression Tests

    func testSwitchingTabClearsScopeForPinnedAndRecentOnly() {
        let scope = LauncherScope(
            logicalPath: CanonicalLogicalPath("/Projects/Pod0"),
            directoryPath: "Projects/Pod0",
            breadcrumbs: [
                QuickOpenBreadcrumb(logicalPath: CanonicalLogicalPath("/Projects"), directoryPath: "Projects", title: "Projects", icon: "🛠"),
                QuickOpenBreadcrumb(logicalPath: CanonicalLogicalPath("/Projects/Pod0"), directoryPath: "Projects/Pod0", title: "Pod0", icon: "🟣"),
            ]
        )

        XCTAssertNil(LauncherScope.resolvedState(forSwitchingTo: .pinned, currentTab: .paths, currentScope: scope, hasVisibleDescendants: true).scope)
        XCTAssertNil(LauncherScope.resolvedState(forSwitchingTo: .recent, currentTab: .paths, currentScope: scope, hasVisibleDescendants: true).scope)
        XCTAssertEqual(LauncherScope.resolvedState(forSwitchingTo: .commands, currentTab: .paths, currentScope: scope, hasVisibleDescendants: true).scope, scope)
        XCTAssertEqual(LauncherScope.resolvedState(forSwitchingTo: .paths, currentTab: .paths, currentScope: scope, hasVisibleDescendants: true).scope, scope)
    }

    func testCanonicalDirectoryPathPreservesMixedCasingForPinnedAndMRUKeys() {
        let entries = [
            makeEntry(path: "Projects/Pod0.md", title: "Pod0", icon: "🟣"),
            makeEntry(path: "Projects/Pod0/Ideas/Agent.md", title: "Agent", icon: "🤖"),
            makeEntry(path: "Archive/Former Contacts/n.md", title: "n"),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))

        XCTAssertEqual(
            catalog.storageDirectory(for: CanonicalLogicalPath("projects/pod0")),
            "Projects/Pod0"
        )
        XCTAssertEqual(
            catalog.storageDirectory(for: CanonicalLogicalPath("/projects/pod0/ideas/agent")),
            "Projects/Pod0/Ideas/Agent"
        )
        XCTAssertEqual(
            catalog.storageDirectory(for: CanonicalLogicalPath("archive/former contacts")),
            "Archive/Former Contacts"
        )
        XCTAssertEqual(
            catalog.storageDirectory(for: CanonicalLogicalPath("/")),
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
        var isFocused = true
        let textField = QuickOpenTextField(
            text: Binding(get: { query }, set: { query = $0 }),
            placeholder: "Search…",
            isFocused: Binding(get: { isFocused }, set: { isFocused = $0 }),
            onMoveUp: {},
            onMoveDown: {},
            onSubmit: {},
            onLauncherCommand: { id in
                if id == CommandID.launcherTogglePin { pinCount += 1 }
            },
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
            target: .globalCommand("view-open.projects/board.md"),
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
            input: LauncherRanker.resolveInput("> board"),
            entries: entries,
            globalCommands: commands
        )
        XCTAssertTrue(results.allSatisfy(\.isCommand))
        XCTAssertEqual(results.first?.commandDescriptor?.target, .globalCommand("view-open.projects/board.md"))
    }

    func testFolderBreadcrumbsExcludeOwnFolderName() {
        let entries = [
            makeEntry(path: "Archive.md", title: "Archive"),
            makeEntry(path: "Archive/Former Contacts/_a.md", title: "_a"),
            makeEntry(path: "Archive/Former Contacts/n.md", title: "n"),
            makeEntry(path: "LooseFolder/item.md", title: "Item"),
        ]

        // Search result folder breadcrumbs should only contain parent ("Archive"), not "Former Contacts"
        let searchRanked = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("former"), entries: entries)
        let folderResult = searchRanked.first(where: \.isFolder)
        XCTAssertEqual(folderResult?.displayTitle, "Former Contacts")
        XCTAssertEqual(folderResult?.breadcrumbs.map(\.title), ["Archive"])

        // Top-level folder without parent has empty breadcrumbs
        let topFolderRanked = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("loose"), entries: entries)
        let topFolder = topFolderRanked.first(where: \.isFolder)
        XCTAssertEqual(topFolder?.displayTitle, "LooseFolder")
        XCTAssertEqual(topFolder?.breadcrumbs, [])

        // Pinned folder resolved via resolveKey also excludes own folder name
        let pinnedRanked = LauncherRanker.rank(
            tab: .pinned,
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            pinnedTargets: [.openPath(CanonicalLogicalPath("/Archive/Former Contacts"))]
        )
        XCTAssertEqual(pinnedRanked.first?.displayTitle, "Former Contacts")
        XCTAssertEqual(pinnedRanked.first?.breadcrumbs.map(\.title), ["Archive"])
    }

    func testUnpinningFolderThatLaterGainedReadmeRemovesFolderPinKey() throws {
        let suiteName = "spiti.launcherFolderReadmePin.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let pinStore = LauncherPinStore(namespace: "test-folder-readme", defaults: defaults)
        let folderTarget = CommandTarget.openPath(CanonicalLogicalPath("/Projects/Pod0"))
        pinStore.togglePin(folderTarget)
        XCTAssertTrue(pinStore.isPinned(folderTarget))

        // Folder later gains a home.md owning note — canonical logical path `/projects/pod0` stays identical!
        let entries = [
            makeEntry(path: "Projects.md", title: "Projects", icon: "🛠"),
            makeEntry(path: "Projects/Pod0.md", title: "Pod0", icon: "🟣"),
            makeEntry(path: "Projects/Pod0/notes.md", title: "Notes"),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))

        let pinnedBefore = LauncherRanker.rank(
            tab: .pinned,
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            pinnedTargets: pinStore.pinnedTargets(),
            pathCatalog: catalog
        )
        XCTAssertEqual(pinnedBefore.count, 1)
        XCTAssertEqual(pinnedBefore.first?.notePath, "Projects/Pod0.md")
        XCTAssertEqual(pinnedBefore.first?.isLauncherPinned, true)
        XCTAssertTrue(
            LauncherRanker.isPinnedNote(
                path: "Projects/Pod0.md",
                in: pinStore.pinnedTargetSet(),
                pathCatalog: catalog
            )
        )

        // Toggling pin on the resolved note item removes the canonical logical path target directly (no aliasKeys needed)
        let noteTarget = try XCTUnwrap(pinnedBefore[0].target)
        let didPin = pinStore.togglePin(noteTarget)
        XCTAssertFalse(didPin)
        XCTAssertFalse(pinStore.isPinned(folderTarget))
        XCTAssertTrue(pinStore.pinnedTargets().isEmpty)

        let pinnedAfter = LauncherRanker.rank(
            tab: .pinned,
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            pinnedTargets: pinStore.pinnedTargets(),
            pathCatalog: catalog
        )
        XCTAssertTrue(pinnedAfter.isEmpty)
    }

    func testViewOpenCommandUsesPathTargetAndAvoidsRecentDuplication() {
        let suiteName = "spiti.launcherViewDedup.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let historyStore = LauncherHistoryStore(namespace: "test-view-dedup", defaults: defaults)
        let viewPath = "views/todos.md"
        let entries = [
            makeEntry(path: viewPath, title: "Todos"),
            makeEntry(path: "notes/other.md", title: "Other"),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))
        let viewTarget = LauncherRanker.pathTarget(forStoragePath: viewPath, pathCatalog: catalog)
        let viewCommand = LauncherCommandDescriptor(
            target: viewTarget,
            title: "Open Todos",
            category: .views,
            systemImage: "checklist",
            keywords: ["view", "Todos", "todos"],
            footerVerb: "open"
        )
        let globalWithViews = makeSampleGlobalCommands() + [viewCommand]

        // Running "Open Todos" records via its canonical .path target (same as opening the note directly).
        let t1 = Date(timeIntervalSince1970: 1_700_020_000)
        historyStore.recordUse(target: viewCommand.target, at: t1)
        XCTAssertEqual(historyStore.allEntries()[viewTarget]?.useCount, 1)

        // Recent tab shows exactly one row for Todos (the note row), never a duplicate "Open Todos" command row.
        let recent = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            history: historyStore.allEntries(),
            globalCommands: LauncherRanker.nonViewCommands(from: globalWithViews),
            pathCatalog: catalog
        )
        let todosRows = recent.filter { $0.notePath == viewPath || $0.commandDescriptor?.target == viewCommand.target }
        XCTAssertEqual(todosRows.count, 1)
        XCTAssertEqual(todosRows.first?.notePath, viewPath)
    }

    func testSingleCommandListFilteringExcludesViewOpenCommandsWhenPathsAreVisible() {
        let viewCommand = LauncherCommandDescriptor(
            target: .openPath(CanonicalLogicalPath("/views/board")),
            title: "Open Board",
            category: .views,
            systemImage: "rectangle.grid.1x2"
        )
        let globalWithViews = makeSampleGlobalCommands() + [viewCommand]
        let withoutViews = LauncherRanker.nonViewCommands(from: globalWithViews)

        XCTAssertEqual(withoutViews.count, globalWithViews.count - 1)
        XCTAssertFalse(withoutViews.contains(where: { $0.target == viewCommand.target }))
        XCTAssertTrue(globalWithViews.contains(where: { $0.target == viewCommand.target }))
    }

    @MainActor
    func testShowHiddenPathsReactivityControlsLauncherVisibility() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-hidden-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try WorkspaceStore(rootDirectory: tempDir)
        store.edit("visible.md", text: "# Visible\n")
        store.edit("secret/plan.md", text: "# Secret Plan\n")
        try store.reload()

        let secretTarget = SettingsPathTarget(scopePath: "/secret", isDirectory: true, displayTitle: "secret")
        let updates = LayeredSettingsResolver.updatedSharedDirectoryNodesForHidden(
            true,
            target: secretTarget,
            shared: store.sharedPathSettings
        )
        XCTAssertFalse(updates.isEmpty)
        for update in updates {
            try PathSettingsBridge.save(
                path: update.directoryPath,
                node: update.node,
                to: store.notes
            )
        }
        try store.reload()

        XCTAssertFalse(store.showHiddenPaths)
        let hiddenOff = LauncherRanker.rank(
            tab: .paths,
            input: LauncherRanker.resolveInput("secret"),
            entries: store.index.entries,
            includeHidden: store.showHiddenPaths,
            isHiddenFolder: { store.isHidden(in: $0) },
            pathCatalog: store.index.pathCatalog
        )
        XCTAssertFalse(hiddenOff.contains(where: { $0.notePath == "secret/plan.md" }))

        store.toggleShowHiddenPaths()
        XCTAssertTrue(store.showHiddenPaths)
        let hiddenOn = LauncherRanker.rank(
            tab: .paths,
            input: LauncherRanker.resolveInput("secret"),
            entries: store.index.entries,
            includeHidden: store.showHiddenPaths,
            isHiddenFolder: { store.isHidden(in: $0) },
            pathCatalog: store.index.pathCatalog
        )
        XCTAssertTrue(hiddenOn.contains(where: { $0.notePath == "secret/plan.md" }))
    }

    func testCanonicallyEquivalentTemplatePathsHaveOneLauncherIdentity() {
        let composed = CommandTarget.command(
            id: CommandID.newNote,
            boundArguments: [NewNoteCommandArgs.template: .string(CanonicalLogicalPath("/caf\u{e9}").rawValue)]
        )
        let decomposed = CommandTarget.command(
            id: CommandID.newNote,
            boundArguments: [NewNoteCommandArgs.template: .string(CanonicalLogicalPath("/cafe\u{301}").rawValue)]
        )
        XCTAssertEqual(composed, decomposed)
        XCTAssertEqual(composed.storageID, decomposed.storageID)
    }

    @MainActor
    func testInlineCaptureMountsCaptureResponderViewAndRestoresUITextFieldFocus() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-capture-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try WorkspaceStore(rootDirectory: tempDir)
        store.edit("projects/spiti.md", text: "# Spiti+\n")
        try store.reload()

        var state = LauncherPresentationState(
            tab: .paths,
            pathScope: CanonicalLogicalPath("/projects/spiti"),
            query: "hello",
            querySelection: .end,
            selectionToken: UUID(),
            commandSession: nil
        )
        let binding = Binding(get: { state }, set: { state = $0 })

        let host = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: binding,
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in nil },
                onDispatch: { _ in .dismissed },
                onDismiss: {}
            )
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findView<T: UIView>(ofType type: T.Type, in root: UIView) -> T? {
            if let match = root as? T { return match }
            for sub in root.subviews {
                if let found = findView(ofType: type, in: sub) { return found }
            }
            return nil
        }

        let textField = findView(ofType: QuickOpenTextField.KeyCommandTextField.self, in: host.view)
        XCTAssertNotNil(textField, "LauncherView must mount native UITextField (KeyCommandTextField)")
        XCTAssertEqual(textField?.text, "hello")

        // Verify CaptureResponderView mounts cleanly and registers Escape priority command
        var cancelled = false
        let captureHost = UIHostingController(
            rootView: HotkeyCaptureView(
                isActive: true,
                onCapture: { result in
                    if result == .cancel { cancelled = true }
                },
                onResign: {}
            )
        )
        window.rootViewController = captureHost
        captureHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let responder = findView(ofType: HotkeyCaptureView.CaptureResponderView.self, in: captureHost.view)
        XCTAssertNotNil(responder, "HotkeyCaptureView must mount CaptureResponderView")
        XCTAssertTrue(responder?.keyCommands?.contains(where: { $0.input == UIKeyCommand.inputEscape && $0.wantsPriorityOverSystemBehavior }) == true)
        _ = cancelled
    }

    func testLauncherPresentationStateReentrancyAndLockedCommandPrompt() {
        var presentation = LauncherPresentationState(tab: .recent, pathScope: nil, query: "", querySelection: .end)
        let firstToken = presentation.selectionToken

        // Re-entrant launcher.open mutation replaces state and rotates selectionToken
        presentation = LauncherPresentationState(
            tab: .paths,
            pathScope: CanonicalLogicalPath("/projects/spiti"),
            query: "hello",
            querySelection: .end,
            selectionToken: UUID(),
            commandSession: nil
        )
        XCTAssertNotEqual(presentation.selectionToken, firstToken)
        XCTAssertEqual(presentation.tab, .paths)
        XCTAssertEqual(presentation.pathScope?.rawValue, "/projects/spiti")
        XCTAssertEqual(presentation.query, "hello")

        // Parameterized plugin command uses .selectAll and LauncherCommandSession
        let session = LauncherCommandSession(
            commandID: CommandID.plugin(pluginID: "mosaico", commandID: "mount"),
            title: "Mosaico: Mount Mosaico View",
            parameterSummary: "Mount Mosaico View at {path}",
            parameters: [CommandParameter(id: "path", placeholder: "mosaico", kind: .path)],
            mode: .parameterValue(parameterID: "path", executeWhenReady: true)
        )
        presentation = LauncherPresentationState(
            tab: .paths,
            pathScope: CanonicalLogicalPath("/projects/spiti"),
            query: "mosaico",
            querySelection: .selectAll,
            selectionToken: UUID(),
            commandSession: session
        )
        XCTAssertEqual(presentation.querySelection, .selectAll)
        XCTAssertNil(presentation.commandSession?.reusableTarget)
    }

    func testCanonicalParameterizedCommandIdentityCollapsesEmptyArgsAndSortsKeys() {
        let empty = CommandTarget.command(id: "plugin.mosaico.send-action", boundArguments: [:])
        XCTAssertEqual(empty, .command(id: "plugin.mosaico.send-action"))

        let a = CommandTarget.command(
            id: "plugin.mosaico.send-action",
            boundArguments: ["agent": .string("pi-dev"), "action": .string("reflect")]
        )
        let b = CommandTarget.command(
            id: "plugin.mosaico.send-action",
            boundArguments: ["action": .string("reflect"), "agent": .string("pi-dev")]
        )
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.storageID, b.storageID)

        // Saving strips reuse == .perInvocation parameters instead of writing a sentinel.
        let session = LauncherCommandSession(
            commandID: "plugin.mosaico.send-action",
            title: "Mosaico: Send Action to Agent",
            parameterSummary: "Send {action} to {agent}",
            parameters: [
                CommandParameter(id: "action", placeholder: "action", kind: .entity),
                CommandParameter(id: "agent", placeholder: "agent", kind: .entity),
            ],
            pluginDynamicGroups: [
                DynamicParameterGroup(parentParameterID: "action", parameters: [
                    CommandParameter(id: "ask_0", placeholder: "What do you want?", kind: .text, reuse: .perInvocation),
                ])
            ],
            boundArguments: ["action": .string("check"), "agent": .string("pi-dev"), "ask_0": .string("is this true?")],
            snapshot: .init(logicalPath: "/projects/locks")
        )
        XCTAssertNil(session.reusableTarget)
        XCTAssertEqual(session.toPipelineSteps().first?.arguments["ask_0"], .literal(.string("is this true?")))
        XCTAssertEqual(session.makeSavedPipeline().steps.first?.arguments, [
            "action": .literal(.string("check")),
            "agent": .literal(.string("pi-dev")),
        ])
    }

    @MainActor
    func testCommandCompletionDismissesOnlyItsOriginalPresentation() throws {
        let launcher = LauncherSessionController(active: LauncherPresentationState(tab: .commands))
        let completeOldCommand = try XCTUnwrap(launcher.completionDismissal())
        launcher.open(LauncherPresentationState(tab: .commands))

        completeOldCommand()
        XCTAssertTrue(launcher.isOpen)

        let completeCurrentCommand = try XCTUnwrap(launcher.completionDismissal())
        completeCurrentCommand()
        XCTAssertFalse(launcher.isOpen)
    }

    @MainActor
    func testLauncherSessionControllerDismissalFreezesSnapshotAndIgnoresLateBindingWrites() {
        let session = LauncherSessionController()
        XCTAssertFalse(session.isOpen)
        XCTAssertEqual(session.presentation, LauncherSessionController.dismissedFallback)

        // Repeated reads while closed must not synthesize fresh selectionTokens
        XCTAssertEqual(session.presentation.selectionToken, session.presentation.selectionToken)

        // Opening records presentation and flips isOpen
        let opened = LauncherPresentationState(
            tab: .commands,
            pathScope: nil,
            query: "sync",
            querySelection: .end
        )
        session.open(opened)
        XCTAssertTrue(session.isOpen)
        XCTAssertEqual(session.presentation, opened)

        // Mutating while open updates presentation
        var edited = opened
        edited.query = "settings"
        session.presentation = edited
        XCTAssertTrue(session.isOpen)
        XCTAssertEqual(session.presentation, edited)

        // Dismissing closes the session while freezing presentation at the last active snapshot
        session.dismiss()
        XCTAssertFalse(session.isOpen)
        XCTAssertEqual(session.presentation, edited)
        XCTAssertEqual(session.presentation.selectionToken, edited.selectionToken)

        // Late binding writes during sheet dismissal (e.g. TabView layout switching to .pinned)
        // must NOT resurrect the dismissed sheet or alter the frozen snapshot
        var lateTabWrite = edited
        lateTabWrite.tab = .pinned
        session.presentation = lateTabWrite
        XCTAssertFalse(session.isOpen, "Late binding write while dismissing must never reopen the launcher sheet")
        XCTAssertEqual(session.presentation, edited)

        // Explicitly opening again starts a fresh active session
        let reopened = LauncherPresentationState(tab: .recent, pathScope: nil, query: "")
        session.open(reopened)
        XCTAssertTrue(session.isOpen)
        XCTAssertEqual(session.presentation, reopened)
    }

    @MainActor
    func testCompactLauncherSheetDismissalClearsFocusAndIgnoresLateTabSwitch() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-compact-dismiss-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let controller = LauncherSessionController()
        controller.open(LauncherPresentationState(
            tab: .commands,
            pathScope: nil,
            query: "",
            commandSession: LauncherCommandSession(
                commandID: CommandID.openURI,
                title: "Open",
                parameters: BuiltInExecutableCommands.openURI.parameters,
                boundArguments: ["uri": .string("https://google.com")]
            )
        ))
        XCTAssertTrue(controller.isOpen)

        // Mount compact LauncherView inside a UIWindow and simulate tapping Cancel / sheet swipe-down dismissal.
        let binding = Binding(
            get: { controller.presentation },
            set: { controller.presentation = $0 }
        )
        let host = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                isPresented: controller.isOpen,
                presentation: binding,
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in nil },
                onDispatch: { _ in .dismissed },
                onDismiss: { controller.dismiss() }
            )
            .environment(\.horizontalSizeClass, .compact)
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        // Dismiss via controller (matching swipe-down or Cancel) and update isPresented to false.
        controller.dismiss()
        XCTAssertFalse(controller.isOpen)

        // Late TabView write during keyboard hide / sheet animation must not reopen or mutate presentation.
        var late = controller.presentation
        late.tab = .pinned
        late.commandSession = nil
        controller.presentation = late
        XCTAssertFalse(controller.isOpen)
        XCTAssertEqual(controller.presentation.tab, .commands)
        XCTAssertNotNil(controller.presentation.commandSession)
    }

    // MARK: - Omnibox URL Classification & Ranking

    func testOmniboxClassifiesExplicitURLsAndUnambiguousBareHosts() {
        let cases: [(String, String, Bool)] = [
            ("https://example.com/path?a=1", "https://example.com/path?a=1", false),
            ("  http://localhost:3000/status  ", "http://localhost:3000/status", false),
            ("example.com/docs", "https://example.com/docs", true),
            ("example.com:8080", "https://example.com:8080", true),
            ("localhost:8080", "http://localhost:8080", true),
            ("devbox:8080/status", "https://devbox:8080/status", true),
            ("127.0.0.1:9000", "http://127.0.0.1:9000", true),
            ("https://workout.md", "https://workout.md", false),
            ("tel:5551234", "tel:5551234", false),
            ("tts29://transport-first", "tts29://transport-first", false),
        ]
        for (input, address, bare) in cases {
            let target = LauncherRanker.resolveInput(input).urlTarget
            XCTAssertEqual(target?.url.absoluteString, address, input)
            XCTAssertEqual(target?.isInferred, bare, input)
        }
        for query in [
            "workout.md", "home.md", "plan.md", "v1.0", "1.2", "justaword", "hello world", "./plan.md",
            "Layout: New Layout…", "Budget: 2027",
        ] {
            XCTAssertNil(LauncherRanker.classifyURL(query), query)
        }
        XCTAssertEqual(LauncherRanker.resolveInput("javascript: alert(1)").mode, .invalidURL)
    }

    func testOmniboxRanksExplicitURLsFirstAndPreservesLocalNotePrecedenceForBareHosts() {
        let entries = [
            makeEntry(path: "projects/workout.md.md", title: "Workout"),
            makeEntry(path: "notes/apple.md", title: "apple.com notes"),
        ]
        let address = "https://example.com/path"
        let expectedOpenTarget = CommandTarget.openURI(address)
        let expectedExternalTarget = CommandTarget.openURI(
            address,
            extraArguments: [CommandParameterID.disposition: .string(Disposition.externalApp.wireValue)]
        )
        let expectedCopyTarget = CommandTarget.command(
            id: CommandID.clipboardCopy,
            boundArguments: [ClipboardCopyArgs.text: .string(address)]
        )
        for tab in LauncherTab.allCases {
            let items = LauncherRanker.rank(tab: tab, input: LauncherRanker.resolveInput(address), entries: entries)
            XCTAssertEqual(items.compactMap(\.target), [expectedOpenTarget, expectedExternalTarget, expectedCopyTarget])
            XCTAssertEqual(items.first?.displayTitle, "Open in Spiti+ Browser")
            XCTAssertFalse(items.contains(where: { $0.target?.openLogicalPath != nil }))
        }

        let forcedCommandMode = LauncherRanker.rank(tab: .recent, input: LauncherRanker.resolveInput(">https://example.com"), entries: entries)
        XCTAssertFalse(forcedCommandMode.contains(where: { $0.target?.canonicalCommandID == CommandID.openURI }))

        let bareUnmatched = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("example.com/guide"), entries: entries)
        XCTAssertEqual(bareUnmatched.first?.target, CommandTarget.openURI("https://example.com/guide"))

        let bareMatched = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("apple.com"), entries: entries)
        XCTAssertEqual(bareMatched.first?.notePath, "notes/apple.md")
        XCTAssertTrue(bareMatched.contains(where: { $0.target == CommandTarget.openURI("https://apple.com") }))
        let limited = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("apple.com"), entries: entries, limit: 1)
        XCTAssertEqual(limited.first?.notePath, "notes/apple.md")

        let manyMatches = entries + (1...55).map {
            makeEntry(path: "notes/guide-\($0).md", title: "apple.com guide \($0)")
        }
        let full = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("apple.com"), entries: manyMatches)
        XCTAssertEqual(full.first?.notePath, "notes/apple.md")
        XCTAssertEqual(
            full.first(where: { $0.target?.canonicalCommandID == CommandID.openURI && $0.target?.openLogicalPath == nil })?.target,
            CommandTarget.openURI("https://apple.com")
        )

        let workoutItems = LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput("workout.md"), entries: entries)
        XCTAssertEqual(workoutItems.first?.notePath, "projects/workout.md.md")
        XCTAssertFalse(workoutItems.contains(where: { $0.target?.canonicalCommandID == CommandID.openURI && $0.target?.openLogicalPath == nil }))
    }

    func testOmniboxProjectsPluginAndSystemActionsAndSuppressesInvalidURLs() throws {
        let externalItems = LauncherRanker.rank(tab: .recent, input: LauncherRanker.resolveInput("tel:5551234"), entries: [])
        XCTAssertEqual(
            externalItems.compactMap(\.target),
            [
                CommandTarget.openURI("tel:5551234"),
                CommandTarget.command(id: CommandID.clipboardCopy, boundArguments: [ClipboardCopyArgs.text: .string("tel:5551234")]),
            ]
        )
        XCTAssertEqual(externalItems.first?.displayTitle, "Open with System")

        let paneDesc = PaneDescriptor(kind: "test.item", title: "Item", systemImage: "link", payloadJSON: "{}")
        let paneCaps = OpenTargetCapabilities.allPaneTargets(default: .newTab)
        let input = LauncherRanker.resolveInput("test://update") { address, inferred in
            WorkspaceNavigator.resolveURL(address, inferring: inferred) { _ in
                .pane(descriptor: paneDesc, actionTitle: "Open Item Tab", capabilities: paneCaps)
            }
        }
        let pluginItems = LauncherRanker.rank(tab: .recent, input: input, entries: [])
        XCTAssertEqual(
            pluginItems.compactMap(\.target),
            [
                CommandTarget.openURI("test://update"),
                CommandTarget.openURI("test://update", extraArguments: [CommandParameterID.disposition: .string(Disposition.externalApp.wireValue)]),
                CommandTarget.command(id: CommandID.clipboardCopy, boundArguments: [ClipboardCopyArgs.text: .string("test://update")]),
            ]
        )
        XCTAssertEqual(pluginItems.first?.displayTitle, "Open Item Tab")

        let updatedDesc = PaneDescriptor(kind: "test.item", title: "Resolved title", systemImage: "link", payloadJSON: "{}")
        let updated = LauncherRanker.resolveInput("test://update") { address, inferred in
            WorkspaceNavigator.resolveURL(address, inferring: inferred) { _ in
                .pane(descriptor: updatedDesc, actionTitle: "Open Item Tab", capabilities: paneCaps)
            }
        }
        let updatedTarget = try XCTUnwrap(updated.urlTarget)
        let initialItem = try XCTUnwrap(pluginItems.first)
        let updatedItem = try XCTUnwrap(LauncherRanker.urlActionItems(for: updatedTarget).first)
        XCTAssertEqual(initialItem.id, updatedItem.id)

        let claimed = LauncherRanker.resolveInput("test:8080") { address, inferred in
            WorkspaceNavigator.resolveURL(address, inferring: inferred) { _ in .invalid }
        }
        XCTAssertEqual(claimed.mode, .invalidURL)
        let system = LauncherRanker.resolveInput("test:8080") { address, inferred in
            WorkspaceNavigator.resolveURL(address, inferring: inferred) { _ in .system }
        }
        XCTAssertEqual(system.urlTarget?.url.absoluteString, "test:8080")
        XCTAssertEqual(system.urlTarget?.destination, .system)

        for input in ["https://", "file:///somewhere", "javascript:alert(1)", "data:text/html,test", "example://a b"] {
            XCTAssertTrue(LauncherRanker.rank(tab: .paths, input: LauncherRanker.resolveInput(input), entries: []).isEmpty, input)
        }
    }

    @MainActor
    func testOmnibarURLActionRowsMountNativeCollectionViewCells() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceStore(rootDirectory: directory)
        let presentation = LauncherPresentationState(
            tab: .paths,
            pathScope: nil,
            query: "https://example.com/path",
            querySelection: .end,
            selectionToken: UUID()
        )
        let host = UIHostingController(rootView: LauncherView(
            store: store,
            pinStore: store.launcherPins,
            historyStore: store.launcherHistory,
            activeFolder: nil,
            presentation: .constant(presentation),
            globalCommandsProvider: { [] },
            scopedCommandsProvider: { _ in [] },
            resolveCommandForTarget: { _ in nil },
            onDispatch: { _ in
                XCTFail("Displaying URL actions must not dispatch")
                return .dismissed
            },
            onDismiss: {}
        ))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func collections(in view: UIView) -> [UICollectionView] {
            if let collection = view as? UICollectionView {
                return [collection] + view.subviews.flatMap(collections)
            }
            return view.subviews.flatMap(collections)
        }

        let deadline = Date().addingTimeInterval(2)
        var actionList: UICollectionView?
        repeat {
            host.view.layoutIfNeeded()
            actionList = collections(in: host.view).first { collection in
                collection.visibleCells.count == 3 &&
                    (0..<collection.numberOfSections).reduce(0) { $0 + collection.numberOfItems(inSection: $1) } == 3
            }
            if actionList == nil {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        } while actionList == nil && Date() < deadline

        let collection = try XCTUnwrap(actionList, "Open, Open Externally and Copy Link must occupy native list cells.")
        XCTAssertEqual(collection.indexPathsForVisibleItems.count, 3)
    }

    // MARK: - Layer 1 Primitive Performance Benchmarks

    private static var benchmarkBuildLabel: String {
        if let explicit = ProcessInfo.processInfo.environment["SPITI_PERF_BUILD_CONFIG"], !explicit.isEmpty {
            return explicit
        }
        #if DEBUG
        return "Debug"
        #else
        return "Release"
        #endif
    }

    private func makeSyntheticLauncherCorpus(count: Int) -> [WorkspaceEntrySummary] {
        let projects = ["spiti", "mosaico", "pod0", "fava", "digdig", "tts29", "workout-md", "infrastructure", "opensidian", "kalymnos"]
        let categories = ["editor", "performance", "search", "plugins", "sync", "ui", "architecture", "cli", "platforms", "workflow"]
        let topics = [
            "typing-latency", "omnibar-ranking", "fuzzy-matcher", "kanban-views", "inline-notes",
            "split-panes", "device-linking", "search-index", "command-palette", "property-filters",
            "sidebar-tree", "attachment-sync", "pad-annotations", "quick-actions", "work-board",
            "deep-links", "hotkeys-keymap", "archive-items", "hidden-paths", "presence-bridge",
        ]
        let baseTime: TimeInterval = 1_760_000_000
        var entries: [WorkspaceEntrySummary] = []
        entries.reserveCapacity(count)

        for i in 0..<count {
            let proj = projects[i % projects.count]
            let cat = categories[(i / projects.count) % categories.count]
            let topic = topics[(i / (projects.count * categories.count)) % topics.count]
            let bucket = i % 10
            let path: String
            let title: String
            switch bucket {
            case 0:
                path = "projects/\(proj)/work/\(cat)/\(topic)-\(i)/home.md"
                title = "\(proj.capitalized) \(topic.replacingOccurrences(of: "-", with: " ").capitalized) #\(i)"
            case 1, 2, 3, 4:
                path = "projects/\(proj)/work/\(cat)/\(topic)-\(i)/implementation.md"
                title = "Implementation: \(topic) (\(proj) \(i))"
            case 5, 6:
                path = "projects/\(proj)/work/\(cat)/\(topic)-\(i).md"
                title = "\(topic.replacingOccurrences(of: "-", with: " ").capitalized) \(i)"
            case 7:
                let month = String(format: "%02d", (i % 12) + 1)
                let day = String(format: "%02d", (i % 28) + 1)
                path = "journal/2026/\(month)/2026-\(month)-\(day)-\(i).md"
                title = "Daily Notes 2026-\(month)-\(day) (\(i))"
            case 8:
                path = "notes/\(cat)/\(topic)-review-\(i).md"
                title = "\(cat.capitalized) Review — \(topic) \(i)"
            default:
                path = "people/member-\(i % 250)-\(i).md"
                title = "Member \(i % 250) Notes (\(i))"
            }
            entries.append(
                WorkspaceEntrySummary(
                    path: path,
                    title: title,
                    preview: nil,
                    updatedAt: Date(timeIntervalSince1970: baseTime - Double((i * 137) % 10_000_000)),
                    tags: [],
                    documentKind: bucket == 9 ? .contact : .note,
                    directoryLabel: nil,
                    icon: bucket == 0 ? "📌" : nil,
                    isPinned: i < 8
                )
            )
        }
        return entries
    }

    private func loadOptionalSnapshotLauncherCorpus() throws -> (label: String, entries: [WorkspaceEntrySummary])? {
        guard let rawPath = ProcessInfo.processInfo.environment["SPITI_LAUNCHER_BENCH_SNAPSHOT_DB"],
              !rawPath.isEmpty else {
            return nil
        }
        let resolved = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).standardizedFileURL.path
        guard resolved.hasPrefix("/tmp/") || resolved.hasPrefix("/private/tmp/") || resolved.hasPrefix(tempRoot) else {
            XCTFail("SPITI_LAUNCHER_BENCH_SNAPSHOT_DB must point to a read-only snapshot inside /tmp or NSTemporaryDirectory, got \(resolved)")
            return nil
        }

        var db: OpaquePointer?
        let openRc = sqlite3_open_v2(resolved, &db, SQLITE_OPEN_READONLY, nil)
        guard openRc == SQLITE_OK, let db else {
            let err = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code=\(openRc)"
            if let db { sqlite3_close(db) }
            XCTFail("Failed to open read-only snapshot DB at \(resolved): \(err)")
            return nil
        }
        defer { sqlite3_close(db) }

        let sql = "SELECT path, document_kind, updated_at_ms FROM search_note WHERE has_document = 1 AND is_archived = 0 ORDER BY path"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            XCTFail("Failed to prepare search_note query on \(resolved)")
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        var entries: [WorkspaceEntrySummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cPath = sqlite3_column_text(stmt, 0) else { continue }
            let path = String(cString: cPath)
            let documentKind = sqlite3_column_text(stmt, 1)
                .flatMap { NoteDocument.DocumentKind(rawValue: String(cString: $0)) } ?? .note
            let updatedMs = sqlite3_column_int64(stmt, 2)
            entries.append(
                WorkspaceEntrySummary(
                    path: path,
                    title: QuickOpenPathFormatting.initialTitle(forNotePath: path),
                    preview: nil,
                    updatedAt: Date(timeIntervalSince1970: Double(updatedMs) / 1000.0),
                    tags: [],
                    documentKind: documentKind,
                    directoryLabel: nil,
                    icon: nil,
                    isPinned: false
                )
            )
        }
        XCTAssertFalse(entries.isEmpty, "Snapshot DB at \(resolved) contained 0 active search_note rows")
        return ("real-snapshot", entries)
    }

    private func makeBenchmarkGlobalCommands() -> [LauncherCommandDescriptor] {
        var cmds = makeSampleGlobalCommands()
        let categories: [LauncherCommandCategory] = [.navigation, .note, .window, .clipboard, .settings, .pinned]
        for i in 0..<35 {
            cmds.append(
                LauncherCommandDescriptor(
                    target: .globalCommand("bench-cmd-\(i)"),
                    title: "Workspace Command Action \(i)",
                    subtitle: "Synthetic command \(i)",
                    category: categories[i % categories.count],
                    systemImage: "command",
                    keywords: ["action", "workspace", "command", "view", "new", "split", "cmd\(i)"]
                )
            )
        }
        return cmds
    }

    private func measurePrimitiveMs(
        warmup: Int = 2,
        runs: Int = 11,
        work: () -> Int
    ) -> (p50: Double, p95: Double, p99: Double, max: Double, lastCount: Int) {
        var lastCount = 0
        for _ in 0..<warmup {
            lastCount = work()
        }
        var samples: [Double] = []
        samples.reserveCapacity(runs)
        for _ in 0..<runs {
            let t0 = CACurrentMediaTime()
            lastCount = work()
            let elapsedMs = (CACurrentMediaTime() - t0) * 1000.0
            samples.append(elapsedMs)
        }
        samples.sort()
        func pct(_ p: Double) -> Double {
            let idx = min(samples.count - 1, max(0, Int((Double(samples.count - 1) * p).rounded())))
            return samples[idx]
        }
        return (pct(0.50), pct(0.95), pct(0.99), samples.last ?? 0, lastCount)
    }

    func testLauncherFuzzyMatcherPrimitiveBenchmarks() throws {
        var corpora: [(String, [WorkspaceEntrySummary])] = [
            ("synthetic-1k", makeSyntheticLauncherCorpus(count: 1_000)),
            ("synthetic-5k", makeSyntheticLauncherCorpus(count: 5_000)),
        ]
        if let snap = try loadOptionalSnapshotLauncherCorpus() {
            corpora.append(snap)
        }

        let scenarios: [(name: String, query: String, expectMatch: Bool)] = [
            ("short_1c", "p", true),
            ("short_2c", "sp", true),
            ("refine_5c", "spiti", true),
            ("boundary_8c", "workperf", false),
            ("miss", "zzzzqqqx", false),
        ]

        let buildLabel = Self.benchmarkBuildLabel
        for (corpusName, entries) in corpora {
            let paths = entries.map(\.path)
            for scenario in scenarios {
                let stats = measurePrimitiveMs(warmup: 2, runs: 9) {
                    var matched = 0
                    for path in paths {
                        if QuickOpenFuzzyMatcher.match(query: scenario.query, candidate: path) != nil {
                            matched += 1
                        }
                    }
                    return matched
                }
                if scenario.expectMatch {
                    XCTAssertGreaterThan(stats.lastCount, 0, "Expected matches for \(scenario.name) on \(corpusName)")
                }
                print(String(
                    format: "PERF_BENCHMARK_LAUNCHER_MATCHER: build=%@ corpus=%@ items=%d scenario=%@ matches=%d p50=%.3fms p95=%.3fms p99=%.3fms max=%.3fms",
                    buildLabel, corpusName, paths.count, scenario.name, stats.lastCount,
                    stats.p50, stats.p95, stats.p99, stats.max
                ))
            }
        }
    }

    func testLauncherRankerPrimitiveBenchmarks() throws {
        var corpora: [(String, [WorkspaceEntrySummary])] = [
            ("synthetic-1k", makeSyntheticLauncherCorpus(count: 1_000)),
            ("synthetic-5k", makeSyntheticLauncherCorpus(count: 5_000)),
        ]
        if let snap = try loadOptionalSnapshotLauncherCorpus() {
            corpora.append(snap)
        }

        let globalCommands = makeBenchmarkGlobalCommands()
        let buildLabel = Self.benchmarkBuildLabel

        for (corpusName, entries) in corpora {
            let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))
            let pinnedTargets = entries.prefix(12).map { CommandTarget.openPath(CanonicalLogicalPath($0.path)) }
            var history: [CommandTarget: LauncherHistoryEntry] = [:]
            for (idx, entry) in entries.prefix(60).enumerated() {
                let target = CommandTarget.openPath(CanonicalLogicalPath(entry.path))
                history[target] = LauncherHistoryEntry(
                    target: target,
                    useCount: 1 + (idx % 12),
                    lastUsedAt: entry.updatedAt
                )
            }
            let sampleScopeDir: String? = entries
                .first(where: { $0.path.contains("/") })
                .map { String($0.path.split(separator: "/").first ?? "") }

            let cases: [(scenario: String, tab: LauncherTab, query: String, scopeDir: String?, expectPositive: Bool)] = [
                ("recent_short_1c", .recent, "p", nil, true),
                ("recent_short_2c", .recent, "sp", nil, true),
                ("recent_refine_5c", .recent, "spiti", nil, false),
                ("paths_short_1c", .paths, "p", nil, true),
                ("paths_refine_5c", .paths, "proje", nil, false),
                ("scoped_backspace_1c", .paths, "a", sampleScopeDir, false),
                ("command_mode", .recent, ">cop", nil, true),
            ]

            for tc in cases {
                let stats = measurePrimitiveMs(warmup: 2, runs: 9) {
                    let items = LauncherRanker.rank(
                        tab: tc.tab,
                        input: LauncherRanker.resolveInput(tc.query),
                        entries: entries,
                        pinnedTargets: pinnedTargets,
                        history: history,
                        globalCommands: globalCommands,
                        activeFolder: sampleScopeDir,
                        scope: tc.scopeDir.map { catalog.scope(forStorageDirectory: $0) },
                        limit: 50,
                        pathCatalog: catalog
                    )
                    return items.count
                }
                if tc.expectPositive {
                    XCTAssertGreaterThan(stats.lastCount, 0, "Expected results for \(tc.scenario) on \(corpusName)")
                }
                print(String(
                    format: "PERF_BENCHMARK_LAUNCHER_RANKER: build=%@ corpus=%@ items=%d tab=%@ scenario=%@ results=%d p50=%.3fms p95=%.3fms p99=%.3fms max=%.3fms",
                    buildLabel, corpusName, entries.count, tc.tab.title.lowercased(), tc.scenario,
                    stats.lastCount, stats.p50, stats.p95, stats.p99, stats.max
                ))
            }
        }
    }

    @MainActor
    func testLauncherItemDispositionSupportMatchesTargetKinds() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-caps-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = try WorkspaceStore(rootDirectory: tempDir)
        let catalog = store.commandCatalog
        let noteItem = LauncherItem(kind: .note(path: "notes/a.md", title: "A", icon: nil))
        let folderItem = LauncherItem(kind: .folder(path: "projects"))
        let createItem = LauncherItem(kind: .command(
            descriptor: LauncherCommandDescriptor(
                target: .openPath(CanonicalLogicalPath("/notes/new")),
                title: "new",
                subtitle: "Create in",
                category: .create,
                systemImage: "doc.badge.plus",
                footerVerb: "create"
            )
        ))
        let webTarget = WorkspaceNavigator.resolveURL("https://example.com")!
        let webItems = LauncherRanker.urlActionItems(for: webTarget)
        let webItem = try XCTUnwrap(webItems.first)
        let copyLinkItem = try XCTUnwrap(webItems.last)
        let mailTarget = WorkspaceNavigator.resolveURL("mailto:family@example.com")!
        let mailItem = try XCTUnwrap(LauncherRanker.urlActionItems(for: mailTarget).first)
        let groupCmd = LauncherItem(kind: .command(
            descriptor: LauncherCommandDescriptor(
                target: CommandTarget.switchGroupTarget(workspaceName: "Personal"),
                title: "Switch Group: Personal",
                category: .groups,
                systemImage: "person.2"
            )
        ))
        let copyCmd = LauncherItem(kind: .command(
            descriptor: LauncherCommandDescriptor(
                target: .command(id: CommandID.copyURI),
                title: "Copy URI",
                category: .clipboard,
                systemImage: "link"
            )
        ))

        XCTAssertEqual(noteItem.openTargetCapabilities(catalog: catalog), .allPaneTargets(default: .currentPane))
        XCTAssertEqual(folderItem.openTargetCapabilities(catalog: catalog), .allPaneTargets(default: .currentPane))
        XCTAssertEqual(createItem.openTargetCapabilities(catalog: catalog), .allPaneTargets(default: .currentPane))
        XCTAssertEqual(webItem.openTargetCapabilities(catalog: catalog), .webLink(surface: .launcher))
        XCTAssertEqual(mailItem.openTargetCapabilities(catalog: catalog), .externalOnly)
        XCTAssertNil(copyLinkItem.openTargetCapabilities(catalog: catalog))
        XCTAssertEqual(groupCmd.openTargetCapabilities(catalog: catalog), OpenTargetCapabilities.windowOnly)
        XCTAssertNil(copyCmd.openTargetCapabilities(catalog: catalog))
    }

    @MainActor
    func testRightArrowOnURLAndProspectivePathOpensOpenURIOptions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-url-options-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = try WorkspaceStore(rootDirectory: tempDir)

        func findTextField(in root: UIView) -> QuickOpenTextField.KeyCommandTextField? {
            if let match = root as? QuickOpenTextField.KeyCommandTextField { return match }
            for sub in root.subviews {
                if let found = findTextField(in: sub) { return found }
            }
            return nil
        }

        // 1. Right Arrow on "Open in Spiti+ Browser" enters workspace.open-uri options with web capabilities.
        var urlState = LauncherPresentationState(
            tab: .paths,
            pathScope: nil,
            query: "https://example.com/docs",
            querySelection: .end,
            selectionToken: UUID(),
            commandSession: nil
        )
        let urlHost = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: Binding(get: { urlState }, set: { urlState = $0 }),
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in nil },
                onDispatch: { _ in .dismissed },
                onDismiss: {}
            )
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        window.rootViewController = urlHost
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        urlHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let urlField = try XCTUnwrap(findTextField(in: urlHost.view))
        urlField.handlers?.moveRightAtEnd()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let urlOptions = try XCTUnwrap(urlState.commandSession, "Right Arrow on Open in Spiti+ Browser must open command options")
        XCTAssertEqual(urlOptions.commandID, CommandID.openURI)
        XCTAssertEqual(urlOptions.boundArguments[OpenURIArguments.Parameter.uri.rawValue], .string("https://example.com/docs"))
        let urlCaps = OpenTargetCapabilities(from: urlOptions.parameters)
        XCTAssertEqual(urlCaps?.defaultDisposition, .newTab)
        XCTAssertEqual(urlCaps?.supports(.externalApp), true)

        // 2. Right Arrow on a prospective non-existent local path enters workspace.open-uri options without externalApp.
        var createState = LauncherPresentationState(
            tab: .paths,
            pathScope: nil,
            query: "projects/fresh-idea",
            querySelection: .end,
            selectionToken: UUID(),
            commandSession: nil
        )
        let createHost = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: Binding(get: { createState }, set: { createState = $0 }),
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in nil },
                onDispatch: { _ in .dismissed },
                onDismiss: {}
            )
        )
        window.rootViewController = createHost
        createHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let createField = try XCTUnwrap(findTextField(in: createHost.view))
        createField.handlers?.moveRightAtEnd()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let createOptions = try XCTUnwrap(createState.commandSession, "Right Arrow on prospective path must open command options")
        XCTAssertEqual(createOptions.commandID, CommandID.openURI)
        XCTAssertEqual(createOptions.boundArguments[OpenURIArguments.Parameter.uri.rawValue], .string("/projects/fresh-idea"))
        let createCaps = OpenTargetCapabilities(from: createOptions.parameters)
        XCTAssertEqual(createCaps?.defaultDisposition, .currentPane)
        XCTAssertEqual(createCaps?.supports(.externalApp), false)
    }

    @MainActor
    func testCommandParameterAcceptsLauncherTextBindsIntoBoundArgumentsAndStripsPerInvocationOnHistory() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-text-param-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = try WorkspaceStore(rootDirectory: tempDir)

        XCTAssertEqual(BuiltInExecutableCommands.newNote.launcherTextParameterID, NewNoteCommandArgs.title)
        XCTAssertEqual(BuiltInExecutableCommands.newTemplate.launcherTextParameterID, NewNoteCommandArgs.title)
        XCTAssertEqual(BuiltInExecutableCommands.newContact.launcherTextParameterID, NewNoteCommandArgs.title)
        XCTAssertEqual(BuiltInExecutableCommands.newView.launcherTextParameterID, NewNoteCommandArgs.title)
        XCTAssertNil(BuiltInExecutableCommands.openURI.launcherTextParameterID)

        final class TextParamModule: SpitiModule {
            let id = "textparam"
            func register(into host: ExtensionHost) {
                host.commands.register(.init(
                    moduleID: id,
                    displayName: "TextParam",
                    commands: {
                        [
                            LauncherCommand(
                                id: "draft",
                                title: "Draft Item",
                                systemImage: "doc.badge.plus",
                                parameters: [
                                    CommandParameter(id: "folder", placeholder: "folder", kind: .path, isOptional: true, acceptsFreeformPath: true),
                                    CommandParameter(id: "headline", placeholder: "headline", kind: .text, isOptional: true, reuse: .perInvocation, acceptsLauncherText: true),
                                ],
                                perform: { _ in nil }
                            ),
                        ]
                    }
                ))
            }
        }

        let pluginHost = SpitiExtensionHost(store: store, modules: [TextParamModule()])
        let pluginCommandID = CommandID.plugin(pluginID: "textparam", commandID: "draft")
        let descriptor = try XCTUnwrap(ParameterizedCommandCatalog.descriptor(id: pluginCommandID, pluginHost: pluginHost))
        XCTAssertEqual(descriptor.launcherTextParameterID, "headline")

        // Scoped creation text binds directly into `target`'s `boundArguments`.
        let baseDescriptor = LauncherCommandDescriptor(
            target: .command(id: CommandID.newNote, boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")]),
            title: "New Note",
            category: .create,
            systemImage: "square.and.pencil",
            launcherTextParameterID: NewNoteCommandArgs.title
        )
        let boundDescriptor = try XCTUnwrap(baseDescriptor.bindingLauncherText("Quarterly Plan"))
        XCTAssertEqual(boundDescriptor.boundLauncherText, "Quarterly Plan")
        guard case .parameterizedCommand(let boundID, let boundArgs) = boundDescriptor.target else {
            return XCTFail("Expected bound .parameterizedCommand target")
        }
        XCTAssertEqual(boundID, CommandID.newNote)
        XCTAssertEqual(boundArgs[NewNoteCommandArgs.title], .string("Quarterly Plan"))
        XCTAssertEqual(boundArgs[NewNoteCommandArgs.directory], .string("/projects/spiti"))

        // Reusable target for MRU history strips `reuse == .perInvocation` (`title`) while keeping `directory`.
        let reusable = store.commandCatalog.reusableTarget(for: boundDescriptor.target)
        XCTAssertEqual(
            reusable,
            .command(id: CommandID.newNote, boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")])
        )
    }

    #if targetEnvironment(macCatalyst)
    @MainActor
    func testLauncherDispositionKeyCommandActivatesSelectedItemWithResolvedDisposition() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-disp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try WorkspaceStore(rootDirectory: tempDir)
        store.edit("projects/spiti.md", text: "# Spiti+\n")
        try store.reload()

        var state = LauncherPresentationState(
            tab: .paths,
            pathScope: nil,
            query: "Spiti",
            querySelection: .end,
            selectionToken: UUID(),
            commandSession: nil
        )
        let binding = Binding(get: { state }, set: { state = $0 })
        var dispatched: [(CommandTarget, [String: CommandValue])] = []

        let host = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: binding,
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in nil },
                onDispatch: { request in
                    if case .command(let target, let arguments, _) = request {
                        dispatched.append((target, arguments))
                    }
                    return .dismissed
                },
                onDismiss: {}
            )
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findTextField(in root: UIView) -> QuickOpenTextField.KeyCommandTextField? {
            if let match = root as? QuickOpenTextField.KeyCommandTextField { return match }
            for sub in root.subviews {
                if let found = findTextField(in: sub) { return found }
            }
            return nil
        }

        let textField = try XCTUnwrap(findTextField(in: host.view))
        let newWindowCmd = try XCTUnwrap(
            textField.keyCommands?.first(where: {
                ($0.propertyList as? String) == DispositionKind.newWindow.rawValue
            }),
            "Expected dynamic disposition UIKeyCommand for .newWindow"
        )
        let action = try XCTUnwrap(newWindowCmd.action)
        textField.perform(action, with: newWindowCmd)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched.first?.0, .command(id: CommandID.openURI))
        XCTAssertEqual(dispatched.first?.1["uri"], .string("/projects/spiti"))
        XCTAssertEqual(
            dispatched.first?.1[CommandParameterID.disposition],
            .string(DispositionKind.newWindow.rawValue)
        )
    }

    @MainActor
    func testLauncherCompositionMountsNativeTextFieldAndList() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-comp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let session = LauncherCommandSession(
            commandID: "plugin.mosaico.send-action",
            title: "Mosaico: Send Action to Agent",
            parameterSummary: "Send {action} to {agent}",
            parameters: [
                CommandParameter(id: "action", placeholder: "action", kind: .entity),
                CommandParameter(id: "agent", placeholder: "agent", kind: .entity),
            ],
            pluginDynamicGroups: [
                DynamicParameterGroup(
                    parentParameterID: "action",
                    parameters: [
                        CommandParameter(id: "ask_0", placeholder: "What do you want?", kind: .text),
                    ]
                )
            ],
            boundArguments: ["action": .string("check"), "agent": .string("pi-dev")],
            mode: .parameterValue(parameterID: "ask_0", executeWhenReady: true),
            snapshot: .init(
                logicalPath: "/projects/locks",
                selection: SpitiExtensionPoints.EditorSelection(
                    logicalPath: "/projects/locks",
                    utf16SourceRange: 15..<26,
                    selectedText: "Hello world"
                )
            )
        )
        var state = LauncherPresentationState(
            tab: .commands,
            pathScope: nil,
            query: "is this true?",
            querySelection: .end,
            selectionToken: UUID(),
            commandSession: session
        )
        let binding = Binding(get: { state }, set: { state = $0 })

        let host = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: binding,
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in nil },
                onDispatch: { _ in
                    XCTFail("Composition input must stay in the command")
                    return .dismissed
                },
                onDismiss: {}
            )
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 680, height: 420))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func contains(_ root: UIView, where predicate: (UIView) -> Bool) -> Bool {
            if predicate(root) { return true }
            return root.subviews.contains { contains($0, where: predicate) }
        }
        XCTAssertTrue(
            contains(host.view) { $0 is UITextView || $0 is UITextField },
            "Composition .text mode must mount native wrapping text input (UITextView/UITextField)"
        )
        XCTAssertTrue(
            contains(host.view) { $0 is UIScrollView },
            "Composition .text mode must mount native ScrollView writing canvas"
        )
        window.isHidden = true
    }
    #endif

    // MARK: - Noun-Verb Target Action Mode

    func testTabTransitionsAndHintsForFoldersSelfRowsAndLeaves() {
        let entries = [
            makeEntry(path: "Projects.md", title: "Projects"),
            makeEntry(path: "Projects/Spiti.md", title: "Spiti+"),
            makeEntry(path: "Projects/Spiti/Spec.md", title: "Spec"),
            makeEntry(path: "Projects/OnlyArchived.md", title: "OnlyArchived"),
            makeEntry(path: "Projects/OnlyArchived/old.md", title: "Old", isDiscoveryAdmitted: false),
            makeEntry(path: "Projects/OnlyHidden.md", title: "OnlyHidden"),
            makeEntry(path: "Projects/OnlyHidden/secret.md", title: "Secret", isHidden: true),
            makeEntry(path: "Inbox/Leaf.md", title: "Leaf"),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))
        let visibleParents = LauncherRanker.visibleParentScopes(
            from: entries,
            includeHidden: false,
            pathCatalog: catalog
        )
        let visibleParentsWithHidden = LauncherRanker.visibleParentScopes(
            from: entries,
            includeHidden: true,
            pathCatalog: catalog
        )

        let spitiPath = CanonicalLogicalPath("/Projects/Spiti")
        let spitiItem = LauncherItem(
            kind: .note(path: "Projects/Spiti.md", title: "Spiti+", icon: nil),
            target: .openPath(spitiPath)
        )
        // Unscoped folder with visible descendant enters subtree.
        XCTAssertEqual(
            LauncherRanker.tabTransition(
                for: spitiItem,
                currentScope: nil,
                isParameterizedCommand: false,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            ),
            .enterSubtree(spitiPath)
        )
        XCTAssertEqual(
            LauncherRanker.tabHintLabel(
                for: spitiItem,
                currentScope: nil,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            ),
            "scope"
        )

        // Already-scoped self-row locks into target actions mode.
        let spitiScope = LauncherRanker.scope(
            for: spitiPath,
            entries: entries,
            pathCatalog: catalog
        )!
        XCTAssertEqual(
            LauncherRanker.tabTransition(
                for: spitiItem,
                currentScope: spitiScope,
                isParameterizedCommand: false,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            ),
            .lockTargetActions(spitiPath)
        )
        XCTAssertEqual(
            LauncherRanker.tabHintLabel(
                for: spitiItem,
                currentScope: spitiScope,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            ),
            "actions"
        )

        // Plain leaf note locks directly into actions.
        let leafPath = CanonicalLogicalPath("/Inbox/Leaf")
        let leafItem = LauncherItem(
            kind: .note(path: "Inbox/Leaf.md", title: "Leaf", icon: nil),
            target: .openPath(leafPath)
        )
        XCTAssertEqual(
            LauncherRanker.tabTransition(
                for: leafItem,
                currentScope: nil,
                isParameterizedCommand: false,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            ),
            .lockTargetActions(leafPath)
        )
        XCTAssertEqual(
            LauncherRanker.tabHintLabel(
                for: leafItem,
                currentScope: nil,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            ),
            "actions"
        )

        // Note whose only child is archived has no visible descendants.
        let archivedParentPath = CanonicalLogicalPath("/Projects/OnlyArchived")
        let archivedParentItem = LauncherItem(
            kind: .note(path: "Projects/OnlyArchived.md", title: "OnlyArchived", icon: nil),
            target: .openPath(archivedParentPath)
        )
        XCTAssertEqual(
            LauncherRanker.tabTransition(
                for: archivedParentItem,
                currentScope: nil,
                isParameterizedCommand: false,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            ),
            .lockTargetActions(archivedParentPath)
        )

        // Note whose only child is hidden locks actions when hidden paths are off, enters subtree when on.
        let hiddenParentPath = CanonicalLogicalPath("/Projects/OnlyHidden")
        let hiddenParentItem = LauncherItem(
            kind: .note(path: "Projects/OnlyHidden.md", title: "OnlyHidden", icon: nil),
            target: .openPath(hiddenParentPath)
        )
        XCTAssertEqual(
            LauncherRanker.tabTransition(
                for: hiddenParentItem,
                currentScope: nil,
                isParameterizedCommand: false,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            ),
            .lockTargetActions(hiddenParentPath)
        )
        XCTAssertEqual(
            LauncherRanker.tabTransition(
                for: hiddenParentItem,
                currentScope: nil,
                isParameterizedCommand: false,
                visibleParentScopes: visibleParentsWithHidden,
                pathCatalog: catalog
            ),
            .enterSubtree(hiddenParentPath)
        )

        // Parameterized vs non-parameterized commands.
        let pluginCmdItem = LauncherItem(
            kind: .command(
                descriptor: LauncherCommandDescriptor(
                    target: .command(id: "plugin.mosaico.mount"),
                    title: "Mount",
                    category: .create,
                    systemImage: "plus"
                )
            )
        )
        XCTAssertEqual(
            LauncherRanker.tabTransition(
                for: pluginCmdItem,
                currentScope: nil,
                isParameterizedCommand: true,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            ),
            .composeCommand
        )
        XCTAssertEqual(
            LauncherRanker.tabTransition(
                for: pluginCmdItem,
                currentScope: nil,
                isParameterizedCommand: false,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            ),
            .none
        )
        XCTAssertNil(
            LauncherRanker.tabHintLabel(
                for: pluginCmdItem,
                currentScope: nil,
                visibleParentScopes: visibleParents,
                pathCatalog: catalog
            )
        )
    }

    func testActionsModeRanksOnlyScopedCommandsAndIgnoresRootActionsScope() {
        let entries = [
            makeEntry(path: "Projects/Spiti.md", title: "Spiti+"),
            makeEntry(path: "Projects/Spiti/Roadmap.md", title: "Roadmap"),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))
        let spitiPath = CanonicalLogicalPath("/Projects/Spiti")
        let scopedCommands = [
            LauncherCommandDescriptor(
                target: .parameterizedCommand(
                    id: "copy-uri",
                    boundArguments: [PathActionCommandArgs.path: .string(spitiPath.authoredPath)]
                ),
                title: "Copy URI",
                category: .clipboard,
                systemImage: "link"
            ),
            LauncherCommandDescriptor(
                target: .parameterizedCommand(
                    id: "roadmap-report",
                    boundArguments: [PathActionCommandArgs.path: .string(spitiPath.authoredPath)]
                ),
                title: "Roadmap Report",
                category: .note,
                systemImage: "doc.text"
            ),
        ]

        let emptyQueryResults = LauncherRanker.rank(
            tab: .commands,
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            scopedCommands: scopedCommands,
            scope: spitiPath,
            pathCatalog: catalog
        )
        XCTAssertEqual(emptyQueryResults.count, 2)
        XCTAssertTrue(emptyQueryResults.allSatisfy(\.isCommand))

        let filteredResults = LauncherRanker.rank(
            tab: .commands,
            input: LauncherRanker.resolveInput("Roadmap"),
            entries: entries,
            scopedCommands: scopedCommands,
            scope: spitiPath,
            pathCatalog: catalog
        )
        XCTAssertEqual(filteredResults.map(\.commandDescriptor?.title), ["Roadmap Report"])
        XCTAssertFalse(filteredResults.contains(where: { $0.notePath != nil || $0.target?.openLogicalPath != nil }))

        // Root scope is ignored and normal root ranking runs.
        let rootPathsResults = LauncherRanker.rank(
            tab: .paths,
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            scopedCommands: scopedCommands,
            scope: .root,
            pathCatalog: catalog
        )
        XCTAssertTrue(rootPathsResults.contains(where: { $0.notePath == "Projects/Spiti.md" }))
        XCTAssertFalse(rootPathsResults.contains(where: \.isCommand))
    }

    func testPoppedAndTabSwitchingUnwindActionsMode() {
        let projectsCrumb = QuickOpenBreadcrumb(
            logicalPath: CanonicalLogicalPath("/Projects"),
            directoryPath: "Projects",
            title: "Projects",
            icon: nil
        )
        let spitiCrumb = QuickOpenBreadcrumb(
            logicalPath: CanonicalLogicalPath("/Projects/Spiti"),
            directoryPath: "Projects/Spiti",
            title: "Spiti+",
            icon: nil
        )
        let nestedScope = LauncherScope(
            logicalPath: spitiCrumb.logicalPath,
            directoryPath: spitiCrumb.directoryPath,
            breadcrumbs: [projectsCrumb, spitiCrumb]
        )

        // Popping scoped actions (`tab == .commands`) on a parent with descendants returns `.paths` subtree on the same path.
        let poppedWithChildren = nestedScope.popped(tab: .commands, hasVisibleDescendants: true)
        XCTAssertEqual(poppedWithChildren.scope?.logicalPath, spitiCrumb.logicalPath)
        XCTAssertEqual(poppedWithChildren.tab, .paths)

        // Popping scoped actions on a leaf returns parent `.paths` subtree.
        let poppedLeaf = nestedScope.popped(tab: .commands, hasVisibleDescendants: false)
        XCTAssertEqual(poppedLeaf.scope?.logicalPath, projectsCrumb.logicalPath)
        XCTAssertEqual(poppedLeaf.tab, .paths)

        // Popping scoped actions on a top-level leaf exits scope completely.
        let topLevelLeaf = LauncherScope(
            logicalPath: projectsCrumb.logicalPath,
            directoryPath: projectsCrumb.directoryPath,
            breadcrumbs: [projectsCrumb]
        )
        XCTAssertNil(topLevelLeaf.popped(tab: .commands, hasVisibleDescendants: false).scope)

        // Switching to .paths unwinds scoped actions; switching to .commands keeps the active scope.
        let switchedToPathsWithChildren = LauncherScope.resolvedState(
            forSwitchingTo: .paths,
            currentTab: .commands,
            currentScope: nestedScope,
            hasVisibleDescendants: true
        )
        XCTAssertEqual(switchedToPathsWithChildren.tab, .paths)
        XCTAssertEqual(switchedToPathsWithChildren.scope?.logicalPath, spitiCrumb.logicalPath)

        let switchedToPathsLeaf = LauncherScope.resolvedState(
            forSwitchingTo: .paths,
            currentTab: .commands,
            currentScope: nestedScope,
            hasVisibleDescendants: false
        )
        XCTAssertEqual(switchedToPathsLeaf.tab, .paths)
        XCTAssertEqual(switchedToPathsLeaf.scope?.logicalPath, projectsCrumb.logicalPath)

        let switchedToCommands = LauncherScope.resolvedState(
            forSwitchingTo: .commands,
            currentTab: .commands,
            currentScope: nestedScope,
            hasVisibleDescendants: false
        )
        XCTAssertEqual(switchedToCommands.tab, .commands)
        XCTAssertEqual(switchedToCommands.scope, nestedScope)
    }

    @MainActor
    func testPluginCommandIDAndLauncherOpenFormattedTitle() throws {
        XCTAssertNil(CommandTarget.command(id: CommandID.settings).pluginCommandID)
        XCTAssertNil(CommandTarget.parameterizedCommand(
            id: "copy-uri",
            boundArguments: [PathActionCommandArgs.path: .string("/a")]
        ).pluginCommandID)
        XCTAssertNil(CommandTarget.openPath(CanonicalLogicalPath("/a")).pluginCommandID)
        XCTAssertEqual(
            CommandTarget.command(id: "plugin.mosaico.mount").pluginCommandID,
            "plugin.mosaico.mount"
        )
        XCTAssertEqual(
            CommandTarget.parameterizedCommand(
                id: "plugin.mosaico.mount",
                boundArguments: [PathActionCommandArgs.path: .string("/a")]
            ).pluginCommandID,
            "plugin.mosaico.mount"
        )
        XCTAssertEqual(
            CommandTarget.parameterizedCommand(id: "plugin.mosaico.send", boundArguments: ["a": .string("b")]).pluginCommandID,
            "plugin.mosaico.send"
        )

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-format-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        XCTAssertEqual(
            store.commandCatalog.formattedTitle(
                canonicalCommandID: CommandID.launcher,
                boundArguments: [
                    LauncherCommandArgs.tab: .string(LauncherTab.paths.wireValue),
                    LauncherCommandArgs.scope: .string("/projects/spiti"),
                ]
            ),
            "Launcher: Paths · Spiti"
        )
        XCTAssertEqual(
            store.commandCatalog.formattedTitle(
                canonicalCommandID: CommandID.launcher,
                boundArguments: [
                    LauncherCommandArgs.tab: .string(LauncherTab.commands.wireValue),
                    LauncherCommandArgs.scope: .string("/projects/spiti"),
                    LauncherCommandArgs.query: .string("copy"),
                ]
            ),
            "Launcher: Commands · Spiti · “copy”"
        )
        XCTAssertEqual(
            store.commandCatalog.formattedTitle(
                canonicalCommandID: CommandID.launcher,
                boundArguments: [:]
            ),
            "Launcher"
        )
    }

    func testRankPathsEmptyQueryPrecomputesTargetsAndStaysFastAt1200Notes() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let entries: [WorkspaceEntrySummary] = (0..<1200).map { i in
            let folder = "projects/area-\(i % 24)/sub-\(i % 7)"
            let path = "\(folder)/note-\(i).md"
            return makeEntry(
                path: path,
                title: "Note \(i)",
                updatedAt: baseDate.addingTimeInterval(Double(i) * 60),
                isPinned: i == 5
            )
        }
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))
        let historyTarget = LauncherRanker.pathTarget(forStoragePath: entries[42].path, pathCatalog: catalog)
        let history: [CommandTarget: LauncherHistoryEntry] = [
            historyTarget: LauncherHistoryEntry(
                target: historyTarget,
                useCount: 9,
                lastUsedAt: baseDate.addingTimeInterval(90_000)
            )
        ]

        // Warmup once, then measure median of 5 runs.
        _ = LauncherRanker.rank(
            tab: .paths,
            input: LauncherRanker.resolveInput(""),
            entries: entries,
            history: history,
            activeFolder: "projects/area-1/sub-1",
            limit: 40,
            pathCatalog: catalog
        )

        var elapsedMs: [Double] = []
        var latestResults: [LauncherItem] = []
        for _ in 0..<5 {
            let start = CFAbsoluteTimeGetCurrent()
            latestResults = LauncherRanker.rank(
                tab: .paths,
                input: LauncherRanker.resolveInput(""),
                entries: entries,
                history: history,
                activeFolder: "projects/area-1/sub-1",
                limit: 40,
                pathCatalog: catalog
            )
            elapsedMs.append((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
        }
        let medianMs = elapsedMs.sorted()[elapsedMs.count / 2]
        print(String(format: "PERF_BENCHMARK_LAUNCHER_EMPTY_PATHS_1200_MS=%.2f", medianMs))

        XCTAssertEqual(latestResults.count, 40)
        XCTAssertEqual(latestResults[0].notePath, entries[5].path, "Pinned entry must rank first")
        XCTAssertEqual(latestResults[1].notePath, entries[42].path, "Most-used history entry must rank second")
        XCTAssertLessThan(
            medianMs,
            100.0,
            "Empty-query paths ranking over 1,200 notes should avoid O(N log N) FFI crossings (got \(medianMs) ms)"
        )
    }

    @MainActor
    func testDeepScopeBarStacksAboveInputWithoutConstrainingInputWidth() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-launcher-scope-rail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try WorkspaceStore(rootDirectory: tempDir)
        store.edit("projects.md", text: "# Projects\n")
        store.edit("projects/tools.md", text: "# Tools\n")
        store.edit("projects/tools/work.md", text: "# Work\n")
        store.edit("projects/tools/work/mosaico.md", text: "# Mosaico\n")
        store.edit("projects/tools/work/mosaico/design.md", text: "# Design\n")
        try store.reload()

        func measureInputFrame(pathScope: CanonicalLogicalPath?, width: CGFloat) -> (textField: CGRect, scopeBar: CGRect?) {
            var state = LauncherPresentationState(
                tab: .recent,
                pathScope: pathScope,
                query: "",
                querySelection: .end,
                selectionToken: UUID(),
                commandSession: nil
            )
            let binding = Binding(get: { state }, set: { state = $0 })
            let host = UIHostingController(
                rootView: LauncherView(
                    store: store,
                    pinStore: store.launcherPins,
                    historyStore: store.launcherHistory,
                    activeFolder: nil,
                    presentation: binding,
                    globalCommandsProvider: { [] },
                    scopedCommandsProvider: { _ in [] },
                    resolveCommandForTarget: { _ in nil },
                    onDispatch: { _ in .dismissed },
                    onDismiss: {}
                )
            )
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 500))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            func findTextField(in root: UIView) -> QuickOpenTextField.KeyCommandTextField? {
                if let match = root as? QuickOpenTextField.KeyCommandTextField { return match }
                for sub in root.subviews {
                    if let found = findTextField(in: sub) { return found }
                }
                return nil
            }

            func findView(withAccessibilityID id: String, in root: UIView) -> UIView? {
                if root.accessibilityIdentifier == id { return root }
                for sub in root.subviews {
                    if let found = findView(withAccessibilityID: id, in: sub) { return found }
                }
                return nil
            }

            let textField = findTextField(in: host.view)
            XCTAssertNotNil(textField)
            let textFrame = textField.map { $0.convert($0.bounds, to: window) } ?? .zero
            let scopeFrame = findView(withAccessibilityID: "launcher-scope-breadcrumbs", in: host.view)
                .map { $0.convert($0.bounds, to: window) }
            return (textFrame, scopeFrame)
        }

        let deepScope = CanonicalLogicalPath("/projects/tools/work/mosaico")
        let unscoped = measureInputFrame(pathScope: nil, width: 640)
        let scoped = measureInputFrame(pathScope: deepScope, width: 640)

        XCTAssertLessThanOrEqual(
            scoped.textField.minX,
            unscoped.textField.minX + 1.0,
            "Scoped input leading edge must stay at or left of unscoped input leading edge"
        )
        XCTAssertGreaterThanOrEqual(
            scoped.textField.width,
            unscoped.textField.width - 1.0,
            "Deep scope must not shrink the input width"
        )
        XCTAssertGreaterThan(
            scoped.textField.minY,
            unscoped.textField.minY,
            "Scope bar must sit above the input row, shifting the input row down"
        )
        if let scopeBarFrame = scoped.scopeBar {
            XCTAssertLessThanOrEqual(
                scopeBarFrame.maxY,
                scoped.textField.minY + 2.0,
                "Scope bar must remain vertically above the input text field"
            )
        }
    }

    func testTypedPathSearchRanksCurrentParentFolderFirstByTreeDistanceOverDistantFolder() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let entries = [
            makeEntry(path: "projects/spiti/work.md", title: "Work", updatedAt: now),
            makeEntry(path: "projects/pod0/work/full-screen-sheet-player.md", title: "Full screen sheet player", updatedAt: now),
            makeEntry(path: "projects/fava2/work/relay.md", title: "Relay", updatedAt: now),
            makeEntry(path: "projects/cauce/work/audit.md", title: "Audit", updatedAt: now),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))
        // Even if projects/spiti/work has heavy history and a home.md, projects/pod0/work must rank #1
        // when the active note is inside projects/pod0/work.
        let spitiWorkTarget = CommandTarget.openPath(CanonicalLogicalPath("/projects/spiti/work"))
        let favaWorkTarget = CommandTarget.openPath(CanonicalLogicalPath("/projects/fava2/work"))
        let history: [CommandTarget: LauncherHistoryEntry] = [
            spitiWorkTarget: LauncherHistoryEntry(target: spitiWorkTarget, useCount: 25, lastUsedAt: now),
            favaWorkTarget: LauncherHistoryEntry(target: favaWorkTarget, useCount: 5, lastUsedAt: now.addingTimeInterval(-60)),
        ]

        let results = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput("work"),
            entries: entries,
            history: history,
            activeFolder: "projects/pod0/work",
            pathCatalog: catalog
        )

        XCTAssertEqual(results.first?.target, .openPath(CanonicalLogicalPath("/projects/pod0/work")),
                       "Current parent folder must rank #1 over distant note-backed or frequently used folders")
        // Among equally distant other projects, frecency orders Spiti+ before Fava2 before Cauce.
        let folderTargets = results.compactMap(\.target)
        let spitiIdx = folderTargets.firstIndex(of: spitiWorkTarget)
        let favaIdx = folderTargets.firstIndex(of: favaWorkTarget)
        let cauceIdx = folderTargets.firstIndex(of: .openPath(CanonicalLogicalPath("/projects/cauce/work")))
        XCTAssertNotNil(spitiIdx)
        XCTAssertNotNil(favaIdx)
        XCTAssertNotNil(cauceIdx)
        if let spitiIdx, let favaIdx, let cauceIdx {
            XCTAssertLessThan(spitiIdx, favaIdx)
            XCTAssertLessThan(favaIdx, cauceIdx)
        }
    }

    func testFuzzyMatcherQualityFloorRejectsScatteredProseWhileKeepingAbbreviations() {
        let longProse = "Verify both cases from a note with linked rows. Check the source text and destination are updated properly"
        XCTAssertNil(
            QuickOpenFuzzyMatcher.match(query: "testing this", candidate: longProse),
            "Scattered subsequence across unrelated words must be rejected by the quality floor"
        )
        XCTAssertNil(
            QuickOpenFuzzyMatcher.match(query: "testing", candidate: longProse),
            "Mid-word cross-separator jumps (te..stin..g) must be rejected"
        )
        XCTAssertNil(
            QuickOpenFuzzyMatcher.match(query: "testing this", candidate: "📝 \(longProse)"),
            "Unicode path must enforce the same quality floor"
        )

        // Legitimate boundary-aligned fuzzy abbreviations and substrings still match.
        XCTAssertNotNil(QuickOpenFuzzyMatcher.match(query: "prspi", candidate: "projects/spiti+"))
        XCTAssertNotNil(QuickOpenFuzzyMatcher.match(query: "prspi", candidate: "Projects Spiti+"))
        XCTAssertNotNil(QuickOpenFuzzyMatcher.match(query: "prspi", candidate: "Projects 🏠 Spiti+"))
        XCTAssertNotNil(QuickOpenFuzzyMatcher.match(query: "pspi", candidate: "projects/spiti+"))
        XCTAssertNotNil(QuickOpenFuzzyMatcher.match(query: "ombr", candidate: "omnibar"))
        XCTAssertNotNil(QuickOpenFuzzyMatcher.match(query: "bar", candidate: "omnibar"))
        XCTAssertNotNil(QuickOpenFuzzyMatcher.match(query: "pr spi", candidate: "Projects Spiti+"))
    }

    func testRootExactLeafSearchPrefersShallowerProjectOverDeepNestedSameNameNote() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let entries = [
            makeEntry(path: "inbox.md", title: "Inbox", updatedAt: now),
            makeEntry(path: "projects/mosaico.md", title: "Mosaico", updatedAt: now),
            makeEntry(path: "projects/tts29-29er/work/mosaico.md", title: "Mosaico", updatedAt: now),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))
        let results = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput("mosaico"),
            entries: entries,
            history: [:],
            activeFolder: "",
            pathCatalog: catalog
        )
        XCTAssertEqual(
            results.first?.target,
            .openPath(CanonicalLogicalPath("/projects/mosaico")),
            "Top-level /projects/mosaico README must rank above deeply nested /projects/tts29-29er/work/mosaico when searching from root/Inbox"
        )
    }

    func testFieldWeightedRankingOrdersVisibleTitlesAboveSlugsAndCollapsesAncestorOnlyDescendants() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let entries = [
            makeEntry(path: "projects/mosaico.md", title: "Mosaico", updatedAt: now),
            makeEntry(path: "projects/mosaico/work/daemon.md", title: "Daemon", updatedAt: now),
            makeEntry(path: "projects/mosaico/work/daemon/automatic-triage.md", title: "Automatic triage of reported Mosaico errors", updatedAt: now),
            makeEntry(path: "projects/mosaico/work/sessions/preserve-parent-resume-identity.md", title: "Preserve parent resume identity", updatedAt: now),
            makeEntry(path: "projects/spiti/work/plugins/mosaico-attribution.md", title: "Attribute Spiti edits to the acting agent", updatedAt: now),
            makeEntry(path: "projects/spiti/work/plugins/mosaico-for-spiti.md", title: "Mosaico for Spiti+", updatedAt: now),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))

        let results = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput("mosaico"),
            entries: entries,
            history: [:],
            activeFolder: "",
            pathCatalog: catalog
        )
        let paths = results.compactMap(\.notePath)

        // 1. Exact project README #1, visible title prefix #2, visible title contains #3, hidden slug #4.
        XCTAssertEqual(paths.first, "projects/mosaico.md")
        let prefixIdx = paths.firstIndex(of: "projects/spiti/work/plugins/mosaico-for-spiti.md")
        let containsIdx = paths.firstIndex(of: "projects/mosaico/work/daemon/automatic-triage.md")
        let slugIdx = paths.firstIndex(of: "projects/spiti/work/plugins/mosaico-attribution.md")
        XCTAssertNotNil(prefixIdx)
        XCTAssertNotNil(containsIdx)
        XCTAssertNotNil(slugIdx)
        if let prefixIdx, let containsIdx, let slugIdx {
            XCTAssertLessThan(prefixIdx, containsIdx, "Visible title prefix must outrank visible title contains")
            XCTAssertLessThan(containsIdx, slugIdx, "Visible title contains must outrank hidden file-slug match")
        }

        // 2. Ancestor-only descendants under matched /projects/mosaico collapse out of single-token results.
        XCTAssertFalse(
            paths.contains("projects/mosaico/work/sessions/preserve-parent-resume-identity.md"),
            "Ancestor-only descendant must collapse when /projects/mosaico is already matched"
        )
        XCTAssertFalse(
            paths.contains("projects/mosaico/work/daemon.md"),
            "Ancestor-only child folder must collapse when /projects/mosaico is already matched"
        )

        // 3. Cross-segment fuzzy abbreviations and slash-qualified queries still reach descendants.
        let abbrevResults = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput("prmos"),
            entries: entries,
            history: [:],
            activeFolder: "",
            pathCatalog: catalog
        )
        XCTAssertEqual(abbrevResults.first?.notePath, "projects/mosaico.md")

        let slashResults = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput("mosaico/daemon"),
            entries: entries,
            history: [:],
            activeFolder: "",
            pathCatalog: catalog
        )
        XCTAssertTrue(slashResults.contains(where: { $0.notePath == "projects/mosaico/work/daemon.md" }))
    }

    @MainActor
    func testLauncherDispatchOutcomeToastsFailureOnlyWhenLauncherAlreadyDismissed() {
        var toasts: [String] = []
        let recordToast: (String) -> Void = { toasts.append($0) }

        let dismissedFailure = LauncherDispatchOutcome.failed("Invalid URI: /projects/foo")
            .deliver(isLauncherOpen: false, showToast: recordToast)
        XCTAssertEqual(dismissedFailure, .failed("Invalid URI: /projects/foo"))
        XCTAssertEqual(toasts, ["Invalid URI: /projects/foo"])

        let openFailure = LauncherDispatchOutcome.failed("Invalid URI: /projects/bar")
            .deliver(isLauncherOpen: true, showToast: recordToast)
        XCTAssertEqual(openFailure, .failed("Invalid URI: /projects/bar"))
        XCTAssertEqual(toasts, ["Invalid URI: /projects/foo"])

        _ = LauncherDispatchOutcome.failed("").deliver(isLauncherOpen: false, showToast: recordToast)
        _ = LauncherDispatchOutcome.dismissed.deliver(isLauncherOpen: false, showToast: recordToast)
        _ = LauncherDispatchOutcome.prompt(LauncherPresentationState()).deliver(isLauncherOpen: false, showToast: recordToast)
        XCTAssertEqual(toasts, ["Invalid URI: /projects/foo"])
    }
}
