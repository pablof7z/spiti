import SpitiPluginKit
import SwiftUI
import UIKit

// MARK: - Native Checklist Section & Row

struct SegmentedChecklistSection: View {
    let items: [SegmentedChecklistItem]
    let store: WorkspaceStore
    let parentPath: String
    let accent: Color
    var appearance: AppearanceSettings = .default
    let allowsChecklistEditing: Bool
    let allowsDocumentEditing: Bool
    let focusedItemID: UUID?
    let itemFocusTokens: [UUID: Int]
    @Binding var activeField: SegmentedNoteEditor.ActiveField?
    @Binding var quickNoteDraft: String
    @Binding var revealedSwipeRow: UUID?
    @State private var confirmsRemoval: UUID?
    @Binding var duePickerItemID: UUID?
    @Binding var duePickerDate: Date

    let displayTitleForItem: (SegmentedChecklistItem) -> String
    let dueDateForItem: (SegmentedChecklistItem) -> Date?
    let assignedReferenceForItem: (SegmentedChecklistItem) -> String?
    let previewForItem: (SegmentedChecklistItem) -> String?
    let onToggle: (UUID) -> Void
    let onTitleChange: (UUID, String) -> Void
    let onFocusItem: (UUID) -> Void
    let onReturnKey: (UUID) -> Void
    let onBackspaceWhenEmpty: (UUID) -> Void
    let onMoveFocus: (UUID, Int) -> Void
    let toolbarActions: SegmentedEditorToolbarActions
    var toolbarSuppressionSession: SegmentedEditorSession? = nil
    var documentUndoManager: UndoManager? = nil
    let onSetDueDate: (UUID, Date?) -> Void
    let onSelectMention: (UUID, HouseholdMember) -> Void
    let onSetAssignee: (UUID, HouseholdMember?) -> Void
    let onIndent: (UUID, Int) -> Void
    let onReorder: (UUID, UUID) -> Void
    let onDelete: (UUID) -> Void
    let onOpenItemPage: (UUID) -> Void
    let onOpenLink: (String) -> Void

