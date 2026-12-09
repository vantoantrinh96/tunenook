import Foundation
import Observation
import WebKit

/// The signed-in YouTube Music account. Sign-in state comes from the SAPISID cookie that the
/// sign-in web view leaves in the default website data store.
@MainActor @Observable
final class YouTubeAccount {
    enum State: Equatable {
        case signedOut, checking, signedIn(YTMAccount?), expired
    }

    private(set) var state: State = .signedOut
    let client: InnerTubeClient
    var onSignedIn: (() -> Void)?
    var onSignedOut: (() -> Void)?

    /// The SAPISID last used for a request. When the session expires this is the stale value, so a
    /// later sign-in is recognised by SAPISID changing.
    private var knownSapisid: String?
    private var expiredSapisid: String?
    /// Whether the sign-in page already re-checked this expired session.
    private var recheckedExpiry = false
    private let cookies: InnerTubeClient.CookieSource
    private let clearWebsiteData: @MainActor () async -> Void

    init(
        client: InnerTubeClient,
        cookies: @escaping InnerTubeClient.CookieSource,
        clearWebsiteData: @escaping @MainActor () async -> Void
    ) {
        self.client = client
        self.cookies = cookies
        self.clearWebsiteData = clearWebsiteData
    }

    var isSignedIn: Bool {
        if case .signedIn = state { return true }
        return false
    }

    func refresh() async {
        let all = await cookies()
        DiagnosticLog.write(.account, "refresh: \(Self.cookieSummary(all))")
        guard let sapisid = InnerTubeAuth.sapisid(in: all) else {
            knownSapisid = nil
            state = .signedOut
            DiagnosticLog.write(.account, "refresh: no SAPISID cookie, signed out")
            return
        }
        knownSapisid = sapisid
        state = .checking
        do {
            state = .signedIn(try await client.account())
            DiagnosticLog.write(.account, "refresh: signed in")
        } catch .authExpired {
            DiagnosticLog.write(.account, "refresh: session expired")
            expire()
            return
        } catch {
            DiagnosticLog.write(.account, "refresh: signed in, account details failed: \(error)")
            state = .signedIn(nil)
        }
        recheckedExpiry = false
    }

    /// Cookie counts and the sign-in cookies' names, domains and expiry. Never values.
    nonisolated static func cookieSummary(_ cookies: [HTTPCookie], now: Date = .now) -> String {
        func isOurs(_ cookie: HTTPCookie) -> Bool {
            let domain = cookie.domain.lowercased()
            return domain.contains("youtube.com") || domain.contains("google.com")
        }
        let ours = cookies.filter(isOurs)
        let signIn = ours
            .filter { ["SAPISID", "__Secure-3PAPISID", "SID", "LOGIN_INFO"].contains($0.name) }
            .sorted { ($0.name, $0.domain) < ($1.name, $1.domain) }
            .map { cookie -> String in
                let expiry: String
                if cookie.isSessionOnly {
                    expiry = "session-only"
                } else if let date = cookie.expiresDate {
                    expiry = "expires in \(Int(date.timeIntervalSince(now) / 86_400))d"
                } else {
                    expiry = "no expiry"
                }
                return "\(cookie.name)@\(cookie.domain) (\(expiry))"
            }
        let list = signIn.isEmpty ? "none" : signIn.joined(separator: ", ")
        return "\(cookies.count) cookies, \(ours.count) Google/YouTube; sign-in cookies: \(list)"
    }

    func cookiesChanged() async {
        guard !isSignedIn, state != .checking else { return }
        guard let current = InnerTubeAuth.sapisid(in: await cookies()), current != expiredSapisid else { return }
        DiagnosticLog.write(.account, "cookies changed: a new SAPISID appeared, re-checking")
        await refresh()
        if isSignedIn { onSignedIn?() }
    }

    /// The sign-in web view finished loading `url`. When Google signs an expired session back in
    /// without changing SAPISID, no cookie change gets past `cookiesChanged`, so landing on
    /// YouTube Music re-checks the session, once per expiry.
    func signInPageFinished(at url: URL?) async {
        guard state == .expired, !recheckedExpiry, url?.host == "music.youtube.com" else { return }
        recheckedExpiry = true
        await refresh()
        if isSignedIn { onSignedIn?() }
    }

    func signOut() async {
        DiagnosticLog.write(.account, "sign out: clearing Google/YouTube website data")
        onSignedOut?()
        await clearWebsiteData()
        knownSapisid = nil
        expiredSapisid = nil
        recheckedExpiry = false
        state = .signedOut
    }

    func report(_ error: InnerTubeError) {
        if error == .authExpired {
            DiagnosticLog.write(.account, "a request reported the session expired")
            expire()
        }
    }

    private func expire() {
        expiredSapisid = knownSapisid
        state = .expired
    }

    /// Removes Google and YouTube site data from the default store.
    static let clearLiveWebsiteData: @MainActor () async -> Void = {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let ours = records.filter {
            let name = $0.displayName.lowercased()
            return name.contains("google") || name.contains("youtube")
        }
        DiagnosticLog.write(.account, "removing website data for \(ours.count) of \(records.count) sites: \(ours.map(\.displayName).sorted().joined(separator: ", "))")
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: ours)
    }
}
