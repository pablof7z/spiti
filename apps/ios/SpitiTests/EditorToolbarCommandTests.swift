import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import Testing
import UIKit
@testable import Spiti
@testable import SpitiCore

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
        let tokenBeforeBlur = session.proseFocusTokens[ProseSliceID(blockID: proseID), default: 0]
        session.setSelection(nil, pruneEmptyProse: false)

        // Formatting must still report available while Launcher is open.
        #expect(session.canPerformProseFormatting == true)

        // Dispatching Editor: Toggle Bold restores focus + exact selection and triggers .toggleBold.
        let didRunBold = session.performEditorCommand(.toggleBold)
        #expect(didRunBold == true)
        #expect(session.focusedProseID == proseID)
        #expect(session.proseFocusSelection == selection)
        #expect(session.proseAction == .toggleBold)
        #expect(session.proseFocusTokens[ProseSliceID(blockID: proseID), default: 0] == tokenBeforeBlur + 1)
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

    @Test("Mac toolbar slot resolution respects editing focus and substitutes plugin toolbar modes cleanly")
    func macToolbarVisibilityRequiresEditingFocus() {
        let unfocused = SegmentedToolbarState(allowsDocumentEditing: true, hasEditingFocus: false)
        let focused = SegmentedToolbarState(allowsDocumentEditing: true, hasEditingFocus: true)
        let readOnly = SegmentedToolbarState(allowsDocumentEditing: false, hasEditingFocus: true)

        // Unfocused note never shows editing toolbar
        #expect(MacEditorToolbarPlacement.topBar.resolvedSlot(isActiveWorkspacePane: true, toolbarState: unfocused, hasPluginToolbarMode: false, paneWidth: 700) == .none)
        #expect(MacEditorToolbarPlacement.floatingLeftRail.resolvedSlot(isActiveWorkspacePane: true, toolbarState: unfocused, hasPluginToolbarMode: false, paneWidth: 700) == .none)

        // Focused note shows only the selected visible mode on the active pane
        #expect(MacEditorToolbarPlacement.hidden.resolvedSlot(isActiveWorkspacePane: true, toolbarState: focused, hasPluginToolbarMode: false, paneWidth: 700) == .none)
        #expect(MacEditorToolbarPlacement.topBar.resolvedSlot(isActiveWorkspacePane: true, toolbarState: focused, hasPluginToolbarMode: false, paneWidth: 700) == .topBar)
        #expect(MacEditorToolbarPlacement.topBar.resolvedSlot(isActiveWorkspacePane: false, toolbarState: focused, hasPluginToolbarMode: false, paneWidth: 700) == .none)
        #expect(MacEditorToolbarPlacement.floatingLeftRail.resolvedSlot(isActiveWorkspacePane: true, toolbarState: focused, hasPluginToolbarMode: false, paneWidth: 700) == .floatingLeftRail)
        #expect(MacEditorToolbarPlacement.floatingLeftRail.resolvedSlot(isActiveWorkspacePane: true, toolbarState: focused, hasPluginToolbarMode: false, paneWidth: 420) == .none)
        #expect(MacEditorToolbarPlacement.floatingLeftRail.resolvedSlot(isActiveWorkspacePane: false, toolbarState: focused, hasPluginToolbarMode: false, paneWidth: 700) == .none)

        // Read-only note never shows editing toolbar
        #expect(MacEditorToolbarPlacement.topBar.resolvedSlot(isActiveWorkspacePane: true, toolbarState: readOnly, hasPluginToolbarMode: false, paneWidth: 700) == .none)
        #expect(MacEditorToolbarPlacement.floatingLeftRail.resolvedSlot(isActiveWorkspacePane: true, toolbarState: readOnly, hasPluginToolbarMode: false, paneWidth: 700) == .none)

        // Active plugin toolbar mode substitutes topBar -> topBar, floatingLeftRail -> floatingLeftRail,
        // hidden -> floatingLeftRail (falling back to topBar when narrow), even when unfocused or read-only
        #expect(MacEditorToolbarPlacement.topBar.resolvedSlot(isActiveWorkspacePane: true, toolbarState: unfocused, hasPluginToolbarMode: true, paneWidth: 700) == .topBar)
        #expect(MacEditorToolbarPlacement.floatingLeftRail.resolvedSlot(isActiveWorkspacePane: true, toolbarState: unfocused, hasPluginToolbarMode: true, paneWidth: 700) == .floatingLeftRail)
        #expect(MacEditorToolbarPlacement.hidden.resolvedSlot(isActiveWorkspacePane: true, toolbarState: unfocused, hasPluginToolbarMode: true, paneWidth: 700) == .floatingLeftRail)
        #expect(MacEditorToolbarPlacement.hidden.resolvedSlot(isActiveWorkspacePane: true, toolbarState: readOnly, hasPluginToolbarMode: true, paneWidth: 420) == .topBar)
        #expect(MacEditorToolbarPlacement.hidden.resolvedSlot(isActiveWorkspacePane: false, toolbarState: focused, hasPluginToolbarMode: true, paneWidth: 700) == .none)
    }

    @Test("SegmentedEditorSession toolbarState.hasEditingFocus tracks cursor placement and dismissal")
    func sessionToolbarStateTracksEditingFocus() {
        let session = SegmentedEditorSession()
        session.persistDebounceNanoseconds = 0
        session.loadFromBody("# Title\n\nHello world", preserveBlockIDs: false)

        // Newly loaded note without cursor placed has no editing focus
        #expect(session.toolbarState.hasEditingFocus == false)

        // Placing cursor at document top enters editing focus
        session.focusDocumentTop()
        #expect(session.toolbarState.hasEditingFocus == true)

        // Placing cursor in prose keeps editing focus and enables prose formatting
        guard case .prose(let proseID, _) = session.parsed.blocks.first else {
            Issue.record("Expected prose block")
            return
        }
        session.focusProseBlock(proseID, selection: NSRange(location: 0, length: 5))
        #expect(session.toolbarState.hasEditingFocus == true)
        #expect(session.toolbarState.canFormatProse == true)

        // Dismissing editing clears focus and hides toolbar
        session.dismissEditing()
        #expect(session.toolbarState.hasEditingFocus == false)
        #expect(session.toolbarState.canFormatProse == false)
    }

    #if targetEnvironment(macCatalyst)
    @Test("Disposable Mac UI hosting verifies Floating Left Rail appears only with editing focus and preserves formatting")
    func disposableMacUIFloatingRailFocusLifecycle() async {
        let suiteName = "spiti.test.mac-toolbar-ui.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EditorPreferencesStore(defaults: defaults)
        prefs.toolbarPlacement = .floatingLeftRail

        let session = SegmentedEditorSession()
        session.persistDebounceNanoseconds = 0
        session.loadFromBody("# Note\n\nHello world", preserveBlockIDs: false)
        guard case .prose(let proseID, _) = session.parsed.blocks.first else {
            Issue.record("Expected prose block")
            return
        }

        var railVisible = false
        let rootView = Color.clear
            .frame(width: 720, height: 500)
            .modifier(
                SegmentedEditorToolbarModifier(
                    session: session,
                    editorPrefs: prefs,
                    onFloatingRailVisibilityChanged: { railVisible = $0 }
                )
            )
            .environment(\.isActiveWorkspacePane, true)

        let host = UIHostingController(rootView: rootView)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 720, height: 500)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 720, height: 500))
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        func waitForRailVisibility(_ expected: Bool) async {
            for _ in 0..<25 {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                if railVisible == expected { return }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }

        // 1. Unfocused note: Floating Left Rail must NOT be mounted
        await waitForRailVisibility(false)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(railVisible == false)

        // 2. Place cursor in prose: Floating Left Rail MUST appear
        session.focusProseBlock(proseID, selection: NSRange(location: 0, length: 5))
        await waitForRailVisibility(true)
        #expect(railVisible == true)

        // 3. Running bold preserves focus and triggers .toggleBold
        #expect(session.performEditorCommand(.toggleBold) == true)
        #expect(session.focusedProseID == proseID)
        #expect(session.proseAction == .toggleBold)

        // 4. Dismissing editing focus hides Floating Left Rail again
        session.dismissEditing()
        await waitForRailVisibility(false)
        #expect(railVisible == false)
    }
    #endif
}
