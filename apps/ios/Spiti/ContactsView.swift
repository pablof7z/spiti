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
    let editableTitle: SavedViewInlineTitle?
    let onSelectContact: ((String) -> Void)?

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
        _ = embeddedInSavedView
        self.editableTitle = editableTitle
        self.onSelectContact = onSelectContact
        _ = onOpenSearch
        _ = onEditView
    }

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        let _ = IdleRenderReview.record("contacts")
        #endif
        let _ = store.revisionTick
        let index = store.index
        let contacts = overrideContacts ?? index.contacts(in: activeScope)
        let newContactDirectory = activeScope.isHome ? "contacts" : activeScope.companionDirectory

        let content = Group {
            if contacts.isEmpty && editableTitle == nil {
                emptyContacts
            } else {
                List {
                    if let editableTitle {
                        editableTitle
                            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                            .listRowSeparator(.hidden)
                    }

                    if contacts.isEmpty {
                        emptyContacts
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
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
            if let icon = contact.icon, !icon.isEmpty, !WorkspacePath.isSupportedImagePath(icon) {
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
