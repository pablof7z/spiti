import Combine
import Foundation
import SpitiPluginKit
import SwiftUI

/// Highlights and discussions anchored to the text of a note.
@MainActor
public final class PadUIPlugin:
    SpitiUIPlugin,
    PluginEditorDecorationProviding,
    PluginAnchoredBlockProviding,
    PluginEditorAccessoryProviding,
    PluginEditorOverlayProviding,
    PluginEditorSelectionActionProviding,
    PluginEditorToolbarProviding,
    PluginPathOverflowActionProviding,
    PluginLauncherCommandProviding
{
    public static let id = "pad"
    public let pluginID = PadUIPlugin.id
    public let displayName: String = "Pad"

    public static let annotateToolbarModeID: String = "annotate"

    private struct CacheKey: Hashable {
        let contextID: ObjectIdentifier
        let logicalPath: String
    }

    @MainActor
    @Observable
    final class Route {
        var threads: [PadThreadDTO] = []
        var review = PadReview()
        var binding: PluginNoteBinding?
        var incarnation: UUID?
        var sourceBasis: PluginEditorSourceBasis?
        var error: String?
        var isLoading = true

        @ObservationIgnored var textRevision: [UInt8]?
        @ObservationIgnored var anchors: [String: PadCapturedComment.Anchor] = [:]
        @ObservationIgnored var placements: [String: PadResolvedAnchorDTO] = [:]
        @ObservationIgnored var revision: PluginNoteReviewRevision?
        @ObservationIgnored var failedRevision: PluginNoteReviewRevision?
        @ObservationIgnored var attachment: UInt64 = 0
        @ObservationIgnored var load: Task<Void, Never>?
        @ObservationIgnored var changes: AnyCancellable?
        @ObservationIgnored var observation: PluginNoteReviewObservation?
        @ObservationIgnored var mounts = 0
    }

    private struct ReviewKey: Hashable {
        let contextID: ObjectIdentifier
        let binding: PluginNoteBinding
    }

    private struct AutoHighlightRecord: Equatable {
        let documentRevision: Int
        let range: Range<Int>
    }

    private var anchoredHosts: [ObjectIdentifier: PluginAnchoredBlockHost] = [:]
    private var routes: [CacheKey: Route] = [:]
    private var reviews: [ReviewKey: PadReview] = [:]
    private var projectionFlights: [ObjectIdentifier: [UUID: Task<Void, Never>]] = [:]
    private var lockedHighlightKeys: Set<CacheKey> = []
    private var lastAutoHighlightedByKey: [CacheKey: AutoHighlightRecord] = [:]

    public init() {}

    public func onHostAttached(context: any PluginHostContext) {
        let contextID = ObjectIdentifier(context)
        for (key, route) in routes where key.contextID == contextID {
            route.attachment &+= 1
            clearProjection(route)
        }
        lockedHighlightKeys = lockedHighlightKeys.filter { $0.contextID != contextID }
        lastAutoHighlightedByKey = lastAutoHighlightedByKey.filter { $0.key.contextID != contextID }
    }

    public func editorDecorations(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginEditorDecoration] {
        let state = projection(for: logicalPath, context: context)
        let threads = state.threads
        var decorations: [PluginEditorDecoration] = []
        decorations.reserveCapacity(threads.count)
        for thread in threads where thread.question == nil {
            guard thread.resolvedAnchor.status != "orphaned",
                  let start = thread.resolvedAnchor.utf16Start,
                  let end = thread.resolvedAnchor.utf16End else {
                continue
            }
            let s = Int(start)
            let e = Int(max(start, end))
            let style: PluginEditorDecorationStyle = (s == e)
                ? .caretMarker(.secondary)
                : .highlight(thread.isHighlight ? .yellow : .secondary)
            let label = thread.messages.first.map { "Pad comment: \($0.body)" } ?? "Pad highlight"
            decorations.append(
                PluginEditorDecoration(
                    id: thread.id,
                    pluginID: pluginID,
                    utf16SourceRange: s..<e,
                    style: style,
                    accessibilityLabel: label,
                    showsPreview: !thread.isHighlight,
                    sourceBasis: state.sourceBasis
                )
            )
        }
        return decorations
    }

    public func onAnchoredBlockHostAttached(_ host: PluginAnchoredBlockHost, context: any PluginHostContext) {
        anchoredHosts[ObjectIdentifier(context)] = host
    }

    public func anchoredBlocks(for logicalPath: String, context: any PluginHostContext) -> [PluginAnchoredBlock] {
        let state = projection(for: logicalPath, context: context)
        return state.threads.compactMap { thread in
            guard thread.question != nil, let range = thread.placement else { return nil }
            return PluginAnchoredBlock(
                id: thread.id,
                utf16SourceRange: range,
                contentVersion: thread.id,
                acceptsFocus: true,
                sourceBasis: state.sourceBasis
            )
        }
    }

    public func makeAnchoredBlockView(
        input: PluginAnchoredBlockInput,
        actions: PluginBlockFocusActions,
        context: any PluginHostContext
    ) -> AnyView? {
        let state = projection(for: input.noteLogicalPath, context: context)
        return AnyView(PadInlineQuestion(
            state: state, input: input, actions: actions, context: context
        ))
    }

    public func editorAccessory(
        logicalPath: String, origin: PluginEditorOrigin, surface: PluginEditorAccessorySurface, context: any PluginHostContext
    ) -> AnyView {
        let review = review(for: logicalPath, context: context)
        switch surface {
        case .editor:
            return AnyView(PadEditorReviewAccessory(plugin: self, logicalPath: logicalPath, origin: origin, context: context))
        case .annotation:
            return AnyView(PadAnnotationReviewAccessory(plugin: self, logicalPath: logicalPath, context: context, review: review))
        }
    }

    func revealQuestion(_ thread: PadThreadDTO, at path: String, origin: PluginEditorOrigin, context: any PluginHostContext) -> Bool {
        guard thread.placement != nil else { return false }
        return anchoredHosts[ObjectIdentifier(context)]?.focus(blockID: thread.id, in: origin, logicalPath: path) == true
    }

    func review(for logicalPath: String, context: any PluginHostContext) -> PadReview {
        projection(for: logicalPath, context: context).review
    }

    func sendReview(for logicalPath: String, context: any PluginHostContext) {
        let state = projection(for: logicalPath, context: context)
        guard let binding = state.binding, let incarnation = state.incarnation else {
            state.review.error = "The note is unavailable. Open it again to send replies."
            return
        }
        if !state.review.isUncertain {
            guard state.observation?.status != .unavailable else {
                state.review.error = "The note is unavailable. Your drafts are still here."
                return
            }
            guard let revision = state.observation?.revision, revision == state.revision,
                  revision.document == binding.document, state.observation?.isCurrent == true else {
                state.review.error = "Wait for Annotations to finish updating, then try again."
                return
            }
        }
        state.review.send(
            threads: state.threads, logicalPath: logicalPath, binding: binding,
            incarnation: incarnation, context: context
        )
    }

    public func onEditorDecorationTapped(
        decorationID: String,
        logicalPath: String,
        origin: PluginEditorOrigin,
        context: any PluginHostContext
    ) {
        context.editor.focusEditorDecoration(
            PluginScopedID(pluginID: pluginID, id: decorationID),
            in: origin,
            logicalPath: logicalPath
        )
    }

    public func editorSelectionActions(
        selection: PluginEditorSelection,
        context: any PluginHostContext
    ) -> [PluginEditorSelectionAction] {
        let title = selection.isCollapsed ? "Comment Here" : "Comment on Selection"
        let comment = PluginEditorSelectionAction(
            id: "pad.comment-selection",
            title: title,
            systemImage: "text.bubble"
        ) { [weak self, weak context] in
            guard let self, let context else { return }
            if !self.presentComment(from: selection, context: context) {
                self.promptToSelectPassage(context: context)
            }
        }
        guard !selection.isCollapsed else { return [comment] }
        let highlight = PluginEditorSelectionAction(
            id: "pad.highlight-selection",
            title: "Highlight",
            systemImage: "highlighter"
        ) { [weak self, weak context] in
            guard let self, let context else { return }
            Task { @MainActor in
                let saved = await self.createThread(
                    body: nil,
                    range: selection.utf16SourceRange,
                    logicalPath: selection.logicalPath,
                    context: context
                ) != nil
                if !saved {
                    context.presentSheet(AnyView(
                        ContentUnavailableView {
                            Label("Couldn’t Save Highlight", systemImage: "highlighter")
                        } description: {
                            Text("Select the text again to retry.")
                        } actions: {
                            Button("Done") { context.dismissSheet() }
                        }
                    ))
                }
            }
        }
        return [highlight, comment]
    }

    public func pathOverflowActions(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginPathOverflowAction] {
        guard resourceKind == PluginResourceKind.note else { return [] }
        return [
            PluginPathOverflowAction(
                id: "pad.comments",
                title: "Annotations",
                systemImage: "highlighter"
            ) { [weak self, weak context] in
                guard let self, let context else { return }
                self.toggleAnnotationToolbar(for: logicalPath, context: context)
            }
        ]
    }

    // MARK: - Modeless Annotation Toolbar

    private var annotateToolbarScopedID: PluginScopedID {
        PluginScopedID(pluginID: pluginID, id: Self.annotateToolbarModeID)
    }

    func toggleAnnotationToolbar(for logicalPath: String, context: any PluginHostContext) {
        if context.editor.editorToolbarMode(for: logicalPath) == annotateToolbarScopedID {
            context.editor.setEditorToolbarMode(nil, logicalPath: logicalPath)
        } else {
            _ = projection(for: logicalPath, context: context)
            context.editor.setEditorToolbarMode(annotateToolbarScopedID, logicalPath: logicalPath)
        }
    }

    public func editorToolbar(
        for modeID: String,
        logicalPath: String,
        hasSelection: Bool,
        origin: PluginEditorOrigin,
        context: any PluginHostContext
    ) -> PluginEditorToolbarDescriptor? {
        guard modeID == Self.annotateToolbarModeID else { return nil }
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: logicalPath)
        let threads = projection(for: logicalPath, context: context).threads
        let isHighlightLocked = lockedHighlightKeys.contains(key)
        let countBadge = threads.isEmpty ? nil : "\(threads.count)"

        let highlightItem = PluginEditorToolbarItem(
            id: "pad.toolbar.highlight",
            title: isHighlightLocked ? "Highlight Tool (Active)" : (hasSelection ? "Highlight Selection" : "Highlight Tool"),
            systemImage: "highlighter",
            isSelected: isHighlightLocked,
            kind: .action { [weak self, weak context] in
                guard let self, let context else { return }
                if self.lockedHighlightKeys.contains(key) {
                    self.lockedHighlightKeys.remove(key)
                    self.lastAutoHighlightedByKey.removeValue(forKey: key)
                    context.editor.invalidateEditorToolbar()
                } else if let selection = context.editor.selection(in: origin, logicalPath: logicalPath),
                          selection.logicalPath == logicalPath,
                          !selection.isCollapsed {
                    self.createHighlight(for: selection, context: context)
                } else {
                    self.lockedHighlightKeys.insert(key)
                    context.editor.invalidateEditorToolbar()
                }
            }
        )

        let commentItem = PluginEditorToolbarItem(
            id: "pad.toolbar.comment",
            title: hasSelection ? "Comment on Selection" : "Comment Here",
            systemImage: "text.bubble",
            kind: .action { [weak self, weak context] in
                guard let self, let context else { return }
                guard let selection = context.editor.selection(in: origin, logicalPath: logicalPath),
                      selection.logicalPath == logicalPath,
                      self.presentComment(from: selection, context: context) else {
                    self.promptToSelectPassage(context: context)
                    return
                }
            }
        )

        let indexItem = PluginEditorToolbarItem(
            id: "pad.toolbar.index",
            title: "Annotations List",
            systemImage: "list.bullet.rectangle",
            badgeText: countBadge,
            kind: .popover { [weak self, weak context] in
                guard let self, let context else { return AnyView(EmptyView()) }
                return AnyView(
                    PadAnnotationsPopoverView(
                        plugin: self,
                        logicalPath: logicalPath,
                        origin: origin,
                        context: context
                    )
                )
            }
        )

        return PluginEditorToolbarDescriptor(
            id: annotateToolbarScopedID,
            title: "Annotations",
            items: [highlightItem, commentItem, indexItem]
        )
    }

    public func onEditorSelectionSettled(
        _ selection: PluginEditorSelection,
        modeID: String,
        context: any PluginHostContext
    ) {
        guard modeID == Self.annotateToolbarModeID, !selection.isCollapsed else { return }
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: selection.logicalPath)
        guard lockedHighlightKeys.contains(key) else { return }

        let docRevision = context.noteData.documentRevision(for: selection.logicalPath)
        let record = AutoHighlightRecord(documentRevision: docRevision, range: selection.utf16SourceRange)
        if lastAutoHighlightedByKey[key] == record {
            return
        }
        let existingThreads = routes[key]?.threads ?? []
        let alreadyHighlighted = existingThreads.contains { thread in
            thread.resolvedAnchor.status != "orphaned"
                && thread.resolvedAnchor.utf16Start.map(Int.init) == selection.utf16SourceRange.lowerBound
                && thread.resolvedAnchor.utf16End.map(Int.init) == selection.utf16SourceRange.upperBound
        }
        guard !alreadyHighlighted else { return }

        lastAutoHighlightedByKey[key] = record
        createHighlight(for: selection, context: context)
    }

    public func onEditorToolbarModeDismissed(
        modeID: String,
        logicalPath: String,
        context: any PluginHostContext
    ) {
        guard modeID == Self.annotateToolbarModeID else { return }
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: logicalPath)
        lockedHighlightKeys.remove(key)
        lastAutoHighlightedByKey.removeValue(forKey: key)
    }

    private func createHighlight(
        for selection: PluginEditorSelection,
        context: any PluginHostContext
    ) {
        Task { @MainActor [weak self, weak context] in
            guard let self, let context else { return }
            _ = await self.createThread(
                body: nil,
                range: selection.utf16SourceRange,
                logicalPath: selection.logicalPath,
                context: context
            )
        }
    }

    public func editorAnnotationCard(
        for decorationID: String,
        logicalPath: String,
        isFocused: Bool,
        context: any PluginHostContext,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        return AnyView(
            PadAnnotationCardView(
                plugin: self,
                threadID: decorationID,
                state: projection(for: logicalPath, context: context),
                logicalPath: logicalPath,
                isFocused: isFocused,
                context: context,
                onDismiss: onDismiss
            )
        )
    }

    func presentComment(
        from selection: PluginEditorSelection,
        context: any PluginHostContext,
        waiter: SingleShotAction<PadCommentOutcome>? = nil
    ) -> Bool {
        let path = selection.logicalPath
        let overlay = PluginEditorOverlay(
            id: "pad.new", pluginID: pluginID, logicalPath: path,
            anchorRange: selection.utf16SourceRange, passagePreview: selection.selectedText
        )
        let route = projection(for: path, context: context)
        guard route.observation?.status != .unavailable else { return false }
        let review = route.review
        let draft = PadReview.Draft(id: overlay.invocationID, passage: selection.selectedText, waiter: waiter)
        guard review.beginComment(draft) else { return false }
        guard context.editor.presentEditorOverlay(overlay, from: selection) else {
            review.discard(draft.id)
            return false
        }
        guard let displayedBody = selection.displayedBody else {
            draft.captureFailed = true
            return true
        }
        let request = PadCommentSelection(
            utf16Start: selection.utf16SourceRange.lowerBound,
            utf16End: selection.utf16SourceRange.upperBound,
            bodyOffset: selection.bodyOffsetUTF16,
            displayedBody: displayedBody
        )
        let binding = route.binding
        let observation = route.observation
        Task { @MainActor [weak context, weak draft, weak route] in
            guard let context, let observation else { return }
            if !observation.isCurrent || observation.revision == nil { await observation.settle() }
            guard let document = observation.revision?.document else {
                draft?.captureFailed = true
                return
            }
            let response = try? await context.noteData.invokeNoteAction(
                for: path, pluginID: Self.id, actionID: "capture-comment",
                payload: PluginBoundNoteRequest(payload: request, binding: binding, expectedDocument: document),
                author: context.editor.currentUserName, role: "human",
                returning: PluginBoundNoteResult<PadCapturedComment>.self
            )
            guard let response, response.path == path,
                  route?.binding == nil || route?.binding == response.binding else {
                draft?.captureFailed = true
                return
            }
            draft?.capture = response.result
        }
        return true
    }

    private func promptToSelectPassage(context: any PluginHostContext) {
        context.presentSheet(AnyView(
            ContentUnavailableView {
                Label("Select a Passage", systemImage: "text.bubble")
            } description: {
                Text("Select text or place the caret in this note, then choose Comment Here again.")
            } actions: {
                Button("Done") { context.dismissSheet() }
            }
        ))
    }

    public func editorOverlayView(
        for overlay: PluginEditorOverlay,
        context: any PluginHostContext,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        guard overlay.id == "pad.new" else { return nil }
        let review = review(for: overlay.logicalPath, context: context)
        guard let draft = review.drafts[overlay.invocationID.uuidString] else { return nil }
        return AnyView(
            PadNewCommentCardView(
                review: review, draft: draft, logicalPath: overlay.logicalPath,
                context: context, onDismiss: onDismiss
            )
        )
    }

    func projection(for logicalPath: String, context: any PluginHostContext) -> Route {
        let contextID = ObjectIdentifier(context)
        let key = CacheKey(contextID: contextID, logicalPath: logicalPath)
        let route = routes[key] ?? Route()
        routes[key] = route
        if route.observation == nil {
            let observation = context.noteData.observeReview(for: logicalPath)
            route.observation = observation
            route.changes = observation.changes.sink { [weak self, weak context, weak route] status in
                guard let self, let context, let route else { return }
                switch status {
                case .loading, .unavailable:
                    self.clearProjection(route)
                    route.isLoading = status == .loading
                    route.error = status == .unavailable ? "The note is unavailable." : nil
                    self.invalidatePlacement(for: logicalPath, context: context)
                case .admitted(let revision):
                    if let binding = route.binding, binding.document != revision.document {
                        self.clearProjection(route)
                        route.review = PadReview()
                        route.binding = nil
                        route.incarnation = nil
                        self.invalidatePlacement(for: logicalPath, context: context)
                    }
                    self.load(route, for: logicalPath, context: context)
                }
            }
        }
        load(route, for: logicalPath, context: context)
        return route
    }

    func mountReview(for path: String, context: any PluginHostContext) {
        projection(for: path, context: context).mounts += 1
    }

    func unmountReview(for path: String, context: any PluginHostContext) {
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: path)
        guard let route = routes[key], route.mounts > 0 else { return }
        route.mounts -= 1
        guard route.mounts == 0 else { return }
        route.attachment &+= 1
        route.changes = nil
        route.observation?.end()
        route.observation = nil
        clearProjection(route)
    }

    private func clearProjection(_ route: Route) {
        route.revision = nil
        route.failedRevision = nil
        route.threads = []
        route.sourceBasis = nil
        route.textRevision = nil
        route.placements = [:]
        route.anchors = [:]
    }

    private func load(_ route: Route, for path: String, context: any PluginHostContext) {
        guard let observation = route.observation, let wanted = observation.revision,
              route.revision != wanted, route.failedRevision != wanted, route.load == nil else { return }
        let contextID = ObjectIdentifier(context)
        route.isLoading = true
        route.load = Task { @MainActor [weak self, weak context, weak route] in
            guard let route else { return }
            defer {
                route.load = nil
                route.isLoading = false
            }
            while let self, let context, let observation = route.observation,
                  let revision = observation.revision, route.revision != revision,
                  route.failedRevision != revision {
                if let existing = self.projectionFlights[contextID]?[revision.document] {
                    await existing.value
                    continue
                }
                let attachment = route.attachment
                self.projectionFlights[contextID, default: [:]][revision.document] = route.load
                defer { self.projectionFlights[contextID]?[revision.document] = nil }
                let basis = PadProjectionBasis(
                    document: route.binding?.document, textRevision: route.textRevision,
                    anchors: route.anchors
                )
                let result: Result<PluginBoundNoteResult<PadProjectionResult>, Error>
                do {
                    result = .success(try await context.noteData.invokeNoteAction(
                        for: path, pluginID: Self.id, actionID: "review-projection",
                        payload: PluginBoundNoteRequest(
                            payload: basis, binding: route.binding, expectedDocument: revision.document
                        ),
                        author: context.editor.currentUserName, role: "human",
                        returning: PluginBoundNoteResult<PadProjectionResult>.self
                    ))
                } catch {
                    result = .failure(error)
                }
                if !observation.isCurrent {
                    await observation.settle()
                }
                guard attachment == route.attachment, route.observation === observation,
                      revision == observation.revision else { continue }
                if case .failure(let error) = result, error is PluginNoteResultSuperseded {
                    continue
                }
                guard observation.isCurrent else {
                    self.clearProjection(route)
                    self.invalidatePlacement(for: path, context: context)
                    return
                }
                switch result {
                case let .success(response):
                    guard response.binding.document == revision.document else {
                        self.clearProjection(route)
                        self.invalidatePlacement(for: path, context: context)
                        return
                    }
                    let key = ReviewKey(contextID: contextID, binding: response.binding)
                    if let review = self.reviews[key] {
                        review.adoptUnboundDrafts(from: route.review, for: response.binding.document)
                        route.review = review
                    } else {
                        if route.binding != nil, route.binding != response.binding { route.review = PadReview() }
                        self.reviews[key] = route.review
                    }
                    if route.binding != response.binding || route.incarnation != response.incarnation {
                        route.placements = [:]
                        route.sourceBasis = nil
                    }
                    route.binding = response.binding
                    route.incarnation = response.incarnation
                    let oldPlacements = Self.presentationCoordinates(route.threads)
                    let oldMarkdown = route.sourceBasis
                    let projected = response.result
                    route.textRevision = projected.textRevision
                    if let markdown = projected.markdown { route.sourceBasis = PluginEditorSourceBasis(markdown: markdown) }
                    var placements: [String: PadResolvedAnchorDTO] = [:]
                    var anchors: [String: PadCapturedComment.Anchor] = [:]
                    route.threads = projected.threads.compactMap { thread in
                        guard let resolved = projected.placements[thread.id] ?? route.placements[thread.id] else {
                            return nil
                        }
                        placements[thread.id] = resolved
                        anchors[thread.id] = thread.anchor
                        return thread.resolving(at: resolved)
                    }
                    route.anchors = anchors
                    route.placements = placements
                    route.revision = revision
                    route.error = nil
                    if oldPlacements != Self.presentationCoordinates(route.threads) || oldMarkdown != route.sourceBasis {
                        self.invalidatePlacement(for: path, context: context)
                    }
                case let .failure(error):
                    if error is PluginNoteTargetUnavailable {
                        self.clearProjection(route)
                        self.invalidatePlacement(for: path, context: context)
                    }
                    route.failedRevision = revision
                    route.error = error.localizedDescription
                }
                return
            }
        }
    }

    private struct PresentationCoordinates: Equatable {
        let id: String
        let range: Range<Int>?
        let isQuestion: Bool
        let isHighlight: Bool
    }

    private static func presentationCoordinates(_ threads: [PadThreadDTO]) -> [PresentationCoordinates] {
        threads.map { .init(id: $0.id, range: $0.placement, isQuestion: $0.question != nil, isHighlight: $0.isHighlight) }
    }

    private func invalidatePlacement(for path: String, context: any PluginHostContext) {
        context.editor.invalidateDecorations(for: path)
        anchoredHosts[ObjectIdentifier(context)]?.invalidate(logicalPath: path)
    }

    func createThread(
        body: String?,
        range: Range<Int>,
        logicalPath: String,
        context: any PluginHostContext
    ) async -> PadCreateThreadResponseDTO? {
        let request = PadCreateRequest(
            utf16Start: range.lowerBound,
            utf16End: range.upperBound,
            body: body
        )
        guard let response = try? await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: "create",
            payload: request,
            author: context.editor.currentUserName,
            role: "human",
            returning: PadCreateThreadResponseDTO.self
        ) else {
            return nil
        }
        _ = projection(for: logicalPath, context: context)
        return response
    }

    func deleteThread(
        threadID: String,
        logicalPath: String,
        context: any PluginHostContext
    ) async -> Bool {
        let request = PadDeleteRequest(threadID: threadID)
        guard (try? await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: "delete",
            payload: request,
            author: context.editor.currentUserName,
            role: "human"
        )) != nil else {
            return false
        }
        _ = projection(for: logicalPath, context: context)
        return true
    }


}

