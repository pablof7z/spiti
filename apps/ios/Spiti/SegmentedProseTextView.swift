import SpitiPluginKit
import SwiftUI
import UIKit

enum SegmentedHeadingLevel: Equatable {
    case body
    case h1
    case h2
    case h3
}

struct SegmentedProseActiveState: Equatable {
    var heading: SegmentedHeadingLevel = .body
    var isBullet: Bool = false
    var hasSelection: Bool = false
}

enum SegmentedProseAction: Equatable {
    case none
    case setHeading(SegmentedHeadingLevel)
    case toggleBold
    case toggleBullet
    case convertLineToChecklist
    case createPageFromSelection
}

extension NSAttributedString.Key {
    static let segmentedPillColor = NSAttributedString.Key("SpitiSegmentedPillColor")
}

enum SideTableDecorationStyle: Equatable {
    case highlight(UIColor)
    case caretMarker(UIColor)
}

struct SideTableDecoration: Equatable {
    let id: String
    let pluginID: String
    var displayRange: NSRange
    let style: SideTableDecorationStyle
}

final class SegmentedPillLayoutManager: NSLayoutManager {
    weak var ownerTextView: UITextView?
    private(set) var sideTableDecorations: [SideTableDecoration] = []

    var concealedCharacters: [NSRange] = [] {
        didSet {
            guard oldValue != concealedCharacters, let storage = textStorage else { return }
            for range in oldValue + concealedCharacters {
                let clipped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
                if clipped.length > 0 { invalidateDisplay(forCharacterRange: clipped) }
            }
        }
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
        guard !concealedCharacters.isEmpty, let storage = textStorage else {
            super.drawGlyphs(forGlyphRange: glyphs, at: origin)
            return
        }
        var start = glyphs.location
        for characters in concealedCharacters {
            let clipped = NSIntersectionRange(characters, NSRange(location: 0, length: storage.length))
            guard clipped.length > 0 else { continue }
            let hidden = NSIntersectionRange(glyphs, glyphRange(forCharacterRange: clipped, actualCharacterRange: nil))
            guard hidden.length > 0 else { continue }
            if start < hidden.location {
                super.drawGlyphs(forGlyphRange: NSRange(location: start, length: hidden.location - start), at: origin)
            }
            start = max(start, NSMaxRange(hidden))
        }
        if start < NSMaxRange(glyphs) {
            super.drawGlyphs(forGlyphRange: NSRange(location: start, length: NSMaxRange(glyphs) - start), at: origin)
        }
    }

    func setSideTableDecorations(_ next: [SideTableDecoration]) {
        let sorted = next.sorted { lhs, rhs in
            if lhs.displayRange.location != rhs.displayRange.location {
                return lhs.displayRange.location < rhs.displayRange.location
            }
            return lhs.id < rhs.id
        }
        guard sorted != sideTableDecorations else { return }
        let old = sideTableDecorations
        sideTableDecorations = sorted

        guard let storage = textStorage, storage.length > 0 else { return }
        var dirtyMin = Int.max
        var dirtyMax = 0
        for item in old {
            dirtyMin = min(dirtyMin, item.displayRange.location)
            dirtyMax = max(dirtyMax, max(NSMaxRange(item.displayRange), item.displayRange.location + 1))
        }
        for item in sorted {
            dirtyMin = min(dirtyMin, item.displayRange.location)
            dirtyMax = max(dirtyMax, max(NSMaxRange(item.displayRange), item.displayRange.location + 1))
        }
        guard dirtyMin < Int.max else { return }
        let clampedStart = max(0, min(dirtyMin, storage.length - 1))
        let clampedEnd = max(clampedStart + 1, min(dirtyMax, storage.length))
        invalidateDisplay(forCharacterRange: NSRange(location: clampedStart, length: clampedEnd - clampedStart))
    }

    func shiftSideTableDecorations(afterDisplayRange displayRange: NSRange, delta: Int) {
        guard delta != 0, !sideTableDecorations.isEmpty else { return }
        let editStart = displayRange.location
        let editEnd = NSMaxRange(displayRange)
        for i in sideTableDecorations.indices {
            var r = sideTableDecorations[i].displayRange
            if r.location >= editEnd {
                r.location = max(0, r.location + delta)
            } else if NSMaxRange(r) > editStart {
                if r.location >= editStart {
                    r.location = max(editStart, r.location + delta)
                } else {
                    r.length = max(0, r.length + delta)
                }
            }
            sideTableDecorations[i].displayRange = r
        }
    }

    func hitTestSideTableDecoration(
        at charIndex: Int,
        point: CGPoint,
        in textContainer: NSTextContainer
    ) -> SideTableDecoration? {
        guard !sideTableDecorations.isEmpty else { return nil }
        for item in sideTableDecorations {
            if item.displayRange.location > charIndex + 1 { break }
            switch item.style {
            case .highlight:
                if item.displayRange.length > 0 && NSLocationInRange(charIndex, item.displayRange) {
                    return item
                }
            case .caretMarker:
                let loc = item.displayRange.location
                if abs(charIndex - loc) <= 1,
                   let storage = textStorage, storage.length > 0 {
                    let clampedLoc = min(loc, storage.length - 1)
                    let glyphIdx = glyphIndexForCharacter(at: clampedLoc)
                    guard glyphIdx < numberOfGlyphs else { continue }
                    let rect = boundingRect(
                        forGlyphRange: NSRange(location: glyphIdx, length: 1),
                        in: textContainer
                    )
                    let pinX = loc >= storage.length ? rect.maxX : rect.minX
                    let hitRect = CGRect(
                        x: pinX - 10,
                        y: rect.minY - 6,
                        width: 20,
                        height: rect.height + 12
                    )
                    if hitRect.contains(point) {
                        return item
                    }
                }
            }
        }
        return nil
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        drawCodeBlockSurfaces(forGlyphRange: glyphsToShow, at: origin)
        drawBlockquoteBars(forGlyphRange: glyphsToShow, at: origin)
        drawThematicBreaks(forGlyphRange: glyphsToShow, at: origin)
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        drawSideTableDecorations(forGlyphRange: glyphsToShow, at: origin)

        guard let storage = textStorage, storage.length > 0 else { return }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard charRange.location != NSNotFound, charRange.length > 0 else { return }

        storage.enumerateAttribute(.segmentedPillColor, in: charRange) { value, range, _ in
            guard let color = value as? UIColor else { return }
            let resolved = ownerTextView.map { color.resolvedColor(with: $0.traitCollection) } ?? color
            let pillGlyphRange = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard pillGlyphRange.location != NSNotFound, pillGlyphRange.length > 0 else { return }

            enumerateLineFragments(forGlyphRange: pillGlyphRange) { lineRect, _, textContainer, lineGlyphRange, _ in
                let clipped = NSIntersectionRange(pillGlyphRange, lineGlyphRange)
                guard clipped.length > 0 else { return }
                var rect = self.boundingRect(forGlyphRange: clipped, in: textContainer)
                let font = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
                    ?? UIFont.preferredFont(forTextStyle: .body)
                let targetHeight = ceil(font.lineHeight + 5)
                let baselineY = lineRect.minY + self.location(forGlyphAt: clipped.location).y
                let midY = baselineY - font.capHeight / 2
                rect.origin.x += origin.x
                rect.origin.y = origin.y + midY - targetHeight / 2
                rect.size.height = targetHeight
                resolved.withAlphaComponent(0.12).setFill()
                UIBezierPath(roundedRect: rect.insetBy(dx: -3, dy: 0), cornerRadius: 7).fill()
            }
        }
    }

    private func drawSideTableDecorations(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard !sideTableDecorations.isEmpty,
              let storage = textStorage,
              storage.length > 0 else { return }
        let visibleCharRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard visibleCharRange.location != NSNotFound else { return }
        let visibleStart = visibleCharRange.location
        let visibleEnd = NSMaxRange(visibleCharRange)
        let traits = ownerTextView?.traitCollection
        let isDark = traits?.userInterfaceStyle == .dark

        // Decorations are sorted by displayRange.location (not NSMaxRange), so scan with
        // early break once location > visibleEnd to preserve nested/enclosing highlights.
        for item in sideTableDecorations {
            if item.displayRange.location > visibleEnd { break }
            let itemEnd = max(NSMaxRange(item.displayRange), item.displayRange.location + 1)
            if itemEnd < visibleStart { continue }

            switch item.style {
            case .highlight(let color):
                let clampedLoc = max(0, min(item.displayRange.location, storage.length))
                let clampedEnd = max(clampedLoc, min(NSMaxRange(item.displayRange), storage.length))
                guard clampedEnd > clampedLoc else { continue }
                let clampedRange = NSRange(location: clampedLoc, length: clampedEnd - clampedLoc)
                let decoGlyphRange = glyphRange(forCharacterRange: clampedRange, actualCharacterRange: nil)
                guard decoGlyphRange.location != NSNotFound, decoGlyphRange.length > 0 else { continue }
                let resolved = traits.map { color.resolvedColor(with: $0) } ?? color
                let fill = resolved.withAlphaComponent(isDark ? 0.24 : 0.16)
                let underline = resolved.withAlphaComponent(isDark ? 0.72 : 0.60)

                enumerateLineFragments(forGlyphRange: decoGlyphRange) { _, _, textContainer, lineGlyphRange, _ in
                    let clipped = NSIntersectionRange(decoGlyphRange, lineGlyphRange)
                    guard clipped.length > 0 else { return }
                    var rect = self.boundingRect(forGlyphRange: clipped, in: textContainer)
                    rect.origin.x += origin.x
                    rect.origin.y += origin.y
                    fill.setFill()
                    UIBezierPath(roundedRect: rect.insetBy(dx: -1.5, dy: 0), cornerRadius: 4).fill()
                    let barRect = CGRect(x: rect.minX, y: rect.maxY - 1.5, width: rect.width, height: 1.5)
                    underline.setFill()
                    UIBezierPath(roundedRect: barRect, cornerRadius: 0.75).fill()
                }

            case .caretMarker(let color):
                let resolved = traits.map { color.resolvedColor(with: $0) } ?? color
                let loc = max(0, min(item.displayRange.location, storage.length))
                let clampedChar = min(loc, storage.length - 1)
                let glyphIdx = glyphIndexForCharacter(at: clampedChar)
                guard glyphIdx < numberOfGlyphs, let container = textContainers.first else { continue }
                var rect = boundingRect(forGlyphRange: NSRange(location: glyphIdx, length: 1), in: container)
                let x = origin.x + (loc >= storage.length ? rect.maxX : rect.minX)
                let topY = origin.y + rect.minY
                let height = max(14, rect.height)
                resolved.withAlphaComponent(0.85).setFill()
                UIBezierPath(roundedRect: CGRect(x: x - 1, y: topY, width: 2, height: height), cornerRadius: 1).fill()
                UIBezierPath(ovalIn: CGRect(x: x - 3, y: topY - 2, width: 6, height: 6)).fill()
            }
        }
    }

    private func drawCodeBlockSurfaces(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let visibleCharRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard visibleCharRange.location != NSNotFound, visibleCharRange.length > 0 else { return }

        // Group full contiguous runs by blockID for code blocks intersecting visibleCharRange,
        // expanding only to contiguous .codeBlockSurface neighbors so top/bottom corners
        // and badges render identically even during partial redraws without scanning 0..<storage.length.
        var blocks: [(info: CodeBlockSurfaceInfo, range: NSRange)] = []
        storage.enumerateAttribute(.codeBlockSurface, in: visibleCharRange) { value, range, _ in
            guard let info = value as? CodeBlockSurfaceInfo else { return }
            if let last = blocks.last,
               last.info.blockID == info.blockID,
               NSMaxRange(last.range) >= NSMaxRange(range) {
                return
            }
            var start = range.location
            while start > 0 {
                var effective = NSRange(location: 0, length: 0)
                let prev = storage.attribute(
                    .codeBlockSurface,
                    at: start - 1,
                    longestEffectiveRange: &effective,
                    in: NSRange(location: 0, length: start)
                )
                guard let prevInfo = prev as? CodeBlockSurfaceInfo,
                      prevInfo.blockID == info.blockID else { break }
                start = effective.location
            }
            var end = NSMaxRange(range)
            while end < storage.length {
                var effective = NSRange(location: 0, length: 0)
                let next = storage.attribute(
                    .codeBlockSurface,
                    at: end,
                    longestEffectiveRange: &effective,
                    in: NSRange(location: end, length: storage.length - end)
                )
                guard let nextInfo = next as? CodeBlockSurfaceInfo,
                      nextInfo.blockID == info.blockID else { break }
                end = NSMaxRange(effective)
            }
            let fullRange = NSRange(location: start, length: end - start)
            if let lastIdx = blocks.indices.last,
               blocks[lastIdx].info.blockID == info.blockID {
                blocks[lastIdx].range = NSUnionRange(blocks[lastIdx].range, fullRange)
            } else {
                blocks.append((info, fullRange))
            }
        }

        guard !blocks.isEmpty else { return }
        let traits = ownerTextView?.traitCollection
        let isDark = traits?.userInterfaceStyle == .dark
        // Subtle surface just slightly lifted from the editor canvas (matching Obsidian & read mode).
        let fillColor: UIColor = isDark
            ? UIColor(white: 1.0, alpha: 0.045)
            : UIColor(white: 0.0, alpha: 0.035)
        let borderColor: UIColor = {
            let base = UIColor.separator.withAlphaComponent(isDark ? 0.35 : 0.45)
            return traits.map { base.resolvedColor(with: $0) } ?? base
        }()
        let badgeColor: UIColor = {
            let base = UIColor.secondaryLabel
            return traits.map { base.resolvedColor(with: $0) } ?? base
        }()

        for (info, charRange) in blocks {
            guard NSIntersectionRange(charRange, visibleCharRange).length > 0
                || NSMaxRange(charRange) == storage.length else { continue }
            let blockGlyphRange = glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
            guard blockGlyphRange.location != NSNotFound, blockGlyphRange.length > 0 else { continue }

            var minY = CGFloat.greatestFiniteMagnitude
            var maxY = CGFloat.leastNormalMagnitude
            var containerWidth: CGFloat = textContainers.first?.size.width ?? 0

            enumerateLineFragments(forGlyphRange: blockGlyphRange) { _, usedRect, textContainer, _, _ in
                minY = min(minY, usedRect.minY)
                maxY = max(maxY, usedRect.maxY)
                containerWidth = textContainer.size.width
            }

            // Include trailing-newline empty cursor line (extraLineFragmentRect) if this block ends at EOF.
            if NSMaxRange(charRange) == storage.length,
               storage.string.hasSuffix("\n"),
               extraLineFragmentRect.height > 0 {
                let extraUsed = extraLineFragmentUsedRect
                minY = min(minY, extraUsed.minY)
                maxY = max(maxY, extraUsed.maxY)
            }

            guard minY < maxY, containerWidth > 8 else { continue }

            let surfaceRect = CGRect(
                x: origin.x + 2,
                y: origin.y + minY - 7,
                width: max(0, containerWidth - 4),
                height: (maxY - minY) + 14
            )
            let path = UIBezierPath(roundedRect: surfaceRect, cornerRadius: 6)
            fillColor.setFill()
            path.fill()
            borderColor.setStroke()
            path.lineWidth = 0.5
            path.stroke()

            if info.showsBadge, let language = info.language, !language.isEmpty {
                let badgeFont = UIFont.monospacedSystemFont(ofSize: 11, weight: .medium)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: badgeFont,
                    .foregroundColor: badgeColor
                ]
                let textSize = (language as NSString).size(withAttributes: attrs)
                let badgePoint = CGPoint(
                    x: surfaceRect.maxX - ceil(textSize.width) - 10,
                    y: surfaceRect.minY + 6
                )
                (language as NSString).draw(at: badgePoint, withAttributes: attrs)
            }
        }
    }

    private func drawBlockquoteBars(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let visibleCharRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard visibleCharRange.location != NSNotFound, visibleCharRange.length > 0 else { return }

        let traits = ownerTextView?.traitCollection
        let barColor: UIColor = {
            let base = UIColor.separator
            return traits.map { base.resolvedColor(with: $0) } ?? base
        }()

        storage.enumerateAttribute(.blockquoteBar, in: visibleCharRange) { value, range, _ in
            guard (value as? Bool) == true else { return }
            let barGlyphRange = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard barGlyphRange.location != NSNotFound, barGlyphRange.length > 0 else { return }

            var minY = CGFloat.greatestFiniteMagnitude
            var maxY = CGFloat.leastNormalMagnitude
            enumerateLineFragments(forGlyphRange: barGlyphRange) { _, usedRect, _, _, _ in
                minY = min(minY, usedRect.minY)
                maxY = max(maxY, usedRect.maxY)
            }
            guard minY < maxY else { return }

            let barRect = CGRect(
                x: origin.x + 2,
                y: origin.y + minY + 1,
                width: 3,
                height: max(4, (maxY - minY) - 2)
            )
            barColor.setFill()
            UIBezierPath(roundedRect: barRect, cornerRadius: 1.5).fill()
        }
    }

    private func drawThematicBreaks(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let visibleCharRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard visibleCharRange.location != NSNotFound, visibleCharRange.length > 0 else { return }

        let traits = ownerTextView?.traitCollection
        let lineColor: UIColor = {
            let base = UIColor.separator
            return traits.map { base.resolvedColor(with: $0) } ?? base
        }()

        storage.enumerateAttribute(.thematicBreakRule, in: visibleCharRange) { value, range, _ in
            guard (value as? Bool) == true else { return }
            let ruleGlyphRange = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard ruleGlyphRange.location != NSNotFound, ruleGlyphRange.length > 0 else { return }

            enumerateLineFragments(forGlyphRange: ruleGlyphRange) { lineRect, _, textContainer, _, _ in
                let midY = origin.y + lineRect.midY
                let width = max(0, textContainer.size.width)
                let rect = CGRect(x: origin.x, y: midY, width: width, height: 0.5)
                lineColor.setFill()
                UIBezierPath(rect: rect).fill()
            }
        }
    }
}

struct SourceDifference {
    let range: NSRange
    let replacement: String
    private let previous: NSString

    init(from old: String, to new: String) {
        previous = old as NSString
        let current = new as NSString
        var start = 0
        let sharedLength = min(previous.length, current.length)
        while start < sharedLength && previous.character(at: start) == current.character(at: start) {
            start += 1
        }
        if start < sharedLength {
            start = min(
                previous.rangeOfComposedCharacterSequence(at: start).location,
                current.rangeOfComposedCharacterSequence(at: start).location
            )
        }
        var suffix = 0
        while suffix < sharedLength - start,
              previous.character(at: previous.length - suffix - 1) == current.character(at: current.length - suffix - 1) {
            suffix += 1
        }
        if suffix > 0 {
            let oldStart = previous.length - suffix
            let newStart = current.length - suffix
            let trim = max(
                previous.rangeOfComposedCharacterSequence(at: oldStart).location == oldStart
                    ? 0 : NSMaxRange(previous.rangeOfComposedCharacterSequence(at: oldStart)) - oldStart,
                current.rangeOfComposedCharacterSequence(at: newStart).location == newStart
                    ? 0 : NSMaxRange(current.rangeOfComposedCharacterSequence(at: newStart)) - newStart
            )
            suffix = max(0, suffix - trim)
        }
        range = NSRange(location: start, length: previous.length - start - suffix)
        replacement = current.substring(with: NSRange(location: start, length: current.length - start - suffix))
    }

    var isEmpty: Bool { range.length == 0 && replacement.isEmpty }
    private var delta: Int { replacement.utf16.count - range.length }

    func rebase(_ selection: NSRange) -> NSRange? {
        if isEmpty || NSMaxRange(selection) <= range.location { return selection }
        if selection.location >= NSMaxRange(range) {
            return NSRange(location: selection.location + delta, length: selection.length)
        }
        // A remote update can insert on both sides of the caret so the
        // smallest enclosing difference looks like a replacement. Preserve an
        // interior selection if that old span survives intact at one offset.
        guard selection.location >= range.location, NSMaxRange(selection) <= NSMaxRange(range),
              range.length > 0 else { return nil }
        let original = previous.substring(with: range)
        let target = replacement as NSString
        let match = target.range(of: original, options: .literal)
        if match.location != NSNotFound,
           target.range(of: original, options: [.literal, .backwards]).location == match.location {
            return NSRange(location: selection.location + match.location, length: selection.length)
        }

        // A caret can survive several insertions inside the encompassing
        // difference. An edit or undo range must remain contiguous, so never
        // use subsequence alignment for a nonempty selection.
        guard selection.length == 0 else { return nil }
        let offset = selection.location - range.location
        let oldUnits = Array(original.utf16)
        let newUnits = Array(replacement.utf16)
        guard newUnits.count > oldUnits.count else { return nil }
        var matched = 0
        var forward = 0
        for (index, unit) in newUnits.enumerated() {
            if unit != oldUnits[matched] { continue }
            matched += 1
            if matched == offset { forward = index + 1 }
            if matched == oldUnits.count { break }
        }
        guard matched == oldUnits.count else { return nil }

        // Match from both directions. Repeated words inside an insertion can
        // lure one alignment away from the unchanged text beside the caret.
        var oldIndex = oldUnits.count - 1
        var backward = forward
        for index in newUnits.indices.reversed() where newUnits[index] == oldUnits[oldIndex] {
            if oldIndex + 1 == offset {
                backward = index + 1
                break
            }
            oldIndex -= 1
        }
        func sharedContext(at caret: Int) -> Int {
            let before = zip(oldUnits[..<offset].reversed(), newUnits[..<caret].reversed())
                .prefix(while: { $0 == $1 }).count
            let after = zip(oldUnits[offset...], newUnits[caret...])
                .prefix(while: { $0 == $1 }).count
            return before + after
        }
        let caret = backward != forward && sharedContext(at: backward) > sharedContext(at: forward)
            ? backward : forward
        return NSRange(location: range.location + caret, length: 0)
    }