    var body: some View {
        let linkMetadataTick = store.linkMetadataTick
        let linkPresentationRevision = store.pluginHost.linkPresentationInvalidator.revision
        VStack(spacing: 4) {
            ForEach(items) { item in
                let isFocused = focusedItemID == item.id && allowsChecklistEditing
                let resolvedLinkedNote = item.linkTarget.flatMap { store.linkedNoteSummary($0, from: parentPath) }
                let effectiveItem: SegmentedChecklistItem = {
                    guard let linkedChecked = resolvedLinkedNote?.checkedProperty,
                          linkedChecked != item.isChecked else { return item }
                    var copy = item
                    copy.isChecked = linkedChecked
                    return copy
                }()
                let title = resolvedLinkedNote?.title ?? displayTitleForItem(effectiveItem)
                let due = dueDateForItem(effectiveItem)
                let assignedReference = assignedReferenceForItem(effectiveItem)
                let preview = previewForItem(effectiveItem)

                SegmentedChecklistRow(
                    item: effectiveItem,
                    resolvedLinkedNote: resolvedLinkedNote,
                    parentPath: parentPath,
                    linkMetadataTick: linkMetadataTick,
                    linkPresentationRevision: linkPresentationRevision,
                    dueDate: due,
                    assignedReference: assignedReference,
                    roster: store.roster,
                    storeID: ObjectIdentifier(store),
                    preview: preview,
                    accent: accent,
                    appearance: appearance,
                    allowsChecklistEditing: allowsChecklistEditing,
                    allowsDocumentEditing: allowsDocumentEditing,
                    isFocused: isFocused,
                    focusToken: itemFocusTokens[item.id] ?? 0,
                    activeField: $activeField,
                    quickNoteDraft: $quickNoteDraft,
                    isShowingDuePicker: Binding(
                        get: { duePickerItemID == item.id },
                        set: { showing in duePickerItemID = showing ? item.id : nil }
                    ),
                    duePickerDate: $duePickerDate,
                    resolveLinkPresentation: { store.linkPresentation(for: $0, from: parentPath) },
                    onToggle: { onToggle(item.id) },
                    onTitleChange: { onTitleChange(item.id, $0) },
                    onFocus: {
                        revealedSwipeRow = nil
                        onFocusItem(item.id)
                    },
                    onReturnKey: { onReturnKey(item.id) },
                    onBackspaceWhenEmpty: { onBackspaceWhenEmpty(item.id) },
                    onMoveFocus: { onMoveFocus(item.id, $0) },
                    toolbarActions: toolbarActions,
                    toolbarSuppressionSession: toolbarSuppressionSession,
                    documentUndoManager: documentUndoManager,
                    onSetDueDate: { onSetDueDate(item.id, $0) },
                    onSelectMention: { onSelectMention(item.id, $0) },
                    onSetAssignee: { onSetAssignee(item.id, $0) },
                    onIndent: { onIndent(item.id, $0) },
                    onOpenItemPage: { onOpenItemPage(item.id) },
                    onOpenLink: onOpenLink
                )
                .modifier(ChecklistReorderModifier(
                    item: effectiveItem,
                    title: title,
                    accent: accent,
                    isEnabled: allowsChecklistEditing,
                    onReorder: onReorder
                ))
                .modifier(ChecklistSwipeModifier(
                    isEnabled: allowsChecklistEditing,
                    revealedRow: $revealedSwipeRow,
                    onOpen: { onOpenItemPage(item.id) },
                    onRemove: { confirmsRemoval = item.id }
                ))
                .id(item.id)
                .contextMenu {
                    if allowsChecklistEditing || resolvedLinkedNote != nil {
                        Button {
                            onOpenItemPage(item.id)
                        } label: {
                            Label("Details", systemImage: "info.circle")
                        }
                    }

                    if allowsChecklistEditing {
                        Button {
                            onToggle(item.id)
                        } label: {
                            Label(
                                effectiveItem.isChecked ? "Mark as Incomplete" : "Mark as Completed",
                                systemImage: effectiveItem.isChecked ? "circle" : "checkmark.circle"
                            )
                        }

                        Menu {
                            Button("Today") { onSetDueDate(item.id, Date()) }
                            Button("Tomorrow") {
                                onSetDueDate(item.id, Calendar.current.date(byAdding: .day, value: 1, to: Date()))
                            }
                            Button("Next Week") {
                                onSetDueDate(item.id, Calendar.current.date(byAdding: .day, value: 7, to: Date()))
                            }
                            Divider()
                            Button {
                                duePickerDate = due ?? Date()
                                duePickerItemID = item.id
                            } label: {
                                Label("Choose Date…", systemImage: "calendar")
                            }
                            if due != nil {
                                Divider()
                                Button(role: .destructive) {
                                    onSetDueDate(item.id, nil)
                                } label: {
                                    Label("Clear Date", systemImage: "xmark.circle")
                                }
                            }
                        } label: {
                            Label("Due Date", systemImage: "calendar")
                        }

                        Button {
                            onIndent(item.id, item.indentLevel > 0 ? -1 : 1)
                        } label: {
                            Label(
                                item.indentLevel > 0 ? "Outdent Item" : "Indent Item",
                                systemImage: item.indentLevel > 0 ? "arrow.left.to.line" : "arrow.right.to.line"
                            )
                        }

                        Divider()

                        Button(role: .destructive) {
                            onDelete(item.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .confirmationDialog("Remove to-do?", isPresented: Binding(
            get: { confirmsRemoval != nil },
            set: { if !$0 { confirmsRemoval = nil } }
        ), titleVisibility: .visible, presenting: confirmsRemoval) { itemID in
            Button("Remove", role: .destructive) { onDelete(itemID) }
        }
    }
}

private struct ChecklistSwipeModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var revealedRow: UUID?
    let onOpen: () -> Void
    let onRemove: () -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.modifier(DocumentRowSwipeActions(revealedRow: $revealedRow, onOpen: onOpen, onRemove: onRemove))
        } else {
            content
        }
    }
}

private struct ChecklistReorderModifier: ViewModifier {
    let item: SegmentedChecklistItem
    let title: String
    let accent: Color
    let isEnabled: Bool
    let onReorder: (UUID, UUID) -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .draggable(item.id.uuidString) {
                    HStack(spacing: 10) {
                        Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(item.isChecked ? accent : .secondary)
                        Text(title.isEmpty ? "Item" : title)
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .dropDestination(for: String.self) { dropped, _ in
                    guard let raw = dropped.first, let draggedID = UUID(uuidString: raw) else { return false }
                    onReorder(draggedID, item.id)
                    return true
                }
        } else {
            content
        }
    }
}

private struct SegmentedChecklistRow: View {
    let item: SegmentedChecklistItem
    let resolvedLinkedNote: WorkspaceEntrySummary?
    let parentPath: String
    let linkMetadataTick: Int
    let linkPresentationRevision: Int
    let dueDate: Date?
    let assignedReference: String?
    let roster: HouseholdRoster?
    let storeID: ObjectIdentifier
    let preview: String?
    let accent: Color
    var appearance: AppearanceSettings = .default
    let allowsChecklistEditing: Bool
    let allowsDocumentEditing: Bool
    let isFocused: Bool
    let focusToken: Int
    @Binding var activeField: SegmentedNoteEditor.ActiveField?
    @Binding var quickNoteDraft: String
    @Binding var isShowingDuePicker: Bool
    @Binding var duePickerDate: Date

    let resolveLinkPresentation: (String) -> PluginLinkPresentation?
    let onToggle: () -> Void
    let onTitleChange: (String) -> Void
    let onFocus: () -> Void
    let onReturnKey: () -> Void
    let onBackspaceWhenEmpty: () -> Void
    let onMoveFocus: (Int) -> Void
    let toolbarActions: SegmentedEditorToolbarActions
    var toolbarSuppressionSession: SegmentedEditorSession? = nil
    var documentUndoManager: UndoManager? = nil
    let onSetDueDate: (Date?) -> Void
    let onSelectMention: (HouseholdMember) -> Void
    let onSetAssignee: (HouseholdMember?) -> Void
    let onIndent: (Int) -> Void
    let onOpenItemPage: () -> Void
    let onOpenLink: (String) -> Void

    @State private var showsAssigneePicker = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var rowContent: ChecklistRowContent {
        if let resolvedLinkedNote {
            return .linkedNoteTitle(resolvedLinkedNote.title)
        }
        return .inlineMarkdown(item.toInlineMarkdown())
    }

    private var editingText: String {
        resolvedLinkedNote?.title ?? item.toInlineMarkdown()
    }

    private var assignedMember: String? {
        guard let assignedReference else { return nil }
        if let roster, let member = roster.member(for: assignedReference) {
            return member.choiceLabel(in: roster)
        }
        return HouseholdMember.fallbackName(for: assignedReference)
    }

    private static let dueFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        return df
    }()

    private var dueDisplayText: String? {
        guard let dueDate else { return nil }
        let cal = Calendar.current
        if cal.isDateInToday(dueDate) { return "Today" }
        if cal.isDateInTomorrow(dueDate) { return "Tomorrow" }
        return Self.dueFormatter.string(from: dueDate)
    }

    private var isOverdueOrToday: Bool {
        guard let dueDate else { return false }
        let cal = Calendar.current
        return cal.isDateInToday(dueDate) || dueDate < cal.startOfDay(for: Date())
    }

    private var matchingMentionMembers: [HouseholdMember] {
        guard isFocused, let rosterMembers = roster?.choices, !rosterMembers.isEmpty else { return [] }
        let currentText = editingText
        let ns = currentText as NSString
        guard let regex = try? NSRegularExpression(pattern: #"(?:^|\s)@([^\s@#]*)$"#),
              let match = regex.firstMatch(in: currentText, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return [] }
        let query = ns.substring(with: match.range(at: 1)).lowercased()
        if query.isEmpty { return rosterMembers }
        return rosterMembers.filter { $0.name.lowercased().contains(query) }
    }

    var body: some View {
        ChecklistItemRow(
            isChecked: item.isChecked,
            indentLevel: item.indentLevel,
            accent: accent,
            isEditable: allowsChecklistEditing,
            isFocused: isFocused,
            hasLinkedNote: resolvedLinkedNote != nil,
            openAccessibilityLabel: "Open \(resolvedLinkedNote?.title ?? item.title)",
            onToggle: onToggle,
            onOpenDetails: onOpenItemPage
        ) {
            if isFocused && allowsChecklistEditing {
                ZStack(alignment: .topLeading) {
                    if editingText.isEmpty {
                        Text("To-do")
                            .font(AppearanceTypography.swiftUIFont(
                                for: appearance.bodyFont,
                                textStyle: .body,
                                fontSize: appearance.fontSize
                            ))
                            .foregroundStyle(Color(uiColor: .placeholderText))
                            .allowsHitTesting(false)
                    }
                    ChecklistTitleTextView(
                        text: Binding(
                            get: { editingText },
                            set: { onTitleChange($0) }
                        ),
                        isChecked: item.isChecked,
                        isEditable: allowsChecklistEditing,
                        allowsDocumentEditing: allowsDocumentEditing,
                        appearance: appearance,
                        focusToken: focusToken,
                        onBeginEditing: onFocus,
                        onReturn: onReturnKey,
                        onBackspaceWhenEmpty: onBackspaceWhenEmpty,
                        onMoveFocus: onMoveFocus,
                        toolbarActions: toolbarActions,
                        toolbarSuppressionSession: toolbarSuppressionSession,
                        documentUndoManager: documentUndoManager
                    )
                }
                .padding(.top, 10)
            } else {
                ChecklistRowTextView(
                    content: rowContent,
                    isStrikethrough: item.isChecked,
                    appearance: appearance,
                    accentColor: accent,
                    roster: roster,
                    storeID: storeID,
                    sourcePath: parentPath,
                    linkMetadataTick: linkMetadataTick,
                    linkPresentationRevision: linkPresentationRevision,
                    resolveLinkPresentation: resolveLinkPresentation,
                    onOpenLink: onOpenLink,
                    onTapNonLink: allowsChecklistEditing
                        ? onFocus
                        : (resolvedLinkedNote != nil ? onOpenItemPage : nil)
                )
                .padding(.top, 10)
            }

            if let preview, !isFocused {
                Text(preview)
                    .font(AppearanceTypography.swiftUIFont(for: appearance.bodyFont, textStyle: .subheadline, fontSize: appearance.fontSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if dueDisplayText != nil || assignedMember != nil {
                ChecklistItemMetadataRow(
                    dueText: dueDisplayText,
                    isDueEmphasized: isOverdueOrToday,
                    assigneeLabel: assignedMember
                )
            }
        } focusedContent: {
            if !matchingMentionMembers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(matchingMentionMembers) { member in
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                onSelectMention(member)
                            } label: {
                                Label(member.name, systemImage: "person.circle.fill")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(accent.opacity(0.14), in: Capsule())
                                    .foregroundStyle(accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            EditorInlineTextField(
                text: $quickNoteDraft,
                placeholder: "Add Note",
                font: UIFont.preferredFont(forTextStyle: .subheadline),
                textColor: .secondaryLabel,
                isFocused: Binding(
                    get: { activeField == .quickNote(item.id) },
                    set: { focused in
                        if focused {
                            activeField = .quickNote(item.id)
                        } else if activeField == .quickNote(item.id) {
                            activeField = nil
                        }
                    }
                ),
                documentUndoManager: nil
            )
            .padding(.top, 2)

            HStack(spacing: 10) {
                SegmentedQuickPill(
                    icon: "calendar",
                    isActive: dueDate != nil,
                    activeTint: .red,
                    accessibility: "Due Date",
                    action: {
                        UISelectionFeedbackGenerator().selectionChanged()
                        duePickerDate = dueDate ?? Date()
                        if horizontalSizeClass == .regular {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                        isShowingDuePicker = true
                    }
                )
                .accessibilityValue(dueDisplayText ?? "No due date")

                SegmentedQuickPill(
                    icon: "at",
                    isActive: assignedReference != nil,
                    activeTint: accent,
                    accessibility: "Assignee",
                    action: { showsAssigneePicker = true }
                )
                .accessibilityValue(assignedMember ?? "Unassigned")

                SegmentedQuickPill(
                    icon: item.indentLevel > 0 ? "decrease.indent" : "increase.indent",
                    isActive: item.indentLevel > 0,
                    activeTint: accent,
                    accessibility: item.indentLevel > 0 ? "Outdent" : "Indent",
                    action: { onIndent(item.indentLevel > 0 ? -1 : 1) }
                )

                Spacer()
            }
            .padding(.top, 8)
            .padding(.bottom, 6)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
        .popover(isPresented: $isShowingDuePicker, arrowEdge: .top) {
            SegmentedDueDatePicker(
                selectedDate: $duePickerDate,
                hasExistingDue: dueDate != nil,
                accent: accent,
                isPopover: horizontalSizeClass == .regular,
                onSelectDate: { picked in
                    isShowingDuePicker = false
                    onSetDueDate(picked)
                }
            )
            .presentationCompactAdaptation(.sheet)
        }
        .sheet(isPresented: $showsAssigneePicker) {
            NavigationStack {
                List {
                    assigneeChoice("Unassigned", isSelected: assignedReference == nil, member: nil)
                    if let roster {
                        ForEach(roster.choices) { member in
                            assigneeChoice(
                                member.choiceLabel(in: roster),
                                isSelected: roster.member(for: assignedReference ?? "")?.id == member.id,
                                member: member
                            )
                        }
                    }
                }
                .navigationTitle("Assignee")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showsAssigneePicker = false }
                    }
                }
                .tint(accent)
            }
        }
    }

    private func assigneeChoice(_ title: String, isSelected: Bool, member: HouseholdMember?) -> some View {
        Button {
            showsAssigneePicker = false
            onSetAssignee(member)
        } label: {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct ChecklistItemMetadataRow: View {
    let dueText: String?
    let isDueEmphasized: Bool
    var assigneeLabel: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            if let dueText {
                Label(dueText, systemImage: "calendar")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isDueEmphasized ? HighContrastTint.overdueText : .secondary)
            }
            if let assigneeLabel {
                Label(assigneeLabel, systemImage: "person")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 1)
    }
}

/// Shared checklist row presentation used by both `SegmentedChecklistSection` and `TodosView`.
struct ChecklistItemRow<Title: View, FocusedContent: View>: View {
    let isChecked: Bool
    let indentLevel: Int
    let accent: Color
    let isEditable: Bool
    let isFocused: Bool
    let hasLinkedNote: Bool
    let openAccessibilityLabel: String
    var checkboxAccessibilityLabel: String? = nil
    var checkboxAccessibilityID: String? = nil
    var detailsAccessibilityID: String? = nil
    let onToggle: () -> Void
    let onOpenDetails: () -> Void
    @ViewBuilder let title: () -> Title
    @ViewBuilder let focusedContent: () -> FocusedContent

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var indentPadding: CGFloat {
        CGFloat(min(indentLevel, 4)) * (typeSize.isAccessibilitySize ? 12 : 24)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                checkboxView
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    title()
                    if isFocused {
                        focusedContent()
                    }
                }
                .padding(.bottom, 8)

                Spacer(minLength: 4)

                if hasLinkedNote && !isFocused {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onOpenDetails()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(openAccessibilityLabel)
                    .padding(.top, 2)
                    .padding(.trailing, 4)
                } else if isFocused {
                    detailsButton
                }
            }
            .padding(.leading, indentPadding)
            .padding(.horizontal, isFocused ? 6 : 10)
            .background(
                Group {
                    if isFocused {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            .shadow(color: .black.opacity(0.08), radius: 12, x: 0, y: 4)
                    } else {
                        Color.clear
                    }
                }
            )
            .padding(.horizontal, isFocused ? 10 : 0)

            if !isFocused {
                Divider()
                    .padding(.leading, 58 + indentPadding)
                    .opacity(0.5)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: isFocused)
    }

    @ViewBuilder
    private var checkboxView: some View {
        let base = SegmentedCircularCheckbox(
            isChecked: isChecked,
            tint: accent,
            isEnabled: isEditable,
            action: onToggle
        )
        if let checkboxAccessibilityLabel, let checkboxAccessibilityID {
            base
                .accessibilityLabel(checkboxAccessibilityLabel)
                .accessibilityIdentifier(checkboxAccessibilityID)
        } else if let checkboxAccessibilityLabel {
            base
                .accessibilityLabel(checkboxAccessibilityLabel)
        } else if let checkboxAccessibilityID {
            base
                .accessibilityIdentifier(checkboxAccessibilityID)
        } else {
            base
        }
    }

    @ViewBuilder
    private var detailsButton: some View {
        let base = Button {
            onOpenDetails()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 19))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Details")
        .padding(.trailing, 4)

        if let detailsAccessibilityID {
            base.accessibilityIdentifier(detailsAccessibilityID)
        } else {
            base
        }
    }
}

struct SegmentedCircularCheckbox: View {
    let isChecked: Bool
    let tint: Color
    let isEnabled: Bool
    let action: () -> Void

    @State private var pulse = false

    var body: some View {
        Button {
            guard isEnabled else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.65)) {
                pulse = true
                action()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                    pulse = false
                }
            }
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(isChecked ? tint : Color(uiColor: .tertiaryLabel), lineWidth: 1.75)
                    .frame(width: 22, height: 22)

                if isChecked {
                    Circle()
                        .fill(tint)
                        .frame(width: 22, height: 22)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))

                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(tint == Color.accentColor ? Color(.systemBackground) : .white)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .scaleEffect(pulse ? 1.16 : 1.0)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(isChecked ? "Completed" : "Not completed")
    }
}

struct SegmentedDueDatePicker: View {
    @Binding var selectedDate: Date
    let hasExistingDue: Bool
    let accent: Color
    let isPopover: Bool
    let onSelectDate: (Date?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if typeSize.isAccessibilitySize {
                        DatePicker("Due Date", selection: $selectedDate, displayedComponents: .date)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                    } else {
                        DatePicker("Due Date", selection: $selectedDate, displayedComponents: .date)
                            .datePickerStyle(.graphical)
                            .labelsHidden()
                    }
                }
                Section {
                    Button("Today") { onSelectDate(Date()) }
                    Button("Tomorrow") { selectDate(daysFromToday: 1) }
                    Button("Next Week") { selectDate(daysFromToday: 7) }
                    if hasExistingDue {
                        Button("Clear Date", role: .destructive) { onSelectDate(nil) }
                    }
                }
            }
            .navigationTitle("Due Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onSelectDate(selectedDate) }
                        .buttonStyle(.glassProminent)
                }
            }
            .tint(accent)
        }
        .frame(width: isPopover ? 380 : nil, height: isPopover ? 540 : nil)
    }

    private func selectDate(daysFromToday: Int) {
        if let date = Calendar.current.date(byAdding: .day, value: daysFromToday, to: Date()) {
            onSelectDate(date)
        }
    }
}

