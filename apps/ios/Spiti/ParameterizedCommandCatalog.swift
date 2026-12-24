import Foundation
import SpitiPluginKit

/// Unified parameterized command specification shared by built-in commands (such as `workspace.new-note`)
/// and plugin launcher commands (`SpitiPluginHost`).
struct ParameterizedCommandSpec: Identifiable, Equatable, Sendable {
    let canonicalCommandID: String
    let title: String
    let parameterSummary: String?
    let systemImage: String
    let parameters: [PluginCommandParameter]
    let dispositionSupport: DispositionSupport
    let pluginDisplayName: String?

    var id: String { canonicalCommandID }
}

/// Single owner for parameterized command discovery, argument completion, dynamic parameters,
/// path-argument schema inspection, and formatted titles across built-ins and plugins.
@MainActor
final class ParameterizedCommandCatalog {
    private weak var store: WorkspaceStore?

    init(store: WorkspaceStore) {
        self.store = store
    }

    /// Built-in parameterized commands (all using `PluginCommandParameter` so UI, Omnibar,
    /// Path Settings, Hooks, and `KeymapStore` share one schema-driven path).
    private static let builtInSpecs: [ParameterizedCommandSpec] = [
        ParameterizedCommandSpec(
            canonicalCommandID: CommandID.newNote,
            title: "New Note",
            parameterSummary: "New {template} in {directory}",
            systemImage: "square.and.pencil",
            parameters: [
                PluginCommandParameter(id: NewNoteCommandArgs.template, placeholder: "template", kind: .path),
                PluginCommandParameter(id: NewNoteCommandArgs.directory, placeholder: "folder", kind: .path),
                PluginCommandParameter(id: NewNoteCommandArgs.title, placeholder: "title", kind: .text),
            ],
            dispositionSupport: .allPaneTargets(default: .currentPane),
            pluginDisplayName: nil
        ),
    ]

    func allCommands() -> [ParameterizedCommandSpec] {
        var result = Self.builtInSpecs
        if let pluginHost = store?.pluginHost {
            for hostCmd in pluginHost.launcherCommands() where !hostCmd.command.parameters.isEmpty {
                result.append(ParameterizedCommandSpec(
                    canonicalCommandID: hostCmd.canonicalCommandID,
                    title: hostCmd.command.title,
                    parameterSummary: hostCmd.command.parameterSummary,
                    systemImage: hostCmd.command.systemImage,
                    parameters: hostCmd.command.parameters,
                    dispositionSupport: hostCmd.command.dispositionSupport?.dispositionSupport ?? .none,
                    pluginDisplayName: hostCmd.pluginDisplayName
                ))
            }
        }
        return result
    }

