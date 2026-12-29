import Foundation
import Observation

/// Deep `@Observable` domain module owning workspace note-catalog state,
/// content/asset revision ticks, unseen-change tracking, recent searches,
/// folder availability, and the workspace property registry.
///
/// Separates UI-notifying revision ticks (`uiRevisionTick`) from silent
/// plain-prose typing ticks (`silentRevisionTick`) so typing in an active
/// editor never invalidates SwiftUI views observing `revisionTick`.
@MainActor
@Observable
final class WorkspaceCatalogState {
    var paths: [String] = []
    var draftPaths: Set<String> = []
    private(set) var uiRevisionTick: Int = 0
    @ObservationIgnored private var silentRevisionTick: Int = 0
    var sidebarRevisionTick: Int = 0
    var todosRevisionTick: Int = 0
    var viewsDefinitionRevisionTick: Int = 0
    var linkMetadataTick: Int = 0
    var directoryTopologyRevision: Int = 0
    var pinnedViewSummariesTick: Int = 0
    var assetRevisionTick: Int = 0
    var recentSearches: [RecentSearchEntry] = []
    var unseenPaths: Set<String> = []
    var folderUnavailable: Bool = false
    var propertyRegistry: PropertyRegistry = .empty

    var revisionTick: Int {
        uiRevisionTick + silentRevisionTick
    }

    func bumpRevisionTick(notifyUI: Bool = true) {
        if notifyUI {
            uiRevisionTick += 1
        } else {
            silentRevisionTick += 1
        }
    }
}
