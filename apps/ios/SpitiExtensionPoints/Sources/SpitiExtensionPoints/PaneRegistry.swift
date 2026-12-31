import Foundation
import Observation
import SwiftUI

public struct PanePresentation: Equatable, Hashable, Sendable {
    public let subtitle: String?
    public let icon: ExtensionIcon

    public init(subtitle: String? = nil, icon: ExtensionIcon) {
        self.subtitle = subtitle
        self.icon = icon
    }
}

/// Host-provided untyped pane callbacks adapted into typed `PaneContext<P>` by `PaneRegistry`.
@MainActor
public struct RawPaneContext {
    public let paneID: UUID
    public let isActive: Bool
    public let isMultiPane: Bool
    public let canGoBack: Bool
    public let canGoForward: Bool
    public let updateTitle: (String) -> Void
    public let updatePayloadJSON: (String) -> Void
    public let goBack: () -> Void
    public let goForward: () -> Void
    public let focus: () -> Void
    public let close: () -> Void
    public let onHoverURL: (String?) -> Void
    public let openSidebar: (() -> Void)?

    public init(
        paneID: UUID,
        isActive: Bool,
        isMultiPane: Bool = false,
        canGoBack: Bool = false,
        canGoForward: Bool = false,
        updateTitle: @escaping (String) -> Void = { _ in },
        updatePayloadJSON: @escaping (String) -> Void = { _ in },
        goBack: @escaping () -> Void = {},
        goForward: @escaping () -> Void = {},
        focus: @escaping () -> Void = {},
        close: @escaping () -> Void = {},
        onHoverURL: @escaping (String?) -> Void = { _ in },
        openSidebar: (() -> Void)? = nil
    ) {
        self.paneID = paneID
        self.isActive = isActive
        self.isMultiPane = isMultiPane
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.updateTitle = updateTitle
        self.updatePayloadJSON = updatePayloadJSON
        self.goBack = goBack
        self.goForward = goForward
        self.focus = focus
        self.close = close
        self.onHoverURL = onHoverURL
        self.openSidebar = openSidebar
    }
}

/// Typed pane context handed to registered SwiftUI pane factories.
/// Encodes payload updates through `PaneCodec` so SwiftUI pane views never touch JSON codecs.
@MainActor
public struct PaneContext<P: PanePayload> {
    public let paneID: UUID
    public let isActive: Bool
    public let isMultiPane: Bool
    public let canGoBack: Bool
    public let canGoForward: Bool
    public let updateTitle: (String) -> Void
    public let updatePayload: (P) -> Void
    public let goBack: () -> Void
    public let goForward: () -> Void
    public let focus: () -> Void
    public let close: () -> Void
    public let onHoverURL: (String?) -> Void
    public let openSidebar: (() -> Void)?

    public init(
        paneID: UUID,
        isActive: Bool,
        isMultiPane: Bool = false,
        canGoBack: Bool = false,
        canGoForward: Bool = false,
        updateTitle: @escaping (String) -> Void = { _ in },
        updatePayload: @escaping (P) -> Void = { _ in },
        goBack: @escaping () -> Void = {},
        goForward: @escaping () -> Void = {},
        focus: @escaping () -> Void = {},
        close: @escaping () -> Void = {},
        onHoverURL: @escaping (String?) -> Void = { _ in },
        openSidebar: (() -> Void)? = nil
    ) {
        self.paneID = paneID
        self.isActive = isActive
        self.isMultiPane = isMultiPane
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.updateTitle = updateTitle
        self.updatePayload = updatePayload
        self.goBack = goBack
        self.goForward = goForward
        self.focus = focus
        self.close = close
        self.onHoverURL = onHoverURL
        self.openSidebar = openSidebar
    }
}

/// Typed registry for custom workspace panes (zero JSON codecs in this SwiftUI file).
@MainActor
public final class PaneRegistry {
    @Observable
    @MainActor
    public final class Invalidator {
        public private(set) var revision: Int = 0

        public init() {}

        public func invalidate() {
            revision &+= 1
        }
    }

    public let presentationInvalidator = Invalidator()
    public let navigationInvalidator = Invalidator()

    private struct AnyPaneHandler {
        let makeView: @MainActor (PaneDescriptor, RawPaneContext) -> AnyView?
        let makeLeadingToolbarView: (@MainActor (PaneDescriptor, RawPaneContext, CGFloat) -> AnyView?)?
        let presentation: @MainActor (UUID, PaneDescriptor) -> PanePresentation
        let duplicateForSplit: @MainActor (UUID, PaneDescriptor) -> PaneDescriptor?
        let onClose: (@MainActor ([UUID]) -> Void)?
        let canGoBack: (@MainActor (UUID) -> Bool)?
        let canGoForward: (@MainActor (UUID) -> Bool)?
        let goBack: (@MainActor (UUID) -> Bool)?
        let goForward: (@MainActor (UUID) -> Bool)?
        let canFocusLocationBar: (@MainActor (UUID) -> Bool)?
        let focusLocationBar: (@MainActor (UUID) -> Bool)?
    }

    private var handlers: [String: AnyPaneHandler] = [:]

    public init() {}

