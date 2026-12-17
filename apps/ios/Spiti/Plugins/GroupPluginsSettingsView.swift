import NotesPeer
import SwiftUI

/// Native `Form` + `Section` + `Toggle` + `NavigationLink` screen for managing
/// compiled plugins and synced mount points per group (`Personal` vs `Household`).
struct GroupPluginsSettingsView: View {
    @ObservedObject var pluginHost: SpitiPluginHost
    @State private var errorMessage: String?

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
                        NavigationLink {
                            Form {
                                Section("Mount Binding") {
                                    LabeledContent("ID", value: mount.id)
                                    LabeledContent("Plugin", value: mount.pluginId)
                                    if let mp = mount.mountPath {
                                        LabeledContent("Path", value: mp)
                                    }
                                    if let pat = mount.pattern {
                                        LabeledContent("Pattern", value: pat)
                                    }
                                    LabeledContent("Options", value: mount.optionsJson)
                                }
                                Section {
                                    Button("Remove Mount", role: .destructive) {
                                        do {
                                            try pluginHost.removeMount(id: mount.id)
                                            errorMessage = nil
                                        } catch {
                                            errorMessage = error.localizedDescription
                                        }
                                    }
                                }
                            }
                            .navigationTitle(mount.id)
                        } label: {
                            LabeledContent(
                                mount.mountPath ?? mount.pattern ?? mount.id,
                                value: mount.pluginId
                            )
                        }
                    }
                }
            }
        }
        .navigationTitle("Plugins")
    }
}
