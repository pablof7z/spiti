import SpitiPluginKit
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class KeymapStoreTests: XCTestCase {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "spiti.keymapTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    func testCanonicalLogicalPathNormalizationAndSingleValueCodable() throws {
        XCTAssertEqual(CanonicalLogicalPath("  /Projects/Spiti/  ").rawValue, "/projects/spiti")
        XCTAssertEqual(CanonicalLogicalPath("projects/workout.md").rawValue, "/projects/workout.md")
        XCTAssertEqual(CanonicalLogicalPath("/").rawValue, "/")
        XCTAssertEqual(CanonicalLogicalPath("").rawValue, "/")

        // Custom single-value Codable normalizes unnormalized JSON strings on decode
        let rawJSON = Data("\"  Projects/Spiti/  \"".utf8)
        let decoded = try JSONDecoder().decode(CanonicalLogicalPath.self, from: rawJSON)
        XCTAssertEqual(decoded.rawValue, "/projects/spiti")

        let encoded = try JSONEncoder().encode(decoded)
        XCTAssertEqual(String(data: encoded, encoding: .utf8), "\"\\/Projects\\/Spiti\"")
    }

    func testBuiltInDefaultsHaveNoSameScopeConflicts() {
        for isMac in [true, false] {
            let (defaults, suite) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }

            let store = KeymapStore(defaults: defaults, isMac: isMac)
            for def in CommandRegistry.builtIns where isMac || !def.isMacOnly {
                guard let binding = store.binding(for: def.target) else { continue }
                let conflict = store.conflict(for: binding, assigningTo: def.target)
                XCTAssertNil(conflict, "Default binding \(binding.displayString) for \(def.id) conflicted on isMac=\(isMac)")
            }
        }
    }

    func testSearchCommandDefaultsToCommandShiftFWithoutNavigationDuplicate() {
        let expected = HotkeyBinding(key: .character("f"), modifiers: [.command, .shift])
        for isMac in [true, false] {
            let (defaults, suite) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }

            let store = KeymapStore(defaults: defaults, isMac: isMac)
            XCTAssertEqual(store.binding(forCommandID: CommandID.searchWorkspace), expected)
        }
        XCTAssertNil(CommandRegistry.definition(for: .command(id: "navigation.search")))
        XCTAssertNil(CommandRegistry.definition(for: .command(id: "workspace.find-all")))
    }

    func testSavedCommandFileShortcutSurvivesReload() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let id = "/.commands/focus-layout-5699f3c1262e498d8a04987ba8f3076c"
        let target = CommandTarget.command(id: id)
        let binding = HotkeyBinding(key: .character("1"), modifiers: [.command, .option])
        let store = KeymapStore(defaults: defaults, isMac: true)
        store.setBinding(binding, for: target, title: "Focus Layout")

        let reloaded = KeymapStore(defaults: defaults, isMac: true)
        XCTAssertEqual(reloaded.customShortcutEntries.map(\.target), [target])
        XCTAssertEqual(reloaded.activeBinding(for: target, isLauncherOpen: false), binding)
        XCTAssertEqual(reloaded.title(for: target), "Focus Layout")
    }

    func testCustomTargetBindingPersistenceAndCustomShortcutEntries() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        let pathTarget = CommandTarget.openPath(CanonicalLogicalPath("/projects/spiti"))
        let binding = HotkeyBinding(key: .character("1"), modifiers: [.command, .option])

        store.setBinding(binding, for: pathTarget, title: "Spiti+")
        XCTAssertEqual(store.binding(for: pathTarget), binding)
        XCTAssertEqual(store.customShortcutEntries.count, 1)
        XCTAssertEqual(store.customShortcutEntries.first?.target, pathTarget)
        XCTAssertEqual(store.title(for: pathTarget), "Spiti+")

        // Built-in menuBar and viewLocal commands never leak into customShortcutEntries
        store.setBinding(
            HotkeyBinding(key: .character("y"), modifiers: [.command, .option]),
            for: .command(id: CommandID.calendarToday)
        )
        XCTAssertEqual(store.customShortcutEntries.count, 1)

        // Reload from UserDefaults
        let reloaded = KeymapStore(defaults: defaults, isMac: true)
        XCTAssertEqual(reloaded.binding(for: pathTarget), binding)
        XCTAssertEqual(reloaded.title(for: pathTarget), "Spiti+")
    }

    func testSavedLauncherOpenCommandAtomicCreationAndDeletionRemovesBoundOverride() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        let savedLauncher = CommandPipeline(
            title: "Spiti Hello",
            steps: [
                CommandPipelineStep(
                    commandID: CommandID.launcher,
                    arguments: [
                        LauncherCommandArgs.tab: .literal(.string(LauncherTab.paths.wireValue)),
                        LauncherCommandArgs.scope: .literal(.string("/projects/spiti")),
                        LauncherCommandArgs.query: .literal(.string("hello")),
                    ]
                )
            ]
        )
        let saved = try await saveBuiltInPipelineFixture(savedLauncher, to: store.compositeCommands)
        XCTAssertTrue(saved)
        let target = CommandTarget.pipeline(id: savedLauncher.id)
        let binding = HotkeyBinding(key: .character("2"), modifiers: [.command, .option])

        store.setBinding(binding, for: target, title: savedLauncher.title)
        XCTAssertEqual(store.compositeCommands.all.count, 1)
        XCTAssertEqual(store.binding(for: target), binding)

        store.compositeCommands.delete(id: savedLauncher.id)
        XCTAssertTrue(store.compositeCommands.all.isEmpty)
        XCTAssertNil(store.binding(for: target))
        XCTAssertTrue(store.customShortcutEntries.isEmpty)
    }

    func testPerElementResilientDecodingPreservesValidRecordsAcrossUnknownEntries() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let validTarget = CommandTarget.openPath(CanonicalLogicalPath("/projects/spiti"))
        let validBinding = HotkeyBinding(key: .character("2"), modifiers: [.command, .option])
        let validOverrideData = try JSONEncoder().encode([
            "target": AnyCodableBox(validTarget),
            "override": AnyCodableBox(KeymapOverride.custom(binding: validBinding, lastKnownTitle: "Spiti+")),
        ])
        let validOverrideJSON = String(decoding: validOverrideData, as: UTF8.self)
        let validArgJSON = String(
            decoding: try JSONEncoder().encode(CommandStepArgument.literal(.string("split-right"))),
            as: UTF8.self
        )
        let pipelineID = UUID()
        let stepID = UUID()

        let storedPayload = """
        {
          "overrides": [
            \(validOverrideJSON),
            {"target": {"unknownTargetKind": {"id": "\(UUID().uuidString)"}}, "override": {"unbound": {}}}
          ],
          "pipelines": [
            {
              "id": "\(pipelineID.uuidString)",
              "commandID": "pipeline.\(pipelineID.uuidString.lowercased())",
              "title": "Partial Open",
              "steps": [
                {
                  "id": "\(stepID.uuidString)",
                  "commandID": "\(CommandID.openURI)",
                  "arguments": {
                    "disposition": \(validArgJSON),
                    "uri": {"unrecognizedSlot": {}}
                  }
                }
              ]
            },
            {"corrupt": true}
          ]
        }
        """
        defaults.set(Data(storedPayload.utf8), forKey: KeymapStore.storageKey)

        let store = KeymapStore(defaults: defaults, isMac: true)
        XCTAssertEqual(store.binding(for: validTarget), validBinding)
        let loadedPipeline = try XCTUnwrap(store.compositeCommands.pipeline(id: pipelineID))
        XCTAssertEqual(loadedPipeline.title, "Partial Open")
        XCTAssertEqual(loadedPipeline.steps.first?.arguments[CommandParameterID.disposition], .literal(.string("split-right")))
        XCTAssertNil(loadedPipeline.steps.first?.arguments[OpenURIArguments.Parameter.uri.rawValue])

        // LauncherPinStore skips unknown targets without wiping valid pins.
        let pinStore = LauncherPinStore(namespace: "resilient-pins", defaults: defaults)
        let validPinJSON = String(decoding: try JSONEncoder().encode(PinnedLauncherEntry(target: validTarget)), as: UTF8.self)
        defaults.set(
            Data("[\(validPinJSON), {\"target\": {\"unknownTargetKind\": {\"id\": \"\(UUID().uuidString)\"}}}]".utf8),
            forKey: "spiti.launcherPins.v3.resilient-pins"
        )
        XCTAssertEqual(pinStore.pinnedTargets(), [validTarget])

        // LauncherHistoryStore skips unknown targets without wiping valid history.
        let historyStore = LauncherHistoryStore(namespace: "resilient-history", defaults: defaults)
        let validHistoryJSON = String(
            decoding: try JSONEncoder().encode(LauncherHistoryEntry(target: validTarget, useCount: 3, lastUsedAt: Date())),
            as: UTF8.self
        )
        defaults.set(
            Data("[\(validHistoryJSON), {\"target\": {\"unknownTargetKind\": {\"id\": \"\(UUID().uuidString)\"}}, \"useCount\": 1, \"lastUsedAt\": 0}]".utf8),
            forKey: "spiti.launcherHistory.v2.resilient-history"
        )
        XCTAssertEqual(historyStore.allEntries()[validTarget]?.useCount, 3)
    }

    private struct AnyCodableBox: Encodable {
        private let encodeClosure: (Encoder) throws -> Void
        init<T: Encodable>(_ value: T) {
            self.encodeClosure = value.encode(to:)
        }
        func encode(to encoder: Encoder) throws {
            try encodeClosure(encoder)
        }
    }

    func testLauncherOpenSuppressionBlocksReservedKeysAndActiveLauncherBindings() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)

        // Built-in Tab 1 (`⌘1`) is reserved in Launcher
        XCTAssertNotNil(store.activeBinding(for: .command(id: CommandID.selectTab1), isLauncherOpen: false))
        XCTAssertNil(store.activeBinding(for: .command(id: CommandID.selectTab1), isLauncherOpen: true))

        // Global custom binding sharing `⌘⇧K` (launcher.record-hotkey) is suppressed while Launcher is open
        let customTarget = CommandTarget.openPath(CanonicalLogicalPath("/projects/spiti"))
        let recordHotkey = HotkeyBinding(key: .character("k"), modifiers: [.command, .shift])
        store.setBinding(recordHotkey, for: customTarget, title: "Spiti+")
        XCTAssertEqual(store.activeBinding(for: customTarget, isLauncherOpen: false), recordHotkey)
        XCTAssertNil(store.activeBinding(for: customTarget, isLauncherOpen: true))

        // Non-colliding global custom binding remains active while Launcher is open (for re-entrant presets)
        let safeBinding = HotkeyBinding(key: .character("9"), modifiers: [.command, .option])
        store.setBinding(safeBinding, for: customTarget, title: "Spiti+")
        XCTAssertEqual(store.activeBinding(for: customTarget, isLauncherOpen: true), safeBinding)
    }

    func testLauncherScopeConflictRejectsReservedNavigationKeys() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        let cmd1 = HotkeyBinding(key: .character("1"), modifiers: .command)
        let conflict = store.conflict(for: cmd1, assigningTo: .command(id: CommandID.launcherRecordHotkey))
        guard case .launcherReserved = conflict else {
            return XCTFail("Expected .launcherReserved conflict for ⌘1 in .launcher scope, got \(String(describing: conflict))")
        }
        XCTAssertFalse(conflict!.canReplace)
    }

    func testReplaceBindingTransfersShortcutAndClearsPreviousOwner() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        let first = CommandTarget.openPath(CanonicalLogicalPath("/projects/a"))
        let second = CommandTarget.openPath(CanonicalLogicalPath("/projects/b"))
        let binding = HotkeyBinding(key: .character("8"), modifiers: [.command, .option])

        store.setBinding(binding, for: first, title: "A")
        store.replaceBinding(binding, for: second, title: "B")

        XCTAssertNil(store.binding(for: first))
        XCTAssertEqual(store.binding(for: second), binding)
    }

    func testEditorSettingsRendersNativeCollectionList() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-editor-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let workspaceStore = try WorkspaceStore(rootDirectory: tempDir)
        let sync = WorkspaceSyncCoordinator(store: workspaceStore, sharingEnabled: false)
        let keymap = KeymapStore(defaults: defaults, isMac: true)
        let prefs = EditorPreferencesStore(defaults: defaults)

        let host = UIHostingController(
            rootView: NavigationStack {
                EditorSettingsView(
                    store: workspaceStore,
                    sync: sync,
                    preferences: prefs,
                    keymap: keymap
                )
            }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findCollectionView(in view: UIView) -> UICollectionView? {
            if let cv = view as? UICollectionView { return cv }
            for subview in view.subviews {
                if let found = findCollectionView(in: subview) { return found }
            }
            return nil
        }

        XCTAssertNotNil(
            findCollectionView(in: host.view),
            "EditorSettingsView must render a native SwiftUI List (.insetGrouped -> UICollectionView)"
        )
    }

    func testCanonicalLogicalPathContainmentAndKeymapPathPruning() {
        let root = CanonicalLogicalPath.root
        let project = CanonicalLogicalPath("/projects/spiti")
        let note = CanonicalLogicalPath("/projects/spiti/inbox")
        let sibling = CanonicalLogicalPath("/projects/spiti-other/inbox")

        XCTAssertTrue(project.isEqualOrDescendant(of: project))
        XCTAssertTrue(note.isEqualOrDescendant(of: project))
        XCTAssertTrue(note.isEqualOrDescendant(of: root))
        XCTAssertFalse(sibling.isEqualOrDescendant(of: project))
        XCTAssertFalse(project.isEqualOrDescendant(of: note))

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        let b1 = HotkeyBinding(key: .character("1"), modifiers: [.command, .option])
        let b2 = HotkeyBinding(key: .character("2"), modifiers: [.command, .option])
        let b3 = HotkeyBinding(key: .character("3"), modifiers: [.command, .option])
        let b4 = HotkeyBinding(key: .character("4"), modifiers: [.command, .option])
        let b5 = HotkeyBinding(key: .character("5"), modifiers: [.command, .option])

        let pathTarget = CommandTarget.openPath(note)
        let scopedTarget = CommandTarget.command(id: CommandID.newNote, boundArguments: [NewNoteCommandArgs.directory: .string(project.authoredPath)])
        let paramTarget = CommandTarget.command(
            id: CommandID.newNote,
            boundArguments: [NewNoteCommandArgs.template: .string("/templates/daily"), NewNoteCommandArgs.directory: .string(note.rawValue)]
        )
        let relativeTarget = CommandTarget.command(
            id: CommandID.newNote,
            boundArguments: [NewNoteCommandArgs.directory: .string("spiti")]
        )
        let unrelatedTarget = CommandTarget.openPath(sibling)
        let pathParamKeys: (String) -> Set<String> = { id in
            id == CommandID.newNote ? [NewNoteCommandArgs.template, NewNoteCommandArgs.directory] : []
        }

        store.setBinding(b1, for: pathTarget, title: "Inbox")
        store.setBinding(b2, for: scopedTarget, title: "New Note")
        store.setBinding(b3, for: paramTarget, title: "Daily")
        store.setBinding(b4, for: relativeTarget, title: "Relative")
        store.setBinding(b5, for: unrelatedTarget, title: "Other")

        // Root is ignored to prevent accidental global wipes.
        store.prunePathOverrides(for: [.root], pathParameterIDs: pathParamKeys)
        XCTAssertEqual(store.binding(for: pathTarget), b1)

        // Pruning `/projects/spiti` removes scopedTarget without corrupting relative `directory: "spiti"`.
        store.prunePathOverrides(for: [project], pathParameterIDs: pathParamKeys)
        XCTAssertEqual(store.binding(for: pathTarget), b1)
        XCTAssertNil(store.binding(for: scopedTarget))
        XCTAssertEqual(store.binding(for: paramTarget), b3)
        XCTAssertEqual(store.binding(for: relativeTarget), b4)
        XCTAssertEqual(store.binding(for: unrelatedTarget), b5)

        // Pruning the child note itself releases its own and parameterized-path overrides while preserving unrelated targets.
        store.prunePathOverrides(for: [note], pathParameterIDs: pathParamKeys)
        XCTAssertNil(store.binding(for: pathTarget))
        XCTAssertNil(store.binding(for: paramTarget))
        XCTAssertEqual(store.binding(for: relativeTarget), b4)
        XCTAssertEqual(store.binding(for: unrelatedTarget), b5)
    }

    func testKeymapRekeyPathOverridesOnlyChangesPersonalTargetsAndHandlesCollisionsDeterministically() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        let oldDir = CanonicalLogicalPath("/projects/spiti")
        let newDir = CanonicalLogicalPath("/archive/spiti-2")
        let oldNote = CanonicalLogicalPath("/projects/spiti/inbox")
        let newNote = CanonicalLogicalPath("/archive/spiti-2/inbox")
        let oldImplicitSubdir = CanonicalLogicalPath("/projects/spiti/sub")
        let newImplicitSubdir = CanonicalLogicalPath("/archive/spiti-2/sub")
        let existingTarget = CanonicalLogicalPath("/archive/existing")
        let collidingSource = CanonicalLogicalPath("/projects/colliding")

        let bNote = HotkeyBinding(key: .character("i"), modifiers: [.command, .option])
        let bSub = HotkeyBinding(key: .character("s"), modifiers: [.command, .option])
        let bExisting = HotkeyBinding(key: .character("e"), modifiers: [.command, .option])
        let bColliding = HotkeyBinding(key: .character("c"), modifiers: [.command, .option])

        store.setBinding(bNote, for: .openPath(oldNote), title: "Inbox")
        store.setBinding(bSub, for: .openPath(oldImplicitSubdir), title: "Sub")
        store.setBinding(bExisting, for: .openPath(existingTarget), title: "Existing")
        store.setBinding(bColliding, for: .openPath(collidingSource), title: "Colliding")

        let launcherCommand = CommandPipeline(
            title: "Spiti Sub Actions",
            steps: [
                CommandPipelineStep(
                    commandID: CommandID.launcher,
                    arguments: [
                        LauncherCommandArgs.tab: .literal(.string(LauncherTab.commands.wireValue)),
                        LauncherCommandArgs.scope: .literal(.string(oldImplicitSubdir.rawValue)),
                    ]
                )
            ]
        )
        let savedLauncher = try await saveBuiltInPipelineFixture(launcherCommand, to: store.compositeCommands)
        XCTAssertTrue(savedLauncher)

        let pipeline = CommandPipeline(title: "Create in the nested folder", steps: [
            CommandPipelineStep(commandID: CommandID.newNote, arguments: [
                NewNoteCommandArgs.directory: .literal(.string(oldImplicitSubdir.rawValue)),
                NewNoteCommandArgs.title: .literal(.string(oldImplicitSubdir.rawValue)),
            ])
        ])
        let saved = try await saveBuiltInPipelineFixture(pipeline, to: store.compositeCommands)
        XCTAssertTrue(saved)

        store.rekeyPathOverrides(mapping: [
            oldNote: newNote,
            oldDir: newDir,
            collidingSource: existingTarget,
        ], pathParameterIDs: { commandID in
            switch commandID {
            case CommandID.newNote: return [NewNoteCommandArgs.directory, NewNoteCommandArgs.template]
            case CommandID.launcher: return [LauncherCommandArgs.scope]
            default: return []
            }
        })

        let savedDefinitions = KeymapStore(defaults: defaults).compositeCommands
        XCTAssertEqual(savedDefinitions.pipeline(id: pipeline.id)?.steps.first?.arguments, pipeline.steps.first?.arguments)
        XCTAssertEqual(savedDefinitions.pipeline(id: launcherCommand.id)?.steps.first?.arguments, launcherCommand.steps.first?.arguments)

        XCTAssertNil(store.binding(for: .openPath(oldNote)))
        XCTAssertEqual(store.binding(for: .openPath(newNote)), bNote)
        XCTAssertNil(store.binding(for: .openPath(oldImplicitSubdir)))
        XCTAssertEqual(store.binding(for: .openPath(newImplicitSubdir)), bSub)
        // Existing unmoved binding wins deterministically on collision.
        XCTAssertEqual(store.binding(for: .openPath(existingTarget)), bExisting)
        XCTAssertNil(store.binding(for: .openPath(collidingSource)))
    }

    func testResetAllHotkeysCommandRegisteredInCommandRegistry() {
        let def = CommandRegistry.definition(for: .command(id: CommandID.resetAllHotkeys))
        XCTAssertNotNil(def)
        XCTAssertEqual(def?.title, "Reset All Hotkeys")
        XCTAssertEqual(def?.scope, .global)
        XCTAssertEqual(def?.host, .dynamicShortcutsMenu)
    }

    func testNavigationModifierMapPersistsAndResetsInKeymapStore() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        XCTAssertEqual(store.navigationModifiers, .defaults)
        XCTAssertFalse(store.hasCustomizedNavigationModifiers)
        XCTAssertFalse(store.hasCustomizations)

        store.setNavigationModifiers([.option], for: .splitDown)
        store.setNavigationModifiers([.shift], for: .newWindow) // steals .shift from .splitRight
        XCTAssertTrue(store.hasCustomizedNavigationModifiers)
        XCTAssertTrue(store.hasCustomizations)
        XCTAssertEqual(store.navigationModifiers.modifiers(for: .splitDown), [.option])
        XCTAssertEqual(store.navigationModifiers.modifiers(for: .newWindow), [.shift])
        XCTAssertNil(store.navigationModifiers.modifiers(for: .splitRight))

        // Reload from UserDefaults
        let reloaded = KeymapStore(defaults: defaults, isMac: true)
        XCTAssertEqual(reloaded.navigationModifiers, store.navigationModifiers)

        // Reset navigation modifiers restores defaults
        reloaded.resetNavigationModifiers()
        XCTAssertEqual(reloaded.navigationModifiers, .defaults)
        XCTAssertFalse(reloaded.hasCustomizedNavigationModifiers)

        // resetAll also resets navigation modifiers
        reloaded.setNavigationModifiers([.control], for: .backgroundTab)
        XCTAssertTrue(reloaded.hasCustomizations)
        reloaded.resetAll()
        XCTAssertEqual(reloaded.navigationModifiers, .defaults)
        XCTAssertFalse(reloaded.hasCustomizations)
    }

    func testLauncherReservedKeysDeriveDynamicallyFromNavigationModifierMap() {
        // Default Mac map binds `.shift` to `.splitRight`, so `.shiftSubmit` is omitted (zero collision)
        let defaultMacEntries = LauncherReservedKeys.entries(isMac: true, modifierMap: .defaults)
        XCTAssertFalse(defaultMacEntries.contains(where: { $0.action == .shiftSubmit }))
        XCTAssertTrue(defaultMacEntries.contains(where: {
            $0.action == .dispositionSubmit(.splitRight)
                && $0.binding == HotkeyBinding(key: .returnKey, modifiers: [.shift])
        }))
        XCTAssertTrue(defaultMacEntries.contains(where: {
            $0.action == .dispositionSubmit(.newWindow)
                && $0.binding == HotkeyBinding(key: .returnKey, modifiers: [.command, .option])
        }))
        XCTAssertFalse(defaultMacEntries.contains(where: { $0.action == .dispositionSubmit(.splitDown) }))

        // Unbinding `.shift` re-enables `.shiftSubmit` (`⇧↩`) and binding `.control` to `.splitDown` registers `⌃↩`
        var customMap = NavigationModifierMap.defaults
        customMap.set(nil, for: .splitRight)
        customMap.set([.control], for: .splitDown)

        let customMacEntries = LauncherReservedKeys.entries(isMac: true, modifierMap: customMap)
        XCTAssertTrue(customMacEntries.contains(where: {
            $0.action == .shiftSubmit && $0.binding == HotkeyBinding(key: .returnKey, modifiers: [.shift])
        }))
        XCTAssertTrue(customMacEntries.contains(where: {
            $0.action == .dispositionSubmit(.splitDown)
                && $0.binding == HotkeyBinding(key: .returnKey, modifiers: [.control])
        }))

        // Non-Mac keeps `.shiftSubmit` and omits Mac disposition Return chords
        let iosEntries = LauncherReservedKeys.entries(isMac: false, modifierMap: .defaults)
        XCTAssertTrue(iosEntries.contains(where: { $0.action == .shiftSubmit }))
        XCTAssertFalse(iosEntries.contains(where: {
            if case .dispositionSubmit = $0.action { return true }
            return false
        }))
    }

    func testReopenClosedTabUsesShiftCmdTWithoutConflictingWithCalendarToday() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(CommandID.normalize(CommandID.reopenClosedTab), CommandID.reopenClosedTab)

        let macStore = KeymapStore(defaults: defaults, isMac: true)
        XCTAssertEqual(
            macStore.binding(for: .command(id: CommandID.reopenClosedTab)),
            HotkeyBinding(key: .character("t"), modifiers: [.command, .shift])
        )
        XCTAssertEqual(
            macStore.binding(for: .command(id: CommandID.calendarToday)),
            HotkeyBinding(key: .character("t"), modifiers: [.command, .control])
        )

        let ipadStore = KeymapStore(defaults: defaults, isMac: false)
        XCTAssertNil(ipadStore.binding(for: .command(id: CommandID.reopenClosedTab)))
        XCTAssertEqual(
            ipadStore.binding(for: .command(id: CommandID.calendarToday)),
            HotkeyBinding(key: .character("t"), modifiers: .command)
        )
    }

    func testCustomHotkeysOnMenuBarAndDynamicCommandsAreNeverStranded() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)

        // Commands hosted in SpitiCommands' File -> New menu keep host == .menuBar
        // (and attach .hotkeyShortcut in SpitiCommands) so they never duplicate in Shortcuts.
        let menuHostedIDs = [CommandID.newContact, CommandID.newView, CommandID.newTemplate]
        for (idx, id) in menuHostedIDs.enumerated() {
            XCTAssertEqual(CommandRegistry.host(for: .command(id: id)), .menuBar, "\(id) should be menuBar-hosted")
            let binding = HotkeyBinding(key: .character("\(idx + 1)"), modifiers: [.control, .option])
            store.setBinding(binding, for: .command(id: id))
            XCTAssertFalse(
                store.customShortcutEntries.contains(where: { $0.target == .command(id: id) }),
                "\(id) is menuBar-hosted and must not duplicate in customShortcutEntries"
            )
        }

        // Commands with no menu bar button or view-local shortcut must route through
        // .dynamicShortcutsMenu so user-recorded hotkeys register in CommandMenu("Shortcuts").
        let dynamicIDs = [CommandID.addDevice, CommandID.insertInlineView, CommandID.insertKanbanColumn]
        for (idx, id) in dynamicIDs.enumerated() {
            XCTAssertEqual(CommandRegistry.host(for: .command(id: id)), .dynamicShortcutsMenu, "\(id) should route through Shortcuts menu")
            let binding = HotkeyBinding(key: .character("\(idx + 4)"), modifiers: [.control, .option])
            store.setBinding(binding, for: .command(id: id))
            XCTAssertTrue(
                store.customShortcutEntries.contains(where: { $0.target == .command(id: id) && $0.binding == binding }),
                "\(id) must appear in customShortcutEntries when bound"
            )
        }

        // Only commands with an actual view-local .hotkeyShortcut(...) registration may claim .viewLocal.
        let viewLocalIDs = CommandRegistry.builtIns.filter { $0.host == .viewLocal }.map(\.id)
        XCTAssertEqual(viewLocalIDs, [CommandID.calendarToday])
    }
}
