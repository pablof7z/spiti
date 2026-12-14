import UIKit

#if !targetEnvironment(macCatalyst)
/// Keeps the native toolbar wide enough for its items, even when the keyboard is narrower.
final class ScrollingKeyboardToolbar: UIScrollView {
    init(items: [UIBarButtonItem]) {
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
        autoresizingMask = .flexibleWidth
        contentInsetAdjustmentBehavior = .never
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false

        let toolbar = UIToolbar()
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

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 44)
    }
}
#endif
