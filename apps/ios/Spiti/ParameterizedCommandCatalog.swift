import Foundation
import SpitiPluginKit

/// Workspace-dependent completions and labels for the shared command descriptors.
@MainActor
final class ParameterizedCommandCatalog {
    private weak var store: WorkspaceStore?

    init(store: WorkspaceStore) {
        self.store = store
    }

    func allCommands() -> [ExecutableCommandDescriptor] {
        let plugins = store?.pluginHost.pluginExecutableCommandDescriptors() ?? []
        return (BuiltInExecutableCommands.all + plugins).filter { !$0.parameters.isEmpty }
    }

    func command(id: String) -> ExecutableCommandDescriptor? {
        WorkspaceCommandRouter.shared.parameterizedDescriptor(id: id, pluginHost: store?.pluginHost)
    }

    func pickerTitle(for command: ExecutableCommandDescriptor) -> String {
        if let name = store?.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == command.id })?.pluginDisplayName {
            return "\(name): \(command.title)"
        }
        return command.title
    }

    func isParameterized(_ target: CommandTarget) -> Bool {
        guard let host = store?.pluginHost else { return false }
        return WorkspaceCommandRouter.shared.isParameterizedCommand(target, pluginHost: host)
    }

    func dispositionSupport(for target: CommandTarget, defaultOverride: OpenDisposition? = nil) -> DispositionSupport {
        switch target {
        case .command(let id), .parameterizedCommand(let id, _):
            guard let support = command(id: id)?.dispositionSupport else { return .none }
            if let defaultOverride {
                return .allPaneTargets(default: defaultOverride)
            }
            return support.dispositionSupport
        case .path:
            return .allPaneTargets(default: defaultOverride ?? .currentPane)
        case .scopedCommand, .launcherPreset, .pipeline:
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
        boundArguments: [String: CommandValue]
    ) async -> [PluginCommandCompletion] {
        let normalized = CommandID.normalize(canonicalCommandID)
        if normalized == CommandID.newNote {
            return completeNewNoteArgument(parameterID: parameterID, query: query)
        }
        guard let pluginHost = store?.pluginHost else { return [] }
        return await WorkspaceCommandRouter.shared.completeArgument(
            pluginHost: pluginHost,
            canonicalCommandID: normalized,
            parameterID: parameterID,
            query: query,
            boundArguments: boundArguments
        )
    }

    func dynamicParameters(
        for canonicalCommandID: String,
        boundArguments: [String: CommandValue]
    ) async -> [PluginCommandParameter] {
        let normalized = CommandID.normalize(canonicalCommandID)
        guard let pluginHost = store?.pluginHost else { return [] }
        return await pluginHost.dynamicParameters(
            for: normalized,
            boundArguments: boundArguments
        )
    }

    func formattedTitle(
        canonicalCommandID: String,
        boundArguments: [String: CommandValue],
        includePluginPrefix: Bool = true
    ) -> String {
        let normalized = CommandID.normalize(canonicalCommandID)
        if normalized == CommandID.newNote {
            return formattedNewNoteTitle(boundArguments: boundArguments)
        }
        guard let host = store?.pluginHost, let descriptor = command(id: normalized) else {
            return canonicalCommandID
        }
        return WorkspaceCommandRouter.shared.formattedParameterizedTitle(
            pluginHost: host,
            canonicalCommandID: normalized,
            fallbackTitle: descriptor.title,
            parameterSummary: descriptor.parameterSummary,
            parameters: descriptor.parameters,
            boundArguments: boundArguments,
            includePluginPrefix: includePluginPrefix
        )
    }

    func displayTitle(for pin: PathPinnedCommand) -> String {
        if let label = pin.label, !label.isEmpty { return label }
        switch pin.target {
        case .command(let id, let args):
            if !args.isEmpty {
                return formattedTitle(canonicalCommandID: id, boundArguments: args.mapValues(CommandValue.string))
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

    private func formattedNewNoteTitle(boundArguments: [String: CommandValue]) -> String {
        let templateVal = boundArguments[NewNoteCommandArgs.template]?.nonEmptyTrimmedString
        let dirVal = boundArguments[NewNoteCommandArgs.directory]?.nonEmptyTrimmedString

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
        boundArguments: [String: CommandValue],
        anchorScope: CanonicalLogicalPath,
        fallbackDirectory: String
    ) -> NewNoteResolution {
        guard let store else { return .unavailable("Workspace unavailable") }
        let rawDir = boundArguments[NewNoteCommandArgs.directory]?.nonEmptyTrimmedString
        let targetDirectory: String
        if let rawDir, !rawDir.isEmpty {
            guard let resolved = store.pathCatalog.resolveActionDirectory(target: rawDir, relativeTo: anchorScope) else {
                return .unavailable("Invalid destination folder: \(rawDir)")
            }
            targetDirectory = resolved
        } else {
            targetDirectory = fallbackDirectory
        }

        let effectiveTitle = boundArguments[NewNoteCommandArgs.title]?.nonEmptyTrimmedString

        if let rawTemplate = boundArguments[NewNoteCommandArgs.template]?.nonEmptyTrimmedString,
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
