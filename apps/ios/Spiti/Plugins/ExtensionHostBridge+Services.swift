import Combine
import Foundation
import NotesPeer
import SpitiExtensionPoints
import SpitiPluginKit
import SwiftUI

// MARK: - EditorService & StoreService Bridges

@MainActor
final class ExtensionEditorServiceBridge: SpitiExtensionPoints.EditorService {
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    var currentSelection: SpitiExtensionPoints.EditorSelection? {
        host?.editor.currentSelection.map(ExtensionHostConversions.toExtensionSelection)
    }

    var currentUserName: String {
        host?.editor.currentUserName ?? ""
    }

    func selection(in origin: SpitiExtensionPoints.EditorOrigin, logicalPath: String) -> SpitiExtensionPoints.EditorSelection? {
        host?.editor
            .selection(in: PluginEditorOrigin(registrationID: origin.registrationID), logicalPath: logicalPath)
            .map(ExtensionHostConversions.toExtensionSelection)
    }

    func editorToolbarMode(for logicalPath: String) -> ScopedID? {
        host?.editor.editorToolbarMode(for: logicalPath).map { ScopedID(moduleID: $0.pluginID, id: $0.id) }
    }

    func setEditorToolbarMode(_ mode: ScopedID?, logicalPath: String) {
        let pluginMode = mode.map { PluginScopedID(pluginID: $0.moduleID, id: $0.id) }
        host?.editor.setEditorToolbarMode(pluginMode, logicalPath: logicalPath)
    }

    func invalidateEditorToolbar() {
        host?.editor.invalidateEditorToolbar()
    }

    func invalidateDecorations(for logicalPath: String) {
        host?.extensionHostAdapter.invalidateEditorDecorations(for: logicalPath)
        host?.editor.invalidateDecorations(for: logicalPath)
    }

    func invalidateAnchoredBlocks(for logicalPath: String) {
        host?.extensionHostAdapter.invalidateAnchoredBlocks(for: logicalPath)
        host?.invalidateAnchoredBlocks(for: logicalPath)
    }