    func relocate(_ selection: NSRange) -> NSRange {
        rebase(selection) ?? NSRange(location: range.location + replacement.utf16.count, length: 0)
    }
}

final class MarkdownInputTextView: UITextView {
    var onDeleteAtStart: (() -> Bool)?
    var onForwardDeleteWhenEmpty: (() -> Bool)?
    var onForwardDeleteAtEnd: (() -> Bool)?
    weak var documentUndoManager: UndoManager?
    var onArrowUpAtStart: (() -> Bool)?
    var onArrowDownAtEnd: (() -> Bool)?
    var onCodeBackspace: (() -> Bool)?
    var isInsideCodeBlock: (() -> Bool)?
    var onCodeTab: (() -> Void)?
    var onCodeShiftTab: (() -> Void)?
    var canExitCodeBlockDown: (() -> Bool)?
    var onCodeExitDown: (() -> Void)?
    var onPasteAttachments: ((WorkspaceMedia.AttachmentExtractionResult) -> Void)?
    var onPasteText: ((String) -> Bool)?
    var isAutocompleteVisible: (() -> Bool)?
    var onAutocompleteMove: ((Int) -> Void)?
    var onAutocompleteAccept: (() -> Void)?
    var onAutocompleteDismiss: (() -> Void)?
    var onAppearanceChanged: (() -> Void)?
    var onCompositionEnded: (() -> Void)?
    var lastTouchPoint: CGPoint?
    var lastTouchTime: CFTimeInterval = 0
    private let sourceUndoManager = UndoManager()
    private var settingMarkedText = false
    private var hasOpenComposition = false
    private var isSuppressingNativeUndo = false

    override var undoManager: UndoManager? { documentUndoManager ?? sourceUndoManager }
    var isComposing: Bool { settingMarkedText || markedTextRange != nil }

    func beginSuppressingNativeUndo() {
        guard documentUndoManager == nil, !isSuppressingNativeUndo else { return }
        isSuppressingNativeUndo = true
        sourceUndoManager.disableUndoRegistration()
    }

    func endSuppressingNativeUndo() {
        guard documentUndoManager == nil, isSuppressingNativeUndo else { return }
        isSuppressingNativeUndo = false
        sourceUndoManager.enableUndoRegistration()
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        if !hasOpenComposition {
            if documentUndoManager == nil {
                sourceUndoManager.disableUndoRegistration()
            }
            hasOpenComposition = true
        }
        settingMarkedText = true
        super.setMarkedText(markedText, selectedRange: selectedRange)
        settingMarkedText = false
        finishCompositionIfNeeded()
    }

    override func unmarkText() {
        settingMarkedText = true
        super.unmarkText()
        settingMarkedText = false
        finishCompositionIfNeeded()
    }

    func finishCompositionIfNeeded(notify: Bool = true) {
        guard hasOpenComposition, !isComposing else { return }
        hasOpenComposition = false
        if documentUndoManager == nil {
            sourceUndoManager.enableUndoRegistration()
        }
        if notify { onCompositionEnded?() }
    }

    convenience init() {
        let storage = NSTextStorage()
        let layoutManager = SegmentedPillLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        layoutManager.ownerTextView = self
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitAccessibilityContrast.self,
            UITraitPreferredContentSizeCategory.self
        ]) { (self: Self, _) in
            self.onAppearanceChanged?()
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands: [UIKeyCommand] = []
        if isAutocompleteVisible?() == true {
            let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleAutoUp))
            up.wantsPriorityOverSystemBehavior = true
            let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleAutoDown))
            down.wantsPriorityOverSystemBehavior = true
            let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleAutoDismiss))
            esc.wantsPriorityOverSystemBehavior = true
            let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleAutoAccept))
            tab.wantsPriorityOverSystemBehavior = true
            commands.append(contentsOf: [up, down, tab, esc])
        } else if isInsideCodeBlock?() == true {
            let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleCodeTab))
            tab.wantsPriorityOverSystemBehavior = true
            let shiftTab = UIKeyCommand(input: "\t", modifierFlags: [.shift], action: #selector(handleCodeShiftTab))
            shiftTab.wantsPriorityOverSystemBehavior = true
            commands.append(contentsOf: [tab, shiftTab])
            if canExitCodeBlockDown?() == true {
                let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleCodeExitDown))
                down.wantsPriorityOverSystemBehavior = true
                commands.append(down)
            }
        }
        if isEditable, !isComposing, selectedRange.length == 0 {
            if selectedRange.location == 0 {
                let backspace = UIKeyCommand(input: UIKeyCommand.inputDelete, modifierFlags: [], action: #selector(handleBackspaceAtStartCommand))
                backspace.wantsPriorityOverSystemBehavior = true
                commands.append(backspace)
            }
            if textStorage.length == 0 {
                let forwardDelete = UIKeyCommand(input: "\u{7f}", modifierFlags: [], action: #selector(handleForwardDeleteWhenEmptyCommand))
                forwardDelete.wantsPriorityOverSystemBehavior = true
                commands.append(forwardDelete)
            }
        }
        return commands.isEmpty ? super.keyCommands : commands + (super.keyCommands ?? [])
    }

    @objc private func handleAutoUp() { onAutocompleteMove?(-1) }
    @objc private func handleAutoDown() { onAutocompleteMove?(1) }
    @objc private func handleAutoAccept() { onAutocompleteAccept?() }
    @objc private func handleAutoDismiss() { onAutocompleteDismiss?() }
    @objc private func handleCodeTab() { onCodeTab?() }
    @objc private func handleCodeShiftTab() { onCodeShiftTab?() }
    @objc private func handleCodeExitDown() { onCodeExitDown?() }
    @objc private func handleBackspaceAtStartCommand() {
        if isEditable, !isComposing, selectedRange.length == 0, selectedRange.location == 0,
           onDeleteAtStart?() == true {
            return
        }
        deleteBackward()
    }
    @objc private func handleForwardDeleteWhenEmptyCommand() {
        if isEditable, !isComposing, selectedRange.length == 0, textStorage.length == 0,
           onForwardDeleteWhenEmpty?() == true {
            return
        }
    }

    private func isCaretOnFirstVisualLine() -> Bool {
        guard textStorage.length > 0 else { return true }
        let loc = min(selectedRange.location, max(0, textStorage.length - 1))
        let glyphIdx = layoutManager.glyphIndexForCharacter(at: loc)
        var firstRange = NSRange(location: 0, length: 0)
        _ = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstRange)
        return glyphIdx < NSMaxRange(firstRange)
    }

    private func isCaretOnLastVisualLine() -> Bool {
        guard textStorage.length > 0 else { return true }
        if selectedRange.location >= textStorage.length {
            return true
        }
        let totalGlyphs = layoutManager.numberOfGlyphs
        guard totalGlyphs > 0 else { return true }
        let lastGlyph = totalGlyphs - 1
        var lastRange = NSRange(location: 0, length: 0)
        _ = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: &lastRange)
        let caretGlyph = min(layoutManager.glyphIndexForCharacter(at: selectedRange.location), lastGlyph)
        return caretGlyph >= lastRange.location
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if isEditable,
           presses.count == 1,
           !isComposing,
           selectedRange.length == 0,
           let key = presses.first?.key,
           key.modifierFlags.intersection([.command, .control, .alternate, .shift]).isEmpty {
            if selectedRange.location == 0,
               key.keyCode == .keyboardDeleteOrBackspace,
               onDeleteAtStart?() == true {
                return
            }
            if textStorage.length == 0,
               key.keyCode == .keyboardDeleteForward,
               onForwardDeleteWhenEmpty?() == true {
                return
            }
            if selectedRange.location >= textStorage.length,
               key.keyCode == .keyboardDeleteForward,
               onForwardDeleteAtEnd?() == true {
                return
            }
            if key.keyCode == .keyboardUpArrow,
               isAutocompleteVisible?() != true,
               isCaretOnFirstVisualLine(),
               onArrowUpAtStart?() == true {
                return
            }
            if key.keyCode == .keyboardLeftArrow,
               isAutocompleteVisible?() != true,
               selectedRange.location == 0,
               onArrowUpAtStart?() == true {
                return
            }
            if key.keyCode == .keyboardDownArrow,
               isAutocompleteVisible?() != true,
               isCaretOnLastVisualLine(),
               onArrowDownAtEnd?() == true {
                return
            }
            if key.keyCode == .keyboardRightArrow,
               isAutocompleteVisible?() != true,
               selectedRange.location >= textStorage.length,
               onArrowDownAtEnd?() == true {
                return
            }
        }
        super.pressesBegan(presses, with: event)
    }

    override func deleteBackward() {
        if !isComposing && selectedRange.length == 0 {
            if selectedRange.location == 0, onDeleteAtStart?() == true {
                return
            }
            if onCodeBackspace?() == true {
                return
            }
            let loc = selectedRange.location
            if loc >= 2 {
                let ns = textStorage.mutableString
                if loc <= ns.length, ns.character(at: loc - 1) == 10, ns.character(at: loc - 2) == 13 {
                    // Delete the full CRLF pair instead of leaving an orphan CR.
                    selectedRange = NSRange(location: loc - 2, length: 2)
                }
            }
        }
        super.deleteBackward()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if event?.type == .touches, self.point(inside: point, with: event) {
            lastTouchPoint = point
            lastTouchTime = CACurrentMediaTime()
        }
        return super.hitTest(point, with: event)
    }

    weak var collaborationOverlay: CollaboratorMarkerOverlay?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        collaborationOverlay?.localInputBegan()
        if let touch = touches.first {
            lastTouchPoint = touch.location(in: self)
            lastTouchTime = CACurrentMediaTime()
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        lastTouchPoint = nil
        super.touchesCancelled(touches, with: event)
    }

    #if DEBUG || SPITI_EDITOR_PERF
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, TypingPerfProbe.shared.isEnabled {
            attemptPerfProbeFocus(remainingAttempts: 24)
        }
    }

    private func attemptPerfProbeFocus(remainingAttempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.window != nil, self.isEditable else { return }
            if !self.isFirstResponder {
                _ = self.becomeFirstResponder()
            }
            if self.isFirstResponder {
                let mid = min(self.text.utf16.count, max(0, self.text.utf16.count / 2))
                self.selectedRange = NSRange(location: mid, length: 0)
                TypingPerfProbe.shared.markEditorReady()
            } else if remainingAttempts > 1 {
                self.attemptPerfProbeFocus(remainingAttempts: remainingAttempts - 1)
            }
        }
    }
    #endif

    private static var cachedPasteboardChangeCount: Int = -1
    private static var cachedPasteboardHasAttachments: Bool = false

    private static func pasteboardHasAttachmentsCached() -> Bool {
        let pasteboard = UIPasteboard.general
        let count = pasteboard.changeCount
        if count != cachedPasteboardChangeCount {
            cachedPasteboardChangeCount = count
            cachedPasteboardHasAttachments = WorkspaceMedia.pasteboardHasAttachment(in: pasteboard)
        }
        return cachedPasteboardHasAttachments
    }

    override func target(forAction action: Selector, withSender sender: Any?) -> Any? {
        // When Writing Tools is explicitly disabled on this editor, stop the responder
        // chain walk here instead of letting UIKitCore traverse every ancestor
        // UIHostingController/_UIHostingView (O(depth^2) on every Mac Catalyst keystroke).
        if action == #selector(UIResponder.showWritingTools(_:)), writingToolsBehavior == .none {
            return nil
        }
        return super.target(forAction: action, withSender: sender)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(handleBackspaceAtStartCommand) {
            return isEditable && !isComposing && selectedRange.length == 0 && selectedRange.location == 0
        }
        if action == #selector(handleForwardDeleteWhenEmptyCommand) {
            return isEditable && !isComposing && selectedRange.length == 0 && textStorage.length == 0
        }
        if super.canPerformAction(action, withSender: sender) {
            return true
        }
        if action == #selector(UIResponderStandardEditActions.paste(_:)),
           isEditable,
           Self.pasteboardHasAttachmentsCached() {
            return true
        }
        return false
    }

    override func paste(_ sender: Any?) {
        if isEditable, WorkspaceMedia.pasteboardHasAttachment() {
            let result = WorkspaceMedia.extractPasteboardAttachments()
            if !result.attachments.isEmpty || result.rejectedMarkdownOrDirectory {
                onPasteAttachments?(result)
                return
            }
        }
        if isEditable, let text = UIPasteboard.general.string, onPasteText?(text) == true { return }
        super.paste(sender)
    }

    override func copy(_ sender: Any?) {
        super.copy(sender)
        stripObjectReplacementFromPasteboard()
    }

    override func cut(_ sender: Any?) {
        super.cut(sender)
        stripObjectReplacementFromPasteboard()
    }

    private func stripObjectReplacementFromPasteboard() {
        guard let copied = UIPasteboard.general.string, copied.contains("\u{FFFC}") else { return }
        UIPasteboard.general.string = copied.replacingOccurrences(of: "\u{FFFC}", with: "")
    }
}

/// Presents native attributed text while persisting scoped edits to its Markdown source.
struct SegmentedProseTextView: UIViewRepresentable {
    @Binding var markdown: String
    @Binding var actionTrigger: SegmentedProseAction
    let isEditable: Bool
    let accentUIColor: UIColor
    var appearance: AppearanceSettings = .default
    let requestFocusToken: Int
    let workspaceRevisionTick: Int
    var linkPresentationRevision: Int = 0
    let resolveLinkPresentation: (String) -> PluginLinkPresentation?
    let onFocusChanged: (Bool) -> Void
    let onActiveStateChanged: (SegmentedProseActiveState) -> Void
    let onOpenLink: (String) -> Void
    let onOpenTag: (String) -> Void
    let onPromoteLine: (String) -> String?
    var onOpenCreatedPage: (String) -> Void = { _ in }
    let onSpawnChecklist: (String, String, String) -> Void
    let onAttach: (EditorAttachmentAction) -> Void
    var canTakePhoto: Bool = false
    let onInsertAttachments: (WorkspaceMedia.AttachmentExtractionResult, String, String) -> Void
    let onBackspaceAtStart: () -> Bool
    var onForwardDeleteWhenEmpty: () -> Bool = { false }
    var onForwardDeleteAtEnd: () -> Bool = { false }
    var documentUndoManager: UndoManager? = nil
    var onSelectionChanged: ((NSRange) -> Void)? = nil
    var onArrowUpAtStart: () -> Bool = { false }
    var onArrowDownAtEnd: () -> Bool = { false }
    var liveMarkers: [LiveCollaboratorMarker] = []
    var liveHighlights: [AuthoredRange] = []
    var requestedSourceOffset: Int? = nil
    var requestedSourceSelection: NSRange? = nil
    var roster: HouseholdRoster? = nil
    var onSourceSelection: (Range<Int>?) -> Void = { _ in }
    var autocompleteItems: (SegmentedAutocompleteTrigger) -> [SegmentedAutocompleteItem] = { _ in [] }
    var pluginDecorations: [PluginEditorDecoration] = []
    var onTapPluginDecoration: ((_ pluginID: String, _ decorationID: String) -> Void)? = nil
    var pluginSelectionActions: ((_ blockSourceRange: NSRange, _ selectedText: String) -> [PluginEditorSelectionAction])? = nil
    var anchorMeasurementRanges: [EditorAnchorKey: Range<Int>] = [:]
    var onAnchorRectsChanged: (([EditorAnchorKey: CGRect]) -> Void)? = nil
    var toolbarSuppressionSession: SegmentedEditorSession? = nil
    var resolveHoverTarget: ((String, String) -> NavigationHoverTarget)? = nil
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    @Environment(\.navigationHoverPreview) private var hoverPreview
    #endif

