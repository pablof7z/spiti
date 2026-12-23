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

struct EditPlaybackStep: Equatable {
    let batch: String
    let index: Int
    let arrives: ContinuousClock.Instant
    let departs: ContinuousClock.Instant?
    let previousText: String
}

struct AuthoredRange: Equatable {
    let author: String
    var range: Range<Int>
    var actor: LiveEditActor? = nil
    var started: ContinuousClock.Instant? = nil

    var step: EditPlaybackStep? = nil
    var showsActor = true

    func mapped(to range: Range<Int>) -> Self {
        var mapped = self
        mapped.range = range
        return mapped
    }

    static func typingSeconds(_ length: Int) -> Double {
        min(7, max(min(0.8, Double(length) * 0.15), Double(length) / 24))
    }

    func visibleEnd(at now: ContinuousClock.Instant, in text: String, reduceMotion: Bool) -> Int {
        guard let started, !reduceMotion else { return range.upperBound }
        let elapsed = started.duration(to: now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let duration = Self.typingSeconds(range.count)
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

    mutating func finishPlayback() {
        for index in ranges.indices {
            if let step = ranges[index].step {
                ranges[index].showsActor = step.departs == nil
            }
            ranges[index].started = nil
            ranges[index].step = nil
        }
    }

    /// The peer records each target in the original body's UTF-16 coordinates.
    /// Check the unchanged gaps as a coalesced history revision may have a different base.
    mutating func apply(targets: [EditTarget], from old: String, to new: String, batch: String,
                        actor: LiveEditActor, now: ContinuousClock.Instant = .now) -> Bool {
        guard !targets.isEmpty else { return false }
        let before = old as NSString
        let after = new as NSString
        let ordered = targets.indices.sorted { targets[$0].start < targets[$1].start }
        var previousEnd = 0
        var nextEnd = 0
        var splices: [TextSplice] = []
        for index in ordered {
            let target = targets[index]
            let start = Int(target.start), end = Int(target.end), inserted = Int(target.inserted)
            guard start >= previousEnd, end >= start, end <= before.length else { return false }
            let gap = start - previousEnd
            guard nextEnd + gap + inserted <= after.length,
                  before.substring(with: NSRange(location: previousEnd, length: gap)) ==
                  after.substring(with: NSRange(location: nextEnd, length: gap)) else { return false }
            splices.append(TextSplice(start: start, removed: end - start, inserted: inserted))
            previousEnd = end
            nextEnd += gap + inserted
        }
        guard before.substring(from: previousEnd) == after.substring(from: nextEnd) else { return false }

        finishPlayback()
        for index in ranges.indices where ranges[index].actor?.id == actor.id {
            ranges[index].showsActor = false
        }
        var arrives = now
        var timeline: [EditPlaybackStep] = []
        for (index, target) in targets.enumerated() {
            let previousText = before.substring(with: NSRange(location: Int(target.start), length: Int(target.end - target.start)))
            let reveal = arrives + (index == 0 ? .zero : .milliseconds(360))
            let end = reveal + .seconds(AuthoredRange.typingSeconds(Int(target.inserted))) + .milliseconds(120)
            timeline.append(EditPlaybackStep(batch: batch, index: index, arrives: arrives,
                                             departs: index == targets.count - 1 ? nil : end, previousText: previousText))
            arrives = end
        }
        for (index, splice) in zip(ordered, splices).reversed() {
            let step = timeline[index]
            let start = step.arrives + (index == 0 ? .zero : .milliseconds(360))
            apply(splice: splice, author: actor.name, actor: actor, started: start, step: step)
        }
        return true
    }

    mutating func apply(splice: TextSplice, author: String?, actor: LiveEditActor? = nil,
                        started: ContinuousClock.Instant = .now, step: EditPlaybackStep? = nil) {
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
                ranges.append(AuthoredRange(author: author, range: start..<(start + splice.inserted), actor: actor, started: actor == nil ? nil : started, step: step))
            } else if splice.removed > 0 {
                ranges.append(AuthoredRange(author: author, range: start..<start, actor: actor, started: step == nil ? nil : started, step: step))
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
    var selectionOnly = false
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
        pending = []
        interruptedBatches.formIntersection(highlights.compactMap { $0.step?.batch })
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

    private var interruptedBatches = Set<String>()
    private static let animatingOverlays = NSHashTable<CollaboratorMarkerOverlay>.weakObjects()

    func localInputBegan() {
        let viewport = editorViewport
        for overlay in Self.animatingOverlays.allObjects where overlay === self || (viewport != nil && viewport === overlay.editorViewport) {
            overlay.interruptedBatches.formUnion(overlay.highlights.compactMap { $0.step?.batch })
            overlay.refreshPlayback()
        }
    }

    private var playback: Task<Void, Never>?
    private var displayed: [AuthoredRange] = []
    private struct PendingText: Equatable {
        let range: Range<Int>
        let original: String
    }

    private var pending: [PendingText] = []
    private var previewTextView: UITextView?

    private func previewOffset(_ offset: Int) -> Int {
        var mapped = offset
        for word in pending where word.range.lowerBound < offset {
            mapped += word.original.utf16.count - min(offset - word.range.lowerBound, word.range.count)
        }
        return mapped
    }

    private func previewRange(_ range: Range<Int>) -> Range<Int> {
        previewOffset(range.lowerBound)..<previewOffset(range.upperBound)
    }

    // Only the visual copy reflows. Input, accessibility, and sync always use the committed editor.
    private func updatePreview(_ words: [PendingText], for editor: UITextView) -> Bool {
        guard !words.isEmpty else {
            previewTextView?.removeFromSuperview()
            previewTextView = nil
            pending = []
            return true
        }
        let preview: UITextView
        if let previewTextView {
            preview = previewTextView
        } else {
            let storage = NSTextStorage()
            let layout = SegmentedPillLayoutManager()
            storage.addLayoutManager(layout)
            let container = NSTextContainer(size: editor.textContainer.size)
            container.widthTracksTextView = true
            layout.addTextContainer(container)
            preview = UITextView(frame: editor.bounds, textContainer: container)
            layout.ownerTextView = preview
            preview.isScrollEnabled = false
            preview.isEditable = false
            preview.isSelectable = false
            preview.isUserInteractionEnabled = false
            preview.accessibilityElementsHidden = true
            preview.isAccessibilityElement = false
            preview.backgroundColor = .clear
            preview.textContainer.lineFragmentPadding = editor.textContainer.lineFragmentPadding
            preview.textContainerInset = editor.textContainerInset
            preview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            editor.insertSubview(preview, belowSubview: self)
            previewTextView = preview
        }
        if pending != words {
            let text = NSMutableAttributedString(attributedString: editor.textStorage)
            for word in words.reversed() {
                let index = min(word.range.lowerBound, text.length - 1)
                let attributes = index >= 0 ? text.attributes(at: index, effectiveRange: nil) : editor.typingAttributes
                text.replaceCharacters(in: NSRange(word.range), with: NSAttributedString(string: word.original, attributes: attributes))
            }
            preview.attributedText = text
            pending = words
        }
        preview.layoutManager.ensureLayout(for: preview.textContainer)
        let height = preview.layoutManager.usedRect(for: preview.textContainer).maxY + preview.textContainerInset.top
        return height <= editor.bounds.height + 1
    }

    private static let visibleOverlays = NSHashTable<CollaboratorMarkerOverlay>.weakObjects()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            Self.visibleOverlays.add(self)
        } else {
            removeFlight()
            Self.visibleOverlays.remove(self)
        }
    }

    private final class CursorFlight: UIView {
        weak var owner: CollaboratorMarkerOverlay?
        var caret = CGRect.zero
        var actor: LiveEditActor?

        override func draw(_ rect: CGRect) {
            guard let actor else { return }
            let color = CollaboratorColor.forName(actor.id)
            color.setFill()
            UIBezierPath(rect: caret).fill()
            owner?.drawName("✦ \(actor.name)", color: color, alpha: 1, at: caret, avoiding: nil, inside: bounds)
        }
    }

    private weak var flight: CursorFlight?

    private var editorViewport: UIScrollView? {
        var ancestor = textView?.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView { return scroll }
            ancestor = view.superview
        }
        return nil
    }