    func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool) {
        host?.editor.scrollToSourceRange(logicalPath: logicalPath, range: range, pulseHighlight: pulseHighlight)
    }

    func revealDecoration(
        _ key: ScopedID,
        range: Range<Int>,
        in origin: SpitiExtensionPoints.EditorOrigin,
        logicalPath: String
    ) -> Bool {
        host?.editor.revealDecoration(
            PluginScopedID(pluginID: key.moduleID, id: key.id),
            range: range,
            in: PluginEditorOrigin(registrationID: origin.registrationID),
            logicalPath: logicalPath
        ) ?? false
    }

    func focusEditorDecoration(
        _ key: ScopedID,
        in origin: SpitiExtensionPoints.EditorOrigin,
        logicalPath: String
    ) {
        host?.editor.focusEditorDecoration(
            PluginScopedID(pluginID: key.moduleID, id: key.id),
            in: PluginEditorOrigin(registrationID: origin.registrationID),
            logicalPath: logicalPath
        )
    }

    func focusAnchoredBlock(
        _ key: ScopedID,
        in origin: SpitiExtensionPoints.EditorOrigin,
        logicalPath: String
    ) -> Bool {
        guard let host,
              !host.isHostShutDown,
              let binding = host.editorBinding(
                  in: PluginEditorOrigin(registrationID: origin.registrationID),
                  logicalPath: logicalPath
              ),
              binding.canUseSourceOffsets() else {
            return false
        }
        return binding.handleCommand(.focusAnchoredBlock(PluginScopedID(pluginID: key.moduleID, id: key.id)))
    }

    @discardableResult
    func presentEditorOverlay(
        _ overlay: SpitiExtensionPoints.EditorOverlay,
        from selection: SpitiExtensionPoints.EditorSelection,
        onDismiss: (@MainActor () -> Void)?
    ) -> Bool {
        let pluginOverlay = PluginEditorOverlay(
            id: overlay.id,
            pluginID: overlay.moduleID,
            logicalPath: overlay.logicalPath,
            anchorRange: overlay.anchorRange,
            invocationID: overlay.invocationID,
            passagePreview: overlay.passagePreview
        )
        return host?.editor.presentEditorOverlay(
            pluginOverlay,
            from: ExtensionHostConversions.toPluginSelection(selection),
            onDismiss: onDismiss
        ) ?? false
    }

    func markdownComposer(
        text: Binding<String>,
        placeholder: String,
        logicalPath: String,
        session: SpitiExtensionPoints.MarkdownComposerSession,
        autoFocus: Bool,
        showsFormattingToolbar: Bool,
        onFocusChanged: @escaping (Bool) -> Void
    ) -> AnyView {
        guard let host else { return AnyView(EmptyView()) }
        let pluginSession = bridgedComposerSession(for: session)
        return host.editor.markdownComposer(
            text: text,
            placeholder: placeholder,
            logicalPath: logicalPath,
            session: pluginSession,
            autoFocus: autoFocus,
            showsFormattingToolbar: showsFormattingToolbar,
            onFocusChanged: onFocusChanged
        )
    }

    private var bridgedSessions: [ObjectIdentifier: WeakSessionBridge] = [:]

    private struct WeakSessionBridge {
        weak var source: SpitiExtensionPoints.MarkdownComposerSession?
        let target: PluginMarkdownComposerSession
    }

    private func bridgedComposerSession(
        for session: SpitiExtensionPoints.MarkdownComposerSession
    ) -> PluginMarkdownComposerSession {
        let key = ObjectIdentifier(session)
        if let existing = bridgedSessions[key], existing.source === session {
            return existing.target
        }
        bridgedSessions = bridgedSessions.filter { $0.value.source != nil }
        let pluginSession = PluginMarkdownComposerSession()
        let bridgeID = UUID()
        session.attach(
            id: bridgeID,
            capture: {
                pluginSession.retire()
                return pluginSession.recovery.map {
                    SpitiExtensionPoints.MarkdownComposerSession.Recovery(source: $0.source, selection: $0.selection)
                }
            },
            settle: {
                pluginSession.settleIfMounted()
            }
        )
        bridgedSessions[key] = WeakSessionBridge(source: session, target: pluginSession)
        return pluginSession
    }
}

@MainActor
final class ExtensionStoreServiceBridge: SpitiExtensionPoints.StoreService {
    private weak var host: SpitiPluginHost?
    let localStore: SpitiExtensionPoints.SpitiLocalStore

    init(host: SpitiPluginHost) {
        self.host = host
        self.localStore = SpitiExtensionPoints.SpitiLocalStore(
            defaults: .standard,
            secrets: ExtensionKeychainAdapter()
        )
    }

    func observeNoteReview(for logicalPath: String) -> SpitiExtensionPoints.NoteReviewObservation {
        guard let host else { return SpitiExtensionPoints.NoteReviewObservation() }
        let pluginObs = host.noteData.observeReview(for: logicalPath)
        var cancellable: AnyCancellable?
        let extObs = SpitiExtensionPoints.NoteReviewObservation(
            validate: { pluginObs.isCurrent },
            refresh: { await pluginObs.settle() },
            retire: {
                cancellable?.cancel()
                cancellable = nil
                pluginObs.end()
            }
        )
        extObs.publish(Self.mapStatus(pluginObs.status))
        cancellable = pluginObs.changes.sink { [weak extObs] status in
            extObs?.publish(Self.mapStatus(status))
        }
        return extObs
    }

    private static func mapStatus(
        _ status: PluginNoteReviewObservation.Status
    ) -> SpitiExtensionPoints.NoteReviewObservation.Status {
        switch status {
        case .loading:
            return .loading
        case .unavailable:
            return .unavailable
        case .admitted(let rev):
            return .admitted(NoteReviewRevision(document: rev.document, generation: rev.generation))
        }
    }
}

