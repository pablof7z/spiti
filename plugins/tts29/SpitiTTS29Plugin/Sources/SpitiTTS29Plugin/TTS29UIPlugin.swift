import Foundation
import SpitiPluginKit
import SwiftUI
import TTS29PlaybackUI

/// Compiled SwiftUI plugin for TTS29 (`plugins/tts29/ios`).
///
/// Renders mounted TTS29 items in read-only document panes using the shared
/// `TTS29PlaybackUI` package, resolves `tts29://<id>` links into mounted
/// document panes when enabled, and deliberately exposes no Inspector card.
@MainActor
public final class TTS29UIPlugin: SpitiUIPlugin {
    public let pluginID = "tts29"
    public let displayName = "TTS29"

    public init() {}

    public func onHostAttached(context: any PluginHostContext) {
        try? TTS29LocalSettingsStore.shared.syncToRust(context: context)
    }

    public func appSettingsEntry(context: any PluginHostContext) -> PluginAppSettingsEntry? {
        PluginAppSettingsEntry(
            id: pluginID,
            title: displayName,
            systemImage: "waveform",
            content: AnyView(TTS29SettingsView(context: context))
        )
    }

    public func makeResourceView(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> AnyView? {
        switch resourceKind {
        case "tts29.inbox":
            return AnyView(TTS29InboxView(logicalPath: logicalPath, context: context))
        case "tts29.item":
            return AnyView(TTS29ItemPaneView(logicalPath: logicalPath, context: context))
        default:
            return nil
        }
    }

    public func makeMountEditorView(
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        context: any PluginHostContext,
        onSave: @escaping @MainActor (PluginMountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) -> AnyView? {
        AnyView(
            TTS29MountEditorView(
                binding: binding,
                suggestedMountPath: suggestedMountPath,
                onSave: onSave,
                onCancel: onCancel
            )
        )
    }

    public func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
        guard context.isPluginEnabled(pluginID),
              let mount = primaryMount(in: context),
              let mountPath = mount.mountPath else {
            return []
        }
        return [
            PluginLauncherCommand(
                id: "tts29.open_inbox",
                title: "Open TTS29 Inbox",
                subtitle: mountPath,
                systemImage: "waveform",
                perform: { _ in
                    context.openPath(mountPath)
                    return .handled
                }
            ),
            PluginLauncherCommand(
                id: "tts29.open_latest_unheard",
                title: "Open Latest Unheard TTS29 Briefing",
                subtitle: "Jump to the newest unheard item",
                systemImage: "play.circle",
                perform: { _ in
                    Task { @MainActor in
                        let data = try? await context.queryPlugin(
                            pluginID: "tts29",
                            queryID: "latest_unheard",
                            paramsJSON: mount.optionsJSON
                        )
                        if let data,
                           let result = try? JSONDecoder().decode(TTS29LatestUnheardResult.self, from: data),
                           let itemID = result.itemID, !itemID.isEmpty {
                            context.openPath(Self.itemLogicalPath(mountPath: mountPath, itemID: itemID))
                        } else {
                            context.openPath(mountPath)
                        }
                    }
                    return .handled
                }
            ),
        ]
    }

    public func resolveExternalURL(
        _ url: URL,
        context: any PluginHostContext
    ) -> String? {
        guard context.isPluginEnabled(pluginID),
              let itemID = Self.parseItemID(from: url),
              let mountPath = primaryMount(in: context)?.mountPath else {
            return nil
        }
        return Self.itemLogicalPath(mountPath: mountPath, itemID: itemID)
    }

    public static func parseItemID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "tts29" else { return nil }
        if let parsed = ItemDeepLink.itemID(from: url), !parsed.isEmpty {
            return parsed
        }
        let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !host.isEmpty {
            return host
        }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return path.isEmpty ? nil : path
    }

    public static func itemLogicalPath(mountPath: String, itemID: String) -> String {
        let normalizedMount = "/" + mountPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normalizedMount == "/" {
            return "/items/\(itemID)"
        }
        return "\(normalizedMount)/items/\(itemID)"
    }

    private func primaryMount(in context: any PluginHostContext) -> PluginMountBinding? {
        context.mountBindings(for: pluginID).first(where: { $0.mountPath != nil })
            ?? context.mountBindings(for: pluginID).first
    }
}
