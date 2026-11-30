import CryptoKit
import Foundation
import Testing
@testable import TuneNook

private final class FixtureToken {}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

struct InnerTubeClientTests {
    private func fixture(_ name: String) -> Data {
        let url = Bundle(for: FixtureToken.self).url(forResource: name, withExtension: "json")!
        return try! Data(contentsOf: url)
    }

    private func sha1Hex(_ s: String) -> String {
        Insecure.SHA1.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func cookie(_ name: String, _ value: String, _ domain: String) -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: "/"])!
    }

    private var signedIn: [HTTPCookie] { [cookie("SAPISID", "abc/DEF", ".youtube.com")] }

    private func client(
        cookies: [HTTPCookie],
        transport: @escaping InnerTubeClient.Transport = { _ in throw URLError(.cannotConnectToHost) }
    ) -> InnerTubeClient {
        InnerTubeClient(cookies: { cookies }, transport: transport, now: { Date(timeIntervalSince1970: 1_700_000_000) })
    }

    private func response(_ request: URLRequest, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    @Test func authorizationMatchesKnownHash() {
        #expect(InnerTubeAuth.authorization(sapisid: "abc/DEF", timestamp: 1_700_000_000)
            == "SAPISIDHASH 1700000000_" + sha1Hex("1700000000 abc/DEF https://music.youtube.com"))
    }

    @Test func picksSapisidFromYouTubeOnly() {
        let c = [cookie("SAPISID", "g", ".google.com"), cookie("__Secure-3PAPISID", "y", ".youtube.com")]
        #expect(InnerTubeAuth.sapisid(in: c) == "y")
        #expect(InnerTubeAuth.cookieHeader(c) == "__Secure-3PAPISID=y")
    }

    @Test func requestHasHeadersAndBody() throws {
        let request = try client(cookies: signedIn).makeRequest(endpoint: "search", body: ["query": "lofi"], cookies: signedIn)
        #expect(request.url?.absoluteString == "https://music.youtube.com/youtubei/v1/search?prettyPrint=false")
        #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("SAPISIDHASH ") == true)
        #expect(request.value(forHTTPHeaderField: "X-Goog-AuthUser") == "0")
        #expect(request.value(forHTTPHeaderField: "Origin") == "https://music.youtube.com")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        #expect((body["context"] as? [String: Any]).flatMap { $0["client"] as? [String: Any] }?["clientName"] as? String == "WEB_REMIX")
        #expect(body["query"] as? String == "lofi")
        #expect(body["params"] == nil)
    }

    @Test func signedOutSkipsNetwork() async {
        let calls = CallCounter()
        let c = client(cookies: []) { request in calls.increment(); return (Data(), self.response(request, 200)) }
        await #expect(throws: InnerTubeError.signedOut) { try await c.search("lofi", filter: nil) }
        #expect(calls.count == 0)
    }

    @Test func unauthorizedBecomesAuthExpired() async {
        for (status, expected) in [(401, InnerTubeError.authExpired), (403, .authExpired), (500, .http(500))] {
            let c = client(cookies: signedIn) { request in (Data(), self.response(request, status)) }
            await #expect(throws: expected) { try await c.search("lofi", filter: nil) }
        }
    }

    @Test func transportFailureIsTransport() async {
        let c = client(cookies: signedIn)
        await #expect(throws: InnerTubeError.transport) { try await c.search("lofi", filter: .songs) }
    }

    @Test func searchReturnsParsedItems() async throws {
        let data = fixture("ytm-search-songs")
        let c = client(cookies: signedIn) { request in (data, self.response(request, 200)) }
        let items = try await c.search("lofi", filter: .songs)
        #expect(!items.isEmpty)
    }

    @Test func parsesAccountMenu() {
        #expect(AccountMenuParser.parse(fixture("ytm-account-menu"))
            == YTMAccount(name: "Test User", photoURL: URL(string: "https://example.com/photo.jpg")))
        #expect(AccountMenuParser.parse(Data("{}".utf8)) == nil)
    }
}
