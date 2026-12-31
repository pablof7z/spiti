import Foundation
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
        close: @escaping () -> Void = {}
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
        close: @escaping () -> Void = {}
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
    }
}

/// Typed registry for custom workspace panes (zero JSON codecs in this SwiftUI file).
@MainActor
public final class PaneRegistry {
    private struct AnyPaneHandler {
        let makeView: @MainActor (PaneDescriptor, RawPaneContext) -> AnyView?
        let presentation: @MainActor (UUID, PaneDescriptor) -> PanePresentation
        let duplicateForSplit: @MainActor (UUID, PaneDescriptor) -> PaneDescriptor?
        let onClose: (@MainActor ([UUID]) -> Void)?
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
        makeInvalidPayloadView: (@MainActor (PaneDescriptor) -> AnyView)? = nil,
        makeView: @escaping @MainActor (P, PaneContext<P>) -> AnyView?
    ) {
        handlers[P.paneKind] = AnyPaneHandler(
            makeView: { descriptor, raw in
                guard let payload = try? PaneCodec.decode(P.self, from: descriptor.payloadJSON) else {
                    return makeInvalidPayloadView?(descriptor)
                }
                let typedContext = PaneContext<P>(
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
                    close: raw.close
                )
                return makeView(payload, typedContext)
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
            onClose: onClose
        )
    }

    public func canHandle(kind: String) -> Bool {
        handlers[kind] != nil
    }

    public func makeView(descriptor: PaneDescriptor, rawContext: RawPaneContext) -> AnyView? {
        handlers[descriptor.kind]?.makeView(descriptor, rawContext)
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
}
