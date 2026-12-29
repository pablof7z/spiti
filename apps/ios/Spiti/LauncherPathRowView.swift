import SpitiPluginKit
import SwiftUI
import UIKit

/// Shared display cache for resolving note, folder, breadcrumb, and bound-target icons
/// across both root Omnibar rows and `.path` / `.uri` parameter pickers.
final class LauncherRowDisplayCache {
    enum Key: Hashable {
        case breadcrumb(String, String?)
        case target(LauncherBoundTarget)
        case note(String, String?)
        case folder(String)
        case logicalPath(CanonicalLogicalPath)
    }

    private struct Version: Equatable {
        let store: ObjectIdentifier
        let group: UUID?
        let revision: Int
        let assetRevision: Int
    }

    private var version: Version?
    private var icons: [Key: LauncherResolvedIcon?] = [:]

    @MainActor
    func resolve(
        _ key: Key,
        in store: WorkspaceStore,
        makeIcon: () -> LauncherResolvedIcon?
    ) -> LauncherResolvedIcon? {
        let current = Version(
            store: ObjectIdentifier(store),
            group: store.groupID,
            revision: store.revisionTick,
            assetRevision: store.assetRevisionTick
        )
        if version != current {
            version = current
            icons.removeAll(keepingCapacity: true)
        }
        if let cached = icons[key] { return cached }
        let icon = makeIcon()
        icons.updateValue(icon, forKey: key)
        return icon
    }

    @MainActor
    func resolveNoteIcon(
        in store: WorkspaceStore,
        path: String?,
        frontmatterIcon: String?,
        checkView: Bool = true
    ) -> LauncherResolvedIcon? {
        if let path {
            if checkView, let view = store.view(at: path) {
                if let emoji = view.emojiIcon { return .emoji(emoji) }
                return .system(view.systemIcon)
            }
            if let image = store.noteIconImage(forPath: path, frontmatterIcon: frontmatterIcon) {
                return .image(image)
            }
        }
        if let frontmatterIcon, !frontmatterIcon.isEmpty, WorkspacePath.attachmentKind(for: frontmatterIcon) != .image {
            return .emoji(frontmatterIcon)
        }
        if let path, let icon = store.index.entry(forPath: path)?.documentKind.typeSpecificSystemIcon {
            return .system(icon)
        }
        return nil
    }

    @MainActor
    func resolvedBreadcrumbs(
        from breadcrumbs: [QuickOpenBreadcrumb],
        in store: WorkspaceStore
    ) -> [LauncherResolvedBreadcrumb] {
        breadcrumbs.map { crumb in
            let icon = resolve(.breadcrumb(crumb.directoryPath, crumb.icon), in: store) {
                let ownerPath = store.pathCatalog.resolveStoragePath(forLogical: "/\(crumb.directoryPath)")
                    ?? "\(crumb.directoryPath).md"
                return resolveNoteIcon(in: store, path: ownerPath, frontmatterIcon: crumb.icon, checkView: false)
            }
            return LauncherResolvedBreadcrumb(title: crumb.title, icon: icon)
        }
    }

    @MainActor
    func resolvedTargetIcon(
        for target: LauncherBoundTarget?,
        in store: WorkspaceStore
    ) -> LauncherResolvedIcon? {
        guard let target else { return nil }
        return resolve(.target(target), in: store) {
            if let icon = resolveNoteIcon(in: store, path: target.ownerNotePath, frontmatterIcon: target.icon) {
                return icon
            }
            guard !target.directoryPath.isEmpty else { return nil }
            return store.folderIconImage(forDirectory: target.directoryPath).map(LauncherResolvedIcon.image)
        }
    }

