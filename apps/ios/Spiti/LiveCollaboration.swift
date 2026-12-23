import Foundation
import NotesPeer
import UIKit

extension PeerPresence {
    var externalActorID: String? {
        guard case let .external(system, id, _) = presentity else { return nil }
        return "\(system):\(id)"
    }
}

struct LiveEditActor: Equatable {
    let id: String
    let name: String

    init?(change: PeerNoteChange) {
        guard let session = change.agentSessionId else { return nil }
        if let system = change.actorSystem, let actor = change.actorId {
            id = "\(system):\(actor)"
        } else {
            id = "agent:" + (change.authorId.flatMap { $0.hasPrefix("npub1") ? $0 : nil } ?? session)
        }
        if let handle = change.actorHandle {
            name = handle
        } else if let title = change.agentSessionTitle {
            name = title
        } else {
            name = session
        }
    }
}

struct AuthoredRange: Equatable {
    let author: String
    var range: Range<Int>
    var actor: LiveEditActor? = nil
    var started: ContinuousClock.Instant? = nil

    func mapped(to range: Range<Int>) -> Self {
        var mapped = self
        mapped.range = range
        return mapped
    }

    func visibleEnd(at now: ContinuousClock.Instant, in text: String, reduceMotion: Bool) -> Int {
        guard let started, !reduceMotion else { return range.upperBound }
        let elapsed = started.duration(to: now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let duration = min(7, max(min(0.8, Double(range.count) * 0.15), Double(range.count) / 24))
        let progress = min(1, max(0, seconds) / max(duration, 0.001))
        guard progress < 1 else { return range.upperBound }
        return max(range.lowerBound, LiveCursor.boundary(atOrBefore: range.lowerBound + Int(progress * Double(range.count)), in: text))
    }
}

struct TextSplice: Equatable {
    let start: Int
    let removed: Int
    let inserted: Int

    static func diff(from old: String, to new: String) -> TextSplice? {
        let oldUnits = Array(old.utf16)
        let newUnits = Array(new.utf16)
        guard oldUnits != newUnits else { return nil }
        var prefix = 0
        let minCount = min(oldUnits.count, newUnits.count)
        while prefix < minCount && oldUnits[prefix] == newUnits[prefix] {
            prefix += 1
        }
        var oldEnd = oldUnits.count
        var newEnd = newUnits.count
        while oldEnd > prefix && newEnd > prefix && oldUnits[oldEnd - 1] == newUnits[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }
        return TextSplice(start: prefix, removed: oldEnd - prefix, inserted: newEnd - prefix)
    }
}

struct LiveEditHighlights: Equatable {
    private(set) var ranges: [AuthoredRange] = []

    mutating func clear() {
        ranges = []
    }

