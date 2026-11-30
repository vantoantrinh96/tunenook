import Foundation
import Testing
@testable import TuneNook

private final class FixtureToken {}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

@MainActor
struct YouTubeAccountTests {
    private func fixture(_ name: String) -> Data {
        let url = Bundle(for: FixtureToken.self).url(forResource: name, withExtension: "json")!
        return try! Data(contentsOf: url)
    }

    private let sapisid = HTTPCookie(properties: [.name: "SAPISID", .value: "abc", .domain: ".youtube.com", .path: "/"])!

    private func make(
        signedIn: Bool = true,
        status: Int = 200,
        log: Box<[String]> = Box([]),
        calls: Box<Int> = Box(0)
    ) -> (YouTubeAccount, Box<[HTTPCookie]>, Box<[String]>) {
        let cookies = Box<[HTTPCookie]>(signedIn ? [sapisid] : [])
        let body = fixture("ytm-account-menu")
        let client = InnerTubeClient(
            cookies: { cookies.value },
            transport: { request in
                calls.value += 1
                return (status == 200 ? body : Data(),
                        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            })
        let account = YouTubeAccount(client: client, cookies: { cookies.value }, clearWebsiteData: { log.value.append("clear") })
        return (account, cookies, log)
    }

    @Test func noCookieMeansSignedOut() async {
        let (account, _, _) = make(signedIn: false)
        await account.refresh()
        #expect(account.state == .signedOut)
        #expect(!account.isSignedIn)
    }

    @Test func cookieAndAccountMeansSignedIn() async {
        let (account, _, _) = make()
        await account.refresh()
        guard case .signedIn(let info) = account.state else { Issue.record("not signed in"); return }
        #expect(info?.name == "Test User")
        #expect(account.isSignedIn)
    }

    @Test func revokedSessionBecomesExpired() async {
        let (account, _, _) = make(status: 401)
        await account.refresh()
        #expect(account.state == .expired)
    }

    @Test func forbiddenBecomesExpired() async {
        let (account, _, _) = make(status: 403)
        await account.refresh()
        #expect(account.state == .expired)
    }

    @Test func expiredSessionWaitsForNewSapisid() async {
        let calls = Box(0)
        let (account, cookies, _) = make(status: 401, calls: calls)
        await account.refresh()
        #expect(account.state == .expired)
        var signedInCalls = 0
        account.onSignedIn = { signedInCalls += 1 }

        let before = calls.value
        await account.cookiesChanged()
        #expect(calls.value == before)
        #expect(account.state == .expired)
        #expect(signedInCalls == 0)
    }

    @Test func newSapisidAfterExpirySignsInOnce() async {
        let status = Box(401)
        let calls = Box(0)
        let cookies = Box<[HTTPCookie]>([sapisid])
        let body = fixture("ytm-account-menu")
        let client = InnerTubeClient(
            cookies: { cookies.value },
            transport: { request in
                calls.value += 1
                let code = status.value
                return (code == 200 ? body : Data(),
                        HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            })
        let account = YouTubeAccount(client: client, cookies: { cookies.value }, clearWebsiteData: {})
        var signedInCalls = 0
        account.onSignedIn = { signedInCalls += 1 }
        await account.refresh()
        #expect(account.state == .expired)

        status.value = 200
        cookies.value = [HTTPCookie(properties: [.name: "SAPISID", .value: "new", .domain: ".youtube.com", .path: "/"])!]
        await account.cookiesChanged()
        await account.cookiesChanged()
        guard case .signedIn(let info) = account.state else { Issue.record("not signed in"); return }
        #expect(info?.name == "Test User")
        #expect(signedInCalls == 1)
    }

    @Test func accountFailureStillSignedIn() async {
        let (account, _, _) = make(status: 500)
        await account.refresh()
        #expect(account.state == .signedIn(nil))
    }

    @Test func cookieArrivalSignsInOnce() async {
        let (account, cookies, _) = make(signedIn: false)
        var signedInCalls = 0
        account.onSignedIn = { signedInCalls += 1 }
        await account.cookiesChanged()
        #expect(signedInCalls == 0)
        cookies.value = [sapisid]
        await account.cookiesChanged()
        await account.cookiesChanged()
        #expect(signedInCalls == 1)
        #expect(account.isSignedIn)
    }

    @Test func signOutStopsAndClears() async {
        let log = Box<[String]>([])
        let (account, _, _) = make(log: log)
        await account.refresh()
        account.onSignedOut = { log.value.append("onSignedOut") }
        await account.signOut()
        #expect(log.value == ["onSignedOut", "clear"])
        #expect(account.state == .signedOut)
    }

    @Test func reportedAuthExpiredBecomesExpired() async {
        let (account, _, _) = make()
        await account.refresh()
        account.report(.authExpired)
        #expect(account.state == .expired)
        account.report(.transport)
        #expect(account.state == .expired)
    }

    /// An account that expires on the first request and works on later ones, with the same SAPISID.
    private func expiringOnce() -> (YouTubeAccount, Box<Int>, Box<Int>) {
        let status = Box(401)
        let calls = Box(0)
        let cookies = Box<[HTTPCookie]>([sapisid])
        let body = fixture("ytm-account-menu")
        let client = InnerTubeClient(
            cookies: { cookies.value },
            transport: { request in
                calls.value += 1
                let code = status.value
                return (code == 200 ? body : Data(),
                        HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            })
        return (YouTubeAccount(client: client, cookies: { cookies.value }, clearWebsiteData: {}), status, calls)
    }

    @Test func silentReloginWithSameSapisidSignsInFromTheMusicPage() async {
        let (account, status, _) = expiringOnce()
        var signedInCalls = 0
        account.onSignedIn = { signedInCalls += 1 }
        await account.refresh()
        #expect(account.state == .expired)

        status.value = 200
        await account.signInPageFinished(at: URL(string: "https://music.youtube.com/"))
        #expect(account.isSignedIn)
        #expect(signedInCalls == 1)
    }

    @Test func signInPageRetriesOnlyOncePerExpiry() async {
        let (account, _, calls) = expiringOnce()
        await account.refresh()
        let before = calls.value
        await account.signInPageFinished(at: URL(string: "https://music.youtube.com/"))
        #expect(calls.value == before + 1)
        #expect(account.state == .expired)
        await account.signInPageFinished(at: URL(string: "https://music.youtube.com/library"))
        #expect(calls.value == before + 1)
    }

    @Test func signInPageIgnoresOtherPagesAndOtherStates() async {
        let (account, _, calls) = expiringOnce()
        await account.signInPageFinished(at: URL(string: "https://music.youtube.com/"))
        #expect(calls.value == 0)
        #expect(account.state == .signedOut)
        await account.refresh()
        let before = calls.value
        await account.signInPageFinished(at: URL(string: "https://accounts.google.com/ServiceLogin"))
        #expect(calls.value == before)
        #expect(account.state == .expired)
    }
}
