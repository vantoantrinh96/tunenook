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
        guard let sapisid = InnerTubeAuth.sapisid(in: await cookies()) else {
            knownSapisid = nil
            state = .signedOut
            return
        }
        knownSapisid = sapisid
        state = .checking
        do {
            state = .signedIn(try await client.account())
        } catch .authExpired {
            expire()
        } catch {
            state = .signedIn(nil)
        }
    }

    func cookiesChanged() async {
        guard !isSignedIn, state != .checking else { return }
        guard let current = InnerTubeAuth.sapisid(in: await cookies()), current != expiredSapisid else { return }
        await refresh()
        if isSignedIn { onSignedIn?() }
    }

    func signOut() async {
        onSignedOut?()
        await clearWebsiteData()
        knownSapisid = nil
        expiredSapisid = nil
        state = .signedOut
    }

    func report(_ error: InnerTubeError) {
        if error == .authExpired { expire() }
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
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: ours)
    }
}
