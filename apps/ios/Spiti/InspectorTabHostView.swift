import SwiftUI
import UIKit

struct InspectorTabHostView: View {
    @ObservedObject var store: WorkspaceStore
    let logicalPath: String
    let storagePath: String
    let source: String
    let isContact: Bool
    let allowsArchiving: Bool
    let pageIcon: String?
    let pageIconImage: UIImage?
    let isSheetPresentation: Bool
    @Binding var selectedTabID: String
    let onSaveIcon: (String?) throws -> Void
    let onChange: (WorkspacePropertyMutation) throws -> NotePropertiesView.ChangeReceipt
    let onDismiss: () -> Void
    @State private var pathMetadataSignalRevision: UInt64 = 0

    var body: some View {
        let _ = pathMetadataSignalRevision
        let pluginTabs = store.pluginHost.inspectorTabs(for: logicalPath)
        let activeTab = selectedTabID == "info"
            ? nil
            : pluginTabs.first(where: { $0.id == selectedTabID })
        let content = VStack(spacing: 0) {
            if !pluginTabs.isEmpty {
                Picker("Inspector", selection: $selectedTabID) {
                    Text("Info").tag("info")
                    ForEach(pluginTabs) { tab in
                        Text(tab.title).tag(tab.id)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
            }
            if let activeTab {
                activeTab.content
            } else {
                NotePropertiesInspectorView(
                    source: source,
                    roster: store.roster,
                    isContact: isContact,
                    allowsArchiving: allowsArchiving,
                    pageIcon: pageIcon,
                    pageIconImage: pageIconImage,
                    workspacePropertyKeys: store.linkMetadataAllPropertyKeys,
                    hiddenEditablePropertyKeys: store.pluginHost.pluginOwnedPropertyKeys,
                    propertyRegistry: store.propertyRegistry,
                    workspacePaths: store.allLogicalPaths,
                    readOnlyMetadataFields: store.readOnlyMetadataFields(for: storagePath),
                    isSheetPresentation: false,
                    onChangePropertyType: { key, type in
                        try? store.setPropertyType(type, forKey: key)
                    },
                    onOpenPath: nil,
                    onSaveIcon: onSaveIcon,
                    onChange: onChange,
                    onDismiss: onDismiss
                )
            }
        }

        if isSheetPresentation {
            NavigationStack {
                content
                    .navigationTitle(activeTab?.title ?? "Info")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done", action: onDismiss)
                        }
                    }
            }
            .onReceive(store.livePropertySignalBus.publisher(forPath: storagePath)) {
                pathMetadataSignalRevision &+= 1
            }
        } else {
            content
                .onReceive(store.livePropertySignalBus.publisher(forPath: storagePath)) {
                    pathMetadataSignalRevision &+= 1
                }
        }
    }
}
