import SwiftUI
import SpitiDesignSystem
import SpitiCore

// MARK: - Group Members (+ Top-Right, Swipe-to-Hide/Remove, Long-Press + to Toggle Hidden)

struct GroupMembersView: View {
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator
    @State private var showingInvite = false
    @State private var showingHiddenMembers = false
    @State private var pendingRemoveMember: HouseholdMember?
    @State private var memberError: String?

    private var roster: HouseholdRoster? {
        store.roster
    }

    private var members: [HouseholdMember] {
        showingHiddenMembers ? (roster?.allActiveMembers ?? []) : (roster?.choices ?? [])
    }

    var body: some View {
        List {
            if let roster, !members.isEmpty {
                Section {
                    ForEach(members) { member in
                        let isCurrent = member.id == roster.currentMemberID
                        let avatar = (isCurrent ? store.avatarData : nil) ?? member.avatarData
                        HStack(spacing: 12) {
                            MemberAvatarView(name: member.name, avatarData: avatar, size: 36)
                            Text(member.choiceLabel(in: roster))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if member.hidden {
                                Text("Hidden")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                            if isCurrent {
                                Text("You")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(isCurrent ? "member-row-current" : "member-row-\(member.name)")
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if sync.canRenameGroup {
                                if !isCurrent {
                                    Button("Remove", role: .destructive) {
                                        pendingRemoveMember = member
                                    }
                                }
                                Button(member.hidden ? "Unhide" : "Hide") {
                                    toggleHidden(member)
                                }
                                .tint(member.hidden ? .secondary : .indigo)
                            }
                        }
                        .contextMenu {
                            if sync.canRenameGroup {
                                Button {
                                    toggleHidden(member)
                                } label: {
                                    Label(
                                        member.hidden ? "Unhide" : "Hide",
                                        systemImage: member.hidden ? "eye" : "eye.slash"
                                    )
                                }
                                if !isCurrent {
                                    Button(role: .destructive) {
                                        pendingRemoveMember = member
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Members")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showingInvite) {
            ShareInviteView(issue: sync.issueInvite)
        }
        .toolbar {
            if sync.canIssueInvite {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showingHiddenMembers.toggle()
                        } label: {
                            Label(
                                showingHiddenMembers ? "Hide Hidden Members" : "Show Hidden Members",
                                systemImage: showingHiddenMembers ? "eye.slash" : "eye"
                            )
                        }
                    } label: {
                        Label("Add Member", systemImage: "plus")
                    } primaryAction: {
                        showingInvite = true
                    }
                    .accessibilityLabel("Add Member")
                    .accessibilityIdentifier("members-invite-button")
                }
            }
        }
        .alert(
            "Remove \(pendingRemoveMember?.name ?? "Member")?",
            isPresented: Binding(
                get: { pendingRemoveMember != nil },
                set: { if !$0 { pendingRemoveMember = nil } }
            )
        ) {
            Button("Remove", role: .destructive) {
                if let member = pendingRemoveMember {
                    pendingRemoveMember = nil
                    removeMember(member)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingRemoveMember = nil
            }
        }
        .alert("Members", isPresented: Binding(
            get: { memberError != nil },
            set: { if !$0 { memberError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(memberError ?? "")
        }
    }

    private func toggleHidden(_ member: HouseholdMember) {
        do {
            try sync.setMemberHidden(personID: member.id.uuidString, hidden: !member.hidden)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            memberError = "Couldn’t update \(member.name). Try again."
        }
    }

    private func removeMember(_ member: HouseholdMember) {
        do {
            try sync.removeMember(personID: member.id.uuidString)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            memberError = "Couldn’t remove \(member.name). Try again."
        }
    }
}
