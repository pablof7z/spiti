import Foundation
import SpitiPluginKit

/// The validated entry used to list a plugin command and route all of its operations.
@MainActor
struct PluginLauncherRegistration {
    let pluginID: String
    let pluginDisplayName: String
    let canonicalCommandID: String
    let command: PluginLauncherCommand
    let provider: any PluginLauncherCommandProviding

    var displayTitle: String {
        let prefix = "\(pluginDisplayName): "
        return command.title.hasPrefix(prefix) ? command.title : "\(prefix)\(command.title)"
    }

    static func collect(
        from plugins: [any SpitiUIPlugin],
        context: any PluginHostContext,
        onInvalid: (Error) throws -> Void
    ) rethrows -> [Self] {
        var seen = Set<String>()
        var registrations: [Self] = []
        for plugin in plugins {
            guard let provider = plugin as? any PluginLauncherCommandProviding else { continue }
            for command in provider.launcherCommands(context: context) {
                do {
                    let registration = try Self(command: command, provider: provider, context: context)
                    let id = registration.canonicalCommandID
                    guard seen.insert(id).inserted else {
                        throw CommandID.PluginCommandValidationError.duplicateCanonicalID(id)
                    }
                    registrations.append(registration)
                } catch {
                    try onInvalid(error)
                }
            }
        }
        return registrations
    }

    init(
        pluginID: String,
        pluginDisplayName: String,
        canonicalCommandID: String,
        command: PluginLauncherCommand,
        provider: any PluginLauncherCommandProviding
    ) {
        self.pluginID = pluginID
        self.pluginDisplayName = pluginDisplayName
        self.canonicalCommandID = canonicalCommandID
        self.command = command
        self.provider = provider
    }

    private init(
        command: PluginLauncherCommand, provider: any PluginLauncherCommandProviding, context: any PluginHostContext
    ) throws {
        let canonicalID: String
        if let action = command.headlessAction {
            guard context.compiledHeadlessAction(pluginID: provider.pluginID, actionID: action.actionID) == action else {
                throw CommandID.PluginCommandValidationError.mismatchedActionOwner(action.canonicalID, provider.pluginID)
            }
            canonicalID = action.canonicalID
        } else {
            canonicalID = try CommandID.validatedPluginCommandID(pluginID: provider.pluginID, localActionID: command.id)
        }
        self.pluginID = provider.pluginID
        self.pluginDisplayName = provider.displayName
        self.canonicalCommandID = canonicalID
        self.command = command
        self.provider = provider
    }
}