struct SegmentedQuickPill: View {
    let icon: String
    let isActive: Bool
    let activeTint: Color
    let accessibility: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isActive ? activeTint : .primary)
                .frame(width: 36, height: 36)
                .background(
                    isActive ? activeTint.opacity(0.14) : Color(uiColor: .secondarySystemFill),
                    in: Circle()
                )
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
    }
}

// MARK: - Backspace-Aware Checklist Title View

private final class BackspaceAwareUITextView: UITextView {
    var onDeleteWhenEmpty: (() -> Void)?
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    weak var documentUndoManager: UndoManager?
    var pendingFocusOnMoveToWindow = false

    override var undoManager: UndoManager? { documentUndoManager ?? super.undoManager }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && pendingFocusOnMoveToWindow && isEditable {
            pendingFocusOnMoveToWindow = false
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isEditable else { return }
                self.becomeFirstResponder()
                let end = (self.text as NSString).length
                self.selectedRange = NSRange(location: end, length: 0)
            }
        }
    }

    private func isCaretOnFirstVisualLine() -> Bool {
        guard textStorage.length > 0 else { return true }
        layoutManager.ensureLayout(for: textContainer)
        guard layoutManager.numberOfGlyphs > 0 else { return true }
        let loc = min(selectedRange.location, max(0, textStorage.length - 1))
        let glyphIdx = layoutManager.glyphIndexForCharacter(at: loc)
        var firstRange = NSRange(location: 0, length: 0)
        _ = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstRange)
        return glyphIdx < NSMaxRange(firstRange)
    }

    private func isCaretOnLastVisualLine() -> Bool {
        guard textStorage.length > 0 else { return true }
        if selectedRange.location >= textStorage.length {
            return true
        }
        layoutManager.ensureLayout(for: textContainer)
        let totalGlyphs = layoutManager.numberOfGlyphs
        guard totalGlyphs > 0 else { return true }
        let lastGlyph = totalGlyphs - 1
        var lastRange = NSRange(location: 0, length: 0)
        _ = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: &lastRange)
        let caretGlyph = min(layoutManager.glyphIndexForCharacter(at: selectedRange.location), lastGlyph)
        return caretGlyph >= lastRange.location
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if isEditable,
           presses.count == 1,
           markedTextRange == nil,
           let key = presses.first?.key,
           key.modifierFlags.intersection([.command, .control, .alternate, .shift]).isEmpty {
            if key.keyCode == .keyboardDeleteOrBackspace, (text ?? "").isEmpty {
                onDeleteWhenEmpty?()
                return
            }
            if selectedRange.length == 0 {
                if key.keyCode == .keyboardUpArrow, isCaretOnFirstVisualLine() {
                    onMoveUp?()
                    return
                }
                if key.keyCode == .keyboardDownArrow, isCaretOnLastVisualLine() {
                    onMoveDown?()
                    return
                }
            }
        }
        super.pressesBegan(presses, with: event)
    }

    override func deleteBackward() {
        if (text ?? "").isEmpty {
            onDeleteWhenEmpty?()
            return
        }
        super.deleteBackward()
    }
}

