import Foundation
import NotesPeer
import SpitiExtensionPoints

extension SpitiExtensionHost {
    /// Installs the default `WorkspaceExtensionRuntime` factory so every `WorkspaceStore`
    /// gets a `SpitiExtensionHost` without `Spiti/Store` importing `Spiti/Extensions` or `Spiti/Bridges`.
    static func installDefaultWorkspaceRuntime() {
        WorkspaceExtensionRuntime.fetchHostSnapshot = { peer in
            PluginHostSnapshot.fetch(from: peer)
        }
        WorkspaceExtensionRuntime.defaultFactory = { modules, sidebarAccessoriesEnabled in
            let host = SpitiExtensionHost(
                modules: modules,
                sidebarAccessoriesEnabled: sidebarAccessoriesEnabled
            )
            let runtime = host.makeWorkspaceRuntime()
            return (
                host: host,
                runtime: runtime,
                attach: { store in
                    host.attach(store: store)
                }
            )
        }
    }

    func makeWorkspaceRuntime() -> WorkspaceExtensionRuntime {
        WorkspaceExtensionRuntime(
            applyHostSnapshot: { [weak self] rawSnapshot, peer in
                guard let self, let snapshot = rawSnapshot as? PluginHostSnapshot else { return }
                self.applyHostSnapshot(snapshot, peer: peer)
            },
            computedPropertyDescriptors: { [weak self] in
                self?.computedPropertyDescriptors ?? []
            },
            computedPropertyDescriptor: { [weak self] key in
                self?.computedPropertyDescriptor(forKey: key)
            },
            persistedPluginPropertyDescriptors: { [weak self] in
                self?.persistedPluginPropertyDescriptors ?? []
            },
            persistedPluginPropertyDescriptor: { [weak self] key in
                self?.persistedPluginPropertyDescriptor(forKey: key)
            },
            pluginOwnedPropertyKeys: { [weak self] in
                self?.pluginOwnedPropertyKeys ?? []
            },
            mountPoints: { [weak self] in
                self?.mountPoints ?? []
            },
            virtualChildrenByPath: { [weak self] in
                self?.virtualChildrenByPath ?? [:]
            },
            hasVirtualPath: { [weak self] path in
                self?.hasVirtualPath(path) ?? false
            },
            mountPoint: { [weak self] path in
                self?.mountPoint(at: path)
            },
            removeMount: { [weak self] id in
                try self?.removeMount(id: id)
            },
            linkPresentation: { [weak self] url in
                self?.linkPresentation(for: url)
            },
            recordNoteContentChanges: { [weak self] paths, invalidate in
                self?.recordNoteContentChanges(logicalPaths: paths, invalidateEditorPresentations: invalidate)
            },
            recordWildcardNoteContentChange: { [weak self] invalidate in
                self?.recordWildcardNoteContentChange(invalidateEditorPresentations: invalidate)
            },
            emitWildcardNoteDataChange: { [weak self] in
                self?.emitWildcardNoteDataChange()
            },
            notifyScopedNoteDataMutation: { [weak self] path, pluginID in
                self?.notifyScopedNoteDataMutation(logicalPath: path, pluginID: pluginID)
            }
        )
    }
}

extension WorkspaceStore {
    var pluginHost: SpitiExtensionHost {
        if let existing = extensionHostStorage as? SpitiExtensionHost {
            return existing
        }
        SpitiExtensionHost.installDefaultWorkspaceRuntime()
        let host = SpitiExtensionHost(
            modules: initialModules,
            sidebarAccessoriesEnabled: WorkspaceStore.defaultSidebarAccessoriesEnabled
        )
        extensionHostStorage = host
        extensionRuntime = host.makeWorkspaceRuntime()
        host.applyHostSnapshot(PluginHostSnapshot.fetch(from: notes), peer: notes)
        host.attach(store: self)
        return host
    }
}
