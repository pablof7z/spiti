import Foundation

public enum CommandValidationError: LocalizedError, Equatable, Sendable {
    case invalidModuleID(String)
    case invalidActionID(String)
    case duplicateCanonicalID(String)
    case mismatchedHeadlessOwner(String, expectedModuleID: String)
    case unknownHeadlessAction(String)

    public var errorDescription: String? {
        switch self {
        case .invalidModuleID(let id):
            return "Invalid module ID '\(id)'."
        case .invalidActionID(let id):
            return "Invalid command action ID '\(id)'."
        case .duplicateCanonicalID(let id):
            return "Duplicate canonical command ID '\(id)'."
        case .mismatchedHeadlessOwner(let canonicalID, let expectedModuleID):
            return "Headless action '\(canonicalID)' does not belong to module '\(expectedModuleID)'."
        case .unknownHeadlessAction(let canonicalID):
            return "Headless action '\(canonicalID)' is not registered."
        }
    }
}

/// Validated, namespaced launcher command entry returned by `CommandRegistry`.
public struct RegisteredLauncherCommand: Identifiable {
    public var id: String { canonicalCommandID }
    public let moduleID: String
    public let displayName: String
    public let canonicalCommandID: String
    public let command: LauncherCommand

    public var displayTitle: String {
        let prefix = "\(displayName): "
        return command.title.hasPrefix(prefix) ? command.title : "\(prefix)\(command.title)"
    }

    public init(
        moduleID: String,
        displayName: String,
        canonicalCommandID: String,
        command: LauncherCommand
    ) {
        self.moduleID = moduleID
        self.displayName = displayName
        self.canonicalCommandID = canonicalCommandID
        self.command = command
    }
}

/// Registry of module-contributed launcher commands enforcing canonical `<moduleID>.<actionID>`
/// namespacing, duplicate rejection, display-name prefixing, and headless action validation.
@MainActor
public final class CommandRegistry {
    public struct Provider {
        public let moduleID: String
        public let displayName: String
        public let commands: @MainActor () -> [LauncherCommand]
        public let completeArgument: (@MainActor (_ commandID: String, _ parameterID: String, _ query: String, _ dependencyValues: [String: CommandValue]) async -> [CommandCompletion])?
        public let dynamicParameters: (@MainActor (_ commandID: String, _ selectorParameterID: String, _ selectorValue: CommandValue) async -> DynamicParameterGroup)?
        public let displayTitle: (@MainActor (_ commandID: String, _ parameterID: String, _ value: CommandValue) -> String?)?

        public init(
            moduleID: String,
            displayName: String,
            commands: @escaping @MainActor () -> [LauncherCommand],
            completeArgument: (@MainActor (_ commandID: String, _ parameterID: String, _ query: String, _ dependencyValues: [String: CommandValue]) async -> [CommandCompletion])? = nil,
            dynamicParameters: (@MainActor (_ commandID: String, _ selectorParameterID: String, _ selectorValue: CommandValue) async -> DynamicParameterGroup)? = nil,
            displayTitle: (@MainActor (_ commandID: String, _ parameterID: String, _ value: CommandValue) -> String?)? = nil
        ) {
            self.moduleID = moduleID
            self.displayName = displayName
            self.commands = commands
            self.completeArgument = completeArgument
            self.dynamicParameters = dynamicParameters
            self.displayTitle = displayTitle
        }
    }

    private var providers: [Provider] = []
    private var providersByModuleID: [String: Provider] = [:]
    private var headlessActionsByCanonicalID: [String: HeadlessCommandDescriptor] = [:]

    public init() {}

    public func registerHeadlessAction(_ descriptor: HeadlessCommandDescriptor) {
        headlessActionsByCanonicalID[descriptor.canonicalID] = descriptor
    }

