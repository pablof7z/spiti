import UIKit
import SpitiDesignSystem
import SpitiCore

public extension NSAttributedString.Key {
    static let segmentedPillColor = NSAttributedString.Key("SpitiSegmentedPillColor")
}

public enum SideTableDecorationStyle: Equatable {
    case highlight(UIColor)
    case caretMarker(UIColor)
}

public struct SideTableDecoration: Equatable {
    public let id: String
    public let pluginID: String
    public var displayRange: NSRange
    public let style: SideTableDecorationStyle

    public init(
        id: String,
        pluginID: String,
        displayRange: NSRange,
        style: SideTableDecorationStyle
    ) {
        self.id = id
        self.pluginID = pluginID
        self.displayRange = displayRange
        self.style = style
    }
}

public final class SegmentedPillLayoutManager: NSLayoutManager {
    public struct PillFragmentGeometry {
        public let rect: CGRect
        public let cornerRadius: CGFloat
        public let isFirstFragment: Bool
        public let isLastFragment: Bool
        public let metrics: InlinePillMetrics

        public init(
            rect: CGRect,
            cornerRadius: CGFloat,
            isFirstFragment: Bool,
            isLastFragment: Bool,
            metrics: InlinePillMetrics
        ) {
            self.rect = rect
            self.cornerRadius = cornerRadius
            self.isFirstFragment = isFirstFragment
            self.isLastFragment = isLastFragment
            self.metrics = metrics
        }
    }

    private struct CachedPill {
        var range: NSRange
        let color: UIColor
        let lineSpacing: CGFloat
        let hasLeadingIcon: Bool
        let precededByWhitespace: Bool
        let metrics: InlinePillMetrics
    }

    private struct PillSurfaceCacheKey: Hashable {
        let colorID: ObjectIdentifier
        let isHovered: Bool
    }

    public weak var ownerTextView: UITextView?
    private(set) var sideTableDecorations: [SideTableDecoration] = []
    private var _hoveredPillRange: NSRange?
    private var cachedCodeBlocks: [(info: CodeBlockSurfaceInfo, range: NSRange)] = []
    private var cachedBlockquoteRanges: [NSRange] = []
    private var cachedThematicBreakRanges: [NSRange] = []
    private var cachedPills: [CachedPill] = []
    private var backgroundCacheDirty = true
    private var cachedStorageID: ObjectIdentifier?

    public var hoveredPillRange: NSRange? {
        get { _hoveredPillRange }
        set {
            guard _hoveredPillRange != newValue else { return }
            let oldValue = _hoveredPillRange
            _hoveredPillRange = newValue
            guard let storage = textStorage, storage.length > 0 else { return }
            let bounds = NSRange(location: 0, length: storage.length)
            for range in [oldValue, newValue].compactMap({ $0 }) {
                let clipped = NSIntersectionRange(range, bounds)
                if clipped.length > 0 {
                    invalidateDisplay(forCharacterRange: clipped)
                }
            }
        }
    }

    public override func processEditing(
        for textStorage: NSTextStorage,
        edited editMask: NSTextStorage.EditActions,
        range newCharRange: NSRange,
        changeInLength delta: Int,
        invalidatedRange invalidatedCharRange: NSRange
    ) {
        if editMask.contains(.editedCharacters) {
            _hoveredPillRange = nil
        }
        if editMask.contains(.editedAttributes) || cachedStorageID != ObjectIdentifier(textStorage) {
            backgroundCacheDirty = true
        } else if editMask.contains(.editedCharacters), !backgroundCacheDirty {
            shiftOrInvalidateBackgroundCache(newCharRange: newCharRange, delta: delta)
        }
        super.processEditing(
            for: textStorage,
            edited: editMask,
            range: newCharRange,
            changeInLength: delta,
            invalidatedRange: invalidatedCharRange
        )
    }

    private func shiftCachedRange(
        _ range: inout NSRange,
        editStart: Int,
        oldEditEnd: Int,
        delta: Int
    ) -> Bool {
        if NSMaxRange(range) < editStart {
            return true
        }
        if range.location >= oldEditEnd && (editStart > 0 || range.location > 0) {
            range.location += delta
            return true
        }
        return false
    }

