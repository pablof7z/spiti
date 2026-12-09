import Foundation

struct HouseholdMember: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let detail: String?
    let active: Bool
    let avatarData: Data?
    let endpoints: [String]

    init(
        id: UUID,
        name: String,
        detail: String?,
        active: Bool,
        avatarData: Data? = nil,
        endpoints: [String] = []
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.active = active
        self.avatarData = avatarData
        self.endpoints = endpoints
    }

    var reference: String { reference(named: name) }

    func reference(in roster: HouseholdRoster) -> String {
        reference(named: choiceLabel(in: roster))
    }

    private func reference(named name: String) -> String {
        let label = name
            .replacingOccurrences(of: "[", with: "［")
            .replacingOccurrences(of: "]", with: "］")
            .components(separatedBy: .newlines)
            .joined(separator: " ")
        return "[@\(label)](household-member:\(id.uuidString.lowercased()))"
    }

    func choiceLabel(in roster: HouseholdRoster) -> String {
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

    static func id(for reference: String) -> UUID? {
        guard reference.hasPrefix("[@"), reference.hasSuffix(")"),
              let separator = reference.range(of: "](household-member:", options: .backwards) else { return nil }
        return UUID(uuidString: String(reference[separator.upperBound..<reference.index(before: reference.endIndex)]))
    }

    static func fallbackName(for reference: String) -> String {
        guard id(for: reference) != nil,
              let separator = reference.range(of: "](household-member:", options: .backwards) else { return reference }
        return String(reference[reference.index(reference.startIndex, offsetBy: 2)..<separator.lowerBound])
    }
}

struct HouseholdRoster: Codable, Equatable {
    let currentMemberID: UUID?
    let members: [HouseholdMember]

    var choices: [HouseholdMember] {
        members.filter(\.active).sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
        }
    }

    var currentMember: HouseholdMember? {
        members.first { $0.id == currentMemberID && $0.active }
    }

    func member(for reference: String) -> HouseholdMember? {
        guard let id = HouseholdMember.id(for: reference) else { return nil }
        return members.first { $0.id == id }
    }

    func member(id: UUID) -> HouseholdMember? {
        members.first { $0.id == id }
    }

    func member(forEndpoint endpoint: String) -> HouseholdMember? {
        members.first { $0.endpoints.contains(endpoint) }
    }

    func avatarData(forAuthorID authorID: UUID?, isLocalDevice: Bool, localAvatarData: Data?) -> Data? {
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

    func avatarData(forPeerEndpoint endpoint: String, fallbackName: String) -> Data? {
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
}
