import Foundation
import Observation

/// Deep `@Observable` domain module owning workspace group identity, user profile
/// display metadata, and household roster state.
///
/// Extracted from `WorkspaceStore` so identity/roster changes only invalidate SwiftUI
/// views that actually read identity or roster properties.
@MainActor
@Observable
public final class WorkspaceIdentityStore {
    public init() {}
    public var displayName: String = ""
    public var avatarData: Data?
    public var roster: HouseholdRoster?
    public var groupID: UUID?
    public var groupName: String?

    public static func memberNames(for roster: HouseholdRoster?) -> [UUID: String] {
        Dictionary(
            (roster?.members ?? []).map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
    }
}
