import Darwin
import Foundation
import SpitiDesignSystem
import UIKit
import SpitiCore

public struct DeviceIdentity: Codable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public let deviceID: UUID
    public var deviceName: String
    public var deviceClass: String

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        deviceID: UUID = UUID(),
        deviceName: String = DeviceIdentity.defaultDeviceName(),
        deviceClass: String = DeviceIdentity.defaultDeviceClass()
    ) {
        self.schemaVersion = schemaVersion
        self.deviceID = deviceID
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.deviceName = trimmed.isEmpty ? Self.defaultDeviceName() : trimmed
        self.deviceClass = deviceClass
    }

    public static func defaultDeviceClass() -> String {
        if DevicePlatform.isMac {
            return "mac"
        }
        if UIDevice.current.userInterfaceIdiom == .pad {
            return "ipad"
        }
        return "iphone"
    }

    public static func defaultDeviceName() -> String {
        #if targetEnvironment(macCatalyst)
        // Use POSIX gethostname() rather than ProcessInfo.hostName, which calls
        // NSHost and can block the main thread on reverse mDNS resolution at launch.
        var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        let rawHost = gethostname(&buffer, buffer.count - 1) == 0 ? String(cString: buffer) : ""
        let host = rawHost
            .replacingOccurrences(of: ".local", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !host.isEmpty && host.utf8.count <= NotesInvite.maxNameUTF8Bytes {
            return host
        }
        return "Mac"
        #else
        let raw = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty && raw.utf8.count <= NotesInvite.maxNameUTF8Bytes {
            return raw
        }
        return DevicePlatform.deviceName
        #endif
    }

    public static func systemImageName(for deviceClass: String?) -> String {
        switch deviceClass?.lowercased() {
        case "mac":
            return "laptopcomputer"
        case "ipad", "android-tablet":
            return "ipad"
        case "iphone", "android":
            return "iphone"
        default:
            return "desktopcomputer"
        }
    }
}

public struct DeviceIdentityStore {
    public let url: URL

    public init(storageDirectory: URL) {
        self.url = storageDirectory.appendingPathComponent("device-identity.json")
    }

    public init(url: URL) {
        self.url = url
    }

    public func loadOrCreate() -> DeviceIdentity {
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(DeviceIdentity.self, from: data) {
            return decoded
        }
        let created = DeviceIdentity()
        try? save(created)
        return created
    }

    public func save(_ identity: DeviceIdentity) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(identity)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }
}
