import Foundation
import SpitiExtensionPoints

/// Ephemeral scene-local handle referencing an open pane (`pane:<uuid>`) or tab (`tab:<uuid>`).
enum LiveTargetHandle: Equatable, Hashable, Sendable {
    case pane(UUID)
    case tab(UUID)

    static let panePrefix = "pane:"
    static let tabPrefix = "tab:"

    init?(_ raw: String?) {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        let lowered = value.lowercased()
        if lowered.hasPrefix(Self.panePrefix) {
            guard let uuid = UUID(uuidString: String(value.dropFirst(Self.panePrefix.count))) else {
                return nil
            }
            self = .pane(uuid)
        } else if lowered.hasPrefix(Self.tabPrefix) {
            guard let uuid = UUID(uuidString: String(value.dropFirst(Self.tabPrefix.count))) else {
                return nil
            }
            self = .tab(uuid)
        } else {
            return nil
        }
    }

    var wireValue: String {
        switch self {
        case .pane(let id): return "\(Self.panePrefix)\(id.uuidString.lowercased())"
        case .tab(let id): return "\(Self.tabPrefix)\(id.uuidString.lowercased())"
        }
    }

    var staleLabel: String {
        switch self {
        case .pane: return "Pane"
        case .tab: return "Tab"
        }
    }
}

/// Destination accepted by `workspace.open-uri`'s `disposition` (`Target`) parameter:
/// either a portable `Disposition` or a scene-local live pane/tab handle.
enum OpenURITarget: Equatable, Hashable, Sendable {
    case disposition(Disposition)
    case liveHandle(LiveTargetHandle)

    init?(_ raw: String?) {
        if let disp = Disposition(wireValue: raw) {
            self = .disposition(disp)
        } else if let handle = LiveTargetHandle(raw) {
            self = .liveHandle(handle)
        } else {
            return nil
        }
    }

    var disposition: Disposition? {
        if case .disposition(let disp) = self { return disp }
        return nil
    }

    var liveHandle: LiveTargetHandle? {
        if case .liveHandle(let handle) = self { return handle }
        return nil
    }
}
