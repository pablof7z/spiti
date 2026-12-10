import SwiftUI

struct WorkspaceScopeTitleButton: View {
    let title: String
    let isFilenameFallback: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(isFilenameFallback ? .subheadline.weight(.semibold).monospaced() : .headline)
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(title), open pages")
        .accessibilityHint("Shows workspace tree and settings")
        .accessibilityIdentifier("scope-title-button")
    }
}

struct WorkspaceTreeSheetView: View {
    @ObservedObject var store: WorkspaceStore
    let fallbackGroupName: String?
    let activeScope: WorkspaceScope
    let onSelectPath: (String) -> Void
    let onOpenAgent: () -> Void
    let onOpenSettings: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedNodeIDs: Set<String> = []
    @State private var didInitializeExpansion = false

    private struct FlattenedNode: Identifiable {
        let node: WorkspaceSidebarNode
        let depth: Int
        var id: String { node.id }
    }

    private var groupTitle: String {
        let trimmed = store.groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        let fallback = fallbackGroupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return fallback.isEmpty ? "Spiti+" : fallback
    }

    private var profileDisplayName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        let rosterName = store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return rosterName.isEmpty ? "Household Member" : rosterName
    }

    var body: some View {
        let _ = store.revisionTick
        let index = store.index
        let tree = store.sidebarTree
        let flattened = flatten(tree, depth: 0)
        let pinned = index.pinnedItems
        let homeHeader = WorkspaceScope.home.headerTitle(in: index, textForPath: { store.text(for: $0) })
        let rootIcon = index.iconsByPath[WorkspacePath.rootReadme.lowercased()]

        NavigationStack {
            List {
                Section {
                    Button {
                        onSelectPath(WorkspacePath.rootReadme)
                    } label: {
                        HStack(spacing: 10) {
                            if let rootIcon {
                                Text(rootIcon)
                                    .font(.body)
                                    .frame(width: 22, alignment: .center)
                                    .accessibilityHidden(true)
                            } else {
                                Image(systemName: "house")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(activeScope.isHome ? Color.spitiAccent : Color(.secondaryLabel))
                                    .frame(width: 22, alignment: .center)
                                    .accessibilityHidden(true)
                            }
                            Text(homeHeader.title)
                                .font(.body.weight(activeScope.isHome ? .semibold : .regular))
                                .foregroundStyle(activeScope.isHome ? Color.spitiAccent : Color(.label))
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if activeScope.isHome {
                                Image(systemName: "checkmark")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Color.spitiAccent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(activeScope.isHome ? .isSelected : [])
                    .accessibilityIdentifier("tree-sheet-home")

                    Button(action: onOpenAgent) {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .font(.body.weight(.medium))
                                .foregroundStyle(Color.spitiAccent)
                                .frame(width: 22, alignment: .center)
                                .accessibilityHidden(true)
                            Text("Agent")
                                .font(.body)
                                .foregroundStyle(Color(.label))
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color(.tertiaryLabel))
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tree-sheet-agent")
                }

                if !pinned.isEmpty {
                    Section("Pinned") {
                        ForEach(pinned) { entry in
                            let isSelected = !activeScope.isHome
                                && entry.path.caseInsensitiveCompare(activeScope.rootPath) == .orderedSame
                            Button {
                                onSelectPath(entry.path)
                            } label: {
                                HStack(spacing: 10) {
                                    if let emoji = entry.icon {
                                        Text(emoji)
                                            .font(.body)
                                            .frame(width: 22, alignment: .center)
                                            .accessibilityHidden(true)
                                    } else {
                                        Image(systemName: entry.isContact ? "person.crop.circle" : "pin")
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(isSelected ? Color.spitiAccent : Color(.secondaryLabel))
                                            .frame(width: 22, alignment: .center)
                                            .accessibilityHidden(true)
                                    }
                                    Text(entry.title)
                                        .font(.body.weight(isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? Color.spitiAccent : Color(.label))
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(Color.spitiAccent)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("tree-sheet-pinned-\(entry.path)")
                        }
                    }
                }

                if !flattened.isEmpty {
                    Section("Pages") {
                        ForEach(flattened) { item in
                            treeNodeRow(item)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                profileSettingsFooter
            }
            .navigationTitle(groupTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("tree-sheet-done-button")
                }
            }
            .onAppear {
                if !didInitializeExpansion {
                    didInitializeExpansion = true
                    if !activeScope.isHome {
                        let ancestors = WorkspaceSidebarTree.ancestorIDs(
                            forNotePath: activeScope.rootPath,
                            in: tree
                        )
                        expandedNodeIDs.formUnion(ancestors)
                    }
                }
            }
        }
    }

    private func flatten(_ nodes: [WorkspaceSidebarNode], depth: Int) -> [FlattenedNode] {
        var result: [FlattenedNode] = []
        for node in nodes {
            result.append(FlattenedNode(node: node, depth: depth))
            if let children = node.children, !children.isEmpty, expandedNodeIDs.contains(node.id) {
                result.append(contentsOf: flatten(children, depth: depth + 1))
            }
        }
        return result
    }

    private func treeNodeRow(_ item: FlattenedNode) -> some View {
        let node = item.node
        let isSelected = !activeScope.isHome
            && node.notePath.caseInsensitiveCompare(activeScope.rootPath) == .orderedSame
        let hasChildren = !(node.children ?? []).isEmpty
        let isExpanded = expandedNodeIDs.contains(node.id)
        let indentStep: CGFloat = 18

        return HStack(spacing: 0) {
            if item.depth > 0 {
                HStack(spacing: 0) {
                    ForEach(0..<item.depth, id: \.self) { _ in
                        ZStack(alignment: .leading) {
                            Color.clear.frame(width: indentStep)
                            Rectangle()
                                .fill(Color(.separator).opacity(0.6))
                                .frame(width: 1)
                                .padding(.leading, 8)
                        }
                    }
                }
                .accessibilityHidden(true)
            }

            Button {
                onSelectPath(node.notePath)
            } label: {
                HStack(spacing: 10) {
                    if let emoji = node.icon {
                        Text(emoji)
                            .font(.body)
                            .frame(width: 22, alignment: .center)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: node.systemImage)
                            .font(.body.weight(.medium))
                            .foregroundStyle(isSelected ? Color.spitiAccent : Color(.secondaryLabel))
                            .frame(width: 22, alignment: .center)
                            .accessibilityHidden(true)
                    }

                    Text(node.title)
                        .font(.body.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.spitiAccent : Color(.label))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 8)

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.spitiAccent)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("tree-sheet-node-\(node.notePath)")

            if hasChildren {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        if isExpanded {
                            expandedNodeIDs.remove(node.id)
                        } else {
                            expandedNodeIDs.insert(node.id)
                        }
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse \(node.title)" : "Expand \(node.title)")
                .accessibilityIdentifier("tree-sheet-toggle-\(node.notePath)")
            }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: hasChildren ? 4 : 16))
    }

    private var profileSettingsFooter: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                if let avatar = WorkspaceMedia.avatarImage(for: store.avatarData) {
                    Image(uiImage: avatar)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 36, height: 36)
                        .clipShape(Circle())
                        .accessibilityHidden(true)
                } else {
                    ContactAvatarBadge(name: profileDisplayName, size: 36)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(profileDisplayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                    Text(groupTitle)
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape")
                        .font(.title3)
                        .foregroundStyle(Color(.label))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
                .accessibilityIdentifier("tree-sheet-settings-button")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }
}
