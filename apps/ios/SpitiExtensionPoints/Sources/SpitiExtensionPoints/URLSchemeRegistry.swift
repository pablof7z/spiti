import Foundation
import Observation

public enum URLResolution: Equatable, Sendable {
    case unhandled
    case system
    case invalid
    case pane(
        descriptor: PaneDescriptor,
        actionTitle: String,
        capabilities: OpenTargetCapabilities,
        noteLinkCapabilities: OpenTargetCapabilities? = nil,
        hoverLabel: String? = nil
    )
}

public struct LinkPresentation: Equatable, Hashable, Sendable {
    public let title: String?
    public let subtitle: String?
    public let icon: ExtensionIcon?

    public init(title: String? = nil, subtitle: String? = nil, icon: ExtensionIcon? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
    }
}

/// Custom URI scheme router + `@Observable` link presentation invalidator.
@MainActor
public final class URLRouteRegistry {
    @Observable
    @MainActor
    public final class LinkInvalidator {
        public private(set) var revision: Int = 0
        public var onInvalidate: (@MainActor () -> Void)?

        public init() {}

        public func invalidate() {
            revision &+= 1
            onInvalidate?()
        }
    }

    public let linkInvalidator = LinkInvalidator()
    private var routesByScheme: [String: @MainActor (URL) -> URLResolution] = [:]
    private var linkPresentersByScheme: [String: @MainActor (URL) -> LinkPresentation?] = [:]

    public init() {}

    public func register(
        schemes: [String],
        resolve: @escaping @MainActor (URL) -> URLResolution,
        linkPresentation: (@MainActor (URL) -> LinkPresentation?)? = nil
    ) {
        for rawScheme in schemes {
            let normalized = rawScheme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty else { continue }
            routesByScheme[normalized] = resolve
            if let linkPresentation {
                linkPresentersByScheme[normalized] = linkPresentation
            }
        }
    }

    public func resolve(_ url: URL) -> URLResolution {
        guard let scheme = url.scheme?.lowercased(),
              let handler = routesByScheme[scheme] else {
            return .unhandled
        }
        return handler(url)
    }

    public func linkPresentation(for url: URL) -> LinkPresentation? {
        guard let scheme = url.scheme?.lowercased(),
              let presenter = linkPresentersByScheme[scheme] else {
            return nil
        }
        return presenter(url)
    }
}
