import SwiftUI
import XCTest
@testable import Spiti

@MainActor
final class HotkeysTests: XCTestCase {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "SpitiHotkeysTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    func testDefaultBindingsHaveNoSameScopeConflictsOnMacOrIOS() {
        for isMac in [true, false] {
            let (defaults, suite) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }

            let store = HotkeysStore(defaults: defaults, isMac: isMac)
            for action in HotkeyAction.allCases {
                guard isMac || !action.isMacOnly else { continue }
                guard let binding = store.binding(for: action) else { continue }
                let conflict = store.conflictingAction(for: binding, excluding: action)
                XCTAssertNil(
                    conflict,
                    "Default hotkey \(binding.displayString) for \(action.rawValue) conflicts with \(conflict?.rawValue ?? "") (isMac=\(isMac))"
                )
            }
        }
    }

    func testCustomAndUnboundOverridesPersistAcrossReloads() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = HotkeysStore(defaults: defaults, isMac: true)
        let customQuickOpen = HotkeyBinding(key: .character("p"), modifiers: [.command, .shift])

        store.setBinding(customQuickOpen, for: .quickOpen)
        store.setBinding(nil, for: .findInAllNotes)

        XCTAssertEqual(store.binding(for: .quickOpen), customQuickOpen)
        XCTAssertNil(store.binding(for: .findInAllNotes))
        XCTAssertTrue(store.isCustomized(.quickOpen))
        XCTAssertTrue(store.isCustomized(.findInAllNotes))
        XCTAssertEqual(store.customizedCount, 2)

        let reloaded = HotkeysStore(defaults: defaults, isMac: true)
        XCTAssertEqual(reloaded.binding(for: .quickOpen), customQuickOpen)
        XCTAssertNil(reloaded.binding(for: .findInAllNotes))
        XCTAssertEqual(reloaded.customizedCount, 2)
    }

    func testReassigningDefaultPrunesOverride() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = HotkeysStore(defaults: defaults, isMac: true)
        let original = store.binding(for: .searchWorkspace)
        let custom = HotkeyBinding(key: .character("l"), modifiers: .command)

        store.setBinding(custom, for: .searchWorkspace)
        XCTAssertTrue(store.isCustomized(.searchWorkspace))

        store.setBinding(original, for: .searchWorkspace)
        XCTAssertFalse(store.isCustomized(.searchWorkspace))
        XCTAssertFalse(store.hasCustomizations)
    }

    func testConflictDetectionRespectsScopeAndReplaceUnbindsPreviousOwner() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = HotkeysStore(defaults: defaults, isMac: true)
        let cmdK = HotkeyBinding(key: .character("k"), modifiers: .command)

        // Global action detects global conflict
        XCTAssertEqual(store.conflictingAction(for: cmdK, excluding: .quickOpen), .searchWorkspace)

        // Quick Open scoped action does not conflict with global Search Workspace
        XCTAssertNil(store.conflictingAction(for: cmdK, excluding: .quickOpenTogglePin))

        // Replacing moves the binding and clears the previous owner
        store.replaceBinding(cmdK, for: .quickOpen)
        XCTAssertEqual(store.binding(for: .quickOpen), cmdK)
        XCTAssertNil(store.binding(for: .searchWorkspace))
    }

    func testActiveShortcutSuspendsWhileRecording() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = HotkeysStore(defaults: defaults, isMac: true)
        XCTAssertNotNil(store.activeShortcut(for: .newNote))

        store.isRecording = true
        XCTAssertNil(store.activeShortcut(for: .newNote))

        store.isRecording = false
        XCTAssertNotNil(store.activeShortcut(for: .newNote))
    }

    func testResetSingleAndResetAll() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = HotkeysStore(defaults: defaults, isMac: true)
        store.setBinding(HotkeyBinding(key: .character("j"), modifiers: .command), for: .newNote)
        store.setBinding(nil, for: .back)
        XCTAssertEqual(store.customizedCount, 2)

        store.reset(.newNote)
        XCTAssertFalse(store.isCustomized(.newNote))
        XCTAssertTrue(store.isCustomized(.back))

        store.resetAll()
        XCTAssertFalse(store.hasCustomizations)
        XCTAssertEqual(store.binding(for: .back), HotkeyBinding(key: .character("["), modifiers: .command))
    }

    func testDisplaySymbolsAndValidation() {
        let combo = HotkeyBinding(key: .leftArrow, modifiers: [.command, .option])
        XCTAssertEqual(combo.displayString, "⌥⌘←")
        XCTAssertEqual(combo.accessibilityLabel, "Option Command Left Arrow")
        XCTAssertTrue(combo.isValidForAssignment)

        let allMods = HotkeyBinding(key: .character("f"), modifiers: [.command, .shift, .option, .control])
        XCTAssertEqual(allMods.displayString, "⌃⌥⇧⌘F")

        let bareLetter = HotkeyBinding(key: .character("a"), modifiers: [])
        XCTAssertFalse(bareLetter.isValidForAssignment)

        let shiftOnlyLetter = HotkeyBinding(key: .character("a"), modifiers: .shift)
        XCTAssertFalse(shiftOnlyLetter.isValidForAssignment)

        let fKey = HotkeyBinding(key: .function(5), modifiers: [])
        XCTAssertTrue(fKey.isValidForAssignment)
        XCTAssertEqual(fKey.displayString, "F5")
    }

    func testPlatformCategoryFiltering() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let macStore = HotkeysStore(defaults: defaults, isMac: true)
        XCTAssertEqual(macStore.availableCategories, [.general, .search, .navigation, .tabs, .splitPanes])
        XCTAssertEqual(macStore.primaryActions(in: .tabs), [.newTab, .newBrowserTab, .previousTab, .nextTab])

        let iosStore = HotkeysStore(defaults: defaults, isMac: false)
        XCTAssertEqual(iosStore.availableCategories, [.general, .search, .navigation])
        XCTAssertFalse(iosStore.actions(in: .general).contains(.close))
        XCTAssertTrue(iosStore.actions(in: .general).contains(.saveNote))
        XCTAssertFalse(iosStore.actions(in: .navigation).contains(.toggleSidebar))
        XCTAssertFalse(iosStore.actions(in: .navigation).contains(.toggleProperties))
    }

    func testTogglePropertiesHotkeyDefaultBindingAndScope() {
        let expected = HotkeyBinding(key: .character("i"), modifiers: [.command, .option])
        XCTAssertEqual(HotkeyAction.toggleProperties.title, "Toggle Properties")
        XCTAssertEqual(HotkeyAction.toggleProperties.category, .navigation)
        XCTAssertEqual(HotkeyAction.toggleProperties.scope, .global)
        XCTAssertTrue(HotkeyAction.toggleProperties.isMacOnly)

        let (macDefaults, macSuite) = makeDefaults()
        defer { macDefaults.removePersistentDomain(forName: macSuite) }
        let macStore = HotkeysStore(defaults: macDefaults, isMac: true)
        XCTAssertEqual(macStore.binding(for: .toggleProperties), expected)
        XCTAssertNil(macStore.conflictingAction(for: expected, excluding: .toggleProperties))

        let (iosDefaults, iosSuite) = makeDefaults()
        defer { iosDefaults.removePersistentDomain(forName: iosSuite) }
        let iosStore = HotkeysStore(defaults: iosDefaults, isMac: false)
        XCTAssertNil(iosStore.binding(for: .toggleProperties))
    }

    func testSaveNoteHotkeyDefaultBindingAndScope() {
        let expected = HotkeyBinding(key: .character("s"), modifiers: .command)
        XCTAssertEqual(HotkeyAction.saveNote.rawValue, "saveNote")
        XCTAssertEqual(HotkeyAction.saveNote.title, "Save Note")
        XCTAssertEqual(HotkeyAction.saveNote.scope, .global)
        XCTAssertEqual(HotkeyAction.saveNote.category, .general)
        XCTAssertFalse(HotkeyAction.saveNote.isMacOnly)

        for isMac in [true, false] {
            let (defaults, suite) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }

            let store = HotkeysStore(defaults: defaults, isMac: isMac)
            XCTAssertEqual(store.binding(for: .saveNote), expected)
            XCTAssertNil(store.conflictingAction(for: expected, excluding: .saveNote))
        }
    }

    func testHotkeysUISupportByPlatform() {
        XCTAssertTrue(DevicePlatform.supportsHotkeysUI(isMac: true, idiom: .mac))
        XCTAssertTrue(DevicePlatform.supportsHotkeysUI(isMac: true, idiom: .pad))
        XCTAssertTrue(DevicePlatform.supportsHotkeysUI(isMac: true, idiom: .phone))
        XCTAssertTrue(DevicePlatform.supportsHotkeysUI(isMac: false, idiom: .pad))
        XCTAssertFalse(DevicePlatform.supportsHotkeysUI(isMac: false, idiom: .phone))
    }
}
