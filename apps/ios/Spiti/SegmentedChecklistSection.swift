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
    @FocusState.Binding var activeField: SegmentedNoteEditor.ActiveField?
    @Binding var quickNoteDraft: String
    @Binding var duePickerItemID: UUID?
    @Binding var duePickerDate: Date

    let displayTitleForItem: (SegmentedChecklistItem) -> String
    let dueDateForItem: (SegmentedChecklistItem) -> Date?
    let assignedMemberForItem: (SegmentedChecklistItem) -> String?
    let previewForItem: (SegmentedChecklistItem) -> String?
    let onToggle: (UUID) -> Void
    let onTitleChange: (UUID, String) -> Void
    let onFocusItem: (UUID) -> Void
    let onReturnKey: (UUID) -> Void
    let onBackspaceWhenEmpty: (UUID) -> Void
    let onMoveFocus: (UUID, Int) -> Void
    let onToolbarHeading: (SegmentedHeadingLevel) -> Void
    let onToolbarToggleChecklist: () -> Void
    let onToolbarToggleBullet: () -> Void
    let onToolbarCreatePage: () -> Void
    let onToolbarInsertPhoto: () -> Void
    let onToolbarDismiss: () -> Void
    let onSetDueDate: (UUID, Date?) -> Void
    let onSelectMention: (UUID, HouseholdMember) -> Void
    let onIndent: (UUID, Int) -> Void
    let onReorder: (UUID, UUID) -> Void
    let onDelete: (UUID) -> Void
    let onOpenItemPage: (UUID) -> Void
    let onAddNew: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            ForEach(items) { item in
                let isFocused = focusedItemID == item.id && allowsChecklistEditing
                let title = displayTitleForItem(item)
                let due = dueDateForItem(item)
                let assignedMember = assignedMemberForItem(item)
                let preview = previewForItem(item)

                SegmentedChecklistRow(
                    item: item,
                    displayTitle: title,
                    dueDate: due,
                    assignedMember: assignedMember,
                    rosterMembers: store.roster?.members ?? [],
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
                    onFocus: { onFocusItem(item.id) },
                    onReturnKey: { onReturnKey(item.id) },
                    onBackspaceWhenEmpty: { onBackspaceWhenEmpty(item.id) },
                    onMoveFocus: { onMoveFocus(item.id, $0) },
                    onToolbarHeading: onToolbarHeading,
                    onToolbarToggleChecklist: onToolbarToggleChecklist,
                    onToolbarToggleBullet: onToolbarToggleBullet,
                    onToolbarCreatePage: onToolbarCreatePage,
                    onToolbarInsertPhoto: onToolbarInsertPhoto,
                    onToolbarDismiss: onToolbarDismiss,
                    onSetDueDate: { onSetDueDate(item.id, $0) },
                    onSelectMention: { onSelectMention(item.id, $0) },
                    onIndent: { onIndent(item.id, $0) },
                    onOpenItemPage: { onOpenItemPage(item.id) }
                )
                .id(item.id)
                .modifier(ChecklistReorderModifier(
                    item: item,
                    title: title,
                    accent: accent,
                    isEnabled: allowsChecklistEditing,
                    onReorder: onReorder
                ))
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
                                onFocusItem(item.id)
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
    let assignedMember: String?
    let rosterMembers: [HouseholdMember]
    let preview: String?
    let accent: Color
    var appearance: AppearanceSettings = .default
    let allowsChecklistEditing: Bool
    let allowsDocumentEditing: Bool
    let isFocused: Bool
    let focusToken: Int
    @FocusState.Binding var activeField: SegmentedNoteEditor.ActiveField?
    @Binding var quickNoteDraft: String
    @Binding var isShowingDuePicker: Bool
    @Binding var duePickerDate: Date

    let onToggle: () -> Void
    let onTitleChange: (String) -> Void
    let onFocus: () -> Void
    let onReturnKey: () -> Void
    let onBackspaceWhenEmpty: () -> Void
    let onMoveFocus: (Int) -> Void
    let onToolbarHeading: (SegmentedHeadingLevel) -> Void
    let onToolbarToggleChecklist: () -> Void
    let onToolbarToggleBullet: () -> Void
    let onToolbarCreatePage: () -> Void
    let onToolbarInsertPhoto: () -> Void
    let onToolbarDismiss: () -> Void
    let onSetDueDate: (Date?) -> Void
    let onSelectMention: (HouseholdMember) -> Void
    let onIndent: (Int) -> Void
    let onOpenItemPage: () -> Void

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
        guard isFocused, !rosterMembers.isEmpty else { return [] }
        let ns = displayTitle as NSString
        guard let regex = try? NSRegularExpression(pattern: #"(?:^|\s)@([^\s@#]*)$"#),
              let match = regex.firstMatch(in: displayTitle, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return [] }
        let query = ns.substring(with: match.range(at: 1)).lowercased()
        if query.isEmpty { return rosterMembers }
        return rosterMembers.filter { $0.name.lowercased().contains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                SegmentedCircularCheckbox(isChecked: item.isChecked, tint: accent, isEnabled: allowsChecklistEditing, action: onToggle)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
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
                        onToolbarHeading: onToolbarHeading,
                        onToolbarToggleChecklist: onToolbarToggleChecklist,
                        onToolbarToggleBullet: onToolbarToggleBullet,
                        onToolbarCreatePage: onToolbarCreatePage,
                        onToolbarInsertPhoto: onToolbarInsertPhoto,
                        onToolbarDismiss: onToolbarDismiss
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
                        HStack(spacing: 10) {
                            if let dueText = dueDisplayText {
                                Label(dueText, systemImage: "calendar")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(isOverdueOrToday ? .red : .secondary)
                            }
                            if let assignedMember {
                                Label(assignedMember, systemImage: "person")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 1)
                    }

                    if isFocused {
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

                        TextField("Add Note", text: $quickNoteDraft)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .focused($activeField, equals: .quickNote(item.id))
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
                                    isShowingDuePicker = true
                                }
                            )
                            .popover(isPresented: $isShowingDuePicker, arrowEdge: .top) {
                                SegmentedDueDatePopover(
                                    selectedDate: $duePickerDate,
                                    hasExistingDue: dueDate != nil,
                                    accent: accent,
                                    onSelectDate: { picked in
                                        onSetDueDate(picked)
                                        isShowingDuePicker = false
                                    }
                                )
                                .presentationCompactAdaptation(.popover)
                            }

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
                }
                .padding(.bottom, 8)

                Spacer(minLength: 4)

                if item.linkTarget != nil && !isFocused {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onOpenItemPage()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open \(item.title)")
                    .padding(.top, 2)
                    .padding(.trailing, 4)
                } else if isFocused {
                    Button {
                        onOpenItemPage()
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 19))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Details")
                    .padding(.trailing, 4)
                }
            }
            .padding(.leading, CGFloat(min(item.indentLevel, 4)) * 24)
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
                    .padding(.leading, 58 + CGFloat(min(item.indentLevel, 4)) * 24)
                    .opacity(0.5)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: isFocused)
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
                        .foregroundStyle(.white)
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

