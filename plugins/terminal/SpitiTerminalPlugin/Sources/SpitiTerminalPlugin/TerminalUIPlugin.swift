import Foundation
import SpitiPluginKit
import SwiftUI

/// Mac-only Spiti+ plugin providing interactive tmux-backed terminal panes.
@MainActor
public final class TerminalUIPlugin: SpitiUIPlugin, PluginPaneProviding, PluginLauncherCommandProviding {
    public static let id = "terminal"
    public static let paneKind = "terminal"

    @MainActor
    public final class ProcessState {
        #if targetEnvironment(macCatalyst)
        var sessions: [UUID: TerminalPaneSession] = [:]
        #endif

        public init() {}
    }

    public let pluginID = TerminalUIPlugin.id
    public let displayName = "Terminal"

    private let processState: ProcessState
    private let preferences: TerminalPreferences

    public init(
        processState: ProcessState? = nil,
        preferences: TerminalPreferences? = nil
    ) {
        self.processState = processState ?? ProcessState()
        self.preferences = preferences ?? .shared
    }

    public func appSettingsEntry(context: any PluginHostContext) -> PluginAppSettingsEntry? {
        PluginAppSettingsEntry(
            id: pluginID,
            title: displayName,
            systemImage: "terminal",
            content: AnyView(
                TerminalSettingsView(
                    pluginID: pluginID,
                    displayName: displayName,
                    context: context,
                    preferences: preferences
                )
            )
        )
    }

    // MARK: - PluginLauncherCommandProviding

    public func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
        [
            PluginLauncherCommand(
                id: "new",
                title: "New Terminal",
                subtitle: "Open a persistent terminal in the active project directory",
                systemImage: "terminal",
                parameters: [
                    .disposition(capabilities: .allPaneTargets(default: .newTab)),
                ],
                outputFields: [
                    PluginCommandOutputField(id: "pane", label: "Pane Target", semanticType: .pane, mayBeMissing: true),
                    PluginCommandOutputField(id: "cwd", label: "Working Directory", semanticType: .string),
                ],
                perform: { [weak self] _ in
                    guard let self else { return nil }
                    return self.openTerminal(context: context)
                }
            ),
        ]
    }

    private func openTerminal(context: any PluginHostContext) -> CommandValue {
        let cwd = TerminalCwdResolver.resolve(
            selectedLogicalPath: context.selectedLogicalPath,
            context: context,
            fallbackDirectory: preferences.fallbackDirectory
        )
        let payload = TerminalPanePayload(
            sessionName: TerminalPanePayload.makeSessionName(),
            workingDirectory: cwd
        )
        let home = NSHomeDirectory()
        let title: String
        if cwd == home {
            title = "~"
        } else {
            let folderName = URL(fileURLWithPath: cwd).lastPathComponent
            title = folderName.isEmpty ? "Terminal" : folderName
        }
        let descriptor = PluginPaneDescriptor(
            pluginID: pluginID,
            paneKind: Self.paneKind,
            payload: payload,
            title: title,
            systemImage: "terminal"
        )
        let paneHandle = context.navigation.openPluginTarget(
            PluginNavigationTarget(
                descriptor: descriptor,
                capabilities: .allPaneTargets(default: .newTab)
            ),
            disposition: nil,
            revealIfOpen: false
        )
        return .object([
            "pane": paneHandle.map(CommandValue.string) ?? .null,
            "cwd": .string(cwd),
        ])
    }

    // MARK: - PluginPaneProviding

    public func makePaneView(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        isActive: Bool,
        context: any PluginHostContext
    ) -> AnyView? {
        guard descriptor.pluginID == pluginID, descriptor.paneKind == Self.paneKind else {
            return nil
        }
        #if targetEnvironment(macCatalyst)
        let session = sessionForPane(paneID: paneID, descriptor: descriptor, context: context)
        return AnyView(
            TerminalPaneView(
                session: session,
                preferences: preferences,
                isActive: isActive
            )
        )
        #else
        return nil
        #endif
    }

    public func panePresentation(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPanePresentation {
        let payload = descriptor.decodePayload(TerminalPanePayload.self)
        let displayCwd = payload.map { abbreviateHome($0.workingDirectory) }
        return PluginPanePresentation(
            subtitle: displayCwd != descriptor.title ? displayCwd : nil,
            icon: .systemSymbol(descriptor.systemImage)
        )
    }

    public func duplicateDescriptorForSplit(
        sourcePaneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPaneDescriptor? {
        guard descriptor.pluginID == pluginID, descriptor.paneKind == Self.paneKind else {
            return nil
        }
        let cwd: String
        if let decoded = descriptor.decodePayload(TerminalPanePayload.self) {
            cwd = decoded.workingDirectory
        } else {
            cwd = TerminalCwdResolver.resolve(
                selectedLogicalPath: context.selectedLogicalPath,
                context: context,
                fallbackDirectory: preferences.fallbackDirectory
            )
        }
        let payload = TerminalPanePayload(
            sessionName: TerminalPanePayload.makeSessionName(),
            workingDirectory: cwd
        )
        return PluginPaneDescriptor(
            pluginID: pluginID,
            paneKind: Self.paneKind,
            payload: payload,
            title: descriptor.title,
            systemImage: "terminal"
        )
    }

    public func onPanesClosed(_ paneIDs: [UUID]) {
        #if targetEnvironment(macCatalyst)
        for paneID in paneIDs {
            if let session = processState.sessions.removeValue(forKey: paneID) {
                session.closeAndKillSession()
            }
        }
        #endif
    }

    #if targetEnvironment(macCatalyst)
    private func sessionForPane(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> TerminalPaneSession {
        if let existing = processState.sessions[paneID] {
            existing.onTitleChange = { [weak context] nextTitle in
                context?.updatePluginPane(paneID: paneID, title: nextTitle)
            }
            existing.onSessionExit = { [weak self, weak context] in
                self?.processState.sessions.removeValue(forKey: paneID)
                context?.closePluginPane(paneID: paneID)
            }
            return existing
        }
        let payload = descriptor.decodePayload(TerminalPanePayload.self)
            ?? TerminalPanePayload(
                sessionName: TerminalPanePayload.makeSessionName(),
                workingDirectory: TerminalCwdResolver.resolve(
                    selectedLogicalPath: context.selectedLogicalPath,
                    context: context,
                    fallbackDirectory: preferences.fallbackDirectory
                )
            )
        let session = TerminalPaneSession(
            paneID: paneID,
            payload: payload,
            preferences: preferences
        )
        session.onTitleChange = { [weak context] nextTitle in
            context?.updatePluginPane(paneID: paneID, title: nextTitle)
        }
        session.onSessionExit = { [weak self, weak context] in
            self?.processState.sessions.removeValue(forKey: paneID)
            context?.closePluginPane(paneID: paneID)
        }
        processState.sessions[paneID] = session
        return session
    }
    #endif

    private func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }
}
