import Foundation

struct OutlineHydratedPage: Equatable {
    let path: String
    let originalSource: String
    let strippedHeadingLine: String?
    let originalHeadingTitle: String?
    let strippedHeadingWasExplicitH1: Bool
    let hadBlankLineAfterHeading: Bool
    let hadTrailingNewline: Bool
    let originalLinkLabel: String
    let hadHydratedBody: Bool
}

struct OutlineSessionSnapshot: Equatable {
    let rootPath: String
    let initialBuffer: String
    let hydratedPages: [String: OutlineHydratedPage]
    let hydratedLinkTargets: [String: String]
    let originalSources: [String: String]

    func hydratedPath(forRawTarget rawTarget: String) -> String? {
        let key = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return hydratedLinkTargets[key]
    }
}

struct OutlineCommitPlan: Equatable {
    let writes: [String: String]
    let createdPaths: [String]
    let updatedPaths: [String]
    let rootChanged: Bool

    var isEmpty: Bool { writes.isEmpty }
}

enum PageOutlineEngine {
    static let defaultMaxDepth = 12

    private struct OutlineListItemMeta {
        let leadingIndent: String
        let markerPrefix: String
        let rawContent: String
        let displayLabel: String
        let linkTarget: String?
        let isExternalLink: Bool
    }

    private struct OutlineLine {
        let rawText: String
        let leadingCols: Int
        let isBlank: Bool
        let isInsideFence: Bool
        let listItem: OutlineListItemMeta?
    }

