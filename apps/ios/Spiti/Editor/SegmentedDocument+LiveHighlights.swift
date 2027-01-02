import Foundation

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
