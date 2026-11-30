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
        log: Box<[String]> = Box([])
    ) -> (YouTubeAccount, Box<[HTTPCookie]>, Box<[String]>) {
        let cookies = Box<[HTTPCookie]>(signedIn ? [sapisid] : [])
        let body = fixture("ytm-account-menu")
        let client = InnerTubeClient(
            cookies: { cookies.value },
            transport: { request in
                (status == 200 ? body : Data(),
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
}
