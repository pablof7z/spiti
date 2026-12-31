import Combine
import Foundation
import SpitiExtensionPoints
import SwiftUI

/// First-party Pad feature module (`SpitiModule`).
/// Pure-Swift package: receives `PadStoreClient` via composition root without importing `NotesPeer`.
public struct PadModule: SpitiModule {
    public static let moduleID = "pad"
    public let id = PadModule.moduleID
    private let makeStore: @MainActor () -> (any PadStoreClient)?

    public init(makeStore: @escaping @MainActor () -> (any PadStoreClient)?) {
        self.makeStore = makeStore
    }

    @MainActor
    public func register(into host: ExtensionHost) {
        let controller = PadController(
            services: host.services,
            navigation: host.navigation,
            makeStore: makeStore
        )
        host.onWorkspaceAttached { _ in
            controller.rebindStoreAndResetProjections()
        }
        host.onShutdown {
            controller.shutdown()
        }

        host.editor.registerExtension(controller)

        host.chrome.registerPathOverflow { resourceKind, logicalPath in
            guard resourceKind == .note else { return [] }
            return [
                PathOverflowAction(
                    id: "pad.comments",
                    title: "Annotations",
                    systemImage: "highlighter"
                ) {
                    controller.toggleAnnotationToolbar(for: logicalPath)
                }
            ]
        }

        host.commands.register(.init(
            moduleID: id,
            displayName: "Pad",
            commands: {
                controller.launcherCommands()
            }
        ))
    }
}

/// Workspace-scoped controller for Pad highlights, anchored discussions, and inline questions.
@MainActor
final class PadController: EditorExtension {
    static let id = "pad"
    let moduleID = PadController.id
    static let annotateToolbarModeID = "annotate"

    @MainActor
    @Observable
    final class Route {
        var threads: [PadThread] = []
        var review = PadReview()
        var binding: NoteBinding?
        var incarnation: UUID?
        var sourceBasis: EditorSourceBasis?
        var error: String?
        var isLoading = true

        @ObservationIgnored var textRevision: [UInt8]?
        @ObservationIgnored var anchors: [String: PadNoteAnchor] = [:]
        @ObservationIgnored var placements: [String: PadResolvedAnchor] = [:]
        @ObservationIgnored var revision: NoteReviewRevision?
        @ObservationIgnored var failedRevision: NoteReviewRevision?
        @ObservationIgnored var attachment: UInt64 = 0
        @ObservationIgnored var load: Task<Void, Never>?
        @ObservationIgnored var changes: AnyCancellable?
        @ObservationIgnored var observation: NoteReviewObservation?
        @ObservationIgnored var mounts = 0
    }

    private struct AutoHighlightRecord: Equatable {
        let documentRevision: Int
        let range: Range<Int>
    }

    let services: SpitiServices
    let navigation: any NavigationService
    private let makeStore: @MainActor () -> (any PadStoreClient)?
    private var cachedStore: (any PadStoreClient)?
    private var routes: [String: Route] = [:]
    private var reviews: [NoteBinding: PadReview] = [:]
    private var projectionFlights: [UUID: Task<Void, Never>] = [:]
    private var lockedHighlightPaths: Set<String> = []
    private var lastAutoHighlightedByPath: [String: AutoHighlightRecord] = [:]

    init(
        services: SpitiServices,
        navigation: any NavigationService,
        makeStore: @escaping @MainActor () -> (any PadStoreClient)?
    ) {
        self.services = services
        self.navigation = navigation
        self.makeStore = makeStore
    }

    var store: (any PadStoreClient)? {
        if let cachedStore { return cachedStore }
        let resolved = makeStore()
        cachedStore = resolved
        return resolved
    }

    func rebindStoreAndResetProjections() {
        cachedStore = makeStore()
        for (_, route) in routes {
            route.attachment &+= 1
            clearProjection(route)
        }
        lockedHighlightPaths.removeAll()
        lastAutoHighlightedByPath.removeAll()
    }