    private func shiftOrInvalidateBackgroundCache(newCharRange: NSRange, delta: Int) {
        guard newCharRange.location != NSNotFound else {
            backgroundCacheDirty = true
            return
        }
        let editStart = newCharRange.location
        let oldEditEnd = editStart + newCharRange.length - delta

        for i in cachedCodeBlocks.indices {
            if !shiftCachedRange(&cachedCodeBlocks[i].range, editStart: editStart, oldEditEnd: oldEditEnd, delta: delta) {
                backgroundCacheDirty = true
                return
            }
        }
        for i in cachedBlockquoteRanges.indices {
            if !shiftCachedRange(&cachedBlockquoteRanges[i], editStart: editStart, oldEditEnd: oldEditEnd, delta: delta) {
                backgroundCacheDirty = true
                return
            }
        }
        for i in cachedThematicBreakRanges.indices {
            if !shiftCachedRange(&cachedThematicBreakRanges[i], editStart: editStart, oldEditEnd: oldEditEnd, delta: delta) {
                backgroundCacheDirty = true
                return
            }
        }
        for i in cachedPills.indices {
            // Invalidate if the edit touched the character immediately before the pill,
            // because `precededByWhitespace` may have changed.
            if cachedPills[i].range.location == oldEditEnd ||
                !shiftCachedRange(&cachedPills[i].range, editStart: editStart, oldEditEnd: oldEditEnd, delta: delta) {
                backgroundCacheDirty = true
                return
            }
        }
    }

    private func rebuildBackgroundCacheIfNeeded(storage: NSTextStorage) {
        let storageID = ObjectIdentifier(storage)
        guard backgroundCacheDirty || cachedStorageID != storageID else { return }
        backgroundCacheDirty = false
        cachedStorageID = storageID
        cachedCodeBlocks.removeAll(keepingCapacity: true)
        cachedBlockquoteRanges.removeAll(keepingCapacity: true)
        cachedThematicBreakRanges.removeAll(keepingCapacity: true)
        cachedPills.removeAll(keepingCapacity: true)

        let fullRange = NSRange(location: 0, length: storage.length)
        guard fullRange.length > 0 else { return }

        storage.enumerateAttribute(.codeBlockSurface, in: fullRange, options: []) { value, range, _ in
            guard let info = value as? CodeBlockSurfaceInfo else { return }
            if let lastIdx = cachedCodeBlocks.indices.last,
               cachedCodeBlocks[lastIdx].info.blockID == info.blockID,
               NSMaxRange(cachedCodeBlocks[lastIdx].range) == range.location {
                cachedCodeBlocks[lastIdx].range.length += range.length
            } else {
                cachedCodeBlocks.append((info, range))
            }
        }

        storage.enumerateAttribute(.blockquoteBar, in: fullRange, options: []) { value, range, _ in
            guard (value as? Bool) == true else { return }
            if let lastIdx = cachedBlockquoteRanges.indices.last,
               NSMaxRange(cachedBlockquoteRanges[lastIdx]) == range.location {
                cachedBlockquoteRanges[lastIdx].length += range.length
            } else {
                cachedBlockquoteRanges.append(range)
            }
        }

        storage.enumerateAttribute(.thematicBreakRule, in: fullRange, options: []) { value, range, _ in
            guard (value as? Bool) == true else { return }
            if let lastIdx = cachedThematicBreakRanges.indices.last,
               NSMaxRange(cachedThematicBreakRanges[lastIdx]) == range.location {
                cachedThematicBreakRanges[lastIdx].length += range.length
            } else {
                cachedThematicBreakRanges.append(range)
            }
        }

        let nsString = storage.string as NSString
        storage.enumerateAttribute(.segmentedPillColor, in: fullRange, options: []) { value, range, _ in
            guard let color = value as? UIColor else { return }
            if let lastIdx = cachedPills.indices.last,
               NSMaxRange(cachedPills[lastIdx].range) == range.location,
               cachedPills[lastIdx].color == color {
                cachedPills[lastIdx].range.length += range.length
            } else {
                let font = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
                    ?? UIFont.preferredFont(forTextStyle: .body)
                let paragraphStyle = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
                let lineSpacing = paragraphStyle?.lineSpacing ?? 0
                let hasLeadingIcon = storage.attribute(.attachment, at: range.location, effectiveRange: nil) is InlineLinkIconAttachment
                let precededByWhitespace: Bool = {
                    guard range.location > 0 else { return false }
                    let prevUnit = nsString.character(at: range.location - 1)
                    guard let scalar = UnicodeScalar(prevUnit) else { return false }
                    return CharacterSet.whitespaces.contains(scalar)
                }()
                let metrics = InlinePillMetrics(font: font, hasLeadingIcon: hasLeadingIcon)
                cachedPills.append(
                    CachedPill(
                        range: range,
                        color: color,
                        lineSpacing: lineSpacing,
                        hasLeadingIcon: hasLeadingIcon,
                        precededByWhitespace: precededByWhitespace,
                        metrics: metrics
                    )
                )
            }
        }
    }

