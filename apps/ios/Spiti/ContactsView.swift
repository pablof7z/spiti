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
            .tint(Color.spitiAccent)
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
                Text(contact.displayTitle)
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
                .font(.system(size: max(13, size * 0.38), weight: .semibold, design: .rounded))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(Color(.label))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct ContactDetailView: View {
    let store: WorkspaceStore
    let path: String
    let document: NoteDocument
    let appearance: AppearanceSettings
    let isLocked: Bool
    let pageIconImage: UIImage?
    let liveMarkers: [LiveCollaboratorMarker]
    let liveHighlights: [AuthoredRange]
    let onOpenLinkedTarget: (String, Bool) -> Void
    let onOpenTag: (String) -> Void
    let onRequestEdit: () -> Void

    @Environment(\.openURL) private var openURL
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    #endif

    private struct FieldItem: Identifiable {
        enum Action {
            case none
            case phone(String)
            case email(String)
            case address(String)
            case web(String)
        }

        let id: String
        let label: String
        let value: String
        let action: Action
    }

    private var displayName: String {
        let summary = NoteSummary(text: document.body, pending: false, blocked: false, showsApproval: false)
        let title = summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        return WorkspacePath.displayName(for: path)
    }

    private var primaryPhone: String? {
        for key in ["phone", "mobile", "tel", "telephone", "cell"] {
            if let value = trimmedValue(forKey: key), ContactMessagingURL.call(phone: value) != nil {
                return value
            }
        }
        return nil
    }

    private var primaryEmail: String? {
        for key in ["email", "mail"] {
            if let value = trimmedValue(forKey: key), ContactMessagingURL.email(value) != nil {
                return value
            }
        }
        return nil
    }

    private var primaryAddress: String? {
        for key in ["address", "location"] {
            if let value = trimmedValue(forKey: key), ContactMessagingURL.maps(address: value) != nil {
                return value
            }
        }
        return nil
    }

    private var primaryWebsite: String? {
        for key in ["website", "url", "web", "link"] {
            if let value = trimmedValue(forKey: key), ContactMessagingURL.web(value) != nil {
                return value
            }
        }
        return nil
    }

    private var subtitleLine: String? {
        let parts = [trimmedValue(forKey: "role"), trimmedValue(forKey: "company")].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var notesMarkdown: String {
        let lines = document.body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        while index < lines.count && lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
            index += 1
        }
        if index < lines.count {
            let first = lines[index].trimmingCharacters(in: .whitespaces)
            if first.hasPrefix("# ") || first == "#" {
                index += 1
                while index < lines.count && lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    index += 1
                }
            }
        }
        guard index < lines.count else { return "" }
        return lines[index...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var detailFields: [FieldItem] {
        let custom = document.customProperties.filter { prop in
            !(prop.id == "type" && prop.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "contact")
        }
        let priority = ["phone", "mobile", "tel", "telephone", "cell", "email", "mail", "address", "location", "role", "company", "website", "url", "web"]
        var ordered: [NoteDocument.Property] = []
        var seen: Set<String> = []
        for key in priority {
            if let prop = custom.first(where: { $0.id == key }) {
                ordered.append(prop)
                seen.insert(prop.id)
            }
        }
        for prop in custom where !seen.contains(prop.id) {
            ordered.append(prop)
        }

        var items: [FieldItem] = ordered.compactMap { prop in
            let trimmed = prop.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let key = prop.id
            let action: FieldItem.Action
            if ["phone", "mobile", "tel", "telephone", "cell"].contains(key), ContactMessagingURL.call(phone: trimmed) != nil {
                action = .phone(trimmed)
            } else if ["email", "mail"].contains(key), ContactMessagingURL.email(trimmed) != nil {
                action = .email(trimmed)
            } else if ["address", "location"].contains(key), ContactMessagingURL.maps(address: trimmed) != nil {
                action = .address(trimmed)
            } else if ["website", "url", "web", "link"].contains(key), ContactMessagingURL.web(trimmed) != nil {
                action = .web(trimmed)
            } else {
                action = .none
            }
            return FieldItem(
                id: "custom-\(prop.id)",
                label: prop.key.prefix(1).uppercased() + prop.key.dropFirst(),
                value: trimmed,
                action: action
            )
        }

        if let due = document.dueDateString {
            items.append(FieldItem(id: "builtin-due", label: "Due", value: due, action: .none))
        }
        if let date = document.calendarDateString {
            items.append(FieldItem(id: "builtin-date", label: "Date", value: date, action: .none))
        }
        if let assigned = document.assignedTo {
            let label = store.roster?.member(for: assigned)?.choiceLabel(in: store.roster!) ?? HouseholdMember.fallbackName(for: assigned)
            items.append(FieldItem(id: "builtin-assigned", label: "Assigned to", value: label, action: .none))
        }
        return items
    }

    private func trimmedValue(forKey key: String) -> String? {
        guard let raw = document.propertyValue(forKey: key) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func openWeb(_ url: URL) {
        #if targetEnvironment(macCatalyst)
        if let validWeb = WorkspacePath.webURL(from: url.absoluteString), let openWebLink {
            if MacKeyModifiers.isCommandPressed {
                MacKeyModifiers.clear()
                openWebLink(validWeb, .backgroundTab)
                return
            }
            if MacKeyModifiers.isShiftPressed {
                MacKeyModifiers.clear()
                openWebLink(validWeb, .splitVertical)
                return
            }
        }
        #endif
        openURL(url)
    }

    var body: some View {
        let fields = detailFields
        let notes = notesMarkdown
        let accent = Color.spitiAccent

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection
                quickActionsRow
                if !fields.isEmpty {
                    detailsCard(fields: fields, accent: accent)
                }
                if !notes.isEmpty {
                    notesCard(markdown: notes, accent: accent)
                }
                Spacer(minLength: 120)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 32)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(Color(.systemBackground))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if !isLocked { onRequestEdit() }
        }
        .accessibilityIdentifier("contact-detail-view")
    }

    private var headerSection: some View {
        VStack(spacing: 10) {
            if let pageIconImage {
                Image(uiImage: pageIconImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 72, height: 72)
                    .clipShape(Circle())
                    .accessibilityHidden(true)
            } else if let icon = document.icon, !icon.isEmpty, !WorkspacePath.isSupportedImagePath(icon) {
                Text(icon)
                    .font(.system(size: 48))
                    .frame(width: 72, height: 72)
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
                    .accessibilityHidden(true)
            } else {
                ContactAvatarBadge(name: displayName, size: 72)
            }

            VStack(spacing: 4) {
                Text(displayName)
                    .font(AppearanceTypography.swiftUIFont(
                        for: appearance.effectiveHeadingFont,
                        textStyle: .largeTitle,
                        weight: .bold,
                        fontSize: appearance.fontSize
                    ))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)

                if let subtitle = subtitleLine {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    @ViewBuilder
    private var quickActionsRow: some View {
        let phone = primaryPhone
        let email = primaryEmail
        let address = primaryAddress
        let website = primaryWebsite
        let hasAny = phone != nil || email != nil || address != nil || website != nil

        if hasAny {
            HStack(spacing: 10) {
                if let phone, let callURL = ContactMessagingURL.call(phone: phone) {
                    Button {
                        openURL(callURL)
                    } label: {
                        contactActionTile(title: "Call", systemImage: "phone.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Call \(phone)")
                    .accessibilityIdentifier("property-call-phone")

                    Menu {
                        if let whatsAppURL = ContactMessagingURL.whatsApp(phone: phone) {
                            Button {
                                openURL(whatsAppURL)
                            } label: {
                                Label("WhatsApp", systemImage: "bubble.left.fill")
                            }
                        }
                        if let viberURL = ContactMessagingURL.viber(phone: phone) {
                            Button {
                                openURL(viberURL)
                            } label: {
                                Label("Viber", systemImage: "phone.bubble.fill")
                            }
                        }
                        if let smsURL = ContactMessagingURL.sms(phone: phone) {
                            Divider()
                            Button {
                                openURL(smsURL)
                            } label: {
                                Label("Messages", systemImage: "message")
                            }
                        }
                    } label: {
                        contactActionTile(title: "Message", systemImage: "message.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Message \(phone)")
                    .accessibilityIdentifier("property-message-phone")
                }

                if let email, let mailURL = ContactMessagingURL.email(email) {
                    Button {
                        openURL(mailURL)
                    } label: {
                        contactActionTile(title: "Mail", systemImage: "envelope.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Email \(email)")
                    .accessibilityIdentifier("property-email-email")
                }

                if let address, let mapsURL = ContactMessagingURL.maps(address: address) {
                    Button {
                        openURL(mapsURL)
                    } label: {
                        contactActionTile(title: "Maps", systemImage: "map.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open \(address) in Maps")
                    .accessibilityIdentifier("property-maps-address")
                }

                if let website, let webURL = ContactMessagingURL.web(website) {
                    Button {
                        openWeb(webURL)
                    } label: {
                        contactActionTile(title: "Website", systemImage: "globe")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open \(website)")
                    .accessibilityIdentifier("property-url-website")
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func contactActionTile(title: String, systemImage: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, minHeight: 56)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func detailsCard(fields: [FieldItem], accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                fieldRow(field, accent: accent)
                if index < fields.count - 1 {
                    Divider()
                        .padding(.leading, 16)
                }
            }
        }
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    @ViewBuilder
    private func fieldRow(_ field: FieldItem, accent: Color) -> some View {
        let content = VStack(alignment: .leading, spacing: 3) {
            Text(field.label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(field.value)
                .font(.body)
                .foregroundStyle(isActionable(field.action) ? accent : .primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())

        Group {
            switch field.action {
            case .none:
                content
            case .phone(let phone):
                Button {
                    if let url = ContactMessagingURL.call(phone: phone) { openURL(url) }
                } label: {
                    content
                }
                .buttonStyle(.plain)
            case .email(let email):
                Button {
                    if let url = ContactMessagingURL.email(email) { openURL(url) }
                } label: {
                    content
                }
                .buttonStyle(.plain)
            case .address(let address):
                Button {
                    if let url = ContactMessagingURL.maps(address: address) { openURL(url) }
                } label: {
                    content
                }
                .buttonStyle(.plain)
            case .web(let website):
                Button {
                    if let url = ContactMessagingURL.web(website) { openWeb(url) }
                } label: {
                    content
                }
                .buttonStyle(.plain)
            }
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = field.value
            } label: {
                Label("Copy \(field.label)", systemImage: "doc.on.doc")
            }
        }
    }

    private func isActionable(_ action: FieldItem.Action) -> Bool {
        if case .none = action { return false }
        return true
    }

    private func notesCard(markdown: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Notes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            MarkdownReadView(
                markdown: markdown,
                accentColor: accent,
                appearance: appearance,
                roster: store.roster,
                workspaceRevisionTick: store.linkMetadataTick,
                liveMarkers: liveMarkers,
                liveHighlights: liveHighlights,
                resolveLinkedEntry: { target in
                    store.index.checklistLinkedNote(target, from: path)
                },
                resolveEntryIconImage: { entry in
                    store.noteIconImage(forPath: entry.path, frontmatterIcon: entry.icon)
                },
                onOpenLink: { target in
                    onOpenLinkedTarget(target, WorkspacePath.isExternalURL(target))
                },
                onOpenTag: onOpenTag,
                onDoubleTap: isLocked ? nil : onRequestEdit
            )
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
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