    mutating func apply(splice: TextSplice, author: String?, actor: LiveEditActor? = nil) {
        let start = splice.start
        let end = start + splice.removed
        let delta = splice.inserted - splice.removed

        ranges = ranges.flatMap { highlight -> [AuthoredRange] in
            if highlight.range.isEmpty {
                let pos = highlight.range.lowerBound
                if pos < start {
                    return [highlight]
                }
                if pos >= end {
                    let shifted = pos + delta
                    return [highlight.mapped(to: shifted..<shifted)]
                }
                return []
            }
            var survivors: [AuthoredRange] = []
            let prefixEnd = min(start, highlight.range.upperBound)
            if highlight.range.lowerBound < prefixEnd {
                survivors.append(highlight.mapped(to: highlight.range.lowerBound..<prefixEnd))
            }
            let suffixStart = max(end, highlight.range.lowerBound)
            if suffixStart < highlight.range.upperBound {
                survivors.append(highlight.mapped(to: (suffixStart + delta)..<(highlight.range.upperBound + delta)))
            }
            return survivors
        }

        if let author, !author.isEmpty {
            if splice.inserted > 0 {
                ranges.append(AuthoredRange(author: author, range: start..<(start + splice.inserted), actor: actor, started: actor == nil ? nil : .now))
            } else if splice.removed > 0 {
                ranges.append(AuthoredRange(author: author, range: start..<start, actor: actor))
            }
        }

        let sorted = ranges.sorted {
            if $0.range.lowerBound != $1.range.lowerBound {
                return $0.range.lowerBound < $1.range.lowerBound
            }
            return $0.range.upperBound < $1.range.upperBound
        }
        ranges = []
        for highlight in sorted {
            if let last = ranges.last,
               last.author == highlight.author, last.actor == nil, highlight.actor == nil,
               !last.range.isEmpty,
               !highlight.range.isEmpty,
               last.range.upperBound == highlight.range.lowerBound {
                ranges[ranges.count - 1] = AuthoredRange(
                    author: last.author,
                    range: last.range.lowerBound..<highlight.range.upperBound
                )
            } else if let last = ranges.last,
                      last.author == highlight.author, last.actor == nil, highlight.actor == nil,
                      last.range.isEmpty,
                      highlight.range.isEmpty,
                      last.range.lowerBound == highlight.range.lowerBound {
                continue
            } else {
                ranges.append(highlight)
            }
        }
        if ranges.count > 256 {
            ranges.removeFirst(ranges.count - 256)
        }
    }
}

enum LiveCursor {
    static func boundary(atOrBefore offset: Int, in text: String) -> Int {
        let ns = text as NSString
        let clamped = max(0, min(offset, ns.length))
        guard clamped < ns.length else { return ns.length }
        let composed = ns.rangeOfComposedCharacterSequence(at: clamped)
        return composed.location
    }

    static func project(_ selection: Range<Int>, from old: String, to new: String) -> Range<Int>? {
        guard let splice = TextSplice.diff(from: old, to: new) else { return selection }
        let delta = splice.inserted - splice.removed
        let lower = projectOffset(selection.lowerBound, splice: splice, delta: delta)
        let upper = projectOffset(selection.upperBound, splice: splice, delta: delta)
        let safeLower = boundary(atOrBefore: lower, in: new)
        let safeUpper = max(safeLower, boundary(atOrBefore: upper, in: new))
        return safeLower..<safeUpper
    }

    private static func projectOffset(_ offset: Int, splice: TextSplice, delta: Int) -> Int {
        if offset <= splice.start { return offset }
        if offset >= splice.start + splice.removed { return offset + delta }
        return splice.start + splice.inserted
    }
}

struct LiveCollaboratorMarker: Equatable {
    let endpoint: String
    let name: String
    let editing: Bool
    let range: Range<Int>
    let showNameUntil: ContinuousClock.Instant
    var actorID: String? = nil
}

@MainActor
final class CollaboratorMarkerOverlay: UIView {
    private weak var textView: UITextView?
    private var markers: [LiveCollaboratorMarker] = []
    private var highlights: [AuthoredRange] = []
    private var fadeTask: Task<Void, Never>?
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

    func update(markers: [LiveCollaboratorMarker], highlights: [AuthoredRange]) {
        guard self.markers != markers || self.highlights != highlights else { return }
        self.markers = markers
        self.highlights = highlights
        refreshPlayback()
        fadeTask?.cancel()
        let deadlines = Set(markers.map(\.showNameUntil)).filter { $0 > clock.now }.sorted()
        guard !deadlines.isEmpty else { return }
        fadeTask = Task { @MainActor [weak self, clock] in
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

    private var playback: Task<Void, Never>?
    private var displayed: [AuthoredRange] = []

    private func refreshPlayback() {
        playback?.cancel()
        playback = nil
        guard advancePlayback() else { return }
        playback = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard self?.advancePlayback() == true else { return }
            }
        }
    }

