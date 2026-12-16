import SwiftUI
import UIKit

enum DiffPalette {
    static let addedText = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.42, green: 0.88, blue: 0.52, alpha: 1)
            : UIColor(red: 0.08, green: 0.44, blue: 0.18, alpha: 1)
    })

    static let removedText = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 0.48, blue: 0.46, alpha: 1)
            : UIColor(red: 0.68, green: 0.10, blue: 0.10, alpha: 1)
    })

    static func addedBackground(for colorScheme: ColorScheme) -> Color {
        Color.green.opacity(colorScheme == .dark ? 0.22 : 0.13)
    }

    static func removedBackground(for colorScheme: ColorScheme) -> Color {
        Color.red.opacity(colorScheme == .dark ? 0.22 : 0.12)
    }
}

struct NoteChangesView: View {
    @ObservedObject var store: WorkspaceStore
    let path: String
    let noteTitle: String
    let onRestore: (String) throws -> Void

    @State private var changes: [NoteChangeEntry] = []

    private var dayGroups: [NoteChangeDayGroup] {
        NoteChangeDayGroup.group(changes)
    }

    var body: some View {
        Group {
            if changes.isEmpty {
                ContentUnavailableView(
                    "No Changes Yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Saved edits to this note will appear here.")
                )
            } else {
                List {
                    ForEach(dayGroups) { group in
                        Section {
                            ForEach(group.changes) { change in
                                changeLink(for: change)
                            }
                        } header: {
                            Text(group.title)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("note-changes-list")
            }
        }
        .navigationTitle("Changes")
        .navigationBarTitleDisplayMode(.large)
        .onAppear {
            loadChanges()
        }
        .onChange(of: store.revisionTick) { _, _ in
            loadChanges()
        }
    }

    @ViewBuilder
    private func changeLink(for change: NoteChangeEntry) -> some View {
        let avatar = avatarData(for: change)
        NavigationLink {
            NoteChangeDetailView(
                change: change,
                authorAvatarData: avatar,
                noteTitle: noteTitle,
                isLocked: NoteDocument(store.text(for: path)).isLocked,
                onRestore: onRestore
            )
        } label: {
            NoteChangeRow(change: change, authorAvatarData: avatar)
        }
        .accessibilityIdentifier(rowIdentifier(for: change))
    }

    private func loadChanges() {
        changes = store.noteChanges(for: path)
    }

    private func avatarData(for change: NoteChangeEntry) -> Data? {
        guard !change.isFolderSync else { return nil }
        return store.roster?.avatarData(
            forAuthorID: change.authorID,
            isLocalDevice: change.isLocalDevice,
            localAvatarData: store.avatarData
        ) ?? (change.isLocalDevice ? store.avatarData : nil)
    }

    private func rowIdentifier(for change: NoteChangeEntry) -> String {
        if let index = changes.firstIndex(where: { $0.id == change.id }) {
            return "change-row-\(index)"
        }
        return "change-row"
    }
}

private struct NoteChangeRow: View {
    let change: NoteChangeEntry
    var authorAvatarData: Data? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var timeLabel: String {
        guard let date = change.timestamp else { return "Earlier" }
        return date.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            authorBadge
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                authorHeader

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(timeLabel)
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                        diffStatsLabel
                    }
                } else {
                    HStack(spacing: 6) {
                        Text(timeLabel)
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)

                        Text("·")
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .accessibilityHidden(true)

                        diffStatsLabel
                    }
                }

                if let snippet = change.previewSnippet, !snippet.isEmpty {
                    Text(snippet)
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows what changed in this version")
    }