@MainActor
private final class ExtensionKeychainAdapter: SpitiExtensionPoints.SpitiSecretStorage {
    func load(forKey key: String) -> String? {
        SpitiPluginKit.SpitiLocalStore.shared.secret(forKey: key)
    }

    func save(_ value: String, forKey key: String) throws {
        try SpitiPluginKit.SpitiLocalStore.shared.setSecret(value, forKey: key)
    }

    func delete(forKey key: String) throws {
        try SpitiPluginKit.SpitiLocalStore.shared.setSecret(nil, forKey: key)
    }
}

// MARK: - Additional Conversions (Editor, Chrome, Mounts, Metadata)

extension ExtensionHostConversions {
    static func toExtensionSelection(_ s: PluginEditorSelection) -> SpitiExtensionPoints.EditorSelection {
        SpitiExtensionPoints.EditorSelection(
            logicalPath: s.logicalPath,
            utf16SourceRange: s.utf16SourceRange,
            selectedText: s.selectedText,
            origin: SpitiExtensionPoints.EditorOrigin(registrationID: s.origin?.registrationID ?? UUID()),
            displayedBody: s.displayedBody,
            bodyOffsetUTF16: s.bodyOffsetUTF16
        )
    }

    static func toPluginSelection(_ s: SpitiExtensionPoints.EditorSelection) -> PluginEditorSelection {
        PluginEditorSelection(
            logicalPath: s.logicalPath,
            utf16SourceRange: s.utf16SourceRange,
            selectedText: s.selectedText,
            origin: PluginEditorOrigin(registrationID: s.origin.registrationID),
            displayedBody: s.displayedBody,
            bodyOffsetUTF16: s.bodyOffsetUTF16
        )
    }

    static func toExtensionResourceKind(_ raw: String) -> SpitiExtensionPoints.ResourceKind {
        if raw == PluginResourceKind.note { return .note }
        if raw == "folder" { return .folder }
        return .virtual(raw)
    }

    static func toPluginDecoration(_ d: SpitiExtensionPoints.EditorDecoration) -> PluginEditorDecoration {
        let style: PluginEditorDecorationStyle
        switch d.style {
        case .highlight(let tone):
            style = .highlight(toPluginTone(tone))
        case .caretMarker(let tone):
            style = .caretMarker(toPluginTone(tone))
        }
        return PluginEditorDecoration(
            id: d.id,
            pluginID: d.moduleID,
            utf16SourceRange: d.utf16SourceRange,
            style: style,
            accessibilityLabel: d.accessibilityLabel,
            showsPreview: d.showsPreview,
            sourceBasis: d.sourceBasis.map { PluginEditorSourceBasis(markdown: $0.markdown) }
        )
    }

    private static func toPluginTone(_ tone: EditorDecorationTone) -> Color {
        switch tone {
        case .yellow: return .yellow
        case .secondary: return .secondary
        case .accent: return .accentColor
        }
    }

    static func toPluginToolbarDescriptor(_ d: EditorToolbarDescriptor) -> PluginEditorToolbarDescriptor {
        PluginEditorToolbarDescriptor(
            id: PluginScopedID(pluginID: d.id.moduleID, id: d.id.id),
            title: d.title,
            items: d.items.map { item in
                let kind: PluginEditorToolbarItem.Kind
                switch item.kind {
                case .action(let fn): kind = .action(fn)
                case .popover(let fn): kind = .popover(fn)
                }
                return PluginEditorToolbarItem(
                    id: item.id,
                    title: item.title,
                    systemImage: item.systemImage,
                    isSelected: item.isSelected,
                    isDisabled: item.isDisabled,
                    badgeText: item.badgeText,
                    kind: kind
                )
            }
        )
    }

