import Combine
import Foundation
import SwiftUI

/// Non-`@Published` per-path / wildcard revisioned cache for editor presentations.
@MainActor
public final class ScopedExtensionCache<Value> {
    private struct Entry {
        let cacheRevision: Int
        let documentRevision: Int
        let value: Value
    }

    public let invalidatedSubject = PassthroughSubject<String?, Never>()

    private var entries: [String: Entry] = [:]
    private var revisionsByPath: [String: Int] = [:]
    private var wildcardRevision: Int = 0
    private var nextRevision: Int = 0

    public init() {}

    public func revision(for logicalPath: String) -> Int {
        max(revisionsByPath[logicalPath] ?? 0, wildcardRevision)
    }

    public func getOrCompute(
        for logicalPath: String,
        documentRevision: () -> Int = { 0 },
        compute: () -> Value
    ) -> Value {
        let startCacheRev = revision(for: logicalPath)
        let startDocRev = documentRevision()
        if let cached = entries[logicalPath],
           cached.cacheRevision == startCacheRev,
           cached.documentRevision == startDocRev {
            return cached.value
        }
        let computed = compute()
        if revision(for: logicalPath) == startCacheRev,
           documentRevision() == startDocRev {
            entries[logicalPath] = Entry(
                cacheRevision: startCacheRev,
                documentRevision: startDocRev,
                value: computed
            )
        }
        return computed
    }

    public func clearEntry(for logicalPath: String) {
        entries.removeValue(forKey: logicalPath)
    }

    public func clearEntries() {
        entries.removeAll()
    }

    public func invalidate(for logicalPath: String?) {
        nextRevision &+= 1
        if let logicalPath {
            entries.removeValue(forKey: logicalPath)
            revisionsByPath[logicalPath] = nextRevision
            invalidatedSubject.send(logicalPath)
        } else {
            entries.removeAll()
            revisionsByPath.removeAll()
            wildcardRevision = nextRevision
            invalidatedSubject.send(nil)
        }
    }
}

/// Cohesive protocol with empty default implementations for inline editor extensions.
@MainActor
public protocol EditorExtension: AnyObject {
    var moduleID: String { get }

    func decorations(for logicalPath: String) -> [EditorDecoration]
    func onDecorationTapped(decorationID: String, logicalPath: String, origin: EditorOrigin)
    func annotationCard(
        for decorationID: String,
        logicalPath: String,
        isFocused: Bool,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView?

    func anchoredBlocks(for logicalPath: String) -> [AnchoredBlock]
    func makeAnchoredBlockView(input: AnchoredBlockInput, actions: BlockFocusActions) -> AnyView?

    func selectionActions(for selection: EditorSelection) -> [EditorSelectionAction]
    func editorToolbar(for modeID: String, logicalPath: String, hasSelection: Bool, origin: EditorOrigin) -> EditorToolbarDescriptor?
    func onSelectionSettled(_ selection: EditorSelection, modeID: String)
    func onToolbarDismissed(modeID: String, logicalPath: String)

    func overlayView(for overlay: EditorOverlay, onDismiss: @escaping @MainActor () -> Void) -> AnyView?
    func editorAccessory(logicalPath: String, origin: EditorOrigin, surface: EditorAccessorySurface) -> AnyView?
}

public extension EditorExtension {
    func decorations(for logicalPath: String) -> [EditorDecoration] { [] }
    func onDecorationTapped(decorationID: String, logicalPath: String, origin: EditorOrigin) {}
    func annotationCard(
        for decorationID: String,
        logicalPath: String,
        isFocused: Bool,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? { nil }
    func anchoredBlocks(for logicalPath: String) -> [AnchoredBlock] { [] }
    func makeAnchoredBlockView(input: AnchoredBlockInput, actions: BlockFocusActions) -> AnyView? { nil }
    func selectionActions(for selection: EditorSelection) -> [EditorSelectionAction] { [] }
    func editorToolbar(for modeID: String, logicalPath: String, hasSelection: Bool, origin: EditorOrigin) -> EditorToolbarDescriptor? { nil }
    func onSelectionSettled(_ selection: EditorSelection, modeID: String) {}
    func onToolbarDismissed(modeID: String, logicalPath: String) {}
    func overlayView(for overlay: EditorOverlay, onDismiss: @escaping @MainActor () -> Void) -> AnyView? { nil }
    func editorAccessory(logicalPath: String, origin: EditorOrigin, surface: EditorAccessorySurface) -> AnyView? { nil }
}

@MainActor
public final class EditorExtensionRegistry {
    private struct FencedBlockHandler {
        let acceptsFocus: @MainActor (String, String, Bool) -> Bool
        let makeView: @MainActor (FencedBlockInput, FencedBlockActions) -> AnyView
    }

    public let decorationsCache = ScopedExtensionCache<[EditorDecoration]>()
    public let anchoredBlocksCache = ScopedExtensionCache<[ScopedAnchoredBlock]>()

