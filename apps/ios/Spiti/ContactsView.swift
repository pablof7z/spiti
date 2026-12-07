import SwiftUI

struct ContactsTabView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @Binding var navPath: [WorkspaceDestination]
    let onOpenTagSearch: (String) -> Void

    @State private var searchQuery = ""
    @State private var selectedTag: String?
    @State private var showingNewContact = false

    var body: some View {
        let _ = store.revisionTick
        let index = store.index
        let contacts = index.search(query: searchQuery, selectedTag: selectedTag, contactsOnly: true) {
            store.text(for: $0)
        }

        NavigationStack(path: $navPath) {
            Group {
                if index.contacts.isEmpty {
                    ContentUnavailableView {
                        Label("No Contacts", systemImage: "person.crop.circle")
                    } description: {
                        Text("Keep household contractors, doctors, teachers, and family in Markdown files under /crm/.")
                    } actions: {
                        Button("Add Contact") {
                            showingNewContact = true
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("empty-add-contact")
                    }
                } else {
                    List {
                        if !index.crmTags.isEmpty {
                            Section {
                                TagFlowLayout(spacing: 8) {
                                    tagFilterChip(title: "All", isSelected: selectedTag == nil) {
                                        selectedTag = nil
                                    }
                                    ForEach(index.crmTags) { tag in
                                        tagFilterChip(title: tag.display, isSelected: selectedTag == tag.tag) {
                                            selectedTag = selectedTag == tag.tag ? nil : tag.tag
                                        }
                                        .accessibilityIdentifier("crm-tag-\(tag.tag)")
                                    }
                                }
                                .padding(.vertical, 2)
                                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            }
                        }

                        if contacts.isEmpty {
                            ContentUnavailableView.search(text: selectedTag.map { "#\($0) \(searchQuery)".trimmingCharacters(in: .whitespaces) } ?? searchQuery)
                                .listRowBackground(Color.clear)
                        } else {
                            Section {
                                ForEach(contacts) { contact in
                                    Button {
                                        navPath.append(.file(path: contact.path, autoFocus: false))
                                    } label: {
                                        ContactListRow(contact: contact)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("contact-row-\(contact.path)")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Contacts")
            .searchable(text: $searchQuery, prompt: "Name, phone, role, or #tag")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingNewContact = true
                    } label: {
                        Label("Add Contact", systemImage: "plus")
                    }
                    .accessibilityIdentifier("add-contact-button")
                }
            }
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
                            if WorkspacePath.isCRMPath(path) {
                                navPath = [.file(path: path, autoFocus: false)]
                            } else {
                                navPath.append(.file(path: path, autoFocus: false))
                            }
                        }
                    },
                    onOpenTagSearch: onOpenTagSearch
                )
            }
            .sheet(isPresented: $showingNewContact) {
                NewContactSheet { name, phone, email, role, notes in
                    let createdPath = store.createContact(
                        name: name,
                        phone: phone,
                        email: email,
                        role: role,
                        notes: notes
                    )
                    navPath.append(.file(path: createdPath, autoFocus: false))
                }
            }
        }
    }

    private func tagFilterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(isSelected ? HighContrastTint.accent : Color(.secondarySystemFill))
                )
                .foregroundStyle(isSelected ? Color.white : Color(.label))
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ContactListRow: View {
    let contact: WorkspaceEntrySummary

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ContactAvatarBadge(name: contact.title, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(contact.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = contactDetailLine {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !contact.tags.isEmpty {
                    Text(contact.tags.prefix(4).map { "#\($0)" }.joined(separator: " "))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color(MarkdownPresentation.hashtagColor))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var contactDetailLine: String? {
        let parts = [contact.role, contact.phone, contact.email].compactMap { value -> String? in
            guard let value, !value.isEmpty else { return nil }
            return value
        }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        return contact.preview
    }
}

struct ContactAvatarBadge: View {
    let name: String
    let size: CGFloat

    private var initials: String {
        let words = name.split(whereSeparator: \.isWhitespace).prefix(2)
        let chars = words.compactMap(\.first).map { String($0).uppercased() }.joined()
        return chars.isEmpty ? "?" : chars
    }

    var body: some View {
        let color = Color(CollaboratorColor.forName(name))
        ZStack {
            Circle()
                .fill(color.opacity(0.18))
            Circle()
                .stroke(color.opacity(0.45), lineWidth: 1)
            Text(initials)
                .font(.system(size: max(13, size * 0.38), weight: .semibold, design: .rounded))
                .foregroundStyle(Color(.label))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct ContactHeaderCard: View {
    let source: String
    let onEditProperties: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        let doc = NoteDocument(source)
        let phone = doc.propertyValue(forKey: "phone")
        let email = doc.propertyValue(forKey: "email")
        let role = doc.propertyValue(forKey: "role") ?? doc.propertyValue(forKey: "company")
        let extra = doc.customProperties.filter {
            let k = $0.key.lowercased()
            return k != "phone" && k != "email" && k != "role" && k != "company"
        }

        VStack(alignment: .leading, spacing: 10) {
            TagFlowLayout(spacing: 8) {
                if let phone, !phone.isEmpty {
                    let digits = phone.filter { $0.isNumber || $0 == "+" }
                    Button {
                        if let url = URL(string: "tel:\(digits)") { openURL(url) }
                    } label: {
                        Label(phone, systemImage: "phone.fill")
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(HighContrastTint.accent))
                            .foregroundStyle(Color.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Call \(phone)")
                }
                if let email, !email.isEmpty {
                    Button {
                        if let url = URL(string: "mailto:\(email)") { openURL(url) }
                    } label: {
                        Label(email, systemImage: "envelope.fill")
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(HighContrastTint.accent))
                            .foregroundStyle(Color.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Email \(email)")
                }
                Button(action: onEditProperties) {
                    Label("Edit Fields", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .fill(Color(.systemBackground))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .stroke(Color(.separator), lineWidth: 1)
                        )
                        .foregroundStyle(Color(.label))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("contact-edit-fields")
            }

            if (role != nil && !(role?.isEmpty ?? true)) || doc.dueDateString != nil || !extra.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if let role, !role.isEmpty {
                        Text(role)
                            .font(.footnote)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    if let due = doc.dueDateString {
                        HStack(spacing: 4) {
                            Image(systemName: "calendar")
                            Text("Due \(due)")
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(HighContrastTint.linkText)
                    }
                    ForEach(extra.prefix(3)) { prop in
                        Text("\(prop.key): \(prop.value)")
                            .font(.footnote)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct NewContactSheet: View {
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