    private func positionMovingCaret(at now: ContinuousClock.Instant) {
        guard !UIAccessibility.isReduceMotionEnabled, let viewport = editorViewport,
              let destination = displayed.first(where: { mark in
                  guard let step = mark.step, step.index > 0 else { return false }
                  return mark.showsActor && now >= step.arrives && now < step.arrives + .milliseconds(200)
              }), let step = destination.step,
              let end = viewportCaret(for: destination.range, viewport: viewport)
        else { removeFlight(); return }

        for overlay in Self.visibleOverlays.allObjects where overlay.editorViewport === viewport {
            guard let previous = overlay.highlights.last(where: { $0.step?.batch == step.batch && $0.step?.index == step.index - 1 }),
                  let start = overlay.viewportCaret(for: previous.range, viewport: viewport) else { continue }
            let layer = flight ?? CursorFlight()
            if layer.superview == nil {
                layer.isOpaque = false
                layer.isUserInteractionEnabled = false
                layer.accessibilityElementsHidden = true
                layer.owner = self
                viewport.addSubview(layer)
                flight = layer
            }
            layer.frame = viewport.bounds
            let elapsed = step.arrives.duration(to: now)
            let t = CGFloat(elapsed.components.attoseconds) / 2e17
            let progress = t * t * (3 - 2 * t)
            let caret = CGRect(x: start.minX + (end.minX - start.minX) * progress,
                               y: start.minY + (end.minY - start.minY) * progress,
                               width: 2, height: end.height)
            layer.caret = layer.convert(caret, from: viewport)
            layer.actor = destination.actor
            layer.setNeedsDisplay()
            return
        }
        removeFlight()
    }

