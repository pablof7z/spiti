import Foundation
import SpitiExtensionPoints
import SwiftUI

/// Process-scoped pool of live terminal pane sessions owned by `ModuleProcessResources`.
@MainActor
public final class TerminalSessionPool {
    #if targetEnvironment(macCatalyst)
    var sessions: [UUID: TerminalPaneSession] = [:]
    #endif

    public init() {}

    #if targetEnvironment(macCatalyst)
    func session(
        for paneID: UUID,
        payload: TerminalPanePayload,
        preferences: TerminalPreferences,
        context: PaneContext<TerminalPanePayload>
    ) -> TerminalPaneSession {
        if let existing = sessions[paneID] {
            existing.onTitleChange = { nextTitle in
                context.updateTitle(nextTitle)
            }
            existing.onSessionExit = { [weak self] in
                self?.sessions.removeValue(forKey: paneID)
                context.close()
            }
            return existing
        }
        let session = TerminalPaneSession(
            paneID: paneID,
            payload: payload,
            preferences: preferences
        )
        session.onTitleChange = { nextTitle in
            context.updateTitle(nextTitle)
        }
        session.onSessionExit = { [weak self] in
            self?.sessions.removeValue(forKey: paneID)
            context.close()
        }
        sessions[paneID] = session
        return session
    }
    #endif

    public func closeAndKill(_ paneIDs: [UUID]) {
        #if targetEnvironment(macCatalyst)
        for paneID in paneIDs {
            if let session = sessions.removeValue(forKey: paneID) {
                session.closeAndKillSession()
            }
        }
        #endif
    }

    public func closeAll() {
        #if targetEnvironment(macCatalyst)
        for session in sessions.values {
            session.detachClient()
        }
        sessions.removeAll()
        #endif
    }
}

/// Mac-only Spiti+ feature module providing interactive tmux-backed terminal panes.
public struct TerminalModule: SpitiModule {
    public static let moduleID = "terminal"
    public let id = TerminalModule.moduleID

    private let preferences: TerminalPreferences

    @MainActor
    public init(preferences: TerminalPreferences? = nil) {
        self.preferences = preferences ?? .shared
    }

    @MainActor
    public func register(into host: ExtensionHost) {
        let sessions = host.processResources.resource(
            TerminalSessionPool.self,
            make: { TerminalSessionPool() },
            onTeardown: { $0.closeAll() }
        )
        let prefs = preferences

        host.panes.register(
            TerminalPanePayload.self,
            presentation: { _, payload, desc in
                let displayCwd = Self.abbreviateHome(payload.workingDirectory)
                return PanePresentation(
                    subtitle: displayCwd != desc.title ? displayCwd : nil,
                    icon: .systemSymbol(desc.systemImage)
                )
            },
            duplicateForSplit: { _, payload, _ in
                TerminalPanePayload(
                    sessionName: TerminalPanePayload.makeSessionName(),
                    workingDirectory: payload.workingDirectory
                )
            },
            onClose: { paneIDs in
                sessions.closeAndKill(paneIDs)
            },
            makeView: { [weak host] payload, ctx in
                #if targetEnvironment(macCatalyst)
                let session = sessions.session(for: ctx.paneID, payload: payload, preferences: prefs, context: ctx)
                return AnyView(
                    TerminalPaneView(
                        session: session,
                        preferences: prefs,
                        isActive: ctx.isActive
                    )
                    .environment(\.extensionNavigation, host?.navigation ?? NoopNavigationService())
                )
                #else
                return nil
                #endif
            }
        )

        host.commands.register(.init(
            moduleID: id,
            displayName: "Terminal",
            commands: { [weak host] in
                guard let host else { return [] }
                return [
                    LauncherCommand(
                        id: "new",
                        title: "New Terminal",
                        subtitle: "Open a persistent terminal in the active project directory",
                        systemImage: "terminal",
                        parameters: [
                            .disposition(capabilities: .allPaneTargets(default: .newTab)),
                        ],
                        outputFields: [
                            CommandOutputField(id: "pane", label: "Pane Target", semanticType: .pane, mayBeMissing: true),
                            CommandOutputField(id: "cwd", label: "Working Directory", semanticType: .string),
                        ],
                        perform: { [weak host] invocation in
                            guard let host else { return nil }
                            return Self.openTerminal(host: host, invocation: invocation, preferences: prefs)
                        }
                    ),
                ]
            }
        ))

        host.chrome.registerAppSettings {
            AppSettingsEntry(
                id: id,
                title: "Terminal",
                systemImage: "terminal",
                content: AnyView(TerminalSettingsView(displayName: "Terminal", preferences: prefs))
            )
        }
    }

    @MainActor
    private static func openTerminal(
        host: ExtensionHost,
        invocation: CommandInvocation,
        preferences: TerminalPreferences
    ) -> CommandValue {
        let cwd = TerminalCwdResolver.resolve(
            selectedLogicalPath: invocation.logicalPath ?? host.services.workspace.selectedLogicalPath,
            workspace: host.services.workspace,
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
        let descriptor = (try? PaneDescriptor(payload: payload, title: title, systemImage: "terminal"))
            ?? PaneDescriptor(kind: TerminalPanePayload.paneKind, title: title, systemImage: "terminal", payloadJSON: "{}")
        let disposition = Disposition(wireValue: invocation.arguments[CommandParameterID.disposition]?.stringValue)
        let paneHandle = host.navigation.openPane(
            descriptor,
            capabilities: .allPaneTargets(default: .newTab),
            disposition: disposition,
            revealIfOpen: false
        )
        return .object([
            "pane": paneHandle.map(CommandValue.string) ?? .null,
            "cwd": .string(cwd),
        ])
    }

    private static func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }
}
