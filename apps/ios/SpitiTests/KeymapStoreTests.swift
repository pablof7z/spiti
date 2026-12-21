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
        XCTAssertEqual(String(data: encoded, encoding: .utf8), "\"\\/projects\\/spiti\"")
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

    func testCustomTargetBindingPersistenceAndCustomShortcutEntries() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        let pathTarget = CommandTarget.path(CanonicalLogicalPath("/projects/spiti"))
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

    func testPresetAtomicCreationAndDeletionRemovesBoundOverride() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        let preset = LauncherPreset(
            title: "Spiti Hello",
            spec: LauncherPresetSpec(tab: .paths, scopePath: CanonicalLogicalPath("/projects/spiti"), query: "hello")
        )
        let target = CommandTarget.launcherPreset(id: preset.id)
        let binding = HotkeyBinding(key: .character("2"), modifiers: [.command, .option])

        store.savePreset(preset)
        store.setBinding(binding, for: target, title: preset.title)
        XCTAssertEqual(store.presets.count, 1)
        XCTAssertEqual(store.binding(for: target), binding)

        store.deletePreset(id: preset.id)
        XCTAssertTrue(store.presets.isEmpty)
        XCTAssertNil(store.binding(for: target))
        XCTAssertTrue(store.customShortcutEntries.isEmpty)
    }

    func testLauncherOpenSuppressionBlocksReservedKeysAndActiveLauncherBindings() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)

        // Built-in Tab 1 (`⌘1`) is reserved in Launcher
        XCTAssertNotNil(store.activeBinding(for: .command(id: CommandID.selectTab1), isLauncherOpen: false))
        XCTAssertNil(store.activeBinding(for: .command(id: CommandID.selectTab1), isLauncherOpen: true))

        // Global custom binding sharing `⌘⇧K` (launcher.record-hotkey) is suppressed while Launcher is open
        let customTarget = CommandTarget.path(CanonicalLogicalPath("/projects/spiti"))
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
        let first = CommandTarget.path(CanonicalLogicalPath("/projects/a"))
        let second = CommandTarget.path(CanonicalLogicalPath("/projects/b"))
        let binding = HotkeyBinding(key: .character("8"), modifiers: [.command, .option])

        store.setBinding(binding, for: first, title: "A")
        store.replaceBinding(binding, for: second, title: "B")

        XCTAssertNil(store.binding(for: first))
        XCTAssertEqual(store.binding(for: second), binding)
    }

    func testHotkeysSettingsRendersNativeCollectionListAndCustomSections() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        let preset = LauncherPreset(
            title: "Spiti Hello",
            spec: LauncherPresetSpec(tab: .paths, scopePath: CanonicalLogicalPath("/projects/spiti"), query: "hello")
        )
        store.savePreset(preset)
        store.setBinding(
            HotkeyBinding(key: .character("1"), modifiers: [.command, .option]),
            for: .path(CanonicalLogicalPath("/projects/spiti")),
            title: "Spiti+"
        )

        let host = UIHostingController(
            rootView: NavigationStack {
                HotkeysSettingsView(keymap: store)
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
            "HotkeysSettingsView must render a native SwiftUI List (.insetGrouped -> UICollectionView)"
        )
    }

    func testNavigationModifierMapPersistsAndResetsInKeymapStore() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeymapStore(defaults: defaults, isMac: true)
        XCTAssertEqual(store.navigationModifiers, .defaults)
        XCTAssertFalse(store.hasCustomizedNavigationModifiers)
        XCTAssertFalse(store.hasCustomizations)

        store.setNavigationModifiers([.option], for: .splitBelow)
        store.setNavigationModifiers([.shift], for: .newWindow) // steals .shift from .splitRight
        XCTAssertTrue(store.hasCustomizedNavigationModifiers)
        XCTAssertTrue(store.hasCustomizations)
        XCTAssertEqual(store.navigationModifiers.modifiers(for: .splitBelow), [.option])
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
        XCTAssertFalse(defaultMacEntries.contains(where: { $0.action == .dispositionSubmit(.splitBelow) }))

        // Unbinding `.shift` re-enables `.shiftSubmit` (`⇧↩`) and binding `.control` to `.splitBelow` registers `⌃↩`
        var customMap = NavigationModifierMap.defaults
        customMap.set(nil, for: .splitRight)
        customMap.set([.control], for: .splitBelow)

        let customMacEntries = LauncherReservedKeys.entries(isMac: true, modifierMap: customMap)
        XCTAssertTrue(customMacEntries.contains(where: {
            $0.action == .shiftSubmit && $0.binding == HotkeyBinding(key: .returnKey, modifiers: [.shift])
        }))
        XCTAssertTrue(customMacEntries.contains(where: {
            $0.action == .dispositionSubmit(.splitBelow)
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
}