    func shutdown() {
        for (_, route) in routes {
            route.attachment &+= 1
            route.load?.cancel()
            route.load = nil
            route.changes = nil
            route.observation?.end()
            route.observation = nil
            clearProjection(route)
        }
        routes.removeAll()
        projectionFlights.values.forEach { $0.cancel() }
        projectionFlights.removeAll()
        lockedHighlightPaths.removeAll()
        lastAutoHighlightedByPath.removeAll()
        cachedStore = nil
    }

    // MARK: - EditorExtension

    func decorations(for logicalPath: String) -> [EditorDecoration] {
        let state = projection(for: logicalPath)
        let threads = state.threads
        var decorations: [EditorDecoration] = []
        decorations.reserveCapacity(threads.count)
        for thread in threads where thread.question == nil {
            guard thread.resolvedAnchor.status != "orphaned",
                  let start = thread.resolvedAnchor.utf16Start,
                  let end = thread.resolvedAnchor.utf16End else {
                continue
            }
            let s = Int(start)
            let e = Int(max(start, end))
            let style: EditorDecorationStyle = (s == e)
                ? .caretMarker(.secondary)
                : .highlight(thread.isHighlight ? .yellow : .secondary)
            let label = thread.messages.first.map { "Pad comment: \($0.body)" } ?? "Pad highlight"
            decorations.append(
                EditorDecoration(
                    id: thread.id,
                    moduleID: moduleID,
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

    func anchoredBlocks(for logicalPath: String) -> [AnchoredBlock] {
        let state = projection(for: logicalPath)
        return state.threads.compactMap { thread in
            guard thread.question != nil, let range = thread.placement else { return nil }
            return AnchoredBlock(
                id: thread.id,
                utf16SourceRange: range,
                contentVersion: thread.id,
                acceptsFocus: true,
                sourceBasis: state.sourceBasis
            )
        }
    }

    func makeAnchoredBlockView(
        input: AnchoredBlockInput,
        actions: BlockFocusActions
    ) -> AnyView? {
        let state = projection(for: input.noteLogicalPath)
        return AnyView(PadInlineQuestion(
            state: state,
            input: input,
            actions: actions,
            editor: services.editor
        ))
    }

    func editorAccessory(
        logicalPath: String,
        origin: EditorOrigin,
        surface: EditorAccessorySurface
    ) -> AnyView? {
        let review = review(for: logicalPath)
        switch surface {
        case .editor:
            return AnyView(PadEditorReviewAccessory(controller: self, logicalPath: logicalPath, origin: origin))
        case .annotation:
            return AnyView(PadAnnotationReviewAccessory(controller: self, logicalPath: logicalPath, review: review))
        }
    }

    func revealQuestion(_ thread: PadThread, at path: String, origin: EditorOrigin) -> Bool {
        guard thread.placement != nil else { return false }
        return services.editor.focusAnchoredBlock(
            ScopedID(moduleID: moduleID, id: thread.id),
            in: origin,
            logicalPath: path
        )
    }

    func review(for logicalPath: String) -> PadReview {
        projection(for: logicalPath).review
    }

    func sendReview(for logicalPath: String) {
        let state = projection(for: logicalPath)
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
        guard let store = self.store else {
            state.review.error = "The note is unavailable. Your drafts are still here."
            return
        }
        state.review.send(
            threads: state.threads,
            logicalPath: logicalPath,
            binding: binding,
            incarnation: incarnation,
            author: services.editor.currentUserName,
            store: store
        )
    }

    func onDecorationTapped(
        decorationID: String,
        logicalPath: String,
        origin: EditorOrigin
    ) {
        services.editor.focusEditorDecoration(
            ScopedID(moduleID: moduleID, id: decorationID),
            in: origin,
            logicalPath: logicalPath
        )
    }

    func selectionActions(for selection: EditorSelection) -> [EditorSelectionAction] {
        let title = selection.isCollapsed ? "Comment Here" : "Comment on Selection"
        let comment = EditorSelectionAction(
            id: "pad.comment-selection",
            title: title,
            systemImage: "text.bubble"
        ) { [weak self] in
            guard let self else { return }
            if !self.presentComment(from: selection) {
                self.promptToSelectPassage()
            }
        }
        guard !selection.isCollapsed else { return [comment] }
        let highlight = EditorSelectionAction(
            id: "pad.highlight-selection",
            title: "Highlight",
            systemImage: "highlighter"
        ) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                let saved = await self.createThread(
                    body: nil,
                    range: selection.utf16SourceRange,
                    logicalPath: selection.logicalPath
                ) != nil
                if !saved {
                    self.navigation.presentSheet(AnyView(
                        ContentUnavailableView {
                            Label("Couldn’t Save Highlight", systemImage: "highlighter")
                        } description: {
                            Text("Select the text again to retry.")
                        } actions: {
                            Button("Done") { self.navigation.dismissSheet() }
                        }
                    ), onDismiss: nil)
                }
            }
        }
        return [highlight, comment]
    }

    // MARK: - Modeless Annotation Toolbar

    private var annotateToolbarScopedID: ScopedID {
        ScopedID(moduleID: moduleID, id: Self.annotateToolbarModeID)
    }

    func toggleAnnotationToolbar(for logicalPath: String) {
        if services.editor.editorToolbarMode(for: logicalPath) == annotateToolbarScopedID {
            services.editor.setEditorToolbarMode(nil, logicalPath: logicalPath)
        } else {
            _ = projection(for: logicalPath)
            services.editor.setEditorToolbarMode(annotateToolbarScopedID, logicalPath: logicalPath)
        }
    }

    func editorToolbar(
        for modeID: String,
        logicalPath: String,
        hasSelection: Bool,
        origin: EditorOrigin
    ) -> EditorToolbarDescriptor? {
        guard modeID == Self.annotateToolbarModeID else { return nil }
        let threads = projection(for: logicalPath).threads
        let isHighlightLocked = lockedHighlightPaths.contains(logicalPath)
        let countBadge = threads.isEmpty ? nil : "\(threads.count)"

        let highlightItem = EditorToolbarItem(
            id: "pad.toolbar.highlight",
            title: isHighlightLocked ? "Highlight Tool (Active)" : (hasSelection ? "Highlight Selection" : "Highlight Tool"),
            systemImage: "highlighter",
            isSelected: isHighlightLocked,
            kind: .action { [weak self] in
                guard let self else { return }
                if self.lockedHighlightPaths.contains(logicalPath) {
                    self.lockedHighlightPaths.remove(logicalPath)
                    self.lastAutoHighlightedByPath.removeValue(forKey: logicalPath)
                    self.services.editor.invalidateEditorToolbar()
                } else if let selection = self.services.editor.selection(in: origin, logicalPath: logicalPath),
                          selection.logicalPath == logicalPath,
                          !selection.isCollapsed {
                    self.createHighlight(for: selection)
                } else {
                    self.lockedHighlightPaths.insert(logicalPath)
                    self.services.editor.invalidateEditorToolbar()
                }
            }
        )

        let commentItem = EditorToolbarItem(
            id: "pad.toolbar.comment",
            title: hasSelection ? "Comment on Selection" : "Comment Here",
            systemImage: "text.bubble",
            kind: .action { [weak self] in
                guard let self else { return }
                guard let selection = self.services.editor.selection(in: origin, logicalPath: logicalPath),
                      selection.logicalPath == logicalPath,
                      self.presentComment(from: selection) else {
                    self.promptToSelectPassage()
                    return
                }
            }
        )

        let indexItem = EditorToolbarItem(
            id: "pad.toolbar.index",
            title: "Annotations List",
            systemImage: "list.bullet.rectangle",
            badgeText: countBadge,
            kind: .popover { [weak self] in
                guard let self else { return AnyView(EmptyView()) }
                return AnyView(
                    PadAnnotationsPopoverView(
                        controller: self,
                        logicalPath: logicalPath,
                        origin: origin
                    )
                )
            }
        )

        return EditorToolbarDescriptor(
            id: annotateToolbarScopedID,
            title: "Annotations",
            items: [highlightItem, commentItem, indexItem]
        )
    }

    func onSelectionSettled(_ selection: EditorSelection, modeID: String) {
        guard modeID == Self.annotateToolbarModeID, !selection.isCollapsed else { return }
        let logicalPath = selection.logicalPath
        guard lockedHighlightPaths.contains(logicalPath) else { return }

        let docRevision = store?.documentRevision(for: logicalPath) ?? 0
        let record = AutoHighlightRecord(documentRevision: docRevision, range: selection.utf16SourceRange)
        if lastAutoHighlightedByPath[logicalPath] == record {
            return
        }
        let existingThreads = routes[logicalPath]?.threads ?? []
        let alreadyHighlighted = existingThreads.contains { thread in
            thread.resolvedAnchor.status != "orphaned"
                && thread.resolvedAnchor.utf16Start.map(Int.init) == selection.utf16SourceRange.lowerBound
                && thread.resolvedAnchor.utf16End.map(Int.init) == selection.utf16SourceRange.upperBound
        }
        guard !alreadyHighlighted else { return }

        lastAutoHighlightedByPath[logicalPath] = record
        createHighlight(for: selection)
    }

    func onToolbarDismissed(modeID: String, logicalPath: String) {
        guard modeID == Self.annotateToolbarModeID else { return }
        lockedHighlightPaths.remove(logicalPath)
        lastAutoHighlightedByPath.removeValue(forKey: logicalPath)
    }

    private func createHighlight(for selection: EditorSelection) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.createThread(
                body: nil,
                range: selection.utf16SourceRange,
                logicalPath: selection.logicalPath
            )
        }
    }