    static func bulletLinkDescriptions(for entry: WorkspaceEntrySummary?) -> (short: String?, long: String?) {
        guard let entry else { return (nil, nil) }
        let short = entry.shortDescription.flatMap { raw -> String? in
            let normalized = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return normalized.isEmpty ? nil : normalized
        }
        let long = entry.description.flatMap { raw -> String? in
            let normalized = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: "\u{2028}")
                .replacingOccurrences(of: "\n", with: "\u{2028}")
                .replacingOccurrences(of: "\r", with: "\u{2028}")
            return normalized.isEmpty ? nil : normalized
        }
        return (short, long)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = MarkdownInputTextView()
        tv.delegate = context.coordinator
        tv.textDropDelegate = context.coordinator
        tv.isScrollEnabled = false
        tv.isEditable = isEditable
        tv.backgroundColor = .clear
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        tv.font = AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize)
        tv.textColor = .label
        tv.adjustsFontForContentSizeCategory = true
        tv.tintColor = accentUIColor
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.smartQuotesType = .no
        tv.configurePlainMacCatalystTyping()
        tv.documentUndoManager = documentUndoManager
        tv.onDeleteAtStart = { [weak coord = context.coordinator] in
            coord?.handleDeleteAtStart() ?? false
        }
        tv.onForwardDeleteWhenEmpty = { [weak coord = context.coordinator] in
            coord?.parent.onForwardDeleteWhenEmpty() ?? false
        }
        tv.onForwardDeleteAtEnd = { [weak coord = context.coordinator] in
            coord?.handleForwardDeleteAtEnd() ?? false
        }
        tv.onArrowUpAtStart = { [weak coord = context.coordinator] in
            coord?.parent.onArrowUpAtStart() ?? false
        }
        tv.onArrowDownAtEnd = { [weak coord = context.coordinator] in
            coord?.parent.onArrowDownAtEnd() ?? false
        }
        tv.onCodeBackspace = { [weak coord = context.coordinator] in
            coord?.handleCodeBackspace() ?? false
        }
        tv.isInsideCodeBlock = { [weak coord = context.coordinator] in
            coord?.isCaretInsideCodeBlock ?? false
        }
        tv.onCodeTab = { [weak coord = context.coordinator] in
            coord?.handleCodeIndent(outdent: false)
        }
        tv.onCodeShiftTab = { [weak coord = context.coordinator] in
            coord?.handleCodeIndent(outdent: true)
        }
        tv.canExitCodeBlockDown = { [weak coord = context.coordinator] in
            coord?.canExitCodeBlockDown ?? false
        }
        tv.onCodeExitDown = { [weak coord = context.coordinator] in
            coord?.handleCodeExitDown()
        }
        tv.onPasteAttachments = { [weak coord = context.coordinator] result in
            coord?.insertPastedAttachments(result)
        }
        tv.onPasteText = { [weak coordinator = context.coordinator] text in
            coordinator?.pasteURL(text) ?? false
        }
        tv.isAutocompleteVisible = { [weak coord = context.coordinator] in
            coord?.isAutocompleteVisible ?? false
        }
        tv.onAutocompleteMove = { [weak coord = context.coordinator] delta in
            coord?.moveAutocompleteSelection(by: delta)
        }
        tv.onAutocompleteAccept = { [weak coord = context.coordinator] in
            _ = coord?.acceptAutocompleteSelection()
        }
        tv.onAutocompleteDismiss = { [weak coord = context.coordinator] in
            coord?.dismissAutocomplete()
        }
        tv.onAppearanceChanged = { [weak coord = context.coordinator] in
            coord?.handleAppearanceChanged()
        }
        tv.onCompositionEnded = { [weak coord = context.coordinator] in
            coord?.finishNativeEdit()
        }

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tv.addGestureRecognizer(tap)

        #if targetEnvironment(macCatalyst)
        let hover = UIHoverGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleHover(_:)))
        tv.addGestureRecognizer(hover)
        context.coordinator.hoverPreview = hoverPreview
        #else
        let pointer = UIPointerInteraction(delegate: context.coordinator)
        tv.addInteraction(pointer)
        #endif

        #if !targetEnvironment(macCatalyst)
        let suppressed = toolbarSuppressionSession?.suppressesKeyboardEditingToolbar == true
        tv.inputAccessoryView = suppressed ? nil : context.coordinator.makeNativeKeyboardToolbar()
        if let session = toolbarSuppressionSession {
            context.coordinator.bindToolbarSuppression(session: session, textView: tv)
        }
        #endif

        let overlay = CollaboratorMarkerOverlay(textView: tv)
        overlay.frame = tv.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tv.addSubview(overlay)
        tv.collaborationOverlay = overlay
        context.coordinator.markerOverlay = overlay
        context.coordinator.textView = tv
        context.coordinator.lastFocusToken = requestFocusToken
        context.coordinator.lastRevisionTick = workspaceRevisionTick
        context.coordinator.lastLinkPresentationRevision = linkPresentationRevision
        context.coordinator.lastIsEditable = isEditable
        context.coordinator.lastAppearance = appearance
        context.coordinator.lastRosterSignature = WorkspaceMentions.RosterSignature(roster: roster)
        context.coordinator.loadMarkdown(markdown)
        if requestFocusToken > 0 && isEditable {
            if tv.window != nil {
                tv.becomeFirstResponder()
                context.coordinator.placeRequestedCaret()
            } else {
                DispatchQueue.main.async {
                    tv.becomeFirstResponder()
                    context.coordinator.placeRequestedCaret()
                }
            }
        }
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        #if targetEnvironment(macCatalyst)
        context.coordinator.hoverPreview = hoverPreview
        #endif
        if uiView.isEditable != isEditable {
            uiView.isEditable = isEditable
        }
        if !isEditable && uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.resignFirstResponder()
            }
        }
        if uiView.tintColor != accentUIColor {
            uiView.tintColor = accentUIColor
        }

        let isActivelyEditing = uiView.isFirstResponder
        let markdownChangedExternally = !context.coordinator.lastSyncedMarkdown.utf16.elementsEqual(markdown.utf16)
        let revisionChangedWhileIdle = !isActivelyEditing && context.coordinator.lastRevisionTick != workspaceRevisionTick
        let linkPresentationChanged = context.coordinator.lastLinkPresentationRevision != linkPresentationRevision
        let editabilityChanged = context.coordinator.lastIsEditable != isEditable
        let appearanceChanged = context.coordinator.lastAppearance != appearance
        let currentRosterSig = WorkspaceMentions.RosterSignature(roster: roster)
        let rosterChanged = context.coordinator.lastRosterSignature != currentRosterSig
        context.coordinator.lastIsEditable = isEditable
        context.coordinator.lastAppearance = appearance
        context.coordinator.lastRosterSignature = currentRosterSig
        context.coordinator.lastLinkPresentationRevision = linkPresentationRevision
        if !context.coordinator.isApplyingInternalEdit && (markdownChangedExternally || revisionChangedWhileIdle || linkPresentationChanged || appearanceChanged || rosterChanged) {
            context.coordinator.lastRevisionTick = workspaceRevisionTick
            context.coordinator.loadMarkdown(markdown, preservingCursor: isActivelyEditing)
        } else {
            context.coordinator.lastRevisionTick = workspaceRevisionTick
            if editabilityChanged && !context.coordinator.isApplyingInternalEdit {
                context.coordinator.loadMarkdown(markdown, preservingCursor: isActivelyEditing)
            }
        }

        if requestFocusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = requestFocusToken
            if isEditable {
                DispatchQueue.main.async {
                    uiView.becomeFirstResponder()
                    context.coordinator.placeRequestedCaret()
                }
            }
        }

        context.coordinator.updatePresence()
        context.coordinator.updatePluginDecorations(force: false)
        context.coordinator.reportAnchorRectsIfNeeded(force: false)

        if actionTrigger != .none {
            let act = actionTrigger
            DispatchQueue.main.async {
                self.actionTrigger = .none
                context.coordinator.perform(action: act)
            }
        }
    }

    static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let rawWidth = proposal.width ?? 680
        let width = rawWidth.isFinite ? max(0, rawWidth) : 680
        let height = context.coordinator.fittedHeight(forWidth: width, in: uiView)
        return CGSize(width: width, height: max(30, height))
    }

    final class Coordinator: NSObject, UITextViewDelegate, UITextDropDelegate, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
        var parent: SegmentedProseTextView
        weak var textView: MarkdownInputTextView?
        weak var markerOverlay: CollaboratorMarkerOverlay?
        private var projection = MarkdownEditingProjection(source: "")
        var lastSyncedMarkdown: String { projection.source }
        private var needsRefreshAfterComposition = false
        private var sourceCaret: Int?
        private var lastCaretDisplayLocation: Int?
        private var typingBold = false
        private var appliedEmptyHeadingTypingFont = false
        var lastIsEditable: Bool = false
        var lastAppearance: AppearanceSettings = .default
        var lastRosterSignature: WorkspaceMentions.RosterSignature = WorkspaceMentions.RosterSignature(roster: nil)
        var lastRevisionTick: Int = 0
        var lastLinkPresentationRevision: Int = 0
        #if targetEnvironment(macCatalyst)
        private var isHoveringInteractiveLink = false
        #endif
        var isApplyingInternalEdit = false
        var lastFocusToken: Int = 0
        private var styledLinks: [MarkdownProseStyler.StyledLinkRange] = []
        private var lastPluginDecorations: [PluginEditorDecoration] = []
        private var lastReportedAnchorRects: [EditorAnchorKey: CGRect] = [:]
        private var lastMeasuredAnchorRanges: [EditorAnchorKey: Range<Int>] = [:]
        private var lastAnchorLayoutGeneration: Int = -1
        private var lastAnchorContainerWidth: CGFloat = -1
        private var headings: [(range: NSRange, level: Int, delimiters: [NSRange])] = []
        private var strongDelimiters: [MarkdownEditingProjection.Delimiters] = []
        private var styledHashtags: [(range: NSRange, tag: String)] = []
        private var styledMentions: [NSRange] = []
        private var fencedCodeBlocks: [SegmentedDocumentCodec.FencedCodeBlockDescriptor] = []
        private var activeCodeBlockIndex: Int?
        private var appliedCodeInputTraits = false
        private var lastReportedActiveState: SegmentedProseActiveState?
        private var pendingSelectionTask: Task<Void, Never>?
        private var layoutGeneration: Int = 0
        private var lastReportedFittedHeight: CGFloat = 0
        #if !targetEnvironment(macCatalyst)
        private weak var toolbarSuppressionSession: SegmentedEditorSession?
        private var toolbarSuppressionToken: UUID?

        @MainActor
        func bindToolbarSuppression(session: SegmentedEditorSession, textView: UITextView) {
            if toolbarSuppressionSession === session, toolbarSuppressionToken != nil {
                return
            }
            if let oldSession = toolbarSuppressionSession, let oldToken = toolbarSuppressionToken {
                oldSession.unregisterKeyboardToolbarSuppressionObserver(oldToken)
            }
            toolbarSuppressionSession = session
            toolbarSuppressionToken = session.registerKeyboardToolbarSuppressionObserver { [weak self, weak textView] suppressed in
                guard let self, let textView else { return }
                textView.inputAccessoryView = suppressed ? nil : self.makeNativeKeyboardToolbar()
                if textView.isFirstResponder {
                    textView.reloadInputViews()
                }
            }
        }

        deinit {
            if let session = toolbarSuppressionSession, let token = toolbarSuppressionToken {
                Task { @MainActor in
                    session.unregisterKeyboardToolbarSuppressionObserver(token)
                }
            }
        }
        #endif
        private var cachedHeightGeneration: Int = -1
        private var cachedHeightsByWidth: [(width: CGFloat, height: CGFloat)] = []
        private var pendingNativeFastEdit: PendingNativeFastEdit?
        private(set) var nativeFastPathEditCount: Int = 0

        private struct PendingNativeFastEdit {
            let displayRange: NSRange
            let sourceRange: NSRange
            let replacement: String
            let priorSource: String
            let priorSelection: NSRange
            let expectedDisplayText: String
            let updatedSource: String
            let codeBlockIndex: Int?
        }

        struct DebugMetadataSnapshot {
            let projection: MarkdownEditingProjection
            let links: [MarkdownProseStyler.StyledLinkRange]
            let hashtags: [(range: NSRange, tag: String)]
            let headings: [(range: NSRange, level: Int, delimiters: [NSRange])]
            let strongDelimiters: [MarkdownEditingProjection.Delimiters]
            let fencedCodeBlocks: [SegmentedDocumentCodec.FencedCodeBlockDescriptor]
        }

        func debugMetadataSnapshot() -> DebugMetadataSnapshot {
            DebugMetadataSnapshot(
                projection: projection,
                links: styledLinks,
                hashtags: styledHashtags,
                headings: headings,
                strongDelimiters: strongDelimiters,
                fencedCodeBlocks: fencedCodeBlocks
            )
        }
        #if !targetEnvironment(macCatalyst)
        private weak var keyboardToolbar: ScrollingKeyboardToolbar?
        #endif

        private var hasCreatedAutocompletePopover = false
        private lazy var autocompletePopover: SegmentedAutocompletePopover = {
            hasCreatedAutocompletePopover = true
            let pop = SegmentedAutocompletePopover()
            pop.onSelect = { [weak self] item in
                self?.applyAutocompleteSelection(item)
            }
            return pop
        }()
        private var activeAutocompleteTrigger: SegmentedAutocompleteTrigger?
        private var delimiterPairState = DelimiterPairSessionState()

        init(_ parent: SegmentedProseTextView) {
            self.parent = parent
        }

        func teardown() {
            #if targetEnvironment(macCatalyst)
            if isHoveringInteractiveLink {
                isHoveringInteractiveLink = false
                MacLinkHoverCursor.exit(owner: ObjectIdentifier(self), restore: .arrow)
            }
            #endif
            pendingSelectionTask?.cancel()
            pendingSelectionTask = nil
            pendingNativeFastEdit = nil
            delimiterPairState.reset()
            textView?.endSuppressingNativeUndo()
            activeAutocompleteTrigger = nil
            if hasCreatedAutocompletePopover {
                autocompletePopover.detach()
            }
        }

        var isAutocompleteVisible: Bool {
            hasCreatedAutocompletePopover && autocompletePopover.isVisible
        }

        func moveAutocompleteSelection(by delta: Int) {
            autocompletePopover.moveSelection(by: delta)
        }

        func acceptAutocompleteSelection() -> Bool {
            autocompletePopover.acceptCurrentSelection()
        }

        func dismissAutocomplete() {
            activeAutocompleteTrigger = nil
            if hasCreatedAutocompletePopover {
                autocompletePopover.dismiss()
            }
        }

        // MARK: - Markdown and native selection

        private var sourceSelection: NSRange {
            let display = textView?.selectedRange ?? NSRange(location: 0, length: 0)
            if let sourceCaret, display.length == 0,
               projection.displayRange(forSourceRange: NSRange(location: sourceCaret, length: 0)) == display {
                return NSRange(location: sourceCaret, length: 0)
            }
            return projection.sourceRange(forDisplayRange: display)
        }

        func loadMarkdown(_ markdown: String, preservingCursor: Bool = false) {
            guard textView?.isComposing != true else {
                needsRefreshAfterComposition = true
                return
            }
            let selection: NSRange
            if preservingCursor {
                let current = sourceSelection
                selection = LiveCursor.relocate(current, from: projection.source, to: markdown, using: parent.liveHighlights)
                    ?? SourceDifference(from: projection.source, to: markdown).relocate(current)
            } else {
                selection = NSRange(location: 0, length: 0)
            }
            show(markdown, selection: selection)
            delimiterPairState.reset()
            if !preservingCursor { sourceCaret = nil }
        }

        var isCaretInsideCodeBlock: Bool {
            fencedCodeBlocks.contains { $0.contains(offset: sourceSelection.location) }
        }

        private func syncCodeInputTraits(insideCodeBlock: Bool) {
            #if targetEnvironment(macCatalyst)
            guard appliedCodeInputTraits == nil else { return }
            textView?.configurePlainMacCatalystTyping()
            appliedCodeInputTraits = insideCodeBlock
            #else
            guard let tv = textView, insideCodeBlock != appliedCodeInputTraits else { return }
            appliedCodeInputTraits = insideCodeBlock
            tv.smartQuotesType = .no
            tv.smartDashesType = insideCodeBlock ? .no : .default
            tv.autocorrectionType = insideCodeBlock ? .no : .default
            tv.autocapitalizationType = insideCodeBlock ? .none : .sentences
            tv.spellCheckingType = insideCodeBlock ? .no : .default
            #endif
        }

        func handleCodeBackspace() -> Bool {
            if let pairEdit = DelimiterPairEditEngine.backspaceEdit(
                in: projection.source,
                selection: sourceSelection
            ) {
                applyMarkdownEdit(pairEdit)
                return true
            }
            guard isCaretInsideCodeBlock else { return false }
            guard let edit = CodeBlockEditEngine.softIndentBackspaceEdit(
                in: projection.source,
                selection: sourceSelection
            ) else { return false }
            applyMarkdownEdit(edit)
            return true
        }

        var canExitCodeBlockDown: Bool {
            CodeBlockEditEngine.exitBottomBlockEdit(in: projection.source, selection: sourceSelection) != nil
        }

        func handleCodeExitDown() {
            guard let edit = CodeBlockEditEngine.exitBottomBlockEdit(
                in: projection.source,
                selection: sourceSelection
            ) else { return }
            applyMarkdownEdit(edit)
        }

        func handleCodeIndent(outdent: Bool) {
            guard let edit = CodeBlockEditEngine.indentEdit(
                in: projection.source,
                selection: sourceSelection,
                outdent: outdent
            ) else { return }
            applyMarkdownEdit(edit)
        }

        private func styled(_ source: String, selection: NSRange? = nil) -> MarkdownProseStyler.StyledResult {
            let activeSelection = (textView?.isFirstResponder == true) ? selection : nil
            return MarkdownProseStyler.style(
                markdown: source,
                accentColor: parent.accentUIColor,
                appearance: parent.appearance,
                activeSourceSelection: activeSelection,
                roster: parent.roster,
                resolveLinkPresentation: parent.resolveLinkPresentation,
                traitCollection: textView?.traitCollection ?? .current
            )
        }

        func fittedHeight(forWidth width: CGFloat, in uiView: UITextView) -> CGFloat {
            let horizontalInset = uiView.textContainerInset.left + uiView.textContainerInset.right
            let targetContainerWidth = max(0, width - horizontalInset)
            let isComposing = (uiView as? MarkdownInputTextView)?.isComposing == true

            if !isComposing, cachedHeightGeneration == layoutGeneration,
               let cached = cachedHeightsByWidth.first(where: { abs($0.width - width) <= 0.25 }) {
                if abs(uiView.textContainer.size.width - targetContainerWidth) > 0.25 {
                    uiView.textContainer.size = CGSize(width: targetContainerWidth, height: .greatestFiniteMagnitude)
                }
                reportAnchorRectsIfNeeded(force: false)
                return cached.height
            }

            if abs(uiView.textContainer.size.width - targetContainerWidth) > 0.25
                || uiView.textContainer.size.height != .greatestFiniteMagnitude {
                uiView.textContainer.size = CGSize(width: targetContainerWidth, height: .greatestFiniteMagnitude)
            }
            uiView.layoutManager.ensureLayout(for: uiView.textContainer)
            let used = uiView.layoutManager.usedRect(for: uiView.textContainer)
            let height = ceil(used.height + uiView.textContainerInset.top + uiView.textContainerInset.bottom)
            reportAnchorRectsIfNeeded(force: false)

            if !isComposing {
                if cachedHeightGeneration != layoutGeneration {
                    cachedHeightGeneration = layoutGeneration
                    cachedHeightsByWidth.removeAll(keepingCapacity: true)
                }
                if cachedHeightsByWidth.count >= 8 {
                    cachedHeightsByWidth.removeFirst()
                }
                cachedHeightsByWidth.append((width: width, height: height))
            }
            lastReportedFittedHeight = height
            return height
        }

        private func invalidateIntrinsicContentSizeIfHeightChanged(in tv: UITextView) {
            let width = tv.bounds.width
            guard width > 1 else { return }
            let previousHeight = lastReportedFittedHeight
            let nextHeight = fittedHeight(forWidth: width, in: tv)
            if abs(nextHeight - previousHeight) > 0.5 || abs(nextHeight - tv.bounds.height) > 0.5 {
                tv.invalidateIntrinsicContentSize()
            }
        }

        private func show(_ markdown: String, selection: NSRange, styled prepared: MarkdownProseStyler.StyledResult? = nil) {
            guard let tv = textView else { return }
            let result = prepared ?? styled(markdown, selection: selection)
            projection = result.projection
            styledLinks = result.links
            styledHashtags = result.hashtags
            styledMentions = result.mentions
            headings = result.headingSourceRanges
            strongDelimiters = result.strongDelimiters
            fencedCodeBlocks = result.fencedCodeBlocks
            activeCodeBlockIndex = tv.isFirstResponder
                ? fencedCodeBlocks.firstIndex(where: { $0.intersects(selection: selection) })
                : nil
            syncCodeInputTraits(insideCodeBlock: activeCodeBlockIndex != nil)
            sourceCaret = selection.length == 0 ? selection.location : nil

            isApplyingInternalEdit = true
            let didMutateStorage = patchTextStorage(tv.textStorage, to: result.attributedText, in: tv)
            if didMutateStorage {
                layoutGeneration &+= 1
                invalidateIntrinsicContentSizeIfHeightChanged(in: tv)
            }
            let targetRange = projection.displayRange(forSourceRange: selection)
            if tv.selectedRange != targetRange {
                tv.selectedRange = targetRange
            }
            isApplyingInternalEdit = false
            updateTypingAttributes()
            updatePluginDecorations(force: true)
            reportAnchorRectsIfNeeded(force: true)
        }

        func reportAnchorRectsIfNeeded(force: Bool) {
            guard let onChange = parent.onAnchorRectsChanged, let tv = textView else { return }
            let ranges = parent.anchorMeasurementRanges
            if ranges.isEmpty {
                if !lastReportedAnchorRects.isEmpty {
                    lastReportedAnchorRects = [:]
                    lastMeasuredAnchorRanges = [:]
                    DispatchQueue.main.async {
                        onChange([:])
                    }
                }
                return
            }

            let containerWidth = tv.textContainer.size.width
            guard containerWidth > 1 else { return }
            if !force,
               ranges == lastMeasuredAnchorRanges,
               lastAnchorLayoutGeneration == layoutGeneration,
               abs(containerWidth - lastAnchorContainerWidth) <= 0.25 {
                return
            }

            let lm = tv.layoutManager
            let container = tv.textContainer
            lm.ensureLayout(for: container)

            let sourceLen = projection.source.utf16.count
            let storageLen = tv.textStorage.length
            let inset = tv.textContainerInset

            @inline(__always)
            func roundHalf(_ v: CGFloat) -> CGFloat {
                (v * 2).rounded() / 2
            }

            var measured: [EditorAnchorKey: CGRect] = [:]
            measured.reserveCapacity(ranges.count)

            for (key, sourceRange) in ranges {
                let clampedStart = max(0, min(sourceRange.lowerBound, sourceLen))
                let clampedEnd = max(clampedStart, min(sourceRange.upperBound, sourceLen))
                let displayRange = projection.displayRange(
                    forSourceRange: NSRange(location: clampedStart, length: clampedEnd - clampedStart)
                )

                var rect: CGRect
                if storageLen == 0 {
                    let lineHeight = ceil((tv.font ?? UIFont.preferredFont(forTextStyle: .body)).lineHeight)
                    rect = CGRect(x: inset.left, y: inset.top, width: 2, height: max(14, lineHeight))
                } else if displayRange.length > 0 {
                    let loc = max(0, min(displayRange.location, storageLen - 1))
                    let endLoc = max(loc + 1, min(NSMaxRange(displayRange), storageLen))
                    let glyphRange = lm.glyphRange(
                        forCharacterRange: NSRange(location: loc, length: endLoc - loc),
                        actualCharacterRange: nil
                    )
                    if glyphRange.location != NSNotFound && glyphRange.length > 0 {
                        var lineGlyphRange = NSRange(location: 0, length: 0)
                        _ = lm.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: &lineGlyphRange)
                        let firstLineGlyphs = NSIntersectionRange(glyphRange, lineGlyphRange)
                        let targetGlyphs = firstLineGlyphs.length > 0
                            ? firstLineGlyphs
                            : NSRange(location: glyphRange.location, length: 1)
                        var r = lm.boundingRect(forGlyphRange: targetGlyphs, in: container)
                        r.origin.x += inset.left
                        r.origin.y += inset.top
                        rect = r
                    } else {
                        let lineHeight = ceil((tv.font ?? UIFont.preferredFont(forTextStyle: .body)).lineHeight)
                        rect = CGRect(x: inset.left, y: inset.top, width: 2, height: max(14, lineHeight))
                    }
                } else {
                    let loc = max(0, min(displayRange.location, storageLen))
                    if loc == storageLen,
                       tv.textStorage.string.hasSuffix("\n"),
                       lm.extraLineFragmentRect.height > 0 {
                        var r = lm.extraLineFragmentUsedRect
                        r.origin.x += inset.left
                        r.origin.y += inset.top
                        r.size.width = max(2, r.size.width)
                        rect = r
                    } else {
                        let clampedChar = min(loc, storageLen - 1)
                        let glyphIdx = lm.glyphIndexForCharacter(at: clampedChar)
                        if glyphIdx < lm.numberOfGlyphs {
                            let glyphRect = lm.boundingRect(
                                forGlyphRange: NSRange(location: glyphIdx, length: 1),
                                in: container
                            )
                            let x = inset.left + (loc >= storageLen ? glyphRect.maxX : glyphRect.minX)
                            rect = CGRect(
                                x: x,
                                y: inset.top + glyphRect.minY,
                                width: 2,
                                height: max(14, glyphRect.height)
                            )
                        } else {
                            let lineHeight = ceil((tv.font ?? UIFont.preferredFont(forTextStyle: .body)).lineHeight)
                            rect = CGRect(x: inset.left, y: inset.top, width: 2, height: max(14, lineHeight))
                        }
                    }
                }

                measured[key] = CGRect(
                    x: roundHalf(rect.origin.x),
                    y: roundHalf(rect.origin.y),
                    width: max(1, roundHalf(rect.size.width)),
                    height: max(1, roundHalf(rect.size.height))
                )
            }

            lastMeasuredAnchorRanges = ranges
            lastAnchorLayoutGeneration = layoutGeneration
            lastAnchorContainerWidth = containerWidth

            guard measured != lastReportedAnchorRects else { return }
            lastReportedAnchorRects = measured
            DispatchQueue.main.async {
                onChange(measured)
            }
        }

        func updatePluginDecorations(force: Bool) {
            let incoming = parent.pluginDecorations
            if !force && incoming == lastPluginDecorations { return }
            lastPluginDecorations = incoming
            guard let lm = textView?.layoutManager as? SegmentedPillLayoutManager else { return }
            let sourceLen = projection.source.utf16.count
            let projected: [SideTableDecoration] = incoming.compactMap { deco in
                let start = max(0, min(deco.utf16SourceRange.lowerBound, sourceLen))
                let end = max(start, min(deco.utf16SourceRange.upperBound, sourceLen))
                let displayRange = projection.displayRange(
                    forSourceRange: NSRange(location: start, length: end - start)
                )
                let style: SideTableDecorationStyle
                switch deco.style {
                case .highlight(let color):
                    style = .highlight(UIColor(color))
                case .caretMarker(let color):
                    style = .caretMarker(UIColor(color))
                }
                return SideTableDecoration(
                    id: deco.id,
                    pluginID: deco.pluginID,
                    displayRange: displayRange,
                    style: style
                )
            }
            lm.setSideTableDecorations(projected)
        }

        @discardableResult
        private func patchTextStorage(
            _ storage: NSTextStorage,
            to target: NSAttributedString,
            in tv: UITextView
        ) -> Bool {
            let change = SourceDifference(from: storage.string, to: target.string)
            var isEditing = false
            var pillChangedRanges: [NSRange] = []

            let insertedLength = change.replacement.utf16.count
            let insertedRange = NSRange(location: change.range.location, length: insertedLength)

            if !change.isEmpty {
                let inserted = target.attributedSubstring(from: insertedRange)
                if Self.hasPillAttribute(in: storage, range: change.range)
                    || Self.hasPillAttribute(in: inserted, range: NSRange(location: 0, length: inserted.length)) {
                    pillChangedRanges.append(insertedRange)
                }
                storage.beginEditing()
                isEditing = true
                storage.replaceCharacters(in: change.range, with: inserted)
            }

            // Sync any differing attribute runs outside the replaced substring (e.g. a
            // syntax edit like opening a code fence or bold marker that restyles neighbors).
            func syncAttributes(in scanRange: NSRange) {
                var pos = scanRange.location
                let end = NSMaxRange(scanRange)
                while pos < end {
                    var targetRun = NSRange(location: 0, length: 0)
                    let targetAttrs = target.attributes(at: pos, effectiveRange: &targetRun)
                    var currentRun = NSRange(location: 0, length: 0)
                    let currentAttrs = storage.attributes(at: pos, effectiveRange: &currentRun)
                    let stepEnd = min(end, min(NSMaxRange(targetRun), NSMaxRange(currentRun)))
                    let stepRange = NSRange(location: pos, length: stepEnd - pos)
                    if !Self.attributesEqual(currentAttrs, targetAttrs) {
                        if !isEditing {
                            storage.beginEditing()
                            isEditing = true
                        }
                        if !Self.pillColorsEqual(currentAttrs[.segmentedPillColor], targetAttrs[.segmentedPillColor])
                            || !Self.surfaceInfoEqual(currentAttrs[.codeBlockSurface], targetAttrs[.codeBlockSurface])
                            || (currentAttrs[.attachment] as? NSObject) != (targetAttrs[.attachment] as? NSObject) {
                            pillChangedRanges.append(stepRange)
                        }
                        storage.setAttributes(targetAttrs, range: stepRange)
                    }
                    pos = stepEnd
                }
            }

            if change.isEmpty {
                if target.length > 0 {
                    syncAttributes(in: NSRange(location: 0, length: target.length))
                }
            } else {
                if change.range.location > 0 {
                    syncAttributes(in: NSRange(location: 0, length: change.range.location))
                }
                let suffixStart = NSMaxRange(insertedRange)
                if suffixStart < target.length {
                    syncAttributes(in: NSRange(location: suffixStart, length: target.length - suffixStart))
                }
            }

            if isEditing {
                storage.endEditing()
            }

            if !pillChangedRanges.isEmpty {
                if storage.length == 0 {
                    tv.setNeedsDisplay()
                } else {
                    for range in pillChangedRanges {
                        let expandedStart = max(0, min(range.location, storage.length) - 1)
                        let expandedEnd = min(storage.length, max(NSMaxRange(range), range.location) + 1)
                        if expandedEnd > expandedStart {
                            tv.layoutManager.invalidateDisplay(
                                forCharacterRange: NSRange(location: expandedStart, length: expandedEnd - expandedStart)
                            )
                        }
                    }
                }
            }

            return isEditing
        }

        private static func hasPillAttribute(in attributed: NSAttributedString, range: NSRange) -> Bool {
            guard range.length > 0, NSMaxRange(range) <= attributed.length else { return false }
            var found = false
            attributed.enumerateAttribute(.segmentedPillColor, in: range, options: []) { value, _, stop in
                if value != nil {
                    found = true
                    stop.pointee = true
                }
            }
            if found { return true }
            attributed.enumerateAttribute(.codeBlockSurface, in: range, options: []) { value, _, stop in
                if value != nil {
                    found = true
                    stop.pointee = true
                }
            }
            return found
        }

        private static func surfaceInfoEqual(_ lhs: Any?, _ rhs: Any?) -> Bool {
            switch (lhs as? CodeBlockSurfaceInfo, rhs as? CodeBlockSurfaceInfo) {
            case (nil, nil):
                return true
            case let (l?, r?):
                return l === r || l.isEqual(r)
            default:
                return false
            }
        }

        private static func pillColorsEqual(_ lhs: Any?, _ rhs: Any?) -> Bool {
            switch (lhs as? UIColor, rhs as? UIColor) {
            case (nil, nil):
                return true
            case let (l?, r?):
                return l === r || l.isEqual(r)
            default:
                return false
            }
        }

        private static func attributesEqual(
            _ lhs: [NSAttributedString.Key: Any],
            _ rhs: [NSAttributedString.Key: Any]
        ) -> Bool {
            guard lhs.count == rhs.count else { return false }
            for (key, lval) in lhs {
                guard let rval = rhs[key] else { return false }
                if let lObj = lval as? NSObject, let rObj = rval as? NSObject {
                    if lObj !== rObj && !lObj.isEqual(rObj) { return false }
                } else {
                    return false
                }
            }
            return true
        }

        private func updateTypingAttributes(forcePlainBody: Bool = false) {
            guard let tv = textView else { return }
            let insideCode = isCaretInsideCodeBlock
            let emptyHeadingLevel: Int? = {
                guard !forcePlainBody, !insideCode, !typingBold, !headings.isEmpty else { return nil }
                let displaySel = tv.selectedRange
                guard displaySel.length == 0 else { return nil }
                // O(1) gate: an empty confirmed heading can only occur on an empty display line
                // that coincides with a projected (hidden prefix) span.
                let storage = tv.textStorage.mutableString
                let len = storage.length
                let loc = displaySel.location
                let atLineStart = loc == 0 || (loc <= len && {
                    let prev = storage.character(at: loc - 1)
                    return prev == 10 || prev == 13
                }())
                let atLineEnd = loc >= len || {
                    let cur = storage.character(at: loc)
                    return cur == 10 || cur == 13
                }()
                guard atLineStart && atLineEnd, !projection.isOutsideAllSpans(displayRange: displaySel) else {
                    return nil
                }
                let sel = sourceSelection
                guard sel.length == 0 else { return nil }
                return headings.first(where: { heading in
                    guard let prefix = heading.delimiters.first,
                          heading.range.location == prefix.location,
                          NSMaxRange(prefix) == NSMaxRange(heading.range),
                          sel.location == NSMaxRange(prefix) else { return false }
                    let prefixText = (projection.source as NSString).substring(with: prefix)
                    return prefixText.last == " " || prefixText.last == "\t"
                })?.level
            }()
            let shouldResetEmptyHeadingFont = emptyHeadingLevel == nil && appliedEmptyHeadingTypingFont
            guard tv.textStorage.length == 0
                || typingBold
                || forcePlainBody
                || insideCode
                || emptyHeadingLevel != nil
                || shouldResetEmptyHeadingFont else { return }
            let baseFont = AppearanceTypography.uiFont(for: parent.appearance.bodyFont, textStyle: .body, fontSize: parent.appearance.fontSize)
            let desiredFont: UIFont
            if insideCode {
                appliedEmptyHeadingTypingFont = false
                desiredFont = UIFont.monospacedSystemFont(ofSize: max(11, baseFont.pointSize - 1.5), weight: .regular)
            } else if let emptyHeadingLevel {
                appliedEmptyHeadingTypingFont = true
                desiredFont = AppearanceTypography.headingUIFont(for: parent.appearance, level: emptyHeadingLevel)
            } else if typingBold {
                appliedEmptyHeadingTypingFont = false
                desiredFont = baseFont.fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: baseFont.pointSize) } ?? baseFont
            } else if shouldResetEmptyHeadingFont, !forcePlainBody, tv.textStorage.length > 0 {
                appliedEmptyHeadingTypingFont = false
                let sampleIndex = tv.selectedRange.location > 0
                    ? min(tv.selectedRange.location - 1, tv.textStorage.length - 1)
                    : 0
                desiredFont = (tv.textStorage.attribute(.font, at: sampleIndex, effectiveRange: nil) as? UIFont) ?? baseFont
            } else {
                appliedEmptyHeadingTypingFont = false
                desiredFont = baseFont
            }
            if let existingFont = tv.typingAttributes[.font] as? UIFont,
               existingFont.isEqual(desiredFont),
               let existingColor = tv.typingAttributes[.foregroundColor] as? UIColor,
               existingColor.isEqual(UIColor.label) {
                return
            }
            var next = tv.typingAttributes
            next[.font] = desiredFont
            next[.foregroundColor] = UIColor.label
            tv.typingAttributes = next
        }

        func handleAppearanceChanged() {
            guard !isApplyingInternalEdit, textView?.isComposing != true else { return }
            show(projection.source, selection: sourceSelection)
        }

        private func commitSource(_ updated: String, selection: NSRange) {
            let change = SourceDifference(from: projection.source, to: updated)
            applyMarkdownEdit(MarkdownEdit(range: change.range, replacement: change.replacement, selection: selection))
        }

        func placeRequestedCaret() {
            guard let tv = textView else { return }
            let maxLen = projection.source.utf16.count
            let selection: NSRange
            if let requested = parent.requestedSourceSelection {
                let loc = max(0, min(requested.location, maxLen))
                let len = max(0, min(requested.length, maxLen - loc))
                selection = NSRange(location: loc, length: len)
            } else {
                let offset = parent.requestedSourceOffset ?? maxLen
                selection = NSRange(location: max(0, min(offset, maxLen)), length: 0)
            }
            sourceCaret = nil
            tv.selectedRange = projection.displayRange(forSourceRange: selection)
        }

        func updatePresence() {
            guard let markerOverlay else { return }
            guard textView?.isComposing != true else { return }
            func display(_ range: Range<Int>) -> Range<Int> {
                let mapped = projection.displayRange(forSourceRange: NSRange(range))
                return mapped.location..<NSMaxRange(mapped)
            }
            markerOverlay.update(
                markers: parent.liveMarkers.map {
                    LiveCollaboratorMarker(
                        endpoint: $0.endpoint,
                        name: $0.name,
                        editing: $0.editing,
                        range: display($0.range),
                        showNameUntil: $0.showNameUntil,
                        actorID: $0.actorID, selectionOnly: $0.selectionOnly
                    )
                },
                highlights: projection.source == parent.markdown ? parent.liveHighlights.map {
                    $0.mapped(to: display($0.range))
                } : [],
                expectedDisplayText: parent.liveHighlights.isEmpty ? nil : projection.displayText,
                drawsPendingText: projection.displayText == projection.source
            )
        }

        // MARK: - Source edits and Undo

        func insertPastedAttachments(_ result: WorkspaceMedia.AttachmentExtractionResult) {
            guard parent.isEditable else {
                for item in result.attachments { item.cleanupIfTemporary() }
                return
            }
            let split = SegmentedDocumentCodec.splitProseForBlockInsertion(
                projection.source,
                atUTF16Offset: sourceSelection.location
            )
            parent.onInsertAttachments(result, split.before, split.after)
        }

        // MARK: - UITextDropDelegate (Attachment Drag & Drop)

        func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable,
            willBecomeEditableForDrop drop: any UITextDropRequest
        ) -> UITextDropEditability {
            parent.isEditable ? .yes : .no
        }

        func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable,
            proposalForDrop drop: any UITextDropRequest
        ) -> UITextDropProposal {
            guard parent.isEditable else {
                return UITextDropProposal(operation: .forbidden)
            }
            let providers = drop.dropSession.items.map(\.itemProvider)
            if WorkspaceMedia.canAcceptAttachmentDrop(providers) {
                let proposal = UITextDropProposal(operation: .copy)
                proposal.dropAction = .insert
                proposal.dropPerformer = .delegate
                proposal.dropProgressMode = .custom
                return proposal
            }
            return drop.suggestedProposal
        }

        func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable,
            willPerformDrop drop: any UITextDropRequest
        ) {
            guard parent.isEditable else { return }
            let providers = drop.dropSession.items.map(\.itemProvider)
            guard WorkspaceMedia.canAcceptAttachmentDrop(providers) else { return }
            let displayOffset: Int
            if let tv = textView {
                let raw = tv.offset(from: tv.beginningOfDocument, to: drop.dropPosition)
                displayOffset = max(0, min(raw, tv.textStorage.length))
            } else {
                displayOffset = 0
            }
            let sourceOffset = projection.sourceRange(
                forDisplayRange: NSRange(location: displayOffset, length: 0)
            ).location
            let split = SegmentedDocumentCodec.splitProseForBlockInsertion(
                projection.source,
                atUTF16Offset: sourceOffset
            )
            WorkspaceMedia.loadAttachments(from: providers) { [weak self] result in
                guard let self else {
                    for item in result.attachments { item.cleanupIfTemporary() }
                    return
                }
                guard !result.attachments.isEmpty || result.rejectedMarkdownOrDirectory else { return }
                self.parent.onInsertAttachments(result, split.before, split.after)
            }
        }

        func pasteURL(_ text: String) -> Bool {
            guard let tv = textView, !tv.isComposing else { return false }
            switch SmartURLPaste.decidePaste(in: NoteMarkdown(projection.source), selection: sourceSelection, pastedText: text) {
            case .passthrough:
                return false
            case .wrapSelection(let edit), .insertLink(let edit):
                applyMarkdownEdit(edit)
            case .insertBareURL(let edit, let range, let url):
                applyMarkdownEdit(edit)
                let insertedSource = projection.source
                if SmartURLPaste.isPublicFetchableURL(url) {
                    Task { [weak self] in
                        guard let title = await URLTitleFetcher.fetchTitle(for: url),
                              let self, self.parent.isEditable, let tv = self.textView,
                              tv.window != nil, !tv.isComposing,
                              let mappedRange = SourceDifference(from: insertedSource, to: self.projection.source).rebase(range),
                              let upgrade = SmartURLPaste.upgradeBareURLEdit(
                                in: self.projection.source,
                                originalURL: url.absoluteString,
                                preferredRange: mappedRange,
                                title: title,
                                currentSelection: self.sourceSelection
                              ) else { return }
                        self.applyMarkdownEdit(upgrade)
                    }
                }
            }
            return true
        }

        private func applyDelimiterPairEdit(_ result: DelimiterPairEditEngine.EditResult) {
            if let consumed = result.consumedOvertypeOffset {
                delimiterPairState.consumeOvertype(at: consumed)
                let updated = (projection.source as NSString).replacingCharacters(
                    in: result.edit.range,
                    with: result.edit.replacement
                )
                if spawnChecklistIfNeeded(source: updated, selection: result.edit.selection) {
                    delimiterPairState.reset()
                    return
                }
            } else {
                delimiterPairState.adjustForEdit(
                    range: result.edit.range,
                    replacementLength: result.edit.replacement.utf16.count
                )
            }
            if let inserted = result.autoInsertedClosingOffset {
                delimiterPairState.recordAutoClosed(at: inserted)
            }
            applyMarkdownEdit(result.edit, adjustDelimiterState: false)
        }

        private func applyMarkdownEdit(
            _ edit: MarkdownEdit,
            source: String? = nil,
            styled prepared: MarkdownProseStyler.StyledResult? = nil,
            adjustDelimiterState: Bool = true
        ) {
            let base = source ?? projection.source
            let old = base as NSString
            guard edit.range.location >= 0, NSMaxRange(edit.range) <= old.length else { return }
            if adjustDelimiterState {
                if source != nil {
                    delimiterPairState.reset()
                } else {
                    delimiterPairState.adjustForEdit(
                        range: edit.range,
                        replacementLength: edit.replacement.utf16.count
                    )
                }
            }
            let updated = old.replacingCharacters(in: edit.range, with: edit.replacement)
            let priorSelection = sourceSelection
            if parent.documentUndoManager == nil, !updated.utf16.elementsEqual(base.utf16), let undo = textView?.undoManager {
                let inverseRange = NSRange(location: edit.range.location, length: edit.replacement.utf16.count)
                let originalText = old.substring(with: edit.range)
                undo.registerUndo(withTarget: self) { target in
                    target.restoreSource(range: inverseRange, in: updated, replacement: originalText, selection: priorSelection)
                }
            }
            show(updated, selection: edit.selection, styled: prepared)
            isApplyingInternalEdit = true
            parent.markdown = updated
            isApplyingInternalEdit = false
            if textView?.isFirstResponder == true {
                parent.onSelectionChanged?(edit.selection)
            }
            reportActiveState()
            if let tv = textView, tv.isFirstResponder {
                scheduleSourceSelectionReport()
                updateAutocomplete(for: tv)
            }
        }

        private func restoreSource(range: NSRange, in expected: String, replacement: String, selection: NSRange) {
            let change = SourceDifference(from: expected, to: projection.source)
            guard parent.isEditable, textView?.isComposing != true,
                  let relocated = change.rebase(range) else { return }
            let restoredSelection = NSRange(
                location: max(0, selection.location + relocated.location - range.location),
                length: selection.length
            )
            delimiterPairState.reset()
            applyMarkdownEdit(MarkdownEdit(range: relocated, replacement: replacement, selection: restoredSelection), adjustDelimiterState: false)
        }

        // MARK: - Autocomplete

        private func updateAutocomplete(for tv: UITextView) {
            guard tv.isFirstResponder, tv.isEditable, tv.markedTextRange == nil, tv.selectedRange.length == 0 else {
                dismissAutocomplete()
                return
            }
            if isCaretInsideCodeBlock {
                dismissAutocomplete()
                return
            }
            guard let trigger = SegmentedAutocompleteTrigger.detect(
                in: projection.displayText,
                caretLocation: tv.selectedRange.location
            ) else {
                dismissAutocomplete()
                return
            }
            let items = parent.autocompleteItems(trigger)
            guard !items.isEmpty, let pos = tv.selectedTextRange?.start else {
                dismissAutocomplete()
                return
            }
            activeAutocompleteTrigger = trigger
            let caret = tv.caretRect(for: pos)
            autocompletePopover.update(items: items, anchoredTo: caret, in: tv)
        }

        private func applyAutocompleteSelection(_ item: SegmentedAutocompleteItem) {
            guard let trigger = activeAutocompleteTrigger else { return }
            guard NSMaxRange(trigger.range) <= projection.displayText.utf16.count else {
                dismissAutocomplete()
                return
            }
            let range = projection.sourceRange(forDisplayRange: trigger.range)
            activeAutocompleteTrigger = nil
            autocompletePopover.dismiss()

            let insertion: String
            switch item.kind {
            case .tag(let tag):
                insertion = "#\(tag) "
            case .page(_, let relativeLink, _):
                insertion = "[[\(relativeLink)]] "
            case .member(let name, let reference):
                let parsedLink = SegmentedDocumentCodec.parseExactMarkdownLink(reference)
                let href = parsedLink?.href ?? reference
                insertion = "[@\(name)](\(href)) "
            }

            applyMarkdownEdit(MarkdownEdit(
                range: range,
                replacement: insertion,
                selection: NSRange(location: range.location + insertion.utf16.count, length: 0)
            ))
        }

        // MARK: - Line Helpers

        private func currentLineRange(in ns: NSString, at location: Int) -> NSRange {
            let safeLoc = max(0, min(location, ns.length))
            var start = 0
            var end = 0
            var contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: safeLoc, length: 0))
            return NSRange(location: start, length: contentsEnd - start)
        }

        private static func headingPrefix(in line: String) -> String {
            let indent = line.prefix(while: { $0 == " " })
            guard indent.count <= 3 else { return "" }
            let rest = line.dropFirst(indent.count)
            let marker = rest.prefix(while: { $0 == "#" })
            guard (1...6).contains(marker.count) else { return "" }
            let suffix = rest.dropFirst(marker.count)
            guard let first = suffix.first, first == " " || first == "\t" else { return "" }
            return String(indent) + String(marker) + String(suffix.prefix(while: { $0 == " " || $0 == "\t" }))
        }

        private func isInsideFencedCode(offset: Int, in markdown: String) -> Bool {
            SegmentedDocumentCodec.fencedCodeBlocks(in: markdown).contains { $0.contains(offset: offset) }
        }

        private func reportActiveState() {
            guard let tv = textView else { return }
            let ns = projection.source as NSString
            let lineRange = currentLineRange(in: ns, at: sourceSelection.location)
            let line = ns.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let level = headings.first(where: { sourceSelection.location >= $0.range.location
                && sourceSelection.location <= NSMaxRange($0.range)
            })?.level
            let heading: SegmentedHeadingLevel = switch level {
            case 1: .h1
            case 2: .h2
            case 3: .h3
            default: .body
            }
            let isBullet = trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ")
            let next = SegmentedProseActiveState(
                heading: heading,
                isBullet: isBullet,
                hasSelection: tv.selectedRange.length > 0
            )
            guard next != lastReportedActiveState else { return }
            lastReportedActiveState = next
            #if !targetEnvironment(macCatalyst)
            keyboardToolbar?.update(state: toolbarState(for: next))
            #endif
            parent.onActiveStateChanged(next)
        }

        private func scheduleSourceSelectionReport() {
            pendingSelectionTask?.cancel()
            pendingSelectionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                while !Task.isCancelled {
                    guard let self, let tv = self.textView else { return }
                    let canReport = tv.isFirstResponder || (!tv.isEditable && tv.selectedRange.length > 0)
                    guard canReport, !tv.isComposing else { return }
                    let isDragging = tv.isTracking
                        || (tv.gestureRecognizers?.contains(where: { $0.state == .began || $0.state == .changed }) == true)
                    if isDragging {
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        continue
                    }
                    let selection = self.sourceSelection
                    self.parent.onSourceSelection(selection.location..<NSMaxRange(selection))
                    return
                }
            }
        }

        // MARK: - Tap on Link or Tag

        enum InteractiveHit {
            case link(String)
            case hashtag(String)
            case pluginDecoration(pluginID: String, decorationID: String)
        }

        func interactiveHit(at point: CGPoint, in tv: UITextView) -> InteractiveHit? {
            interactiveHitAndRect(at: point, in: tv)?.hit
        }

        func interactiveHitAndRect(at point: CGPoint, in tv: UITextView) -> (hit: InteractiveHit, rect: CGRect)? {
            var location = point
            location.x -= tv.textContainerInset.left
            location.y -= tv.textContainerInset.top
            guard location.x >= 0, location.y >= 0 else { return nil }
            let charIndex = tv.layoutManager.characterIndex(
                for: location,
                in: tv.textContainer,
                fractionOfDistanceBetweenInsertionPoints: nil
            )
            guard charIndex < tv.textStorage.length else { return nil }
            let glyph = tv.layoutManager.glyphRange(
                forCharacterRange: NSRange(location: charIndex, length: 1), actualCharacterRange: nil
            )
            let insideGlyph = tv.layoutManager.boundingRect(forGlyphRange: glyph, in: tv.textContainer).contains(location)
            if insideGlyph {
                func fragmentRect(for charRange: NSRange) -> CGRect {
                    let fullGlyphs = tv.layoutManager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
                    var hitRect = tv.layoutManager.boundingRect(forGlyphRange: glyph, in: tv.textContainer)
                    tv.layoutManager.enumerateLineFragments(forGlyphRange: fullGlyphs) { _, _, container, lineGlyphRange, stop in
                        let clipped = NSIntersectionRange(fullGlyphs, lineGlyphRange)
                        guard clipped.length > 0 else { return }
                        let candidate = tv.layoutManager.boundingRect(forGlyphRange: clipped, in: container)
                        if candidate.contains(location) {
                            hitRect = candidate
                            stop.pointee = true
                        }
                    }
                    hitRect.origin.x += tv.textContainerInset.left
                    hitRect.origin.y += tv.textContainerInset.top
                    return hitRect
                }
                for link in styledLinks where NSLocationInRange(charIndex, link.range) {
                    return (.link(link.target), fragmentRect(for: link.range))
                }
                for tag in styledHashtags where NSLocationInRange(charIndex, tag.range) {
                    return (.hashtag(tag.tag), fragmentRect(for: tag.range))
                }
            }
            if let lm = tv.layoutManager as? SegmentedPillLayoutManager,
               let deco = lm.hitTestSideTableDecoration(at: charIndex, point: location, in: tv.textContainer) {
                var r = tv.layoutManager.boundingRect(forGlyphRange: glyph, in: tv.textContainer)
                r.origin.x += tv.textContainerInset.left
                r.origin.y += tv.textContainerInset.top
                return (.pluginDecoration(pluginID: deco.pluginID, decorationID: deco.id), r)
            }
            return nil
        }

        #if targetEnvironment(macCatalyst)
        @objc func handleHover(_ gesture: UIHoverGestureRecognizer) {
            guard let tv = textView else {
                clearActiveLinkHover()
                return
            }
            switch gesture.state {
            case .began, .changed:
                let point = gesture.location(in: tv)
                let hitResult = interactiveHitAndRect(at: point, in: tv)
                if let hit = hitResult?.hit {
                    isHoveringInteractiveLink = true
                    MacLinkHoverCursor.enter(owner: ObjectIdentifier(self))
                    if case .link(let rawTarget) = hit {
                        let hoverID = "prose-link-\(ObjectIdentifier(self))-\(rawTarget)"
                        if activeLinkHoverID != hoverID {
                            activeLinkHoverID = hoverID
                            if let target = parent.resolveHoverTarget?(hoverID, rawTarget) {
                                hoverPreview?.beginHover(target)
                            }
                        }
                    } else {
                        clearActiveLinkHover()
                    }
                } else {
                    if isHoveringInteractiveLink {
                        isHoveringInteractiveLink = false
                        MacLinkHoverCursor.exit(owner: ObjectIdentifier(self), restore: tv.isEditable ? .iBeam : .arrow)
                    }
                    clearActiveLinkHover()
                }
            case .ended, .cancelled, .failed:
                if isHoveringInteractiveLink {
                    isHoveringInteractiveLink = false
                    MacLinkHoverCursor.exit(owner: ObjectIdentifier(self), restore: .arrow)
                }
                clearActiveLinkHover()
            default:
                break
            }
        }
        #endif

        func pointerInteraction(
            _ interaction: UIPointerInteraction,
            regionFor request: UIPointerRegionRequest,
            defaultRegion: UIPointerRegion
        ) -> UIPointerRegion? {
            guard let tv = textView,
                  let hit = interactiveHitAndRect(at: request.location, in: tv) else {
                return nil
            }
            return UIPointerRegion(rect: hit.rect, identifier: "spiti-interactive-link" as NSString)
        }

        func pointerInteraction(
            _ interaction: UIPointerInteraction,
            styleFor region: UIPointerRegion
        ) -> UIPointerStyle? {
            let rect = region.rect.insetBy(dx: -3, dy: -2)
            return UIPointerStyle(shape: .roundedRect(rect, radius: 6))
        }

        func textViewShouldBeginEditing(_ textView: UITextView) -> Bool {
            if let inputView = textView as? MarkdownInputTextView,
               let pt = inputView.lastTouchPoint {
                let isFresh = inputView.lastTouchTime == 0 || (CACurrentMediaTime() - inputView.lastTouchTime) < 0.2
                inputView.lastTouchPoint = nil
                if isFresh, interactiveHit(at: pt, in: textView) != nil {
                    return false
                }
            }
            return parent.isEditable
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let tv = textView else { return }
            let location = gesture.location(in: tv)
            guard let hit = interactiveHit(at: location, in: tv) else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            if tv.isFirstResponder {
                tv.resignFirstResponder()
            }
            #if targetEnvironment(macCatalyst)
            if isHoveringInteractiveLink {
                isHoveringInteractiveLink = false
                MacLinkHoverCursor.exit(owner: ObjectIdentifier(self), restore: .arrow)
            }
            clearActiveLinkHover()
            hoverPreview?.clear()
            #endif
            switch hit {
            case .link(let target):
                parent.onOpenLink(target)
            case .hashtag(let tag):
                parent.onOpenTag(tag)
            case .pluginDecoration(let pluginID, let decorationID):
                parent.onTapPluginDecoration?(pluginID, decorationID)
            }
        }

        #if targetEnvironment(macCatalyst)
        weak var hoverPreview: NavigationHoverPreviewController?
        private var activeLinkHoverID: String?

        func clearActiveLinkHover() {
            guard let id = activeLinkHoverID else { return }
            activeLinkHoverID = nil
            hoverPreview?.endHover(id: id)
        }
        #endif

        func textView(
            _ textView: UITextView,
            editMenuForTextInRanges ranges: [NSValue],
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard ranges.count == 1, let range = ranges.first?.rangeValue else { return nil }

            let pluginMenuElements: [UIMenuElement] = {
                guard let provider = parent.pluginSelectionActions else { return [] }
                let blockSourceRange = projection.sourceRange(forDisplayRange: range)
                let nsSource = projection.source as NSString
                let clampedLoc = max(0, min(blockSourceRange.location, nsSource.length))
                let clampedLen = max(0, min(blockSourceRange.length, nsSource.length - clampedLoc))
                let selectedText = clampedLen > 0
                    ? nsSource.substring(with: NSRange(location: clampedLoc, length: clampedLen))
                    : ""
                let actions = provider(NSRange(location: clampedLoc, length: clampedLen), selectedText)
                guard !actions.isEmpty else { return [] }
                let uiActions = actions.map { action in
                    UIAction(title: action.title, image: UIImage(systemName: action.systemImage)) { _ in
                        action.perform()
                    }
                }
                return [UIMenu(options: .displayInline, children: uiActions)]
            }()

            let matchedLink = parent.isEditable
                ? styledLinks.first(where: { link in
                    range.length == 0 ? NSLocationInRange(range.location, link.range)
                        : NSIntersectionRange(range, link.range) == range
                })
                : nil

            guard let link = matchedLink else {
                guard !pluginMenuElements.isEmpty else { return nil }
                return UIMenu(children: pluginMenuElements + suggestedActions)
            }

            let source = projection.source
            let editAction = UIAction(title: "Edit Link") { [weak self] _ in
                self?.showLinkEditor(for: link, in: source)
            }
            #if targetEnvironment(macCatalyst)
            if let openLinkInSplit = parent.openLinkInSplit {
                if let webURL = WorkspacePath.webURL(from: link.target) {
                    let webActions = WorkspaceNavigator.openDispositionContextActions(
                        dispositions: [.split(.right), .split(.down), .newTab, .newWindow, .externalApp],
                        surface: .note,
                        support: .webLink(surface: .note)
                    ) { disposition in
                        openLinkInSplit(webURL.absoluteString, disposition)
                    }
                    return UIMenu(children: pluginMenuElements + [UIMenu(options: .displayInline, children: webActions)] + suggestedActions + [editAction])
                } else if let hoverTarget = parent.resolveHoverTarget?("link-menu", link.target),
                          case .navigable(_, let supported) = hoverTarget.support,
                          supported.contains(.split(.right)) || supported.contains(.newTab) {
                    let dispositions: [OpenDisposition] = [.split(.right), .split(.down), .newTab, .newWindow].filter { supported.contains($0) }
                    let linkActions = WorkspaceNavigator.openDispositionContextActions(
                        dispositions: dispositions,
                        surface: .note,
                        support: hoverTarget.support
                    ) { disposition in
                        openLinkInSplit(link.target, disposition)
                    }
                    return UIMenu(children: pluginMenuElements + [UIMenu(options: .displayInline, children: linkActions)] + suggestedActions + [editAction])
                } else if !WorkspacePath.isExternalURL(link.target),
                          !link.target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("file:") {
                    let noteActions = WorkspaceNavigator.openDispositionContextActions(
                        dispositions: [.split(.right), .split(.down), .newTab, .newWindow],
                        surface: .note,
                        support: .allPaneTargets()
                    ) { disposition in
                        openLinkInSplit(link.target, disposition)
                    }
                    return UIMenu(children: pluginMenuElements + [UIMenu(options: .displayInline, children: noteActions)] + suggestedActions + [editAction])
                }
            }
            #endif
            return UIMenu(children: pluginMenuElements + suggestedActions + [editAction])
        }

        private func showLinkEditor(for link: MarkdownProseStyler.StyledLinkRange, in source: String) {
            var responder: UIResponder? = textView
            while let next = responder, !(next is UIViewController) { responder = next.next }
            guard let controller = responder as? UIViewController else { return }

            let alert = UIAlertController(title: "Edit Link", message: nil, preferredStyle: .alert)
            alert.addTextField { field in
                field.placeholder = "Link text"
                field.accessibilityLabel = "Link text"
                field.text = link.label
            }
            alert.addTextField { field in
                field.placeholder = "Destination"
                field.accessibilityLabel = "Destination"
                field.text = link.target
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
                guard let self, self.parent.isEditable,
                      let label = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
                      let destination = alert?.textFields?.last?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !destination.isEmpty,
                      let range = SourceDifference(from: source, to: self.projection.source).rebase(link.sourceRange)
                else { return }
                if label == link.label && destination == link.target { return }
                let replacement: String
                if link.usesWikilink {
                    let cleanTarget = destination.replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "]]", with: "")
                    let cleanLabel = label.replacingOccurrences(of: "]]", with: "")
                    replacement = cleanLabel.caseInsensitiveCompare(cleanTarget) == .orderedSame
                        ? "[[\(cleanTarget)]]"
                        : "[[\(cleanTarget)|\(cleanLabel)]]"
                } else {
                    replacement = SmartURLPaste.formatMarkdownLink(label: label, url: destination)
                }
                self.applyMarkdownEdit(MarkdownEdit(
                    range: range,
                    replacement: replacement,
                    selection: NSRange(location: range.location + replacement.utf16.count, length: 0)
                ))
            })
            controller.present(alert, animated: true)
        }

        // MARK: - UITextViewDelegate

        func textViewDidBeginEditing(_ textView: UITextView) {
            sourceCaret = nil
            lastReportedActiveState = nil
            parent.onFocusChanged(true)
            let sel = sourceSelection
            parent.onSelectionChanged?(sel)
            let nextIdx = fencedCodeBlocks.firstIndex(where: { $0.intersects(selection: sel) })
            if nextIdx != activeCodeBlockIndex {
                show(projection.source, selection: sel)
            } else {
                syncCodeInputTraits(insideCodeBlock: nextIdx != nil)
            }
            reportActiveState()
            #if DEBUG || SPITI_EDITOR_PERF
            TypingPerfProbe.shared.markEditorReady()
            #endif
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if let tv = self.textView {
                if !commitPendingNativeFastEditIfNeeded(in: tv) {
                    finishNativeEdit()
                }
            } else {
                finishNativeEdit()
            }
            let finalSelection = sourceSelection
            parent.onSelectionChanged?(finalSelection)
            pendingSelectionTask?.cancel()
            pendingSelectionTask = nil
            lastReportedActiveState = nil
            dismissAutocomplete()
            if activeCodeBlockIndex != nil {
                activeCodeBlockIndex = nil
                syncCodeInputTraits(insideCodeBlock: false)
                show(projection.source, selection: NSRange(location: 0, length: 0))
            } else {
                syncCodeInputTraits(insideCodeBlock: false)
            }
            parent.onFocusChanged(false)
            parent.onSourceSelection(nil)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            markerOverlay?.updateCursorPositions()
            guard !isApplyingInternalEdit, pendingNativeFastEdit == nil, self.textView?.isComposing != true else { return }
            let pendingNativeTextChange = textView.textStorage.length != projection.displayText.utf16.count
            if !pendingNativeTextChange, textView.selectedRange.length == 0 {
                let loc = textView.selectedRange.location
                let previousLoc = lastCaretDisplayLocation
                if let link = styledLinks.first(where: {
                    $0.leadingAttachmentCount > 0 && loc > $0.range.location && loc <= $0.range.location + $0.leadingAttachmentCount
                }) {
                    let movingForward = previousLoc.map { $0 <= link.range.location } ?? false
                    let snappedLoc = movingForward
                        ? min(link.range.location + link.leadingAttachmentCount + 1, NSMaxRange(link.range))
                        : link.range.location
                    isApplyingInternalEdit = true
                    textView.selectedRange = NSRange(location: snappedLoc, length: 0)
                    isApplyingInternalEdit = false
                }
                lastCaretDisplayLocation = textView.selectedRange.location
            } else if !pendingNativeTextChange {
                lastCaretDisplayLocation = nil
            }
            if !pendingNativeTextChange {
                if let sourceCaret,
                   projection.displayRange(forSourceRange: NSRange(location: sourceCaret, length: 0)) != textView.selectedRange {
                    self.sourceCaret = nil
                    typingBold = false
                    delimiterPairState.reset()
                } else if textView.selectedRange.length > 0 {
                    delimiterPairState.reset()
                }
            }
            let currentSourceSel = sourceSelection
            if textView.isFirstResponder || (!textView.isEditable && textView.selectedRange.length > 0) {
                parent.onSelectionChanged?(currentSourceSel)
            }
            let nextCodeIdx = textView.isFirstResponder
                ? fencedCodeBlocks.firstIndex(where: { $0.intersects(selection: currentSourceSel) })
                : nil
            if nextCodeIdx != activeCodeBlockIndex {
                show(projection.source, selection: currentSourceSel)
            } else {
                syncCodeInputTraits(insideCodeBlock: nextCodeIdx != nil)
                updateTypingAttributes()
            }
            if textView.isFirstResponder || (!textView.isEditable && textView.selectedRange.length > 0) {
                scheduleSourceSelectionReport()
            }
            updateAutocomplete(for: textView)
            reportActiveState()
            #if DEBUG || SPITI_EDITOR_PERF
            TypingPerfProbe.shared.markEditorReady()
            #endif
        }

        func handleDeleteAtStart() -> Bool {
            let start = Self.headingPrefix(in: projection.source).utf16.count
            if start > 0 {
                applyMarkdownEdit(MarkdownEdit(
                    range: NSRange(location: 0, length: start),
                    replacement: "",
                    selection: NSRange(location: 0, length: 0)
                ))
                return true
            }
            return parent.onBackspaceAtStart()
        }

        func handleForwardDeleteAtEnd() -> Bool {
            let sel = sourceSelection
            guard sel.length == 0 else { return false }
            // Only cross the block boundary when at the true end of the Markdown source (not before hidden trailing syntax).
            guard sel.location >= projection.source.utf16.count else { return false }
            return parent.onForwardDeleteAtEnd()
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if isApplyingInternalEdit { return true }
            markerOverlay?.localInputBegan()
            guard self.textView?.isComposing != true else { return true }
            if (text == "\n" || text == "\t"), isAutocompleteVisible,
               autocompletePopover.acceptCurrentSelection() { return false }

            #if DEBUG || SPITI_EDITOR_PERF
            if !text.isEmpty {
                TypingPerfProbe.shared.keystrokeDidBegin()
            }
            #endif

            let mapped = projection.sourceRange(forDisplayRange: range)
            if let tv = self.textView {
                if let codeIdx = activeCodeBlockIndex {
                    if let fastEdit = prepareCodeBlockFastEdit(
                        blockIndex: codeIdx,
                        in: range,
                        replacement: text,
                        textView: tv
                    ) {
                        pendingNativeFastEdit = fastEdit
                        tv.beginSuppressingNativeUndo()
                        return true
                    }
                } else if !fencedCodeBlocks.contains(where: { $0.contains(offset: mapped.location) }),
                          let fastEdit = prepareNativeFastEdit(in: range, replacement: text, textView: tv)
                            ?? preparePlainNewlineFastEdit(in: range, replacement: text, textView: tv) {
                    pendingNativeFastEdit = fastEdit
                    tv.beginSuppressingNativeUndo()
                    return true
                }
            }

            if text == "\n" {
                if let codeReturn = CodeBlockEditEngine.returnEdit(in: projection.source, selection: mapped) {
                    typingBold = false
                    applyMarkdownEdit(codeReturn)
                } else {
                    typingBold = false
                    applyReturn(in: range, source: mapped)
                }
            } else if text == "\t",
                      let codeTab = CodeBlockEditEngine.indentEdit(in: projection.source, selection: mapped, outdent: false) {
                applyMarkdownEdit(codeTab)
            } else if text.count == 1, let ch = text.first,
                      let fenceEdit = CodeBlockEditEngine.openingFenceTypingEdit(ch, in: projection.source, selection: mapped) {
                typingBold = false
                applyMarkdownEdit(fenceEdit)
            } else if text.count == 1, let ch = text.first,
                      let closeEdit = CodeBlockEditEngine.closingDelimiterEdit(ch, in: projection.source, selection: mapped) {
                applyMarkdownEdit(closeEdit)
            } else if text.count == 1, let ch = text.first,
                      let pairResult = DelimiterPairEditEngine.typingEdit(
                          ch,
                          in: projection.source,
                          selection: range.length == 0
                              ? (range == textView.selectedRange ? sourceSelection : mapped)
                              : projection.balancedSourceRange(forDisplayRange: range),
                          state: delimiterPairState
                      ) {
                applyDelimiterPairEdit(pairResult)
            } else if text.isEmpty, mapped.length == 1,
                      textView.selectedRange.length == 0,
                      textView.selectedRange.location == NSMaxRange(range),
                      let pairBackspace = DelimiterPairEditEngine.backspaceEdit(
                          in: projection.source,
                          selection: NSRange(location: NSMaxRange(mapped), length: 0)
                      ) {
                applyMarkdownEdit(pairBackspace)
            } else {
                applyVisibleEdit(in: range, replacement: text)
            }
            #if DEBUG || SPITI_EDITOR_PERF
            if !text.isEmpty {
                TypingPerfProbe.shared.keystrokeDidProcess()
            }
            #endif
            return false
        }

        private static func isPlainASCIILetter(_ codeUnit: UInt16) -> Bool {
            (codeUnit >= 65 && codeUnit <= 90) || (codeUnit >= 97 && codeUnit <= 122)
        }

        private static func isSafePlainLetter(_ text: String) -> Bool {
            guard !text.isEmpty else { return false }
            return text.unicodeScalars.allSatisfy { scalar in
                if scalar.value < 128 {
                    return isPlainASCIILetter(UInt16(scalar.value))
                }
                return CharacterSet.letters.contains(scalar)
            }
        }

        private static func isSafePlainASCII(_ codeUnit: UInt16) -> Bool {
            isPlainASCIILetter(codeUnit)
                || (codeUnit >= 48 && codeUnit <= 57)  // 0-9
                || codeUnit == 32                      // space
                || codeUnit == 44                      // ,
                || codeUnit == 46                      // .
                || codeUnit == 59                      // ;
                || codeUnit == 63                      // ?
        }

        private func hasPlainBodyTextAttributes(
            in textView: UITextView,
            at displayOffset: Int,
            alreadyAppliedInStorage: Bool
        ) -> Bool {
            let expectedFont = AppearanceTypography.uiFont(
                for: parent.appearance.bodyFont,
                textStyle: .body,
                fontSize: parent.appearance.fontSize
            )
            func matchesBody(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
                if attrs[.segmentedPillColor] != nil || attrs[.link] != nil || attrs[.codeBlockSurface] != nil {
                    return false
                }
                if let font = attrs[.font] as? UIFont, !font.isEqual(expectedFont) {
                    return false
                }
                if let color = attrs[.foregroundColor] as? UIColor,
                   !color.isEqual(UIColor.label) {
                    return false
                }
                if let para = attrs[.paragraphStyle] as? NSParagraphStyle {
                    if para.headIndent != 0 || para.firstLineHeadIndent != 0 || abs(para.paragraphSpacing - 4) > 0.5 {
                        return false
                    }
                }
                return true
            }

            if !alreadyAppliedInStorage && !matchesBody(textView.typingAttributes) {
                return false
            }
            let storage = textView.textStorage
            if storage.length > 0 {
                if alreadyAppliedInStorage {
                    let curIdx = displayOffset < storage.length ? displayOffset : (storage.length - 1)
                    if !matchesBody(storage.attributes(at: curIdx, effectiveRange: nil)) {
                        return false
                    }
                    if displayOffset > 0 {
                        let prevIdx = min(displayOffset - 1, storage.length - 1)
                        if !matchesBody(storage.attributes(at: prevIdx, effectiveRange: nil)) {
                            return false
                        }
                    }
                } else {
                    let sampleIdx = displayOffset > 0 ? min(displayOffset - 1, storage.length - 1) : 0
                    if !matchesBody(storage.attributes(at: sampleIdx, effectiveRange: nil)) {
                        return false
                    }
                }
            }
            return true
        }

        private func isPlainProseLine(in ns: NSString, lineRange: NSRange) -> Bool {
            if lineRange.length == 0 { return true }
            let lineEnd = NSMaxRange(lineRange)
            for heading in headings {
                if heading.range.location < lineEnd && NSMaxRange(heading.range) > lineRange.location {
                    return false
                }
            }
            var idx = lineRange.location
            var leadingSpaces = 0
            while idx < lineEnd && ns.character(at: idx) == 32 {
                leadingSpaces += 1
                idx += 1
            }
            if leadingSpaces >= 4 { return false }
            if idx >= lineEnd { return true }
            let first = ns.character(at: idx)
            switch first {
            case 9, 35, 42, 43, 45, 58, 60, 61, 62, 91, 95, 96, 124, 126:
                // tab, '#', '*', '+', '-', ':', '<', '=', '>', '[', '_', '`', '|', '~'
                return false
            case 48...57:
                // Reject ordered-list prefixes like "1. " or "1) ".
                var digitsEnd = idx
                while digitsEnd < lineEnd {
                    let ch = ns.character(at: digitsEnd)
                    if ch >= 48 && ch <= 57 {
                        digitsEnd += 1
                    } else {
                        break
                    }
                }
                if digitsEnd < lineEnd {
                    let delim = ns.character(at: digitsEnd)
                    if delim == 46 || delim == 41 { // '.' or ')'
                        return false
                    }
                }
            default:
                break
            }
            // Reject lines containing backtick '`' (potential inline code span).
            var scan = idx
            while scan < lineEnd {
                if ns.character(at: scan) == 96 { return false }
                scan += 1
            }
            return true
        }

        private func hasLineSyntaxTrigger(in ns: NSString, lineRange: NSRange) -> Bool {
            let lineEnd = NSMaxRange(lineRange)
            var idx = lineRange.location
            while idx < lineEnd {
                switch ns.character(at: idx) {
                case 42, 58, 60, 91, 93, 95, 96, 124, 126:
                    // '*', ':', '<', '[', ']', '_', '`', '|', '~'
                    return true
                default:
                    idx += 1
                }
            }
            return false
        }

        private func nextLineStart(after lineEnd: Int, in ns: NSString) -> Int? {
            guard lineEnd < ns.length else { return nil }
            let ch = ns.character(at: lineEnd)
            if ch == 13 {
                let afterCR = lineEnd + 1
                if afterCR < ns.length && ns.character(at: afterCR) == 10 {
                    return afterCR + 1 < ns.length ? afterCR + 1 : nil
                }
                return afterCR < ns.length ? afterCR : nil
            }
            if ch == 10 {
                return lineEnd + 1 < ns.length ? lineEnd + 1 : nil
            }
            return lineEnd
        }

        private func startsWithBlockContinuationOrSetext(in ns: NSString, lineStart: Int) -> Bool {
            guard lineStart < ns.length else { return false }
            let lineRange = currentLineRange(in: ns, at: lineStart)
            var idx = lineRange.location
            let end = NSMaxRange(lineRange)
            var leadingSpaces = 0
            while idx < end && ns.character(at: idx) == 32 {
                leadingSpaces += 1
                idx += 1
            }
            if leadingSpaces >= 4 { return true }
            guard idx < end else { return false }
            let ch = ns.character(at: idx)
            // tab, '-', ':', '<', '=', '|'
            return ch == 9 || ch == 45 || ch == 58 || ch == 60 || ch == 61 || ch == 124
        }

        private func preparePlainNewlineFastEdit(
            in range: NSRange,
            replacement text: String,
            textView: UITextView,
            alreadyAppliedDisplayText: String? = nil
        ) -> PendingNativeFastEdit? {
            let alreadyAppliedInStorage = alreadyAppliedDisplayText != nil
            guard !typingBold, activeAutocompleteTrigger == nil, !isAutocompleteVisible, !needsRefreshAfterComposition else {
                return nil
            }
            let isNewlineInsert = range.length == 0 && text == "\n"
            let isNewlineDelete = range.length == 1 && text.isEmpty
            guard isNewlineInsert || isNewlineDelete else { return nil }

            let displayNS = projection.displayText as NSString
            guard range.location >= 0, NSMaxRange(range) <= displayNS.length else { return nil }
            guard projection.isOutsideAllSpans(displayRange: range) else { return nil }
            guard hasPlainBodyTextAttributes(
                in: textView,
                at: range.location,
                alreadyAppliedInStorage: alreadyAppliedInStorage
            ) else {
                return nil
            }

            let editStart = range.location
            let editEnd = NSMaxRange(range)
            for link in styledLinks where editEnd >= link.range.location && editStart <= NSMaxRange(link.range) {
                return nil
            }
            for tag in styledHashtags where editEnd >= tag.range.location && editStart <= NSMaxRange(tag.range) {
                return nil
            }
            for mention in styledMentions where editEnd >= mention.location && editStart <= NSMaxRange(mention) {
                return nil
            }

            let sourceRange = projection.sourceRange(forDisplayRange: range)
            let sourceNS = projection.source as NSString
            guard sourceRange.length == range.length,
                  sourceRange.location >= 0,
                  NSMaxRange(sourceRange) <= sourceNS.length else {
                return nil
            }

            if isNewlineDelete {
                guard sourceNS.character(at: sourceRange.location) == 10 else { return nil }
                // Never split a CRLF pair (\r\n) by deleting only \n and leaving an orphan \r.
                if sourceRange.location > 0 && sourceNS.character(at: sourceRange.location - 1) == 13 {
                    return nil
                }
            }

            for block in fencedCodeBlocks {
                let start = max(0, block.fullRange.location - 1)
                let end = min(sourceNS.length, NSMaxRange(block.fullRange) + 1)
                if sourceRange.location >= start && sourceRange.location <= end {
                    return nil
                }
            }
            for delim in projection.inlineDelimiters {
                if delim.opening.location <= sourceRange.location && sourceRange.location <= NSMaxRange(delim.closing) {
                    return nil
                }
            }

            if isNewlineInsert {
                let lineRange = currentLineRange(in: sourceNS, at: sourceRange.location)
                guard isPlainProseLine(in: sourceNS, lineRange: lineRange) else { return nil }
                // Ensure text after the caret on the same line wouldn't start a block construct when pushed to a new line.
                var tailIdx = sourceRange.location
                let lineEnd = NSMaxRange(lineRange)
                while tailIdx < lineEnd && sourceNS.character(at: tailIdx) == 32 {
                    tailIdx += 1
                }
                if tailIdx < lineEnd {
                    let tailFirst = sourceNS.character(at: tailIdx)
                    if tailFirst < 128 && !Self.isPlainASCIILetter(tailFirst) {
                        return nil
                    }
                }
                // Ensure the following line isn't a setext underline, indented code block, table row, or HTML block.
                if let nextStart = nextLineStart(after: lineEnd, in: sourceNS),
                   startsWithBlockContinuationOrSetext(in: sourceNS, lineStart: nextStart) {
                    return nil
                }
            } else {
                let prevLineRange = currentLineRange(in: sourceNS, at: sourceRange.location)
                let nextLineStart = NSMaxRange(sourceRange)
                let nextLineRange = nextLineStart < sourceNS.length
                    ? currentLineRange(in: sourceNS, at: nextLineStart)
                    : NSRange(location: sourceNS.length, length: 0)
                // Only fast-path newline deletion when at least one side is empty (e.g. deleting blank/trailing newlines).
                guard prevLineRange.length == 0 || nextLineRange.length == 0 else { return nil }
                guard isPlainProseLine(in: sourceNS, lineRange: prevLineRange),
                      isPlainProseLine(in: sourceNS, lineRange: nextLineRange) else {
                    return nil
                }
                if prevLineRange.length == 0 && sourceRange.location > 0 {
                    let aboveLineRange = currentLineRange(in: sourceNS, at: sourceRange.location - 1)
                    guard isPlainProseLine(in: sourceNS, lineRange: aboveLineRange) else { return nil }
                    if nextLineRange.length > 0
                        && (hasLineSyntaxTrigger(in: sourceNS, lineRange: aboveLineRange)
                            || hasLineSyntaxTrigger(in: sourceNS, lineRange: nextLineRange)) {
                        return nil
                    }
                }
                if nextLineRange.length == 0 {
                    if let followingStart = self.nextLineStart(after: NSMaxRange(nextLineRange), in: sourceNS) {
                        if startsWithBlockContinuationOrSetext(in: sourceNS, lineStart: followingStart) {
                            return nil
                        }
                        let followingLine = currentLineRange(in: sourceNS, at: followingStart)
                        if followingLine.length > 0
                            && (hasLineSyntaxTrigger(in: sourceNS, lineRange: prevLineRange)
                                || hasLineSyntaxTrigger(in: sourceNS, lineRange: followingLine)) {
                            return nil
                        }
                    }
                }
            }

            let updatedSource = sourceNS.replacingCharacters(in: sourceRange, with: text)
            let expectedDisplayText = alreadyAppliedDisplayText ?? displayNS.replacingCharacters(in: range, with: text)
            let priorSel = alreadyAppliedInStorage
                ? NSRange(location: isNewlineDelete ? NSMaxRange(sourceRange) : sourceRange.location, length: 0)
                : sourceSelection
            return PendingNativeFastEdit(
                displayRange: range,
                sourceRange: sourceRange,
                replacement: text,
                priorSource: projection.source,
                priorSelection: priorSel,
                expectedDisplayText: expectedDisplayText,
                updatedSource: updatedSource,
                codeBlockIndex: nil
            )
        }

        private func prepareNativeFastEdit(
            in range: NSRange,
            replacement text: String,
            textView: UITextView,
            alreadyAppliedDisplayText: String? = nil
        ) -> PendingNativeFastEdit? {
            let alreadyAppliedInStorage = alreadyAppliedDisplayText != nil
            guard !typingBold, activeAutocompleteTrigger == nil, !isAutocompleteVisible, !needsRefreshAfterComposition else {
                return nil
            }
            let isPlainInsert = range.length == 0 && !text.isEmpty && text.utf16.count <= 8
            let isSingleDelete = range.length == 1 && text.isEmpty
            guard isPlainInsert || isSingleDelete else { return nil }
            if isSingleDelete,
               alreadyAppliedInStorage || (textView.selectedRange.length == 0 && textView.selectedRange.location == NSMaxRange(range)) {
                let mappedDel = projection.sourceRange(forDisplayRange: range)
                if mappedDel.length == 1,
                   DelimiterPairEditEngine.backspaceEdit(
                       in: projection.source,
                       selection: NSRange(location: NSMaxRange(mappedDel), length: 0)
                   ) != nil {
                    return nil
                }
            }
            if isPlainInsert {
                guard text.utf16.allSatisfy(Self.isSafePlainASCII) || Self.isSafePlainLetter(text) else { return nil }
                if alreadyAppliedInStorage {
                    if range.location < textView.textStorage.length {
                        if textView.textStorage.attribute(.segmentedPillColor, at: range.location, effectiveRange: nil) != nil
                            || textView.textStorage.attribute(.link, at: range.location, effectiveRange: nil) != nil {
                            return nil
                        }
                    }
                } else {
                    if textView.typingAttributes[.segmentedPillColor] != nil
                        || textView.typingAttributes[.link] != nil {
                        return nil
                    }
                }
            }

            let displayNS = projection.displayText as NSString
            guard range.location > 0, NSMaxRange(range) <= displayNS.length else { return nil }
            guard projection.isOutsideAllSpans(displayRange: range) else { return nil }

            let editStart = range.location
            let editEnd = NSMaxRange(range)
            for link in styledLinks where editEnd >= link.range.location && editStart <= NSMaxRange(link.range) {
                return nil
            }
            for tag in styledHashtags where editEnd >= tag.range.location && editStart <= NSMaxRange(tag.range) {
                return nil
            }
            for mention in styledMentions where editEnd >= mention.location && editStart <= NSMaxRange(mention) {
                return nil
            }

            let sourceRange = projection.sourceRange(forDisplayRange: range)
            let sourceNS = projection.source as NSString
            guard sourceRange.length == range.length,
                  sourceRange.location > 0,
                  NSMaxRange(sourceRange) <= sourceNS.length else {
                return nil
            }

            let prevChar = sourceNS.character(at: sourceRange.location - 1)
            if prevChar == 10 {
                let isFirstLetterInsert = isPlainInsert && Self.isSafePlainLetter(text)
                let afterSource = NSMaxRange(sourceRange)
                let isSoleLetterDelete = isSingleDelete
                    && Self.isPlainASCIILetter(sourceNS.character(at: sourceRange.location))
                    && (afterSource == sourceNS.length
                        || sourceNS.character(at: afterSource) == 10
                        || sourceNS.character(at: afterSource) == 13)
                guard isFirstLetterInsert || isSoleLetterDelete else { return nil }
                guard hasPlainBodyTextAttributes(
                    in: textView,
                    at: range.location,
                    alreadyAppliedInStorage: alreadyAppliedInStorage
                ) else {
                    return nil
                }
                let currentLine = currentLineRange(in: sourceNS, at: sourceRange.location)
                guard isPlainProseLine(in: sourceNS, lineRange: currentLine) else { return nil }
                // Reject if immediately after a fenced code block, blockquote, table, list, or heading.
                for block in fencedCodeBlocks {
                    if sourceRange.location >= block.fullRange.location && sourceRange.location <= NSMaxRange(block.fullRange) + 1 {
                        return nil
                    }
                }
                if sourceRange.location >= 2 {
                    let prevLine = currentLineRange(in: sourceNS, at: sourceRange.location - 2)
                    guard isPlainProseLine(in: sourceNS, lineRange: prevLine) else { return nil }
                }
                // Reject if the next line starts with a setext underline, indented code, table alignment, or HTML block.
                if let nextStart = nextLineStart(after: NSMaxRange(currentLine), in: sourceNS),
                   startsWithBlockContinuationOrSetext(in: sourceNS, lineStart: nextStart) {
                    return nil
                }
            } else {
                guard Self.isSafePlainASCII(prevChar) else { return nil }
            }

            if isSingleDelete {
                let deletedChar = sourceNS.character(at: sourceRange.location)
                guard Self.isSafePlainASCII(deletedChar) else { return nil }
            }

            let sourceEnd = NSMaxRange(sourceRange)
            var nextChar: UInt16 = 0
            if sourceEnd < sourceNS.length {
                nextChar = sourceNS.character(at: sourceEnd)
                guard Self.isSafePlainASCII(nextChar) || nextChar == 10 || nextChar == 13 else {
                    return nil
                }
            }

            // Walk backwards to the start of the current word to exclude #tag / @mention / URL tokens.
            var tokenStart = sourceRange.location
            while tokenStart > 0 {
                let ch = sourceNS.character(at: tokenStart - 1)
                if ch == 32 || ch == 9 || ch == 10 || ch == 13 { break }
                if ch == 58 || ch == 35 || ch == 64 { return nil } // ':', '#', or '@' inside token (e.g. `(@Pablo`)
                tokenStart -= 1
            }

            // Guard against turning a line prefix into an indented code block ("    ") or ordered list ("1. ").
            let needsLinePrefixCheck = (isPlainInsert && text.utf16.contains(where: { $0 == 32 || $0 == 46 }))
                || (isSingleDelete && (nextChar == 46 || nextChar == 32))
            if needsLinePrefixCheck {
                var lineStart = sourceRange.location
                while lineStart > 0 {
                    let ch = sourceNS.character(at: lineStart - 1)
                    if ch == 10 || ch == 13 { break }
                    lineStart -= 1
                }
                var idx = lineStart
                while idx < sourceRange.location && sourceNS.character(at: idx) == 32 {
                    idx += 1
                }
                if idx == sourceRange.location {
                    // Prefix is all spaces -> inserting a space could create a 4-space indented code block.
                    return nil
                }
                let digitsStart = idx
                while idx < sourceRange.location {
                    let ch = sourceNS.character(at: idx)
                    if ch >= 48 && ch <= 57 {
                        idx += 1
                    } else {
                        break
                    }
                }
                if idx > digitsStart {
                    if idx == sourceRange.location {
                        // Prefix is optional spaces + digits (e.g. "1" + "." or deleting before ".").
                        return nil
                    }
                    if idx + 1 == sourceRange.location && sourceNS.character(at: idx) == 46 {
                        // Prefix is optional spaces + digits + "." (e.g. "1." + " ").
                        return nil
                    }
                }
            }

            let updatedSource = sourceNS.replacingCharacters(in: sourceRange, with: text)
            let expectedDisplayText = alreadyAppliedDisplayText ?? displayNS.replacingCharacters(in: range, with: text)
            let priorSel = alreadyAppliedInStorage
                ? NSRange(location: isSingleDelete ? NSMaxRange(sourceRange) : sourceRange.location, length: 0)
                : sourceSelection
            return PendingNativeFastEdit(
                displayRange: range,
                sourceRange: sourceRange,
                replacement: text,
                priorSource: projection.source,
                priorSelection: priorSel,
                expectedDisplayText: expectedDisplayText,
                updatedSource: updatedSource,
                codeBlockIndex: nil
            )
        }

        private func prepareCodeBlockFastEdit(
            blockIndex: Int,
            in range: NSRange,
            replacement text: String,
            textView: UITextView,
            alreadyAppliedDisplayText: String? = nil
        ) -> PendingNativeFastEdit? {
            let alreadyAppliedInStorage = alreadyAppliedDisplayText != nil
            guard blockIndex >= 0, blockIndex < fencedCodeBlocks.count,
                  activeAutocompleteTrigger == nil, !isAutocompleteVisible, !needsRefreshAfterComposition else {
                return nil
            }
            let block = fencedCodeBlocks[blockIndex]
            guard block.containerPrefix == nil, block.bodyRange.length > 0 else { return nil }

            let isPlainInsert = range.length == 0 && !text.isEmpty && text.utf16.count <= 8
            let isSingleDelete = range.length == 1 && text.isEmpty
            guard isPlainInsert || isSingleDelete else { return nil }
            if isSingleDelete,
               alreadyAppliedInStorage || (textView.selectedRange.length == 0 && textView.selectedRange.location == NSMaxRange(range)) {
                let mappedDel = projection.sourceRange(forDisplayRange: range)
                if mappedDel.length == 1,
                   DelimiterPairEditEngine.backspaceEdit(
                       in: projection.source,
                       selection: NSRange(location: NSMaxRange(mappedDel), length: 0)
                   ) != nil {
                    return nil
                }
            }

            // Reject newlines, tabs, fences, and auto-closing/overtype delimiters so code-block and pair engines run.
            if isPlainInsert {
                for u in text.utf16 {
                    if u == 10 || u == 13 || u == 9 || u == 96 || u == 126 || DelimiterPairEditEngine.isAutoCloseOrOvertypeCodeUnit(u) {
                        return nil
                    }
                }
            }

            let displayNS = projection.displayText as NSString
            guard range.location >= 0, NSMaxRange(range) <= displayNS.length else { return nil }
            guard projection.isOutsideAllSpans(displayRange: range) else { return nil }

            let sourceRange = projection.sourceRange(forDisplayRange: range)
            let sourceNS = projection.source as NSString
            guard sourceRange.length == range.length,
                  NSMaxRange(sourceRange) <= sourceNS.length else {
                return nil
            }

            // Must stay strictly inside block.bodyRange (never touching opening/closing fences)
            // and must not empty the body (which can change canCollapseFences / paragraph spacing).
            let bodyStart = block.bodyRange.location
            let bodyEnd = NSMaxRange(block.bodyRange)
            guard sourceRange.location >= bodyStart,
                  NSMaxRange(sourceRange) <= bodyEnd,
                  sourceRange.length < block.bodyRange.length else {
                return nil
            }

            if isSingleDelete {
                let deletedChar = sourceNS.character(at: sourceRange.location)
                if deletedChar == 10 || deletedChar == 13 || deletedChar == 96 || deletedChar == 126 {
                    return nil
                }
                // Guard against deleting a non-fence char on a line that could become a closing fence (e.g. ```a -> ```).
                var lineStart = sourceRange.location
                while lineStart > bodyStart {
                    let ch = sourceNS.character(at: lineStart - 1)
                    if ch == 10 || ch == 13 { break }
                    lineStart -= 1
                }
                var firstNonSpace = lineStart
                while firstNonSpace < bodyEnd && sourceNS.character(at: firstNonSpace) == 32 {
                    firstNonSpace += 1
                }
                if firstNonSpace < bodyEnd {
                    let fenceUnit: UInt16 = block.fenceCharacter == "~" ? 126 : 96
                    if sourceNS.character(at: firstNonSpace) == fenceUnit {
                        return nil
                    }
                }
            }

            // Guard against closing-delimiter outdent (`}`, `]`, `)`) when the current line prefix is purely whitespace.
            if isPlainInsert && text.utf16.count == 1 {
                let u = text.utf16.first!
                if u == 125 || u == 93 || u == 41 {
                    var lineStart = sourceRange.location
                    while lineStart > bodyStart {
                        let ch = sourceNS.character(at: lineStart - 1)
                        if ch == 10 || ch == 13 { break }
                        lineStart -= 1
                    }
                    if sourceRange.location > lineStart {
                        var allWhitespace = true
                        var idx = lineStart
                        while idx < sourceRange.location {
                            let ch = sourceNS.character(at: idx)
                            if ch != 32 && ch != 9 {
                                allWhitespace = false
                                break
                            }
                            idx += 1
                        }
                        if allWhitespace {
                            return nil
                        }
                    }
                }
            }

            let updatedSource = sourceNS.replacingCharacters(in: sourceRange, with: text)
            let expectedDisplayText = alreadyAppliedDisplayText ?? displayNS.replacingCharacters(in: range, with: text)
            let priorSel = alreadyAppliedInStorage
                ? NSRange(location: isSingleDelete ? NSMaxRange(sourceRange) : sourceRange.location, length: 0)
                : sourceSelection
            return PendingNativeFastEdit(
                displayRange: range,
                sourceRange: sourceRange,
                replacement: text,
                priorSource: projection.source,
                priorSelection: priorSel,
                expectedDisplayText: expectedDisplayText,
                updatedSource: updatedSource,
                codeBlockIndex: blockIndex
            )
        }

        private func commitPendingNativeFastEditIfNeeded(in tv: MarkdownInputTextView) -> Bool {
            guard let fastEdit = pendingNativeFastEdit else { return false }
            pendingNativeFastEdit = nil
            tv.endSuppressingNativeUndo()

            let expectedLen = fastEdit.expectedDisplayText.utf16.count
            guard tv.textStorage.length == expectedLen else { return false }
            if !fastEdit.replacement.isEmpty {
                let insertedRange = NSRange(location: fastEdit.displayRange.location, length: fastEdit.replacement.utf16.count)
                guard NSMaxRange(insertedRange) <= tv.textStorage.length else { return false }
                let actual = (tv.textStorage.string as NSString).substring(with: insertedRange)
                guard actual == fastEdit.replacement else { return false }
            }

            finalizeNativeFastEdit(fastEdit, in: tv)
            return true
        }

        private func finalizeNativeFastEdit(_ fastEdit: PendingNativeFastEdit, in tv: MarkdownInputTextView) {
            let delta = fastEdit.replacement.utf16.count - fastEdit.sourceRange.length
            if parent.documentUndoManager == nil, let undo = tv.undoManager {
                let inverseRange = NSRange(location: fastEdit.sourceRange.location, length: fastEdit.replacement.utf16.count)
                let originalText = (fastEdit.priorSource as NSString).substring(with: fastEdit.sourceRange)
                let updated = fastEdit.updatedSource
                let priorSelection = fastEdit.priorSelection
                undo.registerUndo(withTarget: self) { target in
                    target.restoreSource(range: inverseRange, in: updated, replacement: originalText, selection: priorSelection)
                }
            }

            projection = projection.applyingPlainEdit(
                displayRange: fastEdit.displayRange,
                sourceRange: fastEdit.sourceRange,
                replacement: fastEdit.replacement,
                updatedSource: fastEdit.updatedSource,
                updatedDisplay: fastEdit.expectedDisplayText
            )
            shiftMetadata(afterDisplayRange: fastEdit.displayRange, sourceRange: fastEdit.sourceRange, delta: delta)
            delimiterPairState.adjustForEdit(
                range: fastEdit.sourceRange,
                replacementLength: fastEdit.replacement.utf16.count
            )
            if let codeBlockIndex = fastEdit.codeBlockIndex {
                rehighlightCodeBlock(
                    at: codeBlockIndex,
                    insertedDisplayRange: NSRange(location: fastEdit.displayRange.location, length: fastEdit.replacement.utf16.count),
                    in: tv
                )
            }
            let newCaret = fastEdit.sourceRange.location + fastEdit.replacement.utf16.count
            sourceCaret = newCaret
            nativeFastPathEditCount &+= 1
            layoutGeneration &+= 1
            invalidateIntrinsicContentSizeIfHeightChanged(in: tv)

            isApplyingInternalEdit = true
            parent.markdown = fastEdit.updatedSource
            isApplyingInternalEdit = false
            if tv.isFirstResponder {
                parent.onSelectionChanged?(NSRange(location: newCaret, length: 0))
            }

            reportActiveState()
            if tv.isFirstResponder {
                scheduleSourceSelectionReport()
                updateAutocomplete(for: tv)
            }
        }

        private func shiftMetadata(afterDisplayRange displayRange: NSRange, sourceRange: NSRange, delta: Int) {
            guard delta != 0 else { return }
            let displayThreshold = NSMaxRange(displayRange)
            let sourceStart = sourceRange.location
            let sourceEnd = NSMaxRange(sourceRange)

            if !styledLinks.isEmpty {
                for i in styledLinks.indices {
                    let link = styledLinks[i]
                    if link.range.location > displayThreshold {
                        styledLinks[i] = MarkdownProseStyler.StyledLinkRange(
                            range: NSRange(location: link.range.location + delta, length: link.range.length),
                            sourceRange: NSRange(location: link.sourceRange.location + delta, length: link.sourceRange.length),
                            label: link.label,
                            target: link.target,
                            usesWikilink: link.usesWikilink,
                            leadingAttachmentCount: link.leadingAttachmentCount
                        )
                    }
                }
            }

            if !styledHashtags.isEmpty {
                for i in styledHashtags.indices {
                    if styledHashtags[i].range.location > displayThreshold {
                        styledHashtags[i].range.location += delta
                    }
                }
            }
            if !styledMentions.isEmpty {
                for i in styledMentions.indices {
                    if styledMentions[i].location > displayThreshold {
                        styledMentions[i].location += delta
                    }
                }
            }
            (textView?.layoutManager as? SegmentedPillLayoutManager)?
                .shiftSideTableDecorations(afterDisplayRange: displayRange, delta: delta)

            if !fencedCodeBlocks.isEmpty {
                for i in fencedCodeBlocks.indices {
                    let block = fencedCodeBlocks[i]
                    if block.fullRange.location >= sourceEnd {
                        fencedCodeBlocks[i] = block.shifted(by: delta)
                    } else if block.bodyRange.location <= sourceStart && sourceEnd <= NSMaxRange(block.bodyRange) {
                        fencedCodeBlocks[i] = SegmentedDocumentCodec.FencedCodeBlockDescriptor(
                            fullRange: NSRange(location: block.fullRange.location, length: block.fullRange.length + delta),
                            openingFenceRange: block.openingFenceRange,
                            openingLineEndRange: block.openingLineEndRange,
                            bodyRange: NSRange(location: block.bodyRange.location, length: block.bodyRange.length + delta),
                            closingFenceRange: block.closingFenceRange.map { NSRange(location: $0.location + delta, length: $0.length) },
                            closingCollapseRange: block.closingCollapseRange.map { NSRange(location: $0.location + delta, length: $0.length) },
                            fenceCharacter: block.fenceCharacter,
                            fenceLength: block.fenceLength,
                            leadingIndent: block.leadingIndent,
                            containerPrefix: block.containerPrefix,
                            language: block.language
                        )
                    }
                }
            }

            if !headings.isEmpty {
                for i in headings.indices {
                    let h = headings[i]
                    if h.range.location >= sourceEnd {
                        headings[i].range.location += delta
                        headings[i].delimiters = h.delimiters.map {
                            NSRange(location: $0.location + delta, length: $0.length)
                        }
                    } else if h.range.location <= sourceStart && sourceEnd <= NSMaxRange(h.range) {
                        headings[i].range.length += delta
                        headings[i].delimiters = h.delimiters.map { marker in
                            marker.location >= sourceEnd
                                ? NSRange(location: marker.location + delta, length: marker.length)
                                : marker
                        }
                    }
                }
            }

            if !strongDelimiters.isEmpty {
                for i in strongDelimiters.indices {
                    let pair = strongDelimiters[i]
                    if pair.opening.location >= sourceEnd {
                        strongDelimiters[i] = MarkdownEditingProjection.Delimiters(
                            opening: NSRange(location: pair.opening.location + delta, length: pair.opening.length),
                            closing: NSRange(location: pair.closing.location + delta, length: pair.closing.length)
                        )
                    } else if pair.closing.location >= sourceEnd {
                        strongDelimiters[i] = MarkdownEditingProjection.Delimiters(
                            opening: pair.opening,
                            closing: NSRange(location: pair.closing.location + delta, length: pair.closing.length)
                        )
                    }
                }
            }
        }

        private func rehighlightCodeBlock(
            at blockIndex: Int,
            insertedDisplayRange: NSRange,
            in tv: MarkdownInputTextView
        ) {
            guard blockIndex >= 0, blockIndex < fencedCodeBlocks.count else { return }
            let block = fencedCodeBlocks[blockIndex]
            let displayBodyRange = projection.displayRange(forSourceRange: block.bodyRange)
            let storage = tv.textStorage
            guard displayBodyRange.length == block.bodyRange.length,
                  displayBodyRange.length > 0,
                  NSMaxRange(displayBodyRange) <= storage.length else { return }

            var isEditing = false
            func ensureEditing() {
                if !isEditing {
                    storage.beginEditing()
                    isEditing = true
                }
            }

            if insertedDisplayRange.length > 0,
               insertedDisplayRange.location >= displayBodyRange.location,
               NSMaxRange(insertedDisplayRange) <= NSMaxRange(displayBodyRange) {
                let sampleIndex: Int?
                if NSMaxRange(insertedDisplayRange) < NSMaxRange(displayBodyRange) {
                    sampleIndex = NSMaxRange(insertedDisplayRange)
                } else if insertedDisplayRange.location > displayBodyRange.location {
                    sampleIndex = insertedDisplayRange.location - 1
                } else {
                    sampleIndex = nil
                }
                if let sampleIndex {
                    let sampleAttrs = storage.attributes(at: sampleIndex, effectiveRange: nil)
                    let currentAttrs = storage.attributes(at: insertedDisplayRange.location, effectiveRange: nil)
                    var patch: [NSAttributedString.Key: Any] = [:]
                    if let expectedSurface = sampleAttrs[.codeBlockSurface],
                       !Self.surfaceInfoEqual(currentAttrs[.codeBlockSurface], expectedSurface) {
                        patch[.codeBlockSurface] = expectedSurface
                    }
                    if let expectedFont = sampleAttrs[.font] as? UIFont,
                       (currentAttrs[.font] as? UIFont)?.isEqual(expectedFont) != true {
                        patch[.font] = expectedFont
                    }
                    if insertedDisplayRange.location == displayBodyRange.location,
                       let expectedPara = sampleAttrs[.paragraphStyle] as? NSParagraphStyle,
                       (currentAttrs[.paragraphStyle] as? NSParagraphStyle)?.isEqual(expectedPara) != true {
                        patch[.paragraphStyle] = expectedPara
                    }
                    if !patch.isEmpty {
                        ensureEditing()
                        storage.addAttributes(patch, range: insertedDisplayRange)
                    }
                }
            }

            let bodyText = (projection.source as NSString).substring(with: block.bodyRange)
            let tokens = CodeSyntaxHighlighter.tokens(in: bodyText, language: block.language)
            let baseOffset = displayBodyRange.location
            let bodyLength = displayBodyRange.length

            func applyForegroundColor(_ color: UIColor, to range: NSRange) {
                guard range.length > 0 else { return }
                var pos = range.location
                let end = NSMaxRange(range)
                while pos < end {
                    var eff = NSRange(location: 0, length: 0)
                    let existing = storage.attribute(.foregroundColor, at: pos, effectiveRange: &eff) as? UIColor
                    let stepEnd = min(end, NSMaxRange(eff))
                    if existing !== color && existing?.isEqual(color) != true {
                        ensureEditing()
                        storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: pos, length: stepEnd - pos))
                    }
                    pos = stepEnd
                }
            }

            var cursor = 0
            for token in tokens {
                let tokStart = max(cursor, min(token.range.location, bodyLength))
                let tokEnd = max(tokStart, min(NSMaxRange(token.range), bodyLength))
                if tokStart > cursor {
                    applyForegroundColor(.label, to: NSRange(location: baseOffset + cursor, length: tokStart - cursor))
                }
                if tokEnd > tokStart {
                    applyForegroundColor(token.kind.color, to: NSRange(location: baseOffset + tokStart, length: tokEnd - tokStart))
                }
                cursor = tokEnd
            }
            if cursor < bodyLength {
                applyForegroundColor(.label, to: NSRange(location: baseOffset + cursor, length: bodyLength - cursor))
            }

            if isEditing {
                storage.endEditing()
            }
        }

        private func applyReturn(in range: NSRange, source: NSRange) {
            let raw = projection.source as NSString
            let listEdit = NoteMarkdown(projection.source).returnEdit(at: source)
            let newline = listEdit?.replacement ?? "\n"
            if range.length > 0 {
                applyMarkdownEdit(projection.edit(in: range, replacement: newline))
                return
            }
            let heading = headings.first { source.location >= $0.range.location && source.location <= NSMaxRange($0.range) }
            let splitsBlock = heading != nil || listEdit != nil
            if splitsBlock {
                let inside = projection.inlineDelimiters.filter {
                    NSMaxRange($0.opening) < source.location && source.location < $0.closing.location
                }.sorted { $0.opening.location < $1.opening.location }
                if !inside.isEmpty {
                    let before = inside.reversed().map { raw.substring(with: $0.closing) }.joined()
                    let after = inside.map { raw.substring(with: $0.opening) }.joined()
                    applyMarkdownEdit(MarkdownEdit(
                        range: source,
                        replacement: before + newline + after,
                        selection: NSRange(location: source.location + before.utf16.count + newline.utf16.count + after.utf16.count, length: 0)
                    ))
                    return
                }
            }
            if let listEdit {
                applyMarkdownEdit(listEdit)
                return
            }
            let trailingMarker = heading?.delimiters.first {
                $0.location == source.location && $0.location > (heading?.range.location ?? 0)
            }
            let openingMarkers = projection.inlineDelimiters.filter { NSMaxRange($0.opening) == source.location }
            let insertion = trailingMarker.map(NSMaxRange) ?? openingMarkers.map(\.opening.location).min() ?? source.location
            applyMarkdownEdit(MarkdownEdit(
                range: NSRange(location: insertion, length: 0),
                replacement: newline,
                selection: NSRange(location: insertion + newline.utf16.count, length: 0)
            ))
        }

        func textViewDidChange(_ textView: UITextView) {
            if let tv = self.textView, commitPendingNativeFastEditIfNeeded(in: tv) {
                if !parent.anchorMeasurementRanges.isEmpty {
                    reportAnchorRectsIfNeeded(force: true)
                }
                #if DEBUG || SPITI_EDITOR_PERF
                TypingPerfProbe.shared.keystrokeDidProcess()
                #endif
                return
            }
            layoutGeneration &+= 1
            finishNativeEdit()
            if !parent.anchorMeasurementRanges.isEmpty {
                reportAnchorRectsIfNeeded(force: true)
            }
            #if DEBUG || SPITI_EDITOR_PERF
            TypingPerfProbe.shared.keystrokeDidProcess()
            #endif
        }

        private static func fastSingleEditDiff(
            oldDisplay: String,
            newDisplayNS: NSString,
            caretLocation: Int
        ) -> (range: NSRange, replacement: String)? {
            let oldNS = oldDisplay as NSString
            let oldLen = oldNS.length
            let newLen = newDisplayNS.length
            let delta = newLen - oldLen
            if delta > 0 && delta <= 8 {
                let insertLoc = caretLocation - delta
                guard insertLoc >= 0, caretLocation <= newLen else { return nil }
                if insertLoc > 0,
                   oldNS.compare(
                       newDisplayNS.substring(with: NSRange(location: 0, length: insertLoc)),
                       options: .literal,
                       range: NSRange(location: 0, length: insertLoc)
                   ) != .orderedSame {
                    return nil
                }
                let suffixLen = oldLen - insertLoc
                if suffixLen > 0,
                   oldNS.compare(
                       newDisplayNS.substring(with: NSRange(location: caretLocation, length: suffixLen)),
                       options: .literal,
                       range: NSRange(location: insertLoc, length: suffixLen)
                   ) != .orderedSame {
                    return nil
                }
                let inserted = newDisplayNS.substring(with: NSRange(location: insertLoc, length: delta))
                return (NSRange(location: insertLoc, length: 0), inserted)
            } else if delta == -1 {
                let deleteLoc = caretLocation
                guard deleteLoc >= 0, deleteLoc < oldLen else { return nil }
                if deleteLoc > 0,
                   oldNS.compare(
                       newDisplayNS.substring(with: NSRange(location: 0, length: deleteLoc)),
                       options: .literal,
                       range: NSRange(location: 0, length: deleteLoc)
                   ) != .orderedSame {
                    return nil
                }
                let suffixLen = newLen - deleteLoc
                if suffixLen > 0,
                   oldNS.compare(
                       newDisplayNS.substring(with: NSRange(location: deleteLoc, length: suffixLen)),
                       options: .literal,
                       range: NSRange(location: deleteLoc + 1, length: suffixLen)
                   ) != .orderedSame {
                    return nil
                }
                return (NSRange(location: deleteLoc, length: 1), "")
            }
            return nil
        }

        func finishNativeEdit() {
            guard !isApplyingInternalEdit, let tv = textView, !tv.isComposing else { return }
            tv.finishCompositionIfNeeded(notify: false)
            let external = needsRefreshAfterComposition ? parent.markdown : nil
            needsRefreshAfterComposition = false
            let currentText = tv.text ?? ""
            if external == nil,
               tv.selectedRange.length == 0,
               let fastDiff = Self.fastSingleEditDiff(
                   oldDisplay: projection.displayText,
                   newDisplayNS: currentText as NSString,
                   caretLocation: tv.selectedRange.location
               ) {
                let fastEdit: PendingNativeFastEdit?
                if let codeIdx = activeCodeBlockIndex {
                    fastEdit = prepareCodeBlockFastEdit(
                        blockIndex: codeIdx,
                        in: fastDiff.range,
                        replacement: fastDiff.replacement,
                        textView: tv,
                        alreadyAppliedDisplayText: currentText
                    )
                } else {
                    let mappedFast = projection.sourceRange(forDisplayRange: fastDiff.range)
                    if !fencedCodeBlocks.contains(where: { $0.contains(offset: mappedFast.location) }) {
                        fastEdit = prepareNativeFastEdit(
                            in: fastDiff.range,
                            replacement: fastDiff.replacement,
                            textView: tv,
                            alreadyAppliedDisplayText: currentText
                        ) ?? preparePlainNewlineFastEdit(
                            in: fastDiff.range,
                            replacement: fastDiff.replacement,
                            textView: tv,
                            alreadyAppliedDisplayText: currentText
                        )
                    } else {
                        fastEdit = nil
                    }
                }
                if let fastEdit {
                    finalizeNativeFastEdit(fastEdit, in: tv)
                    return
                }
            }
            let change = SourceDifference(from: projection.displayText, to: currentText)
            if change.isEmpty {
                if let external { loadMarkdown(external, preservingCursor: true) }
                return
            }
            let mapped = projection.sourceRange(forDisplayRange: change.range)
            if external == nil, change.replacement == "\n" {
                if let codeReturn = CodeBlockEditEngine.returnEdit(in: projection.source, selection: mapped) {
                    typingBold = false
                    applyMarkdownEdit(codeReturn)
                } else {
                    typingBold = false
                    applyReturn(in: change.range, source: mapped)
                }
            } else if external == nil, change.replacement == "\t",
                      let codeTab = CodeBlockEditEngine.indentEdit(in: projection.source, selection: mapped, outdent: false) {
                applyMarkdownEdit(codeTab)
            } else if external == nil, change.replacement.count == 1, let ch = change.replacement.first,
                      let fenceEdit = CodeBlockEditEngine.openingFenceTypingEdit(ch, in: projection.source, selection: mapped) {
                typingBold = false
                applyMarkdownEdit(fenceEdit)
            } else if external == nil, change.replacement.count == 1, let ch = change.replacement.first,
                      let closeEdit = CodeBlockEditEngine.closingDelimiterEdit(ch, in: projection.source, selection: mapped) {
                applyMarkdownEdit(closeEdit)
            } else if external == nil, change.replacement.count == 1, let ch = change.replacement.first,
                      let pairResult = DelimiterPairEditEngine.typingEdit(
                          ch,
                          in: projection.source,
                          selection: {
                              if change.range.length > 0 {
                                  return projection.balancedSourceRange(forDisplayRange: change.range)
                              }
                              // For dead-key / composition commits (e.g. `"` inside `""`), `SourceDifference`
                              // picks the longest common prefix rather than the caret position; prefer the
                              // pre-commit caret when it lies inside the display text.
                              let committedDisplayLoc = tv.selectedRange.length == 0
                                  && tv.selectedRange.location >= change.replacement.utf16.count
                                  ? tv.selectedRange.location - change.replacement.utf16.count
                                  : change.range.location
                              if let sourceCaret,
                                 projection.displayRange(forSourceRange: NSRange(location: sourceCaret, length: 0)).location == committedDisplayLoc {
                                  return NSRange(location: sourceCaret, length: 0)
                              }
                              return projection.sourceRange(forDisplayRange: NSRange(location: committedDisplayLoc, length: 0))
                          }(),
                          state: delimiterPairState
                      ) {
                applyDelimiterPairEdit(pairResult)
            } else {
                applyVisibleEdit(in: change.range, replacement: change.replacement, remote: external)
            }
        }

        private func applyVisibleEdit(in range: NSRange, replacement text: String, remote: String? = nil) {
            var edit: MarkdownEdit
            let inferred = projection.sourceRange(forDisplayRange: range)
            if range.length == 0, !text.isEmpty, !text.contains(where: \.isWhitespace) {
                let position = range == textView?.selectedRange ? sourceSelection.location : inferred.location
                let insideCode = isInsideFencedCode(offset: position, in: projection.source)
                let inStrong = strongDelimiters.contains {
                    NSMaxRange($0.opening) <= position && position <= $0.closing.location
                }
                let wraps = !insideCode && typingBold && !inStrong
                let replacement = wraps ? "**" + text + "**" : text
                edit = MarkdownEdit(
                    range: NSRange(location: position, length: 0),
                    replacement: replacement,
                    selection: NSRange(location: position + replacement.utf16.count - (wraps ? 2 : 0), length: 0)
                )
            } else {
                edit = projection.edit(in: range, replacement: text)
            }

            let base = remote ?? projection.source
            if remote != nil {
                let change = SourceDifference(from: projection.source, to: base)
                if let relocated = change.rebase(edit.range) {
                    edit = MarkdownEdit(
                        range: relocated,
                        replacement: edit.replacement,
                        selection: NSRange(location: edit.selection.location + relocated.location - edit.range.location, length: 0)
                    )
                } else {
                    // Keep the new composition beside overlapping remote text.
                    let insertion = change.relocate(edit.range)
                    edit = MarkdownEdit(
                        range: insertion,
                        replacement: text,
                        selection: NSRange(location: insertion.location + text.utf16.count, length: 0)
                    )
                }
            }

            let updated = (base as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            if spawnChecklistIfNeeded(source: updated, selection: edit.selection) { return }
            let rendered = styled(updated, selection: edit.selection)
            // A plain deletion can create a Markdown link by bringing its punctuation together.
            // Escape the opening bracket so only the selected characters change on screen.
            if remote == nil, text.isEmpty, let newLink = rendered.links.first(where: {
                $0.sourceRange.location < edit.range.location && edit.range.location < NSMaxRange($0.sourceRange)
            }), !styledLinks.contains(where: { $0.sourceRange == newLink.sourceRange && $0.target == newLink.target }),
               (updated as NSString).character(at: newLink.sourceRange.location) == 91 {
                let escaped = (updated as NSString).replacingCharacters(
                    in: NSRange(location: newLink.sourceRange.location, length: 0), with: "\\"
                )
                let correction = SourceDifference(from: base, to: escaped)
                let corrected = styled(escaped, selection: edit.selection)
                let expected = (projection.displayText as NSString).replacingCharacters(in: range, with: "")
                if corrected.projection.displayText.utf16.elementsEqual(expected.utf16) {
                    applyMarkdownEdit(MarkdownEdit(
                        range: correction.range,
                        replacement: correction.replacement,
                        selection: NSRange(location: edit.selection.location + 1, length: 0)
                    ), styled: corrected)
                    return
                }
            }
            if remote == nil, range.length > 0,
               let corrected = repairStrongBoundary(in: range, with: text, previousResult: rendered) {
                applyMarkdownEdit(corrected.edit, styled: corrected.rendered)
                return
            }
            applyMarkdownEdit(edit, source: remote, styled: rendered)
        }

        private func repairStrongBoundary(
            in range: NSRange,
            with text: String,
            previousResult: MarkdownProseStyler.StyledResult
        ) -> (edit: MarkdownEdit, rendered: MarkdownProseStyler.StyledResult)? {
            let expected = (projection.displayText as NSString).replacingCharacters(in: range, with: text)
            guard !previousResult.projection.displayText.utf16.elementsEqual(expected.utf16) else { return nil }

            // CommonMark's underscore delimiters cannot close within a word. When an ordinary
            // deletion joins the formatted word to its neighbor, keep that run using asterisks.
            let source = projection.source as NSString
            let changedSource = projection.sourceRange(forDisplayRange: range)
            let pairs = strongDelimiters.filter {
                NSIntersectionRange(NSUnionRange($0.opening, $0.closing), changedSource).length > 0
                    && source.substring(with: $0.opening) == "__"
            }
            guard !pairs.isEmpty else { return nil }
            let candidateSource = NSMutableString(string: projection.source)
            for pair in pairs {
                candidateSource.replaceCharacters(in: pair.opening, with: "**")
                candidateSource.replaceCharacters(in: pair.closing, with: "**")
            }
            let candidate = styled(candidateSource as String)
            guard candidate.projection.displayText.utf16.elementsEqual(projection.displayText.utf16) else { return nil }
            let edit = candidate.projection.edit(in: range, replacement: text)
            let updated = candidateSource.replacingCharacters(in: edit.range, with: edit.replacement)
            let rendered = styled(updated)
            guard rendered.projection.displayText.utf16.elementsEqual(expected.utf16) else { return nil }
            let difference = SourceDifference(from: projection.source, to: updated)
            return (MarkdownEdit(range: difference.range, replacement: difference.replacement, selection: edit.selection), rendered)
        }

        private func spawnChecklistIfNeeded(source: String, selection: NSRange) -> Bool {
            let ns = source as NSString
            let lineRange = currentLineRange(in: ns, at: selection.location)
            guard lineRange.length >= 2 else { return false }
            let line = ns.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let title: String
            if trimmed == "[]" || trimmed == "- [ ]" {
                title = ""
            } else if line.hasPrefix("[] ") {
                title = String(line.dropFirst(3))
            } else if line.hasPrefix("- [ ] ") {
                title = String(line.dropFirst(6))
            } else {
                return false
            }
            guard !isInsideFencedCode(offset: selection.location, in: source) else { return false }
            let before = ns.substring(to: lineRange.location).trimmingCharacters(in: .newlines)
            let after = ns.substring(from: NSMaxRange(lineRange)).trimmingCharacters(in: .newlines)
            parent.onSpawnChecklist(before, title, after)
            return true
        }

        // MARK: - Programmatic Toolbar Actions

        func perform(action: SegmentedProseAction) {
            guard parent.isEditable, let tv = textView, !tv.isComposing else { return }
            let current = projection.source
            let ns = current as NSString
            let sel = sourceSelection
            guard !isInsideFencedCode(offset: sel.location, in: current) else { return }

            switch action {
            case .none:
                break

            case .setHeading(let level):
                let heading = headings.first {
                    $0.range.location <= sel.location && sel.location <= NSMaxRange($0.range)
                }
                let line = heading?.range ?? currentLineRange(in: ns, at: sel.location)
                let markers = heading?.delimiters ?? []
                let content = NSMutableString(string: ns.substring(with: line))
                for marker in markers.reversed() {
                    content.deleteCharacters(in: NSRange(location: marker.location - line.location, length: marker.length))
                }
                let prefix: String
                switch level {
                case .h1: prefix = heading?.level == 1 ? "" : "# "
                case .h2: prefix = heading?.level == 2 ? "" : "## "
                case .h3: prefix = heading?.level == 3 ? "" : "### "
                case .body: prefix = ""
                }
                func remap(_ offset: Int) -> Int {
                    let before = markers.reduce(0) { count, marker in
                        count + max(0, min(offset - marker.location, marker.length))
                    }
                    return offset - before + prefix.utf16.count
                }
                let start = remap(sel.location)
                applyMarkdownEdit(MarkdownEdit(
                    range: line,
                    replacement: prefix + (content as String),
                    selection: NSRange(location: start, length: remap(NSMaxRange(sel)) - start)
                ))

            case .toggleBold:
                if sel.length == 0 {
                    let containing = strongDelimiters.first {
                        NSMaxRange($0.opening) <= sel.location && sel.location <= $0.closing.location
                    }
                    if let containing, sel.location == containing.closing.location {
                        sourceCaret = NSMaxRange(containing.closing)
                        typingBold = false
                    } else {
                        typingBold.toggle()
                    }
                    updateTypingAttributes(forcePlainBody: !typingBold)
                    return
                }
                let selected = ns.substring(with: sel)
                for marker in ["**", "__"] {
                    if sel.location >= 2, NSMaxRange(sel) + 2 <= ns.length,
                       ns.substring(with: NSRange(location: sel.location - 2, length: 2)) == marker,
                       ns.substring(with: NSRange(location: NSMaxRange(sel), length: 2)) == marker {
                        applyMarkdownEdit(MarkdownEdit(
                            range: NSRange(location: sel.location - 2, length: sel.length + 4),
                            replacement: selected,
                            selection: NSRange(location: sel.location - 2, length: sel.length)
                        ))
                        return
                    }
                }
                let leading = selected.prefix(while: \.isWhitespace)
                let content = selected.dropFirst(leading.count)
                let trailing = content.reversed().prefix(while: \.isWhitespace).count
                let core = content.dropLast(trailing)
                guard !core.isEmpty, !core.contains(where: \.isNewline) else { return }
                let target = NSRange(location: sel.location + leading.utf16.count, length: core.utf16.count)
                applyMarkdownEdit(MarkdownEdit(
                    range: target,
                    replacement: "**" + core + "**",
                    selection: NSRange(location: target.location + 2, length: target.length)
                ))

            case .toggleBullet:
                let lineRange = currentLineRange(in: ns, at: sel.location)
                let line = ns.substring(with: lineRange)
                let leading = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
                let rest = String(line.dropFirst(leading.count))
                let replacement: String
                if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
                    replacement = leading + String(rest.dropFirst(2))
                } else {
                    replacement = leading + "- " + rest
                }
                let updated = ns.replacingCharacters(in: lineRange, with: replacement)
                let delta = (replacement as NSString).length - lineRange.length
                let nextLoc = max(lineRange.location, min((updated as NSString).length, sel.location + delta))
                commitSource(updated, selection: NSRange(location: nextLoc, length: 0))

            case .convertLineToChecklist:
                let lineRange = currentLineRange(in: ns, at: sel.location)
                let line = ns.substring(with: lineRange)
                    .replacingOccurrences(of: #"^\s*(?:[-*+]|\d+\.|#{1,6}|>)\s+"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let before = lineRange.location > 0
                    ? ns.substring(to: lineRange.location).trimmingCharacters(in: .newlines)
                    : ""
                let afterStart = min(ns.length, NSMaxRange(lineRange))
                let after = afterStart < ns.length
                    ? ns.substring(from: afterStart).trimmingCharacters(in: .newlines)
                    : ""
                parent.onSpawnChecklist(before, line, after)

            case .createPageFromSelection:
                if sel.length > 0, NSMaxRange(sel) <= ns.length {
                    let selected = projection.displayRange(forSourceRange: sel)
                    let selectedText = (projection.displayText as NSString).substring(with: selected)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !selectedText.isEmpty, let relLink = parent.onPromoteLine(selectedText) else { return }
                    let replacement = "[[\(relLink)]]"
                    let updated = ns.replacingCharacters(in: sel, with: replacement)
                    commitSource(updated, selection: NSRange(location: sel.location + (replacement as NSString).length, length: 0))
                    tv.resignFirstResponder()
                    parent.onOpenCreatedPage(relLink)
                    return
                }
                let lineRange = currentLineRange(in: ns, at: sel.location)
                let line = ns.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if let wiki = SegmentedDocumentCodec.parseExactWikilink(line) {
                    tv.resignFirstResponder()
                    parent.onOpenLink(wiki.target)
                    return
                }
                let title = line.replacingOccurrences(of: #"^(?:[-*+]|\d+\.|#{1,6}|>)\s+"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, let relLink = parent.onPromoteLine(title) else { return }
                let replacement = "[[\(relLink)]]"
                let updated = ns.replacingCharacters(in: lineRange, with: replacement)
                commitSource(updated, selection: NSRange(location: lineRange.location + (replacement as NSString).length, length: 0))
                tv.resignFirstResponder()
                parent.onOpenCreatedPage(relLink)
            }
        }

        // MARK: - Native System UIToolbar Keyboard Accessory

        #if !targetEnvironment(macCatalyst)
        private func toolbarState(for active: SegmentedProseActiveState) -> SegmentedToolbarState {
            SegmentedToolbarState(
                allowsDocumentEditing: parent.isEditable,
                heading: active.heading,
                isInChecklist: false,
                isBullet: active.isBullet,
                canFormatProse: parent.isEditable
            )
        }

        func makeNativeKeyboardToolbar() -> ScrollingKeyboardToolbar {
            let initial = toolbarState(for: lastReportedActiveState ?? SegmentedProseActiveState())
            let actions = SegmentedEditorToolbarActions(
                onHeading: { [weak self] level in
                    self?.perform(action: .setHeading(level))
                },
                onToggleBold: { [weak self] in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    self?.perform(action: .toggleBold)
                },
                onToggleChecklist: { [weak self] in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    self?.perform(action: .convertLineToChecklist)
                },
                onToggleBullet: { [weak self] in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    self?.perform(action: .toggleBullet)
                },
                onCreatePage: { [weak self] in
                    self?.perform(action: .createPageFromSelection)
                },
                onAttach: { [weak self] action in
                    self?.parent.onAttach(action)
                },
                canTakePhoto: parent.canTakePhoto
            )
            let bar = ScrollingKeyboardToolbar.makeEditorToolbar(state: initial, actions: actions)
            keyboardToolbar = bar
            return bar
        }
        #endif
    }
}