    static func toPluginAnchoredBlock(_ scoped: ScopedAnchoredBlock) -> HostAnchoredBlock {
        let b = scoped.block
        return HostAnchoredBlock(
            id: PluginScopedID(pluginID: scoped.moduleID, id: b.id),
            block: PluginAnchoredBlock(
                id: b.id,
                utf16SourceRange: b.utf16SourceRange,
                sortOrder: b.sortOrder,
                contentVersion: b.contentVersion,
                acceptsFocus: b.acceptsFocus,
                sourceBasis: b.sourceBasis.map { PluginEditorSourceBasis(markdown: $0.markdown) }
            )
        )
    }

    static func toExtensionAnchoredBlockInput(_ input: PluginAnchoredBlockInput) -> AnchoredBlockInput {
        AnchoredBlockInput(
            blockID: input.blockID,
            noteLogicalPath: input.noteLogicalPath,
            utf16SourceRange: input.utf16SourceRange,
            contentVersion: input.contentVersion,
            isSelected: input.isSelected,
            isFocused: input.isFocused,
            allowsEditing: input.allowsEditing,
            focusRequest: input.focusRequest.map {
                BlockFocusRequest(direction: $0.edge == .start ? .down : .up)
            }
        )
    }

    @MainActor
    static func toExtensionBlockFocusActions(_ actions: PluginBlockFocusActions) -> BlockFocusActions {
        BlockFocusActions(
            claimFocus: actions.claimFocus,
            releaseFocus: actions.releaseFocus,
            exitFocus: { dir in
                actions.exitFocus(dir == .up ? .up : .down)
            },
            requestBlockSelection: actions.requestBlockSelection,
            reveal: actions.reveal
        )
    }

    static func toPluginMention(_ entity: SpitiExtensionPoints.MentionEntity) -> SpitiPluginKit.MentionEntity {
        SpitiPluginKit.MentionEntity(
            pluginID: entity.moduleID,
            entityID: entity.entityID,
            handle: entity.handle,
            displayName: entity.displayName,
            section: entity.section == .activeEphemeral ? .activeEphemeral : .permanent,
            statusText: entity.statusText,
            statusTone: toPluginStatusTone(entity.statusTone)
        )
    }

    static func toPluginStatusTone(_ tone: VirtualStatusTone) -> PluginStatusTone {
        switch tone {
        case .neutral: return .neutral
        case .active: return .active
        case .warning: return .warning
        case .error: return .error
        }
    }

    static func toExtensionStatusTone(_ tone: PluginStatusTone) -> VirtualStatusTone {
        switch tone {
        case .neutral: return .neutral
        case .active: return .active
        case .warning: return .warning
        case .error: return .error
        }
    }

    static func toExtensionMountBinding(_ binding: PluginMountBinding) -> MountBinding {
        MountBinding(
            id: binding.id,
            moduleID: binding.pluginID,
            mountPath: binding.mountPath,
            pattern: binding.pattern,
            optionsJSON: binding.optionsJSON,
            sourceToken: binding.sourceToken
        )
    }

    static func toPluginMountBinding(_ binding: MountBinding) -> PluginMountBinding {
        PluginMountBinding(
            id: binding.id,
            pluginID: binding.moduleID,
            mountPath: binding.mountPath,
            pattern: binding.pattern,
            optionsJSON: binding.optionsJSON,
            sourceToken: binding.sourceToken
        )
    }
}

// MARK: - ExtensionHostAdapter Additional Forwarding

extension ExtensionHostAdapter {
    func syncCompiledHeadlessActions(from peer: LocalNotes?) {
        guard let peer else { return }
        for desc in peer.compiledPlugins() {
            for actionID in ["send-action", "list", "create", "reply", "send-review", "metadata", "delete"] {
                if let action = try? peer.compiledHeadlessAction(pluginId: desc.id, actionId: actionID) {
                    let fields = action.outputFields.map {
                        SpitiExtensionPoints.CommandOutputField(
                            id: $0.id,
                            label: $0.label,
                            semanticType: SpitiExtensionPoints.CommandSemanticType(rawValue: $0.semanticType),
                            mayBeMissing: $0.mayBeMissing
                        )
                    }
                    host.commands.registerHeadlessAction(
                        HeadlessCommandDescriptor(
                            moduleID: desc.id,
                            actionID: action.actionId,
                            canonicalID: action.canonicalId,
                            outputFields: fields
                        )
                    )
                }
            }
        }
    }