    public func register<P: PanePayload>(
        _ payloadType: P.Type,
        presentation: @escaping @MainActor (UUID, P, PaneDescriptor) -> PanePresentation = { _, _, d in
            PanePresentation(subtitle: nil, icon: .systemSymbol(d.systemImage))
        },
        duplicateForSplit: (@MainActor (UUID, P, PaneDescriptor) -> P?)? = nil,
        onClose: (@MainActor ([UUID]) -> Void)? = nil,
        makeLeadingToolbarView: (@MainActor (P, PaneContext<P>, CGFloat) -> AnyView?)? = nil,
        canGoBack: (@MainActor (UUID) -> Bool)? = nil,
        canGoForward: (@MainActor (UUID) -> Bool)? = nil,
        goBack: (@MainActor (UUID) -> Bool)? = nil,
        goForward: (@MainActor (UUID) -> Bool)? = nil,
        canFocusLocationBar: (@MainActor (UUID) -> Bool)? = nil,
        focusLocationBar: (@MainActor (UUID) -> Bool)? = nil,
        makeInvalidPayloadView: (@MainActor (PaneDescriptor) -> AnyView)? = nil,
        makeView: @escaping @MainActor (P, PaneContext<P>) -> AnyView?
    ) {
        let makeTypedContext: @MainActor (RawPaneContext) -> PaneContext<P> = { raw in
            PaneContext<P>(
                paneID: raw.paneID,
                isActive: raw.isActive,
                isMultiPane: raw.isMultiPane,
                canGoBack: raw.canGoBack,
                canGoForward: raw.canGoForward,
                updateTitle: raw.updateTitle,
                updatePayload: { nextPayload in
                    if let json = try? PaneCodec.encode(nextPayload) {
                        raw.updatePayloadJSON(json)
                    }
                },
                goBack: raw.goBack,
                goForward: raw.goForward,
                focus: raw.focus,
                close: raw.close,
                onHoverURL: raw.onHoverURL,
                openSidebar: raw.openSidebar
            )
        }

        handlers[P.paneKind] = AnyPaneHandler(
            makeView: { descriptor, raw in
                guard let payload = try? PaneCodec.decode(P.self, from: descriptor.payloadJSON) else {
                    return makeInvalidPayloadView?(descriptor)
                }
                return makeView(payload, makeTypedContext(raw))
            },
            makeLeadingToolbarView: makeLeadingToolbarView.map { factory in
                { descriptor, raw, maxWidth in
                    guard let payload = try? PaneCodec.decode(P.self, from: descriptor.payloadJSON) else {
                        return nil
                    }
                    return factory(payload, makeTypedContext(raw), maxWidth)
                }
            },
            presentation: { paneID, descriptor in
                guard let payload = try? PaneCodec.decode(P.self, from: descriptor.payloadJSON) else {
                    return PanePresentation(subtitle: nil, icon: .systemSymbol(descriptor.systemImage))
                }
                return presentation(paneID, payload, descriptor)
            },
            duplicateForSplit: { sourcePaneID, descriptor in
                guard let duplicateForSplit,
                      let payload = try? PaneCodec.decode(P.self, from: descriptor.payloadJSON),
                      let nextPayload = duplicateForSplit(sourcePaneID, payload, descriptor) else {
                    return nil
                }
                return try? descriptor.withUpdatedPayload(nextPayload)
            },
            onClose: onClose,
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            goBack: goBack,
            goForward: goForward,
            canFocusLocationBar: canFocusLocationBar,
            focusLocationBar: focusLocationBar
        )
    }

    public func canHandle(kind: String) -> Bool {
        handlers[kind] != nil
    }

    public func makeView(descriptor: PaneDescriptor, rawContext: RawPaneContext) -> AnyView? {
        handlers[descriptor.kind]?.makeView(descriptor, rawContext)
    }

    public func makeLeadingToolbarView(
        descriptor: PaneDescriptor,
        rawContext: RawPaneContext,
        maxWidth: CGFloat
    ) -> AnyView? {
        handlers[descriptor.kind]?.makeLeadingToolbarView?(descriptor, rawContext, maxWidth)
    }

    public func hasLeadingToolbarView(kind: String) -> Bool {
        handlers[kind]?.makeLeadingToolbarView != nil
    }

    public func presentation(paneID: UUID, descriptor: PaneDescriptor) -> PanePresentation {
        if let handler = handlers[descriptor.kind] {
            return handler.presentation(paneID, descriptor)
        }
        return PanePresentation(subtitle: nil, icon: .systemSymbol(descriptor.systemImage))
    }

    public func duplicateForSplit(sourcePaneID: UUID, descriptor: PaneDescriptor) -> PaneDescriptor? {
        handlers[descriptor.kind]?.duplicateForSplit(sourcePaneID, descriptor)
    }

    public func notifyClosed(_ paneIDs: [UUID]) {
        guard !paneIDs.isEmpty else { return }
        for handler in handlers.values {
            handler.onClose?(paneIDs)
        }
    }

    public func canGoBack(paneID: UUID, kind: String) -> Bool {
        handlers[kind]?.canGoBack?(paneID) ?? false
    }

    public func canGoForward(paneID: UUID, kind: String) -> Bool {
        handlers[kind]?.canGoForward?(paneID) ?? false
    }

    public func goBack(paneID: UUID, kind: String) -> Bool {
        handlers[kind]?.goBack?(paneID) ?? false
    }

    public func goForward(paneID: UUID, kind: String) -> Bool {
        handlers[kind]?.goForward?(paneID) ?? false
    }

    public func canFocusLocationBar(paneID: UUID, kind: String) -> Bool {
        handlers[kind]?.canFocusLocationBar?(paneID) ?? false
    }

    public func focusLocationBar(paneID: UUID, kind: String) -> Bool {
        handlers[kind]?.focusLocationBar?(paneID) ?? false
    }
}
