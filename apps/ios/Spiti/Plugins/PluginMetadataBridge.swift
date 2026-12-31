import Foundation
import SpitiExtensionPoints
import SpitiPluginKit

/// Owns computed-property plugin lifecycles, incremental binding diffs, and `PluginMetadataSink` routing.
@MainActor
final class PluginMetadataBridge {
    private var activePluginIDs: Set<String> = []
    private var metadataByPlugin: [String: [String: [PathMetadataField]]] = [:]
    private var lastBindingsByPluginKey: [String: [String: [String: String]]] = [:]

    func makeSink(for pluginID: String, store: WorkspaceStore?) -> PluginMetadataSink {
        PluginMetadataSink { [weak self, weak store] update in
            guard let self, let store else { return }
            switch update {
            case .replace(let byLogicalPath):
                let byStoragePath = self.mapFieldsByStoragePath(
                    pluginID: pluginID,
                    byLogicalPath: byLogicalPath,
                    catalog: store.pathCatalog
                )
                self.metadataByPlugin[pluginID] = byStoragePath.isEmpty ? nil : byStoragePath
                store.replacePluginMetadata(pluginID: pluginID, byStoragePath: byStoragePath)

            case .patch(let upserts, let removals):
                var storageUpserts: [String: [PathMetadataField]] = [:]
                storageUpserts.reserveCapacity(upserts.count)
                var storageRemovals = Set<String>()
                storageRemovals.reserveCapacity(removals.count)

                for (logicalPath, fields) in upserts {
                    guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) else {
                        continue
                    }
                    let mapped = Self.normalizeFields(fields, pluginID: pluginID)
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
                var existing = self.metadataByPlugin[pluginID] ?? [:]
                for path in storageRemovals {
                    existing.removeValue(forKey: path)
                }
                for (path, fields) in storageUpserts {
                    existing[path] = fields
                }
                self.metadataByPlugin[pluginID] = existing.isEmpty ? nil : existing
                store.patchPluginMetadata(
                    pluginID: pluginID,
                    upserts: storageUpserts,
                    removals: storageRemovals
                )
            }
        }
    }

    func makeExtensionSink(for moduleID: String, store: WorkspaceStore?) -> MetadataSink {
        let pluginSink = makeSink(for: moduleID, store: store)
        return MetadataSink { update in
            switch update {
            case .replace(let byLogicalPath):
                let mapped = byLogicalPath.mapValues { fields in
                    fields.map { PluginNoteMetadataField(key: $0.key, label: $0.label, value: $0.value) }
                }
                pluginSink.replaceMetadata(byLogicalPath: mapped)
            case .patch(let upserts, let removals):
                let mapped = upserts.mapValues { fields in
                    fields.map { PluginNoteMetadataField(key: $0.key, label: $0.label, value: $0.value) }
                }
                pluginSink.patchMetadata(upserts: mapped, removals: removals)
            }
        }
    }

    func syncLifecycle(
        plugins: [any SpitiUIPlugin],
        extensionProviders: [ChromeRegistry.ComputedPropertyProvider] = [],
        context: any PluginHostContext,
        store: WorkspaceStore?
    ) {
        let isEnabled = store?.notes != nil
        for provider in extensionProviders {
            let moduleID = provider.moduleID
            let wasActive = activePluginIDs.contains(moduleID)
            let sink = makeExtensionSink(for: moduleID, store: store)
            if isEnabled {
                guard !wasActive else { continue }
                activePluginIDs.insert(moduleID)
                var bindingsByKey: [String: [String: String]] = [:]
                for key in provider.observedKeys {
                    bindingsByKey[key] = bindingsMap(propertyKey: key, context: context)
                }
                lastBindingsByPluginKey[moduleID] = bindingsByKey
                provider.onEvent(.activated(bindingsByKey: bindingsByKey), sink)
            } else if wasActive {
                activePluginIDs.remove(moduleID)
                lastBindingsByPluginKey.removeValue(forKey: moduleID)
                provider.onEvent(.deactivated, sink)
                metadataByPlugin.removeValue(forKey: moduleID)
                store?.replacePluginMetadata(pluginID: moduleID, byStoragePath: [:])
            }
        }
        for plugin in plugins {
            guard let provider = plugin as? any PluginComputedPropertyProviding else { continue }
            let pluginID = plugin.pluginID
            let wasActive = activePluginIDs.contains(pluginID)
            let sink = makeSink(for: pluginID, store: store)

            if isEnabled {
                guard !wasActive else { continue }
                activePluginIDs.insert(pluginID)
                let bindingsByKey = collectBindings(for: provider, context: context)
                lastBindingsByPluginKey[pluginID] = bindingsByKey
                provider.onComputedMetadataEvent(
                    .activated(bindingsByKey: bindingsByKey),
                    context: context,
                    sink: sink
                )
            } else if wasActive {
                activePluginIDs.remove(pluginID)
                lastBindingsByPluginKey.removeValue(forKey: pluginID)
                provider.onComputedMetadataEvent(.deactivated, context: context, sink: sink)
                metadataByPlugin.removeValue(forKey: pluginID)
                store?.replacePluginMetadata(pluginID: pluginID, byStoragePath: [:])
            }
        }
    }