    func annotationCard(
        for decorationID: String,
        logicalPath: String,
        isFocused: Bool,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        AnyView(
            PadAnnotationCardView(
                controller: self,
                threadID: decorationID,
                state: projection(for: logicalPath),
                logicalPath: logicalPath,
                isFocused: isFocused,
                onDismiss: onDismiss
            )
        )
    }

    func presentComment(
        from selection: EditorSelection,
        waiter: SingleShotAction<PadCommentOutcome>? = nil
    ) -> Bool {
        let path = selection.logicalPath
        let overlay = EditorOverlay(
            id: "pad.new",
            moduleID: moduleID,
            logicalPath: path,
            anchorRange: selection.utf16SourceRange,
            passagePreview: selection.selectedText
        )
        let route = projection(for: path)
        guard route.observation?.status != .unavailable else { return false }
        let review = route.review
        let draft = PadReview.Draft(id: overlay.invocationID, passage: selection.selectedText, waiter: waiter)
        guard review.beginComment(draft) else { return false }
        guard services.editor.presentEditorOverlay(overlay, from: selection, onDismiss: nil) else {
            review.discard(draft.id)
            return false
        }
        guard let displayedBody = selection.displayedBody else {
            draft.captureFailed = true
            return true
        }
        let binding = route.binding
        let observation = route.observation
        let author = services.editor.currentUserName
        Task { @MainActor [weak self, weak draft, weak route] in
            guard let self, let observation, let store = self.store else {
                draft?.captureFailed = true
                return
            }
            if !observation.isCurrent || observation.revision == nil { await observation.settle() }
            guard let document = observation.revision?.document else {
                draft?.captureFailed = true
                return
            }
            let request = PadCaptureCommentRequest(
                binding: binding,
                expectedDocument: document,
                utf16Start: UInt32(max(0, selection.utf16SourceRange.lowerBound)),
                utf16End: UInt32(max(0, selection.utf16SourceRange.upperBound)),
                bodyOffset: UInt32(max(0, selection.bodyOffsetUTF16)),
                displayedBody: displayedBody
            )
            let response = try? await store.captureComment(
                logicalPath: path,
                request: request,
                author: author,
                role: "human"
            )
            guard let response, response.path == path,
                  route?.binding == nil || route?.binding == response.binding else {
                draft?.captureFailed = true
                return
            }
            draft?.capture = response.capture
        }
        return true
    }

