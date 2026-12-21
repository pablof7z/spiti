import SwiftUI

/// Native SwiftUI sheet for creating, editing, and deleting workspace layouts.
/// Uses `NavigationStack` + grouped `Form`, native `TextField`/`Picker` controls,
/// `WorkspaceSidebarOutlineView(mode: .pathMultiPicker, directoriesOnly: true)` for roots,
/// and `.confirmationDialog` for destructive deletion.
struct LayoutEditorSheet: View {
    let existingLayout: WorkspaceLayoutDefinition?
    let sidebarTree: [WorkspaceSidebarNode]
    let folderIconImage: ((String) -> UIImage?)?
    let noteIconImage: ((String, String?) -> UIImage?)?
    let onSave: (WorkspaceLayoutDefinition) -> Void
    let onDelete: ((WorkspaceLayoutID) -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var icon: String
    @State private var selectedIconPreset: String
    @State private var rootPaths: [String]
    @State private var isRootPickerPresented = false
    @State private var isDeleteConfirmationPresented = false
    @State private var pickerExpandedNodeIDs: Set<String> = []

    private static let iconPresets: [(label: String, value: String)] = [
        ("None", ""),
        ("🧩 Puzzle", "🧩"),
        ("🛠️ Tools", "🛠️"),
        ("✍️ Writing", "✍️"),
        ("📚 Research", "📚"),
        ("🧭 Navigation", "🧭"),
        ("⚡️ Focus", "⚡️"),
        ("🏠 Home", "🏠"),
    ]

    init(
        existingLayout: WorkspaceLayoutDefinition?,
        initialName: String? = nil,
        initialRootPaths: [String] = [],
        defaultPinnedPaths: [String] = [],
        nextOrder: UInt32 = 1,
        sidebarTree: [WorkspaceSidebarNode],
        folderIconImage: ((String) -> UIImage?)? = nil,
        noteIconImage: ((String, String?) -> UIImage?)? = nil,
        onSave: @escaping (WorkspaceLayoutDefinition) -> Void,
        onDelete: ((WorkspaceLayoutID) -> Void)? = nil
    ) {
        self.existingLayout = existingLayout
        self.defaultPinnedPaths = defaultPinnedPaths
        self.nextOrder = nextOrder
        self.sidebarTree = sidebarTree
        self.folderIconImage = folderIconImage
        self.noteIconImage = noteIconImage
        self.onSave = onSave
        self.onDelete = onDelete

        let initialIcon = existingLayout?.icon ?? ""
        _name = State(initialValue: existingLayout?.name ?? initialName ?? "")
        _icon = State(initialValue: initialIcon)
        let matchingPreset = Self.iconPresets.first(where: { $0.value == initialIcon })?.value ?? ""
        _selectedIconPreset = State(initialValue: matchingPreset)
        _rootPaths = State(initialValue: existingLayout?.rootPaths ?? initialRootPaths)
    }

    private let defaultPinnedPaths: [String]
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

    var body: some View {
        NavigationStack {
            Form {
                Section("Layout") {
                    TextField("Name", text: $name)
                        .disabled(isDefaultLayout)
                        .accessibilityIdentifier("layout-editor-name-field")

                    TextField("Icon (emoji)", text: $icon)
                        .accessibilityIdentifier("layout-editor-icon-field")

                    Picker("Icon Preset", selection: $selectedIconPreset) {
                        ForEach(Self.iconPresets, id: \.value) { preset in
                            Text(preset.label).tag(preset.value)
                        }
                    }
                    .onChange(of: selectedIconPreset) { _, newValue in
                        if !newValue.isEmpty {
                            icon = newValue
                        }
                    }
                    .accessibilityIdentifier("layout-editor-icon-picker")
                }

                if !isDefaultLayout {
                    Section("Workspace Roots") {
                        if rootPaths.isEmpty {
                            Text("All folders (full workspace)")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(rootPaths, id: \.self) { rootPath in
                                Label(rootPath, systemImage: "folder")
                            }
                            .onMove { indices, newOffset in
                                rootPaths.move(fromOffsets: indices, toOffset: newOffset)
                            }
                            .onDelete { offsets in
                                rootPaths.remove(atOffsets: offsets)
                            }
                        }

                        Button {
                            isRootPickerPresented = true
                        } label: {
                            Label("Add Root…", systemImage: "folder.badge.plus")
                        }
                        .accessibilityIdentifier("layout-editor-add-root")
                    }
                }

                if let existingLayout, !existingLayout.id.isDefault, onDelete != nil {
                    Section {
                        Button("Delete Layout", role: .destructive) {
                            isDeleteConfirmationPresented = true
                        }
                        .accessibilityIdentifier("layout-editor-delete-button")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(existingLayout == nil ? "New Layout" : "Edit Layout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existingLayout == nil ? "Create" : "Save") {
                        saveLayout()
                    }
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
            .sheet(isPresented: $isRootPickerPresented) {
                rootFolderPickerSheet
            }
        }
    }

    private var rootFolderPickerSheet: some View {
        NavigationStack {
            WorkspaceSidebarOutlineView(
                mode: .pathMultiPicker,
                tree: sidebarTree,
                pinnedItems: [],
                rootIcon: nil,
                folderIconImage: folderIconImage,
                noteIconImage: noteIconImage,
                selection: .constant(nil),
                expandedNodeIDs: $pickerExpandedNodeIDs,
                selectedFilterPaths: Set(rootPaths),
                directoriesOnly: true,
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
            .navigationTitle("Choose Workspace Roots")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        isRootPickerPresented = false
                    }
                }
            }
        }
    }

    private func saveLayout() {
        let cleanedIcon = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedIcon = cleanedIcon.isEmpty ? nil : cleanedIcon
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
                pinnedPaths: defaultPinnedPaths
            )
        }
        onSave(definition)
        dismiss()
    }
}