// MARK: - Wire Models (matches plugins/pad/rust JSON)

struct PadCreateRequest: Encodable, Sendable {
    let utf16Start: Int
    let utf16End: Int
    let body: String?

    enum CodingKeys: String, CodingKey {
        case utf16Start = "utf16_start"
        case utf16End = "utf16_end"
        case body
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(utf16Start, forKey: .utf16Start)
        try container.encode(utf16End, forKey: .utf16End)
        try container.encodeIfPresent(body, forKey: .body)
    }
}

struct PadCreateThreadResponseDTO: Decodable, Equatable, Sendable {
    let threadID: String

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
    }
}

struct PadDeleteRequest: Encodable, Sendable {
    let threadID: String

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
    }
}

private struct PadInlineQuestion: View {
    let state: PadUIPlugin.Route
    let input: PluginAnchoredBlockInput
    let actions: PluginBlockFocusActions
    let context: any PluginHostContext

    var body: some View {
        if let thread = state.threads.first(where: { $0.id == input.blockID }) {
            PadQuestionView(
                thread: thread, review: state.review, logicalPath: input.noteLogicalPath,
                context: context, allowsEditing: input.allowsEditing, focusActions: actions,
                focusRequest: input.focusRequest, isBlockFocused: input.isFocused
            )
        }
    }
}