    @ViewBuilder
    private var authorBadge: some View {
        if change.isAgentEdit {
            ZStack {
                Circle()
                    .fill(Color(.tertiarySystemFill))
                    .frame(width: 34, height: 34)
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
            .accessibilityHidden(true)
        } else if change.isFolderSync {
            Image(systemName: "folder.circle.fill")
                .font(.system(size: 30))
                .foregroundStyle(HighContrastTint.secondaryText)
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)
        } else {
            MemberAvatarView(name: change.authorName, avatarData: authorAvatarData, size: 34)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var authorHeader: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(change.displayAuthorLabel)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                statusBadges
            }
        } else {
            HStack(spacing: 6) {
                Text(change.displayAuthorLabel)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                statusBadges
            }
        }
    }

    @ViewBuilder
    private var statusBadges: some View {
        if change.isCurrent {
            Text("Current")
                .font(.caption.weight(.semibold))
                .foregroundStyle(HighContrastTint.secondaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(Color(.tertiarySystemFill))
                )
        }
        if change.isRestore {
            Text("Restored")
                .font(.caption.weight(.semibold))
                .foregroundStyle(HighContrastTint.secondaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(Color(.tertiarySystemFill))
                )
        }
    }

    @ViewBuilder
    private var diffStatsLabel: some View {
        if change.isInitialCreation {
            Text("Created note")
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
        } else if change.addedLines == 0 && change.removedLines == 0 {
            Text(change.isRestore ? "Restored earlier version" : "Updated")
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
        } else {
            HStack(spacing: 6) {
                if change.addedLines > 0 {
                    Text("+\(change.addedLines)")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(DiffPalette.addedText)
                        .accessibilityLabel("\(change.addedLines) \(change.addedLines == 1 ? "line" : "lines") added")
                }
                if change.removedLines > 0 {
                    Text("−\(change.removedLines)")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(DiffPalette.removedText)
                        .accessibilityLabel("\(change.removedLines) \(change.removedLines == 1 ? "line" : "lines") removed")
                }
            }
        }
    }
}

struct NoteChangeDetailView: View {
    enum DisplayMode: String, CaseIterable, Identifiable {
        case diff = "Changes"
        case full = "Full Note"

        var id: String { rawValue }
    }

    let change: NoteChangeEntry
    var authorAvatarData: Data? = nil
    let noteTitle: String
    let isLocked: Bool
    let onRestore: (String) throws -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var displayMode: DisplayMode
    @State private var confirmsRestore = false
    @State private var restoreError: String?

    init(
        change: NoteChangeEntry,
        authorAvatarData: Data? = nil,
        noteTitle: String,
        isLocked: Bool,
        onRestore: @escaping (String) throws -> Void
    ) {
        self.change = change
        self.authorAvatarData = authorAvatarData
        self.noteTitle = noteTitle
        self.isLocked = isLocked
        self.onRestore = onRestore
        _displayMode = State(initialValue: change.isInitialCreation ? .full : .diff)
    }

    private var hunks: [NoteDiffHunk] {
        NoteLineDiff.hunks(from: change.previousMarkdown, to: change.markdown, contextLines: 2)
    }