    @MainActor
    func resolvedIcon(
        for item: LauncherItem,
        in store: WorkspaceStore
    ) -> LauncherResolvedIcon? {
        switch item.kind {
        case .note(let path, _, let rawIcon):
            return resolve(.note(path, rawIcon), in: store) {
                resolveNoteIcon(in: store, path: path, frontmatterIcon: rawIcon)
            }
        case .folder(let path):
            return resolve(.folder(path), in: store) {
                let directory = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return store.folderIconImage(forDirectory: directory).map(LauncherResolvedIcon.image)
            }
        case .command(let descriptor):
            return .commandIcon(emojiIcon: descriptor.emojiIcon, systemImage: descriptor.systemImage)
        }
    }

    @MainActor
    func resolvedPathIcon(
        for logicalPath: CanonicalLogicalPath,
        in store: WorkspaceStore
    ) -> LauncherResolvedIcon? {
        resolve(.logicalPath(logicalPath), in: store) {
            if logicalPath.isRoot {
                return .system("house")
            }
            if let storagePath = store.pathCatalog.resolveStoragePath(for: logicalPath) {
                let entry = store.index.entry(forPath: storagePath)
                if let icon = resolveNoteIcon(in: store, path: storagePath, frontmatterIcon: entry?.icon) {
                    return icon
                }
                return .system("doc.text")
            }
            if let dir = store.pathCatalog.storageDirectory(for: logicalPath),
               !dir.isEmpty,
               let image = store.folderIconImage(forDirectory: dir) {
                return .image(image)
            }
            return .system("doc.text")
        }
    }
}

// MARK: - Supporting Icon, Breadcrumb & Canonical Path Row Views

enum LauncherResolvedIcon: Equatable {
    case image(UIImage)
    case emoji(String)
    case system(String)

    static func commandIcon(emojiIcon: String?, systemImage: String) -> Self {
        if let emoji = emojiIcon, !emoji.isEmpty {
            return .emoji(emoji)
        }
        if NoteDocument.isEmoji(systemImage) {
            return .emoji(systemImage)
        }
        return .system(systemImage)
    }
}

struct LauncherResolvedBreadcrumb {
    let title: String
    let icon: LauncherResolvedIcon?
}

struct LauncherIconView: View {
    let icon: LauncherResolvedIcon
    let size: CGFloat
    var tint: Color? = nil