    func command(id: String) -> ParameterizedCommandSpec? {
        let normalized = CommandID.normalize(id)
        if let builtIn = Self.builtInSpecs.first(where: { $0.canonicalCommandID == normalized }) {
            return builtIn
        }
        guard let pluginHost = store?.pluginHost,
              let hostCmd = pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == normalized })
        else {
            return nil
        }
        return ParameterizedCommandSpec(
            canonicalCommandID: hostCmd.canonicalCommandID,
            title: hostCmd.command.title,
            parameterSummary: hostCmd.command.parameterSummary,
            systemImage: hostCmd.command.systemImage,
            parameters: hostCmd.command.parameters,
            dispositionSupport: hostCmd.command.dispositionSupport?.dispositionSupport ?? .none,
            pluginDisplayName: hostCmd.pluginDisplayName
        )
    }

    /// Returns `true` for commands that enter interactive inline pill composition in the Omnibar.
    /// Built-in commands with optional parameters (such as `workspace.new-note`) execute immediately on Enter.
    func isParameterized(_ target: CommandTarget) -> Bool {
        switch target {
        case .command(let id):
            guard let spec = command(id: id), spec.pluginDisplayName != nil else { return false }
            return !spec.parameters.isEmpty
        case .parameterizedCommand(let id, _):
            guard let spec = command(id: id), spec.pluginDisplayName != nil else { return false }
            return true
        case .path, .scopedCommand, .launcherPreset:
            return false
        }
    }

    func dispositionSupport(for target: CommandTarget, defaultOverride: OpenDisposition? = nil) -> DispositionSupport {
        switch target {
        case .command(let id), .parameterizedCommand(let id, _):
            if let spec = command(id: id) {
                guard spec.dispositionSupport != .none else { return .none }
                if let defaultOverride {
                    return .allPaneTargets(default: defaultOverride)
                }
                return spec.dispositionSupport
            }
            return .none
        case .path:
            return .allPaneTargets(default: defaultOverride ?? .currentPane)
        case .scopedCommand, .launcherPreset:
            return .none
        }
    }

    /// Synchronous schema query for `KeymapStore` path pruning/rekeying.
    /// Returns parameter IDs declared with `kind == .path` for any built-in or plugin command.
    func pathParameterIDs(for commandID: String) -> Set<String> {
        guard let spec = command(id: commandID) else { return [] }
        return Set(spec.parameters.filter { $0.kind == .path }.map(\.id))
    }

    func completeArgument(
        canonicalCommandID: String,
        parameterID: String,
        query: String,
        boundArguments: [String: String]
    ) async -> [PluginCommandCompletion] {
        let normalized = CommandID.normalize(canonicalCommandID)
        if normalized == CommandID.newNote {
            return completeNewNoteArgument(parameterID: parameterID, query: query)
        }
        guard let pluginHost = store?.pluginHost else { return [] }
        return await pluginHost.completeLauncherArgument(
            canonicalCommandID: normalized,
            parameterID: parameterID,
            query: query,
            boundArguments: boundArguments
        )
    }

    func dynamicParameters(
        for canonicalCommandID: String,
        boundArguments: [String: String]
    ) async -> [PluginCommandParameter] {
        let normalized = CommandID.normalize(canonicalCommandID)
        if Self.builtInSpecs.contains(where: { $0.canonicalCommandID == normalized }) {
            return []
        }
        guard let pluginHost = store?.pluginHost else { return [] }
        return await pluginHost.dynamicParameters(
            for: normalized,
            boundArguments: boundArguments
        )
    }

    func displayTitle(
        for canonicalCommandID: String,
        parameterID: String,
        value: String
    ) -> String? {
        let normalized = CommandID.normalize(canonicalCommandID)
        if normalized == CommandID.newNote {
            return displayTitleForNewNote(parameterID: parameterID, value: value)
        }
        return store?.pluginHost.displayTitle(
            for: normalized,
            parameterID: parameterID,
            value: value
        )
    }

    func formattedTitle(
        canonicalCommandID: String,
        boundArguments: [String: String],
        includePluginPrefix: Bool = true
    ) -> String {
        let normalized = CommandID.normalize(canonicalCommandID)
        guard let spec = command(id: normalized) else { return canonicalCommandID }
        if normalized == CommandID.newNote {
            return formattedNewNoteTitle(boundArguments: boundArguments)
        }
        guard let summary = spec.parameterSummary, !summary.isEmpty else { return spec.title }
        var rendered = summary
        for param in spec.parameters {
            let token = "{\(param.id)}"
            if let value = boundArguments[param.id], !value.isEmpty {
                let label = displayTitle(
                    for: normalized,
                    parameterID: param.id,
                    value: value
                ) ?? value
                rendered = rendered.replacingOccurrences(of: token, with: label)
            }
        }
        if includePluginPrefix, let pluginName = spec.pluginDisplayName {
            let prefix = "\(pluginName): "
            return rendered.hasPrefix(prefix) ? rendered : "\(prefix)\(rendered)"
        }
        return rendered
    }

    func displayTitle(for pin: PathPinnedCommand) -> String {
        if let label = pin.label, !label.isEmpty { return label }
        switch pin.target {
        case .command(let id, let args):
            if !args.isEmpty {
                return formattedTitle(canonicalCommandID: id, boundArguments: args)
            }
            if let spec = command(id: id) {
                return spec.title
            }
            return KeymapStore.shared.title(for: pin.target.commandTarget)
        case .path(let logicalPath):
            return logicalPath.authoredPath
        }
    }

    func displayIcon(for pin: PathPinnedCommand) -> String {
        if let icon = pin.icon, !icon.isEmpty { return icon }
        switch pin.target {
        case .command(let id, _):
            return command(id: id)?.systemImage ?? "pin.fill"
        case .path:
            return "doc.text"
        }
    }

    // MARK: - Built-in `workspace.new-note` Completions & Formatting

    private func completeNewNoteArgument(
        parameterID: String,
        query: String
    ) -> [PluginCommandCompletion] {
        guard let store else { return [] }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch parameterID {
        case NewNoteCommandArgs.template:
            let templates = TemplateChoice.options(from: store.allTemplates)
            return templates.compactMap { choice in
                if !trimmedQuery.isEmpty,
                   !choice.label.lowercased().contains(trimmedQuery),
                   !choice.logicalPath.rawValue.lowercased().contains(trimmedQuery) {
                    return nil
                }
                return PluginCommandCompletion(
                    id: choice.logicalPath.rawValue,
                    title: choice.label,
                    subtitle: choice.displayPath,
                    systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon
                )
            }
        case NewNoteCommandArgs.directory:
            var dirs: [String] = ["/"]
            var seen: Set<String> = ["/"]
            for entry in store.index.entries {
                let logical = store.pathCatalog.canonicalLogicalPath(forStorage: entry.path)
                for ancestor in logical.ancestors {
                    let key = ancestor.rawValue.lowercased()
                    if seen.insert(key).inserted {
                        dirs.append(ancestor.authoredPath)
                    }
                }
            }
            return dirs.sorted().compactMap { dir in
                if !trimmedQuery.isEmpty, !dir.lowercased().contains(trimmedQuery) {
                    return nil
                }
                return PluginCommandCompletion(
                    id: dir,
                    title: dir == "/" ? "Workspace Root (/)" : dir,
                    subtitle: nil,
                    systemImage: "folder"
                )
            }
        default:
            return []
        }
    }

    private func displayTitleForNewNote(parameterID: String, value: String) -> String? {
        guard let store else { return nil }
        switch parameterID {
        case NewNoteCommandArgs.template:
            let canonical = CanonicalLogicalPath(value)
            if let match = TemplateChoice.options(from: store.allTemplates).first(where: { $0.logicalPath == canonical }) {
                return match.label
            }
            return canonical.leaf ?? value
        case NewNoteCommandArgs.directory:
            return value == "/" ? "Root" : value
        default:
            return value
        }
    }

    private func formattedNewNoteTitle(boundArguments: [String: String]) -> String {
        let templateVal = boundArguments[NewNoteCommandArgs.template]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dirVal = boundArguments[NewNoteCommandArgs.directory]?.trimmingCharacters(in: .whitespacesAndNewlines)

        let base: String
        if let templateVal, !templateVal.isEmpty {
            let label = displayTitleForNewNote(parameterID: NewNoteCommandArgs.template, value: templateVal) ?? templateVal
            base = "New \(label)"
        } else {
            base = "New Note"
        }

        if let dirVal, !dirVal.isEmpty {
            let dirLabel = displayTitleForNewNote(parameterID: NewNoteCommandArgs.directory, value: dirVal) ?? dirVal
            return "\(base) in \(dirLabel)"
        }
        return base
    }

    enum NewNoteResolution: Equatable {
        case template(TemplateLaunchRequest)
        case blank(directory: String, title: String?)
        case unavailable(String)
    }

    func resolveNewNote(
        boundArguments: [String: String],
        input: String?,
        anchorScope: CanonicalLogicalPath,
        fallbackDirectory: String
    ) -> NewNoteResolution {
        guard let store else { return .unavailable("Workspace unavailable") }
        let rawDir = boundArguments[NewNoteCommandArgs.directory]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetDirectory: String
        if let rawDir, !rawDir.isEmpty {
            guard let resolved = store.pathCatalog.resolveActionDirectory(target: rawDir, relativeTo: anchorScope) else {
                return .unavailable("Invalid destination folder: \(rawDir)")
            }
            targetDirectory = resolved
        } else {
            targetDirectory = fallbackDirectory
        }

        let trimmedInput = input?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArg = boundArguments[NewNoteCommandArgs.title]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = (trimmedInput?.isEmpty == false ? trimmedInput : nil)
            ?? (trimmedArg?.isEmpty == false ? trimmedArg : nil)

        if let rawTemplate = boundArguments[NewNoteCommandArgs.template]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTemplate.isEmpty {
            guard let request = store.resolveTemplateLaunch(
                templateLogicalPath: CanonicalLogicalPath(rawTemplate),
                scope: nil,
                targetDirectory: targetDirectory,
                titleOverride: effectiveTitle,
                explicitReference: true
            ) else {
                return .unavailable("Template unavailable.")
            }
            return .template(request)
        }
        return .blank(directory: targetDirectory, title: effectiveTitle)
    }
}
