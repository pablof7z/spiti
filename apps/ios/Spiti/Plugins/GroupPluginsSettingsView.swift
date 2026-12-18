import NotesPeer
import SpitiPluginKit
import SwiftUI

/// Native `Form` + `Section` + `Toggle` + `NavigationLink` screen for managing
/// compiled plugins and synced mount points per group (`Personal` vs `Household`).
struct GroupPluginsSettingsView: View {
    @ObservedObject var pluginHost: SpitiPluginHost
    @State private var errorMessage: String?
    @State private var editingMount: PluginMountBinding?
    @State private var creatingForPluginID: String?

    var body: some View {
        Form {
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }

            Section("Compiled Plugins") {
                if pluginHost.compiledDescriptors.isEmpty {
                    Text("No plugins compiled into this build.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(pluginHost.compiledDescriptors, id: \.id) { descriptor in
                        Toggle(
                            descriptor.displayName,
                            isOn: Binding(
                                get: { pluginHost.enabledPluginIDs.contains(descriptor.id) },
                                set: { enabled in
                                    do {
                                        try pluginHost.setPluginEnabled(descriptor.id, enabled: enabled)
                                        errorMessage = nil
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                }
                            )
                        )
                    }
                }
            }

            Section("Mounted Paths") {
                if pluginHost.mounts.isEmpty {
                    Text("No virtual path mounts configured in this group.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(pluginHost.mounts, id: \.id) { mount in
                        let binding = PluginMountBinding(
                            id: mount.id,
                            pluginID: mount.pluginId,
                            mountPath: mount.mountPath,
                            pattern: mount.pattern,
                            optionsJSON: mount.optionsJson
                        )
                        if pluginHost.makeMountEditorView(
                            for: mount.pluginId,
                            binding: binding,
                            suggestedMountPath: mount.mountPath,
                            onSave: { _ in },
                            onCancel: {}
                        ) != nil {
                            Button {
                                editingMount = binding
                            } label: {
                                LabeledContent(
                                    mount.mountPath ?? mount.pattern ?? mount.id,
                                    value: pluginHost.displayName(for: mount.pluginId)
                                )
                            }
                            .foregroundStyle(.primary)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Remove", role: .destructive) {
                                    removeMount(id: mount.id)
                                }
                            }
                        } else {
                            NavigationLink {
                                Form {
                                    Section("Mount Binding") {
                                        LabeledContent("ID", value: mount.id)
                                        LabeledContent("Plugin", value: pluginHost.displayName(for: mount.pluginId))
                                        if let mp = mount.mountPath {
                                            LabeledContent("Path", value: mp)
                                        }
                                        if let pat = mount.pattern {
                                            LabeledContent("Pattern", value: pat)
                                        }
                                    }
                                    Section {
                                        Button("Remove Mount", role: .destructive) {
                                            removeMount(id: mount.id)
                                        }
                                    }
                                }
                                .navigationTitle(mount.id)
                            } label: {
                                LabeledContent(
                                    mount.mountPath ?? mount.pattern ?? mount.id,
                                    value: pluginHost.displayName(for: mount.pluginId)
                                )
                            }
                        }
                    }
                }

                ForEach(pluginHost.enabledUIPlugins, id: \.pluginID) { plugin in
                    if pluginHost.makeMountEditorView(
                        for: plugin.pluginID,
                        binding: nil,
                        suggestedMountPath: nil,
                        onSave: { _ in },
                        onCancel: {}
                    ) != nil {
                        Button("Add \(plugin.displayName) Mount…", systemImage: "plus") {
                            creatingForPluginID = plugin.pluginID
                        }
                    }
                }
            }
        }
        .navigationTitle("Plugins")
        .sheet(item: $editingMount) { binding in
            if let editor = pluginHost.makeMountEditorView(
                for: binding.pluginID,
                binding: binding,
                suggestedMountPath: binding.mountPath,
                onSave: { updated in
                    try pluginHost.upsertMount(updated)
                    editingMount = nil
                    errorMessage = nil
                },
                onCancel: {
                    editingMount = nil
                }
            ) {
                NavigationStack {
                    editor
                        .toolbar {
                            ToolbarItem(placement: .bottomBar) {
                                Button("Remove Mount", role: .destructive) {
                                    removeMount(id: binding.id)
                                    editingMount = nil
                                }
                            }
                        }
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { creatingForPluginID != nil },
                set: { if !$0 { creatingForPluginID = nil } }
            )
        ) {
            if let pluginID = creatingForPluginID,
               let editor = pluginHost.makeMountEditorView(
                   for: pluginID,
                   binding: nil,
                   suggestedMountPath: "/\(pluginID)",
                   onSave: { created in
                       try pluginHost.upsertMount(created)
                       creatingForPluginID = nil
                       errorMessage = nil
                   },
                   onCancel: {
                       creatingForPluginID = nil
                   }
               ) {
                NavigationStack {
                    editor
                }
            }
        }
    }

    private func removeMount(id: String) {
        do {
            try pluginHost.removeMount(id: id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
