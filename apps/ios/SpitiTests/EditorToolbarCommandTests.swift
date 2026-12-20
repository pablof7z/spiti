import Foundation
import Testing
@testable import Spiti

@Suite("Editor Toolbar & Unified Editor Commands")
@MainActor
struct EditorToolbarCommandTests {

    @Test("Mac editor toolbar defaults to hidden and toggles with last visible placement")
    func toolbarPreferencesDefaultAndToggle() {
        let suiteName = "spiti.test.editor-prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = EditorPreferencesStore(defaults: defaults)
        #expect(store.toolbarPlacement == .hidden)
        #expect(store.lastVisiblePlacement == .floatingLeftRail)

        // Toggling from hidden restores default visible placement (floating left rail)
        store.toggleToolbar()
        #expect(store.toolbarPlacement == .floatingLeftRail)

        // Switching to top bar remembers top bar as last visible placement
        store.toolbarPlacement = .topBar
        #expect(store.lastVisiblePlacement == .topBar)

        // Toggling hides, and toggling again returns to top bar
        store.toggleToolbar()
        #expect(store.toolbarPlacement == .hidden)
        store.toggleToolbar()
        #expect(store.toolbarPlacement == .topBar)

        // Persists across reload
        let reloaded = EditorPreferencesStore(defaults: defaults)
        #expect(reloaded.toolbarPlacement == .topBar)
        #expect(reloaded.lastVisiblePlacement == .topBar)
    }

    @Test("All editor CommandIDs map cleanly and have unique default Mac hotkeys")
    func editorCommandRegistryMappingAndHotkeys() {
        #expect(CommandID.editorAction(for: CommandID.editorToggleBold) == .toggleBold)
        #expect(CommandID.editorAction(for: CommandID.editorToggleBullet) == .toggleBullet)
        #expect(CommandID.editorAction(for: CommandID.editorToggleChecklist) == .toggleChecklist)
        #expect(CommandID.editorAction(for: CommandID.editorHeading1) == .heading(.h1))
        #expect(CommandID.editorAction(for: CommandID.editorHeading2) == .heading(.h2))
        #expect(CommandID.editorAction(for: CommandID.editorHeading3) == .heading(.h3))
        #expect(CommandID.editorAction(for: CommandID.editorBody) == .heading(.body))
        #expect(CommandID.editorAction(for: CommandID.editorCreatePage) == .createPageFromSelection)
        #expect(CommandID.editorAction(for: CommandID.editorAttachPhoto) == .attach(.photoLibrary))
        #expect(CommandID.editorAction(for: CommandID.editorTakePhoto) == .attach(.takePhoto))
        #expect(CommandID.editorAction(for: CommandID.editorRecordVoiceNote) == .attach(.recordVoiceNote))
        #expect(CommandID.editorAction(for: CommandID.editorChooseFile) == .attach(.chooseFile))

        // Verify zero default Mac hotkey collisions across all global built-in commands
        var seenMacBindings: [HotkeyBinding: String] = [:]
        for def in CommandRegistry.builtIns where def.scope == .global {
            if let binding = def.macDefault {
                #expect(
                    seenMacBindings[binding] == nil,
                    "Duplicate Mac default hotkey \(binding.displayString) between \(seenMacBindings[binding] ?? "") and \(def.id)"
                )
                seenMacBindings[binding] = def.id
            }
        }
    }

    @Test("Editor commands restore blurred prose selection instead of no-oping or appending")
    func editorCommandsRestoreBlurredProseSelection() {
        let session = SegmentedEditorSession()
        session.persistDebounceNanoseconds = 0
        session.loadFromBody("# Title\n\nHello world from Spiti", preserveBlockIDs: false)

        guard case .prose(let proseID, _) = session.parsed.blocks.first else {
            Issue.record("Expected initial prose block")
            return
        }

        // User selects "world" (UTF-16 range 6..11) in prose, then Command Palette steals focus.
        let selection = NSRange(location: 6, length: 5)
        session.focusProseBlock(proseID, selection: selection)
        let tokenBeforeBlur = session.proseFocusTokens[proseID, default: 0]
        session.setSelection(nil, pruneEmptyProse: false)

        // Formatting must still report available while Launcher is open.
        #expect(session.canPerformProseFormatting == true)

        // Dispatching Editor: Toggle Bold restores focus + exact selection and triggers .toggleBold.
        let didRunBold = session.performEditorCommand(.toggleBold)
        #expect(didRunBold == true)
        #expect(session.focusedProseID == proseID)
        #expect(session.proseFocusSelection == selection)
        #expect(session.proseAction == .toggleBold)
        #expect(session.proseFocusTokens[proseID, default: 0] == tokenBeforeBlur + 1)
        #expect(session.parsed.blocks.count == 1)

        // Simulate blur again and run Editor: Heading 2 — must target same prose block, not append.
        session.proseAction = .none
        session.setSelection(nil, pruneEmptyProse: false)
        let didRunH2 = session.performEditorCommand(.heading(.h2))
        #expect(didRunH2 == true)
        #expect(session.focusedProseID == proseID)
        #expect(session.proseAction == .setHeading(.h2))
        #expect(session.parsed.blocks.count == 1)
    }

    @Test("ActiveEditorTarget routes attachment commands to registered session")
    func activeEditorTargetRoutesAttachCommands() {
        let target = ActiveEditorTarget()
        let session = SegmentedEditorSession()
        session.loadFromBody("# Note\n\nBody", preserveBlockIDs: false)

        var received: [EditorAttachmentAction] = []
        session.onAttach = { received.append($0) }

        #expect(target.canEdit == false)
        #expect(target.perform(.attach(.recordVoiceNote)) == false)

        target.register(session: session)
        #expect(target.canEdit == true)
        #expect(target.perform(.attach(.recordVoiceNote)) == true)
        #expect(received == [.recordVoiceNote])

        target.unregister(session: session)
        #expect(target.canEdit == false)
    }
}
