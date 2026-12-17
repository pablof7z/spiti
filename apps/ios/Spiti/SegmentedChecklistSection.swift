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
    #if targetEnvironment(macCatalyst)
    @Binding var activeField: SegmentedNoteEditor.ActiveField?
    #else
    @FocusState.Binding var activeField: SegmentedNoteEditor.ActiveField?
    #endif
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
    let onSetDueDate: (UUID, Date?) -> Void
    let onSelectMention: (UUID, HouseholdMember) -> Void
    let onSetAssignee: (UUID, HouseholdMember?) -> Void
    let onIndent: (UUID, Int) -> Void
    let onReorder: (UUID, UUID) -> Void
    let onDelete: (UUID) -> Void
    let onOpenItemPage: (UUID) -> Void

    var body: some View {
        VStack(spacing: 4) {
            ForEach(items) { item in
                let isFocused = focusedItemID == item.id && allowsChecklistEditing
                let title = displayTitleForItem(item)
                let due = dueDateForItem(item)
                let assignedReference = assignedReferenceForItem(item)
                let preview = previewForItem(item)

                SegmentedChecklistRow(
                    item: item,
                    displayTitle: title,
                    dueDate: due,
                    assignedReference: assignedReference,
                    roster: store.roster,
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
                    onSetDueDate: { onSetDueDate(item.id, $0) },
                    onSelectMention: { onSelectMention(item.id, $0) },
                    onSetAssignee: { onSetAssignee(item.id, $0) },
                    onIndent: { onIndent(item.id, $0) },
                    onOpenItemPage: { onOpenItemPage(item.id) }
                )
                .modifier(ChecklistReorderModifier(
                    item: item,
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
                    if allowsChecklistEditing || item.linkTarget != nil {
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
                                item.isChecked ? "Mark as Incomplete" : "Mark as Completed",
                                systemImage: item.isChecked ? "circle" : "checkmark.circle"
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
    let displayTitle: String
    let dueDate: Date?
    let assignedReference: String?
    let roster: HouseholdRoster?
    let preview: String?
    let accent: Color
    var appearance: AppearanceSettings = .default
    let allowsChecklistEditing: Bool
    let allowsDocumentEditing: Bool
    let isFocused: Bool
    let focusToken: Int
    #if targetEnvironment(macCatalyst)
    @Binding var activeField: SegmentedNoteEditor.ActiveField?
    #else
    @FocusState.Binding var activeField: SegmentedNoteEditor.ActiveField?
    #endif
    @Binding var quickNoteDraft: String
    @Binding var isShowingDuePicker: Bool
    @Binding var duePickerDate: Date

    let onToggle: () -> Void
    let onTitleChange: (String) -> Void
    let onFocus: () -> Void
    let onReturnKey: () -> Void
    let onBackspaceWhenEmpty: () -> Void
    let onMoveFocus: (Int) -> Void
    let toolbarActions: SegmentedEditorToolbarActions
    let onSetDueDate: (Date?) -> Void
    let onSelectMention: (HouseholdMember) -> Void
    let onSetAssignee: (HouseholdMember?) -> Void
    let onIndent: (Int) -> Void
    let onOpenItemPage: () -> Void

    @State private var showsAssigneePicker = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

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
        let ns = displayTitle as NSString
        guard let regex = try? NSRegularExpression(pattern: #"(?:^|\s)@([^\s@#]*)$"#),
              let match = regex.firstMatch(in: displayTitle, range: NSRange(location: 0, length: ns.length)),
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
            hasLinkedNote: item.linkTarget != nil,
            openAccessibilityLabel: "Open \(item.title)",
            onToggle: onToggle,
            onOpenDetails: onOpenItemPage
        ) {
            ChecklistTitleTextField(
                text: Binding(
                    get: { displayTitle },
                    set: { onTitleChange($0) }
                ),
                placeholder: "To-do",
                isChecked: item.isChecked,
                isEditable: allowsChecklistEditing,
                allowsDocumentEditing: allowsDocumentEditing,
                appearance: appearance,
                focusToken: focusToken,
                onBeginEditing: onFocus,
                onReturn: onReturnKey,
                onBackspaceWhenEmpty: onBackspaceWhenEmpty,
                onMoveFocus: onMoveFocus,
                toolbarActions: toolbarActions
            )
            .disabled(!allowsChecklistEditing)
            .padding(.top, 10)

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

            #if targetEnvironment(macCatalyst)
            MacPlainQuickNoteTextField(
                text: $quickNoteDraft,
                placeholder: "Add Note",
                isFocused: Binding(
                    get: { activeField == .quickNote(item.id) },
                    set: { focused in
                        if focused {
                            activeField = .quickNote(item.id)
                        } else if activeField == .quickNote(item.id) {
                            activeField = nil
                        }
                    }
                )
            )
            .padding(.top, 2)
            #else
            TextField("Add Note", text: $quickNoteDraft)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .focused($activeField, equals: .quickNote(item.id))
                .padding(.top, 2)
            #endif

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

// MARK: - Backspace-Aware Checklist Title Field

private final class BackspaceAwareUITextField: UITextField {
    var onDeleteWhenEmpty: (() -> Void)?
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    var pendingFocusOnMoveToWindow = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && pendingFocusOnMoveToWindow && isEnabled {
            pendingFocusOnMoveToWindow = false
            DispatchQueue.main.async { [weak self] in
                self?.becomeFirstResponder()
            }
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleMoveUp))
        up.wantsPriorityOverSystemBehavior = true
        let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleMoveDown))
        down.wantsPriorityOverSystemBehavior = true
        return [up, down]
    }

    @objc private func handleMoveUp() {
        onMoveUp?()
    }

    @objc private func handleMoveDown() {
        onMoveDown?()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.count == 1,
           (text ?? "").isEmpty,
           let key = presses.first?.key,
           key.keyCode == .keyboardDeleteOrBackspace,
           key.modifierFlags.intersection([.command, .control, .alternate, .shift]).isEmpty {
            onDeleteWhenEmpty?()
            return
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

private struct ChecklistTitleTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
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

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = BackspaceAwareUITextField()
        tf.delegate = context.coordinator
        tf.placeholder = placeholder
        tf.font = AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize)
        tf.adjustsFontForContentSizeCategory = true
        tf.returnKeyType = .next
        tf.borderStyle = .none
        tf.backgroundColor = .clear
        tf.isEnabled = isEditable
        tf.isUserInteractionEnabled = isEditable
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
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        tf.onDeleteWhenEmpty = { [weak coord = context.coordinator] in
            coord?.parent.onBackspaceWhenEmpty()
        }
        tf.onMoveUp = { [weak coord = context.coordinator] in
            coord?.parent.onMoveFocus(-1)
        }
        tf.onMoveDown = { [weak coord = context.coordinator] in
            coord?.parent.onMoveFocus(1)
        }
        #if !targetEnvironment(macCatalyst)
        tf.inputAccessoryView = allowsDocumentEditing ? context.coordinator.makeNativeKeyboardToolbar() : nil
        #endif
        context.coordinator.lastFocusToken = focusToken
        applyStyle(to: tf)
        if focusToken > 0 && isEditable {
            if tf.window != nil {
                DispatchQueue.main.async {
                    tf.becomeFirstResponder()
                }
            } else {
                tf.pendingFocusOnMoveToWindow = true
            }
        }
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        uiView.isEnabled = isEditable
        uiView.isUserInteractionEnabled = isEditable
        if !isEditable && uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.resignFirstResponder()
            }
        }
        #if !targetEnvironment(macCatalyst)
        if context.coordinator.lastAllowsDocumentEditing != allowsDocumentEditing {
            context.coordinator.lastAllowsDocumentEditing = allowsDocumentEditing
            uiView.inputAccessoryView = allowsDocumentEditing ? context.coordinator.makeNativeKeyboardToolbar() : nil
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
                    let end = uiView.endOfDocument
                    uiView.selectedTextRange = uiView.textRange(from: end, to: end)
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let height = max(24, uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        return CGSize(width: width, height: height)
    }

    fileprivate func applyStyle(to tf: UITextField, text overrideText: String? = nil) {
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
        let sel = tf.selectedTextRange
        let styled = NSMutableAttributedString(string: value, attributes: attrs)
        if !isChecked {
            for span in WorkspaceHashtags.spans(in: value) {
                styled.addAttribute(.foregroundColor, value: HashtagColor.foreground(for: span.tag), range: span.range)
            }
        }
        tf.attributedText = styled
        if tf.isFirstResponder, let sel {
            tf.selectedTextRange = sel
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: ChecklistTitleTextField
        var lastFocusToken: Int = 0
        var lastChecked: Bool = false
        var lastAppearance: AppearanceSettings
        var lastAllowsDocumentEditing: Bool

        init(_ parent: ChecklistTitleTextField) {
            self.parent = parent
            self.lastChecked = parent.isChecked
            self.lastAppearance = parent.appearance
            self.lastAllowsDocumentEditing = parent.allowsDocumentEditing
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

        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.onBeginEditing()
        }

        @objc func textDidChange(_ textField: UITextField) {
            let current = textField.text ?? ""
            parent.text = current
            guard textField.markedTextRange == nil else { return }
            parent.applyStyle(to: textField, text: current)
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onReturn()
            return false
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

#if targetEnvironment(macCatalyst)
/// Native single-line quick-note input on Mac Catalyst with all system text substitutions disabled.
private struct MacPlainQuickNoteTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.delegate = context.coordinator
        tf.placeholder = placeholder
        tf.font = UIFont.preferredFont(forTextStyle: .subheadline)
        tf.textColor = .secondaryLabel
        tf.adjustsFontForContentSizeCategory = true
        tf.borderStyle = .none
        tf.backgroundColor = .clear
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.autocorrectionType = .no
        tf.autocapitalizationType = .none
        tf.spellCheckingType = .no
        tf.inlinePredictionType = .no
        tf.smartQuotesType = .no
        tf.smartDashesType = .no
        tf.smartInsertDeleteType = .no
        tf.text = text
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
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
        var parent: MacPlainQuickNoteTextField
        var isSyncing = false

        init(_ parent: MacPlainQuickNoteTextField) {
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

        @objc func textDidChange(_ textField: UITextField) {
            isSyncing = true
            parent.text = textField.text ?? ""
            isSyncing = false
        }
    }
}
#endif