private struct ChecklistTitleTextView: UIViewRepresentable {
    @Binding var text: String
    let isChecked: Bool
    let isEditable: Bool
    let allowsDocumentEditing: Bool
    var appearance: AppearanceSettings = .default
    let focusToken: Int
    let onBeginEditing: () -> Void
    let onReturn: () -> Void
    let onBackspaceWhenEmpty: () -> Void
    let onMoveFocus: (Int) -> Void
    let toolbarActions: SegmentedEditorToolbarActions
    var toolbarSuppressionSession: SegmentedEditorSession? = nil
    var documentUndoManager: UndoManager? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = BackspaceAwareUITextView()
        tv.documentUndoManager = documentUndoManager
        tv.accessibilityIdentifier = "checklist-title-editor"
        tv.delegate = context.coordinator
        tv.font = AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize)
        tv.adjustsFontForContentSizeCategory = true
        tv.returnKeyType = .next
        tv.backgroundColor = .clear
        tv.isScrollEnabled = false
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainerInset = .zero
        tv.isEditable = isEditable
        tv.isSelectable = isEditable
        tv.isUserInteractionEnabled = isEditable
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        #if targetEnvironment(macCatalyst)
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.spellCheckingType = .no
        tv.inlinePredictionType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        #endif
        tv.onDeleteWhenEmpty = { [weak coord = context.coordinator] in
            coord?.parent.onBackspaceWhenEmpty()
        }
        tv.onMoveUp = { [weak coord = context.coordinator] in
            coord?.parent.onMoveFocus(-1)
        }
        tv.onMoveDown = { [weak coord = context.coordinator] in
            coord?.parent.onMoveFocus(1)
        }
        #if !targetEnvironment(macCatalyst)
        let suppressed = toolbarSuppressionSession?.suppressesKeyboardEditingToolbar == true
        tv.inputAccessoryView = (allowsDocumentEditing && !suppressed) ? context.coordinator.makeNativeKeyboardToolbar() : nil
        if let session = toolbarSuppressionSession {
            context.coordinator.bindToolbarSuppression(session: session, textView: tv)
        }
        #endif
        context.coordinator.lastFocusToken = focusToken
        applyStyle(to: tv)
        let end = (text as NSString).length
        tv.selectedRange = NSRange(location: end, length: 0)
        if isEditable {
            if tv.window != nil {
                DispatchQueue.main.async {
                    tv.becomeFirstResponder()
                    let currentEnd = (tv.text as NSString).length
                    tv.selectedRange = NSRange(location: currentEnd, length: 0)
                }
            } else {
                tv.pendingFocusOnMoveToWindow = true
            }
        }
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        if let backspaceTV = uiView as? BackspaceAwareUITextView {
            backspaceTV.documentUndoManager = documentUndoManager
        }
        uiView.isEditable = isEditable
        uiView.isSelectable = isEditable
        uiView.isUserInteractionEnabled = isEditable
        if !isEditable && uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.resignFirstResponder()
            }
        }
        #if !targetEnvironment(macCatalyst)
        if context.coordinator.lastAllowsDocumentEditing != allowsDocumentEditing {
            context.coordinator.lastAllowsDocumentEditing = allowsDocumentEditing
            let suppressed = toolbarSuppressionSession?.suppressesKeyboardEditingToolbar == true
            uiView.inputAccessoryView = (allowsDocumentEditing && !suppressed) ? context.coordinator.makeNativeKeyboardToolbar() : nil
            if uiView.isFirstResponder {
                uiView.reloadInputViews()
            }
        }
        #endif
        let appearanceChanged = context.coordinator.lastAppearance != appearance
        if (!uiView.isFirstResponder && uiView.text != text) || context.coordinator.lastChecked != isChecked || appearanceChanged {
            applyStyle(to: uiView)
        }
        context.coordinator.lastChecked = isChecked
        context.coordinator.lastAppearance = appearance

        if focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            if isEditable {
                DispatchQueue.main.async {
                    uiView.becomeFirstResponder()
                    let end = (uiView.text as NSString).length
                    uiView.selectedRange = NSRange(location: end, length: 0)
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let rawWidth = proposal.width ?? 300
        let width = rawWidth.isFinite ? max(1, rawWidth) : 300
        let currentText = uiView.text ?? ""
        if let cached = context.coordinator.cachedHeight(forWidth: width, text: currentText, appearance: appearance) {
            return CGSize(width: width, height: cached)
        }
        if abs(uiView.textContainer.size.width - width) > 0.25
            || uiView.textContainer.size.height != .greatestFiniteMagnitude {
            uiView.textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        }
        uiView.layoutManager.ensureLayout(for: uiView.textContainer)
        let used = uiView.layoutManager.usedRect(for: uiView.textContainer)
        let height = max(24, ceil(used.height))
        context.coordinator.recordMeasuredHeight(height, forWidth: width, text: currentText, appearance: appearance)
        return CGSize(width: width, height: height)
    }

    fileprivate func applyStyle(to tv: UITextView, text overrideText: String? = nil) {
        let value = overrideText ?? text
        let font = AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: isChecked ? UIColor.secondaryLabel : UIColor.label
        ]
        if isChecked {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attrs[.strikethroughColor] = UIColor.secondaryLabel
        }
        let sel = tv.selectedRange
        let styled = NSMutableAttributedString(string: value, attributes: attrs)
        if !isChecked {
            for span in WorkspaceHashtags.spans(in: value) {
                styled.addAttribute(.foregroundColor, value: HashtagColor.foreground(for: span.tag), range: span.range)
            }
        }
        tv.attributedText = styled
        tv.typingAttributes = attrs
        if tv.isFirstResponder {
            let maxLoc = (value as NSString).length
            let clampedLoc = min(sel.location, maxLoc)
            let clampedLen = min(sel.length, maxLoc - clampedLoc)
            tv.selectedRange = NSRange(location: clampedLoc, length: clampedLen)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ChecklistTitleTextView
        var lastFocusToken: Int = 0
        var lastChecked: Bool = false
        var lastAppearance: AppearanceSettings
        var lastAllowsDocumentEditing: Bool
        private var lastMeasuredText: String?
        private var lastMeasuredAppearance: AppearanceSettings?
        private var cachedHeightByRoundedWidth: [Int: CGFloat] = [:]
        #if !targetEnvironment(macCatalyst)
        private weak var toolbarSuppressionSession: SegmentedEditorSession?
        private var toolbarSuppressionToken: UUID?

        @MainActor
        func bindToolbarSuppression(session: SegmentedEditorSession, textView: UITextView) {
            if toolbarSuppressionSession === session, toolbarSuppressionToken != nil {
                return
            }
            if let oldSession = toolbarSuppressionSession, let oldToken = toolbarSuppressionToken {
                oldSession.unregisterKeyboardToolbarSuppressionObserver(oldToken)
            }
            toolbarSuppressionSession = session
            toolbarSuppressionToken = session.registerKeyboardToolbarSuppressionObserver { [weak self, weak textView] suppressed in
                guard let self, let textView else { return }
                textView.inputAccessoryView = (self.parent.allowsDocumentEditing && !suppressed)
                    ? self.makeNativeKeyboardToolbar()
                    : nil
                if textView.isFirstResponder {
                    textView.reloadInputViews()
                }
            }
        }

        deinit {
            if let session = toolbarSuppressionSession, let token = toolbarSuppressionToken {
                Task { @MainActor in
                    session.unregisterKeyboardToolbarSuppressionObserver(token)
                }
            }
        }
        #endif

        init(_ parent: ChecklistTitleTextView) {
            self.parent = parent
            self.lastChecked = parent.isChecked
            self.lastAppearance = parent.appearance
            self.lastAllowsDocumentEditing = parent.allowsDocumentEditing
        }

        func cachedHeight(forWidth width: CGFloat, text: String, appearance: AppearanceSettings) -> CGFloat? {
            guard lastMeasuredText == text, lastMeasuredAppearance == appearance else { return nil }
            return cachedHeightByRoundedWidth[Int(width.rounded())]
        }

        func recordMeasuredHeight(_ height: CGFloat, forWidth width: CGFloat, text: String, appearance: AppearanceSettings) {
            if lastMeasuredText != text || lastMeasuredAppearance != appearance {
                cachedHeightByRoundedWidth.removeAll(keepingCapacity: true)
                lastMeasuredText = text
                lastMeasuredAppearance = appearance
            }
            cachedHeightByRoundedWidth[Int(width.rounded())] = height
        }

        #if !targetEnvironment(macCatalyst)
        func makeNativeKeyboardToolbar() -> ScrollingKeyboardToolbar {
            let state = SegmentedToolbarState(
                allowsDocumentEditing: parent.allowsDocumentEditing,
                heading: .body,
                isInChecklist: true,
                isBullet: false,
                canFormatProse: false
            )
            let actions = SegmentedEditorToolbarActions(
                onHeading: { [weak self] level in
                    self?.parent.toolbarActions.onHeading(level)
                },
                onToggleBold: { [weak self] in
                    self?.parent.toolbarActions.onToggleBold()
                },
                onToggleChecklist: { [weak self] in
                    self?.parent.toolbarActions.onToggleChecklist()
                },
                onToggleBullet: { [weak self] in
                    self?.parent.toolbarActions.onToggleBullet()
                },
                onCreatePage: { [weak self] in
                    self?.parent.toolbarActions.onCreatePage()
                },
                onAttach: { [weak self] action in
                    self?.parent.toolbarActions.onAttach(action)
                },
                canTakePhoto: parent.toolbarActions.canTakePhoto
            )
            return ScrollingKeyboardToolbar.makeEditorToolbar(state: state, actions: actions)
        }
        #endif

        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.onBeginEditing()
        }

        func textViewDidChange(_ textView: UITextView) {
            let current = textView.text ?? ""
            parent.text = current
            guard textView.markedTextRange == nil else { return }
            parent.applyStyle(to: textView, text: current)
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text == "\n" || text == "\r" {
                parent.onReturn()
                return false
            }
            if text.contains("\n") || text.contains("\r") {
                let sanitized = text
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                let current = (textView.text ?? "") as NSString
                let updated = current.replacingCharacters(in: range, with: sanitized)
                textView.text = updated
                let nextLoc = range.location + (sanitized as NSString).length
                textView.selectedRange = NSRange(location: nextLoc, length: 0)
                textViewDidChange(textView)
                return false
            }
            return true
        }
    }
}