    @discardableResult
    private func advancePlayback() -> Bool {
        guard let textView, let layout = textView.layoutManager as? SegmentedPillLayoutManager else { return false }
        let body = textView.text ?? ""
        let length = (body as NSString).length
        var hidden: [NSRange] = []
        displayed = highlights.compactMap { highlight in
            guard highlight.range.upperBound <= length else { return nil }
            let end = highlight.visibleEnd(at: clock.now, in: body, reduceMotion: UIAccessibility.isReduceMotionEnabled)
            if end < highlight.range.upperBound {
                hidden.append(NSRange(location: end, length: highlight.range.upperBound - end))
            }
            return highlight.mapped(to: highlight.range.lowerBound..<end)
        }
        layout.concealedCharacters = hidden
        setNeedsDisplay()
        return !hidden.isEmpty
    }

    override func draw(_ rect: CGRect) {
        guard let textView, textView.markedTextRange == nil else { return }
        let viewport = bounds.insetBy(dx: 2, dy: 2)
        let localCaret = textView.selectedTextRange.map {
            textView.textInputView.convert(textView.caretRect(for: $0.end), to: self)
        }
        let body = (textView.text ?? "") as NSString

        for highlight in displayed where highlight.range.upperBound <= body.length {
            if let actor = highlight.actor,
               let caret = authoredCaret(for: highlight.range, in: body, textView: textView),
               caret.intersects(bounds) {
                let color = CollaboratorColor.forName(actor.id)
                color.setFill()
                UIBezierPath(rect: caret).fill()
                drawName("✦ \(actor.name)", color: color, alpha: 1, at: caret, avoiding: localCaret, inside: viewport)
            }
            if highlight.range.isEmpty {
                if let range = self.textRange(highlight.range.lowerBound..<highlight.range.lowerBound, in: textView) {
                    let caret = textView.textInputView.convert(textView.caretRect(for: range.end), to: self)
                    if caret.intersects(viewport) {
                        CollaboratorColor.forName(highlight.actor?.id ?? highlight.author).withAlphaComponent(0.55).setFill()
                        UIBezierPath(rect: CGRect(x: caret.midX - 1, y: caret.minY, width: 2, height: caret.height)).fill()
                        UIBezierPath(ovalIn: CGRect(x: caret.midX - 2.5, y: caret.minY - 2, width: 5, height: 5)).fill()
                    }
                }
                continue
            }
            let offsets = NSRange(location: highlight.range.lowerBound, length: highlight.range.count)
            let color = CollaboratorColor.forName(highlight.actor?.id ?? highlight.author).withAlphaComponent(0.14)
            body.enumerateSubstrings(in: offsets, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
                let visible = NSIntersectionRange(line, offsets)
                if visible.length > 0,
                   let range = self.textRange(visible.location..<NSMaxRange(visible), in: textView) {
                    self.paint(range, in: textView, color: color)
                }
            }
        }

        for marker in markers {
            let clampedStart = min(marker.range.lowerBound, body.length)
            let clampedEnd = min(max(clampedStart, marker.range.upperBound), body.length)
            guard let range = textRange(clampedStart..<clampedEnd, in: textView) else { continue }
            let color = CollaboratorColor.forName(marker.actorID ?? marker.name)
            if clampedEnd > clampedStart {
                paint(range, in: textView, color: color.withAlphaComponent(0.24))
            }
            let caret = textView.textInputView.convert(textView.caretRect(for: range.end), to: self)
            guard caret.intersects(viewport) else { continue }
            color.setFill()
            UIBezierPath(rect: CGRect(x: caret.midX - 1, y: caret.minY, width: 2, height: caret.height)).fill()
            UIBezierPath(roundedRect: CGRect(x: caret.midX - 2, y: caret.minY - 1, width: 4, height: 3),
                         cornerRadius: 1).fill()
            drawName(marker, at: caret, avoiding: localCaret, inside: viewport)
        }
    }