    var body: some View {
        switch icon {
        case .image(let uiImage):
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: max(3, size * 0.22), style: .continuous))
                .accessibilityHidden(true)
        case .emoji(let emoji):
            Text(emoji)
                .font(.system(size: size * 0.85))
                .accessibilityHidden(true)
        case .system(let symbol):
            Image(systemName: symbol)
                .font(.system(size: size * 0.78, weight: .medium))
                .foregroundStyle(tint ?? .secondary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

struct LauncherBreadcrumbRowView: View {
    let breadcrumbs: [LauncherResolvedBreadcrumb]

    var body: some View {
        ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { index, crumb in
            if index > 0 {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            HStack(spacing: 3) {
                if let icon = crumb.icon {
                    LauncherIconView(icon: icon, size: 12)
                }
                Text(crumb.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .layoutPriority(index == breadcrumbs.count - 1 ? 1 : 0)
        }
    }
}

enum LauncherHighlightedTitle {
    static func attributed(
        _ string: String,
        color: Color,
        matches: Set<Int>,
        highlightFont: Font = .body.weight(.semibold)
    ) -> AttributedString {
        guard !string.isEmpty else { return AttributedString() }
        var result = AttributedString(string)
        result.foregroundColor = color
        guard !matches.isEmpty else { return result }

        var cursor = string.startIndex
        var currentOffset = 0
        for index in matches.sorted() where index >= 0 {
            while currentOffset < index && cursor < string.endIndex {
                cursor = string.index(after: cursor)
                currentOffset += 1
            }
            guard cursor < string.endIndex else { break }
            let end = string.index(after: cursor)
            if let attrStart = AttributedString.Index(cursor, within: result),
               let attrEnd = AttributedString.Index(end, within: result) {
                result[attrStart..<attrEnd].font = highlightFont
                result[attrStart..<attrEnd].foregroundColor = .accentColor
            }
        }
        return result
    }
}

/// Canonical rich path row rendered identically across the root Omnibar
/// and every `.path` / `.uri` parameter picker.
struct PathRowView: View {
    let title: String
    let icon: LauncherResolvedIcon?
    let breadcrumbs: [LauncherResolvedBreadcrumb]
    let matchedTitleIndices: Set<Int>
    let isHidden: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if let icon {
                    LauncherIconView(icon: icon, size: 18)
                        .opacity(isHidden ? 0.55 : 1)
                }
                Text(
                    LauncherHighlightedTitle.attributed(
                        title,
                        color: isHidden ? .secondary : .primary,
                        matches: matchedTitleIndices
                    )
                )
                .font(.body)
                .lineLimit(1)
                .truncationMode(.tail)

                if isHidden {
                    Image(systemName: "eye.slash")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("Hidden")
                }
            }

            if !breadcrumbs.isEmpty {
                HStack(spacing: 4) {
                    LauncherBreadcrumbRowView(breadcrumbs: breadcrumbs)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LauncherRowView: View {
    let item: LauncherItem
    let icon: LauncherResolvedIcon?
    let boundTargetIcon: LauncherResolvedIcon?
    let breadcrumbs: [LauncherResolvedBreadcrumb]
    let isScoped: Bool
    let showsKeyboardHints: Bool
    let feedforwardSuffix: String?
    let shortcutText: String?
    let shortcutAccessibilityLabel: String?
    let isRecordingHotkey: Bool
    let recordingHint: String?
    let isSelected: Bool
    let onSelect: () -> Void
    let onTogglePin: () -> Void
    let onStartRecordHotkey: () -> Void
    let onClearHotkey: () -> Void
    let onRenameSavedCommand: (() -> Void)?
    let onDeleteSavedCommand: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSelect) {
                if !item.isCommand && feedforwardSuffix == nil {
                    PathRowView(
                        title: item.displayTitle,
                        icon: icon,
                        breadcrumbs: breadcrumbs,
                        matchedTitleIndices: item.matchedTitleIndices,
                        isHidden: item.isHidden
                    )
                    .contentShape(Rectangle())
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if let icon {
                                LauncherIconView(
                                    icon: icon,
                                    size: 18,
                                    tint: item.commandDescriptor?.isDestructive == true ? .red : nil
                                )
                                .opacity(item.isHidden ? 0.55 : 1)
                            }
                            titleView

                            if !isScoped, let target = item.boundTarget {
                                Text("on")
                                    .font(.subheadline)
                                    .foregroundStyle(.tertiary)
                                    .fixedSize()
                                HStack(spacing: 4) {
                                    if let boundTargetIcon {
                                        LauncherIconView(icon: boundTargetIcon, size: 15)
                                    }
                                    Text(target.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }

                            if item.isHidden {
                                Image(systemName: "eye.slash")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .accessibilityLabel("Hidden")
                            }

                            if let feedforwardSuffix {
                                Text(feedforwardSuffix)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(Color(uiColor: .tertiarySystemFill))
                                    )
                                    .fixedSize()
                                    .accessibilityIdentifier("launcher-row-feedforward-\(item.id)")
                            }
                        }

                        subtitleRow
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)

            trailingAccessory
        }
        .padding(.horizontal, 12)
        #if targetEnvironment(macCatalyst)
        .padding(.vertical, 6)
        .frame(minHeight: 42)
        #else
        .padding(.vertical, 8)
        .frame(minHeight: 46)
        #endif
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color(.secondarySystemFill) : Color.clear)
        )
        .onHover { isHovered = $0 }
        .contextMenu {
            if item.target != nil {
                Button {
                    onStartRecordHotkey()
                } label: {
                    Label("Record Shortcut", systemImage: "keyboard")
                }

                if shortcutText != nil {
                    Button(role: .destructive) {
                        onClearHotkey()
                    } label: {
                        Label("Clear Shortcut", systemImage: "xmark.circle")
                    }
                }

                Divider()

                Button {
                    onTogglePin()
                } label: {
                    Label(
                        item.isLauncherPinned ? "Unpin from Launcher" : "Pin in Launcher",
                        systemImage: item.isLauncherPinned ? "pin.slash" : "pin"
                    )
                }

                if onRenameSavedCommand != nil || onDeleteSavedCommand != nil {
                    Divider()

                    if let onRenameSavedCommand {
                        Button {
                            onRenameSavedCommand()
                        } label: {
                            Label("Rename Command…", systemImage: "pencil")
                        }
                    }

                    if let onDeleteSavedCommand {
                        Button(role: .destructive) {
                            onDeleteSavedCommand()
                        } label: {
                            Label("Delete Command", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier(rowAccessibilityIdentifier)
    }

    private var rowAccessibilityIdentifier: String {
        switch item.kind {
        case .note: return "launcher-row-note"
        case .folder: return "launcher-row-folder"
        case .command: return "launcher-row-cmd:action"
        }
    }

    @ViewBuilder
    private var subtitleRow: some View {
        if let command = item.commandDescriptor {
            if let boundText = command.boundLauncherText, !boundText.isEmpty {
                Text("Create “\(boundText)”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if let subtitle = command.subtitle, !subtitle.isEmpty, command.boundTarget == nil {
                if !breadcrumbs.isEmpty {
                    HStack(spacing: 4) {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                        LauncherBreadcrumbRowView(breadcrumbs: breadcrumbs)
                    }
                } else {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        } else if !breadcrumbs.isEmpty || item.isFolder {
            HStack(spacing: 4) {
                LauncherBreadcrumbRowView(breadcrumbs: breadcrumbs)
            }
        }
    }

    @ViewBuilder
    private var trailingAccessory: some View {
        HStack(spacing: 6) {
            if isRecordingHotkey {
                HStack(spacing: 4) {
                    Text(recordingHint ?? "Type shortcut…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(recordingHint == nil ? Color.primary : Color.orange)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            recordingHint == nil
                                ? Color(uiColor: .secondarySystemFill)
                                : Color.orange.opacity(0.16)
                        )
                )
                .accessibilityIdentifier("launcher-row-recording-pill")
            } else if let shortcutText, !shortcutText.isEmpty {
                Text(shortcutText)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(uiColor: .tertiarySystemFill))
                    )
                    .accessibilityLabel(shortcutAccessibilityLabel ?? shortcutText)
            }

            if item.target != nil && !isRecordingHotkey && (item.isLauncherPinned || (showsKeyboardHints && (isSelected || isHovered))) {
                Button(action: onTogglePin) {
                    Image(systemName: item.isLauncherPinned ? "pin.fill" : "pin")
                        .font(.subheadline)
                        .foregroundStyle(item.isLauncherPinned ? Color.accentColor : Color.secondary.opacity(0.45))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help({
                    let actionLabel = item.isLauncherPinned ? "Unpin from Launcher" : "Pin in Launcher"
                    if showsKeyboardHints, let hint = KeymapStore.shared.displayString(forCommandID: CommandID.launcherTogglePin) {
                        return "\(actionLabel) (\(hint))"
                    }
                    return actionLabel
                }())
                .accessibilityLabel(item.isLauncherPinned ? "Unpin from Launcher" : "Pin in Launcher")
            }
        }
    }

    private var titleView: some View {
        let baseColor: Color = {
            if item.commandDescriptor?.isDestructive == true { return .red }
            return item.isHidden ? .secondary : .primary
        }()
        let titleText = LauncherHighlightedTitle.attributed(
            item.displayTitle,
            color: baseColor,
            matches: item.matchedTitleIndices
        )
        return Text(titleText)
            .font(.body)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}