    private func promptToSelectPassage() {
        navigation.presentSheet(AnyView(
            ContentUnavailableView {
                Label("Select a Passage", systemImage: "text.bubble")
            } description: {
                Text("Select text or place the caret in this note, then choose Comment Here again.")
            } actions: {
                Button("Done") { self.navigation.dismissSheet() }
            }
        ), onDismiss: nil)
    }

    func overlayView(
        for overlay: EditorOverlay,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        guard overlay.id == "pad.new" else { return nil }
        let review = review(for: overlay.logicalPath)
        guard let draft = review.drafts[overlay.invocationID.uuidString] else { return nil }
        return AnyView(
            PadNewCommentCardView(
                review: review,
                draft: draft,
                logicalPath: overlay.logicalPath,
                editor: services.editor,
                onDismiss: onDismiss
            )
        )
    }

    func projection(for logicalPath: String) -> Route {
        let route = routes[logicalPath] ?? Route()
        routes[logicalPath] = route
        if route.observation == nil {
            let observation = services.store.observeNoteReview(for: logicalPath)
            route.observation = observation
            route.changes = observation.changes.sink { [weak self, weak route] status in
                guard let self, let route else { return }
                switch status {
                case .loading, .unavailable:
                    self.clearProjection(route)
                    route.isLoading = status == .loading
                    route.error = status == .unavailable ? "The note is unavailable." : nil
                    self.invalidatePlacement(for: logicalPath)
                case .admitted(let revision):
                    if let binding = route.binding, binding.document != revision.document {
                        self.clearProjection(route)
                        route.review = PadReview()
                        route.binding = nil
                        route.incarnation = nil
                        self.invalidatePlacement(for: logicalPath)
                    }
                    self.load(route, for: logicalPath)
                }
            }
        }
        load(route, for: logicalPath)
        return route
    }

