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
    var current: YTMItem? { request?.item }
    var isPlaying: Bool { state.isPlaying }
    /// Set by the timer rules: lower during a break. Applies on top of the page's own volume.
    private(set) var volume: Float = 1
    /// Called right before playback may start: by `play(_:)`, `resume()`, `next()` and `previous()`.
    @ObservationIgnored var onWillPlay: (() -> Void)?

    private var request: PlaybackRequest?
    @ObservationIgnored private var nextRequestID = 0
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var stallCheck: Task<Void, Never>?
    /// The last state the page reported, accepted or not. Survives `startLoading()`, so a request
    /// made while another loads still knows which song the page is on.
    @ObservationIgnored private var lastPageState: PlayerState?
    /// The last state `PlayerStatusReducer.receive` turned down for the current request.
    @ObservationIgnored private var lastRejected: PlayerState?
    /// Whether the current request already fell back to a full page load after a stall.
    @ObservationIgnored private var reloadedAfterStall = false
    @ObservationIgnored private let loadTimeout: Duration
    @ObservationIgnored private let stallTimeout: Duration

    @ObservationIgnored private var webView: WKWebView?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var bridge: Bridge?
    @ObservationIgnored private var pageLoaded = false
    /// Set by `pause()` and `stop()`, cleared when the user plays again. While set, the page may
    /// not sound: a page that autoplays once it loads is paused again.
    @ObservationIgnored private var wantsPaused = false

    nonisolated static let loadFailedMessage = "Couldn't load YouTube Music"

    /// - Parameters:
    ///   - loadTimeout: how long `.loading` may last before it becomes `.failed`.
    ///   - stallTimeout: how long playback may report playing without time moving before the
    ///     page is reloaded, once per request.
    init(loadTimeout: Duration = .seconds(25), stallTimeout: Duration = .seconds(10)) {
        self.loadTimeout = loadTimeout
        self.stallTimeout = stallTimeout
    }

    func play(_ item: YTMItem) {
        onWillPlay?()
        wantsPaused = false
        nextRequestID += 1
        let request = PlaybackRequest(
            id: nextRequestID, item: item,
            previousVideoID: lastPageState?.videoID, previousTime: lastPageState?.currentTime ?? 0)
        self.request = request
        reloadedAfterStall = false
        startLoading()
        let webView = webView ?? makeWebView()
        guard pageLoaded, webView.url?.host == "music.youtube.com" else {
            load(item, in: webView)
            return
        }
        webView.evaluateJavaScript(PlayerBridgeScript.navigate(videoID: item.videoID, playlistID: item.playlistID)) { [weak self] result, error in
            guard let self, self.request?.id == request.id else { return }
            if error != nil || (result as? Bool) != true {
                self.load(item, in: webView)
            }
        }
    }

    func resume() {
        guard current != nil, webView != nil else { return }
        onWillPlay?()
        wantsPaused = false
        run(PlayerBridgeScript.play())
    }

    func pause() {
        wantsPaused = true
        guard webView != nil else { return }
        // The page confirms with a state message; meanwhile the timer rules see it paused.
        state.isPlaying = false
        run(PlayerBridgeScript.pause())
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func next() {
        guard current != nil else { return }
        // The page starts playing when it skips, even from paused.
        onWillPlay?()
        wantsPaused = false
        run(PlayerBridgeScript.next())
    }

    func previous() {
        guard current != nil else { return }
        onWillPlay?()
        wantsPaused = false
        run(PlayerBridgeScript.previous())
    }

    func setVolume(_ volume: Float) {
        guard volume != self.volume else { return }
        self.volume = volume
        guard let webView else { return }
        // Pages loaded from now on start at this volume; the current one changes now.
        installUserScripts(in: webView.configuration.userContentController)
        run(PlayerBridgeScript.setVolume(volume))
    }

    func seek(to seconds: Double) {
        run(PlayerBridgeScript.seek(seconds))
    }

    /// Pauses, forgets what was playing and unloads the page, so nothing can autoplay and the
    /// hidden page doesn't stay signed in. Used when the account signs out.
    func stop() {
        pause()
        request = nil
        cancelTimers()
        state = PlayerState()
        status = .idle
        lastPageState = nil
        lastRejected = nil
        if let webView {
            pageLoaded = false
            webView.load(URLRequest(url: URL(string: "about:blank")!))
        }
    }

    // MARK: - Page events

    fileprivate func receive(_ body: Any) {
        if let action = PageRemoteAction(message: body) {
            perform(action)
            return
        }
        guard let message = PlayerState(message: body) else { return }
        let held = PlayerStatusReducer.holdPaused(message, wantsPaused: wantsPaused)
        if held.repause { run(PlayerBridgeScript.pause()) }
        let newState = held.state
        if newState.videoID != nil { lastPageState = newState }
        let result = PlayerStatusReducer.receive(newState, request: request, status: status)
        guard result.accept else {
            if request != nil { lastRejected = newState }
            return
        }
        apply(newState, status: result.status)
    }

    /// A button on WebKit's Now Playing card, handled like the same button in TuneNook.
    private func perform(_ action: PageRemoteAction) {
        switch action {
        case .play: resume()
        case .pause: pause()
        case .next: next()
        case .previous: previous()
        }
    }

    private func apply(_ newState: PlayerState, status newStatus: Status) {
        state = newState
        if status == .loading, newStatus == .ready {
            watchdog?.cancel()
            startStallCheck(from: newState)
        }
        status = newStatus
    }

    fileprivate func pageFinishedLoading() {
        pageLoaded = true
    }

    fileprivate func pageFailedToLoad(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        guard current != nil else { return }
        cancelTimers()
        status = .failed(Self.loadFailedMessage)
    }

    // MARK: - Watchdogs

    /// Resets the state and fails the request if it is still loading after `loadTimeout`.
    private func startLoading() {
        cancelTimers()
        state = PlayerState()
        status = .loading
        lastRejected = nil
        guard let id = request?.id else { return }
        watchdog = Task { [weak self, loadTimeout] in
            try? await Task.sleep(for: loadTimeout)
            guard !Task.isCancelled, let self else { return }
            let result = PlayerStatusReducer.loadTimedOut(
                requestID: id, current: self.request, status: self.status, lastRejected: self.lastRejected)
            if result.accept, let rejected = self.lastRejected {
                self.apply(rejected, status: result.status)
            } else {
                self.status = result.status
            }
        }
    }

    /// Right after a request turns ready, reloads the page once if time doesn't move.
    private func startStallCheck(from readyState: PlayerState) {
        guard !reloadedAfterStall, let request else { return }
        let startTime = readyState.currentTime
        stallCheck?.cancel()
        stallCheck = Task { [weak self, stallTimeout] in
            try? await Task.sleep(for: stallTimeout)
            guard !Task.isCancelled, let self, self.request?.id == request.id,
                  self.status == .ready,
                  // After next() or previous() a still clock belongs to another song.
                  self.state.videoID == readyState.videoID,
                  PlayerStatusReducer.isStalled(startTime: startTime, now: self.state),
                  let webView = self.webView
            else { return }
            self.reloadedAfterStall = true
            // A fresh page: nothing from the stalled one is stale.
            self.request = PlaybackRequest(id: request.id, item: request.item, previousVideoID: nil)
            self.lastPageState = nil
            self.startLoading()
            self.load(request.item, in: webView)
        }
    }

    private func cancelTimers() {
        watchdog?.cancel()
        stallCheck?.cancel()
    }

    // MARK: - Web view

    private func load(_ item: YTMItem, in webView: WKWebView) {
        pageLoaded = false
        webView.load(URLRequest(url: item.watchURL))
    }

    private func run(_ script: String) {
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    private func installUserScripts(in content: WKUserContentController) {
        content.removeAllUserScripts()
        content.addUserScript(WKUserScript(
            source: PlayerBridgeScript.volumeOverride(volume), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(
            source: PlayerBridgeScript.mediaSessionOverride, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(
            source: PlayerBridgeScript.observer, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    private func makeWebView() -> WKWebView {
        let bridge = Bridge(player: self)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let content = configuration.userContentController
        installUserScripts(in: content)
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
