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
                id: "new-tab",
                title: "New Terminal Tab",
                subtitle: "Open a persistent terminal tab in the active project directory",
                systemImage: "terminal",
                perform: { [weak self] _ in
                    self?.openTerminal(disposition: .newTab, context: context)
                    return .handled
                }
            ),
            PluginLauncherCommand(
                id: "split-right",
                title: "Split Right with Terminal",
                subtitle: "Open a terminal pane to the right",
                systemImage: "rectangle.split.2x1",
                perform: { [weak self] _ in
                    self?.openTerminal(disposition: .splitRight, context: context)
                    return .handled
                }
            ),
            PluginLauncherCommand(
                id: "split-below",
                title: "Split Below with Terminal",
                subtitle: "Open a terminal pane below",
                systemImage: "rectangle.split.1x2",
                perform: { [weak self] _ in
                    self?.openTerminal(disposition: .splitBelow, context: context)
                    return .handled
                }
            ),
        ]
    }

    private func openTerminal(disposition: PluginOpenDisposition, context: any PluginHostContext) {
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
            payloadJSON: payload.encodedJSON(),
            title: title,
            systemImage: "terminal"
        )
        context.navigation.openPluginPane(descriptor, disposition: disposition)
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

    public func makePaneToolbar(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        maxWidth: CGFloat,
        context: any PluginHostContext
    ) -> AnyView? {
        guard descriptor.pluginID == pluginID, descriptor.paneKind == Self.paneKind else {
            return nil
        }
        let payload = TerminalPanePayload.decode(from: descriptor.payloadJSON)
        let displayCwd = payload.map { abbreviateHome($0.workingDirectory) } ?? descriptor.title
        return AnyView(
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(descriptor.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if displayCwd != descriptor.title {
                    Text(displayCwd)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: max(120, maxWidth - 40), alignment: .leading)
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
        if let decoded = TerminalPanePayload.decode(from: descriptor.payloadJSON) {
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
            payloadJSON: payload.encodedJSON(),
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
                context?.updatePluginPane(paneID: paneID, title: nextTitle, payloadJSON: nil)
            }
            return existing
        }
        let payload = TerminalPanePayload.decode(from: descriptor.payloadJSON)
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
            context?.updatePluginPane(paneID: paneID, title: nextTitle, payloadJSON: nil)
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