    private var fencedBlocksByLanguage: [String: FencedBlockHandler] = [:]
    private var extensions: [any EditorExtension] = []
    private var mentionProviders: [@MainActor (String) -> [MentionEntity]] = []

    public init() {}

    public var registeredFenceLanguages: Set<String> {
        Set(fencedBlocksByLanguage.keys)
    }

    public func registerFencedBlock(
        languages: Set<String>,
        acceptsFocus: @escaping @MainActor (String, String, Bool) -> Bool = { _, _, _ in false },
        makeView: @escaping @MainActor (FencedBlockInput, FencedBlockActions) -> AnyView
    ) {
        let handler = FencedBlockHandler(acceptsFocus: acceptsFocus, makeView: makeView)
        for raw in languages {
            let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty else { continue }
            fencedBlocksByLanguage[normalized] = handler
        }
    }

    public func registerExtension(_ ext: any EditorExtension) {
        extensions.append(ext)
    }

    public func registerMentions(_ provider: @escaping @MainActor (String) -> [MentionEntity]) {
        mentionProviders.append(provider)
    }

    public func acceptsBlockFocus(language: String, source: String, allowsEditing: Bool) -> Bool {
        let lower = language.lowercased()
        return fencedBlocksByLanguage[lower]?.acceptsFocus(lower, source, allowsEditing) ?? false
    }

    public func makeFencedBlockView(input: FencedBlockInput, actions: FencedBlockActions) -> AnyView? {
        fencedBlocksByLanguage[input.language.lowercased()]?.makeView(input, actions)
    }

    public func mentionEntities(query: String) -> [MentionEntity] {
        mentionProviders.flatMap { $0(query) }
    }

    public func decorations(for logicalPath: String, documentRevision: () -> Int = { 0 }) -> [EditorDecoration] {
        decorationsCache.getOrCompute(for: logicalPath, documentRevision: documentRevision) {
            extensions.flatMap { $0.decorations(for: logicalPath) }
        }
    }

    public func anchoredBlocks(for logicalPath: String, documentRevision: () -> Int = { 0 }) -> [ScopedAnchoredBlock] {
        anchoredBlocksCache.getOrCompute(for: logicalPath, documentRevision: documentRevision) {
            extensions.flatMap { ext in
                ext.anchoredBlocks(for: logicalPath).map { ScopedAnchoredBlock(moduleID: ext.moduleID, block: $0) }
            }
        }
    }

    public func selectionActions(for selection: EditorSelection) -> [EditorSelectionAction] {
        extensions.flatMap { $0.selectionActions(for: selection) }
    }

    public func onDecorationTapped(moduleID: String, decorationID: String, logicalPath: String, origin: EditorOrigin) {
        extensions.first(where: { $0.moduleID == moduleID })?
            .onDecorationTapped(decorationID: decorationID, logicalPath: logicalPath, origin: origin)
    }

    public func annotationCard(
        moduleID: String,
        decorationID: String,
        logicalPath: String,
        isFocused: Bool,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        extensions.first(where: { $0.moduleID == moduleID })?
            .annotationCard(for: decorationID, logicalPath: logicalPath, isFocused: isFocused, onDismiss: onDismiss)
    }

    public func makeAnchoredBlockView(
        moduleID: String,
        input: AnchoredBlockInput,
        actions: BlockFocusActions
    ) -> AnyView? {
        extensions.first(where: { $0.moduleID == moduleID })?
            .makeAnchoredBlockView(input: input, actions: actions)
    }

    public func editorToolbar(
        for mode: ScopedID,
        logicalPath: String,
        hasSelection: Bool,
        origin: EditorOrigin
    ) -> EditorToolbarDescriptor? {
        extensions.first(where: { $0.moduleID == mode.moduleID })?
            .editorToolbar(for: mode.id, logicalPath: logicalPath, hasSelection: hasSelection, origin: origin)
    }

    public func onSelectionSettled(_ selection: EditorSelection, mode: ScopedID) {
        extensions.first(where: { $0.moduleID == mode.moduleID })?
            .onSelectionSettled(selection, modeID: mode.id)
    }

    public func onToolbarDismissed(mode: ScopedID, logicalPath: String) {
        extensions.first(where: { $0.moduleID == mode.moduleID })?
            .onToolbarDismissed(modeID: mode.id, logicalPath: logicalPath)
    }

    public func overlayView(
        for overlay: EditorOverlay,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        extensions.first(where: { $0.moduleID == overlay.moduleID })?
            .overlayView(for: overlay, onDismiss: onDismiss)
    }

    public func editorAccessories(
        logicalPath: String,
        origin: EditorOrigin,
        surface: EditorAccessorySurface
    ) -> [AnyView] {
        extensions.compactMap {
            $0.editorAccessory(logicalPath: logicalPath, origin: origin, surface: surface)
        }
    }
}
