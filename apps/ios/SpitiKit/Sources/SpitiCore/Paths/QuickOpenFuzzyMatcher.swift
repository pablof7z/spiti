import Foundation

public struct QuickOpenFuzzyMatch: Equatable {
    public let score: Int
    public let matchedIndices: [Int]

    public init(
        score: Int,
        matchedIndices: [Int]
    ) {
        self.score = score
        self.matchedIndices = matchedIndices
    }
}

public enum QuickOpenFuzzyMatcher {
    /// Case-insensitive subsequence fuzzy matcher favoring contiguous runs,
    /// word/path boundaries, earlier positions, and tight spans, with a quality floor
    /// that rejects noisy mid-word jumps across word/path separators.
    public static func match(query rawQuery: String, candidate rawCandidate: String) -> QuickOpenFuzzyMatch? {
        guard !rawQuery.isEmpty, !rawCandidate.isEmpty else { return nil }
        if rawQuery.utf8.allSatisfy({ $0 < 128 }) && rawCandidate.utf8.allSatisfy({ $0 < 128 }) {
            return matchASCII(query: rawQuery, candidate: rawCandidate)
        }
        return matchUnicode(query: rawQuery, candidate: rawCandidate)
    }

    @inline(__always)
    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? (b &+ 32) : b
    }

    @inline(__always)
    private static func asciiIsSeparator(_ b: UInt8) -> Bool {
        // '/' = 47, '-' = 45, '_' = 95, ' ' = 32, '.' = 46
        b == 47 || b == 45 || b == 95 || b == 32 || b == 46
    }

    @inline(__always)
    private static func asciiIsWordBoundary(at pos: Int, in candidate: [UInt8]) -> Bool {
        if pos == 0 { return true }
        let prev = candidate[pos - 1]
        if asciiIsSeparator(prev) { return true }
        let cur = candidate[pos]
        return (cur >= 65 && cur <= 90) && (prev >= 97 && prev <= 122)
    }

    @inline(__always)
    private static func asciiBytesMatch(_ qLower: UInt8, _ cLower: UInt8) -> Bool {
        if qLower == cLower { return true }
        // ' ' = 32, '-' = 45, '_' = 95
        if (qLower == 32 || qLower == 45) && (cLower == 32 || cLower == 45 || cLower == 95) { return true }
        return false
    }

    private static func passesQualityFloorASCII(positions: [Int], candidate: [UInt8], score: Int) -> Bool {
        let count = positions.count
        guard count >= 3 else { return true }
        let extraSpan = (positions[count - 1] - positions[0] + 1) - count
        guard extraSpan > 0 else { return true }
        guard score > 0 else { return false }

        for i in 1..<count {
            let prevPos = positions[i - 1]
            let pos = positions[i]
            guard pos > prevPos + 1 else { continue }
            if asciiIsSeparator(candidate[pos]) || asciiIsWordBoundary(at: pos, in: candidate) {
                continue
            }
            for scan in (prevPos + 1)..<pos where asciiIsSeparator(candidate[scan]) {
                return false
            }
        }
        return true
    }

    private static func matchASCII(query rawQuery: String, candidate rawCandidate: String) -> QuickOpenFuzzyMatch? {
        let qCount = rawQuery.utf8.count
        let cCount = rawCandidate.utf8.count
        guard qCount > 0, cCount > 0, qCount <= cCount else { return nil }

        let qBytes = Array(rawQuery.utf8).map(asciiLower)
        let cBytes = Array(rawCandidate.utf8)

        var positions = [Int]()
        positions.reserveCapacity(qCount)

        var cIndex = 0
        for qi in 0..<qCount {
            let qb = qBytes[qi]
            var found = false
            while cIndex < cCount {
                if asciiBytesMatch(qb, asciiLower(cBytes[cIndex])) {
                    positions.append(cIndex)
                    cIndex += 1
                    found = true
                    break
                }
                cIndex += 1
            }
            if !found { return nil }
        }

        var bestPositions: [Int]?
        var bestScore = Int.min

        func consider(_ candidatePositions: [Int]) {
            let s = scoreMatchASCII(positions: candidatePositions, candidate: cBytes)
            guard s > bestScore, passesQualityFloorASCII(positions: candidatePositions, candidate: cBytes, score: s) else {
                return
            }
            bestScore = s
            bestPositions = candidatePositions
        }

        consider(positions)

        if qCount > 1 {
            let lastPos = positions[qCount - 1]
            var tightened = [Int](repeating: 0, count: qCount)
            tightened[qCount - 1] = lastPos
            var searchEnd = lastPos - 1
            var valid = true
            var qi = qCount - 2
            while qi >= 0 {
                let qb = qBytes[qi]
                var found = false
                var idx = searchEnd
                while idx >= 0 {
                    if asciiBytesMatch(qb, asciiLower(cBytes[idx])) {
                        tightened[qi] = idx
                        searchEnd = idx - 1
                        found = true
                        break
                    }
                    idx -= 1
                }
                if !found {
                    valid = false
                    break
                }
                qi -= 1
            }
            if valid {
                consider(tightened)
            }
        }

        var segPositions = [Int]()
        segPositions.reserveCapacity(qCount)
        var start = 1
        while start <= cCount - qCount {
            let prev = cBytes[start - 1]
            // '/' = 47, ' ' = 32, '-' = 45, '_' = 95
            if prev == 47 || prev == 32 || prev == 45 || prev == 95 {
                segPositions.removeAll(keepingCapacity: true)
                var idx = start
                var ok = true
                for qi in 0..<qCount {
                    let qb = qBytes[qi]
                    var found = false
                    while idx < cCount {
                        if asciiBytesMatch(qb, asciiLower(cBytes[idx])) {
                            segPositions.append(idx)
                            idx += 1
                            found = true
                            break
                        }
                        idx += 1
                    }
                    if !found {
                        ok = false
                        break
                    }
                }
                if ok {
                    consider(segPositions)
                }
            }
            start += 1
        }

        guard let bestPositions else { return nil }
        return QuickOpenFuzzyMatch(score: bestScore, matchedIndices: bestPositions)
    }

    private static func scoreMatchASCII(positions: [Int], candidate: [UInt8]) -> Int {
        guard let first = positions.first, let last = positions.last else { return 0 }
        var score = 0
        var consecutive = 0

        for i in 0..<positions.count {
            let pos = positions[i]
            score += 10
            if i > 0 && pos == positions[i - 1] + 1 {
                consecutive += 1
                score += 16 + consecutive * 4
            } else {
                consecutive = 0
                if i > 0 {
                    let gap = pos - positions[i - 1] - 1
                    score -= min(gap * 2, 16)
                }
            }

            if pos == 0 {
                score += 24
            } else {
                let prev = candidate[pos - 1]
                if prev == 47 { // '/'
                    score += 28
                } else if prev == 45 || prev == 95 || prev == 32 || prev == 46 { // '-', '_', ' ', '.'
                    score += 18
                } else {
                    let cur = candidate[pos]
                    if (cur >= 65 && cur <= 90) && (prev >= 97 && prev <= 122) {
                        score += 14
                    }
                }
            }
        }

        let span = last - first + 1
        let extraSpan = max(0, span - positions.count)
        score -= extraSpan * 3
        score -= min(first, 20)
        score -= min(candidate.count / 4, 15)
        return score
    }

    private static func isSeparator(_ c: Character) -> Bool {
        c == "/" || c == "-" || c == "_" || c == " " || c == "."
    }

    private static func isWordBoundary(at pos: Int, in candidate: [Character]) -> Bool {
        if pos == 0 { return true }
        let prev = candidate[pos - 1]
        if isSeparator(prev) { return true }
        return candidate[pos].isUppercase && prev.isLowercase
    }

    private static func passesQualityFloorUnicode(positions: [Int], candidate: [Character], score: Int) -> Bool {
        let count = positions.count
        guard count >= 3 else { return true }
        let extraSpan = (positions[count - 1] - positions[0] + 1) - count
        guard extraSpan > 0 else { return true }
        guard score > 0 else { return false }

        for i in 1..<count {
            let prevPos = positions[i - 1]
            let pos = positions[i]
            guard pos > prevPos + 1 else { continue }
            if isSeparator(candidate[pos]) || isWordBoundary(at: pos, in: candidate) {
                continue
            }
            for scan in (prevPos + 1)..<pos where isSeparator(candidate[scan]) {
                return false
            }
        }
        return true
    }

    private static func matchUnicode(query rawQuery: String, candidate rawCandidate: String) -> QuickOpenFuzzyMatch? {
        let query = Array(rawQuery.lowercased())
        let candidate = Array(rawCandidate)
        let folded = Array(rawCandidate.lowercased())
        guard !query.isEmpty, !folded.isEmpty, query.count <= folded.count else { return nil }

        var positions: [Int] = []
        positions.reserveCapacity(query.count)

        var cIndex = 0
        for qChar in query {
            var found = false
            while cIndex < folded.count {
                if charactersMatch(qChar, folded[cIndex]) {
                    positions.append(cIndex)
                    cIndex += 1
                    found = true
                    break
                }
                cIndex += 1
            }
            if !found { return nil }
        }

        var bestPositions: [Int]?
        var bestScore = Int.min

        func consider(_ candidatePositions: [Int]) {
            let s = scoreMatch(positions: candidatePositions, candidate: candidate, folded: folded)
            guard s > bestScore, passesQualityFloorUnicode(positions: candidatePositions, candidate: candidate, score: s) else {
                return
            }
            bestScore = s
            bestPositions = candidatePositions
        }

        consider(positions)

        if positions.count > 1, let lastPos = positions.last {
            var tightened = Array(repeating: 0, count: query.count)
            tightened[query.count - 1] = lastPos
            var searchEnd = lastPos - 1
            var valid = true
            for qi in stride(from: query.count - 2, through: 0, by: -1) {
                var found = false
                var idx = searchEnd
                while idx >= 0 {
                    if charactersMatch(query[qi], folded[idx]) {
                        tightened[qi] = idx
                        searchEnd = idx - 1
                        found = true
                        break
                    }
                    idx -= 1
                }
                if !found {
                    valid = false
                    break
                }
            }
            if valid {
                consider(tightened)
            }
        }

        for start in candidate.indices where start > 0 {
            let prev = candidate[start - 1]
            guard prev == "/" || prev == " " || prev == "-" || prev == "_" else { continue }
            var segPositions: [Int] = []
            segPositions.reserveCapacity(query.count)
            var idx = start
            var ok = true
            for qChar in query {
                var found = false
                while idx < folded.count {
                    if charactersMatch(qChar, folded[idx]) {
                        segPositions.append(idx)
                        idx += 1
                        found = true
                        break
                    }
                    idx += 1
                }
                if !found {
                    ok = false
                    break
                }
            }
            if ok {
                consider(segPositions)
            }
        }

        guard let bestPositions else { return nil }
        return QuickOpenFuzzyMatch(score: bestScore, matchedIndices: bestPositions)
    }

    private static func charactersMatch(_ q: Character, _ c: Character) -> Bool {
        if q == c { return true }
        if (q == " " || q == "-") && (c == " " || c == "-" || c == "_") { return true }
        return false
    }

    private static func scoreMatch(positions: [Int], candidate: [Character], folded: [Character]) -> Int {
        guard let first = positions.first, let last = positions.last else { return 0 }
        var score = 0
        var consecutive = 0

        for (i, pos) in positions.enumerated() {
            score += 10
            if i > 0 && pos == positions[i - 1] + 1 {
                consecutive += 1
                score += 16 + consecutive * 4
            } else {
                consecutive = 0
                if i > 0 {
                    let gap = pos - positions[i - 1] - 1
                    score -= min(gap * 2, 16)
                }
            }

            if pos == 0 {
                score += 24
            } else {
                let prev = candidate[pos - 1]
                if prev == "/" {
                    score += 28
                } else if prev == "-" || prev == "_" || prev == " " || prev == "." {
                    score += 18
                } else if candidate[pos].isUppercase && prev.isLowercase {
                    score += 14
                }
            }
        }

        let span = last - first + 1
        let extraSpan = max(0, span - positions.count)
        score -= extraSpan * 3
        score -= min(first, 20)
        score -= min(folded.count / 4, 15)
        return score
    }
}
