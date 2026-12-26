import SpitiPluginKit
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class LauncherDrillDownTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-drilldown-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testCaretBoundaryArbitration() {
        // Empty query always permits both drill-in and drill-out
        XCTAssertTrue(LauncherCaretBoundary.canDrillIn(textLength: 0, selectionStart: 0, selectionEnd: 0))
        XCTAssertTrue(LauncherCaretBoundary.canDrillOut(textLength: 0, selectionStart: 0, selectionEnd: 0))

        // Caret at start of non-empty text: BOTH blocked so ← never accidentally pops scope while fixing a typo
        XCTAssertFalse(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 0, selectionEnd: 0))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 0, selectionEnd: 0))

        // Caret in middle: both blocked so text cursor moves normally
        XCTAssertFalse(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 2, selectionEnd: 2))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 2, selectionEnd: 2))

        // Caret at end: drill-in allowed, drill-out blocked
        XCTAssertTrue(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 5, selectionEnd: 5))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 5, selectionEnd: 5))

        // Non-collapsed text selection: neither drills
        XCTAssertFalse(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 0, selectionEnd: 5))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 0, selectionEnd: 5))
    }

    func testFlatTargetDispositionPickerAndPostPickerExecuteFocus() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let parentID = LauncherItem.ID.command(.command(id: CommandID.newNote), typedTitle: nil)
        var session = LauncherCommandOptionsSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote, boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")]),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")],
            dispositionSupport: .allPaneTargets(default: .currentPane),
            parentLauncherItemID: parentID,
            textParameterID: NewNoteCommandArgs.title
        )

        // Root tier shows Execute, Target (with Current Pane badge), and New Note parameters
        let rootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let targetRow = try XCTUnwrap(rootRows.first(where: { $0.id == LauncherCommandOptionsSession.targetRowID }))
        XCTAssertEqual(targetRow.valueBadge, "Current Pane")
        XCTAssertTrue(targetRow.hasChildren)

        // Drill into Target -> flat list directly exposes all splits with no nested Split sub-tier
        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        XCTAssertEqual(session.currentTier, .target)

        let targetRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(
            targetRows.map(\.title),
            ["Current Pane", "New Tab", "Background Tab", "Split Right", "Split Left", "Split Below", "Split Above", "New Window"]
        )
        XCTAssertTrue(targetRows.allSatisfy { !$0.hasChildren })

        // Filtering flat list directly finds Split Below in 1 step
        let filtered = session.rows(query: "below", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(filtered.map(\.title), ["Split Below"])

        // Selecting Split Below returns to root with Execute highlighted (so Return runs immediately)
        let belowRow = try XCTUnwrap(filtered.first)
        XCTAssertEqual(session.drillIn(row: belowRow, allowExecute: false), .updatedValue)
        XCTAssertEqual(session.currentTier, .root)
        XCTAssertEqual(session.selectedRowID, LauncherCommandOptionsSession.executeRowID)
        XCTAssertEqual(session.selectedDisposition, .split(.down))

        // applyAndExecute on a dispositionLeaf preserves the explicitly chosen disposition
        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        let rightRow = try XCTUnwrap(targetRows.first(where: { $0.title == "Split Right" }))
        let quickExec = session.applyAndExecute(row: rightRow)
        XCTAssertTrue(quickExec.shouldExecute)
        XCTAssertEqual(quickExec.resolvedDisposition, .split(.right))
        XCTAssertEqual(session.selectedDisposition, .split(.right))

        // Backing out from root exits session and restores parent launcher item
        XCTAssertEqual(session.drillOut(), .exitedSession(parentItemID: parentID))
    }

    func testSaveAsCommandBuildsNamedSavedPipelineWithSplitHeightAndAskSlots() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        var session = LauncherCommandOptionsSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            boundArguments: [
                NewNoteCommandArgs.directory: .string("/project/bugs"),
                NewNoteCommandArgs.template: .string("/templates/bug"),
            ],
            dispositionSupport: .allPaneTargets(default: .currentPane),
            initialDisposition: .split(.down, size: .pixels(100)),
            canSaveAsCommand: true
        )

        let rootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let saveRow = try XCTUnwrap(rootRows.first(where: { $0.id == LauncherCommandOptionsSession.saveAsCommandRowID }))
        XCTAssertEqual(session.drillIn(row: saveRow, allowExecute: false), .drilled)
        XCTAssertEqual(session.currentTier, .saveTitle)
        XCTAssertTrue(session.isEditingSaveTitle)

        XCTAssertEqual(
            session.commitSaveTitle(value: "Report Bug", fallbackTitle: "New Note"),
            .savePipeline(title: "Report Bug")
        )
        let pipeline = session.makeSavedPipeline(title: "Report Bug")
        XCTAssertEqual(pipeline.title, "Report Bug")
        XCTAssertEqual(pipeline.steps.count, 1)
        let step = try XCTUnwrap(pipeline.steps.first)
        XCTAssertEqual(step.commandID, CommandID.newNote)
        XCTAssertEqual(step.arguments[NewNoteCommandArgs.directory], .literal(.string("/project/bugs")))
        XCTAssertEqual(step.arguments[NewNoteCommandArgs.template], .literal(.string("/templates/bug")))
        XCTAssertNil(step.arguments[NewNoteCommandArgs.title])
        XCTAssertEqual(step.disposition, .split(.down, size: .pixels(100)))

        // Lossless Codable round-trip preserves exact pixel height & 1/3 fraction presets
        let data = try JSONEncoder().encode(pipeline)
        let decoded = try JSONDecoder().decode(CommandPipeline.self, from: data)
        XCTAssertEqual(decoded.steps.first?.disposition, .split(.down, size: .pixels(100)))

        let thirdDisp = OpenDisposition.split(.right, size: .fraction(1.0 / 3.0))
        let thirdData = try JSONEncoder().encode(thirdDisp)
        let decodedThird = try JSONDecoder().decode(OpenDisposition.self, from: thirdData)
        XCTAssertEqual(decodedThird, thirdDisp)
        XCTAssertTrue(SplitPaneSize.presets.contains(where: { $0.size == decodedThird.splitSize }))

        // Absolute leading / path resolves from workspace root regardless of current scope
        XCTAssertEqual(
            CanonicalLogicalPath.resolvedPromptPath(
                scopePath: CanonicalLogicalPath("/notes/daily"),
                input: "/project/bugs"
            ),
            CanonicalLogicalPath("/project/bugs")
        )
        XCTAssertEqual(
            CanonicalLogicalPath.resolvedPromptPath(
                scopePath: CanonicalLogicalPath("/notes/daily"),
                input: "sub"
            ),
            CanonicalLogicalPath("/notes/daily/sub")
        )

        // Unbound optional .path parameter offers "Ask on run" directly so it can be saved as .ask
        var unboundSession = LauncherCommandOptionsSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            dispositionSupport: .allPaneTargets(default: .currentPane),
            canSaveAsCommand: true
        )
        let folderRow = try XCTUnwrap(
            unboundSession.rows(query: "", catalog: store.commandCatalog, completions: [])
                .first(where: { $0.id == "option.param.\(NewNoteCommandArgs.directory)" })
        )
        XCTAssertEqual(unboundSession.drillIn(row: folderRow, allowExecute: false), .drilled)
        let askRow = try XCTUnwrap(
            unboundSession.rows(query: "", catalog: store.commandCatalog, completions: [])
                .first(where: { $0.kind == .clearParameter(parameterID: NewNoteCommandArgs.directory) })
        )
        XCTAssertEqual(askRow.title, "Ask on run")
        XCTAssertEqual(unboundSession.drillIn(row: askRow, allowExecute: false), .updatedValue)
        let askPipeline = unboundSession.makeSavedPipeline(title: "Ask Folder Note")
        XCTAssertEqual(askPipeline.steps.first?.arguments[NewNoteCommandArgs.directory], .ask)
    }

    func testTabEntersSubtreeWhileRightArrowEntersActionsDirectly() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/mosaico/README.md", text: "# Mosaico\n")
        store.edit("projects/mosaico/work/README.md", text: "# Work\n")
        store.edit("projects/mosaico/work/spec.md", text: "# Spec\n")
        try store.reload()

        let entries = store.index.entries.filter(\.isDiscoveryAdmitted)
        let parents = LauncherRanker.visibleParentScopes(from: entries, includeHidden: false, pathCatalog: store.pathCatalog)
        let workPath = CanonicalLogicalPath("/projects/mosaico/work")
        let workItem = LauncherItem(
            kind: .folder(path: "projects/mosaico/work"),
            target: .path(workPath)
        )

        XCTAssertEqual(
            LauncherRanker.tabTransition(for: workItem, currentScope: nil, isParameterizedCommand: false, visibleParentScopes: parents, pathCatalog: store.pathCatalog, mode: .tab),
            .enterSubtree(workPath)
        )
        XCTAssertEqual(
            LauncherRanker.tabTransition(for: workItem, currentScope: nil, isParameterizedCommand: false, visibleParentScopes: parents, pathCatalog: store.pathCatalog, mode: .rightArrow),
            .lockTargetActions(workPath)
        )
    }

    func testPopTopContextStepsBackMultiStepCompositionAndClearsLockedDisposition() {
        let step0 = LauncherCompositionStep(
            canonicalCommandID: "step.zero",
            title: "Step 0",
            baseParameters: [PluginCommandParameter(id: "a", placeholder: "a", kind: .text)],
            boundArguments: ["a": .literal(.string("ok"))],
            activeParameterIndex: 0
        )
        let step1 = LauncherCompositionStep(
            canonicalCommandID: "step.one",
            title: "Step 1",
            baseParameters: [PluginCommandParameter(id: "b", placeholder: "b", kind: .text)],
            boundArguments: [:],
            activeParameterIndex: 0
        )
        var state = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .paths, pathScope: nil, query: ""),
            composition: LauncherPipelineComposition(steps: [step0, step1], activeStepIndex: 1),
            lockedDisposition: .newTab
        )

        // Step 2 Backspace steps back to Step 1 instead of wiping composition
        let firstPop = state.popTopContext(activeScope: nil, hasVisibleDescendants: false)
        if case .updatedComposition(let comp) = firstPop {
            XCTAssertEqual(comp.activeStepIndex, 0)
        } else {
            XCTFail("Expected step-back to step 0, got \(firstPop)")
        }
        // Next pop exits composition
        XCTAssertEqual(state.popTopContext(activeScope: nil, hasVisibleDescendants: false), .exitedComposition)
        XCTAssertNil(state.composition)
        // Next pop clears lockedDisposition (.newTab)
        XCTAssertTrue(state.hasActiveHeaderContext)
        XCTAssertEqual(state.popTopContext(activeScope: nil, hasVisibleDescendants: false), .clearedLockedDisposition)
        XCTAssertFalse(state.hasActiveHeaderContext)
    }

    func testMatchingAutoBindingsFallsBackToMayBeMissingTypedOutputs() {
        let upstream = [
            PipelineUpstreamField(
                stepIndex: 0,
                commandTitle: "Mosaico Send",
                field: PluginCommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true)
            )
        ]
        let bindings = BuiltInExecutableCommands.openURI.matchingAutoBindings(from: upstream)
        XCTAssertEqual(bindings[OpenURIArguments.Parameter.uri.rawValue], CommandStepArgument.output(stepIndex: 0, field: "uri"))
    }

    func testMountedUnifiedHeaderAndNativeListOptionsHierarchy() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")
        try store.reload()

        func findView<T: UIView>(ofType type: T.Type, in root: UIView) -> T? {
            if let match = root as? T { return match }
            for sub in root.subviews {
                if let found = findView(ofType: type, in: sub) { return found }
            }
            return nil
        }

        func findAccessibilityID(_ id: String, in root: UIView) -> UIView? {
            if root.accessibilityIdentifier == id { return root }
            for sub in root.subviews {
                if let found = findAccessibilityID(id, in: sub) { return found }
            }
            return nil
        }

        // 1. Root state mounts native Menu UIButton (`launcher-view-switcher`) when Row 1 is inactive
        var rootState = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .recent, pathScope: nil, query: "")
        )
        let rootHost = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: Binding(get: { rootState }, set: { rootState = $0 }),
                onOpenNote: { _, _ in },
                onCreateNote: { _, _ in },
                onOpenURLAction: { _, _, _ in },
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in nil },
                onRunCommand: { _, _, _ in },
                onRunComposedCommand: { _, _ in },
                onDismiss: {}
            )
        )
        let rootWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        rootWindow.rootViewController = rootHost
        rootWindow.makeKeyAndVisible()
        rootHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        func findMenuButton(in root: UIView) -> UIButton? {
            if let btn = root as? UIButton, btn.menu != nil { return btn }
            for sub in root.subviews {
                if let found = findMenuButton(in: sub) { return found }
            }
            return nil
        }
        XCTAssertNotNil(findMenuButton(in: rootHost.view), "Native Menu UIButton (`launcher-view-switcher`) must be mounted at root")

        // 2. Locked disposition (⌘T) mounts non-UICollectionView UIScrollView in Row 1 above full-width UITextField and hides view switcher
        var state = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .paths, pathScope: nil, query: ""),
            lockedDisposition: .newTab
        )
        let binding = Binding(get: { state }, set: { state = $0 })
        let host = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: binding,
                onOpenNote: { _, _ in },
                onCreateNote: { _, _ in },
                onOpenURLAction: { _, _, _ in },
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in nil },
                onRunCommand: { _, _, _ in },
                onRunComposedCommand: { _, _ in },
                onDismiss: {}
            )
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findNonCollectionScrollView(in root: UIView) -> UIScrollView? {
            if let sv = root as? UIScrollView, !(root is UICollectionView) { return sv }
            for sub in root.subviews {
                if let found = findNonCollectionScrollView(in: sub) { return found }
            }
            return nil
        }

        XCTAssertNotNil(findView(ofType: UITextField.self, in: host.view), "Omnibar must mount native UITextField")
        XCTAssertNotNil(findNonCollectionScrollView(in: host.view), "Row 1 context bar must mount a dedicated non-UICollectionView UIScrollView")
        XCTAssertNil(findAccessibilityID("launcher-view-switcher", in: host.view), "View switcher must hide when Row 1 is active")

        // 3. Command options list mounts real native UIKit list container (UICollectionView + UICollectionViewListCell + selection)
        let optionsSession = LauncherCommandOptionsSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            dispositionSupport: .allPaneTargets(default: .currentPane)
        )
        let rows = optionsSession.rows(query: "", catalog: store.commandCatalog, completions: [])
        let listHost = UIHostingController(
            rootView: LauncherCommandOptionsListView(
                session: optionsSession,
                rows: rows,
                selectedRowID: optionsSession.selectedRowID,
                isLoadingCompletions: false,
                onSelectRow: { _ in }
            )
        )
        let listWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        listWindow.rootViewController = listHost
        listWindow.makeKeyAndVisible()
        listHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let collectionView = findView(ofType: UICollectionView.self, in: listHost.view)
        XCTAssertNotNil(collectionView, "LauncherCommandOptionsListView must mount native SwiftUI.List (UICollectionView)")
        XCTAssertNotNil(findView(ofType: UICollectionViewListCell.self, in: listHost.view), "SwiftUI.List must mount native UICollectionViewListCell rows")
        XCTAssertEqual(collectionView?.indexPathsForSelectedItems?.count, 1, "Native List(selection:) must maintain exactly one selected row")
    }

    func testCanonicalLayoutSwitchCommandCompletesAndFormats() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        let workID = WorkspaceLayoutID(rawValue: "work")
        try store.upsertLayout(
            WorkspaceLayoutDefinition(id: workID, order: 1, name: "Work", icon: "💼", rootPaths: ["/projects"], pinnedPaths: [])
        )

        let descriptor = try XCTUnwrap(store.commandCatalog.command(id: CommandID.layoutSwitch))
        XCTAssertEqual(descriptor.parameters.count, 1)
        XCTAssertEqual(descriptor.parameters[0].id, LayoutSwitchArgs.layout)
        XCTAssertFalse(descriptor.parameters[0].isOptional)
        XCTAssertTrue(store.commandCatalog.isParameterized(.command(id: CommandID.layoutSwitch)))

        let completions = await store.commandCatalog.completeArgument(
            canonicalCommandID: CommandID.layoutSwitch,
            parameterID: LayoutSwitchArgs.layout,
            query: "work",
            boundArguments: [:]
        )
        XCTAssertEqual(completions.map(\.id), ["work"])

        let formatted = store.commandCatalog.formattedTitle(
            canonicalCommandID: CommandID.layoutSwitch,
            boundArguments: [LayoutSwitchArgs.layout: .string("work")]
        )
        XCTAssertEqual(formatted, "Layout: Switch to 💼 Work")
    }

    func testProspectiveCreatePathOptionsExposesFlatTargetPicker() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        var session = LauncherCommandOptionsSession(
            commandID: "workspace.create-note-at-path",
            title: "Open hello",
            systemImage: "doc.badge.plus",
            footerVerb: "open",
            baseTarget: .path(CanonicalLogicalPath("/projects/spiti/hello")),
            parameters: [],
            dispositionSupport: .allPaneTargets(default: .currentPane),
            createPath: "projects/spiti/hello.md"
        )
        let rootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let targetRow = try XCTUnwrap(rootRows.first(where: { $0.id == LauncherCommandOptionsSession.targetRowID }))
        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        let targetRows = session.rows(query: "split right", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(targetRows.map(\.title), ["Split Right"])
        XCTAssertEqual(session.createPath, "projects/spiti/hello.md")
    }

    func testClearingFolderParameterUpdatesDisplayTitleAndPromptsOnRun() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        _ = try store.createNote(atLogicalPath: "/projects/pod0/README", content: "# Pod0\n")

        var session = LauncherCommandOptionsSession(
            commandID: CommandID.newNote,
            title: "New Bug report in Projects › Pod0",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            boundArguments: [
                NewNoteCommandArgs.template: .string("Bug report"),
                NewNoteCommandArgs.directory: .string("/projects/pod0")
            ],
            dispositionSupport: .allPaneTargets(default: .currentPane)
        )

        // 1. Folder badge uses breadcrumb display path instead of raw "/projects/pod0"
        let initialRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let folderRow = try XCTUnwrap(initialRows.first(where: { $0.id == "option.param.\(NewNoteCommandArgs.directory)" }))
        XCTAssertEqual(folderRow.valueBadge, "Projects › Pod0")
        XCTAssertEqual(session.resolvedTitle(catalog: store.commandCatalog), "New Bug report in Projects › Pod0")

        // 2. Clearing Folder marks it Ask on run and immediately updates resolvedTitle
        XCTAssertEqual(session.drillIn(row: folderRow, allowExecute: false), .drilled)
        let folderPickerRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let clearRow = try XCTUnwrap(folderPickerRows.first(where: { $0.id == "param.clear.\(NewNoteCommandArgs.directory)" }))
        XCTAssertEqual(clearRow.title, "Ask on run (Clear)")
        XCTAssertEqual(session.drillIn(row: clearRow, allowExecute: false), .updatedValue)

        XCTAssertNil(session.boundArguments[NewNoteCommandArgs.directory])
        XCTAssertEqual(session.firstAskParameterID, NewNoteCommandArgs.directory)
        XCTAssertEqual(session.resolvedTitle(catalog: store.commandCatalog), "New Bug report")
        let updatedRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let updatedFolderRow = try XCTUnwrap(updatedRows.first(where: { $0.id == "option.param.\(NewNoteCommandArgs.directory)" }))
        XCTAssertEqual(updatedFolderRow.valueBadge, "Ask on run")

        // 3. When prompted on run, choosing a folder clears askParameters and auto-executes
        session.executeAfterNextPick = true
        session.tierStack = [.root, .parameter(NewNoteCommandArgs.directory)]
        let pickRow = LauncherOptionRow(
            id: "param.choice.directory./projects/spiti",
            title: "Spiti+",
            subtitle: "/projects/spiti",
            systemImage: "folder",
            valueBadge: nil,
            hasChildren: false,
            isSelectedValue: false,
            kind: .parameterCompletion(parameterID: NewNoteCommandArgs.directory, value: "/projects/spiti")
        )
        XCTAssertEqual(session.drillIn(row: pickRow, allowExecute: false), .execute)
        XCTAssertNil(session.firstAskParameterID)
        XCTAssertEqual(session.boundArguments[NewNoteCommandArgs.directory]?.stringValue, "/projects/spiti")
    }

    func testSplitSizeBelongsToOpenDispositionAndCommandOptions() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        // 1. Wire parsing and formatting on OpenDisposition
        XCTAssertEqual(OpenDisposition(wireValue: "split-right:33%"), .split(.right, size: .fraction(0.33)))
        XCTAssertEqual(OpenDisposition(wireValue: "split-down:300px"), .split(.down, size: .pixels(300)))
        XCTAssertEqual(OpenDisposition.split(.right, size: .pixels(360)).wireValue, "split-right:360px")
        XCTAssertNil(OpenDisposition(wireValue: "new-tab:33%"))

        // 2. Command Options hides Split Width/Height until a split target is selected
        var session = LauncherCommandOptionsSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            dispositionSupport: .allPaneTargets(default: .currentPane)
        )
        let initialRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertNil(initialRows.first(where: { $0.id == LauncherCommandOptionsSession.splitSizeRowID }))

        // 3. Selecting Split Right reveals Split Width; typing "360px" sets custom pixel width
        let targetRow = try XCTUnwrap(initialRows.first(where: { $0.id == LauncherCommandOptionsSession.targetRowID }))
        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        let splitRightRow = try XCTUnwrap(
            session.rows(query: "split right", catalog: store.commandCatalog, completions: []).first
        )
        XCTAssertEqual(session.drillIn(row: splitRightRow, allowExecute: false), .updatedValue)

        let afterSplitRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let sizeRow = try XCTUnwrap(afterSplitRows.first(where: { $0.id == LauncherCommandOptionsSession.splitSizeRowID }))
        XCTAssertEqual(sizeRow.title, "Split Width")
        XCTAssertEqual(sizeRow.valueBadge, "50% (Default)")

        XCTAssertEqual(session.drillIn(row: sizeRow, allowExecute: false), .drilled)
        let customRows = session.rows(query: "360px", catalog: store.commandCatalog, completions: [])
        let customRow = try XCTUnwrap(customRows.first)
        XCTAssertEqual(customRow.title, "Set Width to 360px")
        XCTAssertEqual(session.drillIn(row: customRow, allowExecute: false), .updatedValue)
        XCTAssertEqual(session.selectedDisposition, .split(.right, size: .pixels(360)))

        let updatedRootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(
            updatedRootRows.first(where: { $0.id == LauncherCommandOptionsSession.targetRowID })?.valueBadge,
            "Split Right · 360px"
        )
        XCTAssertEqual(
            updatedRootRows.first(where: { $0.id == LauncherCommandOptionsSession.splitSizeRowID })?.valueBadge,
            "360px"
        )

        // 4. Switching to Split Below switches the option row to Split Height and resets width pixels
        let targetRow2 = try XCTUnwrap(updatedRootRows.first(where: { $0.id == LauncherCommandOptionsSession.targetRowID }))
        XCTAssertEqual(session.drillIn(row: targetRow2, allowExecute: false), .drilled)
        let splitBelowRow = try XCTUnwrap(
            session.rows(query: "split below", catalog: store.commandCatalog, completions: []).first
        )
        XCTAssertEqual(session.drillIn(row: splitBelowRow, allowExecute: false), .updatedValue)
        XCTAssertEqual(session.selectedDisposition, .split(.down, size: nil))
        let heightRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(
            heightRows.first(where: { $0.id == LauncherCommandOptionsSession.splitSizeRowID })?.title,
            "Split Height"
        )
    }
}
