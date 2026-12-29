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
        XCTAssertTrue(LauncherCaretBoundary.canDrillIn(textLength: 0, selectionStart: 0, selectionEnd: 0))
        XCTAssertTrue(LauncherCaretBoundary.canDrillOut(textLength: 0, selectionStart: 0, selectionEnd: 0))

        XCTAssertFalse(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 0, selectionEnd: 0))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 0, selectionEnd: 0))

        XCTAssertFalse(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 2, selectionEnd: 2))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 2, selectionEnd: 2))

        XCTAssertTrue(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 5, selectionEnd: 5))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 5, selectionEnd: 5))

        XCTAssertFalse(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 0, selectionEnd: 5))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 0, selectionEnd: 5))
    }

    func testUniformDispositionParameterPickerAndPostPickerExecuteFocus() throws {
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
            parentLauncherItemID: parentID,
            textParameterID: NewNoteCommandArgs.title
        )

        let dispRowID = "option.param.\(CommandParameterID.disposition)"
        let rootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let targetRow = try XCTUnwrap(rootRows.first(where: { $0.id == dispRowID }))
        XCTAssertEqual(targetRow.valueBadge, "Current Pane")
        XCTAssertTrue(targetRow.hasChildren)

        // Drill into disposition parameter -> generic .parameter("disposition") tier
        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        XCTAssertEqual(session.currentTier, .parameter(CommandParameterID.disposition))

        let targetRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(
            targetRows.map(\.title),
            ["Current Pane", "New Tab", "Background Tab", "Split Right", "Split Left", "Split Below", "Split Above", "New Window"]
        )
        XCTAssertTrue(targetRows.allSatisfy { !$0.hasChildren })

        let filtered = session.rows(query: "below", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(filtered.map(\.title), ["Split Below"])

        let belowRow = try XCTUnwrap(filtered.first)
        XCTAssertEqual(session.drillIn(row: belowRow, allowExecute: false), .updatedValue)
        XCTAssertEqual(session.currentTier, .root)
        XCTAssertEqual(session.selectedRowID, LauncherCommandOptionsSession.executeRowID)
        XCTAssertEqual(session.boundArguments[CommandParameterID.disposition], .string(OpenDisposition.splitDown.wireValue))

        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        let rightRow = try XCTUnwrap(targetRows.first(where: { $0.title == "Split Right" }))
        XCTAssertTrue(session.applyAndExecute(row: rightRow))
        XCTAssertEqual(session.boundArguments[CommandParameterID.disposition], .string(OpenDisposition.splitRight.wireValue))

        XCTAssertEqual(session.drillOut(), .exitedSession(parentItemID: parentID))
    }

    func testSaveAsCommandBuildsNamedSavedPipelineWithSplitSizeAndAskSlots() throws {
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
                CommandParameterID.disposition: .string(OpenDisposition.splitDown.wireValue),
                CommandParameterID.splitSize: .string("100px"),
            ],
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
        XCTAssertEqual(step.arguments[CommandParameterID.disposition], .literal(.string("split-down")))
        XCTAssertEqual(step.arguments[CommandParameterID.splitSize], .literal(.string("100px")))

        let data = try JSONEncoder().encode(pipeline)
        let decoded = try JSONDecoder().decode(CommandPipeline.self, from: data)
        XCTAssertEqual(decoded.steps.first?.arguments[CommandParameterID.disposition], .literal(.string("split-down")))
        XCTAssertEqual(decoded.steps.first?.arguments[CommandParameterID.splitSize], .literal(.string("100px")))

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

        var unboundSession = LauncherCommandOptionsSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters,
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
            target: .openPath(workPath)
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

    func testPopTopContextStepsBackMultiStepCompositionAndClearsDefaultOverrides() {
        let step0 = LauncherCompositionStep(
            canonicalCommandID: "step.zero",
            title: "Step 0",
            baseParameters: [CommandParameter(id: "a", placeholder: "a", kind: .text)],
            boundArguments: ["a": .literal(.string("ok"))],
            activeParameterIndex: 0
        )
        let step1 = LauncherCompositionStep(
            canonicalCommandID: "step.one",
            title: "Step 1",
            baseParameters: [CommandParameter(id: "b", placeholder: "b", kind: .text)],
            boundArguments: [:],
            activeParameterIndex: 0
        )
        var state = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .paths, pathScope: nil, query: ""),
            composition: LauncherPipelineComposition(steps: [step0, step1], activeStepIndex: 1),
            defaultParameterOverrides: [.disposition: .string(OpenDisposition.newTab.wireValue)]
        )

        let firstPop = state.popTopContext(activeScope: nil, hasVisibleDescendants: false)
        if case .updatedComposition(let comp) = firstPop {
            XCTAssertEqual(comp.activeStepIndex, 0)
        } else {
            XCTFail("Expected step-back to step 0, got \(firstPop)")
        }
        XCTAssertEqual(state.popTopContext(activeScope: nil, hasVisibleDescendants: false), .exitedComposition)
        XCTAssertNil(state.composition)
        XCTAssertTrue(state.hasActiveHeaderContext)
        XCTAssertEqual(state.popTopContext(activeScope: nil, hasVisibleDescendants: false), .clearedDefaultParameterOverrides)
        XCTAssertFalse(state.hasActiveHeaderContext)
        XCTAssertTrue(state.defaultParameterOverrides.isEmpty)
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

        // 1. Root state mounts native Menu UIButton (`launcher-view-switcher`)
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
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in nil },
                onDispatch: { _ in .dismissed },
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

        // 2. ⌘T defaultParameterOverrides mounts Row 1 UIScrollView above UITextField and hides view switcher
        var state = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .paths, pathScope: nil, query: ""),
            defaultParameterOverrides: [.disposition: .string(OpenDisposition.newTab.wireValue)]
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
            parameters: BuiltInExecutableCommands.newNote.parameters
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

        let completions = await store.commandCatalog.completeArgument(
            canonicalCommandID: CommandID.layoutSwitch,
            parameter: descriptor.parameters[0],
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

    func testProspectiveCreatePathOptionsExposesUniformDispositionPicker() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let boundArgs: [String: CommandValue] = ["uri": .string("/projects/spiti/hello")]
        var session = LauncherCommandOptionsSession(
            commandID: CommandID.openURI,
            title: "Open hello",
            systemImage: "doc.badge.plus",
            footerVerb: "open",
            baseTarget: .openPath(CanonicalLogicalPath("/projects/spiti/hello")),
            parameters: store.commandCatalog.parameters(forCommandID: CommandID.openURI, boundArguments: boundArgs),
            boundArguments: boundArgs
        )
        let rootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let targetRow = try XCTUnwrap(rootRows.first(where: { $0.id == "option.param.\(CommandParameterID.disposition)" }))
        XCTAssertEqual(targetRow.valueBadge, "Current Pane")
        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        let targetRows = session.rows(query: "split right", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(targetRows.map(\.title), ["Split Right"])
        XCTAssertTrue(session.rows(query: "external", catalog: store.commandCatalog, completions: []).isEmpty)
        XCTAssertEqual(session.boundArguments["uri"], .string("/projects/spiti/hello"))
    }

    func testOpenURIOptionsAdaptDispositionCapabilitiesToBoundURLScheme() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        // Web URL defaults to New Tab and includes External Browser.
        let webArgs: [String: CommandValue] = ["uri": .string("https://example.com")]
        var webSession = LauncherCommandOptionsSession(
            commandID: CommandID.openURI,
            title: "Open in Spiti+ Browser",
            systemImage: "globe",
            footerVerb: "open",
            baseTarget: .openURI("https://example.com"),
            parameters: store.commandCatalog.parameters(forCommandID: CommandID.openURI, boundArguments: webArgs),
            boundArguments: webArgs
        )
        let webRootRows = webSession.rows(query: "", catalog: store.commandCatalog, completions: [])
        let webTargetRow = try XCTUnwrap(webRootRows.first(where: { $0.id == "option.param.\(CommandParameterID.disposition)" }))
        XCTAssertEqual(webTargetRow.valueBadge, "New Tab")
        XCTAssertEqual(webSession.drillIn(row: webTargetRow, allowExecute: false), .drilled)
        let externalRows = webSession.rows(query: "external", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(externalRows.map(\.title), ["External Browser"])

        // System-only URL (mailto:) only allows External Browser.
        let mailArgs: [String: CommandValue] = ["uri": .string("mailto:hello@example.com")]
        var mailSession = LauncherCommandOptionsSession(
            commandID: CommandID.openURI,
            title: "Open with System",
            systemImage: "arrow.up.right.square",
            footerVerb: "open",
            baseTarget: .openURI("mailto:hello@example.com"),
            parameters: store.commandCatalog.parameters(forCommandID: CommandID.openURI, boundArguments: mailArgs),
            boundArguments: mailArgs
        )
        let mailRootRows = mailSession.rows(query: "", catalog: store.commandCatalog, completions: [])
        let mailTargetRow = try XCTUnwrap(mailRootRows.first(where: { $0.id == "option.param.\(CommandParameterID.disposition)" }))
        XCTAssertEqual(mailTargetRow.valueBadge, "External Browser")
        XCTAssertEqual(mailSession.drillIn(row: mailTargetRow, allowExecute: false), .drilled)
        let mailChoices = mailSession.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(mailChoices.map(\.title), ["External Browser"])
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
            ]
        )

        let initialRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let folderRow = try XCTUnwrap(initialRows.first(where: { $0.id == "option.param.\(NewNoteCommandArgs.directory)" }))
        XCTAssertEqual(folderRow.valueBadge, "Projects › Pod0")
        XCTAssertEqual(session.resolvedTitle(catalog: store.commandCatalog), "New Bug report in Projects › Pod0")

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

    func testSplitSizeIsLayer1DynamicParameterOfDispositionAndPrunesOnNonSplit() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let dispRowID = "option.param.\(CommandParameterID.disposition)"
        let sizeRowID = "option.param.\(CommandParameterID.splitSize)"

        // 1. Command Options hides Split Width/Height until a split target is selected
        var session = LauncherCommandOptionsSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters
        )
        let initialRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertNil(initialRows.first(where: { $0.id == sizeRowID }))

        // 2. Selecting Split Right reveals Layer-1 dynamic Split Width parameter; setting 33% binds split-size
        let targetRow = try XCTUnwrap(initialRows.first(where: { $0.id == dispRowID }))
        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        let splitRightRow = try XCTUnwrap(
            session.rows(query: "split right", catalog: store.commandCatalog, completions: []).first
        )
        XCTAssertEqual(session.drillIn(row: splitRightRow, allowExecute: false), .updatedValue)

        let afterSplitRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let sizeRow = try XCTUnwrap(afterSplitRows.first(where: { $0.id == sizeRowID }))
        XCTAssertEqual(sizeRow.title, "Width")

        XCTAssertEqual(session.drillIn(row: sizeRow, allowExecute: false), .drilled)
        XCTAssertEqual(session.currentTier, .parameter(CommandParameterID.splitSize))
        let customRows = session.rows(query: "360px", catalog: store.commandCatalog, completions: [])
        let customRow = try XCTUnwrap(customRows.first)
        XCTAssertEqual(session.drillIn(row: customRow, allowExecute: false), .updatedValue)
        XCTAssertEqual(session.boundArguments[CommandParameterID.splitSize], .string("360px"))

        // 3. Switching to New Tab prunes split-size automatically via ParameterTypeRegistry provenance
        let updatedRootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let targetRow2 = try XCTUnwrap(updatedRootRows.first(where: { $0.id == dispRowID }))
        XCTAssertEqual(session.drillIn(row: targetRow2, allowExecute: false), .drilled)
        let newTabRow = try XCTUnwrap(
            session.rows(query: "new tab", catalog: store.commandCatalog, completions: []).first
        )
        XCTAssertEqual(session.drillIn(row: newTabRow, allowExecute: false), .updatedValue)
        XCTAssertNil(session.boundArguments[CommandParameterID.splitSize])
        let afterNewTabRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertNil(afterNewTabRows.first(where: { $0.id == sizeRowID }))
    }
}