extension SegmentedProseTextView {
    init(
        readOnlyMarkdown: String,
        accentUIColor: UIColor,
        appearance: AppearanceSettings = .default,
        workspaceRevisionTick: Int = 0,
        linkPresentationRevision: Int = 0,
        liveMarkers: [LiveCollaboratorMarker] = [],
        liveHighlights: [AuthoredRange] = [],
        roster: HouseholdRoster? = nil,
        resolveLinkPresentation: @escaping (String) -> PluginLinkPresentation? = { _ in nil },
        onOpenLink: @escaping (String) -> Void = { _ in },
        onOpenTag: @escaping (String) -> Void = { _ in }
    ) {
        self._markdown = .constant(readOnlyMarkdown)
        self._actionTrigger = .constant(.none)
        self.isEditable = false
        self.accentUIColor = accentUIColor
        self.appearance = appearance
        self.requestFocusToken = 0
        self.workspaceRevisionTick = workspaceRevisionTick
        self.linkPresentationRevision = linkPresentationRevision
        self.resolveLinkPresentation = resolveLinkPresentation
        self.onFocusChanged = { _ in }
        self.onActiveStateChanged = { _ in }
        self.onOpenLink = onOpenLink
        self.onOpenTag = onOpenTag
        self.onPromoteLine = { _ in nil }
        self.onSpawnChecklist = { _, _, _ in }
        self.onAttach = { _ in }
        self.canTakePhoto = false
        self.onInsertAttachments = { _, _, _ in }
        self.onBackspaceAtStart = { false }
        self.liveMarkers = liveMarkers
        self.liveHighlights = liveHighlights
        self.roster = roster
    }
}
