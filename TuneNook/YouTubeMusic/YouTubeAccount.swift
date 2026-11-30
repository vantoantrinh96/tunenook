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
        guard InnerTubeAuth.sapisid(in: await cookies()) != nil else {
            state = .signedOut
            return
        }
        state = .checking
        do {
            state = .signedIn(try await client.account())
        } catch .authExpired {
            state = .expired
        } catch {
            state = .signedIn(nil)
        }
    }

    func cookiesChanged() async {
        guard !isSignedIn, state != .checking else { return }
        guard InnerTubeAuth.sapisid(in: await cookies()) != nil else { return }
        await refresh()
        if isSignedIn { onSignedIn?() }
    }

    func signOut() async {
        onSignedOut?()
        await clearWebsiteData()
        state = .signedOut
    }

    func report(_ error: InnerTubeError) {
        if error == .authExpired { state = .expired }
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
