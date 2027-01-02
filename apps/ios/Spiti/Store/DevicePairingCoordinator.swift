import Foundation
import SpitiPlatform
import SpitiDesignSystem
import NotesPeer
import SpitiCore

struct LinkedDeviceSummary: Identifiable, Equatable {
    enum Key: Hashable {
        case deviceID(UUID)
        case legacyEndpoint(String)
    }

    let key: Key
    let displayName: String
    let deviceClass: String?
    let isCurrentDevice: Bool
    let groupIDs: [UUID]
    let endpointsByGroup: [UUID: [String]]

    var id: Key { key }

    var groupCountLabel: String {
        groupIDs.count == 1 ? "1 group" : "\(groupIDs.count) groups"
    }
}

enum DeviceAggregation {
    struct GroupDevicesInput {
        let groupID: UUID
        let devices: [PeerDevice]
    }

    static func aggregate(
        groups: [GroupDevicesInput],
        localIdentity: DeviceIdentity
    ) -> [LinkedDeviceSummary] {
        struct Accumulator {
            var displayName: String?
            var deviceClass: String?
            var isCurrentDevice: Bool = false
            var groupIDs: [UUID] = []
            var endpointsByGroup: [UUID: [String]] = [:]
        }

        var map: [LinkedDeviceSummary.Key: Accumulator] = [:]

        for group in groups {
            for device in group.devices {
                let key: LinkedDeviceSummary.Key
                if let rawID = device.deviceId, let parsed = UUID(uuidString: rawID) {
                    key = .deviceID(parsed)
                } else {
                    key = .legacyEndpoint(device.endpoint)
                }
                var acc = map[key] ?? Accumulator()
                if acc.displayName == nil,
                   let name = device.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty {
                    acc.displayName = name
                }
                if acc.deviceClass == nil,
                   let cls = device.deviceClass?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !cls.isEmpty {
                    acc.deviceClass = cls
                }
                if device.isCurrentEndpoint || key == .deviceID(localIdentity.deviceID) {
                    acc.isCurrentDevice = true
                }
                if !acc.groupIDs.contains(group.groupID) {
                    acc.groupIDs.append(group.groupID)
                }
                var eps = acc.endpointsByGroup[group.groupID] ?? []
                if !eps.contains(device.endpoint) {
                    eps.append(device.endpoint)
                }
                acc.endpointsByGroup[group.groupID] = eps
                map[key] = acc
            }
        }

        return map.map { key, acc in
            let fallbackName: String
            if acc.isCurrentDevice {
                fallbackName = localIdentity.deviceName
            } else {
                fallbackName = "Linked Device"
            }
            return LinkedDeviceSummary(
                key: key,
                displayName: acc.displayName ?? fallbackName,
                deviceClass: acc.deviceClass ?? (acc.isCurrentDevice ? localIdentity.deviceClass : nil),
                isCurrentDevice: acc.isCurrentDevice,
                groupIDs: acc.groupIDs,
                endpointsByGroup: acc.endpointsByGroup
            )
        }
        .sorted { lhs, rhs in
            if lhs.isCurrentDevice != rhs.isCurrentDevice {
                return lhs.isCurrentDevice
            }
            let nameOrder = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return String(describing: lhs.key) < String(describing: rhs.key)
        }
    }
}

@MainActor
final class DevicePairingCoordinator {
    let storageDirectory: URL
    let identityStore: DeviceIdentityStore
    let localIdentity: DeviceIdentity

    init(storageDirectory: URL) {
        self.storageDirectory = storageDirectory
        let store = DeviceIdentityStore(storageDirectory: storageDirectory)
        self.identityStore = store
        self.localIdentity = store.loadOrCreate()
    }

    func statePath(for location: WorkspaceLocation) -> String {
        location.directory(in: storageDirectory)
            .appendingPathComponent("workspace.sqlite")
            .path
    }