    private static let fenceRegex = try! NSRegularExpression(pattern: #"^[ \t]*(`{3,}|~{3,})"#)
    private static let checklistRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-+*][ \t]+\[[ xX]\](?:[ \t]+|$))(.*)$"#)
    private static let bulletRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-+*][ \t]+)(.*)$"#)
    private static let orderedRegex = try! NSRegularExpression(pattern: #"^([ \t]*)(\d+[.)][ \t]+)(.*)$"#)
    private static let h1HeadingRegex = try! NSRegularExpression(pattern: #"^[ \t]{0,3}#[ \t]+(.+?)[ \t]*#*[ \t]*$"#)

    // MARK: - Hydrate

    static func hydrate(
        rootPath rawRootPath: String,
        existingPaths: Set<String>,
        textForPath: (String) -> String,
        maxDepth: Int = defaultMaxDepth
    ) -> OutlineSessionSnapshot {
        let rootPath = WorkspacePath.normalize(rawRootPath) ?? rawRootPath
        let canonicalByLower = Dictionary(
            existingPaths.map { ($0.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let canonicalRoot = canonicalByLower[rootPath.lowercased()] ?? rootPath
        let rootSource = textForPath(canonicalRoot)
        let rootBody = NoteDocument(rootSource).body

        var visited: Set<String> = [canonicalRoot.lowercased()]
        var hydratedPages: [String: OutlineHydratedPage] = [:]
        var originalSources: [String: String] = [canonicalRoot: rootSource]
        var rawTargetCounts: [String: Set<String>] = [:]

        func expandLines(_ rawLines: [String], ownerPath: String, depth: Int) -> [String] {
            let parsed = tokenize(rawLines)
            var output: [String] = []

            for line in parsed {
                guard !line.isInsideFence,
                      let item = line.listItem,
                      let rawTarget = item.linkTarget,
                      !item.isExternalLink,
                      depth < maxDepth,
                      let resolved = WorkspacePath.resolveLink(rawTarget, from: ownerPath),
                      let canonicalChild = canonicalByLower[resolved.lowercased()],
                      !visited.contains(canonicalChild.lowercased()) else {
                    output.append(line.rawText)
                    continue
                }

                let childSource = textForPath(canonicalChild)
                let childDoc = NoteDocument(childSource)
                guard !childDoc.isContact else {
                    output.append(line.rawText)
                    continue
                }

                visited.insert(canonicalChild.lowercased())
                let rawKey = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                rawTargetCounts[rawKey, default: []].insert(canonicalChild)

                originalSources[canonicalChild] = childSource
                let childBody = childDoc.body
                let hadTrailingNewline = childBody.hasSuffix("\n")
                let childLinesRaw = splitLinesPreservingStructure(childBody)

                let stripped = stripLeadingTitle(from: childLinesRaw, matchingLabel: item.displayLabel)
                var bodyLines = stripped.remaining
                while bodyLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    bodyLines.removeLast()
                }
                let hadHydratedBody = bodyLines.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

                hydratedPages[canonicalChild.lowercased()] = OutlineHydratedPage(
                    path: canonicalChild,
                    originalSource: childSource,
                    strippedHeadingLine: stripped.headingLine,
                    originalHeadingTitle: stripped.headingTitle,
                    strippedHeadingWasExplicitH1: stripped.isExplicitH1,
                    hadBlankLineAfterHeading: stripped.hadBlankLineAfterHeading,
                    hadTrailingNewline: hadTrailingNewline,
                    originalLinkLabel: item.displayLabel,
                    hadHydratedBody: hadHydratedBody
                )

                output.append(line.rawText)
                if hadHydratedBody {
                    let expandedChild = expandLines(bodyLines, ownerPath: canonicalChild, depth: depth + 1)
                    let childPrefix = item.leadingIndent + "  "
                    for childLine in expandedChild {
                        if childLine.trimmingCharacters(in: .whitespaces).isEmpty {
                            output.append("")
                        } else {
                            output.append(childPrefix + childLine)
                        }
                    }
                }
            }

            return output
        }

        let rootHadTrailingNewline = rootBody.hasSuffix("\n")
        let expandedRootLines = expandLines(
            splitLinesPreservingStructure(rootBody),
            ownerPath: canonicalRoot,
            depth: 0
        )
        var initialBuffer = expandedRootLines.joined(separator: "\n")
        if rootHadTrailingNewline && !initialBuffer.isEmpty {
            initialBuffer += "\n"
        }

        var unambiguousTargets: [String: String] = [:]
        for (rawKey, targets) in rawTargetCounts where targets.count == 1 {
            if let only = targets.first {
                unambiguousTargets[rawKey] = only
            }
        }

        return OutlineSessionSnapshot(
            rootPath: canonicalRoot,
            initialBuffer: initialBuffer,
            hydratedPages: hydratedPages,
            hydratedLinkTargets: unambiguousTargets,
            originalSources: originalSources
        )
    }

    // MARK: - Plan Commit

    static func planCommit(
        buffer: String,
        snapshot: OutlineSessionSnapshot,
        existingPaths: Set<String>,
        textForPath: (String) -> String,
        creatorReference: String? = nil
    ) -> OutlineCommitPlan {
        let canonicalByLower = Dictionary(
            existingPaths.map { ($0.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var reservedPaths = Set(existingPaths.map { $0.lowercased() })
        var writes: [String: String] = [:]
        var createdPaths: [String] = []
        var updatedPaths: [String] = []
        var writtenCanonicalPaths: Set<String> = [snapshot.rootPath.lowercased()]

        let bufferHadTrailingNewline = buffer.hasSuffix("\n")

        func resolveExistingTarget(_ rawTarget: String, from ownerPath: String) -> String? {
            if let direct = WorkspacePath.resolveLink(rawTarget, from: ownerPath) {
                let lower = direct.lowercased()
                if let canonical = canonicalByLower[lower] {
                    return canonical
                }
                if let hydrated = snapshot.hydratedPages[lower] {
                    return hydrated.path
                }
                // Non-existent relative workspace link still resolves cleanly if not moved.
                if snapshot.hydratedPath(forRawTarget: rawTarget) == nil {
                    return direct
                }
            }
            return snapshot.hydratedPath(forRawTarget: rawTarget)
        }

        func formatLinkedItemLine(
            leadingIndent: String,
            markerPrefix: String,
            label: String,
            ownerPath: String,
            targetPath: String
        ) -> String {
            let relLink = WorkspacePath.relativeLink(from: ownerPath, to: targetPath)
            let escaped = label
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
            return "\(leadingIndent)\(markerPrefix)[\(escaped)](\(relLink))"
        }

        func buildExistingSource(
            targetPath: String,
            label: String,
            bodyLines: [String]
        ) -> (source: String, original: String) {
            let lower = targetPath.lowercased()
            let hydrated = snapshot.hydratedPages[lower]
            let originalSource = hydrated?.originalSource
                ?? snapshot.originalSources[targetPath]
                ?? textForPath(targetPath)
            let originalDoc = NoteDocument(originalSource)

            var trimmedBody = bodyLines
            while trimmedBody.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                trimmedBody.removeLast()
            }
            let bodyText = trimmedBody.joined(separator: "\n")

            let reconstructedBody: String
            if let hydrated {
                if let strippedHeading = hydrated.strippedHeadingLine {
                    let headingLine: String
                    if label != hydrated.originalLinkLabel {
                        headingLine = hydrated.strippedHeadingWasExplicitH1 ? "# \(label)" : label
                    } else {
                        headingLine = strippedHeading
                    }
                    if bodyText.isEmpty {
                        reconstructedBody = headingLine + (hydrated.hadTrailingNewline ? "\n" : "")
                    } else {
                        let sep = hydrated.hadBlankLineAfterHeading ? "\n\n" : "\n"
                        reconstructedBody = headingLine + sep + bodyText + (hydrated.hadTrailingNewline ? "\n" : "")
                    }
                } else {
                    reconstructedBody = bodyText + (hydrated.hadTrailingNewline && !bodyText.isEmpty ? "\n" : "")
                }
            } else {
                // Existing file that wasn't hydrated (e.g., previously linked but collapsed or created externally).
                let existingTrailing = originalDoc.body.hasSuffix("\n")
                let existingRawLines = splitLinesPreservingStructure(originalDoc.body)
                let stripped = stripLeadingTitle(from: existingRawLines, matchingLabel: label)
                let heading = stripped.headingLine ?? "# \(label)"
                if bodyText.isEmpty {
                    reconstructedBody = heading + (existingTrailing ? "\n" : "")
                } else {
                    reconstructedBody = heading + "\n\n" + bodyText + (existingTrailing ? "\n" : "")
                }
            }

            return (originalDoc.replacingBody(with: reconstructedBody), originalSource)
        }

        func buildNewSource(label: String, bodyLines: [String]) -> String {
            var trimmedBody = bodyLines
            while trimmedBody.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                trimmedBody.removeLast()
            }
            let bodyText = trimmedBody.joined(separator: "\n")
            let rawBody = bodyText.isEmpty ? "# \(label)\n" : "# \(label)\n\n\(bodyText)\n"
            if let creatorReference,
               let withCreator = try? NoteDocument(rawBody).settingPerson(.createdBy, reference: creatorReference) {
                return withCreator
            }
            return rawBody
        }

        func materialize(_ lines: [OutlineLine], ownerPath: String) -> [String] {
            var output: [String] = []
            var index = 0

            while index < lines.count {
                let line = lines[index]
                guard !line.isInsideFence, let item = line.listItem else {
                    output.append(line.rawText)
                    index += 1
                    continue
                }

                let childEnd = findChildSpanEnd(from: index, in: lines)
                let childSlice = Array(lines[(index + 1)..<childEnd])
                let hasChildren = childSlice.contains { !$0.isBlank }

                let resolvedExisting: String?
                if let rawTarget = item.linkTarget, !item.isExternalLink {
                    resolvedExisting = resolveExistingTarget(rawTarget, from: ownerPath)
                } else {
                    resolvedExisting = nil
                }

                // Case 1: Leaf list item (no indented descendants)
                if !hasChildren {
                    if let targetPath = resolvedExisting,
                       !NoteDocument(textForPath(targetPath)).isContact {
                        let lower = targetPath.lowercased()
                        if let hydrated = snapshot.hydratedPages[lower],
                           hydrated.hadHydratedBody,
                           !writtenCanonicalPaths.contains(lower) {
                            writtenCanonicalPaths.insert(lower)
                            let built = buildExistingSource(
                                targetPath: targetPath,
                                label: item.displayLabel,
                                bodyLines: []
                            )
                            if built.source != built.original {
                                writes[targetPath] = built.source
                                updatedPaths.append(targetPath)
                            }
                        }
                        // Preserve / recompute relative link in case the bullet moved across levels.
                        let rewritten = formatLinkedItemLine(
                            leadingIndent: item.leadingIndent,
                            markerPrefix: item.markerPrefix,
                            label: item.displayLabel,
                            ownerPath: ownerPath,
                            targetPath: targetPath
                        )
                        output.append(rewritten)
                    } else {
                        output.append(line.rawText)
                    }
                    index = childEnd
                    continue
                }

                // Case 2: Branch list item (has indented content or nested sub-lists)
                let trimmedLabel = item.displayLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                let plainTitle = NoteSummary.plainLine(from: Substring(trimmedLabel))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let isInvalidTarget = plainTitle.isEmpty
                    || item.isExternalLink
                    || (resolvedExisting.map { NoteDocument(textForPath($0)).isContact } ?? false)

                if isInvalidTarget {
                    output.append(line.rawText)
                    for child in childSlice {
                        output.append(child.rawText)
                    }
                    index = childEnd
                    continue
                }

                let targetPath: String
                let isExistingTarget: Bool
                if let existing = resolvedExisting,
                   !writtenCanonicalPaths.contains(existing.lowercased()) {
                    targetPath = existing
                    isExistingTarget = canonicalByLower[existing.lowercased()] != nil
                        || snapshot.hydratedPages[existing.lowercased()] != nil
                    reservedPaths.insert(existing.lowercased())
                } else {
                    let proposed = WorkspacePath.proposeChildPath(
                        for: plainTitle,
                        from: ownerPath,
                        existingPaths: reservedPaths
                    )
                    targetPath = proposed
                    isExistingTarget = false
                    reservedPaths.insert(proposed.lowercased())
                }

                writtenCanonicalPaths.insert(targetPath.lowercased())

                let minCols = childSlice.filter { !$0.isBlank }.map(\.leadingCols).min() ?? 2
                let deindentedRawLines = childSlice.map { child -> String in
                    child.isBlank ? "" : stripLeadingColumns(child.rawText, count: minCols)
                }
                let deindentedTokens = tokenize(deindentedRawLines)
                let childOutputLines = materialize(deindentedTokens, ownerPath: targetPath)

                if isExistingTarget {
                    let built = buildExistingSource(
                        targetPath: targetPath,
                        label: trimmedLabel,
                        bodyLines: childOutputLines
                    )
                    if built.source != built.original {
                        writes[targetPath] = built.source
                        updatedPaths.append(targetPath)
                    }
                } else {
                    let newSource = buildNewSource(label: trimmedLabel, bodyLines: childOutputLines)
                    writes[targetPath] = newSource
                    createdPaths.append(targetPath)
                }

                let rewrittenParentLine = formatLinkedItemLine(
                    leadingIndent: item.leadingIndent,
                    markerPrefix: item.markerPrefix,
                    label: trimmedLabel,
                    ownerPath: ownerPath,
                    targetPath: targetPath
                )
                output.append(rewrittenParentLine)
                index = childEnd
            }

            return output
        }

        let rootTokens = tokenize(splitLinesPreservingStructure(buffer))
        let finalRootLines = materialize(rootTokens, ownerPath: snapshot.rootPath)
        var finalRootBody = finalRootLines.joined(separator: "\n")
        if bufferHadTrailingNewline && !finalRootBody.isEmpty {
            finalRootBody += "\n"
        }

        let originalRootSource = snapshot.originalSources[snapshot.rootPath] ?? textForPath(snapshot.rootPath)
        let finalRootSource = NoteDocument(originalRootSource).replacingBody(with: finalRootBody)
        let rootChanged = finalRootSource != originalRootSource
        if rootChanged {
            writes[snapshot.rootPath] = finalRootSource
        }

        return OutlineCommitPlan(
            writes: writes,
            createdPaths: createdPaths,
            updatedPaths: updatedPaths,
            rootChanged: rootChanged
        )
    }

    // MARK: - Tokenization & Column Helpers

    private static func splitLinesPreservingStructure(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if normalized.hasSuffix("\n"), !lines.isEmpty {
            lines.removeLast()
        }
        return lines
    }

    private static func stripLeadingTitle(from lines: [String], matchingLabel: String) -> (
        headingLine: String?,
        headingTitle: String?,
        isExplicitH1: Bool,
        hadBlankLineAfterHeading: Bool,
        remaining: [String]
    ) {
        guard let firstNonBlankIndex = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return (nil, nil, false, false, lines)
        }
        let candidate = lines[firstNonBlankIndex]
        let ns = candidate as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        if let match = h1HeadingRegex.firstMatch(in: candidate, range: fullRange) {
            let title = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            var nextIndex = firstNonBlankIndex + 1
            var hadBlankAfter = false
            if nextIndex < lines.count && lines[nextIndex].trimmingCharacters(in: .whitespaces).isEmpty {
                hadBlankAfter = true
                nextIndex += 1
            }
            let remaining = nextIndex < lines.count ? Array(lines[nextIndex...]) : []
            return (candidate, title, true, hadBlankAfter, remaining)
        }

        // Also strip a matching implicit plain-text title line (Spiti+ notes without leading `# `).
        let trimmedCandidate = candidate.trimmingCharacters(in: .whitespaces)
        let trimmedLabel = matchingLabel.trimmingCharacters(in: .whitespaces)
        if !trimmedLabel.isEmpty,
           parseListItem(candidate) == nil,
           fenceRegex.firstMatch(in: candidate, range: fullRange) == nil,
           trimmedCandidate.caseInsensitiveCompare(trimmedLabel) == .orderedSame {
            var nextIndex = firstNonBlankIndex + 1
            var hadBlankAfter = false
            if nextIndex < lines.count && lines[nextIndex].trimmingCharacters(in: .whitespaces).isEmpty {
                hadBlankAfter = true
                nextIndex += 1
            }
            let remaining = nextIndex < lines.count ? Array(lines[nextIndex...]) : []
            return (candidate, trimmedCandidate, false, hadBlankAfter, remaining)
        }

        return (nil, nil, false, false, lines)
    }

    private static func tokenize(_ rawLines: [String]) -> [OutlineLine] {
        var result: [OutlineLine] = []
        var activeFenceChar: Character?
        var activeFenceLength = 0

        for raw in rawLines {
            let cols = leadingColumns(of: raw)
            let isBlank = raw.trimmingCharacters(in: .whitespaces).isEmpty
            let ns = raw as NSString
            let fullRange = NSRange(location: 0, length: ns.length)

            if let fenceChar = activeFenceChar {
                result.append(OutlineLine(
                    rawText: raw,
                    leadingCols: cols,
                    isBlank: isBlank,
                    isInsideFence: true,
                    listItem: nil
                ))
                if let match = fenceRegex.firstMatch(in: raw, range: fullRange) {
                    let marker = ns.substring(with: match.range(at: 1))
                    let trailing = ns.substring(from: NSMaxRange(match.range))
                    if marker.first == fenceChar && marker.count >= activeFenceLength
                        && trailing.trimmingCharacters(in: .whitespaces).isEmpty {
                        activeFenceChar = nil
                        activeFenceLength = 0
                    }
                }
                continue
            }

            if let match = fenceRegex.firstMatch(in: raw, range: fullRange) {
                let marker = ns.substring(with: match.range(at: 1))
                activeFenceChar = marker.first
                activeFenceLength = marker.count
                result.append(OutlineLine(
                    rawText: raw,
                    leadingCols: cols,
                    isBlank: isBlank,
                    isInsideFence: true,
                    listItem: nil
                ))
                continue
            }

            let listMeta = parseListItem(raw)
            result.append(OutlineLine(
                rawText: raw,
                leadingCols: cols,
                isBlank: isBlank,
                isInsideFence: false,
                listItem: listMeta
            ))
        }

        return result
    }

    private static func parseListItem(_ line: String) -> OutlineListItemMeta? {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)

        for regex in [checklistRegex, bulletRegex, orderedRegex] {
            if let match = regex.firstMatch(in: line, range: range) {
                let indent = ns.substring(with: match.range(at: 1))
                let prefix = ns.substring(with: match.range(at: 2))
                let content = ns.substring(with: match.range(at: 3))
                let parsed = MarkdownBlocks.parseItemLink(content)
                return OutlineListItemMeta(
                    leadingIndent: indent,
                    markerPrefix: prefix,
                    rawContent: content,
                    displayLabel: parsed.label,
                    linkTarget: parsed.target,
                    isExternalLink: parsed.isExternal
                )
            }
        }
        return nil
    }

    private static func findChildSpanEnd(from itemIndex: Int, in lines: [OutlineLine]) -> Int {
        let itemIndent = lines[itemIndex].leadingCols
        var cursor = itemIndex + 1
        var lastIncludedEnd = itemIndex + 1

        while cursor < lines.count {
            let line = lines[cursor]
            if line.isBlank {
                cursor += 1
                continue
            }
            if line.leadingCols > itemIndent {
                cursor += 1
                lastIncludedEnd = cursor
                continue
            }
            break
        }
        return lastIncludedEnd
    }

    static func leadingColumns(of line: String) -> Int {
        var cols = 0
        for ch in line {
            if ch == " " {
                cols += 1
            } else if ch == "\t" {
                cols += 2
            } else {
                break
            }
        }
        return cols
    }

    private static func stripLeadingColumns(_ line: String, count: Int) -> String {
        guard count > 0 else { return line }
        var remaining = count
        var idx = line.startIndex
        while idx < line.endIndex && remaining > 0 {
            let ch = line[idx]
            if ch == " " {
                remaining -= 1
                idx = line.index(after: idx)
            } else if ch == "\t" {
                if remaining >= 2 {
                    remaining -= 2
                    idx = line.index(after: idx)
                } else {
                    // Split a 2-column tab when stripping 1 column.
                    idx = line.index(after: idx)
                    return " " + String(line[idx...])
                }
            } else {
                break
            }
        }
        return String(line[idx...])
    }
}