private struct PadProjectionBasis: Encodable, Sendable {
    let document: UUID?
    let textRevision: [UInt8]?
    let anchors: [String: PadCapturedComment.Anchor]

    enum CodingKeys: String, CodingKey {
        case document, anchors
        case textRevision = "text_revision"
    }
}

private struct PadProjectionResult: Decodable, Sendable {
    let threads: [Thread]
    let placements: [String: PadResolvedAnchorDTO]
    let textRevision: [UInt8]?
    let markdown: String?

    enum CodingKeys: String, CodingKey {
        case threads, placements, markdown
        case textRevision = "text_revision"
    }

    struct Thread: Decodable, Sendable {
        let id: String
        let createdAtMs: Int64
        let anchor: PadCapturedComment.Anchor
        let messages: [PadMessageDTO]
        let question: PadQuestionDTO?

        enum CodingKeys: String, CodingKey {
            case id, anchor, messages, question
            case createdAtMs = "created_at_ms"
        }

        func resolving(at anchor: PadResolvedAnchorDTO) -> PadThreadDTO {
            .init(id: id, createdAtMs: createdAtMs, resolvedAnchor: anchor, messages: messages, question: question)
        }
    }
}

struct PadMessageDTO: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let role: String
    let author: String
    let body: String
    let atMs: Int64
    let answer: PadAnswerDTO?

    enum CodingKeys: String, CodingKey {
        case id, role, author, body, answer
        case atMs = "at_ms"
    }
}

