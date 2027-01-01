import SpitiExtensionPoints
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import UIKit
import XCTest
import NotesPeer
@testable import Spiti
@testable import SpitiCore

@MainActor
final class SettingsTests: XCTestCase {
    func testNamesPersistIndependentlyAndMustBeNonblank() throws {
        let first = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let second = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let firstStore = try WorkspaceStore(rootDirectory: first)
        let secondStore = try WorkspaceStore(rootDirectory: second)
        try firstStore.setDisplayName(" Alice ")
        try secondStore.setDisplayName("Bob")
        XCTAssertThrowsError(try firstStore.setDisplayName("  "))
        XCTAssertEqual(try WorkspaceStore(rootDirectory: first).displayName, "Alice")
        XCTAssertEqual(try WorkspaceStore(rootDirectory: second).displayName, "Bob")
    }

    func testUpdatingDisplayNameSyncsLocalStoreAndGroupRoster() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: true)
        try sync.createGroup(name: "Household", displayName: "Pablo (iPhone)")

        XCTAssertEqual(store.displayName, "Pablo (iPhone)")
        XCTAssertEqual(store.roster?.currentMember?.name, "Pablo (iPhone)")

        try sync.updateDisplayName("  Pablo  ")
        XCTAssertEqual(store.displayName, "Pablo")
        XCTAssertEqual(store.roster?.currentMember?.name, "Pablo")
        XCTAssertThrowsError(try sync.updateDisplayName("   "))

        let reloaded = try WorkspaceStore(rootDirectory: dir)
        XCTAssertEqual(reloaded.displayName, "Pablo")
        XCTAssertEqual(reloaded.roster?.currentMember?.name, "Pablo")
    }

    func testAvatarPersistsSyncsToGroupRosterAndCanBeRemoved() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: true)
        try sync.createGroup(name: "Household", displayName: "Pablo")

        let source = makeRectImage(size: CGSize(width: 600, height: 300), color: .systemTeal)
        let avatarData = try XCTUnwrap(WorkspaceMedia.prepareAvatarJPEGData(from: source))
        XCTAssertLessThanOrEqual(avatarData.count, WorkspaceMedia.avatarMaxBytes)
        let decoded = try XCTUnwrap(WorkspaceMedia.avatarImage(for: avatarData))
        XCTAssertEqual(Int(decoded.size.width), Int(decoded.size.height))
        XCTAssertLessThanOrEqual(Int(decoded.size.width), Int(WorkspaceMedia.avatarMaxDimension))

        try sync.updateProfile(displayName: "Pablo", avatarData: avatarData)
        XCTAssertEqual(store.avatarData, avatarData)
        XCTAssertEqual(store.roster?.currentMember?.avatarData, avatarData)

        let reloaded = try WorkspaceStore(rootDirectory: dir)
        XCTAssertEqual(reloaded.avatarData, avatarData)
        XCTAssertEqual(reloaded.roster?.currentMember?.avatarData, avatarData)

        try sync.updateProfile(displayName: "Pablo", avatarData: nil)
        XCTAssertNil(store.avatarData)
        XCTAssertNil(store.roster?.currentMember?.avatarData)

        let reloadedCleared = try WorkspaceStore(rootDirectory: dir)
        XCTAssertNil(reloadedCleared.avatarData)
        XCTAssertNil(reloadedCleared.roster?.currentMember?.avatarData)
    }

    func testUnifiedProfileAppliesSameNameAndAvatarAcrossGroups() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let groupADir = root.appendingPathComponent("group-a", isDirectory: true)
        let groupBDir = root.appendingPathComponent("group-b", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sharedProfile = UserProfileStore(storageDirectory: root)
        let storeA = try WorkspaceStore(rootDirectory: groupADir, profileStore: sharedProfile)
        let syncA = WorkspaceSyncCoordinator(store: storeA, sharingEnabled: true)
        try syncA.createGroup(name: "Athens Home", displayName: "Alex")

        let avatar = try XCTUnwrap(WorkspaceMedia.prepareAvatarJPEGData(
            from: makeRectImage(size: CGSize(width: 200, height: 200), color: .systemIndigo)
        ))
        try syncA.updateProfile(displayName: "Pablo", avatarData: avatar)

        // Creating a second group using the shared profile inherits both name and avatar.
        let storeB = try WorkspaceStore(rootDirectory: groupBDir, profileStore: sharedProfile)
        let syncB = WorkspaceSyncCoordinator(store: storeB, sharingEnabled: true)
        try syncB.createGroup(name: "Island Cabin", displayName: storeB.displayName)
        XCTAssertEqual(storeB.displayName, "Pablo")
        XCTAssertEqual(storeB.avatarData, avatar)
        XCTAssertEqual(storeB.roster?.currentMember?.name, "Pablo")
        XCTAssertEqual(storeB.roster?.currentMember?.avatarData, avatar)

        // Updating profile while in Group B reconciles into Group A when opened.
        let updatedAvatar = try XCTUnwrap(WorkspaceMedia.prepareAvatarJPEGData(
            from: makeRectImage(size: CGSize(width: 200, height: 200), color: .systemOrange)
        ))
        try syncB.updateProfile(displayName: "Pablo F", avatarData: updatedAvatar)

        let reopenedA = try WorkspaceStore(rootDirectory: groupADir, profileStore: sharedProfile)
        reopenedA.reconcileProfileWithGroupRoster()
        XCTAssertEqual(reopenedA.displayName, "Pablo F")
        XCTAssertEqual(reopenedA.avatarData, updatedAvatar)
        XCTAssertEqual(reopenedA.roster?.currentMember?.name, "Pablo F")
        XCTAssertEqual(reopenedA.roster?.currentMember?.avatarData, updatedAvatar)
    }

    func testLegacyDisplayNameMigratesToUnifiedProfileStore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspaceDir = root.appendingPathComponent("legacy", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: workspaceDir, withIntermediateDirectories: true)
        try Data("Legacy Alex".utf8).write(to: workspaceDir.appendingPathComponent("display-name"))

        let sharedProfile = UserProfileStore(storageDirectory: root)
        let store = try WorkspaceStore(rootDirectory: workspaceDir, profileStore: sharedProfile)
        XCTAssertEqual(store.displayName, "Legacy Alex")
        XCTAssertEqual(sharedProfile.load().displayName, "Legacy Alex")
    }

    func testRenamingGroupPersistsAndPreservesGroupID() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: true)
        try sync.createGroup(name: "Household", displayName: "Pablo")

        let originalID = try XCTUnwrap(store.groupID)
        XCTAssertEqual(store.groupName, "Household")

        try sync.renameGroup("  Athens Home  ")
        XCTAssertEqual(store.groupName, "Athens Home")
        XCTAssertEqual(store.groupID, originalID)
        XCTAssertThrowsError(try sync.renameGroup("   "))
        XCTAssertThrowsError(try sync.renameGroup(String(repeating: "a", count: 121)))

        let reloaded = try WorkspaceStore(rootDirectory: dir)
        XCTAssertEqual(reloaded.groupName, "Athens Home")
        XCTAssertEqual(reloaded.groupID, originalID)
    }

    func testAvatarInitialsStripsPunctuation() {
        XCTAssertEqual(AvatarInitials.from("Pablo (Mac)"), "PM")
        XCTAssertEqual(AvatarInitials.from("Pablo"), "P")
        XCTAssertEqual(AvatarInitials.from("  (Alex)  (iPhone) "), "AI")
        XCTAssertEqual(AvatarInitials.from("..."), "?")
        XCTAssertEqual(AvatarInitials.from(""), "?")
    }

    func testRemoveMemberRevokesTargetAndPreservesFormerMemberRecord() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: true)
        try sync.createGroup(name: "Household", displayName: "Alex")
        _ = try sync.issueInvite(name: "Casey")

        let initialRoster = try XCTUnwrap(store.roster)
        XCTAssertEqual(initialRoster.choices.count, 2)
        let selfMember = try XCTUnwrap(initialRoster.currentMember)
        let casey = try XCTUnwrap(initialRoster.choices.first { $0.name == "Casey" })

        // Self-removal must fail.
        XCTAssertThrowsError(try sync.removeMember(personID: selfMember.id.uuidString))

        // Removing Casey removes them from active choices while keeping historical record inactive.
        try sync.removeMember(personID: casey.id.uuidString)
        let updatedRoster = try XCTUnwrap(store.roster)
        XCTAssertEqual(updatedRoster.choices.map(\.name), ["Alex"])
        let formerCasey = try XCTUnwrap(updatedRoster.members.first { $0.id == casey.id })
        XCTAssertFalse(formerCasey.active)
    }

    func testHideMemberExcludesFromPickersAndMentionsWhileKeepingActiveRecord() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: true)
        try sync.createGroup(name: "Home", displayName: "Alex")
        _ = try sync.issueInvite(name: "Kind2")

        let initialRoster = try XCTUnwrap(store.roster)
        let kind2 = try XCTUnwrap(initialRoster.choices.first { $0.name == "Kind2" })

        try sync.setMemberHidden(personID: kind2.id.uuidString, hidden: true)
        let hiddenRoster = try XCTUnwrap(store.roster)
        XCTAssertEqual(hiddenRoster.choices.map(\.name), ["Alex"])
        XCTAssertEqual(hiddenRoster.allActiveMembers.map(\.name), ["Alex", "Kind2"])
        let hiddenKind2 = try XCTUnwrap(hiddenRoster.member(id: kind2.id))
        XCTAssertTrue(hiddenKind2.active)
        XCTAssertTrue(hiddenKind2.hidden)
        XCTAssertNil(
            SegmentedDocumentCodec.extractingMemberMention(from: "Check server @Kind2", roster: hiddenRoster),
            "Hidden members must not auto-match @mention assignment"
        )
        let presence = hiddenRoster.deduplicatedPresence([
            PeerPresence(endpoint: hiddenKind2.endpoints.first ?? "ep-kind2", presentity: .member, name: "Kind2", editing: true, activity: .editing, selectionStart: 0, selectionEnd: 0)
        ])
        if !hiddenKind2.endpoints.isEmpty {
            XCTAssertTrue(presence.isEmpty, "Hidden members must not appear in live presence")
        }

        try sync.setMemberHidden(personID: kind2.id.uuidString, hidden: false)
        let restoredRoster = try XCTUnwrap(store.roster)
        XCTAssertEqual(restoredRoster.choices.map(\.name), ["Alex", "Kind2"])
        XCTAssertNotNil(
            SegmentedDocumentCodec.extractingMemberMention(from: "Check server @Kind2", roster: restoredRoster)
        )
    }

    func testMacSettingsSidebarRowsUseCompactMetrics() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: true)
        try sync.createGroup(name: "Personal", displayName: "Pablo")

        let view = SettingsView(
            store: store,
            sync: sync,
            joinedGroups: [],
            activeGroupLocation: nil,
            changeFolder: { _ in },
            switchGroup: { _ in },
            createGroup: { _, _ in },
            joinGroup: { _ in },
            leaveGroup: { _ in },
            pairingCoordinator: DevicePairingCoordinator(storageDirectory: dir),
            acceptPairingLink: { _ in 0 }
        )

        let controller = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 840, height: 640))
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            window.layoutIfNeeded()
        }

        var collectionViews: [UICollectionView] = []
        var stack: [UIView] = [controller.view]
        while let current = stack.popLast() {
            if let cv = current as? UICollectionView {
                collectionViews.append(cv)
            }
            stack.append(contentsOf: current.subviews)
        }

        // Pick the sidebar collection view (the narrowest one with >= 2 sections).
        let sidebarCV = try XCTUnwrap(
            collectionViews
                .filter { $0.numberOfSections >= 2 }
                .min(by: { $0.bounds.width < $1.bounds.width }),
            "Expected Settings sidebar UICollectionView with >= 2 sections"
        )

        let section1Count = sidebarCV.numberOfItems(inSection: 1)
        XCTAssertGreaterThanOrEqual(section1Count, 3)

        var frames: [CGRect] = []
        for item in 0..<section1Count {
            let indexPath = IndexPath(item: item, section: 1)
            if let attrs = sidebarCV.layoutAttributesForItem(at: indexPath) {
                frames.append(attrs.frame)
            }
        }
        XCTAssertGreaterThanOrEqual(frames.count, 3)

        let heights = frames.map(\.height)
        let pitches = zip(frames, frames.dropFirst()).map { $1.midY - $0.midY }

        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(SettingsSidebarMetrics.iconBadgeSize, 20)
        XCTAssertEqual(SettingsSidebarMetrics.rowSpacing, 8)
        for height in heights {
            XCTAssertLessThanOrEqual(
                height,
                34,
                "Mac Settings sidebar row height \(height)pt should be compact (~30-32pt, matching macOS System Settings)"
            )
        }
        for pitch in pitches {
            XCTAssertLessThanOrEqual(
                pitch,
                34,
                "Mac Settings sidebar row pitch \(pitch)pt should be compact (~30-32pt, matching macOS System Settings)"
            )
        }
        #else
        XCTAssertEqual(SettingsSidebarMetrics.iconBadgeSize, 24)
        XCTAssertEqual(SettingsSidebarMetrics.rowSpacing, 10)
        #endif
    }

    func testSettingsCatalogPlatformSharingPluginsAndScopes() {
        let plugin = AppSettingsEntry(
            id: "mosaico",
            title: "Mosaico",
            systemImage: "sparkles",
            badgeTint: .indigo,
            content: AnyView(EmptyView())
        )

        let macShared = SettingsCatalog.sections(
            sharingEnabled: true,
            isMac: true,
            displayName: "Pablo",
            avatarData: nil,
            activeGroupName: "Personal",
            pluginEntries: [plugin]
        )
        XCTAssertEqual(macShared.count, 2)
        XCTAssertEqual(macShared[0].rows.map(\.destination), [.profile])
        XCTAssertEqual(macShared[0].rows.map(\.accessibilityIdentifier), ["settings-profile-row"])
        XCTAssertEqual(
            macShared[1].rows.map(\.destination),
            [.groups, .editor, .storage, .nostr, .plugin("mosaico")]
        )
        XCTAssertEqual(
            macShared[1].rows.map(\.accessibilityIdentifier),
            [
                "settings-groups-row",
                "settings-editor-row",
                "settings-storage-row",
                "settings-nostr-row",
                "settings-plugin-mosaico-row",
            ]
        )
        if case .icon(_, _, let title, let detail, let stacks) = macShared[1].rows[0].presentation {
            XCTAssertEqual(title, "Workspaces")
            XCTAssertEqual(detail, "Personal")
            XCTAssertTrue(stacks)
        } else {
            XCTFail("Expected Workspaces row to use icon presentation")
        }

        let iosLocal = SettingsCatalog.sections(
            sharingEnabled: false,
            isMac: false,
            displayName: "Pablo",
            avatarData: nil,
            activeGroupName: "Local",
            pluginEntries: []
        )
        XCTAssertEqual(
            iosLocal[1].rows.map(\.destination),
            [.editor, .quickCapture, .nostr]
        )
        if case .profile(_, let subtitle, _) = iosLocal[0].rows[0].presentation {
            XCTAssertEqual(subtitle, "Name & Avatar")
        } else {
            XCTFail("Expected Profile row to use profile presentation")
        }

        XCTAssertEqual(SettingsCatalog.defaultSelection(sharingEnabled: true), .groups)
        XCTAssertEqual(SettingsCatalog.defaultSelection(sharingEnabled: false), .editor)
        XCTAssertEqual(SettingsDestination.groups.scope, .workspace)
        XCTAssertEqual(SettingsDestination.plugin("mosaico").scope, .workspacePlugin("mosaico"))
        XCTAssertEqual(SettingsDestination.editor.scope, .app)
        XCTAssertEqual(SettingsDestination.nostr.scope, .app)
    }

    func testAppearanceFontPickerFiltersBodyAndHeadingCatalogs() {
        let families = ["Avenir Next", "Georgia", "Helvetica Neue", "Menlo"]

        let bodyPicker = AppearanceFontPickerView.bodyFont(
            selectedFont: .default,
            installedFamilies: families,
            onSelect: { _ in }
        )
        let bodyAll = bodyPicker.filteredCatalog(query: "", installedFamilies: families)
        XCTAssertNil(bodyAll.pinned)
        XCTAssertEqual(bodyAll.presets, FontSetting.presets)
        XCTAssertEqual(bodyAll.families, families)
        XCTAssertEqual(bodyPicker.accessibilityID(.serif), "app-font-option-serif")

        let bodyFiltered = bodyPicker.filteredCatalog(query: "  menlo ", installedFamilies: families)
        XCTAssertNil(bodyFiltered.pinned)
        XCTAssertTrue(bodyFiltered.presets.isEmpty)
        XCTAssertEqual(bodyFiltered.families, ["Menlo"])

        let headingPicker = AppearanceFontPickerView.headingFont(
            selectedFont: .sameAsBody,
            bodyFont: .serif,
            installedFamilies: families,
            onSelect: { _ in }
        )
        let headingAll = headingPicker.filteredCatalog(query: "", installedFamilies: families)
        XCTAssertEqual(headingAll.pinned?.option, .sameAsBody)
        XCTAssertEqual(headingAll.pinned?.previewFont, .serif)
        XCTAssertEqual(headingAll.presets, FontSetting.presets)
        XCTAssertEqual(headingAll.families, families)
        XCTAssertEqual(headingPicker.accessibilityID(.sameAsBody), "heading-font-option-body")
        XCTAssertEqual(headingPicker.accessibilityID(.font(.mono)), "heading-font-option-mono")

        let headingSameQuery = headingPicker.filteredCatalog(query: "same", installedFamilies: families)
        XCTAssertEqual(headingSameQuery.pinned?.option, .sameAsBody)
        XCTAssertTrue(headingSameQuery.families.isEmpty)

        let headingCustomQuery = headingPicker.filteredCatalog(query: "georgia", installedFamilies: families)
        XCTAssertNil(headingCustomQuery.pinned)
        XCTAssertTrue(headingCustomQuery.presets.isEmpty)
        XCTAssertEqual(headingCustomQuery.families, ["Georgia"])
    }

    func testCreateGroupViewEnablesCreateToolbarButtonAfterTypingNames() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first)
        let window = try XCTUnwrap(scene.windows.first)
        let originalRoot = window.rootViewController
        defer { window.rootViewController = originalRoot }

        struct Host: View {
            @State private var pushed = false
            var body: some View {
                NavigationStack {
                    NavigationLink(isActive: $pushed) {
                        CreateGroupView(existingProfileName: "", create: { _, _ in })
                    } label: {
                        Text("Create a Workspace")
                    }
                }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        pushed = true
                    }
                }
            }
        }

        let host = UIHostingController(rootView: Host())
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))

        func collectSubviews<T: UIView>(ofType type: T.Type, in root: UIView) -> [T] {
            var result: [T] = []
            if let match = root as? T { result.append(match) }
            for child in root.subviews { result.append(contentsOf: collectSubviews(ofType: type, in: child)) }
            return result
        }
        func findNavController(in vc: UIViewController) -> UINavigationController? {
            if let nav = vc as? UINavigationController { return nav }
            for child in vc.children {
                if let found = findNavController(in: child) { return found }
            }
            return nil
        }
        func createBarButton(in item: UINavigationItem) -> UIBarButtonItem? {
            var items: [UIBarButtonItem] = []
            items.append(contentsOf: item.rightBarButtonItems ?? [])
            for group in item.trailingItemGroups { items.append(contentsOf: group.barButtonItems) }
            return items.first { $0.title == "Create" || $0.accessibilityIdentifier == "create-group-submit" }
        }

        let nav = try XCTUnwrap(findNavController(in: host))
        let topItem = try XCTUnwrap(nav.topViewController?.navigationItem)
        let textFields = collectSubviews(ofType: UITextField.self, in: host.view)
        XCTAssertEqual(textFields.count, 2)

        XCTAssertEqual(createBarButton(in: topItem)?.isEnabled, false)

        textFields[0].becomeFirstResponder()
        textFields[0].insertText("Testing123")
        textFields[1].becomeFirstResponder()
        textFields[1].insertText("Pablo Testing")
        textFields[0].becomeFirstResponder()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        XCTAssertEqual(createBarButton(in: topItem)?.isEnabled, true)

        textFields[0].text = ""
        textFields[0].sendActions(for: .editingChanged)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        XCTAssertEqual(createBarButton(in: topItem)?.isEnabled, false)
    }

    private func makeRectImage(size: CGSize, color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }
}
