import SwiftUI
import SpitiDesignSystem
import UIKit
import SpitiCore

private final class EmojiPreferredTextField: UITextField {
    override var textInputContextIdentifier: String? { "" }

    override var textInputMode: UITextInputMode? {
        for mode in UITextInputMode.activeInputModes {
            if mode.primaryLanguage == "emoji" {
                return mode
            }
        }
        return super.textInputMode
    }
}

private struct EmojiKeyboardInput: UIViewRepresentable {
    @Environment(\.dynamicTypeSize) private var typeSize
    let onPickedEmoji: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPickedEmoji: onPickedEmoji)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = EmojiPreferredTextField()
        tf.accessibilityLabel = "Tap an emoji on your keyboard"
        tf.font = .preferredFont(forTextStyle: .title2)
        tf.adjustsFontForContentSizeCategory = true
        tf.textAlignment = .center
        tf.borderStyle = .none
        tf.backgroundColor = .clear
        tf.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            tf.becomeFirstResponder()
        }
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.onPickedEmoji = onPickedEmoji
        uiView.placeholder = typeSize.isAccessibilitySize ? "Emoji" : "Tap an emoji on your keyboard"
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: max(44, uiView.intrinsicContentSize.height))
    }

    final class Coordinator: NSObject {
        var onPickedEmoji: (String) -> Void

        init(onPickedEmoji: @escaping (String) -> Void) {
            self.onPickedEmoji = onPickedEmoji
        }

        @objc func changed(_ tf: UITextField) {
            let trimmed = (tf.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = trimmed.last {
                let candidate = String(last)
                if NoteDocument.isEmoji(candidate) {
                    onPickedEmoji(candidate)
                }
            }
            tf.text = ""
        }
    }
}

struct PageIconButton: View {
    let text: String?
    var image: UIImage?
    var allowsEditing = true
    var minimumTapSize: CGFloat?
    let action: () -> Void

    var body: some View {
        if allowsEditing {
            Button(action: action) {
                icon
                    .frame(minWidth: minimumTapSize, minHeight: minimumTapSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(text == nil && image == nil ? "Add page icon" : "Change page icon")
        } else {
            icon.accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var icon: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 34, height: 34)
        } else if let text {
            Text(text)
                .font(.system(size: 30))
        } else {
            Image(systemName: "face.smiling")
                .font(.system(size: 20))
                .foregroundStyle(.tertiary)
                .frame(width: 34, height: 34)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(.tertiary)
                )
        }
    }
}

extension MarkdownInputTextView {
    func applyLeadingIconExclusionSize(_ size: CGSize) -> Bool {
        guard appliedLeadingIconExclusionSize != size else { return false }
        appliedLeadingIconExclusionSize = size
        textContainer.exclusionPaths = (size.width > 0 && size.height > 0)
            ? [UIBezierPath(rect: CGRect(origin: .zero, size: size))]
            : []
        if !titlePlaceholderLabel.isHidden {
            titlePlaceholderLabel.frame.origin = CGPoint(x: textContainerInset.left + size.width, y: textContainerInset.top)
        }
        return true
    }

    func updateTitlePlaceholder(visible: Bool, font: UIFont) {
        if titlePlaceholderLabel.superview == nil { addSubview(titlePlaceholderLabel) }
        titlePlaceholderLabel.font = font
        titlePlaceholderLabel.isHidden = !visible
        guard visible else { return }
        titlePlaceholderLabel.sizeToFit()
        titlePlaceholderLabel.frame.origin = CGPoint(x: textContainerInset.left + appliedLeadingIconExclusionSize.width, y: textContainerInset.top)
    }
}

struct NoteIconEditor: View {
    let currentIcon: String?
    let onSave: (String?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .title2) private var quickIconSize: CGFloat = 22
    @State private var issue: String?

    private let quickIcons = [
        "🏠", "📋", "📌", "✅", "🛒", "📅", "💡", "🛠️",
        "✈️", "🎄", "🎁", "🍽️", "🚗", "💰", "🏥", "📚",
        "💻", "🎯", "🌱", "🐾", "❤️", "⭐️", "🔥", "🎉"
    ]

    init(icon: String?, onSave: @escaping (String?) throws -> Void) {
        self.currentIcon = icon
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    EmojiKeyboardInput { picked in
                        commit(picked)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, 16)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("note-emoji-field")

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)], spacing: 10) {
                        ForEach(quickIcons, id: \.self) { icon in
                            Button {
                                commit(icon)
                            } label: {
                                Text(icon)
                                    .font(.system(size: min(quickIconSize, 30)))
                                    .frame(width: 44, height: 44)
                                    .background(
                                        currentIcon == icon ? Color(uiColor: .tertiarySystemFill) : .clear,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let issue {
                        Text(issue)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.never)
            .navigationTitle("Icon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if currentIcon != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Remove", role: .destructive) {
                            commit(nil)
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func commit(_ icon: String?) {
        do {
            try onSave(icon)
            dismiss()
        } catch {
            issue = error.localizedDescription
        }
    }
}
