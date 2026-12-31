import Foundation
import SpitiExtensionPoints

/// Typed payload persisted in `PaneDescriptor` for embedded browser panes.
public struct BrowserPanePayload: PanePayload {
    public static let paneKind = "browser"
    public static let blankURLString = "about:blank"
    public static let blankURL = URL(string: blankURLString)!

    public var url: String

    public init(url: String = BrowserPanePayload.blankURLString) {
        self.url = url
    }
}

/// Pure-Foundation URL normalization and validation helpers for browser panes.
public enum BrowserURLUtils {
    public static func isBlankURL(_ url: URL) -> Bool {
        url.absoluteString.caseInsensitiveCompare(BrowserPanePayload.blankURLString) == .orderedSame
    }

    public static func isBlankURLString(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(BrowserPanePayload.blankURLString) == .orderedSame
    }

    public static func isLocalWebHost(_ host: String) -> Bool {
        host == "localhost"
            || host == "127.0.0.1"
            || host == "::1"
            || host.hasSuffix(".local")
    }

    /// Validates an explicit `http://` or `https://` URL with a non-empty host.
    public static func webURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              let url = components.url else {
            return nil
        }
        return url
    }

    /// Validates a URL suitable for a browser pane: either `about:blank` or a valid `http`/`https` URL.
    public static func browserPaneURL(from raw: String) -> URL? {
        if isBlankURLString(raw) {
            return BrowserPanePayload.blankURL
        }
        return webURL(from: raw)
    }

    /// Normalizes user-typed location bar input into a navigable `http`/`https` URL.
    public static func navigableWebURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else {
            return nil
        }
        if let direct = webURL(from: trimmed) {
            return direct
        }
        if trimmed.contains("://") {
            return nil
        }
        let lowered = trimmed.lowercased()
        let firstSegment = lowered.split(separator: "/", maxSplits: 1).first.map(String.init) ?? lowered
        let hostPart = firstSegment.split(separator: ":", maxSplits: 1).first.map(String.init) ?? firstSegment
        guard !hostPart.isEmpty else { return nil }
        let isLocal = isLocalWebHost(hostPart)
        let hasDot = hostPart.contains(".") && !hostPart.hasPrefix(".") && !hostPart.hasSuffix(".")
        guard isLocal || hasDot else { return nil }
        let scheme = isLocal ? "http" : "https"
        return webURL(from: "\(scheme)://\(trimmed)")
    }

    public static func displayHost(for url: URL) -> String {
        if isBlankURL(url) {
            return "Browser"
        }
        guard let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty else {
            return url.absoluteString
        }
        if host.lowercased().hasPrefix("www."), host.count > 4 {
            return String(host.dropFirst(4))
        }
        return host
    }

    public static func makeDescriptor(url: URL, title: String? = nil) -> PaneDescriptor {
        let payload = BrowserPanePayload(url: url.absoluteString)
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (trimmed?.isEmpty == false) ? trimmed! : displayHost(for: url)
        return (try? PaneDescriptor(payload: payload, title: resolvedTitle, systemImage: "globe"))
            ?? PaneDescriptor(kind: BrowserPanePayload.paneKind, title: resolvedTitle, systemImage: "globe", payloadJSON: "{}")
    }
}
