import SwiftUI
import UIKit

/// Per-pane safe-area banner displayed when the pane's active note lies outside the
/// current multi-root layout's configured roots. Backed by native UIKit `UIButton` and `UILabel` controls.
struct OutOfScopeBannerView: UIViewRepresentable {
    let layoutName: String
    let suggestedRootTitle: String?
    let onAddRoot: () -> Void
    let onSwitchToDefault: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onAddRoot: onAddRoot, onSwitchToDefault: onSwitchToDefault)
    }

    func makeUIView(context: Context) -> BannerContainerView {
        let view = BannerContainerView()
        view.addRootButton.addAction(UIAction { _ in
            context.coordinator.onAddRoot()
        }, for: .primaryActionTriggered)
        view.switchDefaultButton.addAction(UIAction { _ in
            context.coordinator.onSwitchToDefault()
        }, for: .primaryActionTriggered)
        view.configure(layoutName: layoutName, suggestedRootTitle: suggestedRootTitle)
        return view
    }

    func updateUIView(_ uiView: BannerContainerView, context: Context) {
        context.coordinator.onAddRoot = onAddRoot
        context.coordinator.onSwitchToDefault = onSwitchToDefault
        uiView.configure(layoutName: layoutName, suggestedRootTitle: suggestedRootTitle)
    }

    final class Coordinator {
        var onAddRoot: () -> Void
        var onSwitchToDefault: () -> Void

        init(onAddRoot: @escaping () -> Void, onSwitchToDefault: @escaping () -> Void) {
            self.onAddRoot = onAddRoot
            self.onSwitchToDefault = onSwitchToDefault
        }
    }

    final class BannerContainerView: UIView {
        private let iconView = UIImageView(image: UIImage(systemName: "folder.badge.questionmark"))
        private let titleLabel = UILabel()
        let addRootButton = UIButton(configuration: .gray())
        let switchDefaultButton = UIButton(configuration: .plain())
        private let separator = UIView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .secondarySystemBackground
            accessibilityIdentifier = "out-of-scope-banner"

            iconView.tintColor = .secondaryLabel
            iconView.contentMode = .scaleAspectFit
            iconView.setContentHuggingPriority(.required, for: .horizontal)

            titleLabel.font = .preferredFont(forTextStyle: .subheadline)
            titleLabel.textColor = .secondaryLabel
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            var addConfig = UIButton.Configuration.gray()
            addConfig.buttonSize = .small
            addConfig.cornerStyle = .medium
            addRootButton.configuration = addConfig
            addRootButton.accessibilityIdentifier = "out-of-scope-add-root"
            addRootButton.setContentHuggingPriority(.required, for: .horizontal)
            addRootButton.setContentCompressionResistancePriority(.required, for: .horizontal)

            var defaultConfig = UIButton.Configuration.plain()
            defaultConfig.buttonSize = .small
            defaultConfig.title = "Switch to Default"
            switchDefaultButton.configuration = defaultConfig
            switchDefaultButton.accessibilityIdentifier = "out-of-scope-switch-default"
            switchDefaultButton.setContentHuggingPriority(.required, for: .horizontal)
            switchDefaultButton.setContentCompressionResistancePriority(.required, for: .horizontal)

            let stack = UIStackView(arrangedSubviews: [iconView, titleLabel, UIView(), addRootButton, switchDefaultButton])
            stack.axis = .horizontal
            stack.alignment = .center
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)

            separator.backgroundColor = .separator
            separator.translatesAutoresizingMaskIntoConstraints = false
            addSubview(separator)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
                stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
                stack.bottomAnchor.constraint(equalTo: separator.topAnchor, constant: -8),
                separator.leadingAnchor.constraint(equalTo: leadingAnchor),
                separator.trailingAnchor.constraint(equalTo: trailingAnchor),
                separator.bottomAnchor.constraint(equalTo: bottomAnchor),
                separator.heightAnchor.constraint(equalToConstant: 0.5),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: 44)
        }

        func configure(layoutName: String, suggestedRootTitle: String?) {
            titleLabel.text = "Outside \(layoutName) roots"
            if let suggestedRootTitle {
                var addConfig = addRootButton.configuration ?? .gray()
                addConfig.title = "Add \(suggestedRootTitle) as Root"
                addRootButton.configuration = addConfig
                addRootButton.isHidden = false
            } else {
                addRootButton.isHidden = true
            }
        }
    }
}

/// Native segmented `SwiftUI.Picker` (`UISegmentedControl`) used by Search (`⌘K`) and Launcher (`⌘P`)
/// when a multi-root layout is active to toggle between boosted whole-group results and strict in-layout results.
struct LayoutSearchScopePicker: View {
    let layoutName: String
    let groupName: String
    @Binding var mode: LayoutSearchScopeMode

    var body: some View {
        Picker("Search Scope", selection: $mode) {
            Text("In \(layoutName)").tag(LayoutSearchScopeMode.inLayoutOnly)
            Text("All \(groupName)").tag(LayoutSearchScopeMode.allBoosted)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityIdentifier("layout-search-scope-picker")
    }
}
