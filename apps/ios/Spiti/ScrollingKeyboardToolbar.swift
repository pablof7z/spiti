import SwiftUI
import UIKit

/// Single source of truth for editor formatting toolbar labels, symbols, and active states
/// shared across SwiftUI (`SegmentedEditorToolbarModifier`) and UIKit (`ScrollingKeyboardToolbar`).
enum SegmentedEditorToolbarSpec {
    struct HeadingOption: Equatable, Identifiable {
        let level: SegmentedHeadingLevel
        let title: String

        var id: String { title }
    }

    static let headingLevels: [HeadingOption] = [
        HeadingOption(level: .h1, title: "Heading 1"),
        HeadingOption(level: .h2, title: "Heading 2"),
        HeadingOption(level: .h3, title: "Heading 3"),
    ]
    static let bodyOption = HeadingOption(level: .body, title: "Body")

    static let textStyleTitle = "Aa"
    static let textStyleAccessibilityLabel = "Text Style"
    static let boldSymbol = "bold"
    static let boldAccessibilityLabel = "Bold"
    static let bulletSymbol = "list.bullet"
    static let bulletAccessibilityLabel = "Bullet List"
    static let createPageSymbol = "doc.badge.plus"
    static let createPageAccessibilityLabel = "Create Page from Selection"
    static let attachSymbol = "paperclip"
    static let attachAccessibilityLabel = "Attach"

    static func isHeadingActive(_ level: SegmentedHeadingLevel, in state: SegmentedToolbarState) -> Bool {
        !state.isInChecklist && state.heading == level
    }

    static func checklistSymbol(for state: SegmentedToolbarState) -> String {
        state.isInChecklist ? "checklist.checked" : "checklist"
    }

    static func checklistAccessibilityLabel(for state: SegmentedToolbarState) -> String {
        state.isInChecklist ? "Turn off checklist" : "Turn on checklist"
    }

    static func isBulletActive(in state: SegmentedToolbarState) -> Bool {
        !state.isInChecklist && state.isBullet
    }
}

enum EditorAttachmentAction {
    case photoLibrary
    case takePhoto
    case recordVoiceNote
    case chooseFile
}

struct SegmentedEditorToolbarActions {
    let onHeading: (SegmentedHeadingLevel) -> Void
    let onToggleBold: () -> Void
    let onToggleChecklist: () -> Void
    let onToggleBullet: () -> Void
    let onCreatePage: () -> Void
    let onAttach: (EditorAttachmentAction) -> Void
    let canTakePhoto: Bool

    @MainActor
    static func forSession(
        _ session: SegmentedEditorSession,
        canTakePhoto: Bool = false,
        onAttach: @escaping (EditorAttachmentAction) -> Void
    ) -> SegmentedEditorToolbarActions {
        SegmentedEditorToolbarActions(
            onHeading: { session.applyHeading($0) },
            onToggleBold: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if session.focusedProseID != nil {
                    session.proseAction = .toggleBold
                }
            },
            onToggleChecklist: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                session.toggleChecklistMode()
            },
            onToggleBullet: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if session.isInChecklist {
                    session.breakOutOfChecklistIntoProse(asBullet: true)
                } else if session.focusedProseID != nil {
                    session.proseAction = .toggleBullet
                }
            },
            onCreatePage: { session.createPageFromCurrentContext() },
            onAttach: onAttach,
            canTakePhoto: canTakePhoto
        )
    }
}

#if !targetEnvironment(macCatalyst)
/// Keeps the native toolbar wide enough for its items, even when the keyboard is narrower,
/// and provides the shared `SegmentedToolbarState`-driven formatting accessory bar.
final class ScrollingKeyboardToolbar: UIScrollView {
    private let toolbar = UIToolbar()
    private var editorControls: EditorControls?

    private struct EditorControls {
        let actions: SegmentedEditorToolbarActions
        let aaButton: UIBarButtonItem
        let boldButton: UIBarButtonItem
        let checklistButton: UIBarButtonItem
        let bulletButton: UIBarButtonItem
        let pageButton: UIBarButtonItem
        let attachButton: UIBarButtonItem
    }

    var toolbarItems: [UIBarButtonItem] {
        toolbar.items ?? []
    }

    init(items: [UIBarButtonItem]) {
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
        autoresizingMask = .flexibleWidth
        contentInsetAdjustmentBehavior = .never
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false

        toolbar.items = items + [.flexibleSpace()]
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toolbar)

