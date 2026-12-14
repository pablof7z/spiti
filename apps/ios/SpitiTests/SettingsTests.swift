import UIKit
import XCTest
import NotesPeer
@testable import Spiti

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
            PeerPresence(endpoint: hiddenKind2.endpoints.first ?? "ep-kind2", name: "Kind2", editing: true, selectionStart: 0, selectionEnd: 0)
        ])
        if !hiddenKind2.endpoints.isEmpty {
            XCTAssertTrue(presence.isEmpty, "Hidden members must not appear in live presence")
        }
        let filterChoices = WorkspaceFilterHelpers.availablePersonChoices(
            roster: hiddenRoster,
            facets: WorkspaceFilterFacets(
                tags: [],
                folders: [],
                pages: [],
                mentionedMemberIDs: [kind2.id],
                fallbackNamesByMemberID: [:]
            )
        )
        XCTAssertFalse(filterChoices.contains { $0.id == kind2.id }, "Hidden members must not appear in filter choices")

        try sync.setMemberHidden(personID: kind2.id.uuidString, hidden: false)
        let restoredRoster = try XCTUnwrap(store.roster)
        XCTAssertEqual(restoredRoster.choices.map(\.name), ["Alex", "Kind2"])
        XCTAssertNotNil(
            SegmentedDocumentCodec.extractingMemberMention(from: "Check server @Kind2", roster: restoredRoster)
        )
    }

    func testPrunePersonalSettingsRemovesAgentPreferencesAndPathOverridesForRemovedGroup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let groupA = UUID()
        let groupB = UUID()

        try store.setAgentEnabled(false, for: groupA)
        let savedA = try store.setAgentURLString("https://group-a.example.com/agent", for: groupA)
        XCTAssertEqual(savedA, .custom(URL(string: "https://group-a.example.com/agent")!))
        try store.setAgentEnabled(false, for: groupB)
        _ = try store.setAgentURLString("https://group-b.example.com/agent", for: groupB)

        XCTAssertFalse(store.agentIsEnabled(for: groupA))
        XCTAssertEqual(store.agentURL(for: groupA).absoluteString, "https://group-a.example.com/agent")

        // Prune groupA -> removes groupA's agent preferences on disk and in memory, keeps groupB
        store.prunePersonalSettings(forGroupID: groupA)
        XCTAssertTrue(store.agentIsEnabled(for: groupA))
        XCTAssertEqual(store.agentURL(for: groupA), HTTPAAgentClient.defaultBaseURL)
        XCTAssertFalse(store.agentIsEnabled(for: groupB))
        XCTAssertEqual(store.agentURL(for: groupB).absoluteString, "https://group-b.example.com/agent")

        // Verify persisted across WorkspaceStore reload
        let reloaded = try WorkspaceStore(rootDirectory: dir)
        XCTAssertTrue(reloaded.agentIsEnabled(for: groupA))
        XCTAssertEqual(reloaded.agentURL(for: groupA), HTTPAAgentClient.defaultBaseURL)
        XCTAssertFalse(reloaded.agentIsEnabled(for: groupB))
        XCTAssertEqual(reloaded.agentURL(for: groupB).absoluteString, "https://group-b.example.com/agent")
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
