import SwiftUI
import WebKit

/// Google sign-in in a web view that shares the default website data store, so the session
/// cookies are available to `InnerTubeClient.live`.
struct YouTubeSignInView: View {
    @Environment(YouTubeAccount.self) private var account
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        SignInWebView(account: account)
            .frame(width: 480, height: 640)
            .onChange(of: account.isSignedIn) { _, signedIn in
                if signedIn { dismissWindow(id: WindowID.youtubeSignIn) }
            }
    }
}

private struct SignInWebView: NSViewRepresentable {
    let account: YouTubeAccount
    private static let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://music.youtube.com")!

    func makeCoordinator() -> Coordinator { Coordinator(account: account) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = InnerTubeClient.userAgent
        webView.navigationDelegate = context.coordinator
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        webView.load(URLRequest(url: Self.url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject, WKHTTPCookieStoreObserver, WKNavigationDelegate {
        let account: YouTubeAccount
        init(account: YouTubeAccount) { self.account = account }

        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in await account.cookiesChanged() }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url
            Task { await account.signInPageFinished(at: url) }
        }
    }
}
