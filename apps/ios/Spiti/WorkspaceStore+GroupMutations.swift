import Foundation
import SpitiDesignSystem
import NotesPeer
import SpitiCore

extension WorkspaceStore {
    func createGroup(name: String, displayName: String, localFixture: Bool) throws {
        try setDisplayName(displayName)
        try notes.createGroup(name: name, displayName: self.displayName, localFixture: localFixture)
        if let avatarData {
            try notes.setAvatar(bytes: avatarData)
        }
        try reload()
    }

    func enroll(token: String, localFixture: Bool) async throws {
        try await notes.enroll(token: token, localFixture: localFixture)
        try reload()
        reconcileProfileWithGroupRoster()
    }

    func issueInvite(name: String) throws -> URL {
        let invite = try NotesInvite(token: notes.issueInvite(name: name))
        try reload()
        return invite.link
    }

    func updateProfile(displayName name: String, avatarData: Data?) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= NotesInvite.maxNameUTF8Bytes else {
            throw UserProfileError.invalidDisplayName
        }
        if let avatarData, avatarData.isEmpty || avatarData.count > UserProfile.maxAvatarBytes {
            throw UserProfileError.invalidAvatar
        }
        let isLinked = groupName != nil
        if isLinked {
            try notes.setDisplayName(name: trimmed)
            try notes.setAvatar(bytes: avatarData)
        }
        try setProfile(displayName: trimmed, avatarData: avatarData)
        if isLinked {
            try reload()
        }
    }

    func renameGroup(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= NotesInvite.maxNameUTF8Bytes else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try notes.renameGroup(name: trimmed)
        try reload()
    }

    func setAutoHideProperties(_ keys: [String]) throws {
        try notes.setAutoHideProperties(keys: keys)
        try reload()
        notes.nudgeSync()
    }

    func removeMember(personID: String) throws {
        try notes.removeMember(personId: personID)
        try reload()
        notes.nudgeSync()
    }

    func setMemberHidden(personID: String, hidden: Bool) throws {
        try notes.setMemberHidden(personId: personID, hidden: hidden)
        try reload()
        notes.nudgeSync()
    }

    func commitSharedPathSettingsUpdates(_ updates: [(directoryPath: String, node: SettingsNode?)]) throws {
        guard !updates.isEmpty else { return }
        for update in updates {
            try PathSettingsBridge.save(
                path: update.directoryPath,
                node: update.node,
                to: notes
            )
        }
        try reload()
        if groupName != nil {
            notes.nudgeSync()
        }
    }
}
