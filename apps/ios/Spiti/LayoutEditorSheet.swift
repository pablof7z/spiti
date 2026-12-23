import SwiftUI

/// Native SwiftUI sheet for creating, editing, and deleting workspace layouts.
/// Pairs an icon button (`PageIconButton` + `NoteIconEditor`) and auto-focused name field
/// directly above an inline `WorkspaceSidebarOutlineView(mode: .pathMultiPicker)`
/// folder picker — no multi-section form chrome and no nested modal-on-modal picker sheet.
struct LayoutEditorSheet: View {
    let existingLayout: WorkspaceLayoutDefinition?
    let sidebarTree: [WorkspaceSidebarNode]
    let folderIconImage: ((String) -> UIImage?)?
    let noteIconImage: ((String, String?) -> UIImage?)?
    let onSave: (WorkspaceLayoutDefinition) -> Void
    let onDelete: ((WorkspaceLayoutID) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNameFocused: Bool

    @State private var name: String
    @State private var icon: String?
    @State private var rootPaths: [String]
    @State private var isIconPickerPresented = false
    @State private var isDeleteConfirmationPresented = false
    @State private var pickerExpandedNodeIDs: Set<String> = []

    init(
        existingLayout: WorkspaceLayoutDefinition?,
        initialName: String? = nil,
        initialRootPaths: [String] = [],
        nextOrder: UInt32 = 1,
        sidebarTree: [WorkspaceSidebarNode],
        folderIconImage: ((String) -> UIImage?)? = nil,
        noteIconImage: ((String, String?) -> UIImage?)? = nil,
        onSave: @escaping (WorkspaceLayoutDefinition) -> Void,
        onDelete: ((WorkspaceLayoutID) -> Void)? = nil
    ) {
        self.existingLayout = existingLayout
        self.nextOrder = nextOrder
        self.sidebarTree = sidebarTree
        self.folderIconImage = folderIconImage
        self.noteIconImage = noteIconImage
        self.onSave = onSave
        self.onDelete = onDelete

        // Keep `icon` as an explicit user override only (`nil` live-inherits from a single root).
        let explicitIcon = existingLayout?.icon?.trimmingCharacters(in: .whitespacesAndNewlines)
        _name = State(initialValue: existingLayout?.name ?? initialName ?? "")
        _icon = State(initialValue: (explicitIcon?.isEmpty == false) ? explicitIcon : nil)
        _rootPaths = State(initialValue: existingLayout?.rootPaths ?? initialRootPaths)
    }

    private let nextOrder: UInt32

    private var isDefaultLayout: Bool {
        existingLayout?.id.isDefault == true
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        isDefaultLayout || (!trimmedName.isEmpty && trimmedName.count <= 64)
    }

    private var folderSelectionSummary: String {
        switch rootPaths.count {
        case 0:
            return "All folders"
        case 1:
            return "1 folder selected"
        default:
            return "\(rootPaths.count) folders selected"
        }
    }

    private var previewedIcon: ResolvedLayoutIcon? {
        SidebarSwitcherLayoutPresentation.resolvedIcon(
            explicitIcon: icon,
            rootPaths: isDefaultLayout ? [] : rootPaths,
            sidebarTree: sidebarTree,
            folderIconImage: folderIconImage,
            noteIconImage: noteIconImage
        )
    }

    private var previewedIconText: String? {
        if case .emoji(let emoji) = previewedIcon { return emoji }
        return nil
    }

    private var previewedIconImage: UIImage? {
        if case .image(let image) = previewedIcon { return image }
        return nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    PageIconButton(
                        text: previewedIconText,
                        image: previewedIconImage,
                        minimumTapSize: 38
                    ) {
                        isIconPickerPresented = true
                    }
                    .popover(isPresented: $isIconPickerPresented) {
                        NoteIconEditor(icon: icon ?? previewedIconText) { picked in
                            let cleaned = picked?.trimmingCharacters(in: .whitespacesAndNewlines)
                            icon = (cleaned?.isEmpty == false) ? cleaned : nil
                        }
                        .frame(minWidth: 320, minHeight: 300)
                    }
                    .accessibilityIdentifier("layout-editor-icon-button")

                    TextField("Untitled Layout", text: $name)
                        .font(.title2.bold())
                        .focused($isNameFocused)
                        .disabled(isDefaultLayout)
                        .onSubmit {
                            if canSave {
                                saveLayout()
                            }
                        }
                        .accessibilityIdentifier("layout-editor-name-field")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                if !isDefaultLayout {
                    Divider()

                    HStack(spacing: 8) {
                        Text(folderSelectionSummary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !rootPaths.isEmpty {
                            Button("Clear") {
                                rootPaths.removeAll()
                            }
                            .font(.subheadline)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)

                    WorkspaceSidebarOutlineView(
                        mode: .pathMultiPicker,
                        tree: sidebarTree,
                        pinnedItems: [],
                        folderIconImage: folderIconImage,
                        noteIconImage: noteIconImage,
                        selection: .constant(nil),
                        expandedNodeIDs: $pickerExpandedNodeIDs,
                        selectedFilterPaths: Set(rootPaths),
                        onToggleFilterPath: { logicalPath in
                            guard let normalized = WorkspaceLayoutScope.rootScopePath(from: logicalPath) else { return }
                            if let idx = rootPaths.firstIndex(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
                                rootPaths.remove(at: idx)
                            } else {
                                rootPaths.append(normalized)
                            }
                        },
                        onSelect: { _ in },
                        onOpenPinned: { _ in },
                        onSetPinned: { _, _ in },
                        onCreateNote: { _ in },
                        onDeleteNotes: { _ in },
                        onMoveNode: { _, _, _ in }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer(minLength: 0)
                }
            }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle(existingLayout == nil ? "New Layout" : "Edit Layout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                if let existingLayout, !existingLayout.id.isDefault, onDelete != nil {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Delete Layout", role: .destructive) {
                            isDeleteConfirmationPresented = true
                        }
                        .accessibilityIdentifier("layout-editor-delete-button")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existingLayout == nil ? "Create" : "Save") {
                        saveLayout()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                    .accessibilityIdentifier("layout-editor-save-button")
                }
            }
            .confirmationDialog(
                "Delete \"\(existingLayout?.name ?? "")\"?",
                isPresented: $isDeleteConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button("Delete Layout", role: .destructive) {
                    if let id = existingLayout?.id {
                        onDelete?(id)
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Closes its saved tabs and panes on this device and removes this layout.")
            }
            .onAppear {
                if existingLayout == nil {
                    isNameFocused = true
                }
            }
        }
        #if targetEnvironment(macCatalyst)
        .frame(minWidth: 400, idealWidth: 440, minHeight: 440, idealHeight: 520)
        #endif
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func saveLayout() {
        let cleanedIcon = icon?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedIcon = (cleanedIcon?.isEmpty == false) ? cleanedIcon : nil
        let definition: WorkspaceLayoutDefinition
        if let existing = existingLayout {
            definition = WorkspaceLayoutDefinition(
                id: existing.id,
                order: existing.order,
                name: existing.id.isDefault ? "Default" : trimmedName,
                icon: resolvedIcon,
                rootPaths: existing.id.isDefault ? [] : rootPaths,
                pinnedPaths: existing.pinnedPaths
            )
        } else {
            definition = WorkspaceLayoutDefinition(
                id: .generate(),
                order: max(1, nextOrder),
                name: trimmedName,
                icon: resolvedIcon,
                rootPaths: rootPaths,
                pinnedPaths: []
            )
        }
        onSave(definition)
        dismiss()
    }
}
