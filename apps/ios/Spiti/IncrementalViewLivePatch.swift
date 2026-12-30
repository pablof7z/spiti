import Foundation
import NotesPeer

extension ViewEvaluator {
    /// Incrementally patches a `.notes` or `.contacts` `ViewEvaluationResult` for a `LivePropertyDelta`
    /// by re-evaluating only the changed storage paths instead of scanning the full workspace.
    /// Returns `nil` when full re-evaluation is required (e.g. `.todos`/`.calendar`/`.kanban`,
    /// active search text, or todo-unioned filters).
    static func patchEvaluation(
        _ previous: ViewEvaluationResult,
        view: WorkspaceView,
        delta: LivePropertyDelta,
        extraSearchText: String = "",
        livePropertiesByPath: [String: [String: PropertyObservation]]? = nil,
        context: Context
    ) -> ViewEvaluationResult? {
        guard previous.executionError == nil,
              extraSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              view.viewAs == .notes || view.viewAs == .contacts,
              !delta.isEmpty else {
            return nil
        }

        var touchedLowerPaths = Set(delta.changedKeysByPath.keys)
        touchedLowerPaths.formUnion(delta.presenceInfoChangedPaths)
        guard !touchedLowerPaths.isEmpty else { return previous }

        let searchIndex = context.index.searchIndex
        let entries = context.index.entries
        let excludedHostLower = context.excludingHostPath?.lowercased()

        var nextEntries = previous.entries
        var nextMatchingPaths = previous.matchingNotePaths
        var membershipChanged = false
        var matchedTouched = false

        for lowerPath in touchedLowerPaths {
            if excludedHostLower == lowerPath { continue }
            guard let docID = searchIndex.entryIDByLowerPath[lowerPath] else {
                if nextMatchingPaths.remove(lowerPath) != nil {
                    nextEntries.removeAll { $0.path.lowercased() == lowerPath }
                    membershipChanged = true
                }
                continue
            }

            let entry = entries[Int(docID)]
            let singleContext = Context(
                index: context.index,
                textForPath: context.textForPath,
                currentMemberID: context.currentMemberID,
                roster: context.roster,
                currentMemberNames: context.currentMemberNames,
                unseenPaths: context.unseenPaths,
                presenceByPath: context.presenceByPath,
                propertyRegistry: context.propertyRegistry,
                now: context.now,
                includeHidden: context.includeHidden,
                isScopeHidden: context.isScopeHidden,
                livePropertiesByPath: livePropertiesByPath,
                unavailablePropertyKeys: context.unavailablePropertyKeys,
                candidatePath: entry.path,
                excludingHostPath: context.excludingHostPath,
                includeViewNotes: context.includeViewNotes
            )
            let singleResult = evaluate(view: view, context: singleContext)
            let nowMatches = !singleResult.entries.isEmpty
            let wasMatched = nextMatchingPaths.contains(lowerPath)

            if nowMatches {
                matchedTouched = true
                if !wasMatched {
                    nextMatchingPaths.insert(lowerPath)
                    nextEntries.append(entry)
                    membershipChanged = true
                }
            } else if wasMatched {
                nextMatchingPaths.remove(lowerPath)
                nextEntries.removeAll { $0.path.lowercased() == lowerPath }
                membershipChanged = true
            }
        }

        let sortDependsOnDelta = delta.intersects(ViewLiveDependency.forSort(view.sort))
        if membershipChanged || (matchedTouched && sortDependsOnDelta) {
            nextEntries = sortEntries(
                nextEntries,
                by: view.sort,
                sortContext: context.itemSortContext
            )
        }

        let hasUnread = !nextMatchingPaths.isDisjoint(with: context.unseenPaths)
        return ViewEvaluationResult(
            entries: nextEntries,
            todoGroups: [],
            calendarItems: [],
            matchingNotePaths: nextMatchingPaths,
            matchingCount: nextEntries.count,
            hasUnread: hasUnread
        )
    }

    private static func containsNegatedRuleForLivePatch(_ group: FilterGroup) -> Bool {
        group.children.contains { node in
            switch node {
            case .rule(let rule):
                switch rule.op {
                case .notEquals, .notInList, .isEmpty: return true
                default: return false
                }
            case .group(let sub):
                return containsNegatedRuleForLivePatch(sub)
            }
        }
    }
}

extension WorkspaceStore {
    func patchOrEvaluateView(
        previous: ViewEvaluationResult?,
        view: WorkspaceView,
        delta: LivePropertyDelta?,
        extraSearchText: String = "",
        excludingHostPath: String? = nil,
        now: Date = Date()
    ) -> ViewEvaluationResult {
        if let previous, let delta, !delta.isEmpty {
            let liveProps = liveQueryPropertiesByPath
            let context = ViewEvaluator.Context(
                index: index,
                textForPath: { self.text(for: $0) },
                currentMemberID: roster?.currentMember?.id,
                roster: roster,
                currentMemberNames: currentMemberMatchNames,
                unseenPaths: unseenPaths,
                presenceByPath: presenceByPath,
                propertyRegistry: propertyRegistry,
                now: now,
                includeHidden: showHiddenPaths,
                isScopeHidden: { self.isHidden(scopePath: $0) },
                livePropertiesByPath: liveProps,
                unavailablePropertyKeys: unavailablePropertyKeys,
                excludingHostPath: excludingHostPath
            )
            if let patched = ViewEvaluator.patchEvaluation(
                previous,
                view: view,
                delta: delta,
                extraSearchText: extraSearchText,
                livePropertiesByPath: liveProps,
                context: context
            ) {
                return patched
            }
        }
        return evaluateView(
            view,
            extraSearchText: extraSearchText,
            excludingHostPath: excludingHostPath,
            now: now
        )
    }
}