// The document is a single ScrollView on iOS 26. Keep its editable rows in place
// and reveal the action behind the row without taking over vertical scrolling.
struct DocumentRowSwipeActions: ViewModifier {
    @Binding var revealedRow: UUID?
    var onOpen: (() -> Void)? = nil
    let onRemove: () -> Void

    @State private var rowID = UUID()
    @State private var edge: HorizontalEdge = .trailing
    @State private var drag: CGFloat?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let actionWidth: CGFloat = 76
    private var direction: CGFloat { layoutDirection == .leftToRight ? 1 : -1 }
    private var restingOffset: CGFloat {
        revealedRow == rowID ? (edge == .leading ? actionWidth : -actionWidth) : 0
    }

    func body(content: Content) -> some View {
        let offset = drag ?? restingOffset
        content
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .background(Color(uiColor: .systemBackground))
            .gesture(RowHorizontalPan { phase, translation in
                let translation = translation * direction
                let minimum = -actionWidth
                let maximum = onOpen == nil ? 0 : actionWidth
                let target = min(maximum, max(minimum, restingOffset + translation))
                switch phase {
                case .began, .changed:
                    if revealedRow != rowID { revealedRow = nil }
                    drag = target
                case .ended:
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        edge = target > 0 ? .leading : .trailing
                        revealedRow = abs(target) >= actionWidth / 2 ? rowID : nil
                        drag = nil
                    }
                default:
                    drag = nil
                }
            })
            .offset(x: offset * direction)
            .background(alignment: offset > 0 ? .leading : .trailing) {
                if offset > 0, let onOpen {
                    actionButton("Open", icon: "arrow.up.right", color: .spitiAccent, action: onOpen)
                } else if offset < 0 {
                    actionButton("Remove", icon: "trash", color: .red, action: onRemove)
                }
            }
            .clipped()
            .accessibilityAction(named: Text("Remove"), onRemove)
            .accessibilityActions {
                if let onOpen { Button("Open", action: onOpen) }
            }
    }

    private func actionButton(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button {
            revealedRow = nil
            action()
        } label: {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .tint(color)
        .frame(width: actionWidth)
        .frame(maxHeight: .infinity)
        .accessibilityLabel(title)
        .accessibilityHidden(revealedRow != rowID)
    }
}