    func loadLinkedDevices(
        activeSync: WorkspaceSyncCoordinator?,
        activeLocation: WorkspaceLocation?,
        joinedGroups: [JoinedGroupEntry]
    ) async -> [LinkedDeviceSummary] {
        var activeInputs: [DeviceAggregation.GroupDevicesInput] = []
        var inactiveQueries: [(groupID: UUID, path: String)] = []

        for entry in joinedGroups {
            guard let groupID = entry.groupID else { continue }
            if let activeSync, entry.location == activeLocation {
                if let devices = try? activeSync.store.notes.linkedDevices() {
                    activeInputs.append(.init(groupID: groupID, devices: devices))
                }
            } else {
                inactiveQueries.append((groupID, statePath(for: entry.location)))
            }
        }

        let inactiveInputs: [DeviceAggregation.GroupDevicesInput]
        if inactiveQueries.isEmpty {
            inactiveInputs = []
        } else {
            inactiveInputs = await Task.detached(priority: .userInitiated) {
                var loaded: [DeviceAggregation.GroupDevicesInput] = []
                for query in inactiveQueries {
                    if let devices = try? linkedDevicesAtStatePath(statePath: query.path) {
                        loaded.append(.init(groupID: query.groupID, devices: devices))
                    }
                }
                return loaded
            }.value
        }

        var inputs = activeInputs + inactiveInputs

        if inputs.isEmpty, let activeSync, let groupID = activeSync.store.groupID,
           let devices = try? activeSync.store.notes.linkedDevices() {
            inputs.append(.init(groupID: groupID, devices: devices))
        }

        return DeviceAggregation.aggregate(groups: inputs, localIdentity: localIdentity)
    }

    func removeDevice(
        _ summary: LinkedDeviceSummary,
        activeSync: WorkspaceSyncCoordinator?,
        activeLocation: WorkspaceLocation?,
        joinedGroups: [JoinedGroupEntry]
    ) async throws {
        guard !summary.isCurrentDevice else {
            throw WorkspaceError.Save
        }
        let targetDeviceID: String?
        let targetEndpoint: String?
        switch summary.key {
        case .deviceID(let uuid):
            targetDeviceID = uuid.uuidString.lowercased()
            targetEndpoint = nil
        case .legacyEndpoint(let ep):
            targetDeviceID = nil
            targetEndpoint = ep
        }

        var inactivePaths: [String] = []
        for entry in joinedGroups {
            guard let groupID = entry.groupID, summary.groupIDs.contains(groupID) else { continue }
            if let activeSync, entry.location == activeLocation {
                _ = try activeSync.store.notes.removeDevice(
                    deviceId: targetDeviceID,
                    endpoint: targetEndpoint
                )
                try? activeSync.store.reload()
                activeSync.store.notes.nudgeSync()
            } else {
                inactivePaths.append(statePath(for: entry.location))
            }
        }

        if !inactivePaths.isEmpty {
            try await Task.detached(priority: .userInitiated) {
                for path in inactivePaths {
                    _ = try removeDeviceAtStatePath(
                        statePath: path,
                        deviceId: targetDeviceID,
                        endpoint: targetEndpoint
                    )
                }
            }.value
        }
    }

    func startPairingHost(
        activeSync: WorkspaceSyncCoordinator?,
        activeLocation: WorkspaceLocation?,
        joinedGroups: [JoinedGroupEntry],
        displayName: String,
        avatarData: Data?,
        localFixture: Bool
    ) async throws -> DevicePairingHost {
        let inactivePaths = joinedGroups
            .filter { $0.location != activeLocation && $0.isSynced }
            .map { statePath(for: $0.location) }
        return try await DevicePairingHost.start(
            activeGroup: activeSync?.isLinked == true ? activeSync?.store.notes : nil,
            inactiveStatePaths: inactivePaths,
            displayName: displayName,
            avatar: avatarData,
            localFixture: localFixture
        )
    }

    func pairWithHost(
        link: DevicePairingLink,
        existingGroupIDs: [UUID],
        localFixture: Bool
    ) async throws -> PairingTransferResult {
        try await pairWithDevice(
            token: link.token,
            deviceId: localIdentity.deviceID.uuidString.lowercased(),
            deviceName: localIdentity.deviceName,
            deviceClass: localIdentity.deviceClass,
            existingGroupIds: existingGroupIDs.map { $0.uuidString.lowercased() },
            localFixture: localFixture
        )
    }
}
