import Foundation
import WebKit

enum InnerTubeError: Error, Equatable {
    case signedOut, authExpired, http(Int), transport
}

enum SearchFilter: Sendable {
    case songs, featuredPlaylists

    /// Values from ytmusicapi's `get_search_params` (ytmusicapi/parsers/search.py).
    var params: String {
        switch self {
        case .songs: "EgWKAQIIAWoMEA4QChADEAQQCRAF"
        case .featuredPlaylists: "EgeKAQQoADgBagwQDhAKEAMQBBAJEAU="
        }
    }
}

final class InnerTubeClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    typealias CookieSource = @Sendable () async -> [HTTPCookie]

    static let clientVersion = "1.20261124.13.00"
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"

    private let cookies: CookieSource
    private let transport: Transport
    private let now: @Sendable () -> Date

    init(
        cookies: @escaping CookieSource,
        transport: @escaping Transport = InnerTubeClient.urlSession,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.cookies = cookies
        self.transport = transport
        self.now = now
    }

    /// Refuses redirects, so the Cookie and Authorization headers only ever go to music.youtube.com.
    private static let session = URLSession(configuration: .default, delegate: NoRedirects(), delegateQueue: nil)

    static let urlSession: Transport = { request in
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    static let live: CookieSource = { @MainActor in
        await WKWebsiteDataStore.default().httpCookieStore.allCookies()
    }

    func search(_ query: String, filter: SearchFilter?) async throws(InnerTubeError) -> [YTMItem] {
        var body: [String: Any] = ["query": query]
        if let filter { body["params"] = filter.params }
        let data = try await send(endpoint: "search", body: body)
        return SearchResultsParser.parse(data)
    }

    func account() async throws(InnerTubeError) -> YTMAccount {
        let data = try await send(endpoint: "account/account_menu", body: [:])
        guard let account = AccountMenuParser.parse(data) else { throw .signedOut }
        return account
    }

    func makeRequest(endpoint: String, body: [String: Any], cookies: [HTTPCookie]) throws(InnerTubeError) -> URLRequest {
        guard let sapisid = InnerTubeAuth.sapisid(in: cookies) else { throw .signedOut }
        guard let url = URL(string: "\(InnerTubeAuth.origin)/youtubei/v1/\(endpoint)?prettyPrint=false") else {
            throw .transport
        }
        var full = body
        full["context"] = [
            "client": [
                "clientName": "WEB_REMIX",
                "clientVersion": Self.clientVersion,
                "hl": "en",
                "gl": "US",
            ],
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: full) else { throw .transport }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.httpShouldHandleCookies = false
        let timestamp = Int(now().timeIntervalSince1970)
        request.setValue(InnerTubeAuth.cookieHeader(cookies), forHTTPHeaderField: "Cookie")
        request.setValue(InnerTubeAuth.authorization(sapisid: sapisid, timestamp: timestamp), forHTTPHeaderField: "Authorization")
        request.setValue(InnerTubeAuth.origin, forHTTPHeaderField: "Origin")
        request.setValue(InnerTubeAuth.origin, forHTTPHeaderField: "X-Origin")
        request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private func send(endpoint: String, body: [String: Any]) async throws(InnerTubeError) -> Data {
        let current = await cookies()
        let request = try makeRequest(endpoint: endpoint, body: body, cookies: current)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw .transport
        }
        switch response.statusCode {
        case 200..<300: return data
        case 401, 403: throw .authExpired
        default: throw .http(response.statusCode)
        }
    }
}

/// A redirect comes back as its own 3xx response instead of being followed.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
