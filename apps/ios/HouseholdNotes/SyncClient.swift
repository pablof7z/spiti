import Foundation

final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class SyncClient {
    let origin: URL
    private let session: URLSession

    init(origin: URL) {
        self.origin = origin
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
    }

    func issueInvite(token: String) async throws -> String {
        struct IssuedInvite: Decodable { let token: String }
        var request = URLRequest(url: origin.appending(path: "v1/invites"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SyncFailure.unavailable }
        switch http.statusCode {
        case 200, 201: return try JSONDecoder().decode(IssuedInvite.self, from: data).token
        case 401: throw SyncFailure.approvalRequired
        default: throw SyncFailure.unavailable
        }
    }

    func exchange(_ mutation: Mutation?, token: String, liveWriteID: UUID?) async throws -> Exchange {
        var request = URLRequest(url: origin.appending(path: "v1/sync"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let liveWriteID { request.setValue(liveWriteID.uuidString.lowercased(), forHTTPHeaderField: "X-Notes-Live-Write") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        request.httpBody = try encoder.encode(SyncRequest(mutation: mutation))
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SyncFailure.unavailable }
        switch http.statusCode {
        case 200: return try JSONDecoder().decode(Exchange.self, from: data)
        case 400: throw SyncFailure.invalidRequest
        case 401: throw SyncFailure.approvalRequired
        case 409:
            struct FailureBody: Decodable { let code: String }
            let error = try? JSONDecoder().decode(FailureBody.self, from: data)
            throw error?.code == "stale_review" ? SyncFailure.staleReview : SyncFailure.incompatibleState
        case 413: throw SyncFailure.requestTooLarge
        default: throw SyncFailure.unavailable
        }
    }
}
