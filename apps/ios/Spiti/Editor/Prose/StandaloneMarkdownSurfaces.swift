import NotesPeer
import SpitiMarkdown
import SpitiExtensionPoints
import SwiftUI
import UIKit
import SpitiCore

struct PluginMarkdownComposerView: View {
    let store: WorkspaceStore
    let storagePath: String
    @Binding var text: String
    let placeholder: String
    let session: MarkdownComposerSession
    let autoFocus: Bool
    let showsFormattingToolbar: Bool
    let onFocusChanged: (Bool) -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.extensionNavigation) private var pluginNavigation
    @State private var action: SegmentedProseAction = .none

    var body: some View {
        SegmentedProseTextView(
            markdown: $text,
            actionTrigger: $action,
            isEditable: true,
            accentUIColor: .label,
            requestFocusToken: autoFocus ? 1 : 0,
            workspaceRevisionTick: store.linkMetadataTick,
            linkPresentationRevision: store.pluginHost.linkPresentationInvalidator.revision,
            resolveLinkPresentation: { store.linkPresentation(for: $0, from: storagePath) },
            onFocusChanged: onFocusChanged,
            onActiveStateChanged: { _ in },
            onOpenLink: openLink,
            onOpenTag: { _ in },
            onPromoteLine: { _ in nil },
            onSpawnChecklist: nil,
            onAttach: { _ in },
            onInsertAttachments: { _, _, _ in },
            onBackspaceAtStart: { false },
            requestedSourceSelection: session.restoredSelection,
            roster: store.roster,
            autocompleteItems: { SegmentedAutocompleteItem.items(for: $0, store: store, currentPath: storagePath) },
            composerSession: session,
            composerAccessibilityLabel: placeholder,
            showsNativeFormattingToolbar: showsFormattingToolbar
        )
        .frame(minHeight: 44)
        .overlay(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.primary)
                    .padding(.top, 8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(placeholder)
    }

    private func openLink(_ target: String) {
        let navigation: any NavigationService = (pluginNavigation is NoopNavigationService)
            ? store.pluginHost.navigation
            : pluginNavigation
        WorkspaceNavigator.openWorkspaceLink(
            target,
            from: storagePath,
            store: store,
            pluginNavigation: navigation,
            openURL: openURL,
            onOpenNote: { path, disposition in
                navigation.openPath(store.pathCatalog.logicalPath(forStorage: path), disposition: disposition)
            }
        )
    }
}

extension SegmentedProseTextView {
    init(
        readOnlyMarkdown: String,
        accentUIColor: UIColor,
        appearance: AppearanceSettings = .default,
        workspaceRevisionTick: Int = 0,
        linkPresentationRevision: Int = 0,
        liveMarkers: [LiveCollaboratorMarker] = [],
        liveHighlights: [AuthoredRange] = [],
        roster: HouseholdRoster? = nil,
        resolveLinkPresentation: @escaping (String) -> LinkPresentation? = { _ in nil },
        onOpenLink: @escaping (String) -> Void = { _ in },
        onOpenTag: @escaping (String) -> Void = { _ in }
    ) {
        self.init(
            markdown: .constant(readOnlyMarkdown),
            actionTrigger: .constant(.none),
            isEditable: false,
            accentUIColor: accentUIColor,
            appearance: appearance,
            requestFocusToken: 0,
            workspaceRevisionTick: workspaceRevisionTick,
            linkPresentationRevision: linkPresentationRevision,
            resolveLinkPresentation: resolveLinkPresentation,
            onFocusChanged: { _ in },
            onActiveStateChanged: { _ in },
            onOpenLink: onOpenLink,
            onOpenTag: onOpenTag,
            onPromoteLine: { _ in nil },
            onSpawnChecklist: nil,
            onAttach: { _ in },
            onInsertAttachments: { _, _, _ in },
            onBackspaceAtStart: { false },
            liveMarkers: liveMarkers,
            liveHighlights: liveHighlights,
            roster: roster
        )
    }
}
