import Foundation
import Observation

/// Deep `@Observable` domain module owning workspace group identity, user profile
/// display metadata, and household roster state.
///
/// Extracted from `WorkspaceStore` so identity/roster changes only invalidate SwiftUI
/// views that actually read identity or roster properties.
@MainActor
@Observable
final class WorkspaceIdentityStore {
    var displayName: String = ""
    var avatarData: Data?
    var roster: HouseholdRoster?
    var groupID: UUID?
    var groupName: String?

    static func memberNames(for roster: HouseholdRoster?) -> [UUID: String] {
        Dictionary(
            (roster?.members ?? []).map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
    }
}