    var registeredFenceLanguages: Set<String> {
        host.editor.registeredFenceLanguages
    }

    func acceptsBlockFocus(language: String, source: String, allowsEditing: Bool) -> Bool {
        host.editor.acceptsBlockFocus(language: language, source: source, allowsEditing: allowsEditing)
    }

    func makeBlockView(input: PluginBlockInput, actions: PluginBlockActions) -> AnyView? {
        let extInput = FencedBlockInput(
            language: input.language,
            source: input.source,
            noteLogicalPath: input.noteLogicalPath,
            isSelected: input.isSelected,
            isFocused: input.isFocused,
            allowsEditing: input.allowsEditing
        )
        let extActions = FencedBlockActions(
            updateSource: { actions.updateSource($0, nil) },
            requestFocus: { actions.focus.claimFocus() },
            exitFocus: { actions.focus.releaseFocus() }
        )
        return host.editor.makeFencedBlockView(input: extInput, actions: extActions)
    }

    func makeResourceView(for resourceKind: String, logicalPath: String) -> AnyView? {
        host.virtualMounts.makeResourceView(for: resourceKind, logicalPath: logicalPath)
    }

    func makeMountEditorView(
        for moduleID: String,
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        onSave: @escaping @MainActor (PluginMountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) -> AnyView? {
        host.virtualMounts.makeMountEditor(
            for: moduleID,
            binding: binding.map(ExtensionHostConversions.toExtensionMountBinding),
            suggestedMountPath: suggestedMountPath,
            onSave: { saved in
                try onSave(ExtensionHostConversions.toPluginMountBinding(saved))
            },
            onCancel: onCancel
        )
    }

    func pathOverflowActions(for resourceKind: String, logicalPath: String) -> [PluginPathOverflowAction] {
        host.chrome
            .pathOverflowActions(
                for: ExtensionHostConversions.toExtensionResourceKind(resourceKind),
                logicalPath: logicalPath
            )
            .map {
                PluginPathOverflowAction(
                    id: $0.id,
                    title: $0.title,
                    systemImage: $0.systemImage,
                    perform: $0.perform
                )
            }
    }

    func pathSettingsSections(for resourceKind: String, logicalPath: String) -> [PluginPathSettingsSection] {
        host.chrome
            .pathSettingsSections(
                for: ExtensionHostConversions.toExtensionResourceKind(resourceKind),
                logicalPath: logicalPath
            )
            .map {
                PluginPathSettingsSection(
                    id: $0.id,
                    title: $0.title,
                    systemImage: $0.systemImage ?? "slider.horizontal.3",
                    content: $0.content
                )
            }
    }

    func mentionEntities(query: String) -> [SpitiPluginKit.MentionEntity] {
        host.editor.mentionEntities(query: query).map(ExtensionHostConversions.toPluginMention)
    }

    func invalidateEditorDecorations(for logicalPath: String) {
        host.editor.decorationsCache.invalidate(for: logicalPath)
    }

    func invalidateAnchoredBlocks(for logicalPath: String) {
        host.editor.anchoredBlocksCache.invalidate(for: logicalPath)
    }

    func editorDecorations(for logicalPath: String) -> [PluginEditorDecoration] {
        host.editor.decorations(for: logicalPath).map(ExtensionHostConversions.toPluginDecoration)
    }

    func onEditorDecorationTapped(
        moduleID: String,
        decorationID: String,
        logicalPath: String,
        origin: PluginEditorOrigin
    ) {
        host.editor.onDecorationTapped(
            moduleID: moduleID,
            decorationID: decorationID,
            logicalPath: logicalPath,
            origin: EditorOrigin(registrationID: origin.registrationID)
        )
    }

    func editorAnnotationCard(
        for key: PluginScopedID,
        logicalPath: String,
        isFocused: Bool,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        host.editor.annotationCard(
            moduleID: key.pluginID,
            decorationID: key.id,
            logicalPath: logicalPath,
            isFocused: isFocused,
            onDismiss: onDismiss
        )
    }

    func anchoredBlocks(for logicalPath: String) -> [HostAnchoredBlock] {
        host.editor.anchoredBlocks(for: logicalPath).map(ExtensionHostConversions.toPluginAnchoredBlock)
    }

    func makeAnchoredBlockView(
        moduleID: String,
        input: PluginAnchoredBlockInput,
        actions: PluginBlockFocusActions
    ) -> AnyView? {
        host.editor.makeAnchoredBlockView(
            moduleID: moduleID,
            input: ExtensionHostConversions.toExtensionAnchoredBlockInput(input),
            actions: ExtensionHostConversions.toExtensionBlockFocusActions(actions)
        )
    }

    func editorAccessories(
        logicalPath: String,
        origin: PluginEditorOrigin,
        surface: PluginEditorAccessorySurface
    ) -> [AnyView] {
        host.editor.editorAccessories(
            logicalPath: logicalPath,
            origin: EditorOrigin(registrationID: origin.registrationID),
            surface: surface == .editor ? .editor : .annotation
        )
    }

    func editorSelectionActions(for selection: PluginEditorSelection) -> [PluginEditorSelectionAction] {
        host.editor
            .selectionActions(for: ExtensionHostConversions.toExtensionSelection(selection))
            .map {
                PluginEditorSelectionAction(
                    id: $0.id,
                    title: $0.title,
                    systemImage: $0.systemImage,
                    perform: $0.perform
                )
            }
    }

    func editorToolbarDescriptor(
        for mode: PluginScopedID,
        logicalPath: String,
        hasSelection: Bool,
        origin: PluginEditorOrigin
    ) -> PluginEditorToolbarDescriptor? {
        host.editor.editorToolbar(
            for: ScopedID(moduleID: mode.pluginID, id: mode.id),
            logicalPath: logicalPath,
            hasSelection: hasSelection,
            origin: EditorOrigin(registrationID: origin.registrationID)
        ).map(ExtensionHostConversions.toPluginToolbarDescriptor)
    }

    func notifyEditorSelectionSettled(_ selection: PluginEditorSelection, mode: PluginScopedID) {
        host.editor.onSelectionSettled(
            ExtensionHostConversions.toExtensionSelection(selection),
            mode: ScopedID(moduleID: mode.pluginID, id: mode.id)
        )
    }

    func notifyEditorToolbarModeDismissed(_ mode: PluginScopedID, logicalPath: String) {
        host.editor.onToolbarDismissed(
            mode: ScopedID(moduleID: mode.pluginID, id: mode.id),
            logicalPath: logicalPath
        )
    }

    func editorOverlayView(
        for overlay: PluginEditorOverlay,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        let extOverlay = EditorOverlay(
            id: overlay.id,
            moduleID: overlay.pluginID,
            logicalPath: overlay.logicalPath,
            anchorRange: overlay.anchorRange,
            invocationID: overlay.invocationID,
            passagePreview: overlay.passagePreview
        )
        return host.editor.overlayView(for: extOverlay, onDismiss: onDismiss)
    }

    var computedPropertyDescriptors: [PluginComputedPropertyDescriptor] {
        host.chrome.computedPropertyDescriptors.map {
            PluginComputedPropertyDescriptor(
                key: $0.key,
                label: $0.label,
                kind: $0.kind == .boolean ? .boolean : .text
            )
        }
    }

    var computedPropertyProviders: [ChromeRegistry.ComputedPropertyProvider] {
        host.chrome.computedPropertyProviders
    }
}
