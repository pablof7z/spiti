import SwiftUI

struct ContactsTabView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @Binding var navPath: [WorkspaceDestination]
    let activeScope: WorkspaceScope
    let onOpenTagSearch: (String) -> Void
    let onOpenTreeSheet: (() -> Void)?
    let scopeHeaderTitle: (title: String, isFilenameFallback: Bool)?
    let embedInNavigationStack: Bool
    let customTitle: String?
    let overrideContacts: [WorkspaceEntrySummary]?
    let nonMatchingPaths: Set<String>
    let embeddedInSavedView: Bool
    let editableTitle: SavedViewInlineTitle?
    let onSelectContact: ((String) -> Void)?
    let onOpenSearch: (() -> Void)?
    let onEditView: (() -> Void)?

    @State private var searchQuery = ""
    @State private var selectedTags: Set<String> = []
    @State private var showingTagFilter = false
    @State private var showingNewContact = false
    @State private var showingContactPicker = false
    @State private var pendingContactPickerAfterDismiss = false

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        navPath: Binding<[WorkspaceDestination]>,
        activeScope: WorkspaceScope = .home,
        onOpenTagSearch: @escaping (String) -> Void,
        onOpenTreeSheet: (() -> Void)? = nil,
        scopeHeaderTitle: (title: String, isFilenameFallback: Bool)? = nil,
        embedInNavigationStack: Bool = true,
        customTitle: String? = nil,
        overrideContacts: [WorkspaceEntrySummary]? = nil,
        nonMatchingPaths: Set<String> = [],
        embeddedInSavedView: Bool = false,
        editableTitle: SavedViewInlineTitle? = nil,
        onSelectContact: ((String) -> Void)? = nil,
        onOpenSearch: (() -> Void)? = nil,
        onEditView: (() -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self._navPath = navPath
        self.activeScope = activeScope
        self.onOpenTagSearch = onOpenTagSearch
        self.onOpenTreeSheet = onOpenTreeSheet
        self.scopeHeaderTitle = scopeHeaderTitle
        self.embedInNavigationStack = embedInNavigationStack
        self.customTitle = customTitle
        self.overrideContacts = overrideContacts
        self.nonMatchingPaths = nonMatchingPaths
        self.embeddedInSavedView = embeddedInSavedView
        self.editableTitle = editableTitle
        self.onSelectContact = onSelectContact
        self.onOpenSearch = onOpenSearch
        self.onEditView = onEditView
    }

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        let _ = IdleRenderReview.record("contacts")
        #endif
        let _ = store.revisionTick
        let index = store.index
        let scopedContacts = overrideContacts ?? index.contacts(in: activeScope)
        let scopedContactTags = index.contactTags(in: activeScope)
        let contacts: [WorkspaceEntrySummary] = {
            if let overrideContacts {
                let allowedPaths = Set(overrideContacts.map { $0.path.lowercased() })
                if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedTags.isEmpty {
                    return overrideContacts
                }
                return index.search(
                    query: searchQuery,
                    selectedTags: selectedTags,
                    contactsOnly: true,
                    scope: activeScope
                ) {
                    store.text(for: $0)
                }.filter { allowedPaths.contains($0.path.lowercased()) }
            }
            return index.search(
                query: searchQuery,
                selectedTags: selectedTags,
                contactsOnly: true,
                scope: activeScope
            ) {
                store.text(for: $0)
            }
        }()
        let sortedSelectedTags = selectedTags.sorted()
        let resolvedScopeHeader = scopeHeaderTitle ?? activeScope.headerTitle(
            in: index,
            textForPath: { store.text(for: $0) }
        )
        let newContactDirectory = activeScope.isHome ? "contacts" : activeScope.companionDirectory

        let baseContent = Group {
                if scopedContacts.isEmpty && editableTitle == nil {
                    emptyContacts
                } else {
                    List {
                        if let editableTitle {
                            editableTitle
                                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                                .listRowSeparator(.hidden)
                        }
                        if !sortedSelectedTags.isEmpty {
                            Section {
                                EmptyView()
                            } header: {
                                TagFlowLayout(spacing: 8) {
                                    ForEach(sortedSelectedTags, id: \.self) { tag in
                                        ActiveFilterChip(
                                            title: "#\(tag)",
                                            accessibilityID: "crm-active-tag-\(tag)",
                                            tint: HashtagColor.solidColor(for: tag)
                                        ) {
                                            selectedTags.remove(tag)
                                        }
                                    }

                                    Button {
                                        selectedTags.removeAll()
                                    } label: {
                                        Text("Clear")
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(HighContrastTint.accent)
                                            .frame(minWidth: 44, minHeight: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Clear tag filters")
                                    .accessibilityIdentifier("crm-active-clear")
                                }
                                .textCase(nil)
                                .padding(.vertical, 2)
                            }
                        }

                        if scopedContacts.isEmpty {
                            emptyContacts
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        } else if contacts.isEmpty {
                            let tagPrefix = sortedSelectedTags.map { "#\($0)" }.joined(separator: " ")
                            let searchSummary = [tagPrefix, searchQuery]
                                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                                .joined(separator: " ")
                            ContentUnavailableView.search(text: searchSummary)
                                .listRowBackground(Color.clear)
                        } else {
                            ForEach(Self.groupedByInitial(contacts), id: \.letter) { section in
                                Section(section.letter) {
                                    ForEach(section.contacts) { contact in
                                        let isNonMatching = nonMatchingPaths.contains(contact.path.lowercased())
                                        if let onSelectContact {
                                            Button {
                                                onSelectContact(contact.path)
                                            } label: {
                                                ContactListRow(contact: contact)
                                                    .opacity(isNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                                            .accessibilityIdentifier("contact-row-\(contact.path)")
                                        } else {
                                            NavigationLink(value: WorkspaceDestination.file(path: contact.path, autoFocus: false)) {
                                                ContactListRow(contact: contact)
                                                    .opacity(isNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                                            }
                                            .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                                            .accessibilityIdentifier("contact-row-\(contact.path)")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .id(activeScope.rootPath)
                    .listStyle(.plain)
                }
            }
        let content = Group {
            if embeddedInSavedView {
                baseContent
            } else {
                baseContent
                    .navigationTitle(customTitle ?? (onOpenTreeSheet != nil ? resolvedScopeHeader.title : "Contacts"))
                    .navigationBarTitleDisplayMode(onOpenTreeSheet != nil ? .large : .automatic)
                    .searchable(text: $searchQuery, prompt: "Name, phone, role, or #tag")
                    .toolbar {
                        if let onOpenTreeSheet {
                            ToolbarItem(placement: .topBarLeading) {
                                WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                            }
                        }
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            if let onOpenSearch {
                                Button(action: onOpenSearch) {
                                    Label("Search", systemImage: "magnifyingglass")
                                }
                                .accessibilityIdentifier("open-search-button")
                            }
                            if let onEditView {
                                Button(action: onEditView) {
                                    Label("Edit View", systemImage: "slider.horizontal.3")
                                }
                                .accessibilityIdentifier("saved-view-edit-button")
                            }
                            if !scopedContactTags.isEmpty || !selectedTags.isEmpty {
                                Button {
                                    showingTagFilter = true
                                } label: {
                                    Label(
                                        "Filter",
                                        systemImage: selectedTags.isEmpty
                                            ? "line.3.horizontal.decrease.circle"
                                            : "line.3.horizontal.decrease.circle.fill"
                                    )
                                }
                                .tint(selectedTags.isEmpty ? nil : HighContrastTint.accent)
                                .accessibilityValue(selectedTags.isEmpty ? "None" : "\(selectedTags.count) selected")
                                .accessibilityIdentifier("contacts-filter-button")
                            }

                            Menu {
                                Button {
                                    showingContactPicker = true
                                } label: {
                                    Label("Import from Contacts", systemImage: "person.crop.circle.badge.plus")
                                }
                                .accessibilityIdentifier("import-contact-menu-button")
                            } label: {
                                Label("Add Contact", systemImage: "plus")
                            } primaryAction: {
                                showingNewContact = true
                            }
                            .accessibilityIdentifier("add-contact-button")
                            .accessibilityHint("Double-tap to add a contact, or hold to import from Contacts.")
                            .accessibilityAction(named: "Import from Contacts") {
                                showingContactPicker = true
                            }
                        }
                    }
            }
        }
            .sheet(isPresented: $showingTagFilter) {
                TagFilterSheet(
                    title: "Filter Contacts",
                    tags: scopedContactTags,
                    selectedTags: $selectedTags,
                    tagAccessibilityIDPrefix: "crm-tag-",
                    clearAccessibilityID: "contacts-filter-clear"
                )
            }
            .sheet(isPresented: $showingNewContact, onDismiss: {
                if pendingContactPickerAfterDismiss {
                    pendingContactPickerAfterDismiss = false
                    showingContactPicker = true
                }
            }) {
                NewContactSheet(
                    onImportFromContacts: {
                        pendingContactPickerAfterDismiss = true
                    },
                    onCreate: { name, phone, email, role, notes in
                        let createdPath = store.createContact(
                            name: name,
                            phone: phone,
                            email: email,
                            role: role,
                            notes: notes,
                            inDirectory: newContactDirectory
                        )
                        if let onSelectContact {
                            onSelectContact(createdPath)
                        } else {
                            navPath.append(.file(path: createdPath, autoFocus: false))
                        }
                    }
                )
            }
            .background(
                ContactPickerPresenter(isPresented: $showingContactPicker) { imported in
                    let createdPath = store.createContact(
                        name: imported.name,
                        phone: imported.phone,
                        email: imported.email,
                        role: imported.role,
                        address: imported.address,
                        notes: imported.notes,
                        inDirectory: newContactDirectory
                    )
                    if let onSelectContact {
                        onSelectContact(createdPath)
                    } else {
                        navPath.append(.file(path: createdPath, autoFocus: false))
                    }
                }
            )

        if embedInNavigationStack {
            NavigationStack(path: $navPath) {
                content
                    .navigationDestination(for: WorkspaceDestination.self) { destination in
                        WorkspaceDestinationRouter(
                            destination: destination,
                            store: store,
                            sync: sync,
                            onNavigate: { navPath.append($0) },
                            onNavigateBack: {
                                if !navPath.isEmpty { navPath.removeLast() }
                            },
                            onReplaceTop: { replacement in
                                if !navPath.isEmpty {
                                    navPath[navPath.count - 1] = replacement
                                } else {
                                    navPath.append(replacement)
                                }
                            },
                            onJumpToHierarchy: { target in
                                switch target {
                                case .contactsRoot:
                                    navPath = []
                                case .note(let path):
                                    if store.index.isContact(path: path) {
                                        navPath = [.file(path: path, autoFocus: false)]
                                    } else {
                                        navPath.append(.file(path: path, autoFocus: false))
                                    }
                                }
                            },
                            onOpenTagSearch: onOpenTagSearch,
                            onOpenTreeSheet: onOpenTreeSheet
                        )
                    }
            }
        } else {
            content
        }
    }

    private var emptyContacts: some View {
        ContentUnavailableView {
            Label("No Contacts", systemImage: "person.crop.circle")
        } description: {
            Text("Keep household contractors, doctors, teachers, and family in Markdown files with frontmatter type: contact.")
        } actions: {
            Button("Add Contact") {
                showingNewContact = true
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("empty-add-contact")

            Button {
                showingContactPicker = true
            } label: {
                Label("Import from Contacts", systemImage: "person.crop.circle.badge.plus")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("empty-import-contact")
        }
    }

    private static func groupedByInitial(_ contacts: [WorkspaceEntrySummary]) -> [(letter: String, contacts: [WorkspaceEntrySummary])] {
        let sorted = contacts.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        var buckets: [String: [WorkspaceEntrySummary]] = [:]
        var order: [String] = []
        for contact in sorted {
            let trimmed = contact.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let key: String
            if let first = trimmed.first, first.isLetter {
                key = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).uppercased()
            } else {
                key = "#"
            }
            if buckets[key] == nil {
                order.append(key)
            }
            buckets[key, default: []].append(contact)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }
}

private struct ContactListRow: View {
    let contact: WorkspaceEntrySummary

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let icon = contact.icon {
                Text(icon)
                    .font(.title3)
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)
            } else {
                ContactAvatarBadge(name: contact.title, size: 34)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let detail = contactDetailLine {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var contactDetailLine: String? {
        let parts = [contact.role, contact.phone, contact.email].compactMap { value -> String? in
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct ContactAvatarBadge: View {
    let name: String
    let size: CGFloat

    private var initials: String {
        AvatarInitials.from(name)
    }

    var body: some View {
        let color = Color(CollaboratorColor.forName(name))
        ZStack {
            Circle()
                .fill(color.opacity(0.18))
            Circle()
                .stroke(color.opacity(0.45), lineWidth: 1)
            Text(initials)
                .font(.callout.weight(.semibold))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(Color(.label))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct NewContactSheet: View {
    let onImportFromContacts: () -> Void
    let onCreate: (String, String, String, String, String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var phone = ""
    @State private var email = ""
    @State private var role = ""
    @State private var notes = ""

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        onImportFromContacts()
                        dismiss()
                    } label: {
                        Label("Import from Contacts", systemImage: "person.crop.circle.badge.plus")
                    }
                    .accessibilityIdentifier("new-contact-import-button")
                }
                Section("Person") {
                    TextField("Full name", text: $name)
                        .textContentType(.name)
                        .accessibilityIdentifier("new-contact-name")
                    TextField("Role or company", text: $role)
                        .accessibilityIdentifier("new-contact-role")
                }
                Section("Details") {
                    TextField("Phone", text: $phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                        .accessibilityIdentifier("new-contact-phone")
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("new-contact-email")
                }
                Section("Notes & #tags") {
                    TextField("e.g. Great plumber #plumber #home", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                        .accessibilityIdentifier("new-contact-notes")
                }
            }
            .navigationTitle("New Contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onCreate(name, phone, email, role, notes)
                        dismiss()
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("save-contact-button")
                }
            }
        }
    }
}