    public func compiledHeadlessAction(moduleID: String, actionID: String) -> HeadlessCommandDescriptor? {
        let canonical = "\(moduleID).\(actionID)"
        guard let descriptor = headlessActionsByCanonicalID[canonical],
              descriptor.moduleID == moduleID,
              descriptor.actionID == actionID else {
            return nil
        }
        return descriptor
    }

    public func register(_ provider: Provider) {
        providers.append(provider)
        providersByModuleID[provider.moduleID] = provider
    }

    public func validatedCommands() throws -> [RegisteredLauncherCommand] {
        try collectCommands { throw $0 }
    }

    public func allCommands() -> [RegisteredLauncherCommand] {
        collectCommands { _ in }
    }

    public func completeArgument(
        canonicalCommandID: String,
        parameterID: String,
        query: String,
        dependencyValues: [String: CommandValue] = [:]
    ) async -> [CommandCompletion] {
        guard let match = resolveProvider(canonicalCommandID: canonicalCommandID),
              let complete = match.provider.completeArgument else {
            return []
        }
        return await complete(match.localCommandID, parameterID, query, dependencyValues)
    }

    public func dynamicParameters(
        for canonicalCommandID: String,
        selectorParameterID: String,
        selectorValue: CommandValue
    ) async -> DynamicParameterGroup {
        guard let match = resolveProvider(canonicalCommandID: canonicalCommandID),
              let dynamic = match.provider.dynamicParameters else {
            return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
        }
        return await dynamic(match.localCommandID, selectorParameterID, selectorValue)
    }

    public func displayTitle(
        for canonicalCommandID: String,
        parameterID: String,
        value: CommandValue
    ) -> String? {
        guard let match = resolveProvider(canonicalCommandID: canonicalCommandID),
              let formatter = match.provider.displayTitle else {
            return nil
        }
        return formatter(match.localCommandID, parameterID, value)
    }

    private func resolveProvider(canonicalCommandID: String) -> (provider: Provider, localCommandID: String)? {
        let commandsByID = Dictionary(
            allCommands().map { ($0.canonicalCommandID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard let registered = commandsByID[canonicalCommandID],
              let provider = providersByModuleID[registered.moduleID] else {
            return nil
        }
        return (provider, registered.command.id)
    }

    private func collectCommands(onInvalid: (Error) throws -> Void) rethrows -> [RegisteredLauncherCommand] {
        var seen = Set<String>()
        var result: [RegisteredLauncherCommand] = []
        for provider in providers {
            for command in provider.commands() {
                do {
                    let canonical = try validatedCanonicalID(provider: provider, command: command)
                    guard seen.insert(canonical).inserted else {
                        throw CommandValidationError.duplicateCanonicalID(canonical)
                    }
                    result.append(RegisteredLauncherCommand(
                        moduleID: provider.moduleID,
                        displayName: provider.displayName,
                        canonicalCommandID: canonical,
                        command: command
                    ))
                } catch {
                    try onInvalid(error)
                }
            }
        }
        return result
    }

    private func validatedCanonicalID(provider: Provider, command: LauncherCommand) throws -> String {
        guard Self.isValidSegment(provider.moduleID) else {
            throw CommandValidationError.invalidModuleID(provider.moduleID)
        }
        if let headless = command.headlessAction {
            guard headless.moduleID == provider.moduleID else {
                throw CommandValidationError.mismatchedHeadlessOwner(headless.canonicalID, expectedModuleID: provider.moduleID)
            }
            guard compiledHeadlessAction(moduleID: provider.moduleID, actionID: headless.actionID) == headless else {
                throw CommandValidationError.unknownHeadlessAction(headless.canonicalID)
            }
            return headless.canonicalID
        }
        guard Self.isValidSegment(command.id) else {
            throw CommandValidationError.invalidActionID(command.id)
        }
        return "\(provider.moduleID).\(command.id)"
    }

    private static func isValidSegment(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == raw, !trimmed.contains(".") else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_"
        }
    }
}