        let fillAvailableWidth = toolbar.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor)
        fillAvailableWidth.priority = .defaultHigh
        // Allow room for the system's item spacing and glass group margins.
        let minimumWidth = CGFloat(items.count) * 64 + 24
        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
            toolbar.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            toolbar.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor),
            toolbar.widthAnchor.constraint(greaterThanOrEqualToConstant: minimumWidth),
            fillAvailableWidth
        ])
    }

    static func makeEditorToolbar(
        state: SegmentedToolbarState,
        actions: SegmentedEditorToolbarActions
    ) -> ScrollingKeyboardToolbar {
        let aaButton = UIBarButtonItem(title: SegmentedEditorToolbarSpec.textStyleTitle, menu: nil)
        aaButton.accessibilityLabel = SegmentedEditorToolbarSpec.textStyleAccessibilityLabel

        let boldButton = UIBarButtonItem(
            primaryAction: UIAction(image: UIImage(systemName: SegmentedEditorToolbarSpec.boldSymbol)) { _ in
                actions.onToggleBold()
            }
        )
        boldButton.accessibilityLabel = SegmentedEditorToolbarSpec.boldAccessibilityLabel

        let checklistButton = UIBarButtonItem(
            primaryAction: UIAction(image: UIImage(systemName: SegmentedEditorToolbarSpec.checklistSymbol(for: state))) { _ in
                actions.onToggleChecklist()
            }
        )

        let bulletButton = UIBarButtonItem(
            primaryAction: UIAction(image: UIImage(systemName: SegmentedEditorToolbarSpec.bulletSymbol)) { _ in
                actions.onToggleBullet()
            }
        )
        bulletButton.accessibilityLabel = SegmentedEditorToolbarSpec.bulletAccessibilityLabel

        let pageButton = UIBarButtonItem(
            primaryAction: UIAction(image: UIImage(systemName: SegmentedEditorToolbarSpec.createPageSymbol)) { _ in
                actions.onCreatePage()
            }
        )
        pageButton.accessibilityLabel = SegmentedEditorToolbarSpec.createPageAccessibilityLabel

        var attachActions: [UIAction] = [
            UIAction(title: "Photo Library", image: UIImage(systemName: "photo.on.rectangle")) { _ in
                actions.onAttach(.photoLibrary)
            }
        ]
        if actions.canTakePhoto {
            attachActions.append(
                UIAction(title: "Take Photo", image: UIImage(systemName: "camera")) { _ in
                    actions.onAttach(.takePhoto)
                }
            )
        }
        attachActions.append(
            UIAction(title: "Record Voice Note", image: UIImage(systemName: "mic")) { _ in
                actions.onAttach(.recordVoiceNote)
            }
        )
        attachActions.append(
            UIAction(title: "Choose File", image: UIImage(systemName: "doc")) { _ in
                actions.onAttach(.chooseFile)
            }
        )
        let attachButton = UIBarButtonItem(
            image: UIImage(systemName: SegmentedEditorToolbarSpec.attachSymbol),
            menu: UIMenu(title: "", children: attachActions)
        )
        attachButton.accessibilityLabel = SegmentedEditorToolbarSpec.attachAccessibilityLabel

        let bar = ScrollingKeyboardToolbar(items: [
            aaButton,
            boldButton,
            checklistButton,
            bulletButton,
            pageButton,
            attachButton,
        ])
        bar.editorControls = EditorControls(
            actions: actions,
            aaButton: aaButton,
            boldButton: boldButton,
            checklistButton: checklistButton,
            bulletButton: bulletButton,
            pageButton: pageButton,
            attachButton: attachButton
        )
        bar.update(state: state)
        return bar
    }

    func update(state: SegmentedToolbarState) {
        guard let controls = editorControls else { return }

        let headingActions = SegmentedEditorToolbarSpec.headingLevels.map { option in
            UIAction(
                title: option.title,
                state: SegmentedEditorToolbarSpec.isHeadingActive(option.level, in: state) ? .on : .off
            ) { _ in
                controls.actions.onHeading(option.level)
            }
        }
        let bodyOption = SegmentedEditorToolbarSpec.bodyOption
        let bodySection = UIMenu(options: .displayInline, children: [
            UIAction(
                title: bodyOption.title,
                state: SegmentedEditorToolbarSpec.isHeadingActive(bodyOption.level, in: state) ? .on : .off
            ) { _ in
                controls.actions.onHeading(bodyOption.level)
            }
        ])
        controls.aaButton.menu = UIMenu(title: "", children: headingActions + [bodySection])
        controls.aaButton.isSelected = !state.isInChecklist && state.heading != .body

        controls.boldButton.isEnabled = state.canFormatProse

        controls.checklistButton.image = UIImage(systemName: SegmentedEditorToolbarSpec.checklistSymbol(for: state))
        controls.checklistButton.accessibilityLabel = SegmentedEditorToolbarSpec.checklistAccessibilityLabel(for: state)
        controls.checklistButton.isSelected = state.isInChecklist

        controls.bulletButton.isSelected = SegmentedEditorToolbarSpec.isBulletActive(in: state)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 44)
    }
}
#endif
