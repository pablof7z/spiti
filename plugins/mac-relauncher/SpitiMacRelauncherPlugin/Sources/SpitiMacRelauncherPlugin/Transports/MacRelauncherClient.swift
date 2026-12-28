import Foundation

public struct MacRelauncherStatusPayload: Codable, Equatable, Sendable {
    public let generation: Int
    public let requestedAt: String?
    public let stagedBuild: String?
    public let group: String
    public let changelogPaths: [String]
    public let staged: Bool

    public init(
        generation: Int,
        requestedAt: String? = nil,
        stagedBuild: String? = nil,
        group: String = "personal",
        changelogPaths: [String] = [],
        staged: Bool
    ) {
        self.generation = generation
        self.requestedAt = requestedAt
        self.stagedBuild = stagedBuild
        self.group = group
        self.changelogPaths = changelogPaths
        self.staged = staged
    }
}

public struct MacRelauncherAppliedChangesPayload: Codable, Equatable, Sendable {
    public let group: String
    public let changelogPaths: [String]
    public let sinceLastLaunchPath: String?

    public init(
        group: String = "personal",
        changelogPaths: [String] = [],
        sinceLastLaunchPath: String? = nil
    ) {
        self.group = group
        self.changelogPaths = changelogPaths
        self.sinceLastLaunchPath = sinceLastLaunchPath
    }
}

/// Loopback HTTP client for the local Spiti Mac relauncher helper daemon.
enum MacRelauncherClient {
    static let defaultPort = 47291

    private static var baseURL: URL {
        let port = Int(ProcessInfo.processInfo.environment["SPITI_MAC_RESTART_PORT"] ?? "") ?? defaultPort
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.timeoutIntervalForResource = 2.0
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static func fetchStatus() async -> MacRelauncherStatusPayload? {
        let url = baseURL.appendingPathComponent("status")
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200 else {
            return nil
        }
        return try? JSONDecoder().decode(MacRelauncherStatusPayload.self, from: data)
    }

    static func consumeAppliedChanges() async -> MacRelauncherAppliedChangesPayload? {
        var request = URLRequest(url: baseURL.appendingPathComponent("consume-applied-changes"))
        request.httpMethod = "POST"
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200 else {
            return nil
        }
        return try? JSONDecoder().decode(MacRelauncherAppliedChangesPayload.self, from: data)
    }

    static func postRestartNow(headless: Bool) async -> Bool {
        var components = URLComponents(url: baseURL.appendingPathComponent("restart-now"), resolvingAgainstBaseURL: false)
        if headless {
            components?.queryItems = [URLQueryItem(name: "headless", value: "1")]
        }
        guard let url = components?.url else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return false
        }
        return http.statusCode == 200
    }
}
