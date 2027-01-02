import SpitiExtensionPoints
import Foundation
import Observation
import SpitiCore

/// Canonical parameter IDs for the built-in `workspace.new-note` parameterized command.
enum NewNoteCommandArgs {
    static let template = "template"
    static let directory = "directory"
    static let title = "title"
}

/// Canonical parameter IDs for the built-in `layout.switch` parameterized command.
enum LayoutSwitchArgs {
    static let layout = "layout"
}

/// Canonical parameter IDs for the built-in `clipboard.copy` parameterized command.
enum ClipboardCopyArgs {
    static let text = "text"
}

/// Canonical parameter IDs for the built-in `launcher.open` parameterized command.
enum LauncherCommandArgs {
    static let tab = "tab"
    static let scope = "scope"
    static let query = "query"
}

/// Resilient per-element decoder wrapper so a single unrecognized or removed persisted record
/// is skipped cleanly instead of failing an entire UserDefaults array or argument dictionary.
struct LossyElement<Element: Decodable>: Decodable {
    let value: Element?

    init(from decoder: Decoder) {
        self.value = try? Element(from: decoder)
    }
}

extension CanonicalLogicalPath.Relocation {
    func rewriteCommandPathArgument(_ argument: CommandValue) -> CommandValue {
        guard let value = argument.stringValue, let current = CanonicalLogicalPath(absoluteReference: value) else {
            return argument
        }
        let mapped = resolve(current)
        return mapped == current ? argument : .string(mapped.authoredPath)
    }
}

/// Single canonical identity for every bindable, pinnable, MRU-tracked, and runnable target in Spiti+.
enum CommandTarget: Codable, Hashable, Sendable {
    /// Any global, built-in, contextual active-note, group-switch, or plugin command.
    case command(id: String)
    /// A partially-applied command with non-empty bound arguments (empty args collapse to `.command(id:)`).
    case parameterizedCommand(id: String, boundArguments: [String: CommandValue])
    /// A saved user command (single-step or multi-step pipeline).
    case pipeline(id: UUID)

    static func globalCommand(_ id: String) -> CommandTarget {
        .command(id: CommandID.normalize(id))
    }

    /// Canonical factory that collapses empty `boundArguments` to `.command(id:)` so
    /// unbound commands never have two distinct identities.
    static func command(id: String, boundArguments: [String: CommandValue]) -> CommandTarget {
        let normalizedID = CommandID.normalize(id)
        let cleaned = boundArguments.reduce(into: [String: CommandValue]()) { acc, pair in
            let k = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty, pair.value.isBoundValue {
                acc[k] = pair.value
            }
        }
        if cleaned.isEmpty {
            return .command(id: normalizedID)
        }
        return .parameterizedCommand(id: normalizedID, boundArguments: cleaned)
    }

    static func openURI(_ uri: String, extraArguments: [String: CommandValue] = [:]) -> CommandTarget {
        var args = extraArguments
        args["uri"] = .string(uri)
        return command(id: CommandID.openURI, boundArguments: args)
    }

    static func openPath(_ path: CanonicalLogicalPath) -> CommandTarget {
        openURI(path.authoredPath)
    }

    var openLogicalPath: CanonicalLogicalPath? {
        guard case .parameterizedCommand(let id, let args) = self,
              id == CommandID.openURI,
              let uri = args["uri"]?.stringValue,
              let canonical = CanonicalLogicalPath(absoluteReference: uri) else {
            return nil
        }
        return canonical
    }

    static func switchLayoutTarget(id: WorkspaceLayoutID) -> CommandTarget {
        command(id: CommandID.layoutSwitch, boundArguments: [LayoutSwitchArgs.layout: .string(id.rawValue)])
    }

    static func switchGroupTarget(workspaceName: String?) -> CommandTarget {
        switchGroupTarget(address: SpitiWorkspaceAddress.forWorkspaceName(workspaceName))
    }

    static func switchGroupTarget(address: SpitiWorkspaceAddress) -> CommandTarget {
        command(
            id: CommandID.switchGroup,
            boundArguments: [SwitchGroupCommandArgs.group: .string(address.hostString)]
        )
    }

    /// Collapses `.parameterizedCommand(id, bound)` into `(.command(id), mergedArgs)` once at dispatch entry,
    /// overlaying explicit runtime arguments on top of bound defaults.
    func normalizedForDispatch(
        merging explicitArguments: [String: CommandValue]
    ) -> (target: CommandTarget, arguments: [String: CommandValue]) {
        switch self {
        case .command(let id):
            return (.globalCommand(id), explicitArguments)
        case .parameterizedCommand(let id, let bound):
            var merged = bound
            for (k, v) in explicitArguments {
                merged[k] = v
            }
            return (.globalCommand(id), merged)
        default:
            return (self, explicitArguments)
        }
    }

    var canonicalCommandID: String? {
        switch self {
        case .command(let id), .parameterizedCommand(let id, _):
            return id
        case .pipeline:
            return nil
        }
    }

    var pluginCommandID: String? {
        switch self {
        case .command(let id), .parameterizedCommand(let id, _):
            return CommandID.isPluginCommand(id) ? id : nil
        case .pipeline:
            return nil
        }
    }

    var storageID: String {
        switch self {
        case .command(let id):
            return "cmd:\(id)"
        case .parameterizedCommand(let id, let args):
            let encoded = args
                .sorted { $0.key < $1.key }
                .map { k, v in
                    let ek = k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? k
                    let raw = v.canonicalStorageKey
                    let ev = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? raw
                    return "\(ek)=\(ev)"
                }
                .joined(separator: "&")
            return "cmd:\(id)?\(encoded)"
        case .pipeline(let id):
            return "pipeline:\(id.uuidString.lowercased())"
        }
    }
}