    private func viewportCaret(for range: Range<Int>, viewport: UIScrollView) -> CGRect? {
        guard let textView = previewTextView ?? self.textView else { return nil }
        let range = previewRange(range)
        let body = (textView.text ?? "") as NSString
        guard range.upperBound <= body.length,
              let caret = authoredCaret(for: range, in: body, textView: textView) else { return nil }
        let position = viewport.convert(caret, from: self)
        return viewport.bounds.intersects(position) ? position : nil
    }

    private func removeFlight() {
        flight?.removeFromSuperview()
        flight = nil
    }

    private func refreshPlayback() {
        playback?.cancel()
        playback = nil
        Self.animatingOverlays.remove(self)
        guard advancePlayback() else { return }
        Self.animatingOverlays.add(self)
        playback = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard let self else { return }
                if !self.advancePlayback() {
                    Self.animatingOverlays.remove(self)
                    return
                }
            }
        }
    }

    @discardableResult
    private func advancePlayback() -> Bool {
        guard let textView, let layout = textView.layoutManager as? SegmentedPillLayoutManager else { return false }
        let body = textView.text ?? ""
        let length = (body as NSString).length
        var hidden: [NSRange] = []
        let now = clock.now
        let reduced = UIAccessibility.isReduceMotionEnabled
        var waiting = false
        var words: [PendingText] = []
        displayed = highlights.compactMap { highlight in
            guard highlight.range.upperBound <= length else { return nil }
            var mark = highlight
            if let step = mark.step {
                if interruptedBatches.contains(step.batch) {
                    mark.showsActor = step.departs == nil
                    mark.started = nil
                    mark.step = nil
                    return mark
                }
                mark.showsActor = now >= step.arrives && (step.departs.map { now < $0 } ?? true)
                if let started = mark.started, now < started {
                    waiting = true
                    words.append(PendingText(range: mark.range, original: step.previousText))
                    return mark.mapped(to: mark.range.lowerBound..<mark.range.lowerBound)
                }
                if let departs = step.departs, now < departs { waiting = true }
            }
            let end = mark.visibleEnd(at: now, in: body, reduceMotion: reduced)
            if end < highlight.range.upperBound {
                hidden.append(NSRange(location: end, length: highlight.range.upperBound - end))
            }
            return mark.mapped(to: mark.range.lowerBound..<end)
        }
        if !updatePreview(words, for: textView) {
            // A removed block can require more space than the surviving block owns.
            // Show the committed result immediately instead of clipping the original.
            interruptedBatches.formUnion(highlights.compactMap { $0.step?.batch })
            return advancePlayback()
        }
        if let preview = previewTextView, let previewLayout = preview.layoutManager as? SegmentedPillLayoutManager {
            layout.concealedCharacters = [NSRange(location: 0, length: length)]
            previewLayout.concealedCharacters = hidden.map { NSRange(previewRange($0.location..<NSMaxRange($0))) }
        } else {
            layout.concealedCharacters = hidden
        }
        positionMovingCaret(at: now)
        setNeedsDisplay()
        return waiting || !hidden.isEmpty
    }

    override func draw(_ rect: CGRect) {
        guard let editor = textView, editor.markedTextRange == nil else { return }
        let textView = previewTextView ?? editor
        let viewport = bounds.insetBy(dx: 2, dy: 2)
        let localCaret = editor.selectedTextRange.map {
            editor.textInputView.convert(editor.caretRect(for: $0.end), to: self)
        }
        let body = (textView.text ?? "") as NSString

        for original in displayed {
            let highlight = original.mapped(to: previewRange(original.range))
            guard highlight.range.upperBound <= body.length else { continue }
            if let step = highlight.step, highlight.showsActor, let start = highlight.started, clock.now < start,
               let actor = highlight.actor {
                let oldEnd = min(body.length, highlight.range.lowerBound + step.previousText.utf16.count)
                if oldEnd > highlight.range.lowerBound, let range = textRange(highlight.range.lowerBound..<oldEnd, in: textView) {
                    paint(range, in: textView, color: CollaboratorColor.forName(actor.id).withAlphaComponent(0.24))
                }
            }
            let inspecting = editor.isFirstResponder && original.range.contains(editor.selectedRange.location)
            let previewing = markers.contains { $0.actorID != nil && $0.actorID == highlight.actor?.id }
            if (highlight.showsActor || inspecting), !previewing, let actor = highlight.actor, flight?.actor != actor,
               let caret = authoredCaret(for: highlight.range, in: body, textView: textView),
               caret.intersects(bounds) {
                let color = CollaboratorColor.forName(actor.id)
                color.setFill()
                UIBezierPath(rect: caret).fill()
                drawName("✦ \(actor.name)", color: color, alpha: 1, at: caret, avoiding: localCaret, inside: viewport)
            }
            if highlight.range.isEmpty {
                guard highlight.showsActor, highlight.step == nil else { continue }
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
            let offsets = previewRange(marker.range)
            let clampedStart = min(offsets.lowerBound, body.length)
            let clampedEnd = min(max(clampedStart, offsets.upperBound), body.length)
            guard let range = textRange(clampedStart..<clampedEnd, in: textView) else { continue }
            let color = CollaboratorColor.forName(marker.actorID ?? marker.name)
            if clampedEnd > clampedStart {
                paint(range, in: textView, color: color.withAlphaComponent(marker.selectionOnly ? 0.12 : 0.24))
            }
            guard !marker.selectionOnly else { continue }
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
        let x = min(max(viewport.minX, caret.midX), viewport.maxX - width)
        var y = caret.minY - height - 2
        let tagAbove = CGRect(x: x, y: y, width: width, height: height)
        if y < viewport.minY || localCaret.map({ $0.insetBy(dx: -8, dy: -10).intersects(tagAbove) }) == true {
            y = caret.maxY + 2
        }
        y = min(max(viewport.minY, y), max(viewport.minY, viewport.maxY - height))
        let fallback = CGRect(x: x, y: y, width: width, height: height)
        let tag = fallback
        UIColor.secondarySystemBackground.withAlphaComponent(alpha).setFill()
        UIBezierPath(roundedRect: tag, cornerRadius: 5).fill()
        color.withAlphaComponent(0.20 * alpha).setFill()
        UIBezierPath(roundedRect: tag, cornerRadius: 5).fill()
        name.draw(in: tag.insetBy(dx: 6, dy: 2), withAttributes: attributes)
    }

}