    func mountReview(for path: String) {
        projection(for: path).mounts += 1
    }

    func unmountReview(for path: String) {
        guard let route = routes[path], route.mounts > 0 else { return }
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

    private func load(_ route: Route, for path: String) {
        guard let observation = route.observation, let wanted = observation.revision,
              route.revision != wanted, route.failedRevision != wanted, route.load == nil else { return }
        route.isLoading = true
        route.load = Task { @MainActor [weak self, weak route] in
            guard let route else { return }
            defer {
                route.load = nil
                route.isLoading = false
            }
            while let self, let observation = route.observation,
                  let revision = observation.revision, route.revision != revision,
                  route.failedRevision != revision {
                if let existing = self.projectionFlights[revision.document] {
                    await existing.value
                    continue
                }
                let attachment = route.attachment
                self.projectionFlights[revision.document] = route.load
                defer { self.projectionFlights[revision.document] = nil }
                guard let store = self.store else {
                    self.clearProjection(route)
                    self.invalidatePlacement(for: path)
                    route.failedRevision = revision
                    route.error = "The note is unavailable."
                    return
                }
                let request = PadProjectionRequest(
                    binding: route.binding,
                    expectedDocument: revision.document,
                    basisDocument: route.binding?.document,
                    textRevision: route.textRevision,
                    anchors: route.anchors
                )
                let result: Result<PadProjectionResponse, Error>
                do {
                    result = .success(try await store.reviewProjection(
                        logicalPath: path,
                        request: request,
                        author: self.services.editor.currentUserName,
                        role: "human"
                    ))
                } catch {
                    result = .failure(error)
                }
                if !observation.isCurrent {
                    await observation.settle()
                }
                guard attachment == route.attachment, route.observation === observation,
                      revision == observation.revision else { continue }
                if case .failure(let error) = result,
                   case PadStoreError.superseded = error {
                    continue
                }
                guard observation.isCurrent else {
                    self.clearProjection(route)
                    self.invalidatePlacement(for: path)
                    return
                }
                switch result {
                case let .success(response):
                    guard response.binding.document == revision.document else {
                        self.clearProjection(route)
                        self.invalidatePlacement(for: path)
                        return
                    }
                    if let review = self.reviews[response.binding] {
                        review.adoptUnboundDrafts(from: route.review, for: response.binding.document)
                        route.review = review
                    } else {
                        if route.binding != nil, route.binding != response.binding { route.review = PadReview() }
                        self.reviews[response.binding] = route.review
                    }
                    if route.binding != response.binding || route.incarnation != response.incarnation {
                        route.placements = [:]
                        route.sourceBasis = nil
                    }
                    route.binding = response.binding
                    route.incarnation = response.incarnation
                    let oldPlacements = Self.presentationCoordinates(route.threads)
                    let oldMarkdown = route.sourceBasis
                    route.textRevision = response.textRevision
                    if let markdown = response.markdown {
                        route.sourceBasis = EditorSourceBasis(markdown: markdown)
                    }
                    var placements: [String: PadResolvedAnchor] = [:]
                    var anchors: [String: PadNoteAnchor] = [:]
                    route.threads = response.threads.compactMap { thread in
                        guard let resolved = response.placements[thread.id] ?? route.placements[thread.id] else {
                            return nil
                        }
                        placements[thread.id] = resolved
                        anchors[thread.id] = thread.anchor
                        return PadThread(
                            id: thread.id,
                            createdAtMs: thread.createdAtMs,
                            resolvedAnchor: resolved,
                            messages: thread.messages,
                            question: thread.question
                        )
                    }
                    route.anchors = anchors
                    route.placements = placements
                    route.revision = revision
                    route.error = nil
                    if oldPlacements != Self.presentationCoordinates(route.threads) || oldMarkdown != route.sourceBasis {
                        self.invalidatePlacement(for: path)
                    }
                case let .failure(error):
                    if case PadStoreError.unavailable = error {
                        self.clearProjection(route)
                        self.invalidatePlacement(for: path)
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

    private static func presentationCoordinates(_ threads: [PadThread]) -> [PresentationCoordinates] {
        threads.map { .init(id: $0.id, range: $0.placement, isQuestion: $0.question != nil, isHighlight: $0.isHighlight) }
    }

    private func invalidatePlacement(for path: String) {
        services.editor.invalidateDecorations(for: path)
        services.editor.invalidateAnchoredBlocks(for: path)
    }

    func createThread(
        body: String?,
        range: Range<Int>,
        logicalPath: String
    ) async -> PadCreateThreadResult? {
        guard let store = self.store else { return nil }
        guard let response = try? await store.createThread(
            logicalPath: logicalPath,
            utf16Start: UInt32(max(0, range.lowerBound)),
            utf16End: UInt32(max(0, range.upperBound)),
            body: body,
            author: services.editor.currentUserName,
            role: "human"
        ) else {
            return nil
        }
        _ = projection(for: logicalPath)
        return response
    }

    func deleteThread(
        threadID: String,
        logicalPath: String
    ) async -> Bool {
        guard let store = self.store else { return false }
        guard (try? await store.deleteThread(
            logicalPath: logicalPath,
            threadID: threadID,
            author: services.editor.currentUserName,
            role: "human"
        )) != nil else {
            return false
        }
        _ = projection(for: logicalPath)
        return true
    }
}

private struct PadInlineQuestion: View {
    let state: PadController.Route
    let input: AnchoredBlockInput
    let actions: BlockFocusActions
    let editor: any EditorService

    var body: some View {
        if let thread = state.threads.first(where: { $0.id == input.blockID }) {
            PadQuestionView(
                thread: thread,
                review: state.review,
                logicalPath: input.noteLogicalPath,
                editor: editor,
                allowsEditing: input.allowsEditing,
                focusActions: actions,
                focusRequest: input.focusRequest,
                isBlockFocused: input.isFocused
            )
        }
    }
}

struct PadThread: Identifiable, Hashable, Sendable {
    let id: String
    let createdAtMs: Int64
    let resolvedAnchor: PadResolvedAnchor
    let messages: [PadMessage]
    let question: PadQuestion?

    var savedAnswer: PadMessage? { messages.first { $0.answer != nil } }
    var placement: Range<Int>? {
        guard resolvedAnchor.status != "orphaned",
              let start = resolvedAnchor.utf16Start,
              let end = resolvedAnchor.utf16End else { return nil }
        return Int(start)..<Int(max(start, end))
    }
    var isHighlight: Bool { messages.isEmpty }
    var commentPrompt: String { isHighlight ? "Comment…" : "Reply…" }
}
