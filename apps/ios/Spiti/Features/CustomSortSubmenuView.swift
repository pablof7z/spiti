import SwiftUI
import SpitiCore

/// Option shown in a Custom Sort submenu or secondary tie-breaker picker.
struct CustomSortKeyOption: Identifiable, Hashable {
    let key: SortKey
    let label: String
    let isPlugin: Bool

    var id: String { key.wireKey }

    @MainActor
    static func availableOptions(
        index: WorkspaceIndex,
        pluginHost: SpitiExtensionHost
    ) -> [CustomSortKeyOption] {
        var seen = Set<String>()
        var options: [CustomSortKeyOption] = []

        // Plugin-computed virtual attributes first
        for descriptor in pluginHost.computedPropertyDescriptors {
            let canonical = SortKey.canonicalPropertyKey(descriptor.key)
            guard !canonical.isEmpty, seen.insert(canonical).inserted else { continue }
            options.append(
                CustomSortKeyOption(
                    key: .property(canonical),
                    label: descriptor.label,
                    isPlugin: true
                )
            )
        }

        // Persisted plugin-owned property descriptors
        for descriptor in pluginHost.persistedPluginPropertyDescriptors {
            let canonical = SortKey.canonicalPropertyKey(descriptor.key)
            guard !canonical.isEmpty, seen.insert(canonical).inserted else { continue }
            options.append(
                CustomSortKeyOption(
                    key: .property(canonical),
                    label: descriptor.label.isEmpty ? descriptor.key : descriptor.label,
                    isPlugin: true
                )
            )
        }

        // Frontmatter property keys discovered in the workspace index
        for rawKey in index.allPropertyKeys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let canonical = SortKey.canonicalPropertyKey(rawKey)
            guard !canonical.isEmpty, seen.insert(canonical).inserted else { continue }
            options.append(
                CustomSortKeyOption(
                    key: .property(canonical),
                    label: rawKey,
                    isPlugin: false
                )
            )
        }

        return options
    }
}

extension WorkspaceStore {
    var availableCustomSortOptions: [CustomSortKeyOption] {
        CustomSortKeyOption.availableOptions(index: index, pluginHost: pluginHost)
    }
}

/// Reusable "Custom Sort" submenu that plugs into View, Search, and Folder sort menus.
/// Keeps top-level menus uncluttered while exposing frontmatter properties, plugin-computed
/// properties, and optional secondary tie-breaker clauses.
struct CustomSortSubmenu: View {
    let currentSort: SortSpec
    let standardKeys: [SortKey]
    let propertyOptions: [CustomSortKeyOption]
    let onSelectSort: (SortSpec) -> Void

    var body: some View {
        Menu {
            if !propertyOptions.isEmpty {
                let pluginOptions = propertyOptions.filter(\.isPlugin)
                let frontmatterOptions = propertyOptions.filter { !$0.isPlugin }

                if !pluginOptions.isEmpty {
                    Section("Plugin Properties") {
                        ForEach(pluginOptions) { option in
                            propertyButton(option)
                        }
                    }
                }

                if !frontmatterOptions.isEmpty {
                    Section("Properties") {
                        ForEach(frontmatterOptions) { option in
                            propertyButton(option)
                        }
                    }
                }
            }

            Section("Presence") {
                Button {
                    selectPrimary(.lastPresence)
                } label: {
                    if currentSort.primary.key == .lastPresence {
                        Label(SortKey.lastPresence.label, systemImage: currentSort.primary.direction.systemImage)
                    } else {
                        Text(SortKey.lastPresence.label)
                    }
                }
            }

            Menu("Then By (Tie-Breaker)") {
                Button {
                    onSelectSort(currentSort.withSecondary(nil))
                } label: {
                    if currentSort.secondary == nil {
                        Label("None (Name)", systemImage: "checkmark")
                    } else {
                        Text("None (Name)")
                    }
                }

                Divider()

                ForEach(standardKeys.filter { $0 != currentSort.primary.key }) { key in
                    Button {
                        if let existing = currentSort.secondary, existing.key == key {
                            onSelectSort(currentSort.withSecondary(SortClause(key: key, direction: existing.direction.toggled)))
                        } else {
                            onSelectSort(currentSort.withSecondary(SortClause(key: key, direction: key.defaultDirection)))
                        }
                    } label: {
                        if let existing = currentSort.secondary, existing.key == key {
                            Label(key.label, systemImage: existing.direction.systemImage)
                        } else {
                            Text(key.label)
                        }
                    }
                }

                if !propertyOptions.isEmpty {
                    Divider()
                    ForEach(propertyOptions.filter { $0.key != currentSort.primary.key }) { option in
                        Button {
                            if let existing = currentSort.secondary, existing.key == option.key {
                                onSelectSort(currentSort.withSecondary(SortClause(key: option.key, direction: existing.direction.toggled)))
                            } else {
                                onSelectSort(currentSort.withSecondary(SortClause(key: option.key, direction: option.key.defaultDirection)))
                            }
                        } label: {
                            if let existing = currentSort.secondary, existing.key == option.key {
                                Label(option.label, systemImage: existing.direction.systemImage)
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                }
            }
        } label: {
            if currentSort.isCustom {
                Label("Custom Sort: \(currentSort.shortSummary)", systemImage: "line.3.horizontal.decrease.circle.fill")
            } else {
                Label("Custom Sort…", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
    }

    private func propertyButton(_ option: CustomSortKeyOption) -> some View {
        Button {
            selectPrimary(option.key)
        } label: {
            if currentSort.primary.key == option.key {
                Label(option.label, systemImage: currentSort.primary.direction.systemImage)
            } else {
                Text(option.label)
            }
        }
    }

    private func selectPrimary(_ key: SortKey) {
        if currentSort.primary.key == key {
            var next = currentSort
            next.direction = currentSort.direction.toggled
            onSelectSort(next)
        } else {
            var next = currentSort.withPrimary(key, direction: key.defaultDirection)
            if let secondary = currentSort.secondary, secondary.key != key {
                next = next.withSecondary(secondary)
            }
            onSelectSort(next)
        }
    }
}
