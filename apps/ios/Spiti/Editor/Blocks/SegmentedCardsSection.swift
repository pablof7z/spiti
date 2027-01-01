import SpitiExtensionPoints
import SwiftUI
import SpitiDesignSystem
import UIKit
import SpitiCore

/// Native editable ` ```cards ` widget that always renders `MarkdownCardsGridView`
/// and provides a structured sheet editor.
struct SegmentedCardsSection: View {
    let rawCode: String
    let store: WorkspaceStore
    let parentPath: String
    let appearance: AppearanceSettings
    let accentColor: Color
    let allowsEditing: Bool

    let onOpenLink: (String, Disposition?) -> Void
    let onUpdateRawCode: (String) -> Void
    var onDelete: (() -> Void)? = nil

    @State private var showsEditorSheet = false

    var body: some View {
        let _ = store.linkMetadataTick
        let _ = store.pluginHost.linkPresentationInvalidator.revision
        VStack(alignment: .trailing, spacing: 4) {
            if let spec = CardsBlockParser.parse(rawCode) {
                MarkdownCardsGridView(
                    spec: spec,
                    context: MarkdownBlockRenderContext(
                        appearance: appearance,
                        accentColor: accentColor,
                        resolveLinkPresentation: { target in
                            store.linkPresentation(for: target, from: parentPath)
                        },
                        resolveHoverTarget: { id, target in
                            NavigationHoverTarget.workspaceLink(
                                id: id,
                                rawTarget: target,
                                from: parentPath,
                                store: store,
                                surface: .note,
                                visibility: .always
                            )
                        },
                        onOpenLink: onOpenLink
                    )
                )
                .contextMenu {
                    if allowsEditing {
                        Button {
                            showsEditorSheet = true
                        } label: {
                            Label("Edit Cards…", systemImage: "square.grid.2x2")
                        }
                        if let onDelete {
                            Button(role: .destructive) {
                                onDelete()
                            } label: {
                                Label("Delete Cards", systemImage: "trash")
                            }
                        }
                    }
                }
            }

            if allowsEditing {
                Button {
                    showsEditorSheet = true
                } label: {
                    Label("Edit Cards", systemImage: "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
                .accessibilityIdentifier("cards-edit-button")
            }
        }
        .padding(.horizontal, 20)
        .accessibilityIdentifier("segmented-cards")
        .sheet(isPresented: $showsEditorSheet) {
            CardsBlockEditorSheet(
                store: store,
                parentPath: parentPath,
                initialRawCode: rawCode,
                onSave: onUpdateRawCode
            )
        }
    }
}

private struct EditableCardItem: Identifiable, Equatable {
    var id: UUID = UUID()
    var target: String
    var label: String
    var alias: String
    var usesWikilink: Bool
    var explicitSubtitle: String

    func toMarkdownLine() -> String {
        let linkPart: String
        let trimmedAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if usesWikilink {
            linkPart = trimmedAlias.isEmpty ? "[[\(target)]]" : "[[\(target)|\(trimmedAlias)]]"
        } else {
            let safeLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? WorkspacePath.displayName(for: target)
                : label
            linkPart = "[\(safeLabel)](\(target))"
        }
        let trimmedSub = explicitSubtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSub.isEmpty {
            return "- \(linkPart)"
        }
        return "- \(linkPart) — \(trimmedSub)"
    }
}

struct CardsBlockEditorSheet: View {
    let store: WorkspaceStore
    let parentPath: String
    let initialRawCode: String
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.activeWorkspaceLayoutScope) private var layoutScope
    @State private var items: [EditableCardItem]
    @State private var colors: [String]
    @State private var isAddingCard = false
    @State private var newColorName = "blue"

    private static let paletteChoices = [
        "blue", "indigo", "purple", "pink", "red", "orange", "yellow", "green", "mint", "teal", "cyan", "brown", "gray"
    ]

    init(
        store: WorkspaceStore,
        parentPath: String,
        initialRawCode: String,
        onSave: @escaping (String) -> Void
    ) {
        self.store = store
        self.parentPath = parentPath
        self.initialRawCode = initialRawCode
        self.onSave = onSave

        let parsed = CardsBlockParser.parse(initialRawCode)
        _items = State(initialValue: (parsed?.items ?? []).map { item in
            EditableCardItem(
                target: item.target,
                label: item.label,
                alias: item.alias ?? "",
                usesWikilink: item.usesWikilink,
                explicitSubtitle: item.explicitSubtitle ?? ""
            )
        })
        _colors = State(initialValue: (parsed?.colors ?? []).map(\.rawText).filter { !$0.isEmpty })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Cards") {
                    ForEach($items) { $item in
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Note path or URL", text: $item.target)
                                .font(.body.weight(.medium))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("Custom title (optional)", text: item.usesWikilink ? $item.alias : $item.label)
                                .font(.subheadline)
                            TextField("Subtitle (optional)", text: $item.explicitSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .onDelete { offsets in
                        items.remove(atOffsets: offsets)
                    }
                    .onMove { from, to in
                        items.move(fromOffsets: from, toOffset: to)
                    }

                    Button {
                        isAddingCard = true
                    } label: {
                        Label("Add Card", systemImage: "plus")
                    }
                }

                Section("Accent Palette") {
                    ForEach(Array(colors.enumerated()), id: \.offset) { idx, colorName in
                        HStack(spacing: 10) {
                            if let spec = CardColorSpec.parse(colorName) {
                                Circle()
                                    .fill(spec.swiftUIColor)
                                    .frame(width: 18, height: 18)
                            }
                            Text(colorName)
                            Spacer(minLength: 0)
                            Button(role: .destructive) {
                                colors.remove(at: idx)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack {
                        Picker("Color", selection: $newColorName) {
                            ForEach(Self.paletteChoices, id: \.self) { choice in
                                Text(choice.capitalized).tag(choice)
                            }
                        }
                        Button("Add") {
                            colors.append(newColorName)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .navigationTitle("Edit Cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(serializeRawCode())
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $isAddingCard) {
                CardLinkPickerSheet(
                    store: store,
                    parentPath: parentPath
                ) { target, label, alias, usesWikilink in
                    items.append(EditableCardItem(
                        target: target,
                        label: label,
                        alias: alias ?? "",
                        usesWikilink: usesWikilink,
                        explicitSubtitle: ""
                    ))
                }
            }
        }
    }

    private func serializeRawCode() -> String {
        let validItems = items.filter { !$0.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !validItems.isEmpty else { return "" }
        var lines: [String] = []
        if !colors.isEmpty {
            lines.append("colors:")
            for c in colors {
                lines.append("  - \(c)")
            }
        }
        for item in validItems {
            lines.append(item.toMarkdownLine())
        }
        return lines.joined(separator: "\n")
    }
}

private struct CardLinkPickerSheet: View {
    let store: WorkspaceStore
    let parentPath: String
    let onPick: (_ target: String, _ label: String, _ alias: String?, _ usesWikilink: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.activeWorkspaceLayoutScope) private var layoutScope
    @State private var targetText = ""
    @State private var aliasText = ""
    @State private var searchQuery = ""

    private var matchingEntries: [WorkspaceEntrySummary] {
        store.matchingLinkCandidates(
            query: searchQuery,
            excludingPath: parentPath,
            limit: 25,
            allowEmptyQuery: true
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Link") {
                    TextField("Note path or URL", text: $targetText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Custom label (optional)", text: $aliasText)
                }

                Section("Pick a Note") {
                    TextField("Search notes…", text: $searchQuery)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    ForEach(matchingEntries) { entry in
                        Button {
                            let relative = WorkspacePath.relativeLink(from: parentPath, to: entry.path)
                            let trimmedAlias = aliasText.trimmingCharacters(in: .whitespacesAndNewlines)
                            onPick(relative, entry.title, trimmedAlias.isEmpty ? nil : trimmedAlias, true)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                if let icon = entry.icon, !icon.isEmpty, WorkspacePath.attachmentKind(for: icon) != .image {
                                    Text(icon)
                                } else {
                                    Image(systemName: "doc.text")
                                        .foregroundStyle(.secondary)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let dir = layoutScope.relativeDirectoryLabel(for: entry.directoryLabel), !dir.isEmpty {
                                        Text(dir)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Add Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let trimmedTarget = targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedTarget.isEmpty else { return }
                        let trimmedAlias = aliasText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let isExternal = WorkspacePath.isExternalURL(trimmedTarget)
                        let label = trimmedAlias.isEmpty ? WorkspacePath.displayName(for: trimmedTarget) : trimmedAlias
                        onPick(trimmedTarget, label, isExternal ? nil : (trimmedAlias.isEmpty ? nil : trimmedAlias), !isExternal)
                        dismiss()
                    }
                    .disabled(targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
