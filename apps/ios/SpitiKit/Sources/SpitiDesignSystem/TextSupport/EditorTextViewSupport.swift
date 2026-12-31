import UIKit

/// `UITextView` base that delegates undo to the document session and suppresses
/// Writing Tools responder-chain walks on Mac Catalyst when Writing Tools is disabled.
open class DocumentUndoUITextView: UITextView {
    public weak var documentUndoManager: UndoManager?

    open override var undoManager: UndoManager? {
        documentUndoManager ?? super.undoManager
    }

    #if targetEnvironment(macCatalyst)
    open override func target(forAction action: Selector, withSender sender: Any?) -> Any? {
        if action == #selector(UIResponder.showWritingTools(_:)), writingToolsBehavior == .none {
            return nil
        }
        return super.target(forAction: action, withSender: sender)
    }
    #endif
}

public extension UITextView {
    /// Disables system text substitutions and Writing Tools on Mac Catalyst
    /// so inline Markdown and plain-text editors avoid autocorrect mutations and responder stalls.
    func configurePlainMacCatalystTyping() {
        #if targetEnvironment(macCatalyst)
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        inlinePredictionType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        writingToolsBehavior = .none
        mathExpressionCompletionType = .no
        #endif
    }
}

/// Caches TextKit wrapped height for a `UITextView` without invoking `uiView.sizeThatFits(_:)`.
public struct TextKitWrappedHeightCache<StyleKey: Equatable> {
    private var lastMeasuredText: String?
    private var lastMeasuredStyle: StyleKey?
    private var cachedHeightByHalfPointWidth: [Int: CGFloat] = [:]

    public mutating func height(
        for uiView: UITextView,
        width: CGFloat,
        text: String,
        style: StyleKey,
        minHeight: CGFloat
    ) -> CGFloat {
        let safeWidth = width.isFinite ? max(1, width) : 1
        let widthKey = Int((safeWidth * 2).rounded())
        if lastMeasuredText == text,
           lastMeasuredStyle == style,
           let cached = cachedHeightByHalfPointWidth[widthKey] {
            return max(minHeight, cached)
        }

        let previousSize = uiView.textContainer.size
        if abs(previousSize.width - safeWidth) > 0.25
            || previousSize.height != .greatestFiniteMagnitude {
            uiView.textContainer.size = CGSize(width: safeWidth, height: .greatestFiniteMagnitude)
        }

        uiView.layoutManager.ensureLayout(for: uiView.textContainer)
        let used = uiView.layoutManager.usedRect(for: uiView.textContainer)
        let measured = ceil(used.height)

        if uiView.bounds.width > 0 && abs(uiView.bounds.width - safeWidth) > 0.25 {
            uiView.textContainer.size = previousSize
        }

        if lastMeasuredText != text || lastMeasuredStyle != style {
            lastMeasuredText = text
            lastMeasuredStyle = style
            cachedHeightByHalfPointWidth.removeAll(keepingCapacity: true)
        } else if cachedHeightByHalfPointWidth.count >= 8 {
            cachedHeightByHalfPointWidth.removeAll(keepingCapacity: true)
        }
        cachedHeightByHalfPointWidth[widthKey] = measured
        return max(minHeight, measured)
    }

    public init() {}
}