    func notifyBindingsDidChange(
        plugins: [any SpitiUIPlugin],
        extensionProviders: [ChromeRegistry.ComputedPropertyProvider] = [],
        context: any PluginHostContext,
        store: WorkspaceStore?
    ) {
        guard store?.notes != nil else {
            syncLifecycle(plugins: plugins, extensionProviders: extensionProviders, context: context, store: store)
            return
        }

        for provider in extensionProviders {
            let moduleID = provider.moduleID
            let sink = makeExtensionSink(for: moduleID, store: store)
            if !activePluginIDs.contains(moduleID) {
                activePluginIDs.insert(moduleID)
                var bindingsByKey: [String: [String: String]] = [:]
                for key in provider.observedKeys {
                    bindingsByKey[key] = bindingsMap(propertyKey: key, context: context)
                }
                lastBindingsByPluginKey[moduleID] = bindingsByKey
                provider.onEvent(.activated(bindingsByKey: bindingsByKey), sink)
                continue
            }
            let watchedKeys = provider.observedKeys
            guard !watchedKeys.isEmpty else { continue }
            var previousByKey = lastBindingsByPluginKey[moduleID] ?? [:]
            for key in watchedKeys.sorted() {
                let nextMap = bindingsMap(propertyKey: key, context: context)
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
                lastBindingsByPluginKey[moduleID] = previousByKey
                provider.onEvent(.bindingsChanged(propertyKey: key, upserts: upserts, removals: removals), sink)
            }
        }

        for plugin in plugins {
            guard let provider = plugin as? any PluginComputedPropertyProviding else { continue }
            let pluginID = plugin.pluginID
            let sink = makeSink(for: pluginID, store: store)

            if !activePluginIDs.contains(pluginID) {
                activePluginIDs.insert(pluginID)
                let bindingsByKey = collectBindings(for: provider, context: context)
                lastBindingsByPluginKey[pluginID] = bindingsByKey
                provider.onComputedMetadataEvent(
                    .activated(bindingsByKey: bindingsByKey),
                    context: context,
                    sink: sink
                )
                continue
            }

            let watchedKeys = provider.observedBindingPropertyKeys
            guard !watchedKeys.isEmpty else { continue }
            var previousByKey = lastBindingsByPluginKey[pluginID] ?? [:]

            for key in watchedKeys.sorted() {
                let nextMap = bindingsMap(propertyKey: key, context: context)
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
                lastBindingsByPluginKey[pluginID] = previousByKey
                provider.onComputedMetadataEvent(
                    .bindingsChanged(propertyKey: key, upserts: upserts, removals: removals),
                    context: context,
                    sink: sink
                )
            }
        }
    }

    func notifyLocalConfigChanged(
        plugins: [any SpitiUIPlugin],
        extensionProviders: [ChromeRegistry.ComputedPropertyProvider] = [],
        context: any PluginHostContext,
        store: WorkspaceStore?
    ) {
        guard store?.notes != nil else { return }
        for provider in extensionProviders {
            guard activePluginIDs.contains(provider.moduleID) else { continue }
            provider.onEvent(.localConfigChanged, makeExtensionSink(for: provider.moduleID, store: store))
        }
        for plugin in plugins {
            guard let provider = plugin as? any PluginComputedPropertyProviding else { continue }
            let pluginID = plugin.pluginID
            guard activePluginIDs.contains(pluginID) else { continue }
            let sink = makeSink(for: pluginID, store: store)
            provider.onComputedMetadataEvent(.localConfigChanged, context: context, sink: sink)
        }
    }

    func clearAllMetadata(store: WorkspaceStore?) {
        for pluginID in metadataByPlugin.keys {
            store?.replacePluginMetadata(pluginID: pluginID, byStoragePath: [:])
        }
        metadataByPlugin.removeAll()
    }

    func shutdown(
        plugins: [any SpitiUIPlugin],
        extensionProviders: [ChromeRegistry.ComputedPropertyProvider] = [],
        context: any PluginHostContext,
        store: WorkspaceStore?
    ) {
        for provider in extensionProviders {
            if activePluginIDs.remove(provider.moduleID) != nil {
                provider.onEvent(.deactivated, makeExtensionSink(for: provider.moduleID, store: store))
            }
        }
        for plugin in plugins {
            guard let provider = plugin as? any PluginComputedPropertyProviding else { continue }
            let pluginID = plugin.pluginID
            if activePluginIDs.remove(pluginID) != nil {
                provider.onComputedMetadataEvent(
                    .deactivated,
                    context: context,
                    sink: makeSink(for: pluginID, store: store)
                )
            }
        }
        metadataByPlugin.removeAll()
        lastBindingsByPluginKey.removeAll()
    }

    private func collectBindings(
        for provider: any PluginComputedPropertyProviding,
        context: any PluginHostContext
    ) -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        for key in provider.observedBindingPropertyKeys {
            result[key] = bindingsMap(propertyKey: key, context: context)
        }
        return result
    }

    private func bindingsMap(propertyKey: String, context: any PluginHostContext) -> [String: String] {
        Dictionary(
            context.workspace.noteBindings(propertyKey: propertyKey).map { ($0.logicalPath, $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func mapFieldsByStoragePath(
        pluginID: String,
        byLogicalPath: [String: [PluginNoteMetadataField]],
        catalog: LogicalPathCatalog
    ) -> [String: [PathMetadataField]] {
        var byStoragePath: [String: [PathMetadataField]] = [:]
        byStoragePath.reserveCapacity(byLogicalPath.count)
        for (logicalPath, fields) in byLogicalPath {
            guard let storagePath = catalog.resolveStoragePath(forLogical: logicalPath) else {
                continue
            }
            let mapped = Self.normalizeFields(fields, pluginID: pluginID)
            if !mapped.isEmpty {
                byStoragePath[storagePath] = mapped
            }
        }
        return byStoragePath
    }

    private static func normalizeFields(
        _ fields: [PluginNoteMetadataField],
        pluginID: String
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
                source: .plugin(pluginID)
            )
        }
    }
}
