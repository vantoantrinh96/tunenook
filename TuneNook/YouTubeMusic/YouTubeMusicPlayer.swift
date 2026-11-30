// Adapted from Kaset (https://github.com/sozercan/kaset), MIT License, Copyright (c) Sertac Ozercan.

import AppKit
import Observation
import WebKit

/// Plays YouTube Music in a web view hosted in an invisible, off-screen window. It shares the
/// default website data store with the sign-in view, so it plays as the signed-in account.
@MainActor @Observable
final class YouTubeMusicPlayer: YouTubePlayback {
    enum Status: Equatable {
        case idle, loading, ready, failed(String)
    }

    private(set) var status: Status = .idle
    private(set) var state = PlayerState()
    /// The song or playlist last asked to play.
    private(set) var current: YTMItem?
    var isPlaying: Bool { state.isPlaying }
    /// Called right before playback starts, by `play(_:)` and `resume()`.
    @ObservationIgnored var onWillPlay: (() -> Void)?

    @ObservationIgnored private var webView: WKWebView?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var bridge: Bridge?
    @ObservationIgnored private var pageLoaded = false

    static let loadFailedMessage = "Couldn't load YouTube Music"

    init() {}

    func play(_ item: YTMItem) {
        onWillPlay?()
        current = item
        state = PlayerState()
        status = .loading
        let webView = webView ?? makeWebView()
        guard pageLoaded, webView.url?.host == "music.youtube.com" else {
            load(item, in: webView)
            return
        }
        webView.evaluateJavaScript(PlayerBridgeScript.navigate(videoID: item.videoID, playlistID: item.playlistID)) { [weak self] result, error in
            guard let self, self.current == item else { return }
            if error != nil || (result as? Bool) != true {
                self.load(item, in: webView)
            }
        }
    }

    func resume() {
        guard current != nil, webView != nil else { return }
        onWillPlay?()
        run(PlayerBridgeScript.play())
    }

    func pause() {
        guard webView != nil else { return }
        // The page confirms with a state message; meanwhile the timer rules see it paused.
        state.isPlaying = false
        run(PlayerBridgeScript.pause())
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func next() {
        run(PlayerBridgeScript.next())
    }

    func previous() {
        run(PlayerBridgeScript.previous())
    }

    func seek(to seconds: Double) {
        run(PlayerBridgeScript.seek(seconds))
    }

    /// Pauses and forgets what was playing. Used when the account signs out.
    func stop() {
        pause()
        current = nil
        state = PlayerState()
        status = .idle
    }

    // MARK: - Page events

    fileprivate func receive(_ body: Any) {
        guard current != nil, let newState = PlayerState(message: body) else { return }
        state = newState
        if status == .loading, newState.duration > 0, isCurrentVideo(newState) {
            status = .ready
        }
    }

    fileprivate func pageFinishedLoading() {
        pageLoaded = true
    }

    fileprivate func pageFailedToLoad(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        guard current != nil else { return }
        status = .failed(Self.loadFailedMessage)
    }

    /// A state for the previous song can arrive while the asked-for one loads.
    private func isCurrentVideo(_ newState: PlayerState) -> Bool {
        guard let wanted = current?.videoID, let reported = newState.videoID else { return true }
        return wanted == reported
    }

    // MARK: - Web view

    private func load(_ item: YTMItem, in webView: WKWebView) {
        pageLoaded = false
        webView.load(URLRequest(url: item.watchURL))
    }

    private func run(_ script: String) {
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    private func makeWebView() -> WKWebView {
        let bridge = Bridge(player: self)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let content = configuration.userContentController
        content.addUserScript(WKUserScript(
            source: PlayerBridgeScript.disableMediaSession, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(
            source: PlayerBridgeScript.observer, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        content.add(bridge, name: PlayerBridgeScript.handlerName)

        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.customUserAgent = InnerTubeClient.userAgent
        webView.navigationDelegate = bridge

        let window = HiddenWindow(
            contentRect: frame.offsetBy(dx: -10_000, dy: -10_000),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.contentView = webView
        window.orderFrontRegardless()

        self.bridge = bridge
        self.window = window
        self.webView = webView
        return webView
    }
}

/// Holds the player weakly, so the user content controller's strong reference to its message
/// handler doesn't keep the player alive.
@MainActor
private final class Bridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var player: YouTubeMusicPlayer?

    init(player: YouTubeMusicPlayer) {
        self.player = player
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        player?.receive(message.body)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        player?.pageFinishedLoading()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        player?.pageFailedToLoad(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        player?.pageFailedToLoad(error)
    }
}

/// A window that never takes keyboard focus or becomes main.
private final class HiddenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
