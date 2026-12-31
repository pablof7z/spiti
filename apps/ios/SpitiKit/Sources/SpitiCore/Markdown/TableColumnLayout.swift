import CoreGraphics

public struct TableColumnLayoutResult: Equatable {
    public let columnWidths: [CGFloat]
    public let totalWidth: CGFloat
    public let requiresHorizontalScroll: Bool

    public init(
        columnWidths: [CGFloat],
        totalWidth: CGFloat,
        requiresHorizontalScroll: Bool
    ) {
        self.columnWidths = columnWidths
        self.totalWidth = totalWidth
        self.requiresHorizontalScroll = requiresHorizontalScroll
    }
}

public enum TableColumnLayout {
    public static let defaultMinColumnWidth: CGFloat = 80
    public static let defaultMinColumnFloor: CGFloat = 96
    public static let defaultOverflowColumnCap: CGFloat = 280
    public static let overflowTolerance: CGFloat = 0.5

    public static func requiresHorizontalScroll(contentWidth: CGFloat, availableWidth: CGFloat) -> Bool {
        availableWidth.isFinite
            && contentWidth.isFinite
            && availableWidth > 0
            && contentWidth > availableWidth + overflowTolerance
    }

    public static func solve(
        maxWidths: [CGFloat],
        availableWidth: CGFloat,
        minColumnWidth: CGFloat = defaultMinColumnWidth,
        minColumnFloor: CGFloat = defaultMinColumnFloor,
        overflowColumnCap: CGFloat = defaultOverflowColumnCap
    ) -> TableColumnLayoutResult {
        guard !maxWidths.isEmpty else {
            return TableColumnLayoutResult(
                columnWidths: [],
                totalWidth: 0,
                requiresHorizontalScroll: false
            )
        }

        let safeMinFloor = max(0, minColumnFloor.isFinite ? minColumnFloor : defaultMinColumnFloor)
        let safeMinWidth = min(
            safeMinFloor,
            max(0, minColumnWidth.isFinite ? minColumnWidth : defaultMinColumnWidth)
        )
        let safeOverflowCap = max(
            safeMinFloor,
            overflowColumnCap.isFinite ? overflowColumnCap : defaultOverflowColumnCap
        )

        var clampedMaxWidths: [CGFloat] = []
        var effectiveMins: [CGFloat] = []
        clampedMaxWidths.reserveCapacity(maxWidths.count)
        effectiveMins.reserveCapacity(maxWidths.count)

        for raw in maxWidths {
            let finitePositive = (raw.isFinite && raw > 0) ? raw : 0
            let clamped = max(safeMinWidth, finitePositive)
            clampedMaxWidths.append(clamped)
            effectiveMins.append(min(clamped, safeMinFloor))
        }

        let totalMax = clampedMaxWidths.reduce(CGFloat(0), +)
        guard availableWidth.isFinite && availableWidth > 0 else {
            return TableColumnLayoutResult(
                columnWidths: clampedMaxWidths,
                totalWidth: totalMax,
                requiresHorizontalScroll: false
            )
        }

        if totalMax <= availableWidth {
            return TableColumnLayoutResult(
                columnWidths: clampedMaxWidths,
                totalWidth: totalMax,
                requiresHorizontalScroll: false
            )
        }

        let totalMin = effectiveMins.reduce(CGFloat(0), +)
        if totalMin <= availableWidth {
            var widths = effectiveMins
            var remainingSurplus = max(0, availableWidth - totalMin)
            var slacks: [CGFloat] = []
            var active: [Int] = []
            slacks.reserveCapacity(maxWidths.count)
            active.reserveCapacity(maxWidths.count)

            for idx in 0..<maxWidths.count {
                let slack = max(0, clampedMaxWidths[idx] - effectiveMins[idx])
                slacks.append(slack)
                if slack > 0 {
                    active.append(idx)
                } else {
                    widths[idx] = clampedMaxWidths[idx]
                }
            }

            while !active.isEmpty {
                let equalShare = remainingSurplus / CGFloat(active.count)
                var lockedAny = false
                var nextActive: [Int] = []
                nextActive.reserveCapacity(active.count)

                for idx in active {
                    if slacks[idx] <= equalShare {
                        widths[idx] = clampedMaxWidths[idx]
                        remainingSurplus = max(0, remainingSurplus - slacks[idx])
                        lockedAny = true
                    } else {
                        nextActive.append(idx)
                    }
                }
                active = nextActive
                if !lockedAny { break }
            }

            if !active.isEmpty {
                let equalShare = remainingSurplus / CGFloat(active.count)
                for idx in active {
                    widths[idx] = effectiveMins[idx] + equalShare
                }
            }

            return TableColumnLayoutResult(
                columnWidths: widths,
                totalWidth: availableWidth,
                requiresHorizontalScroll: false
            )
        }

        let overflowWidths = zip(effectiveMins, clampedMaxWidths).map { floor, natural in
            max(floor, min(natural, safeOverflowCap))
        }
        let totalOverflow = overflowWidths.reduce(CGFloat(0), +)
        return TableColumnLayoutResult(
            columnWidths: overflowWidths,
            totalWidth: totalOverflow,
            requiresHorizontalScroll: requiresHorizontalScroll(
                contentWidth: totalOverflow,
                availableWidth: availableWidth
            )
        )
    }

    public static func resolveEditingWidths(
        locked: [CGFloat],
        freshMaxWidths: [CGFloat],
        availableWidth: CGFloat,
        minColumnWidth: CGFloat = defaultMinColumnWidth,
        minColumnFloor: CGFloat = defaultMinColumnFloor,
        overflowColumnCap: CGFloat = defaultOverflowColumnCap
    ) -> [CGFloat] {
        guard locked.count == freshMaxWidths.count else {
            return solve(
                maxWidths: freshMaxWidths,
                availableWidth: availableWidth,
                minColumnWidth: minColumnWidth,
                minColumnFloor: minColumnFloor,
                overflowColumnCap: overflowColumnCap
            ).columnWidths
        }

        let lockedTotal = locked.reduce(CGFloat(0), +)
        if !availableWidth.isFinite
            || availableWidth <= 0
            || lockedTotal >= availableWidth - overflowTolerance {
            return locked
        }

        let fresh = solve(
            maxWidths: freshMaxWidths,
            availableWidth: availableWidth,
            minColumnWidth: minColumnWidth,
            minColumnFloor: minColumnFloor,
            overflowColumnCap: overflowColumnCap
        )
        let merged = zip(locked, fresh.columnWidths).map(max)
        if merged.reduce(CGFloat(0), +) > availableWidth {
            return solve(
                maxWidths: merged,
                availableWidth: availableWidth,
                minColumnWidth: minColumnWidth,
                minColumnFloor: minColumnFloor,
                overflowColumnCap: overflowColumnCap
            ).columnWidths
        }
        return merged
    }
}
