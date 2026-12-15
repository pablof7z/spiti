import SwiftUI
import UIKit

/// Native editable ` ```cards ` widget that always renders `MarkdownCardsGridView`
/// and provides a structured sheet editor (plus raw Markdown escape hatch).
struct SegmentedCardsSection: View {
    let rawCode: String
    let store: WorkspaceStore
    let parentPath: String
    let appearance: AppearanceSettings
    let accentColor: Color
    let allowsEditing: Bool

    let onOpenLink: (String) -> Void
    let onUpdateRawCode: (String) -> Void
    let onEditRawMarkdown: () -> Void

    @State private var showsEditorSheet = false

    var body: some View {
        let _ = store.linkMetadataTick
        VStack(alignment: .trailing, spacing: 4) {
            if let spec = CardsBlockParser.parse(rawCode) {
                MarkdownCardsGridView(
                    spec: spec,
                    context: MarkdownBlockRenderContext(
                        appearance: appearance,
                        accentColor: accentColor,
                        resolveLinkedEntry: { target in
                            store.index.checklistLinkedNote(target, from: parentPath)
                        },
                        resolveEntryIconImage: { entry in
                            store.noteIconImage(forPath: entry.path, frontmatterIcon: entry.icon)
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
                        Button {
                            onEditRawMarkdown()
                        } label: {
                            Label("Edit Raw Markdown", systemImage: "chevron.left.forwardslash.chevron.right")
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
                onSave: onUpdateRawCode,
                onEditRawMarkdown: {
                    showsEditorSheet = false
                    onEditRawMarkdown()
                }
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
    let onEditRawMarkdown: () -> Void

    @Environment(\.dismiss) private var dismiss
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
        onSave: @escaping (String) -> Void,
        onEditRawMarkdown: @escaping () -> Void
    ) {
        self.store = store
        self.parentPath = parentPath
        self.initialRawCode = initialRawCode
        self.onSave = onSave
        self.onEditRawMarkdown = onEditRawMarkdown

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
        _colors = State(initialValue: Self.extractRawColors(from: initialRawCode))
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

                Section {
                    Button {
                        onEditRawMarkdown()
                    } label: {
                        Label("Edit Raw Markdown", systemImage: "chevron.left.forwardslash.chevron.right")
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
                LinkListItemEditorSheet(
                    store: store,
                    parentPath: parentPath,
                    existingItem: nil
                ) { created in
                    items.append(EditableCardItem(
                        target: created.target,
                        label: created.label,
                        alias: created.alias ?? "",
                        usesWikilink: created.usesWikilink,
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

    private static func splitInlineColorTokens(_ raw: String) -> [String] {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var tokens: [String] = []
        var current = ""
        var depth = 0
        for ch in trimmed {
            if ch == "(" {
                depth += 1
                current.append(ch)
            } else if ch == ")" {
                depth = max(0, depth - 1)
                current.append(ch)
            } else if ch == "," && depth == 0 {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { tokens.append(piece) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { tokens.append(tail) }
        return tokens
    }

    private static func extractRawColors(from code: String) -> [String] {
        var result: [String] = []
        var inColors = false
        for line in code.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let withoutBullet: String
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                withoutBullet = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else {
                withoutBullet = trimmed
            }
            if withoutBullet.lowercased().hasPrefix("colors:") {
                let inline = String(withoutBullet.dropFirst("colors:".count)).trimmingCharacters(in: .whitespaces)
                if !inline.isEmpty {
                    result.append(contentsOf: splitInlineColorTokens(inline))
                } else {
                    inColors = true
                }
                continue
            }
            if inColors {
                if CardColorSpec.parse(withoutBullet) != nil {
                    result.append(withoutBullet)
                } else {
                    inColors = false
                }
            }
        }
        return result
    }
}
