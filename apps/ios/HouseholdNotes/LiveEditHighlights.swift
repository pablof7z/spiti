import Foundation

struct AuthoredRange: Equatable {
    let author: String
    let range: Range<Int>
}

struct LiveEditHighlights: Equatable {
    private(set) var revision: Int?
    private(set) var ranges: [AuthoredRange] = []

    mutating func join(at revision: Int) {
        if self.revision != revision { ranges = [] }
        self.revision = revision
    }

    mutating func apply(_ edit: LiveEdit) {
        guard edit.revision > (revision ?? 0) else { return }
        guard let splices = edit.splices else {
            join(at: edit.revision)
            return
        }
        if revision != edit.revision - 1 { ranges = [] }
        revision = edit.revision

        var offset = 0
        for splice in splices {
            let start = splice.start + offset
            let end = start + splice.removed
            let delta = splice.inserted - splice.removed
            ranges = ranges.flatMap { highlight -> [AuthoredRange] in
                var survivors: [AuthoredRange] = []
                let prefixEnd = min(start, highlight.range.upperBound)
                if highlight.range.lowerBound < prefixEnd {
                    survivors.append(AuthoredRange(author: highlight.author, range: highlight.range.lowerBound..<prefixEnd))
                }
                let suffixStart = max(end, highlight.range.lowerBound)
                if suffixStart < highlight.range.upperBound {
                    survivors.append(AuthoredRange(author: highlight.author,
                                                   range: (suffixStart + delta)..<(highlight.range.upperBound + delta)))
                }
                return survivors
            }
            if splice.inserted > 0, let author = edit.author {
                ranges.append(AuthoredRange(author: author, range: start..<(start + splice.inserted)))
            }
            offset += delta
        }

        let sorted = ranges.sorted { $0.range.lowerBound < $1.range.lowerBound }
        ranges = []
        for highlight in sorted {
            if let last = ranges.last, last.author == highlight.author,
               last.range.upperBound == highlight.range.lowerBound {
                ranges[ranges.count - 1] = AuthoredRange(author: last.author,
                    range: last.range.lowerBound..<highlight.range.upperBound)
            } else {
                ranges.append(highlight)
            }
        }
        if ranges.count > 256 { ranges.removeFirst(ranges.count - 256) }
    }
}