    private func firstIntersectingIndex(
        count: Int,
        maxRangeAt: (Int) -> Int,
        visibleStart: Int
    ) -> Int {
        var lo = 0
        var hi = count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if maxRangeAt(mid) <= visibleStart {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    private func intersectingRangeSlice(
        count: Int,
        rangeAt: (Int) -> NSRange,
        visibleStart: Int,
        visibleEnd: Int
    ) -> Range<Int> {
        let start = firstIntersectingIndex(
            count: count,
            maxRangeAt: { NSMaxRange(rangeAt($0)) },
            visibleStart: visibleStart
        )
        var end = start
        while end < count && rangeAt(end).location < visibleEnd {
            end += 1
        }
        return start..<end
    }

    public func fullPillCharacterRange(containing charIndex: Int) -> NSRange? {
        guard let storage = textStorage,
              charIndex >= 0,
              charIndex < storage.length else { return nil }
        var effective = NSRange(location: 0, length: 0)
        guard storage.attribute(
            .segmentedPillColor,
            at: charIndex,
            longestEffectiveRange: &effective,
            in: NSRange(location: 0, length: storage.length)
        ) as? UIColor != nil, effective.length > 0 else {
            return nil
        }
        return effective
    }

    public func pillFragments(
        forFullCharacterRange fullRange: NSRange,
        at origin: CGPoint = .zero
    ) -> [PillFragmentGeometry] {
        guard let storage = textStorage,
              fullRange.location >= 0,
              NSMaxRange(fullRange) <= storage.length,
              fullRange.length > 0 else { return [] }

        let font = (storage.attribute(.font, at: fullRange.location, effectiveRange: nil) as? UIFont)
            ?? UIFont.preferredFont(forTextStyle: .body)
        let paragraphStyle = storage.attribute(.paragraphStyle, at: fullRange.location, effectiveRange: nil) as? NSParagraphStyle
        let lineSpacing = paragraphStyle?.lineSpacing ?? 0
        let hasLeadingIcon = storage.attribute(.attachment, at: fullRange.location, effectiveRange: nil) is InlineLinkIconAttachment
        let precededByWhitespace: Bool = {
            guard fullRange.location > 0 else { return false }
            let prevUnit = (storage.string as NSString).character(at: fullRange.location - 1)
            guard let scalar = UnicodeScalar(prevUnit) else { return false }
            return CharacterSet.whitespaces.contains(scalar)
        }()
        let metrics = InlinePillMetrics(font: font, hasLeadingIcon: hasLeadingIcon)

        return pillFragments(
            forCharacterRange: fullRange,
            lineSpacing: lineSpacing,
            precededByWhitespace: precededByWhitespace,
            metrics: metrics,
            at: origin
        )
    }

    private func pillFragments(
        for cachedPill: CachedPill,
        at origin: CGPoint
    ) -> [PillFragmentGeometry] {
        guard let storage = textStorage,
              cachedPill.range.location >= 0,
              cachedPill.range.length > 0,
              NSMaxRange(cachedPill.range) <= storage.length else { return [] }
        return pillFragments(
            forCharacterRange: cachedPill.range,
            lineSpacing: cachedPill.lineSpacing,
            precededByWhitespace: cachedPill.precededByWhitespace,
            metrics: cachedPill.metrics,
            at: origin
        )
    }

    private func pillFragments(
        forCharacterRange fullRange: NSRange,
        lineSpacing: CGFloat,
        precededByWhitespace: Bool,
        metrics: InlinePillMetrics,
        at origin: CGPoint
    ) -> [PillFragmentGeometry] {
        let pillGlyphRange = glyphRange(forCharacterRange: fullRange, actualCharacterRange: nil)
        guard pillGlyphRange.location != NSNotFound, pillGlyphRange.length > 0 else { return [] }

        var rawFragments: [(glyphRect: CGRect, baselineY: CGFloat, lineOriginX: CGFloat)] = []
        enumerateLineFragments(forGlyphRange: pillGlyphRange) { lineRect, _, textContainer, lineGlyphRange, _ in
            let clipped = NSIntersectionRange(pillGlyphRange, lineGlyphRange)
            guard clipped.length > 0 else { return }
            let glyphRect = self.boundingRect(forGlyphRange: clipped, in: textContainer)
            let baselineY = lineRect.minY + self.location(forGlyphAt: clipped.location).y
            rawFragments.append((glyphRect: glyphRect, baselineY: baselineY, lineOriginX: lineRect.minX))
        }

        let total = rawFragments.count
        return rawFragments.enumerated().map { index, raw in
            let isFirst = index == 0
            let isLast = index == total - 1
            var rect = metrics.fragmentRect(
                glyphRect: raw.glyphRect,
                baselineY: raw.baselineY,
                lineOriginX: raw.lineOriginX,
                lineSpacing: lineSpacing,
                isFirstFragment: isFirst,
                isLastFragment: isLast,
                precededByWhitespace: precededByWhitespace
            )
            rect.origin.x += origin.x
            rect.origin.y += origin.y
            return PillFragmentGeometry(
                rect: rect,
                cornerRadius: metrics.cornerRadius,
                isFirstFragment: isFirst,
                isLastFragment: isLast,
                metrics: metrics
            )
        }
    }

    public var concealedCharacters: [NSRange] = [] {
        didSet {
            guard oldValue != concealedCharacters, let storage = textStorage else { return }
            for range in oldValue + concealedCharacters {
                let clipped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
                if clipped.length > 0 { invalidateDisplay(forCharacterRange: clipped) }
            }
        }
    }

    public override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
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

    public func setSideTableDecorations(_ next: [SideTableDecoration]) {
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

    public func shiftSideTableDecorations(afterDisplayRange displayRange: NSRange, delta: Int) {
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

    public func hitTestSideTableDecoration(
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

    public override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard let storage = textStorage, storage.length > 0 else {
            super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard charRange.location != NSNotFound, charRange.length > 0 else {
            super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
            return
        }

        rebuildBackgroundCacheIfNeeded(storage: storage)

        let traits = ownerTextView?.traitCollection
        let visibleStart = charRange.location
        let visibleEnd = NSMaxRange(charRange)

        let codeBlockSlice = intersectingRangeSlice(
            count: cachedCodeBlocks.count,
            rangeAt: { cachedCodeBlocks[$0].range },
            visibleStart: visibleStart,
            visibleEnd: visibleEnd
        )
        if !codeBlockSlice.isEmpty {
            drawCodeBlockSurfaces(
                cachedCodeBlocks[codeBlockSlice],
                in: storage,
                traits: traits,
                at: origin
            )
        }

        let blockquoteSlice = intersectingRangeSlice(
            count: cachedBlockquoteRanges.count,
            rangeAt: { cachedBlockquoteRanges[$0] },
            visibleStart: visibleStart,
            visibleEnd: visibleEnd
        )
        if !blockquoteSlice.isEmpty {
            drawBlockquoteBars(cachedBlockquoteRanges[blockquoteSlice], traits: traits, at: origin)
        }

        let thematicBreakSlice = intersectingRangeSlice(
            count: cachedThematicBreakRanges.count,
            rangeAt: { cachedThematicBreakRanges[$0] },
            visibleStart: visibleStart,
            visibleEnd: visibleEnd
        )
        if !thematicBreakSlice.isEmpty {
            drawThematicBreaks(cachedThematicBreakRanges[thematicBreakSlice], traits: traits, at: origin)
        }

        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)

        if !sideTableDecorations.isEmpty {
            drawSideTableDecorations(
                in: storage,
                visibleCharRange: charRange,
                traits: traits,
                at: origin
            )
        }

        let pillSlice = intersectingRangeSlice(
            count: cachedPills.count,
            rangeAt: { cachedPills[$0].range },
            visibleStart: visibleStart,
            visibleEnd: visibleEnd
        )
        if !pillSlice.isEmpty {
            drawInlinePills(
                cachedPills[pillSlice],
                traits: traits ?? .current,
                at: origin
            )
        }
    }

    private func drawInlinePills(
        _ pills: ArraySlice<CachedPill>,
        traits: UITraitCollection,
        at origin: CGPoint
    ) {
        let ctx = UIGraphicsGetCurrentContext()
        ctx?.saveGState()
        defer { ctx?.restoreGState() }

        var surfaceCache: [PillSurfaceCacheKey: InlinePillSurface] = [:]
        var appliedSurfaceKey: PillSurfaceCacheKey?

        for pill in pills {
            let isHovered = _hoveredPillRange.map { NSIntersectionRange($0, pill.range).length > 0 } ?? false
            let surfaceKey = PillSurfaceCacheKey(colorID: ObjectIdentifier(pill.color), isHovered: isHovered)
            let surface: InlinePillSurface
            if let cached = surfaceCache[surfaceKey] {
                surface = cached
            } else {
                let resolved = InlinePillSurface.resolve(
                    accentColor: pill.color,
                    traitCollection: traits,
                    isHovered: isHovered
                )
                surfaceCache[surfaceKey] = resolved
                surface = resolved
            }

            let fragments = pillFragments(for: pill, at: origin)
            for fragment in fragments {
                if let ctx, fragment.isFirstFragment && fragment.isLastFragment {
                    guard fragment.rect.width > 0, fragment.rect.height > 0 else { continue }
                    let radius = max(0, min(fragment.cornerRadius, fragment.rect.width / 2, fragment.rect.height / 2))
                    let fillPath = CGPath(
                        roundedRect: fragment.rect,
                        cornerWidth: radius,
                        cornerHeight: radius,
                        transform: nil
                    )
                    if appliedSurfaceKey != surfaceKey {
                        ctx.setFillColor(surface.fillColor.cgColor)
                        ctx.setStrokeColor(surface.strokeColor.cgColor)
                        ctx.setLineWidth(surface.strokeWidth)
                        appliedSurfaceKey = surfaceKey
                    }
                    ctx.beginPath()
                    ctx.addPath(fillPath)
                    ctx.fillPath()

                    let insetRect = fragment.rect.insetBy(dx: surface.strokeWidth / 2, dy: surface.strokeWidth / 2)
                    if insetRect.width > 0, insetRect.height > 0 {
                        let insetRadius = max(
                            0,
                            min(fragment.cornerRadius - surface.strokeWidth / 2, insetRect.width / 2, insetRect.height / 2)
                        )
                        let strokePath = CGPath(
                            roundedRect: insetRect,
                            cornerWidth: insetRadius,
                            cornerHeight: insetRadius,
                            transform: nil
                        )
                        ctx.beginPath()
                        ctx.addPath(strokePath)
                        ctx.strokePath()
                    }
                } else {
                    let fillPath = fragment.metrics.fillPath(
                        in: fragment.rect,
                        isFirstFragment: fragment.isFirstFragment,
                        isLastFragment: fragment.isLastFragment
                    )
                    surface.fillColor.setFill()
                    fillPath.fill()

                    let strokePath = fragment.metrics.strokePath(
                        in: fragment.rect,
                        strokeWidth: surface.strokeWidth,
                        isFirstFragment: fragment.isFirstFragment,
                        isLastFragment: fragment.isLastFragment
                    )
                    surface.strokeColor.setStroke()
                    strokePath.stroke()
                    appliedSurfaceKey = nil
                }
            }
        }
    }

    private func drawSideTableDecorations(
        in storage: NSTextStorage,
        visibleCharRange: NSRange,
        traits: UITraitCollection?,
        at origin: CGPoint
    ) {
        let visibleStart = visibleCharRange.location
        let visibleEnd = NSMaxRange(visibleCharRange)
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

    private func drawCodeBlockSurfaces(
        _ blocks: ArraySlice<(info: CodeBlockSurfaceInfo, range: NSRange)>,
        in storage: NSTextStorage,
        traits: UITraitCollection?,
        at origin: CGPoint
    ) {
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

    private func drawBlockquoteBars(
        _ ranges: ArraySlice<NSRange>,
        traits: UITraitCollection?,
        at origin: CGPoint
    ) {
        let barColor: UIColor = {
            let base = UIColor.separator
            return traits.map { base.resolvedColor(with: $0) } ?? base
        }()

        for range in ranges {
            let barGlyphRange = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard barGlyphRange.location != NSNotFound, barGlyphRange.length > 0 else { continue }

            var minY = CGFloat.greatestFiniteMagnitude
            var maxY = CGFloat.leastNormalMagnitude
            enumerateLineFragments(forGlyphRange: barGlyphRange) { _, usedRect, _, _, _ in
                minY = min(minY, usedRect.minY)
                maxY = max(maxY, usedRect.maxY)
            }
            guard minY < maxY else { continue }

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

    private func drawThematicBreaks(
        _ ranges: ArraySlice<NSRange>,
        traits: UITraitCollection?,
        at origin: CGPoint
    ) {
        let lineColor: UIColor = {
            let base = UIColor.separator
            return traits.map { base.resolvedColor(with: $0) } ?? base
        }()

        for range in ranges {
            let ruleGlyphRange = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard ruleGlyphRange.location != NSNotFound, ruleGlyphRange.length > 0 else { continue }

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