struct SegmentedDueDatePopover: View {
    @Binding var selectedDate: Date
    let hasExistingDue: Bool
    let accent: Color
    let onSelectDate: (Date?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                presetChip("Today") { onSelectDate(Date()) }
                presetChip("Tomorrow") {
                    onSelectDate(Calendar.current.date(byAdding: .day, value: 1, to: Date()))
                }
                presetChip("Next Week") {
                    onSelectDate(Calendar.current.date(byAdding: .day, value: 7, to: Date()))
                }
                if hasExistingDue {
                    Button {
                        onSelectDate(nil)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                }
            }

            DatePicker(
                "Due Date",
                selection: $selectedDate,
                displayedComponents: [.date]
            )
            .datePickerStyle(.graphical)
            .tint(accent)
            .onChange(of: selectedDate) { _, newDate in
                onSelectDate(newDate)
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func presetChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(accent.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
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
    let onToolbarHeading: (SegmentedHeadingLevel) -> Void
    let onToolbarToggleChecklist: () -> Void
    let onToolbarToggleBullet: () -> Void
    let onToolbarCreatePage: () -> Void
    let onToolbarInsertPhoto: () -> Void
    let onToolbarDismiss: () -> Void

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
        tf.inputAccessoryView = context.coordinator.makeNativeKeyboardToolbar(allowsDocumentEditing: allowsDocumentEditing)
        #endif
        context.coordinator.textField = tf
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
            context.coordinator.updateKeyboardToolbar(allowsDocumentEditing: allowsDocumentEditing)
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
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let height = max(24, uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        return CGSize(width: width, height: height)
    }

    private func applyStyle(to tf: UITextField) {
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
        let styled = NSMutableAttributedString(string: text, attributes: attrs)
        if !isChecked {
            for span in WorkspaceHashtags.spans(in: text) {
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
        weak var textField: UITextField?
        var lastFocusToken: Int = 0
        var lastChecked: Bool = false
        var lastAppearance: AppearanceSettings
        var lastAllowsDocumentEditing: Bool
        weak var keyboardToolbar: UIToolbar?

        init(_ parent: ChecklistTitleTextField) {
            self.parent = parent
            self.lastChecked = parent.isChecked
            self.lastAppearance = parent.appearance
            self.lastAllowsDocumentEditing = parent.allowsDocumentEditing
        }

        #if !targetEnvironment(macCatalyst)
        func makeNativeKeyboardToolbar(allowsDocumentEditing: Bool) -> UIToolbar {
            let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
            toolbar.sizeToFit()
            self.keyboardToolbar = toolbar
            updateKeyboardToolbar(allowsDocumentEditing: allowsDocumentEditing)
            return toolbar
        }

        func updateKeyboardToolbar(allowsDocumentEditing: Bool) {
            lastAllowsDocumentEditing = allowsDocumentEditing
            guard let toolbar = keyboardToolbar else { return }

            let spacer = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
            let doneButton = UIBarButtonItem(
                barButtonSystemItem: .done,
                target: self,
                action: #selector(toolbarDismiss)
            )

            if allowsDocumentEditing {
                let headingMenu = UIMenu(title: "", children: [
                    UIAction(title: "Heading 1") { [weak self] _ in self?.parent.onToolbarHeading(.h1) },
                    UIAction(title: "Heading 2") { [weak self] _ in self?.parent.onToolbarHeading(.h2) },
                    UIAction(title: "Heading 3") { [weak self] _ in self?.parent.onToolbarHeading(.h3) },
                    UIAction(title: "Body") { [weak self] _ in self?.parent.onToolbarHeading(.body) }
                ])
                let aaButton = UIBarButtonItem(title: "Aa", menu: headingMenu)
                aaButton.accessibilityLabel = "Text Style"
                let checklistButton = UIBarButtonItem(
                    image: UIImage(systemName: "checklist.checked"),
                    style: .plain,
                    target: self,
                    action: #selector(toolbarToggleChecklist)
                )
                checklistButton.accessibilityLabel = "Checklist"
                let bulletButton = UIBarButtonItem(
                    image: UIImage(systemName: "list.bullet"),
                    style: .plain,
                    target: self,
                    action: #selector(toolbarToggleBullet)
                )
                bulletButton.accessibilityLabel = "Bullet List"
                let pageButton = UIBarButtonItem(
                    image: UIImage(systemName: "doc.badge.plus"),
                    style: .plain,
                    target: self,
                    action: #selector(toolbarCreatePage)
                )
                pageButton.accessibilityLabel = "Create Page"
                let photoButton = UIBarButtonItem(
                    image: UIImage(systemName: "photo"),
                    style: .plain,
                    target: self,
                    action: #selector(toolbarInsertPhoto)
                )
                photoButton.accessibilityLabel = "Insert Photo"
                toolbar.items = [aaButton, checklistButton, bulletButton, pageButton, photoButton, spacer, doneButton]
            } else {
                toolbar.items = [spacer, doneButton]
            }

            if textField?.isFirstResponder == true {
                textField?.reloadInputViews()
            }
        }

        @objc private func toolbarToggleChecklist() {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            parent.onToolbarToggleChecklist()
        }

        @objc private func toolbarToggleBullet() {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            parent.onToolbarToggleBullet()
        }

        @objc private func toolbarCreatePage() {
            parent.onToolbarCreatePage()
        }

        @objc private func toolbarInsertPhoto() {
            parent.onToolbarInsertPhoto()
        }

        @objc private func toolbarDismiss() {
            textField?.resignFirstResponder()
            parent.onToolbarDismiss()
        }
        #endif

        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.onBeginEditing()
        }

        @objc func textDidChange(_ textField: UITextField) {
            let current = textField.text ?? ""
            parent.text = current
            guard textField.markedTextRange == nil else { return }
            let sel = textField.selectedTextRange
            let font = AppearanceTypography.uiFont(for: parent.appearance.bodyFont, textStyle: .body, fontSize: parent.appearance.fontSize)
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: parent.isChecked ? UIColor.secondaryLabel : UIColor.label
            ]
            if parent.isChecked {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attrs[.strikethroughColor] = UIColor.secondaryLabel
            }
            let styled = NSMutableAttributedString(string: current, attributes: attrs)
            if !parent.isChecked {
                for span in WorkspaceHashtags.spans(in: current) {
                    styled.addAttribute(.foregroundColor, value: HashtagColor.foreground(for: span.tag), range: span.range)
                }
            }
            textField.attributedText = styled
            if let sel {
                textField.selectedTextRange = sel
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onReturn()
            return false
        }
    }
}