    private func authoredCaret(for range: Range<Int>, in body: NSString, textView: UITextView) -> CGRect? {
        // Anchor to the last painted glyph. A passage ending in a paragraph break
        // has its insertion point on the next line, sometimes outside this view.
        let last = body.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: .backwards, range: NSRange(range))
        if last.location != NSNotFound {
            let glyph = body.rangeOfComposedCharacterSequence(at: last.location)
            if let textRange = textRange(glyph.location..<NSMaxRange(glyph), in: textView),
               let selection = textView.selectionRects(for: textRange).last(where: { !$0.rect.isEmpty }) {
                let rect = textView.textInputView.convert(selection.rect, to: self)
                let x = selection.writingDirection == .rightToLeft ? rect.minX : rect.maxX
                return CGRect(x: x - 1, y: rect.minY, width: 2, height: rect.height)
            }
        }
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.lowerBound) else { return nil }
        let rect = textView.textInputView.convert(textView.caretRect(for: start), to: self)
        return CGRect(x: rect.midX - 1, y: rect.minY, width: 2, height: rect.height)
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
            UIBezierPath(roundedRect: highlight, cornerRadius: 3).fill()
        }
    }

    private func drawName(_ marker: LiveCollaboratorMarker, at caret: CGRect, avoiding localCaret: CGRect?, inside viewport: CGRect) {
        let time = clock.now.duration(to: marker.showNameUntil)
        guard time > .zero else { return }
        let alpha: CGFloat = UIAccessibility.isReduceMotionEnabled
            ? 1
            : min(1, CGFloat(Double(time.components.attoseconds) / 2e17 + Double(time.components.seconds) * 5))
        let agent = marker.actorID != nil || marker.name == "Agent" || marker.name.hasPrefix("Agent · ") || marker.name.hasPrefix("@")
        drawName(agent ? "✦ \(marker.name)" : marker.name, color: CollaboratorColor.forName(marker.actorID ?? marker.name),
                 alpha: alpha, at: caret, avoiding: localCaret, inside: viewport)
    }

    private func drawName(_ displayLabel: String, color: UIColor, alpha: CGFloat, at caret: CGRect,
                          avoiding localCaret: CGRect?, inside viewport: CGRect) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .systemFont(ofSize: 12, weight: .semibold),
            maximumPointSize: 18
        )
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.label.withAlphaComponent(alpha),
            .paragraphStyle: style,
        ]
        let name = displayLabel as NSString
        let width = min(viewport.width * 0.6, name.size(withAttributes: attributes).width + 12)
        let height = font.lineHeight + 5
        guard width > 12 else { return }
        let x = min(max(viewport.minX, caret.midX + 4), viewport.maxX - width)
        var y = caret.minY - height - 2
        let tagAbove = CGRect(x: x, y: y, width: width, height: height)
        if y < viewport.minY || localCaret.map({ $0.insetBy(dx: -8, dy: -10).intersects(tagAbove) }) == true {
            y = caret.maxY + 2
        }
        y = min(max(viewport.minY, y), max(viewport.minY, viewport.maxY - height))
        let fallback = CGRect(x: x, y: y, width: width, height: height)
        let candidates = [
            CGRect(x: caret.maxX + 4, y: caret.midY - height / 2, width: width, height: height),
            CGRect(x: x, y: caret.maxY + 1, width: width, height: height),
            tagAbove
        ]
        let tag = candidates.first { candidate in
            viewport.contains(candidate) && !coversText(candidate) &&
                localCaret?.intersects(candidate) != true
        } ?? fallback
        UIColor.secondarySystemBackground.withAlphaComponent(alpha).setFill()
        UIBezierPath(roundedRect: tag, cornerRadius: 5).fill()
        color.withAlphaComponent(0.20 * alpha).setFill()
        UIBezierPath(roundedRect: tag, cornerRadius: 5).fill()
        name.draw(in: tag.insetBy(dx: 6, dy: 2), withAttributes: attributes)
    }

    private func coversText(_ candidate: CGRect) -> Bool {
        guard let textView else { return false }
        let box = convert(candidate, to: textView).offsetBy(
            dx: -textView.textContainerInset.left, dy: -textView.textContainerInset.top
        )
        let layout = textView.layoutManager
        let glyphs = layout.glyphRange(forBoundingRect: box, in: textView.textContainer)
        var covered = false
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, stop in
            if !used.isEmpty && used.intersects(box) {
                covered = true
                stop.pointee = true
            }
        }
        return covered
    }
}
