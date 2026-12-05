import SwiftUI
import UIKit

struct EditorMarker: Equatable {
    let peer: Collaborator
    let range: Range<Int>
}

enum CollaboratorColor {
    static func forName(_ name: String) -> UIColor {
        let colorKey = name.precomposedStringWithCanonicalMapping.lowercased()
        let hash = colorKey.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        let colors: [UIColor] = [.systemIndigo, .systemBlue, .systemRed, .systemTeal,
                                 .systemGreen, .systemPurple, .systemOrange, .systemPink]
        return colors[Int(hash % UInt32(colors.count))]
    }
}

struct CollaborativeNoteEditor: UIViewRepresentable {
    let text: String
    let markers: [EditorMarker]
    let highlights: [AuthoredRange]
    let localColor: UIColor
    let onEdit: (String) -> Void
    let onComposition: (Bool) -> Void
    let onSelection: (String, Bool, Range<Int>?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.textView.delegate = context.coordinator
        surface.textView.text = text
        context.coordinator.deliveredText = text
        return surface
    }

    func updateUIView(_ surface: Surface, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.apply(text, to: surface.textView)
        surface.textView.tintColor = localColor
        surface.overlay.update(markers, highlights: highlights)
        coordinator.scheduleSelection(surface.textView)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CollaborativeNoteEditor
        var deliveredText = ""
        private var applying = false
        private var composing = false
        private var didFocus = false
        private var scheduledInput: Task<Void, Never>?
        private var scheduledSelection: Task<Void, Never>?

        init(_ parent: CollaborativeNoteEditor) { self.parent = parent }

        func apply(_ text: String, to view: UITextView) {
            guard view.markedTextRange == nil, !composing, !view.text.utf16.elementsEqual(text.utf16) else { return }
            applying = true
            defer { applying = false }
            let previous = view.text ?? ""
            let selection = view.selectedRange
            let offset = view.contentOffset
            let top = view.closestPosition(to: CGPoint(x: view.textContainerInset.left + 5, y: offset.y + 5))
            let topOffset = top.map { view.offset(from: view.beginningOfDocument, to: $0) }
            let topY = top.map { view.caretRect(for: $0).minY }
            let mappedTop = topOffset.flatMap { LiveCursor.project($0..<$0, from: previous, to: text)?.lowerBound }

            view.textStorage.replaceCharacters(in: NSRange(location: 0, length: view.textStorage.length), with: text)
            deliveredText = text
            if selection.location != NSNotFound {
                let oldSelection = selection.location..<(selection.location + selection.length)
                if let mapped = LiveCursor.project(oldSelection, from: previous, to: text) {
                    view.selectedRange = NSRange(location: mapped.lowerBound, length: mapped.count)
                } else {
                    view.selectedRange = NSRange(location: LiveCursor.boundary(atOrBefore: selection.location, in: text), length: 0)
                }
            }
            view.layoutIfNeeded()
            var restored = offset
            if let mappedTop, let topY, let position = view.position(from: view.beginningOfDocument, offset: mappedTop) {
                restored.y += view.caretRect(for: position).minY - topY
            }
            restored.y = min(max(-view.adjustedContentInset.top, restored.y),
                             max(-view.adjustedContentInset.top, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom))
            view.setContentOffset(restored, animated: false)
        }

        func textViewDidChange(_ view: UITextView) { inputChanged(view) }
        func textViewDidChangeSelection(_ view: UITextView) { inputChanged(view) }
        func textViewDidBeginEditing(_ view: UITextView) {
            didFocus = true
            inputChanged(view)
        }
        func textViewDidEndEditing(_ view: UITextView) { inputChanged(view) }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            (scrollView.superview as? Surface)?.overlay.setNeedsDisplay()
        }

        private func inputChanged(_ view: UITextView) {
            guard !applying else { return }
            let marked = view.markedTextRange != nil
            let value = view.text ?? ""
            let changed = !deliveredText.utf16.elementsEqual(value.utf16)
            if (marked || changed) && !composing {
                composing = true
                parent.onComposition(true)
            }

            // UIKit can deliver selection callbacks during a SwiftUI update. Commit on the next main-actor turn.
            scheduledInput?.cancel()
            if !marked, composing {
                scheduledInput = Task { @MainActor in
                    guard !Task.isCancelled else { return }
                    if changed {
                        deliveredText = value
                        parent.onEdit(value)
                    }
                    composing = false
                    parent.onComposition(false)
                    scheduleSelection(view)
                }
            }
            (view.superview as? Surface)?.overlay.setNeedsDisplay()
            scheduleSelection(view)
        }

