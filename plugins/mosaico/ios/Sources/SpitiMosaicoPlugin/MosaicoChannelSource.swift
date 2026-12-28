import Foundation

/// Pure channel source identifier so `MosaicoChannelView` works identically whether opened
/// from a sidebar mount (`logicalPath`) or directly from a `mosaico://` URI pane without a mount.
public enum MosaicoChannelSource: Equatable, Hashable, Sendable {
    case mounted(logicalPath: String)
    case direct(channel: String, relay: String? = nil)

    public var identityKey: String {
        switch self {
        case .mounted(let path): return "mounted:\(path)"
        case .direct(let channel, let relay):
            return "direct:\(relay ?? ""):\(channel)"
        }
    }
}
