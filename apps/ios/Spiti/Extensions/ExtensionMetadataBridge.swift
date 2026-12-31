import Foundation
import SpitiExtensionPoints
import SpitiCore

/// Owns computed-property module lifecycles, incremental binding diffs, and `MetadataSink` routing.
@MainActor
final class ExtensionMetadataBridge {
    private var activeModuleIDs: Set<String> = []
    private var metadataByModule: [String: [String: [PathMetadataField]]] = [:]
    private var lastBindingsByModuleKey: [String: [String: [String: String]]] = [:]

    func makeSink(for moduleID: String, store: WorkspaceStore?) -> MetadataSink {
        MetadataSink { [weak self, weak store] update in
            guard let self, let store else { return }
            switch update {
            case .replace(let byLogicalPath):
                let byStoragePath = self.mapFieldsByStoragePath(
                    moduleID: moduleID,
                    byLogicalPath: byLogicalPath,
                    catalog: store.pathCatalog
                )
                self.metadataByModule[moduleID] = byStoragePath.isEmpty ? nil : byStoragePath
                store.replacePluginMetadata(pluginID: moduleID, byStoragePath: byStoragePath)

            case .patch(let upserts, let removals):
                var storageUpserts: [String: [PathMetadataField]] = [:]
                storageUpserts.reserveCapacity(upserts.count)
                var storageRemovals = Set<String>()
                storageRemovals.reserveCapacity(removals.count)

                for (logicalPath, fields) in upserts {
                    guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) else {
                        continue
                    }
                    let mapped = Self.normalizeFields(fields, moduleID: moduleID)
                    if mapped.isEmpty {
                        storageRemovals.insert(storagePath)
                    } else {
                        storageUpserts[storagePath] = mapped
                    }
                }
                for logicalPath in removals {
                    if let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
                       storageUpserts[storagePath] == nil {
                        storageRemovals.insert(storagePath)
                    }
                }

                guard !storageUpserts.isEmpty || !storageRemovals.isEmpty else { return }
                var existing = self.metadataByModule[moduleID] ?? [:]
                for path in storageRemovals {
                    existing.removeValue(forKey: path)
                }
                for (path, fields) in storageUpserts {
                    existing[path] = fields
                }
                self.metadataByModule[moduleID] = existing.isEmpty ? nil : existing
                store.patchPluginMetadata(
                    pluginID: moduleID,
                    upserts: storageUpserts,
                    removals: storageRemovals
                )
            }
        }
    }

    func syncLifecycle(
        providers: [ChromeRegistry.ComputedPropertyProvider],
        workspace: any WorkspaceService,
        store: WorkspaceStore?
    ) {
        let isEnabled = store?.notes != nil
        for provider in providers {
            let moduleID = provider.moduleID
            let wasActive = activeModuleIDs.contains(moduleID)
            let sink = makeSink(for: moduleID, store: store)
            if isEnabled {
                guard !wasActive else { continue }
                activeModuleIDs.insert(moduleID)
                var bindingsByKey: [String: [String: String]] = [:]
                for key in provider.observedKeys {
                    bindingsByKey[key] = bindingsMap(propertyKey: key, workspace: workspace)
                }
                lastBindingsByModuleKey[moduleID] = bindingsByKey
                provider.onEvent(.activated(bindingsByKey: bindingsByKey), sink)
            } else if wasActive {
                activeModuleIDs.remove(moduleID)
                lastBindingsByModuleKey.removeValue(forKey: moduleID)
                provider.onEvent(.deactivated, sink)
                metadataByModule.removeValue(forKey: moduleID)
                store?.replacePluginMetadata(pluginID: moduleID, byStoragePath: [:])
            }
        }
    }

    func notifyBindingsDidChange(
        providers: [ChromeRegistry.ComputedPropertyProvider],
        workspace: any WorkspaceService,
        store: WorkspaceStore?
    ) {
        guard store?.notes != nil else {
            syncLifecycle(providers: providers, workspace: workspace, store: store)
            return
        }

        for provider in providers {
            let moduleID = provider.moduleID
            let sink = makeSink(for: moduleID, store: store)
            if !activeModuleIDs.contains(moduleID) {
                activeModuleIDs.insert(moduleID)
                var bindingsByKey: [String: [String: String]] = [:]
                for key in provider.observedKeys {
                    bindingsByKey[key] = bindingsMap(propertyKey: key, workspace: workspace)
                }
                lastBindingsByModuleKey[moduleID] = bindingsByKey
                provider.onEvent(.activated(bindingsByKey: bindingsByKey), sink)
                continue
            }
            let watchedKeys = provider.observedKeys
            guard !watchedKeys.isEmpty else { continue }
            var previousByKey = lastBindingsByModuleKey[moduleID] ?? [:]
            for key in watchedKeys.sorted() {
                let nextMap = bindingsMap(propertyKey: key, workspace: workspace)
                let prevMap = previousByKey[key] ?? [:]
                guard nextMap != prevMap else { continue }
                var upserts: [String: String] = [:]
                var removals = Set<String>()
                for (path, value) in nextMap where prevMap[path] != value {
                    upserts[path] = value
                }
                for path in prevMap.keys where nextMap[path] == nil {
                    removals.insert(path)
                }
                previousByKey[key] = nextMap
                lastBindingsByModuleKey[moduleID] = previousByKey
                provider.onEvent(.bindingsChanged(propertyKey: key, upserts: upserts, removals: removals), sink)
            }
        }
    }

    func notifyLocalConfigChanged(
        providers: [ChromeRegistry.ComputedPropertyProvider],
        store: WorkspaceStore?
    ) {
        guard store?.notes != nil else { return }
        for provider in providers {
            guard activeModuleIDs.contains(provider.moduleID) else { continue }
            provider.onEvent(.localConfigChanged, makeSink(for: provider.moduleID, store: store))
        }
    }

    func clearAllMetadata(store: WorkspaceStore?) {
        for moduleID in metadataByModule.keys {
            store?.replacePluginMetadata(pluginID: moduleID, byStoragePath: [:])
        }
        metadataByModule.removeAll()
    }

    func shutdown(
        providers: [ChromeRegistry.ComputedPropertyProvider],
        store: WorkspaceStore?
    ) {
        for provider in providers {
            if activeModuleIDs.remove(provider.moduleID) != nil {
                provider.onEvent(.deactivated, makeSink(for: provider.moduleID, store: store))
            }
        }
        metadataByModule.removeAll()
        lastBindingsByModuleKey.removeAll()
    }

    private func bindingsMap(propertyKey: String, workspace: any WorkspaceService) -> [String: String] {
        Dictionary(
            workspace.noteBindings(propertyKey: propertyKey).map { ($0.logicalPath, $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func mapFieldsByStoragePath(
        moduleID: String,
        byLogicalPath: [String: [NoteMetadataField]],
        catalog: LogicalPathCatalog
    ) -> [String: [PathMetadataField]] {
        var byStoragePath: [String: [PathMetadataField]] = [:]
        byStoragePath.reserveCapacity(byLogicalPath.count)
        for (logicalPath, fields) in byLogicalPath {
            guard let storagePath = catalog.resolveStoragePath(forLogical: logicalPath) else {
                continue
            }
            let mapped = Self.normalizeFields(fields, moduleID: moduleID)
            if !mapped.isEmpty {
                byStoragePath[storagePath] = mapped
            }
        }
        return byStoragePath
    }

    private static func normalizeFields(
        _ fields: [NoteMetadataField],
        moduleID: String
    ) -> [PathMetadataField] {
        fields.compactMap { field -> PathMetadataField? in
            let trimmedKey = field.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedValue = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty, !trimmedValue.isEmpty else { return nil }
            return PathMetadataField(
                key: trimmedKey,
                label: field.label.isEmpty ? trimmedKey : field.label,
                value: .text(trimmedValue),
                isReadOnly: true,
                source: .plugin(moduleID)
            )
        }
    }
}
