import Foundation
import SpitiMarkdown
import SpitiDesignSystem
import NotesPeer
import UIKit
import SpitiCore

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
    let committedBody: String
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
                ranges[index].showsActor = ranges[index].showsActor && step.departs == nil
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
                                             departs: index == targets.count - 1 ? nil : end, previousText: previousText, committedBody: new))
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
            let suffixStart = max(end, highlight.range.lowerBound)
            let hasSuffix = suffixStart < highlight.range.upperBound
            if highlight.range.lowerBound < prefixEnd {
                var prefix = highlight.mapped(to: highlight.range.lowerBound..<prefixEnd)
                if hasSuffix {
                    prefix.showsActor = false
                }
                survivors.append(prefix)
            }
            if hasSuffix {
                survivors.append(highlight.mapped(to: (suffixStart + delta)..<(highlight.range.upperBound + delta)))
            }
            return survivors
        }

        if let author, !author.isEmpty, splice.inserted > 0 || splice.removed > 0 {
            // Ordered steps manage attribution as a batch, in command order.
            if let actor, step == nil {
                for index in ranges.indices where ranges[index].actor?.id == actor.id {
                    ranges[index].showsActor = false
                }
            }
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

extension SegmentedDocument {
    func liveHighlights(
        _ highlights: [AuthoredRange],
        for blockID: UUID,
        in source: NSRange,
        body: String
    ) -> [AuthoredRange] {
        highlights.compactMap { highlight in
            // The sync event can arrive one view update before the editor adopts its body.
            if let step = highlight.step, step.committedBody != body { return nil }
            if highlight.range.isEmpty {
                // Paragraph separators may disappear with a deleted block. Attach its
                // author to the closest surviving prose boundary in that case.
                let offset = highlight.range.lowerBound
                let closest = zip(blocks, blockRanges)
                    .lazy.compactMap { block, range -> (block: UUID, local: Int, distance: Int)? in
                        guard case .prose = block else { return nil }
                        let anchor = min(max(offset, range.location), NSMaxRange(range))
                        return (block.id, anchor - range.location, abs(anchor - offset))
                    }
                    .min { $0.distance < $1.distance }
                guard let closest, closest.block == blockID else { return nil }
                return highlight.mapped(to: closest.local..<closest.local)
            }
            let lower = max(source.location, highlight.range.lowerBound)
            let upper = min(NSMaxRange(source), highlight.range.upperBound)
            guard lower < upper else { return nil }
            var mark = highlight.mapped(to: (lower - source.location)..<(upper - source.location))
            if lower != highlight.range.lowerBound || upper != highlight.range.upperBound {
                // A structural change spanning multiple widgets has no single local text layout.
                mark.showsActor = mark.showsActor && mark.step?.departs == nil &&
                    !hasLaterProse(in: upper..<highlight.range.upperBound)
                mark.step = nil
                mark.started = nil
            }
            return mark
        }
    }

    private func hasLaterProse(in range: Range<Int>) -> Bool {
        guard !range.isEmpty else { return false }
        for (block, source) in zip(blocks, blockRanges) {
            if source.location >= range.upperBound { break }
            if case .prose = block, max(range.lowerBound, source.location) < min(range.upperBound, NSMaxRange(source)) {
                return true
            }
        }
        return false
    }
}

enum LiveCursor {
    /// Reconstruct the old block from the batch’s committed spans before moving either endpoint.
    static func relocate(_ selection: NSRange, from old: String, to new: String, using marks: [AuthoredRange]) -> NSRange? {
        let steps = marks.filter { $0.step != nil }.sorted { $0.range.lowerBound < $1.range.lowerBound }
        guard !steps.isEmpty, old != new else { return nil }
        let before = old as NSString, after = new as NSString
        var oldEnd = 0, newEnd = 0
        var splices: [TextSplice] = []
        for mark in steps {
            guard let step = mark.step, mark.range.lowerBound >= newEnd, mark.range.upperBound <= after.length else { return nil }
            let gap = mark.range.lowerBound - newEnd
            let start = oldEnd + gap
            let removed = step.previousText.utf16.count
            guard start + removed <= before.length,
                  before.substring(with: NSRange(location: oldEnd, length: gap)) == after.substring(with: NSRange(location: newEnd, length: gap)),
                  before.substring(with: NSRange(location: start, length: removed)) == step.previousText else { return nil }
            splices.append(TextSplice(start: start, removed: removed, inserted: mark.range.count))
            oldEnd = start + removed
            newEnd = mark.range.upperBound
        }
        guard before.substring(from: oldEnd) == after.substring(from: newEnd) else { return nil }
        func map(_ position: Int) -> Int {
            var shifted = position
            for splice in splices {
                if position <= splice.start { break }
                if position < splice.start + splice.removed {
                    return shifted - (position - splice.start) + splice.inserted
                }
                shifted += splice.inserted - splice.removed
            }
            return shifted
        }
        let lower = map(selection.location), upper = map(NSMaxRange(selection))
        return NSRange(location: lower, length: upper - lower)
    }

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

    private var expectedDisplayText: String?
    private var awaitingCommittedText = false
    private var drawsPendingText = true

    func update(markers: [LiveCollaboratorMarker], highlights: [AuthoredRange],
                expectedDisplayText: String? = nil, drawsPendingText: Bool = true) {
        guard self.markers != markers || self.highlights != highlights || awaitingCommittedText
                || self.expectedDisplayText != expectedDisplayText || self.drawsPendingText != drawsPendingText else { return }
        self.expectedDisplayText = expectedDisplayText
        self.drawsPendingText = drawsPendingText
        self.markers = markers
        self.highlights = highlights
        pending = []
        skippedPreviews.removeAll()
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
                        self?.updateCursorPositions()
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
    private struct PendingText: Hashable {
        let range: Range<Int>
        let original: String
    }

    private var pending: [PendingText] = []
    private var skippedPreviews: Set<PendingText> = []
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
        // Measure the entire intermediate paragraph. A UITextView may constrain
        // its container to its visible height, even when unread glyphs remain.
        let container = preview.textContainer
        let inset = preview.textContainerInset
        let width = editor.bounds.width - inset.left - inset.right
        guard width > 0 else { return false }
        container.heightTracksTextView = false
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        let layout = preview.layoutManager
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: preview.textStorage.length))
        let laidOut = layout.characterRange(forGlyphRange: layout.glyphRange(for: container), actualGlyphRange: nil)
        let height = layout.usedRect(for: container).maxY + inset.top + inset.bottom
        return NSMaxRange(laidOut) == preview.textStorage.length && height <= editor.bounds.height + 1
    }

    private static let visibleOverlays = NSHashTable<CollaboratorMarkerOverlay>.weakObjects()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            Self.visibleOverlays.add(self)
            updateCursorPositions()
        } else {
            removeCursors()
            Self.visibleOverlays.remove(self)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateCursorPositions()
    }

    private final class ViewportCursor: UIView {
        private let stroke = UIView()
        private let bubble = UIView()
        private let nameLabel = UILabel()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            stroke.isUserInteractionEnabled = false
            addSubview(stroke)
            addSubview(bubble)
            bubble.layer.cornerRadius = 5
            bubble.clipsToBounds = true
            bubble.backgroundColor = .secondarySystemBackground
            bubble.addSubview(nameLabel)
            nameLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
                for: .systemFont(ofSize: 12, weight: .semibold), maximumPointSize: 18
            )
            nameLabel.textColor = .label
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.adjustsFontForContentSizeCategory = true
        }

        required init?(coder: NSCoder) { fatalError("Use init()") }

        func place(name: String, color: UIColor, alpha: CGFloat, caret: CGRect,
                   avoiding local: CGRect?, in viewport: UIScrollView) {
            let visible = viewport.bounds.inset(by: viewport.adjustedContentInset).insetBy(dx: 2, dy: 2)
            isHidden = !visible.intersects(caret)
            guard !isHidden else { return }
            if superview !== viewport {
                viewport.addSubview(self)
            }
            nameLabel.text = name
            let size = nameLabel.intrinsicContentSize
            let width = min(max(0, visible.width * 0.6), ceil(size.width) + 12)
            let height = ceil(size.height) + 5
            let x = min(max(visible.minX, caret.midX), visible.maxX - width)
            var tag = CGRect(x: x, y: caret.minY - height - 2, width: width, height: height)
            if tag.minY < visible.minY || local?.insetBy(dx: -2, dy: -2).intersects(tag) == true {
                tag.origin.y = min(caret.maxY + 2, visible.maxY - height)
            }
            frame = caret.union(tag)
            stroke.frame = convert(caret, from: viewport)
            stroke.backgroundColor = color
            bubble.frame = convert(tag, from: viewport)
            bubble.alpha = alpha
            // The opaque base keeps the text legible when the badge overlaps another line.
            nameLabel.frame = bubble.bounds
            nameLabel.textAlignment = .center
            nameLabel.backgroundColor = color.withAlphaComponent(0.20)
        }
    }

    private var cursorViews: [String: ViewportCursor] = [:]
    private var viewportObservation: NSKeyValueObservation?
    private weak var observedViewport: UIScrollView?

    private var editorViewport: UIScrollView? {
        var ancestor = textView?.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView { return scroll }
            ancestor = view.superview
        }
        return nil
    }

    private func interpolatedCaret(_ destination: AuthoredRange, end: CGRect, now: ContinuousClock.Instant,
                                   viewport: UIScrollView) -> CGRect {
        guard !UIAccessibility.isReduceMotionEnabled, let step = destination.step,
              step.index > 0, now >= step.arrives, now < step.arrives + .milliseconds(200) else { return end }
        for overlay in Self.visibleOverlays.allObjects where overlay.editorViewport === viewport {
            guard let previous = overlay.highlights.last(where: { $0.step?.batch == step.batch && $0.step?.index == step.index - 1 }),
                  let start = overlay.viewportCaret(for: previous.range, viewport: viewport) else { continue }
            let t = CGFloat(step.arrives.duration(to: now).components.attoseconds) / 2e17
            let progress = t * t * (3 - 2 * t)
            return CGRect(x: start.minX + (end.minX - start.minX) * progress,
                          y: start.minY + (end.minY - start.minY) * progress, width: 2, height: end.height)
        }
        return end
    }

    func updateCursorPositions() {
        guard superview != nil, let editor = textView, let viewport = editorViewport, editor.markedTextRange == nil,
              !markers.isEmpty || displayed.contains(where: { $0.actor != nil }) else {
            removeCursors()
            return
        }
        if observedViewport !== viewport {
            observedViewport = viewport
            viewportObservation = viewport.observe(\.bounds) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateCursorPositions() }
            }
        }
        let now = clock.now
        let local = editor.isFirstResponder ? editor.selectedTextRange.map {
            editor.textInputView.convert(editor.caretRect(for: $0.end), to: viewport)
        } : nil
        var live = Set<String>()
        func place(id: String, name: String, color: UIColor, alpha: CGFloat, at caret: CGRect) {
            let cursor = cursorViews[id] ?? ViewportCursor()
            cursorViews[id] = cursor
            live.insert(id)
            cursor.place(name: name, color: color, alpha: alpha, caret: caret, avoiding: local, in: viewport)
        }
        for mark in displayed {
            guard mark.showsActor, let actor = mark.actor,
                  !markers.contains(where: { $0.actorID == actor.id }),
                  let end = viewportCaret(for: mark.range, viewport: viewport) else { continue }
            let caret = interpolatedCaret(mark, end: end, now: now, viewport: viewport)
            place(id: actor.id, name: "✦ \(actor.name)", color: CollaboratorColor.forName(actor.id), alpha: 1, at: caret)
        }
        let textView = previewTextView ?? editor
        let length = textView.textStorage.length
        for marker in markers where !marker.selectionOnly {
            let offset = min(previewOffset(marker.range.upperBound), length)
            guard let position = textView.position(from: textView.beginningOfDocument, offset: offset) else { continue }
            let location = textView.textInputView.convert(textView.caretRect(for: position), to: viewport)
            let caret = CGRect(x: location.midX - 1, y: location.minY, width: 2, height: location.height)
            let time = now.duration(to: marker.showNameUntil)
            let alpha: CGFloat = time <= .zero ? 0 : UIAccessibility.isReduceMotionEnabled ? 1 :
                min(1, CGFloat(Double(time.components.seconds) * 5 + Double(time.components.attoseconds) / 2e17))
            let agent = marker.actorID != nil || marker.name == "Agent" || marker.name.hasPrefix("Agent · ") || marker.name.hasPrefix("@")
            place(id: marker.actorID ?? marker.endpoint, name: agent ? "✦ \(marker.name)" : marker.name,
                  color: CollaboratorColor.forName(marker.actorID ?? marker.name), alpha: alpha, at: caret)
        }
        for id in cursorViews.keys.filter({ !live.contains($0) }) {
            cursorViews.removeValue(forKey: id)?.removeFromSuperview()
        }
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

    private func removeCursors() {
        cursorViews.values.forEach { $0.removeFromSuperview() }
        cursorViews.removeAll()
        viewportObservation = nil
        observedViewport = nil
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
        let body = textView.textStorage.string
        awaitingCommittedText = expectedDisplayText.map { !$0.utf16.elementsEqual(body.utf16) } ?? false
        if awaitingCommittedText {
            _ = updatePreview([], for: textView)
            layout.concealedCharacters = []
            displayed = []
            removeCursors()
            setNeedsDisplay()
            return false
        }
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
                    mark.showsActor = mark.showsActor && step.departs == nil
                    mark.started = nil
                    mark.step = nil
                    return mark
                }
                mark.showsActor = mark.showsActor && now >= step.arrives && (step.departs.map { now < $0 } ?? true)
                if let started = mark.started, now < started {
                    waiting = true
                    if drawsPendingText {
                        words.append(PendingText(range: mark.range, original: step.previousText))
                    }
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
        words.removeAll(where: skippedPreviews.contains)
        while !updatePreview(words, for: textView) {
            // A removed paragraph may need more height than the surviving row.
            // Fast-forward just that target; the other targets keep their timing.
            guard let largest = words.max(by: { $0.original.utf16.count - $0.range.count < $1.original.utf16.count - $1.range.count }) else { break }
            skippedPreviews.insert(largest)
            words.removeAll { $0 == largest }
        }
        if let preview = previewTextView, let previewLayout = preview.layoutManager as? SegmentedPillLayoutManager {
            layout.concealedCharacters = [NSRange(location: 0, length: length)]
            previewLayout.concealedCharacters = hidden.map { NSRange(previewRange($0.location..<NSMaxRange($0))) }
        } else {
            layout.concealedCharacters = hidden
        }
        updateCursorPositions()
        setNeedsDisplay()
        return waiting || !hidden.isEmpty
    }

    override func draw(_ rect: CGRect) {
        guard let editor = textView, editor.markedTextRange == nil else { return }
        let textView = previewTextView ?? editor
        let viewport = bounds.insetBy(dx: 2, dy: 2)
        let body = (textView.text ?? "") as NSString

        for original in displayed {
            let highlight = original.mapped(to: previewRange(original.range))
            guard highlight.range.upperBound <= body.length else { continue }
            if let step = highlight.step, highlight.showsActor, let start = highlight.started, clock.now < start,
               let actor = highlight.actor {
                guard pending.contains(PendingText(range: original.range, original: step.previousText)) else { continue }
                let oldEnd = min(body.length, highlight.range.lowerBound + step.previousText.utf16.count)
                if oldEnd > highlight.range.lowerBound, let range = textRange(highlight.range.lowerBound..<oldEnd, in: textView) {
                    paint(range, in: textView, color: CollaboratorColor.forName(actor.id).withAlphaComponent(0.24))
                }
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

}