        func scheduleSelection(_ view: UITextView) {
            scheduledSelection?.cancel()
            scheduledSelection = Task { @MainActor [weak self, weak view] in
                guard !Task.isCancelled, let self, let view else { return }
                let selection = view.selectedRange
                let range = self.didFocus && view.markedTextRange == nil && selection.location != NSNotFound
                    ? selection.location..<(selection.location + selection.length) : nil
                self.parent.onSelection(view.text ?? "", view.isFirstResponder, range)
            }
        }
    }

    final class Surface: UIView {
        let textView = UITextView()
        lazy var overlay = MarkerOverlay(textView: textView)

        init() {
            super.init(frame: .zero)
            textView.font = .preferredFont(forTextStyle: .body)
            textView.adjustsFontForContentSizeCategory = true
            textView.backgroundColor = .clear
            textView.textColor = .label
            textView.accessibilityLabel = "Note text"
            textView.accessibilityIdentifier = "Note text"
            textView.alwaysBounceVertical = true
            textView.keyboardDismissMode = .interactive
            addSubview(textView)
            addSubview(overlay)
        }

        required init?(coder: NSCoder) { fatalError("Use init()") }

        override func layoutSubviews() {
            super.layoutSubviews()
            textView.frame = bounds
            overlay.frame = bounds
            overlay.setNeedsDisplay()
        }
    }

    final class MarkerOverlay: UIView {
        private weak var textView: UITextView?
        private var markers: [EditorMarker] = []
        private var highlights: [AuthoredRange] = []
        private var fade: Task<Void, Never>?
        private let clock = ContinuousClock()

        init(textView: UITextView) {
            self.textView = textView
            super.init(frame: .zero)
            isOpaque = false
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            clipsToBounds = true
            contentMode = .redraw
        }

        required init?(coder: NSCoder) { fatalError("Use init(textView:)") }

        func update(_ markers: [EditorMarker], highlights: [AuthoredRange]) {
            self.markers = markers
            self.highlights = highlights
            setNeedsDisplay()
            fade?.cancel()
            let deadlines = Set(markers.map { $0.peer.showNameUntil }).filter { $0 > clock.now }.sorted()
            fade = Task { @MainActor [weak self, clock] in
                for deadline in deadlines {
                    do {
                        try await clock.sleep(until: deadline - .milliseconds(200))
                        for _ in 0..<5 {
                            self?.setNeedsDisplay()
                            try await Task.sleep(for: .milliseconds(50))
                        }
                    } catch { return }
                }
            }
        }

        override func draw(_ rect: CGRect) {
            guard let textView, textView.markedTextRange == nil else { return }
            let secureViewport = bounds.insetBy(dx: 2, dy: 2)
            let localCaret = textView.selectedTextRange.map {
                textView.textInputView.convert(textView.caretRect(for: $0.end), to: self)
            }
            let body = (textView.text ?? "") as NSString
            for highlight in highlights where highlight.range.upperBound <= body.length {
                let offsets = NSRange(location: highlight.range.lowerBound, length: highlight.range.count)
                let color = CollaboratorColor.forName(highlight.author).withAlphaComponent(0.13)
                body.enumerateSubstrings(in: offsets, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
                    let visible = NSIntersectionRange(line, offsets)
                    if visible.length > 0,
                       let range = self.textRange(visible.location..<NSMaxRange(visible), in: textView) {
                        self.paint(range, in: textView, color: color)
                    }
                }
            }
            for marker in markers {
                guard let range = textRange(marker.range, in: textView) else { continue }
                let end = range.end
                let color = CollaboratorColor.forName(marker.peer.peer.name)
                if !marker.range.isEmpty {
                    paint(range, in: textView, color: color.withAlphaComponent(0.23))
                }
                let caret = textView.textInputView.convert(textView.caretRect(for: end), to: self)
                guard caret.intersects(secureViewport) else { continue }
                color.setFill()
                UIBezierPath(rect: CGRect(x: caret.midX - 1, y: caret.minY, width: 2, height: caret.height)).fill()
                UIBezierPath(roundedRect: CGRect(x: caret.midX - 2, y: caret.minY - 1, width: 4, height: 3),
                             cornerRadius: 1).fill()
                drawName(marker.peer, at: caret, avoiding: localCaret, inside: secureViewport)
            }
        }

        private func textRange(_ offsets: Range<Int>, in textView: UITextView) -> UITextRange? {
            guard let start = textView.position(from: textView.beginningOfDocument, offset: offsets.lowerBound),
                  let end = textView.position(from: textView.beginningOfDocument, offset: offsets.upperBound),
                  textView.offset(from: textView.beginningOfDocument, to: start) == offsets.lowerBound,
                  textView.offset(from: textView.beginningOfDocument, to: end) == offsets.upperBound else { return nil }
            return textView.textRange(from: start, to: end)
        }

        private func paint(_ range: UITextRange, in textView: UITextView, color: UIColor) {
            color.setFill()
            for selection in textView.selectionRects(for: range) where !selection.rect.isEmpty {
                let highlight = textView.textInputView.convert(selection.rect, to: self)
                UIBezierPath(roundedRect: highlight, cornerRadius: 2).fill()
            }
        }

        private func drawName(_ peer: Collaborator, at caret: CGRect, avoiding localCaret: CGRect?, inside viewport: CGRect) {
            let time = clock.now.duration(to: peer.showNameUntil)
            guard time > .zero else { return }
            let alpha = UIAccessibility.isReduceMotionEnabled ? 1 : min(1, Double(time.components.attoseconds) / 2e17 + Double(time.components.seconds) * 5)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let font = UIFont.preferredFont(forTextStyle: .caption1)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: UIColor.label.withAlphaComponent(alpha), .paragraphStyle: style,
            ]
            let name = peer.peer.name as NSString
            let width = min(viewport.width * 0.6, name.size(withAttributes: attributes).width + 12)
            let height = font.lineHeight + 5
            guard width > 12 else { return }
            let x = min(max(viewport.minX, caret.midX + 4), viewport.maxX - width)
            var y = caret.minY - height - 2
            let tagAbove = CGRect(x: x, y: y, width: width, height: height)
            if y < viewport.minY || localCaret.map({ $0.insetBy(dx: -8, dy: -10).intersects(tagAbove) }) == true {
                y = caret.maxY + 2
            }
            guard y + height <= viewport.maxY else { return }
            let tag = CGRect(x: x, y: y, width: width, height: height)
            UIColor.secondarySystemBackground.withAlphaComponent(alpha).setFill()
            UIBezierPath(roundedRect: tag, cornerRadius: 5).fill()
            CollaboratorColor.forName(peer.peer.name).withAlphaComponent(0.18 * alpha).setFill()
            UIBezierPath(roundedRect: tag, cornerRadius: 5).fill()
            name.draw(in: tag.insetBy(dx: 6, dy: 2), withAttributes: attributes)
        }
    }
}