private struct RowHorizontalPan: UIGestureRecognizerRepresentable {
    let update: (UIGestureRecognizer.State, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.allowedScrollTypesMask = .continuous
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        update(recognizer.state, recognizer.translation(in: recognizer.view).x)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let window = pan.view?.window else { return false }
            let speed = pan.velocity(in: window)
            let translation = pan.translation(in: window)
            let isHorizontal = abs(speed.x) > abs(speed.y) * 1.2
                || (speed == .zero && abs(translation.x) > abs(translation.y) * 1.2)
            guard isHorizontal else { return false }
            #if targetEnvironment(macCatalyst)
            return true
            #else
            let startX = pan.location(in: window).x - translation.x
            return startX > 28 && startX < window.bounds.width - 28
            #endif
        }
    }
}

private final class DocumentUndoUITextField: UITextField {
    weak var documentUndoManager: UndoManager?

    override var undoManager: UndoManager? { documentUndoManager ?? super.undoManager }
}

/// Shared single-line `UITextField` wrapper for inline editor fields (quick-note draft, table cells).
/// Pass `documentUndoManager: session.undoManager` for document-mutating fields, or `nil` for local drafts.
struct EditorInlineTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var font: UIFont = UIFont.preferredFont(forTextStyle: .subheadline)
    var textColor: UIColor = .label
    var textAlignment: NSTextAlignment = .natural
    var returnKeyType: UIReturnKeyType = .default
    @Binding var isFocused: Bool
    var documentUndoManager: UndoManager? = nil
    var onSubmit: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = DocumentUndoUITextField()
        tf.documentUndoManager = documentUndoManager
        tf.delegate = context.coordinator
        tf.placeholder = placeholder
        tf.font = font
        tf.textColor = textColor
        tf.textAlignment = textAlignment
        tf.returnKeyType = returnKeyType
        tf.adjustsFontForContentSizeCategory = true
        tf.borderStyle = .none
        tf.backgroundColor = .clear
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        #if targetEnvironment(macCatalyst)
        tf.autocorrectionType = .no
        tf.autocapitalizationType = .none
        tf.spellCheckingType = .no
        tf.inlinePredictionType = .no
        tf.smartQuotesType = .no
        tf.smartDashesType = .no
        tf.smartInsertDeleteType = .no
        #endif
        tf.text = text
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        if let docTF = uiView as? DocumentUndoUITextField {
            docTF.documentUndoManager = documentUndoManager
        }
        if uiView.font != font { uiView.font = font }
        if uiView.textColor != textColor { uiView.textColor = textColor }
        if uiView.textAlignment != textAlignment { uiView.textAlignment = textAlignment }
        if uiView.returnKeyType != returnKeyType { uiView.returnKeyType = returnKeyType }
        if !context.coordinator.isSyncing && uiView.text != text {
            uiView.text = text
        }
        if isFocused && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                if self.isFocused && !uiView.isFirstResponder {
                    uiView.becomeFirstResponder()
                }
            }
        } else if !isFocused && uiView.isFirstResponder {
            DispatchQueue.main.async {
                if !self.isFocused && uiView.isFirstResponder {
                    uiView.resignFirstResponder()
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        let intrinsic = uiView.intrinsicContentSize
        let width = proposal.width ?? intrinsic.width
        return CGSize(width: width, height: max(20, ceil(intrinsic.height)))
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: EditorInlineTextField
        var isSyncing = false

        init(_ parent: EditorInlineTextField) {
            self.parent = parent
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if let onSubmit = parent.onSubmit {
                onSubmit()
                return false
            }
            return true
        }

        @objc func textDidChange(_ textField: UITextField) {
            isSyncing = true
            parent.text = textField.text ?? ""
            isSyncing = false
        }
    }
}
