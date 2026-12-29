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

        let parentID = LauncherItem.ID.command(.command(id: CommandID.newNote))
        var session = LauncherCommandSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote, boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")]),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")],
            parentLauncherItemID: parentID
        )

        let dispRowID = "option.param.\(CommandParameterID.disposition)"
        let rootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertFalse(rootRows.contains(where: { $0.id == "option.execute" }), "Duplicate execute row must be removed")
        let targetRow = try XCTUnwrap(rootRows.first(where: { $0.id == dispRowID }))
        XCTAssertEqual(targetRow.valueBadge, "Current Pane")
        XCTAssertTrue(targetRow.hasChildren)

        // Drill into disposition parameter -> generic .parameterValue tier
        XCTAssertEqual(session.activate(row: targetRow, via: .drillIn), .drilled)
        XCTAssertEqual(session.mode, .parameterValue(parameterID: CommandParameterID.disposition, executeWhenReady: false))

        let targetRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(
            targetRows.map(\.title),
            ["Current Pane", "New Tab", "Background Tab", "Split Right", "Split Left", "Split Below", "Split Above", "New Window"]
        )
        // Split variants are drillable (hasChildren == true); non-split variants are leaf choices.
        for row in targetRows {
            let isSplit = ["Split Right", "Split Left", "Split Below", "Split Above"].contains(row.title)
            XCTAssertEqual(row.hasChildren, isSplit, "Unexpected hasChildren for \(row.title)")
        }

        let filtered = session.rows(query: "below", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(filtered.map(\.title), ["Split Below"])

        // Return (.select) on Split Below selects it at default size and returns to .parameterList on Target.
        let belowRow = try XCTUnwrap(filtered.first)
        XCTAssertEqual(session.activate(row: belowRow, via: .select), .updatedValue(refreshSelectorID: nil))
        XCTAssertEqual(session.mode, .parameterList)
        XCTAssertEqual(session.selectedRowID, dispRowID)
        XCTAssertEqual(session.boundArguments[CommandParameterID.disposition], .string(Disposition.splitDown.wireValue))

        XCTAssertEqual(session.activate(row: targetRow, via: .drillIn), .drilled)
        let rightRow = try XCTUnwrap(targetRows.first(where: { $0.title == "Split Right" }))
        XCTAssertTrue(session.applyAndExecute(row: rightRow).shouldExecute)
        XCTAssertEqual(session.boundArguments[CommandParameterID.disposition], .string(Disposition.splitRight.wireValue))

        XCTAssertEqual(session.drillOut(), .exitedSession(parentItemID: parentID))
    }

    func testSaveAsCommandBuildsNamedSavedPipelineWithSplitSizeAndUnboundPartialParameters() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        var session = LauncherCommandSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            boundArguments: [
                NewNoteCommandArgs.directory: .string("/project/bugs"),
                NewNoteCommandArgs.template: .string("/templates/bug"),
                CommandParameterID.disposition: .string(Disposition.splitDown(.pixels(100)).wireValue),
            ],
            canSaveAsCommand: true
        )

        let rootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let saveRow = try XCTUnwrap(rootRows.first(where: { $0.id == LauncherCommandSession.saveAsCommandRowID }))
        XCTAssertEqual(session.activate(row: saveRow, via: .drillIn), .drilled)
        XCTAssertEqual(session.mode, .saveTitle)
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
        XCTAssertEqual(step.arguments[CommandParameterID.disposition], .literal(.string("split-down:100px")))

        let data = try JSONEncoder().encode(pipeline)
        let decoded = try JSONDecoder().decode(CommandPipeline.self, from: data)
        XCTAssertEqual(decoded.steps.first?.arguments[CommandParameterID.disposition], .literal(.string("split-down:100px")))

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

        // Saving a partially bound required-parameter command keeps the missing parameter unset (nil).
        let partialSession = LauncherCommandSession(
            commandID: CommandID.openURI,
            title: "Open",
            systemImage: "arrow.up.forward.app",
            footerVerb: "open",
            baseTarget: .command(id: CommandID.openURI),
            parameters: BuiltInExecutableCommands.openURI.parameters,
            boundArguments: [CommandParameterID.disposition: .string(Disposition.splitRight.wireValue)],
            canSaveAsCommand: true
        )
        let partialPipeline = partialSession.makeSavedPipeline(title: "Open in Split")
        XCTAssertNil(partialPipeline.steps.first?.arguments[OpenURIArguments.Parameter.uri.rawValue])
        XCTAssertEqual(
            partialPipeline.steps.first?.arguments[CommandParameterID.disposition],
            .literal(.string("split-right"))
        )
        XCTAssertEqual(
            CommandPipeline.unboundRequiredSlots(
                in: partialPipeline.steps,
                descriptor: { _ in BuiltInExecutableCommands.openURI }
            ).map(\.parameter.id),
            [OpenURIArguments.Parameter.uri.rawValue]
        )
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
        let step0 = CommandBindingStep(
            commandID: "step.zero",
            title: "Step 0",
            baseParameters: [CommandParameter(id: "a", placeholder: "a", kind: .text)],
            arguments: ["a": .literal(.string("ok"))]
        )
        let step1 = CommandBindingStep(
            commandID: "step.one",
            title: "Step 1",
            baseParameters: [CommandParameter(id: "b", placeholder: "b", kind: .text)],
            arguments: [:]
        )
        var state = LauncherPresentationState(
            tab: .paths,
            pathScope: nil,
            query: "",
            commandSession: LauncherCommandSession(steps: [step0, step1], activeStepIndex: 1, mode: .parameterList),
            defaultTarget: .newTab
        )

        let firstPop = state.popTopContext(activeScope: nil, hasVisibleDescendants: false)
        if case .stayedInCommandSession = firstPop {
            XCTAssertEqual(state.commandSession?.activeStepIndex, 0)
            XCTAssertEqual(state.commandSession?.steps.count, 1)
        } else {
            XCTFail("Expected step-back to step 0, got \(firstPop)")
        }
        XCTAssertEqual(state.popTopContext(activeScope: nil, hasVisibleDescendants: false), .exitedCommandSession(parentItemID: nil))
        XCTAssertNil(state.commandSession)
        XCTAssertTrue(state.hasActiveHeaderContext)
        XCTAssertEqual(state.popTopContext(activeScope: nil, hasVisibleDescendants: false), .clearedDefaultTarget)
        XCTAssertFalse(state.hasActiveHeaderContext)
        XCTAssertNil(state.defaultTarget)
    }

    func testMatchingAutoBindingsFallsBackToMayBeMissingTypedOutputs() {
        let upstream = [
            PipelineUpstreamField(
                stepIndex: 0,
                commandTitle: "Mosaico Send",
                field: PluginCommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true)
            ),
            PipelineUpstreamField(
                stepIndex: 0,
                commandTitle: "New Tab",
                field: PluginCommandOutputField(id: "pane", label: "Pane", semanticType: .pane, mayBeMissing: false)
            ),
        ]
        let bindings = BuiltInExecutableCommands.openURI.matchingAutoBindings(from: upstream)
        XCTAssertEqual(bindings[OpenURIArguments.Parameter.uri.rawValue], CommandStepArgument.output(stepIndex: 0, field: "uri"))
        XCTAssertEqual(bindings[CommandParameterID.disposition], CommandStepArgument.output(stepIndex: 0, field: "pane"))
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
        var rootState = LauncherPresentationState(tab: .recent, pathScope: nil, query: "")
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

        // 2. ⌘T defaultTarget mounts Row 1 UIScrollView above UITextField and hides view switcher
        var state = LauncherPresentationState(
            tab: .paths,
            pathScope: nil,
            query: "",
            defaultTarget: .newTab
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
        let optionsSession = LauncherCommandSession(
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
        XCTAssertEqual(descriptor.parameters.map(\.id), [LayoutSwitchArgs.layout, CommandParameterID.disposition])
        XCTAssertFalse(descriptor.parameters[0].isOptional)
        XCTAssertTrue(descriptor.parameters[1].isOptional)
        XCTAssertEqual(OpenTargetCapabilities(from: descriptor.parameters), .windowOnly)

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
        var session = LauncherCommandSession(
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
        XCTAssertEqual(session.activate(row: targetRow, via: .drillIn), .drilled)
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
        var webSession = LauncherCommandSession(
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
        XCTAssertEqual(webSession.activate(row: webTargetRow, via: .drillIn), .drilled)
        let externalRows = webSession.rows(query: "external", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(externalRows.map(\.title), ["External Browser"])

        // System-only URL (mailto:) only allows External Browser.
        let mailArgs: [String: CommandValue] = ["uri": .string("mailto:hello@example.com")]
        var mailSession = LauncherCommandSession(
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
        XCTAssertEqual(mailSession.activate(row: mailTargetRow, via: .drillIn), .drilled)
        let mailChoices = mailSession.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(mailChoices.map(\.title), ["External Browser"])
    }

    func testPathParameterShowsLeafTitleInitializesSelectionAndHasNoSyntheticResetRow() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        _ = try store.createNote(atLogicalPath: "/projects/pod0/README", content: "# Pod0\n")
        _ = try store.createNote(atLogicalPath: "/notes/standalone", content: "# Standalone Note\n")

        var session = LauncherCommandSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            parameterSummary: BuiltInExecutableCommands.newNote.parameterSummary,
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            boundArguments: [
                NewNoteCommandArgs.template: .string("Bug report"),
                NewNoteCommandArgs.directory: .string("/projects/pod0")
            ]
        )

        let initialRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let pathRow = try XCTUnwrap(initialRows.first(where: { $0.id == "option.param.\(NewNoteCommandArgs.directory)" }))
        XCTAssertEqual(pathRow.title, "Path")
        XCTAssertEqual(pathRow.valueBadge, "Pod0")
        XCTAssertEqual(session.resolvedTitle(catalog: store.commandCatalog), "New Bug report in Pod0")

        XCTAssertEqual(session.activate(row: pathRow, via: .drillIn), .drilled)
        XCTAssertEqual(
            session.selectedRowID,
            LauncherCommandSession.choiceRowID(parameterID: NewNoteCommandArgs.directory, value: "/projects/pod0")
        )
        let pathPickerRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertFalse(pathPickerRows.contains(where: { $0.id.hasPrefix("param.clear.") }), "Synthetic reset row must not appear")
        XCTAssertFalse(pathPickerRows.contains(where: { $0.title == "Workspace Root (/)" }))
        XCTAssertTrue(pathPickerRows.contains(where: { $0.title == "Standalone Note" && $0.pathItem != nil }))
    }

    func testDispositionEncodesSplitSizeInlineInSingleToken() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let dispRowID = "option.param.\(CommandParameterID.disposition)"

        var session = LauncherCommandSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters
        )
        let initialRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let targetRow = try XCTUnwrap(initialRows.first(where: { $0.id == dispRowID }))

        // Typing a sized split token in Target offers and binds the single-token Disposition directly.
        XCTAssertEqual(session.activate(row: targetRow, via: .drillIn), .drilled)
        let sizedRows = session.rows(query: "split-right:360px", catalog: store.commandCatalog, completions: [])
        let sizedRow = try XCTUnwrap(sizedRows.first)
        XCTAssertEqual(sizedRow.title, "Split Right · 360px")
        XCTAssertEqual(session.activate(row: sizedRow, via: .select), .updatedValue(refreshSelectorID: nil))
        XCTAssertEqual(session.boundArguments[CommandParameterID.disposition], .string("split-right:360px"))

        let afterSplitRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(afterSplitRows.first(where: { $0.id == dispRowID })?.valueBadge, "Split Right · 360px")

        // Switching to New Tab replaces the single disposition token cleanly with no sibling parameter left behind.
        let targetRow2 = try XCTUnwrap(afterSplitRows.first(where: { $0.id == dispRowID }))
        XCTAssertEqual(session.activate(row: targetRow2, via: .drillIn), .drilled)
        let newTabRow = try XCTUnwrap(
            session.rows(query: "new tab", catalog: store.commandCatalog, completions: []).first
        )
        XCTAssertEqual(session.activate(row: newTabRow, via: .select), .updatedValue(refreshSelectorID: nil))
        XCTAssertEqual(session.boundArguments[CommandParameterID.disposition], .string("new-tab"))
    }

    func testRuntimePromptingContractSingleMissingJumpsAndLeftArrowUnwindsToFullParameterList() throws {
        let params: [CommandParameter] = [
            CommandParameter(id: "action", placeholder: "action", kind: .entity, isOptional: false),
            CommandParameter(id: "agent", placeholder: "agent", kind: .entity, isOptional: false),
            .disposition(capabilities: .allPaneTargets(default: .currentPane)),
        ]

        // 1. All required bound -> returns nil (caller executes immediately).
        let fullyBoundStep = CommandBindingStep(
            commandID: "plugin.demo.send",
            title: "Send",
            baseParameters: params,
            arguments: ["action": .literal(.string("review")), "agent": .literal(.string("delta"))]
        )
        XCTAssertNil(LauncherCommandSession.promptingForMissingRequired(
            steps: [fullyBoundStep],
            baseTarget: .command(id: "plugin.demo.send")
        ))

        // 2. Single required parameter missing -> jumps straight into .parameterValue(..., executeWhenReady: true).
        let oneMissingStep = CommandBindingStep(
            commandID: "plugin.demo.send",
            title: "Send",
            baseParameters: params,
            arguments: ["action": .literal(.string("review"))]
        )
        var singleMissing = try XCTUnwrap(LauncherCommandSession.promptingForMissingRequired(
            steps: [oneMissingStep],
            baseTarget: .command(id: "plugin.demo.send")
        ))
        XCTAssertEqual(singleMissing.mode, .parameterValue(parameterID: "agent", executeWhenReady: true))

        // Pressing Left Arrow unwinds to the full parameter list so optional Target can also be edited before running.
        XCTAssertEqual(singleMissing.drillOut(), .stayedInSession(restoredSelection: "option.param.agent"))
        XCTAssertEqual(singleMissing.mode, .parameterList)

        // Picking a value directly from the single-missing prompt executes immediately on Return.
        var singleMissingExec = try XCTUnwrap(LauncherCommandSession.promptingForMissingRequired(
            steps: [oneMissingStep],
            baseTarget: .command(id: "plugin.demo.send")
        ))
        let agentChoice = LauncherOptionRow(
            id: "param.choice.agent.delta",
            title: "Delta",
            subtitle: nil,
            systemImage: "person",
            valueBadge: nil,
            hasChildren: false,
            isSelectedValue: false,
            kind: .parameterCompletion(parameterID: "agent", value: "delta")
        )
        XCTAssertEqual(singleMissingExec.activate(row: agentChoice, via: .select), .execute(refreshSelectorID: nil))
        XCTAssertEqual(singleMissingExec.boundArguments["agent"], .string("delta"))

        // 3. Multiple required parameters missing -> opens .parameterList focused on the first missing parameter.
        let multiMissingStep = CommandBindingStep(
            commandID: "plugin.demo.send",
            title: "Send",
            baseParameters: params,
            arguments: [:]
        )
        let multiMissing = try XCTUnwrap(LauncherCommandSession.promptingForMissingRequired(
            steps: [multiMissingStep],
            baseTarget: .command(id: "plugin.demo.send")
        ))
        XCTAssertEqual(multiMissing.mode, .parameterList)
        XCTAssertEqual(multiMissing.selectedRowID, "option.param.action")
    }

    func testRightArrowOnSavedCommandOpensBoundParametersAndRefreshesPluginDynamicParameters() async throws {
        final class DynamicActionPlugin: SpitiUIPlugin, PluginLauncherCommandProviding {
            let pluginID = "dyn"
            let displayName = "Dynamic"
            func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
                [
                    PluginLauncherCommand(
                        id: "send",
                        title: "Send Action",
                        systemImage: "paperplane",
                        parameters: [
                            CommandParameter(id: "action", placeholder: "action", kind: .entity, definesDynamicParameters: true),
                            CommandParameter(id: "agent", placeholder: "agent", kind: .entity),
                        ],
                        perform: { _ in nil }
                    ),
                ]
            }

            func dynamicParameters(
                for commandID: String,
                selectorParameterID: String,
                selectorValue: CommandValue,
                context: any PluginHostContext
            ) async -> DynamicParameterGroup {
                guard commandID == "send", selectorParameterID == "action", selectorValue.stringValue == "review" else {
                    return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
                }
                return DynamicParameterGroup(
                    parentParameterID: "action",
                    parameters: [CommandParameter(id: "location", placeholder: "location", kind: .text)]
                )
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir, uiPlugins: [DynamicActionPlugin()])

        let cmdID = CommandID.plugin(pluginID: "dyn", commandID: "send")
        let pipeline = CommandPipeline(
            title: "Review Action",
            steps: [CommandPipelineStep(commandID: cmdID, arguments: ["action": .literal(.string("review"))])]
        )
        let desc = try XCTUnwrap(store.commandCatalog.command(id: cmdID))
        let schemas = await store.commandCatalog.resolveStepSchemas([pipeline.steps[0].schemaInput(for: desc.parameters)])
        XCTAssertTrue(CompositeCommandRegistry.shared.save(pipeline, descriptor: { _ in desc }, schemas: schemas))
        defer { CompositeCommandRegistry.shared.delete(id: pipeline.id) }

        let savedCmd = LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: .pipeline(id: pipeline.id),
                title: pipeline.title,
                category: .navigation,
                systemImage: "paperplane"
            )
        )
        var state = LauncherPresentationState(tab: .commands, pathScope: nil, query: "Review Action")
        let host = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: Binding(get: { state }, set: { state = $0 }),
                globalCommandsProvider: { [savedCmd] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { $0 == .pipeline(id: pipeline.id) ? savedCmd : nil },
                onDispatch: { _ in .dismissed },
                onDismiss: {}
            )
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findTextField(in root: UIView) -> QuickOpenTextField.KeyCommandTextField? {
            if let match = root as? QuickOpenTextField.KeyCommandTextField { return match }
            for sub in root.subviews {
                if let found = findTextField(in: sub) { return found }
            }
            return nil
        }

        let field = try XCTUnwrap(findTextField(in: host.view))
        field.handlers?.moveRightAtEnd()

        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
            if state.commandSession?.parameters.contains(where: { $0.id == "location" }) == true {
                break
            }
        }

        let session = try XCTUnwrap(state.commandSession, "Right Arrow on a saved user command must open its bound parameters")
        XCTAssertEqual(session.savedPipelineID, pipeline.id)
        XCTAssertEqual(session.boundArguments["action"], .string("review"))
        XCTAssertTrue(
            session.parameters.contains(where: { $0.id == "location" }),
            "Dynamic plugin parameter 'location' must refresh and render inside unified command options"
        )
    }

    func testSpecDrivenLiveCommandPreviewSegmentsAndTrailingChips() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("templates/bug.md", text: "---\ntype: template\n---\n# Bug Report\n")
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")

        // 1. Live preview renders unbound required placeholders and updates as each parameter fills.
        let sendParams: [CommandParameter] = [
            CommandParameter(id: "action", placeholder: "action", kind: .entity, isOptional: false),
            CommandParameter(id: "agent", placeholder: "agent", kind: .entity, isOptional: false),
            CommandParameter(id: "location", placeholder: "location", kind: .path, isOptional: true),
        ]
        let emptySend = CommandPreviewFormatter.format(
            fallbackTitle: "Send Action",
            parameterSummary: "Send {action} to {agent}",
            parameters: sendParams,
            arguments: [:],
            includeUnboundRequiredPlaceholders: true,
            displayLiteral: { _, v in v.displayText }
        )
        XCTAssertEqual(emptySend.segments, [
            .literal("Send "),
            .unboundRequired(parameterID: "action", placeholder: "action"),
            .literal(" to "),
            .unboundRequired(parameterID: "agent", placeholder: "agent"),
        ])
        XCTAssertTrue(emptySend.chips.isEmpty)

        let partialSend = CommandPreviewFormatter.format(
            fallbackTitle: "Send Action",
            parameterSummary: "Send {action} to {agent}",
            parameters: sendParams,
            arguments: [
                "action": .literal(.string("review")),
                "location": .literal(.string("/projects/spiti")),
            ],
            includeUnboundRequiredPlaceholders: true,
            displayLiteral: { _, v in v.displayText }
        )
        XCTAssertEqual(partialSend.segments, [
            .literal("Send "),
            .boundValue(parameterID: "action", text: "review", isOutputBinding: false),
            .literal(" to "),
            .unboundRequired(parameterID: "agent", placeholder: "agent"),
        ])
        XCTAssertEqual(partialSend.chips.map(\.text), ["Spiti"])

        // 2. Open {uri} evolves with URL and decomposes split disposition + size into separate chips.
        let openPreview = store.commandCatalog.commandPreview(
            canonicalCommandID: CommandID.openURI,
            arguments: [
                "uri": .literal(.string("https://google.com")),
                CommandParameterID.disposition: .literal(.string("split-right:25%")),
            ],
            includeUnboundRequiredPlaceholders: true
        )
        XCTAssertEqual(openPreview.segments, [
            .literal("Open "),
            .boundValue(parameterID: "uri", text: "google.com", isOutputBinding: false),
        ])
        XCTAssertEqual(openPreview.chips.map(\.text), ["Split Right", "25%"])
        XCTAssertEqual(openPreview.plainText, "Open google.com · Split Right · 25%")

        // 3. Built-in optional templates format consistently as leaf titles (never full breadcrumb chains).
        XCTAssertEqual(store.commandCatalog.formattedTitle(canonicalCommandID: CommandID.newNote, boundArguments: [:]), "New Note")
        XCTAssertEqual(
            store.commandCatalog.formattedTitle(
                canonicalCommandID: CommandID.newNote,
                boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")]
            ),
            "New Note in Spiti+"
        )
        XCTAssertEqual(
            store.commandCatalog.formattedTitle(
                canonicalCommandID: CommandID.newNote,
                boundArguments: [NewNoteCommandArgs.template: .string("/templates/bug")]
            ),
            "New Bug Report"
        )
        XCTAssertEqual(
            store.commandCatalog.formattedTitle(
                canonicalCommandID: CommandID.newNote,
                boundArguments: [
                    NewNoteCommandArgs.template: .string("/templates/bug"),
                    NewNoteCommandArgs.directory: .string("/projects/spiti"),
                    CommandParameterID.disposition: .string("split-right:33%"),
                ]
            ),
            "New Bug Report in Spiti+ · Split Right · 33%"
        )
        XCTAssertEqual(store.commandCatalog.formattedTitle(canonicalCommandID: CommandID.newTemplate, boundArguments: [:]), "New Template")
        XCTAssertEqual(
            store.commandCatalog.formattedTitle(
                canonicalCommandID: CommandID.newTemplate,
                boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")]
            ),
            "New Template in Spiti+"
        )
        XCTAssertEqual(store.commandCatalog.formattedTitle(canonicalCommandID: CommandID.newContact, boundArguments: [:]), "New Contact")
        XCTAssertEqual(store.commandCatalog.formattedTitle(canonicalCommandID: CommandID.newView, boundArguments: [:]), "New View")
        XCTAssertEqual(store.commandCatalog.formattedTitle(canonicalCommandID: CommandID.switchGroup, boundArguments: [:]), "Switch Group")

        // 4. Fallback when parameterSummary == nil (launcher.open).
        XCTAssertEqual(store.commandCatalog.formattedTitle(canonicalCommandID: CommandID.launcher, boundArguments: [:]), "Launcher")
        XCTAssertEqual(
            store.commandCatalog.formattedTitle(
                canonicalCommandID: CommandID.launcher,
                boundArguments: [
                    LauncherCommandArgs.tab: .string(LauncherTab.paths.wireValue),
                    LauncherCommandArgs.scope: .string("/projects/spiti"),
                    LauncherCommandArgs.query: .string("copy"),
                ]
            ),
            "Launcher: Paths · Spiti+ · “copy”"
        )
    }

    func testInlineSplitSizeRightArrowDrillDownAndLeftArrowParentSelectionRestoration() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let parentID = LauncherItem.ID.command(.openURI("https://google.com"))
        let args: [String: CommandValue] = ["uri": .string("https://google.com")]
        var session = LauncherCommandSession(
            commandID: CommandID.openURI,
            title: "Open",
            systemImage: "arrow.up.forward.app",
            footerVerb: "open",
            parameterSummary: BuiltInExecutableCommands.openURI.parameterSummary,
            baseTarget: .openURI("https://google.com"),
            parameters: store.commandCatalog.parameters(forCommandID: CommandID.openURI, boundArguments: args),
            boundArguments: args,
            parentLauncherItemID: parentID
        )

        let dispRowID = "option.param.\(CommandParameterID.disposition)"
        let rootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let targetRow = try XCTUnwrap(rootRows.first(where: { $0.id == dispRowID }))

        // Drill into Target
        XCTAssertEqual(session.activate(row: targetRow, via: .drillIn), .drilled)
        let targetChoices = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let splitRightRow = try XCTUnwrap(targetChoices.first(where: { $0.title == "Split Right" }))
        XCTAssertTrue(splitRightRow.hasChildren)

        // Right Arrow (.drillIn) on Split Right drills inline into split width presets / custom input.
        XCTAssertEqual(session.activate(row: splitRightRow, via: .drillIn), .drilled)
        XCTAssertEqual(
            session.mode,
            .dispositionSplitSize(parameterID: CommandParameterID.disposition, direction: .right, executeWhenReady: false)
        )

        let sizeRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertTrue(sizeRows.contains(where: { $0.title == "Default" }))
        XCTAssertTrue(sizeRows.contains(where: { $0.title == "Compact (25%)" }))
        XCTAssertTrue(sizeRows.contains(where: { $0.title == "Third (33%)" }))

        // Custom pixel width input parses directly.
        let customRows = session.rows(query: "360px", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(customRows.first?.title, "Custom (360px)")

        // Pressing Left Arrow from split size restores Split Right in Target picker!
        let splitRightRowID = LauncherCommandSession.choiceRowID(
            parameterID: CommandParameterID.disposition,
            value: DispositionKind.splitRight.wireValue
        )
        XCTAssertEqual(session.drillOut(), .stayedInSession(restoredSelection: splitRightRowID))
        XCTAssertEqual(session.selectedRowID, splitRightRowID)

        // Pressing Left Arrow again restores Target row in parameter list!
        XCTAssertEqual(session.drillOut(), .stayedInSession(restoredSelection: dispRowID))
        XCTAssertEqual(session.selectedRowID, dispRowID)

        // Re-drill Target -> Split Right -> Compact (25%) binds Disposition.split(.right, .fraction(0.25)) directly.
        XCTAssertEqual(session.activate(row: targetRow, via: .drillIn), .drilled)
        XCTAssertEqual(session.activate(row: splitRightRow, via: .drillIn), .drilled)
        let compactRow = try XCTUnwrap(sizeRows.first(where: { $0.title == "Compact (25%)" }))
        XCTAssertEqual(session.activate(row: compactRow, via: .select), .updatedValue(refreshSelectorID: nil))
        XCTAssertEqual(session.boundArguments[CommandParameterID.disposition], .string("split-right:25%"))
        XCTAssertEqual(session.mode, .parameterList)
        XCTAssertEqual(session.selectedRowID, dispRowID)

        // Live preview shows [Split Right] [25%] chips.
        let preview = session.stepPreview(at: 0, catalog: store.commandCatalog)
        XCTAssertEqual(preview.chips.map(\.text), ["Split Right", "25%"])

        // Back out from parameter list restores parent launcher item.
        XCTAssertEqual(session.drillOut(), .exitedSession(parentItemID: parentID))
    }

    func testLivePaneAndTabSnapshotInjectedIntoOpenURITargetPickerOnly() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/architecture.md", text: "# Architecture\n")
        store.edit("projects/spiti/spec.md", text: "# Spec\n")
        store.edit("inbox.md", text: "# Inbox\n")
        try store.reload()

        let controller = WorkspaceLayoutController(initialSelection: .note(path: "projects/spiti/architecture.md"))
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "projects/spiti/spec.md")))
        _ = controller.createTab(opening: .note(path: "inbox.md"))

        let snapshot = LauncherLiveTargetsSnapshot.capture(from: controller, store: store)
        XCTAssertTrue(snapshot.entries.contains(where: { $0.kind == .tab && $0.handle.hasPrefix("tab:") }))
        XCTAssertTrue(snapshot.entries.contains(where: { $0.kind == .pane && $0.handle.hasPrefix("pane:") && $0.title == "Architecture" }))
        XCTAssertTrue(snapshot.entries.contains(where: { $0.kind == .pane && $0.handle.hasPrefix("pane:") && $0.title == "Spec" }))

        // workspace.open-uri Target picker includes live panes and tabs alongside Disposition variants.
        let openArgs: [String: CommandValue] = ["uri": .string("https://example.com")]
        var openSession = LauncherCommandSession(
            commandID: CommandID.openURI,
            title: "Open",
            parameterSummary: BuiltInExecutableCommands.openURI.parameterSummary,
            parameters: store.commandCatalog.parameters(forCommandID: CommandID.openURI, boundArguments: openArgs),
            boundArguments: openArgs,
            mode: .parameterValue(parameterID: CommandParameterID.disposition, executeWhenReady: false)
        )
        let targetRows = openSession.rows(query: "", catalog: store.commandCatalog, completions: [], liveTargets: snapshot)
        let archPaneRow = try XCTUnwrap(targetRows.first(where: { $0.title == "Pane: Architecture" }))
        let inboxTabRow = try XCTUnwrap(targetRows.first(where: { $0.title == "Tab: Inbox" }))
        XCTAssertFalse(archPaneRow.hasChildren)
        XCTAssertFalse(inboxTabRow.hasChildren)

        // Selecting a live pane binds its opaque pane:<uuid> handle and renders its live title in the preview chip.
        XCTAssertEqual(openSession.activate(row: archPaneRow, via: .select), .updatedValue(refreshSelectorID: nil))
        let boundRaw = try XCTUnwrap(openSession.boundArguments[CommandParameterID.disposition]?.stringValue)
        XCTAssertTrue(boundRaw.hasPrefix("pane:"))
        let preview = openSession.stepPreview(at: 0, catalog: store.commandCatalog, liveTargets: snapshot)
        XCTAssertEqual(preview.chips.map(\.text), ["Pane: Architecture"])

        // Non-open-uri commands (e.g. new-note) and external-only URIs (mailto:) do NOT list live panes/tabs.
        let newNoteSession = LauncherCommandSession(
            commandID: CommandID.newNote,
            title: "New Note",
            parameters: BuiltInExecutableCommands.newNote.parameters,
            mode: .parameterValue(parameterID: CommandParameterID.disposition, executeWhenReady: false)
        )
        let newNoteTargets = newNoteSession.rows(query: "pane:", catalog: store.commandCatalog, completions: [], liveTargets: snapshot)
        XCTAssertTrue(newNoteTargets.isEmpty)

        let mailArgs: [String: CommandValue] = ["uri": .string("mailto:a@b.com")]
        let mailSession = LauncherCommandSession(
            commandID: CommandID.openURI,
            title: "Open",
            parameters: store.commandCatalog.parameters(forCommandID: CommandID.openURI, boundArguments: mailArgs),
            boundArguments: mailArgs,
            mode: .parameterValue(parameterID: CommandParameterID.disposition, executeWhenReady: false)
        )
        let mailTargets = mailSession.rows(query: "", catalog: store.commandCatalog, completions: [], liveTargets: snapshot)
        XCTAssertEqual(mailTargets.map(\.title), ["External Browser"])
    }

    func testCommandReturnExecutesFromAnyParameterRowAndPickerWithoutOverwritingBoundTarget() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let boundArgs: [String: CommandValue] = [
            "uri": .string("https://google.com"),
            CommandParameterID.disposition: .string("split-right:25%"),
        ]
        let session = LauncherCommandSession(
            commandID: CommandID.openURI,
            title: "Open",
            systemImage: "arrow.up.forward.app",
            footerVerb: "open",
            parameterSummary: BuiltInExecutableCommands.openURI.parameterSummary,
            baseTarget: .openURI("https://google.com"),
            parameters: store.commandCatalog.parameters(forCommandID: CommandID.openURI, boundArguments: boundArgs),
            boundArguments: boundArgs,
            mode: .parameterList
        )

        var dispatchedSteps: [[CommandPipelineStep]] = []
        var state = LauncherPresentationState(tab: .commands, query: "", commandSession: session)
        let host = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: Binding(get: { state }, set: { state = $0 }),
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in nil },
                onDispatch: { request in
                    if case .pipeline(let steps, _, _) = request {
                        dispatchedSteps.append(steps)
                    }
                    return .dismissed
                },
                onDismiss: {}
            )
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findTextField(in root: UIView) -> QuickOpenTextField.KeyCommandTextField? {
            if let match = root as? QuickOpenTextField.KeyCommandTextField { return match }
            for sub in root.subviews {
                if let found = findTextField(in: sub) { return found }
            }
            return nil
        }

        let field = try XCTUnwrap(findTextField(in: host.view))
        XCTAssertTrue((field.placeholder ?? "").isEmpty, "Parameter list must not display a noisy Filter options placeholder")

        // 1. Verify ⌘↩ executes immediately from the focused parameter row and preserves split-right:25%!
        field.handlers?.commandSubmit()
        let deadline = Date().addingTimeInterval(1.0)
        while Date() < deadline && dispatchedSteps.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let step = try XCTUnwrap(dispatchedSteps.first?.first)
        XCTAssertEqual(step.commandID, CommandID.openURI)
        XCTAssertEqual(step.literalArguments["uri"], .string("https://google.com"))
        XCTAssertEqual(
            step.literalArguments[CommandParameterID.disposition],
            .string("split-right:25%"),
            "⌘↩ must execute the composed command with its bound Target rather than overwriting with background-tab"
        )

        // 2. Verify ⌘↩ inside the inline split-size picker applies the highlighted size and executes immediately!
        dispatchedSteps.removeAll()
        var splitSizeSession = session
        splitSizeSession.mode = .dispositionSplitSize(
            parameterID: CommandParameterID.disposition,
            direction: .down,
            executeWhenReady: false
        )
        let splitSizeRows = splitSizeSession.rows(query: "", catalog: store.commandCatalog, completions: [])
        let thirdRow = try XCTUnwrap(splitSizeRows.first(where: { $0.title == "Third (33%)" }))
        splitSizeSession.selectedRowID = thirdRow.id
        state.commandSession = splitSizeSession
        host.rootView = LauncherView(
            store: store,
            pinStore: store.launcherPins,
            historyStore: store.launcherHistory,
            activeFolder: nil,
            presentation: Binding(get: { state }, set: { state = $0 }),
            globalCommandsProvider: { [] },
            scopedCommandsProvider: { _ in [] },
            resolveCommandForTarget: { _ in nil },
            onDispatch: { request in
                if case .pipeline(let steps, _, _) = request {
                    dispatchedSteps.append(steps)
                }
                return .dismissed
            },
            onDismiss: {}
        )
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let pickerField = try XCTUnwrap(findTextField(in: host.view))
        pickerField.handlers?.commandSubmit()
        let pickerDeadline = Date().addingTimeInterval(1.0)
        while Date() < pickerDeadline && dispatchedSteps.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pickerStep = try XCTUnwrap(dispatchedSteps.first?.first)
        let appliedRaw = try XCTUnwrap(pickerStep.literalArguments[CommandParameterID.disposition]?.stringValue)
        let appliedDisposition = try XCTUnwrap(Disposition(wireValue: appliedRaw))
        XCTAssertEqual(appliedDisposition.splitDirection, .down)
        XCTAssertEqual(
            appliedDisposition.splitSize?.shortLabel,
            "33%",
            "⌘↩ inside split-size picker must apply the highlighted split size and execute immediately"
        )
    }

    func testOpenAppearsFirstInPathActionsEvenWithOtherRecentHistory() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")
        store.edit("projects/spiti/spec.md", text: "# Spec\n")
        try store.reload()

        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .localFolder(dir.path),
            switchGroup: { _ in },
            openSettings: {}
        )
        let spitiPath = CanonicalLogicalPath("/projects/spiti")
        let pathActions = workspace.makeCommandDispatcher().catalog.buildPathTargetCommands(
            scope: spitiPath,
            activeNotePath: nil,
            includeScopedCreation: true
        )
        XCTAssertEqual(pathActions.first?.descriptor.title, "Open")
        XCTAssertEqual(pathActions.first?.target, .openURI("/projects/spiti"))

        // Even when Copy URI was used more recently, Open stays first in Path Actions.
        let copyTarget = CommandTarget.command(
            id: CommandID.copyURI,
            boundArguments: [PathActionCommandArgs.path: .string("/projects/spiti")]
        )
        let history: [CommandTarget: LauncherHistoryEntry] = [
            copyTarget: LauncherHistoryEntry(target: copyTarget, useCount: 10, lastUsedAt: Date()),
        ]
        let ranked = LauncherRanker.rank(
            tab: .commands,
            input: LauncherRanker.resolveInput(""),
            entries: store.index.entries.filter(\.isDiscoveryAdmitted),
            history: history,
            scopedCommands: pathActions.map(\.descriptor),
            scope: spitiPath,
            pathCatalog: store.pathCatalog
        )
        XCTAssertEqual(ranked.first?.displayTitle, "Open")
        XCTAssertEqual(ranked.first?.target, .openURI("/projects/spiti"))
    }

    func testDefaultTargetDoesNotOverwriteExplicitBoundDispositionForOpenExternally() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let resolvedURL = try XCTUnwrap(WorkspaceNavigator.resolveURL("https://example.com", inferring: nil, pluginHost: store.pluginHost))
        let urlItems = LauncherRanker.rank(
            tab: .recent,
            input: LauncherRanker.resolveInput("https://example.com", resolveURL: { _, _ in resolvedURL }),
            entries: [],
            pathCatalog: store.pathCatalog
        )
        let openExternallyItem = try XCTUnwrap(urlItems.first(where: { $0.displayTitle == "Open Externally" }))
        let openPrimaryItem = try XCTUnwrap(urlItems.first(where: { $0.displayTitle != "Open Externally" && $0.displayTitle != "Copy Link" }))

        // ⌘T sets defaultTarget = .newTab on presentation.
        let presentation = LauncherPresentationState(tab: .recent, query: "https://example.com", defaultTarget: .newTab)
        let externalActivation = LauncherDispatchRequest.resolveActivation(
            for: openExternallyItem,
            presentation: presentation,
            modifiers: [],
            modifierMap: NavigationModifierMap.defaults,
            catalog: store.commandCatalog
        )
        let externalRequest = LauncherDispatchRequest.commandRequest(
            target: try XCTUnwrap(openExternallyItem.target),
            presentation: presentation,
            capabilities: externalActivation.capabilities,
            modifierOverride: externalActivation.modifierOverride
        )
        guard case .command(let target, let extraArgs, _) = externalRequest else {
            return XCTFail("Expected .command request")
        }
        let (_, mergedExternalArgs) = target.normalizedForDispatch(merging: extraArgs)
        XCTAssertEqual(
            mergedExternalArgs[CommandParameterID.disposition],
            CommandValue.string(Disposition.externalApp.wireValue),
            "⌘T defaultTarget must never overwrite Open Externally's explicit disposition='external'"
        )

        // Meanwhile, the primary URL item without an explicit bound disposition still honors ⌘T defaultTarget = .newTab.
        let primaryActivation = LauncherDispatchRequest.resolveActivation(
            for: openPrimaryItem,
            presentation: presentation,
            modifiers: [],
            modifierMap: NavigationModifierMap.defaults,
            catalog: store.commandCatalog
        )
        let primaryRequest = LauncherDispatchRequest.commandRequest(
            target: try XCTUnwrap(openPrimaryItem.target),
            presentation: presentation,
            capabilities: primaryActivation.capabilities,
            modifierOverride: primaryActivation.modifierOverride
        )
        guard case .command(let primaryTarget, let primaryExtraArgs, _) = primaryRequest else {
            return XCTFail("Expected .command request")
        }
        let (_, mergedPrimaryArgs) = primaryTarget.normalizedForDispatch(merging: primaryExtraArgs)
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(mergedPrimaryArgs[CommandParameterID.disposition], CommandValue.string(Disposition.newTab.wireValue))
        #else
        XCTAssertNil(mergedPrimaryArgs[CommandParameterID.disposition])
        #endif
    }

    func testSyncOpenURICapabilitiesPrunesUnsupportedBoundDisposition() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        // 1. Bound split-right disposition is pruned when URI switches to external-only mailto:.
        var session = LauncherCommandSession(
            commandID: CommandID.openURI,
            title: "Open",
            systemImage: "arrow.up.forward.app",
            footerVerb: "open",
            baseTarget: .command(id: CommandID.openURI),
            parameters: store.commandCatalog.parameters(forCommandID: CommandID.openURI),
            boundArguments: [
                "uri": .string("mailto:alice@example.com"),
                CommandParameterID.disposition: .string("split-right:33%"),
            ]
        )
        session.syncOpenURICapabilities(
            parameters: store.commandCatalog.parameters(
                forCommandID: CommandID.openURI,
                boundArguments: session.activeStep.literalArguments
            )
        )
        XCTAssertNil(
            session.boundArguments[CommandParameterID.disposition],
            "Bound split disposition must be pruned when URI only supports external open"
        )

        // 2. Bound ephemeral live pane handle is pruned when URI switches to external-only mailto:.
        session.activeStep.setLiteral(.string(LiveTargetHandle.pane(UUID()).wireValue), for: CommandParameterID.disposition)
        session.syncOpenURICapabilities(
            parameters: store.commandCatalog.parameters(
                forCommandID: CommandID.openURI,
                boundArguments: session.activeStep.literalArguments
            )
        )
        XCTAssertNil(session.boundArguments[CommandParameterID.disposition])

        // 3. Supported external disposition is preserved for mailto:.
        session.activeStep.setLiteral(.string(Disposition.externalApp.wireValue), for: CommandParameterID.disposition)
        session.syncOpenURICapabilities(
            parameters: store.commandCatalog.parameters(
                forCommandID: CommandID.openURI,
                boundArguments: session.activeStep.literalArguments
            )
        )
        XCTAssertEqual(session.boundArguments[CommandParameterID.disposition], .string(Disposition.externalApp.wireValue))
    }

    func testEscapeCancelsInFlightDynamicSchemaRefreshInsteadOfDeadlocking() async throws {
        final class SlowDynamicPlugin: SpitiUIPlugin, PluginLauncherCommandProviding {
            let pluginID = "slowdyn"
            let displayName = "SlowDynamic"
            func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
                [
                    PluginLauncherCommand(
                        id: "run",
                        title: "Slow Run",
                        systemImage: "bolt",
                        parameters: [
                            CommandParameter(id: "action", placeholder: "action", kind: .entity, definesDynamicParameters: true),
                        ],
                        perform: { _ in nil }
                    ),
                ]
            }

            func dynamicParameters(
                for commandID: String,
                selectorParameterID: String,
                selectorValue: CommandValue,
                context: any PluginHostContext
            ) async -> DynamicParameterGroup {
                try? await Task.sleep(for: .seconds(5))
                return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir, uiPlugins: [SlowDynamicPlugin()])
        let cmdID = CommandID.plugin(pluginID: "slowdyn", commandID: "run")
        let session = LauncherCommandSession(
            commandID: cmdID,
            title: "Slow Run",
            systemImage: "bolt",
            footerVerb: "run",
            baseTarget: .command(id: cmdID),
            parameters: store.commandCatalog.parameters(forCommandID: cmdID),
            boundArguments: ["action": .string("hang")]
        )
        var state = LauncherPresentationState(tab: .commands, commandSession: session)
        let host = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: Binding(get: { state }, set: { state = $0 }),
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
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findTextField(in root: UIView) -> QuickOpenTextField.KeyCommandTextField? {
            if let match = root as? QuickOpenTextField.KeyCommandTextField { return match }
            for sub in root.subviews {
                if let found = findTextField(in: sub) { return found }
            }
            return nil
        }

        let field = try XCTUnwrap(findTextField(in: host.view))
        // Immediately press Esc while the 5-second dynamic schema refresh is still in flight.
        field.handlers?.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(state.commandSession, "Esc must cancel in-flight dynamic schema refresh and exit commandSession immediately")
    }

    func testTemporalBackStackRightThenLeftRestoresRootRecentsAndOriginalSelection() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("inbox.md", text: "# Inbox\n")
        store.edit("projects/cauce/README.md", text: "# Cauce\n")
        store.edit("projects/cauce/work/README.md", text: "# Work\n")
        store.edit("projects/cauce/work/ui/README.md", text: "# UI\n")
        store.edit("projects/cauce/work/ui/mac-app-workflow-visualizer.md", text: "# Mac App Workflow Visualizer\n")
        try store.reload()

        let inboxLogical = store.pathCatalog.canonicalLogicalPath(forStorage: "inbox.md")
        let visualizerLogical = store.pathCatalog.canonicalLogicalPath(forStorage: "projects/cauce/work/ui/mac-app-workflow-visualizer.md")
        let now = Date()
        store.launcherHistory.recordUse(target: .openPath(inboxLogical), at: now)
        store.launcherHistory.recordUse(target: .openPath(visualizerLogical), at: now.addingTimeInterval(-60))

        var state = LauncherPresentationState(tab: .recent, pathScope: nil, query: "")
        var dispatchedURIs: [String] = []
        let host = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: Binding(get: { state }, set: { state = $0 }),
                globalCommandsProvider: { [] },
                scopedCommandsProvider: { scope in
                    [
                        LauncherCommand(
                            descriptor: LauncherCommandDescriptor(
                                target: .openURI(scope.authoredPath),
                                title: "Open",
                                category: .navigation,
                                systemImage: "arrow.up.forward.app",
                                footerVerb: "open"
                            )
                        )
                    ]
                },
                resolveCommandForTarget: { _ in nil },
                onDispatch: { request in
                    if case .command(_, let args, _) = request, let uri = args["uri"]?.stringValue {
                        dispatchedURIs.append(uri)
                    }
                    return .dismissed
                },
                onDismiss: {}
            )
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findTextField(in root: UIView) -> QuickOpenTextField.KeyCommandTextField? {
            if let match = root as? QuickOpenTextField.KeyCommandTextField { return match }
            for sub in root.subviews {
                if let found = findTextField(in: sub) { return found }
            }
            return nil
        }

        let field = try XCTUnwrap(findTextField(in: host.view))
        // Move down from Inbox (row 0) to Mac App Workflow Visualizer (row 1).
        field.handlers?.moveDown()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        // Press [right] to enter Actions for Mac App Workflow Visualizer.
        field.handlers?.moveRightAtEnd()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(state.pathScope, visualizerLogical)
        XCTAssertEqual(state.tab, .commands)
        XCTAssertEqual(state.navigationStack.count, 1)

        // Press [left] -> must pop straight back to root Recents (NOT parent folder UI) with Visualizer selected!
        field.handlers?.moveLeftAtStart()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(state.pathScope, "[left] must return to root instead of unwinding to parent folder")
        XCTAssertEqual(state.tab, .recent, "[left] must restore the original Recents tab")
        XCTAssertTrue(state.navigationStack.isEmpty)

        // Confirm Mac App Workflow Visualizer (row 1, not row 0 Inbox) is still the selected item by submitting!
        field.handlers?.parent.onSubmit()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(dispatchedURIs, [visualizerLogical.authoredPath])
    }

    func testContinuousFirstResponderAndFixedHeaderHeightAcrossParameterListTransitions() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")
        try store.reload()

        let newViewCmd = LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: .command(id: CommandID.newView),
                title: "New View",
                category: .views,
                systemImage: "doc.text.magnifyingglass",
                footerVerb: "create"
            )
        )

        var state = LauncherPresentationState(tab: .commands, pathScope: nil, query: "")
        let containerVC = UIViewController()
        let bgEditor = UITextView(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        containerVC.view.addSubview(bgEditor)

        let host = UIHostingController(
            rootView: LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: nil,
                presentation: Binding(get: { state }, set: { state = $0 }),
                globalCommandsProvider: { [newViewCmd] },
                scopedCommandsProvider: { _ in [] },
                resolveCommandForTarget: { _ in newViewCmd },
                onDispatch: { _ in .dismissed },
                onDismiss: {}
            )
        )
        containerVC.addChild(host)
        host.view.frame = CGRect(x: 0, y: 0, width: 640, height: 500)
        containerVC.view.addSubview(host.view)
        host.didMove(toParent: containerVC)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        window.rootViewController = containerVC
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        bgEditor.becomeFirstResponder()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findTextField(in root: UIView) -> QuickOpenTextField.KeyCommandTextField? {
            if let match = root as? QuickOpenTextField.KeyCommandTextField { return match }
            for sub in root.subviews {
                if let found = findTextField(in: sub) { return found }
            }
            return nil
        }

        let initialField = try XCTUnwrap(findTextField(in: host.view))
        XCTAssertTrue(initialField.isFirstResponder, "QuickOpenTextField must own first responder at root")
        XCTAssertFalse(bgEditor.isFirstResponder)

        // Transition root -> .parameterList via [right] on New View.
        initialField.handlers?.moveRightAtEnd()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(state.commandSession?.mode, .parameterList)
        let paramListField = try XCTUnwrap(findTextField(in: host.view))
        XCTAssertTrue(initialField === paramListField, "QuickOpenTextField must preserve single UIView identity into .parameterList")
        XCTAssertTrue(paramListField.isFirstResponder, "QuickOpenTextField must never drop first responder in .parameterList")
        XCTAssertFalse(bgEditor.isFirstResponder, "Underlying editor must never regain first responder")

        // Very first [down] must immediately move from row 0 (directory) to row 1 (title).
        let row0 = state.commandSession?.selectedRowID
        XCTAssertEqual(row0, "option.param.\(NewNoteCommandArgs.directory)")
        paramListField.handlers?.moveDown()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        XCTAssertEqual(
            state.commandSession?.selectedRowID,
            "option.param.\(NewNoteCommandArgs.title)",
            "First [down] in .parameterList must immediately advance to row 1"
        )

        // Transition .parameterList -> .parameterValue (Target) -> back to .parameterList preserves identity & focus.
        paramListField.handlers?.moveDown() // -> Target (disposition)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        paramListField.handlers?.moveRightAtEnd()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let pickerField = try XCTUnwrap(findTextField(in: host.view))
        XCTAssertTrue(initialField === pickerField, "QuickOpenTextField must preserve single UIView identity into .parameterValue")
        XCTAssertTrue(pickerField.isFirstResponder)

        // Verify fixed chrome height (54pt) for both root search header and .parameterList preview header.
        let rootHeaderHost = UIHostingController(rootView: LauncherSearchHeaderView(
            hasActiveHeaderContext: false,
            isCommandSessionHeader: false,
            isImplicitFilterHidden: false,
            showsBackButton: false,
            scrollAnchorTrigger: 0,
            selectedTab: .recent,
            query: .constant(""),
            placeholder: "Search…",
            isSearchFocused: .constant(true),
            querySelection: .end,
            selectionToken: UUID(),
            isEditingCompositionText: false,
            isCompact: false,
            onSelectTab: { _ in },
            onMoveUp: {},
            onMoveDown: {},
            onTab: {},
            onShiftTab: {},
            onMoveRightAtEnd: {},
            onMoveLeftAtStart: {},
            onBackspaceWhenEmpty: {},
            onSubmit: {},
            onShiftSubmit: {},
            onDispositionSubmit: { _ in },
            onLauncherCommand: { _ in },
            onClearQuery: {},
            onTapBack: {},
            onClearContext: {},
            onCancel: {}
        ) { EmptyView() })
        let paramSession = try XCTUnwrap(state.commandSession)
        var paramListOnlySession = paramSession
        paramListOnlySession.mode = .parameterList
        let previewHeaderHost = UIHostingController(rootView: LauncherSearchHeaderView(
            hasActiveHeaderContext: true,
            isCommandSessionHeader: true,
            isImplicitFilterHidden: true,
            showsBackButton: true,
            scrollAnchorTrigger: 0,
            selectedTab: .commands,
            query: .constant(""),
            placeholder: "",
            isSearchFocused: .constant(true),
            querySelection: .end,
            selectionToken: UUID(),
            isEditingCompositionText: false,
            isCompact: false,
            onSelectTab: { _ in },
            onMoveUp: {},
            onMoveDown: {},
            onTab: {},
            onShiftTab: {},
            onMoveRightAtEnd: {},
            onMoveLeftAtStart: {},
            onBackspaceWhenEmpty: {},
            onSubmit: {},
            onShiftSubmit: {},
            onDispositionSubmit: { _ in },
            onLauncherCommand: { _ in },
            onClearQuery: {},
            onTapBack: {},
            onClearContext: {},
            onCancel: {}
        ) {
            LauncherCommandPreviewBar(
                session: paramListOnlySession,
                commandCatalog: store.commandCatalog,
                onTapBack: {}
            )
        })
        let rootHeight = rootHeaderHost.sizeThatFits(in: CGSize(width: 600, height: 200)).height
        let previewHeight = previewHeaderHost.sizeThatFits(in: CGSize(width: 600, height: 200)).height
        XCTAssertEqual(rootHeight, LauncherSearchHeaderView<EmptyView>.primaryBarHeight, accuracy: 0.5)
        XCTAssertEqual(previewHeight, rootHeight, accuracy: 0.5, "Root search bar and command preview bar must keep identical height")
    }

    func testPickerInitializesSelectionToBoundValueWithoutDefaultResetRow() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        // 1. Bound to Split Right (with split size) -> picker starts highlighted on Split Right, with zero reset row.
        let boundArgs: [String: CommandValue] = [
            "uri": .string("https://example.com"),
            CommandParameterID.disposition: .string("split-right:25%"),
        ]
        var boundSession = LauncherCommandSession(
            commandID: CommandID.openURI,
            title: "Open",
            parameters: store.commandCatalog.parameters(forCommandID: CommandID.openURI, boundArguments: boundArgs),
            boundArguments: boundArgs
        )
        let dispRow = try XCTUnwrap(
            boundSession.rows(query: "", catalog: store.commandCatalog, completions: [])
                .first(where: { $0.id == "option.param.\(CommandParameterID.disposition)" })
        )
        XCTAssertEqual(boundSession.activate(row: dispRow, via: .drillIn), .drilled)
        XCTAssertEqual(
            boundSession.selectedRowID,
            LauncherCommandSession.choiceRowID(parameterID: CommandParameterID.disposition, value: DispositionKind.splitRight.wireValue),
            "Picker must initialize selection directly to currently bound Split Right"
        )
        let rows = boundSession.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertFalse(rows.contains(where: { $0.title == "Default" || $0.id.hasPrefix("param.clear.") }), "No synthetic Default reset row")
        XCTAssertEqual(rows.first(where: { $0.title == "New Tab" })?.valueBadge, "Default", "Inline Default badge remains on the default option")

        // 2. Unbound Target on a web URL -> picker starts highlighted on the default option (New Tab).
        let unboundArgs: [String: CommandValue] = ["uri": .string("https://example.com")]
        var unboundSession = LauncherCommandSession(
            commandID: CommandID.openURI,
            title: "Open",
            parameters: store.commandCatalog.parameters(forCommandID: CommandID.openURI, boundArguments: unboundArgs),
            boundArguments: unboundArgs
        )
        let unboundDispRow = try XCTUnwrap(
            unboundSession.rows(query: "", catalog: store.commandCatalog, completions: [])
                .first(where: { $0.id == "option.param.\(CommandParameterID.disposition)" })
        )
        XCTAssertEqual(unboundSession.activate(row: unboundDispRow, via: .drillIn), .drilled)
        XCTAssertEqual(
            unboundSession.selectedRowID,
            LauncherCommandSession.choiceRowID(parameterID: CommandParameterID.disposition, value: DispositionKind.newTab.wireValue),
            "Unbound picker must initialize selection to the parameter's default option"
        )
    }

    func testOpenURIParameterShowsLiveWorkspacePathsAndAcceptsTypedGoogleCom() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/architecture.md", text: "# Architecture\n")
        store.edit("notes/journal.md", text: "# Daily Journal\n")
        try store.reload()

        var session = LauncherCommandSession(
            commandID: CommandID.openURI,
            title: "Open",
            parameterSummary: BuiltInExecutableCommands.openURI.parameterSummary,
            parameters: BuiltInExecutableCommands.openURI.parameters,
            mode: .parameterValue(parameterID: OpenURIArguments.Parameter.uri.rawValue, executeWhenReady: true)
        )
        XCTAssertFalse(session.isEditingTextParameter, "workspace.open-uri uri parameter must use the live path/URI picker, not text box")

        let emptyRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertTrue(emptyRows.contains(where: { $0.title == "Architecture" && $0.pathItem != nil }))
        XCTAssertTrue(emptyRows.contains(where: { $0.title == "Daily Journal" && $0.pathItem != nil }))

        let googleRows = session.rows(query: "google.com", catalog: store.commandCatalog, completions: [])
        let topGoogleRow = try XCTUnwrap(googleRows.first)
        XCTAssertEqual(topGoogleRow.title, "google.com")
        XCTAssertEqual(topGoogleRow.kind, .parameterCompletion(parameterID: "uri", value: "https://google.com"))
        XCTAssertEqual(session.activate(row: topGoogleRow, via: .select), .execute(refreshSelectorID: nil))
        XCTAssertEqual(session.boundArguments["uri"], .string("https://google.com"))

        // Also supports custom URL schemes (e.g. tts29://).
        let schemeSession = LauncherCommandSession(
            commandID: CommandID.openURI,
            title: "Open",
            parameters: BuiltInExecutableCommands.openURI.parameters,
            mode: .parameterValue(parameterID: OpenURIArguments.Parameter.uri.rawValue, executeWhenReady: true)
        )
        let schemeRows = schemeSession.rows(query: "tts29://inbox", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(schemeRows.first?.kind, .parameterCompletion(parameterID: "uri", value: "tts29://inbox"))
    }

    func testNewViewPathParameterUsesPathLabelIncludesRegularNotesAndRichPathRows() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("books/journal/2026/12/2026-12-08.md", text: "# December Reflection\n")
        store.edit("path1.md", text: "# Path One\n")
        try store.reload()

        var session = LauncherCommandSession(
            commandID: CommandID.newView,
            title: "New View",
            parameterSummary: BuiltInExecutableCommands.newView.parameterSummary,
            parameters: BuiltInExecutableCommands.newView.parameters
        )
        let rootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let pathParamRow = try XCTUnwrap(rootRows.first(where: { $0.id == "option.param.\(NewNoteCommandArgs.directory)" }))
        XCTAssertEqual(pathParamRow.title, "Path", "New View directory parameter must be labeled Path, never Folder")

        XCTAssertEqual(session.activate(row: pathParamRow, via: .drillIn), .drilled)
        let pickerRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])

        let reflectionRow = try XCTUnwrap(pickerRows.first(where: { $0.title == "December Reflection" }))
        XCTAssertNotNil(reflectionRow.pathItem, "Path picker rows must carry canonical LauncherItem for PathRowView")
        XCTAssertEqual(reflectionRow.kind, .parameterCompletion(parameterID: NewNoteCommandArgs.directory, value: "/books/journal/2026/12/2026-12-08"))

        let path1Row = try XCTUnwrap(pickerRows.first(where: { $0.title == "Path One" }))
        XCTAssertNotNil(path1Row.pathItem, "Regular .md notes must be valid selectable paths")
        XCTAssertEqual(path1Row.kind, .parameterCompletion(parameterID: NewNoteCommandArgs.directory, value: "/path1"))

        XCTAssertFalse(pickerRows.contains(where: { $0.title.hasPrefix("/") }), "Path picker must never render raw slash path titles")
        XCTAssertFalse(pickerRows.contains(where: { $0.title == "Workspace Root (/)" }), "Path picker must never render Workspace Root (/)")
    }

    func testCommandPreviewFormatterFormatsBoundPathsAsLeafTitleOnly() {
        let params: [CommandParameter] = [
            CommandParameter(id: NewNoteCommandArgs.directory, placeholder: "path", kind: .path, semanticType: .path, isOptional: true),
        ]
        let fromBreadcrumb = CommandPreviewFormatter.format(
            fallbackTitle: "New View",
            parameterSummary: "New View in {directory}",
            parameters: params,
            arguments: [NewNoteCommandArgs.directory: .literal(.string("/projects/cauce/work/ui/mac-app-workflow-visualizer"))],
            includeUnboundRequiredPlaceholders: true,
            displayLiteral: { _, _ in "Projects › Cauce › Work › UI › Mac App Workflow Visualizer" }
        )
        XCTAssertEqual(fromBreadcrumb.segments, [
            .literal("New View in "),
            .boundValue(parameterID: NewNoteCommandArgs.directory, text: "Mac App Workflow Visualizer", isOutputBinding: false),
        ])

        let fromRawPath = CommandPreviewFormatter.format(
            fallbackTitle: "New View",
            parameterSummary: "New View in {directory}",
            parameters: params,
            arguments: [NewNoteCommandArgs.directory: .literal(.string("/projects/cauce/work/ui/mac-app-workflow-visualizer"))],
            includeUnboundRequiredPlaceholders: true,
            displayLiteral: { _, v in v.displayText }
        )
        XCTAssertEqual(fromRawPath.segments, [
            .literal("New View in "),
            .boundValue(parameterID: NewNoteCommandArgs.directory, text: "Mac app workflow visualizer", isOutputBinding: false),
        ])

        // Verify LauncherCommandPreviewBar renders a flat icon-only return button with no text CTA label.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-preview-bar-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        if let store = try? WorkspaceStore(rootDirectory: dir) {
            let session = LauncherCommandSession(
                commandID: CommandID.newView,
                title: "New View",
                footerVerb: "create",
                parameterSummary: BuiltInExecutableCommands.newView.parameterSummary,
                parameters: BuiltInExecutableCommands.newView.parameters
            )
            let barHost = UIHostingController(rootView: LauncherCommandPreviewBar(
                session: session,
                commandCatalog: store.commandCatalog,
                onTapBack: {}
            ))
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 60))
            window.rootViewController = barHost
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            barHost.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            func collectLabels(in root: UIView) -> [String] {
                var result: [String] = []
                if let label = root as? UILabel, let text = label.text {
                    result.append(text)
                }
                for sub in root.subviews {
                    result.append(contentsOf: collectLabels(in: sub))
                }
                return result
            }
            let labels = collectLabels(in: barHost.view)
            XCTAssertFalse(labels.contains("Create"), "Flat icon-only submit button must not render variable text CTA labels")
            XCTAssertFalse(labels.contains("Open"), "Flat icon-only submit button must not render variable text CTA labels")
        }
    }

    func testDeleteUserCommandMultiSelectTogglingAndExecutionDeletesMultipleSavedCommands() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let openDesc = BuiltInExecutableCommands.openURI
        let cmd1 = CommandPipeline(
            title: "Open Docs",
            steps: [CommandPipelineStep(commandID: CommandID.openURI, arguments: ["uri": .literal(.string("https://docs.example.com"))])]
        )
        let cmd2 = CommandPipeline(
            title: "Open Blog",
            steps: [CommandPipelineStep(commandID: CommandID.openURI, arguments: ["uri": .literal(.string("https://blog.example.com"))])]
        )
        let cmd3 = CommandPipeline(
            title: "Keep Me",
            steps: [CommandPipelineStep(commandID: CommandID.openURI, arguments: ["uri": .literal(.string("https://keep.example.com"))])]
        )

        for pipeline in [cmd1, cmd2, cmd3] {
            let schemas = await store.commandCatalog.resolveStepSchemas([pipeline.steps[0].schemaInput(for: openDesc.parameters)])
            XCTAssertTrue(CompositeCommandRegistry.shared.save(pipeline, descriptor: { _ in openDesc }, schemas: schemas))
        }
        defer {
            for pipeline in [cmd1, cmd2, cmd3] {
                CompositeCommandRegistry.shared.delete(id: pipeline.id)
            }
        }

        // Pin cmd1 and assign a custom hotkey to cmd2 so we verify cleanup on deletion.
        let target1 = CommandTarget.pipeline(id: cmd1.id)
        let target2 = CommandTarget.pipeline(id: cmd2.id)
        store.launcherPins.togglePin(target1)
        XCTAssertTrue(store.launcherPins.isPinned(target1))
        let testBinding = HotkeyBinding(key: .character("9"), modifiers: [.command, .option, .shift])
        KeymapStore.shared.setBinding(testBinding, for: target2, title: cmd2.title)
        XCTAssertEqual(KeymapStore.shared.binding(for: target2), testBinding)

        // 1. Prompting commands.delete opens straight into multi-select command picker.
        let deleteDesc = BuiltInExecutableCommands.deleteCommand
        let commandParam = try XCTUnwrap(deleteDesc.parameters.first(where: { $0.id == DeleteCommandArgs.command }))
        XCTAssertTrue(commandParam.supportsMultipleSelection)

        let step = CommandBindingStep(
            commandID: deleteDesc.id,
            title: deleteDesc.title,
            systemImage: deleteDesc.systemImage,
            footerVerb: "delete",
            parameterSummary: deleteDesc.parameterSummary,
            baseParameters: deleteDesc.parameters
        )
        var session = try XCTUnwrap(LauncherCommandSession.promptingForMissingRequired(
            steps: [step],
            baseTarget: .command(id: deleteDesc.id)
        ))
        XCTAssertTrue(session.isEditingMultiSelectParameter)

        let rows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let row1 = try XCTUnwrap(rows.first(where: { $0.title == "Open Docs" }))
        let row2 = try XCTUnwrap(rows.first(where: { $0.title == "Open Blog" }))
        XCTAssertEqual(row1.subtitle, "Open docs.example.com")
        XCTAssertEqual(row1.isMultiSelectChecked, false)

        // 2. Single Return with zero toggled items commits the highlighted row in one step.
        var singleReturnSession = session
        XCTAssertEqual(singleReturnSession.activate(row: row1, via: .select), .execute(refreshSelectorID: nil))
        XCTAssertEqual(
            singleReturnSession.boundArguments[DeleteCommandArgs.command],
            .array([.string(cmd1.id.uuidString.lowercased())])
        )

        // 3. Toggling row1 and row2 with Space/tap (.toggle) checks both, then Return commits both!
        XCTAssertEqual(session.activate(row: row1, via: .toggle), .noop)
        XCTAssertEqual(session.activate(row: row2, via: .toggle), .noop)
        let toggledRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(toggledRows.first(where: { $0.title == "Open Docs" })?.isMultiSelectChecked, true)
        XCTAssertEqual(toggledRows.first(where: { $0.title == "Open Blog" })?.isMultiSelectChecked, true)
        XCTAssertEqual(toggledRows.first(where: { $0.title == "Keep Me" })?.isMultiSelectChecked, false)

        XCTAssertEqual(session.activate(row: row2, via: .select), .execute(refreshSelectorID: nil))
        let committedValue = try XCTUnwrap(session.boundArguments[DeleteCommandArgs.command])
        XCTAssertEqual(
            committedValue,
            .array([.string(cmd1.id.uuidString.lowercased()), .string(cmd2.id.uuidString.lowercased())])
        )
        XCTAssertEqual(
            store.commandCatalog.formattedTitle(
                canonicalCommandID: CommandID.deleteCommand,
                boundArguments: [DeleteCommandArgs.command: committedValue]
            ),
            "Delete Open Docs, Open Blog"
        )

        // 4. Executing commands.delete removes both selected saved commands, their pins, and their hotkeys, while keeping cmd3.
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .localFolder(dir.path),
            switchGroup: { _ in },
            openSettings: {}
        )
        let dispatchResult = await workspace.makeCommandDispatcher().dispatchDeleteCommand(
            .interactive(arguments: [DeleteCommandArgs.command: committedValue]),
            canPrompt: false
        )
        XCTAssertTrue(dispatchResult.isExecuted, "commands.delete must execute cleanly: \(dispatchResult)")
        XCTAssertNil(CompositeCommandRegistry.shared.pipeline(id: cmd1.id))
        XCTAssertNil(CompositeCommandRegistry.shared.pipeline(id: cmd2.id))
        XCTAssertNotNil(CompositeCommandRegistry.shared.pipeline(id: cmd3.id), "Unselected saved command must remain")
        XCTAssertFalse(store.launcherPins.isPinned(target1), "Pin for deleted saved command must be removed")
        XCTAssertNil(KeymapStore.shared.binding(for: target2), "Hotkey for deleted saved command must be removed")
    }

    func testEditUserCommandRenamesAndUpdatesIconsAndSurfacesInCatalog() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-edit-command-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let openDesc = BuiltInExecutableCommands.openURI

        let saved = CommandPipeline(
            title: "Open Docs",
            steps: [CommandPipelineStep(commandID: CommandID.openURI, arguments: ["uri": .literal(.string("https://docs.example.com"))])]
        )
        let schemas = await store.commandCatalog.resolveStepSchemas([saved.steps[0].schemaInput(for: openDesc.parameters)])
        XCTAssertTrue(CompositeCommandRegistry.shared.save(saved, descriptor: { _ in openDesc }, schemas: schemas))
        defer { CompositeCommandRegistry.shared.delete(id: saved.id) }

        let target = CommandTarget.pipeline(id: saved.id)
        let testBinding = HotkeyBinding(key: .character("8"), modifiers: [.command, .option, .shift])
        KeymapStore.shared.setBinding(testBinding, for: target, title: saved.title)
        defer { KeymapStore.shared.reset(target) }

        // 1. Prompting commands.edit opens straight into single-select command picker.
        let editDesc = BuiltInExecutableCommands.editCommand
        let commandParam = try XCTUnwrap(editDesc.parameters.first(where: { $0.id == EditCommandArgs.command }))
        XCTAssertFalse(commandParam.isOptional)
        XCTAssertFalse(commandParam.supportsMultipleSelection)
        let nameParam = try XCTUnwrap(editDesc.parameters.first(where: { $0.id == EditCommandArgs.name }))
        XCTAssertTrue(nameParam.isOptional)
        XCTAssertEqual(nameParam.kind, .text)
        let iconParam = try XCTUnwrap(editDesc.parameters.first(where: { $0.id == EditCommandArgs.icon }))
        XCTAssertTrue(iconParam.isOptional)
        XCTAssertEqual(iconParam.kind, .text)

        let step = CommandBindingStep(
            commandID: editDesc.id,
            title: editDesc.title,
            systemImage: editDesc.systemImage,
            footerVerb: "save",
            parameterSummary: editDesc.parameterSummary,
            baseParameters: editDesc.parameters
        )
        var session = try XCTUnwrap(LauncherCommandSession.promptingForMissingRequired(
            steps: [step],
            baseTarget: .command(id: editDesc.id)
        ))
        XCTAssertFalse(session.isEditingMultiSelectParameter)

        let rows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let row = try XCTUnwrap(rows.first(where: { $0.title == "Open Docs" }))
        XCTAssertEqual(row.subtitle, "Open docs.example.com")
        XCTAssertNil(row.isMultiSelectChecked)
        XCTAssertEqual(session.activate(row: row, via: .select), .execute(refreshSelectorID: nil))
        let boundCommandValue = try XCTUnwrap(session.boundArguments[EditCommandArgs.command])
        XCTAssertEqual(boundCommandValue, .string(saved.id.uuidString.lowercased()))
        XCTAssertEqual(
            store.commandCatalog.formattedTitle(
                canonicalCommandID: CommandID.editCommand,
                boundArguments: [EditCommandArgs.command: boundCommandValue]
            ),
            "Edit Open Docs"
        )

        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .localFolder(dir.path),
            switchGroup: { _ in },
            openSettings: {}
        )
        let dispatcher = workspace.makeCommandDispatcher()
        let catalog = WorkspaceCommandCatalog(dispatcher: dispatcher)
        let displayCache = LauncherRowDisplayCache()

        // 2. Rename and set an emoji icon.
        let emojiResult = await dispatcher.dispatchEditCommand(
            .interactive(arguments: [
                EditCommandArgs.command: boundCommandValue,
                EditCommandArgs.name: .string("API Reference"),
                EditCommandArgs.icon: .string("🚀"),
            ]),
            canPrompt: false
        )
        XCTAssertTrue(emojiResult.isExecuted, "commands.edit must execute cleanly: \(emojiResult)")
        let afterEmoji = try XCTUnwrap(CompositeCommandRegistry.shared.pipeline(id: saved.id))
        XCTAssertEqual(afterEmoji.title, "API Reference")
        XCTAssertEqual(afterEmoji.icon, "🚀")
        XCTAssertEqual(KeymapStore.shared.title(for: target), "API Reference")

        let emojiLauncherCmd = catalog.makePipelineCommand(afterEmoji)
        XCTAssertEqual(emojiLauncherCmd.descriptor.title, "API Reference")
        XCTAssertEqual(emojiLauncherCmd.descriptor.emojiIcon, "🚀")
        XCTAssertEqual(emojiLauncherCmd.descriptor.systemImage, openDesc.systemImage)
        XCTAssertEqual(
            displayCache.resolvedIcon(for: LauncherItem(kind: .command(descriptor: emojiLauncherCmd.descriptor)), in: store),
            .emoji("🚀")
        )

        // 3. Switch icon to an SF Symbol while omitting name (keeps existing title).
        let symbolResult = await dispatcher.dispatchEditCommand(
            .interactive(arguments: [
                EditCommandArgs.command: boundCommandValue,
                EditCommandArgs.icon: .string("bolt.fill"),
            ]),
            canPrompt: false
        )
        XCTAssertTrue(symbolResult.isExecuted, "commands.edit must update SF Symbol icon cleanly: \(symbolResult)")
        let afterSymbol = try XCTUnwrap(CompositeCommandRegistry.shared.pipeline(id: saved.id))
        XCTAssertEqual(afterSymbol.title, "API Reference")
        XCTAssertEqual(afterSymbol.icon, "bolt.fill")

        let symbolLauncherCmd = catalog.makePipelineCommand(afterSymbol)
        XCTAssertNil(symbolLauncherCmd.descriptor.emojiIcon)
        XCTAssertEqual(symbolLauncherCmd.descriptor.systemImage, "bolt.fill")
        XCTAssertEqual(
            displayCache.resolvedIcon(for: LauncherItem(kind: .command(descriptor: symbolLauncherCmd.descriptor)), in: store),
            .system("bolt.fill")
        )

        // 4. Clearing icon falls back to the step's default SF Symbol.
        let clearResult = await dispatcher.dispatchEditCommand(
            .interactive(arguments: [
                EditCommandArgs.command: boundCommandValue,
                EditCommandArgs.icon: .string(""),
            ]),
            canPrompt: false
        )
        XCTAssertTrue(clearResult.isExecuted)
        let afterClear = try XCTUnwrap(CompositeCommandRegistry.shared.pipeline(id: saved.id))
        XCTAssertNil(afterClear.icon)
        let clearedLauncherCmd = catalog.makePipelineCommand(afterClear)
        XCTAssertNil(clearedLauncherCmd.descriptor.emojiIcon)
        XCTAssertEqual(clearedLauncherCmd.descriptor.systemImage, openDesc.systemImage)
        XCTAssertEqual(
            displayCache.resolvedIcon(for: LauncherItem(kind: .command(descriptor: clearedLauncherCmd.descriptor)), in: store),
            .system(openDesc.systemImage)
        )

        // 5. Non-interactive call with neither name nor icon fails explicitly.
        let emptyUpdate = await dispatcher.dispatchEditCommand(
            .interactive(arguments: [EditCommandArgs.command: boundCommandValue]),
            canPrompt: false
        )
        XCTAssertFalse(emptyUpdate.isExecuted)
    }
}