struct PadResolvedAnchorDTO: Codable, Hashable, Sendable {
    let status: String
    let utf16Start: UInt32?
    let utf16End: UInt32?
    let exact: String

    enum CodingKeys: String, CodingKey {
        case status, exact
        case utf16Start = "utf16_start"
        case utf16End = "utf16_end"
    }
}

struct PadQuestionDTO: Decodable, Hashable, Sendable {
    struct Option: Identifiable, Decodable, Hashable, Sendable {
        let id: String
        let wording: String
    }

    let options: [Option]
}

struct PadThreadDTO: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let createdAtMs: Int64
    let resolvedAnchor: PadResolvedAnchorDTO
    let messages: [PadMessageDTO]

    let question: PadQuestionDTO?

    var savedAnswer: PadMessageDTO? { messages.first { $0.answer != nil } }
    var placement: Range<Int>? {
        guard resolvedAnchor.status != "orphaned",
              let start = resolvedAnchor.utf16Start,
              let end = resolvedAnchor.utf16End else { return nil }
        return Int(start)..<Int(max(start, end))
    }
    var isHighlight: Bool { messages.isEmpty }
    var commentPrompt: String { isHighlight ? "Comment…" : "Reply…" }

    enum CodingKeys: String, CodingKey {
        case id, messages, question
        case createdAtMs = "created_at_ms"
        case resolvedAnchor = "resolved_anchor"
    }
}
