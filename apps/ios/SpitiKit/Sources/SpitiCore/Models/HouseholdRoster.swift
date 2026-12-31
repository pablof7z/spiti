import Foundation
import NotesPeer

public struct HouseholdMember: Codable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
    public let detail: String?
    public let active: Bool
    public let hidden: Bool
    public let avatarData: Data?
    public let endpoints: [String]

    public init(
        id: UUID,
        name: String,
        detail: String?,
        active: Bool,
        hidden: Bool = false,
        avatarData: Data? = nil,
        endpoints: [String] = []
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.active = active
        self.hidden = hidden
        self.avatarData = avatarData
        self.endpoints = endpoints
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.detail = try container.decodeIfPresent(String.self, forKey: .detail)
        self.active = try container.decode(Bool.self, forKey: .active)
        self.hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        self.avatarData = try container.decodeIfPresent(Data.self, forKey: .avatarData)
        self.endpoints = try container.decodeIfPresent([String].self, forKey: .endpoints) ?? []
    }

    public var reference: String { reference(named: name) }

    public func reference(in roster: HouseholdRoster) -> String {
        reference(named: choiceLabel(in: roster))
    }

    public static func memberDestination(for id: UUID) -> String {
        "household-member:\(id.uuidString.lowercased())"
    }

    private func reference(named name: String) -> String {
        let label = name
            .replacingOccurrences(of: "[", with: "［")
            .replacingOccurrences(of: "]", with: "］")
            .components(separatedBy: .newlines)
            .joined(separator: " ")
        return "[@\(label)](\(Self.memberDestination(for: id)))"
    }

    public func choiceLabel(in roster: HouseholdRoster) -> String {
        let matching = roster.members.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard matching.count > 1 else { return name }
        if let detail, !detail.isEmpty, matching.filter({ $0.detail == detail }).count == 1 {
            return "\(name) (\(detail))"
        }
        let suffix = id.uuidString.suffix(8)
        let label = matching.filter { $0.id.uuidString.hasSuffix(suffix) }.count == 1
            ? String(suffix) : id.uuidString
        return "\(name) (\(label))"
    }

    public static func id(for reference: String) -> UUID? {
        if case .entityMember(let memberID, _) = PropertySchema.parseValue(reference, as: .entityMember) {
            return memberID
        }
        return nil
    }

    public static func fallbackName(for reference: String) -> String {
        if case .entityMember(_, let label) = PropertySchema.parseValue(reference, as: .entityMember),
           let label, !label.isEmpty {
            return label
        }
        return reference
    }
}

public struct HouseholdRoster: Codable, Equatable {
    public let currentMemberID: UUID?
    public let members: [HouseholdMember]

    public var choices: [HouseholdMember] {
        members.filter { $0.active && !$0.hidden }.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
        }
    }

    public var memberPropertyChoices: [MemberPropertyChoice] {
        choices.map { MemberPropertyChoice(name: $0.name, label: $0.choiceLabel(in: self), reference: $0.reference(in: self)) }
    }

    public var allActiveMembers: [HouseholdMember] {
        members.filter(\.active).sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
        }
    }

    public var currentMember: HouseholdMember? {
        members.first { $0.id == currentMemberID && $0.active }
    }

    public func member(for reference: String) -> HouseholdMember? {
        guard let id = HouseholdMember.id(for: reference) else { return nil }
        return members.first { $0.id == id }
    }

    public func member(id: UUID) -> HouseholdMember? {
        members.first { $0.id == id }
    }

    public func member(forEndpoint endpoint: String) -> HouseholdMember? {
        members.first { $0.endpoints.contains(endpoint) }
    }

    public func avatarData(forAuthorID authorID: UUID?, isLocalDevice: Bool, localAvatarData: Data?) -> Data? {
        if let authorID {
            if authorID == currentMemberID {
                return localAvatarData ?? currentMember?.avatarData
            }
            return member(id: authorID)?.avatarData
        }
        if isLocalDevice {
            return localAvatarData ?? currentMember?.avatarData
        }
        return nil
    }

    public func avatarData(forPeerEndpoint endpoint: String, fallbackName: String) -> Data? {
        if let byEndpoint = member(forEndpoint: endpoint) {
            return byEndpoint.avatarData
        }
        let matching = choices.filter {
            $0.name.caseInsensitiveCompare(fallbackName) == .orderedSame
        }
        if matching.count == 1 {
            return matching[0].avatarData
        }
        return nil
    }

    /// Filters out any presence originating from hidden/revoked transport peers or from
    /// the current user's own other linked devices (for Member presentities), collapses
    /// multiple simultaneous devices of any other member to at most one entry, and scopes
    /// delegated External presentities by `(endpoint, system, id)` without hiding valid
    /// daemons linked to the current user.
    public func deduplicatedPresence(_ rawPeers: [PeerPresence]) -> [PeerPresence] {
        var bestByKey: [String: PeerPresence] = [:]
        var keyOrder: [String] = []

        for peer in rawPeers {
            let resolved = member(forEndpoint: peer.endpoint)
            if resolved?.hidden == true {
                continue
            }
            let key: String
            let displayName: String
            switch peer.presentity {
            case .member:
                if let currentMemberID, resolved?.id == currentMemberID {
                    continue
                }
                key = resolved?.id.uuidString ?? "endpoint:\(peer.endpoint)"
                displayName = resolved?.name ?? peer.name
            case .external(let system, let id, let name):
                key = "ext:\(peer.endpoint):\(system):\(id)"
                displayName = name
            }
            let normalized = PeerPresence(
                endpoint: key,
                presentity: peer.presentity,
                name: displayName,
                editing: peer.editing,
                activity: peer.activity,
                selectionStart: peer.selectionStart,
                selectionEnd: peer.selectionEnd, editTargets: peer.editTargets
            )
            if let existing = bestByKey[key] {
                let prefersNew =
                    (normalized.editing && !existing.editing)
                    || (normalized.editing == existing.editing
                        && normalized.selectionStart != nil
                        && existing.selectionStart == nil)
                if prefersNew {
                    bestByKey[key] = normalized
                }
            } else {
                bestByKey[key] = normalized
                keyOrder.append(key)
            }
        }
        return keyOrder.compactMap { bestByKey[$0] }
    }

    public func filteredGroupPresence(
        _ rawNotes: [PeerNotePresence]
    ) -> (infoByPath: [String: NotePresenceInfo], activeByPath: [String: [PeerPresence]]) {
        var infoByPath: [String: NotePresenceInfo] = [:]
        var activeByPath: [String: [PeerPresence]] = [:]
        for note in rawNotes {
            let active = deduplicatedPresence(note.active)
            let lastResolved = member(forEndpoint: note.lastEndpoint)
            let lastAllowed: Bool = {
                if lastResolved?.hidden == true {
                    return false
                }
                switch note.lastPresentity {
                case .member:
                    if let currentMemberID, lastResolved?.id == currentMemberID {
                        return false
                    }
                    return true
                case .external:
                    return true
                }
            }()
            guard !active.isEmpty || (lastAllowed && note.lastSeenMs > 0) else {
                continue
            }
            if !active.isEmpty {
                activeByPath[note.path] = active
            }
            let lastSeenDate = Date(timeIntervalSince1970: Double(note.lastSeenMs) / 1000.0)
            infoByPath[note.path] = NotePresenceInfo(
                activeCount: active.count,
                lastSeenAt: lastSeenDate
            )
        }
        return (infoByPath, activeByPath)
    }

    public init(
        currentMemberID: UUID?,
        members: [HouseholdMember]
    ) {
        self.currentMemberID = currentMemberID
        self.members = members
    }
}
