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
        let targetRow = try XCTUnwrap(rootRows.first(where: { $0.id == dispRowID }))
        XCTAssertEqual(targetRow.valueBadge, "Current Pane")
        XCTAssertTrue(targetRow.hasChildren)

        // Drill into disposition parameter -> generic .parameterValue tier
        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        XCTAssertEqual(session.mode, .parameterValue(parameterID: CommandParameterID.disposition, executeWhenReady: false))

        let targetRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(
            targetRows.map(\.title),
            ["Current Pane", "New Tab", "Background Tab", "Split Right", "Split Left", "Split Below", "Split Above", "New Window"]
        )
        XCTAssertTrue(targetRows.allSatisfy { !$0.hasChildren })

        let filtered = session.rows(query: "below", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(filtered.map(\.title), ["Split Below"])

        let belowRow = try XCTUnwrap(filtered.first)
        XCTAssertEqual(session.drillIn(row: belowRow, allowExecute: false), .updatedValue(refreshSelectorID: nil))
        XCTAssertEqual(session.mode, .parameterList)
        XCTAssertEqual(session.selectedRowID, LauncherCommandSession.executeRowID)
        XCTAssertEqual(session.boundArguments[CommandParameterID.disposition], .string(Disposition.splitDown.wireValue))

        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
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
        XCTAssertEqual(session.drillIn(row: saveRow, allowExecute: false), .drilled)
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
        XCTAssertEqual(webSession.drillIn(row: webTargetRow, allowExecute: false), .drilled)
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
        XCTAssertEqual(mailSession.drillIn(row: mailTargetRow, allowExecute: false), .drilled)
        let mailChoices = mailSession.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(mailChoices.map(\.title), ["External Browser"])
    }

    func testClearingFolderParameterResetsToDefaultWithoutAskRow() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        _ = try store.createNote(atLogicalPath: "/projects/pod0/README", content: "# Pod0\n")

        var session = LauncherCommandSession(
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
        XCTAssertEqual(clearRow.title, "Default")
        XCTAssertEqual(session.drillIn(row: clearRow, allowExecute: false), .updatedValue(refreshSelectorID: nil))

        XCTAssertNil(session.boundArguments[NewNoteCommandArgs.directory])
        XCTAssertEqual(session.resolvedTitle(catalog: store.commandCatalog), "New Bug report")
        let updatedRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let updatedFolderRow = try XCTUnwrap(updatedRows.first(where: { $0.id == "option.param.\(NewNoteCommandArgs.directory)" }))
        XCTAssertEqual(updatedFolderRow.valueBadge, "Default")

        // When unbound, drilling into folder again offers no spurious clear row.
        XCTAssertEqual(session.drillIn(row: updatedFolderRow, allowExecute: false), .drilled)
        let unboundPickerRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertNil(unboundPickerRows.first(where: { $0.id == "param.clear.\(NewNoteCommandArgs.directory)" }))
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
        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        let sizedRows = session.rows(query: "split-right:360px", catalog: store.commandCatalog, completions: [])
        let sizedRow = try XCTUnwrap(sizedRows.first)
        XCTAssertEqual(sizedRow.title, "Split Right · 360px")
        XCTAssertEqual(session.drillIn(row: sizedRow, allowExecute: false), .updatedValue(refreshSelectorID: nil))
        XCTAssertEqual(session.boundArguments[CommandParameterID.disposition], .string("split-right:360px"))

        let afterSplitRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(afterSplitRows.first(where: { $0.id == dispRowID })?.valueBadge, "Split Right · 360px")

        // Switching to New Tab replaces the single disposition token cleanly with no sibling parameter left behind.
        let targetRow2 = try XCTUnwrap(afterSplitRows.first(where: { $0.id == dispRowID }))
        XCTAssertEqual(session.drillIn(row: targetRow2, allowExecute: false), .drilled)
        let newTabRow = try XCTUnwrap(
            session.rows(query: "new tab", catalog: store.commandCatalog, completions: []).first
        )
        XCTAssertEqual(session.drillIn(row: newTabRow, allowExecute: false), .updatedValue(refreshSelectorID: nil))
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
        XCTAssertEqual(singleMissingExec.drillIn(row: agentChoice, allowExecute: true), .execute(refreshSelectorID: nil))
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
}