    private var navigationTitleText: String {
        if change.isCurrent {
            return "Current Version"
        }
        guard let date = change.timestamp else { return "Earlier Version" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private var fullTimestampText: String {
        guard let date = change.timestamp else { return "Earlier" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                metadataCard

                Picker("Display Mode", selection: $displayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("change-view-mode-picker")

                if displayMode == .diff {
                    diffContent
                } else {
                    fullNoteContent
                }

                if !change.isCurrent && dynamicTypeSize.isAccessibilitySize {
                    restoreControl
                        .padding(.top, 8)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if !change.isCurrent && !dynamicTypeSize.isAccessibilitySize {
                restoreBar
            }
        }
        .confirmationDialog(
            "Restore this version?",
            isPresented: $confirmsRestore,
            titleVisibility: .visible
        ) {
            Button("Restore Version") {
                performRestore()
            }
            .accessibilityIdentifier("confirm-restore-version-button")
        } message: {
            Text("This replaces “\(noteTitle)” with the version from \(fullTimestampText). Your current version stays in Changes.")
        }
        .alert(
            "Couldn’t restore version",
            isPresented: Binding(
                get: { restoreError != nil },
                set: { if !$0 { restoreError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { restoreError = nil }
        } message: {
            Text(restoreError ?? "Please try again.")
        }
    }

    private var metadataCard: some View {
        HStack(alignment: .center, spacing: 12) {
            if change.isFolderSync {
                Image(systemName: "folder.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(width: 38, height: 38)
                    .accessibilityHidden(true)
            } else if change.isAgentEdit {
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 38, height: 38)
                    .background(Color.accentColor.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
            } else {
                MemberAvatarView(name: change.authorName, avatarData: authorAvatarData, size: 38)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(change.displayAuthorLabel)
                    .font(.headline)
                    .foregroundStyle(.primary)

                if dynamicTypeSize.isAccessibilitySize {
                    Text(fullTimestampText)
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                    Text(change.changeSummaryText)
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else {
                    Text("\(fullTimestampText) · \(change.changeSummaryText)")
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("change-detail-metadata")
    }

    @ViewBuilder
    private var diffContent: some View {
        if hunks.isEmpty {
            VStack(spacing: 8) {
                Text("No text differences in this version.")
                    .font(.body)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(hunks) { hunk in
                    if hunk.skippedBeforeCount > 0 {
                        Text("\(hunk.skippedBeforeCount) unchanged \(hunk.skippedBeforeCount == 1 ? "line" : "lines")")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 8)
                            .background(Color(.tertiarySystemGroupedBackground))
                    }

                    ForEach(hunk.lines) { line in
                        diffLineRow(line)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .accessibilityIdentifier("change-diff-view")
        }
    }

    private func diffLineRow(_ line: NoteDiffLine) -> some View {
        let marker: String
        let markerColor: Color
        let background: Color
        let voiceOverPrefix: String

        switch line.kind {
        case .added:
            marker = "+"
            markerColor = DiffPalette.addedText
            background = DiffPalette.addedBackground(for: colorScheme)
            voiceOverPrefix = "Added: "
        case .removed:
            marker = "−"
            markerColor = DiffPalette.removedText
            background = DiffPalette.removedBackground(for: colorScheme)
            voiceOverPrefix = "Removed: "
        case .context:
            marker = " "
            markerColor = HighContrastTint.secondaryText
            background = .clear
            voiceOverPrefix = ""
        }

        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(marker)
                .font(.callout.monospaced().weight(.semibold))
                .foregroundStyle(markerColor)
                .frame(minWidth: 14, alignment: .center)
                .accessibilityHidden(true)

            Text(line.text.isEmpty ? " " : line.text)
                .font(.callout)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(background)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(voiceOverPrefix + (line.text.isEmpty ? "blank line" : line.text))
    }

    @ViewBuilder
    private var fullNoteContent: some View {
        let doc = NoteDocument(change.markdown)
        let summaryProperties = Self.displayProperties(for: doc)
        VStack(alignment: .leading, spacing: 12) {
            if !summaryProperties.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Properties")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .textCase(.uppercase)

                    ForEach(summaryProperties, id: \.key) { prop in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(prop.key)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(HighContrastTint.secondaryText)
                            Text(prop.value)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
            }

            let bodyText = doc.body.trimmingCharacters(in: .whitespacesAndNewlines)
            VStack(alignment: .leading, spacing: 0) {
                if bodyText.isEmpty {
                    Text("Empty note")
                        .font(.body)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(doc.body)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .accessibilityIdentifier("change-full-note-view")
        }
    }

    private static func displayProperties(for doc: NoteDocument) -> [NoteDocument.Property] {
        var items: [NoteDocument.Property] = []
        if let due = doc.dueDateString, !due.isEmpty {
            items.append(NoteDocument.Property(key: "Due", value: due))
        }
        if let date = doc.calendarDateString, !date.isEmpty {
            items.append(NoteDocument.Property(key: "Date", value: date))
        }
        if let range = doc.dateRangeString, !range.isEmpty {
            items.append(NoteDocument.Property(key: "Date range", value: range))
        }
        if let assigned = doc.assignedTo, !assigned.isEmpty {
            items.append(NoteDocument.Property(key: "Assigned to", value: HouseholdMember.fallbackName(for: assigned)))
        }
        if let created = doc.createdBy, !created.isEmpty {
            items.append(NoteDocument.Property(key: "Created by", value: HouseholdMember.fallbackName(for: created)))
        }
        if doc.isPinned {
            items.append(NoteDocument.Property(key: "Pinned", value: "Yes"))
        }
        if doc.isLocked {
            items.append(NoteDocument.Property(key: "Locked", value: "Yes"))
            if let lockedBy = doc.lockedBy {
                items.append(NoteDocument.Property(key: "Locked by", value: HouseholdMember.fallbackName(for: lockedBy)))
            }
        }
        items.append(contentsOf: doc.customProperties)
        return items
    }

    private var restoreBar: some View {
        VStack(spacing: 0) {
            Divider()
            restoreControl
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .background(.bar)
    }

    @ViewBuilder
    private var restoreControl: some View {
        if isLocked {
            Label("Unlock this note to restore a previous version", systemImage: "lock.fill")
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
                .frame(maxWidth: .infinity, minHeight: 44)
                .multilineTextAlignment(.center)
        } else {
            Button {
                confirmsRestore = true
            } label: {
                Label("Restore This Version", systemImage: "arrow.uturn.backward")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.spitiAccent)
            .accessibilityIdentifier("restore-version-button")
        }
    }

    private func performRestore() {
        do {
            try onRestore(change.markdown)
            let feedback = UINotificationFeedbackGenerator()
            feedback.prepare()
            feedback.notificationOccurred(.success)
        } catch {
            restoreError = "Couldn’t restore this version. Please try again."
        }
    }
}
