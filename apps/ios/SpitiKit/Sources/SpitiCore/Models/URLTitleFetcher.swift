import Foundation

// MARK: - Background HTML Title Fetcher for Smart URL Paste

public enum URLTitleFetcher {
    private static let maxBytes = 65_536

    private final class RedirectGuardDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            if let nextURL = request.url, SmartURLPaste.isPublicFetchableURL(nextURL) {
                completionHandler(request)
            } else {
                completionHandler(nil)
            }
        }
    }

    public static func fetchTitle(for url: URL) async -> String? {
        guard SmartURLPaste.isPublicFetchableURL(url) else { return nil }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 4
        config.waitsForConnectivity = false
        config.httpAdditionalHeaders = [
            "Accept": "text/html,application/xhtml+xml",
        ]

        let delegate = RedirectGuardDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 4
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            if let finalURL = http.url, !SmartURLPaste.isPublicFetchableURL(finalURL) {
                return nil
            }

            let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
            let isExplicitHTML = contentType.contains("text/html") || contentType.contains("application/xhtml+xml")
            if !contentType.isEmpty && !isExplicitHTML {
                let isDefinitelyNonHTML = contentType.hasPrefix("image/")
                    || contentType.hasPrefix("video/")
                    || contentType.hasPrefix("audio/")
                    || contentType.contains("application/pdf")
                    || contentType.contains("application/json")
                    || contentType.contains("application/octet-stream")
                    || contentType.contains("application/zip")
                if isDefinitelyNonHTML {
                    return nil
                }
            }

            var data = Data()
            data.reserveCapacity(16_384)
            for try await byte in bytes {
                data.append(byte)
                if data.count >= maxBytes {
                    break
                }
            }

            guard !data.isEmpty else { return nil }
            let html = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
            guard let html else { return nil }

            if !isExplicitHTML {
                let lowered = html.lowercased()
                guard lowered.contains("<title") || lowered.contains("og:title") || lowered.contains("twitter:title") else {
                    return nil
                }
            }

            return SmartURLPaste.extractHTMLTitle(from: html)
        } catch {
            return nil
        }
    }
}
