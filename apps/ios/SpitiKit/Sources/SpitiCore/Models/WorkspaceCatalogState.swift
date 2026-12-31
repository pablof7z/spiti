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
public final class WorkspaceCatalogState {
    public init() {}
    public var paths: [String] = []
    public var draftPaths: Set<String> = []
    public private(set) var uiRevisionTick: Int = 0
    @ObservationIgnored private var silentRevisionTick: Int = 0
    public var sidebarRevisionTick: Int = 0
    public var todosRevisionTick: Int = 0
    public var viewsDefinitionRevisionTick: Int = 0
    public var linkMetadataTick: Int = 0
    public var directoryTopologyRevision: Int = 0
    public var pinnedViewSummariesTick: Int = 0
    public var assetRevisionTick: Int = 0
    public var recentSearches: [RecentSearchEntry] = []
    public var unseenPaths: Set<String> = []
    public var folderUnavailable: Bool = false
    public var propertyRegistry: PropertyRegistry = .empty

    public var revisionTick: Int {
        uiRevisionTick + silentRevisionTick
    }

    public func bumpRevisionTick(notifyUI: Bool = true) {
        if notifyUI {
            uiRevisionTick += 1
        } else {
            silentRevisionTick += 1
        }
    }
}
