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
    private(set) var state = PlayerState() {
        didSet { stateReportedAt = Date() }
    }
    /// When `state` last changed, so the scrubber can move on between the page's reports.
    @ObservationIgnored private(set) var stateReportedAt = Date()
    /// The song or playlist last asked to play.
    var current: YTMItem? { request?.item }
    var isPlaying: Bool { state.isPlaying }
    /// Whether the page sees an AirPlay device to play on. Kept across songs, unlike `state`.
    private(set) var isAirPlayAvailable = false
    /// Set by the timer rules: lower during a break. Applies on top of the page's own volume
    /// and `userVolume`.
    private(set) var volume: Float = 1
    /// The user's own volume, 0–1.
    @ObservationIgnored var userVolume: Float = 1 {
        didSet { if userVolume != oldValue { applyVolume() } }
    }
    /// Called right before playback may start: by `play(_:)`, `resume()`, `next()` and `previous()`.
    @ObservationIgnored var onWillPlay: (() -> Void)?
    /// Why a Now Playing card button that would start playback is ignored now (e.g. just after
    /// the Mac wakes), or nil to obey it. Pause always goes through.
    @ObservationIgnored var systemPlayBlockReason: (() -> String?)?

    private var request: PlaybackRequest?
    @ObservationIgnored private var pendingSeek: PendingSeek?
    @ObservationIgnored private var nextRequestID = 0
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var stallCheck: Task<Void, Never>?
    @ObservationIgnored private var autoplayCheck: Task<Void, Never>?
    /// The last state the page reported, accepted or not. Survives `startLoading()`, so a request
    /// made while another loads still knows which song the page is on.
    @ObservationIgnored private var lastPageState: PlayerState?
    /// The last state `PlayerStatusReducer.receive` turned down for the current request.
    @ObservationIgnored private var lastRejected: PlayerState?
    /// Whether the current request already fell back to a full page load after a stall.
    @ObservationIgnored private var reloadedAfterStall = false
    @ObservationIgnored private let loadTimeout: Duration
    @ObservationIgnored private let stallTimeout: Duration
    @ObservationIgnored private let autoplayGrace: Duration

    @ObservationIgnored private var airPlayMenuTask: Task<Void, Never>?
    /// WebKit's AirPlay menu while it is open.
    @ObservationIgnored private weak var airPlayMenu: NSWindow?
    @ObservationIgnored private var webView: WKWebView?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var bridge: Bridge?
    @ObservationIgnored private var pageLoaded = false
    /// Set by `pause()` and `stop()`, cleared when the user plays again. While set, the page may
    /// not sound: a page that autoplays once it loads is paused again.
    @ObservationIgnored private var wantsPaused = false
    /// The last page state written to the diagnostic log, so only changes are logged.
    @ObservationIgnored private var lastLoggedState: PlayerState?

    nonisolated static let loadFailedMessage = "Couldn't load YouTube Music"

    /// - Parameters:
    ///   - loadTimeout: how long `.loading` may last before it becomes `.failed`.
    ///   - stallTimeout: how long playback may report playing without time moving before the
    ///     page is reloaded, once per request.
    ///   - autoplayGrace: how long a page that turned ready may stay paused before it is told to play.
    init(loadTimeout: Duration = .seconds(25), stallTimeout: Duration = .seconds(10),
         autoplayGrace: Duration = .seconds(2)) {
        self.loadTimeout = loadTimeout
        self.stallTimeout = stallTimeout
        self.autoplayGrace = autoplayGrace
    }

    func play(_ item: YTMItem) {
        log("play #\(nextRequestID + 1) \(item.logDescription) (was \(isPlaying ? "playing" : "paused"), wantsPaused=\(wantsPaused))")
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
            log("play #\(request.id): loading the page")
            load(item, in: webView)
            return
        }
        log("play #\(request.id): using the page's router")
        webView.evaluateJavaScript(PlayerBridgeScript.navigate(videoID: item.videoID, playlistID: item.playlistID)) { [weak self] result, error in
            guard let self, self.request?.id == request.id else { return }
            if error != nil || (result as? Bool) != true {
                self.log("play #\(request.id): router failed (\(error.map { "\($0)" } ?? "no router")), loading the page")
                self.load(item, in: webView)
            }
        }
    }

    func resume() {
        guard current != nil, webView != nil else {
            log("resume ignored: nothing loaded")
            return
        }
        log("resume (was \(isPlaying ? "playing" : "paused"), wantsPaused=\(wantsPaused))")
        onWillPlay?()
        wantsPaused = false
        run(PlayerBridgeScript.play(), named: "play")
    }

    func pause() {
        log("pause (was \(isPlaying ? "playing" : "paused"), wantsPaused=\(wantsPaused))")
        wantsPaused = true
        guard webView != nil else { return }
        // The page confirms with a state message; meanwhile the timer rules see it paused.
        state.isPlaying = false
        run(PlayerBridgeScript.pause(), named: "pause")
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func next() {
        guard current != nil else {
            log("next ignored: nothing loaded")
            return
        }
        log("next (from \(state.logDescription))")
        pendingSeek = nil
        // The page starts playing when it skips, even from paused.
        onWillPlay?()
        wantsPaused = false
        run(PlayerBridgeScript.next(), named: "next")
    }

    func previous() {
        guard current != nil else {
            log("previous ignored: nothing loaded")
            return
        }
        log("previous (from \(state.logDescription))")
        pendingSeek = nil
        onWillPlay?()
        wantsPaused = false
        run(PlayerBridgeScript.previous(), named: "previous")
    }

    func setVolume(_ volume: Float) {
        guard volume != self.volume else { return }
        log("volume \(self.volume) -> \(volume)")
        self.volume = volume
        applyVolume()
    }

    private func applyVolume() {
        guard let webView else { return }
        // Pages loaded from now on start at this volume; the current one changes now.
        installUserScripts(in: webView.configuration.userContentController)
        run(PlayerBridgeScript.setVolume(volume * userVolume))
    }

    /// Opens the AirPlay menu at `anchor`, a rect in screen coordinates such as the button that
    /// asked. Only the YouTube Music page plays on the device the user picks.
    func showAirPlayPicker(at anchor: NSRect) {
        guard current != nil, let webView, let window else { return }
        // WebKit opens the menu where it last saw the mouse in the web view. The hidden window
        // never gets real mouse events, so it moves to put a point of the web view just under
        // the button and the web view is told the mouse is there. The window stays transparent
        // and lets clicks through. The point is halfway down because WebKit flips its y on the
        // way to the menu, and the middle stays put either way.
        let height = window.frame.height
        let point = NSPoint(x: 50, y: height / 2)
        window.setFrame(
            NSRect(x: anchor.midX - point.x, y: anchor.minY - 4 - (height - point.y),
                   width: window.frame.width, height: height),
            display: false)
        // The main window would cover this one, and WebKit shows no menu for a covered view.
        // It is transparent and lets clicks through, so nobody sees it on top.
        window.level = .popUpMenu
        window.orderFrontRegardless()
        NSApp.activate()
        airPlayMenuTask?.cancel()
        airPlayMenu = nil
        airPlayMenuTask = Task { [weak self] in
            // WebKit only presents the menu for a view it already counts as visible, which it
            // learns a moment after the window moves on screen.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            // A drag is the mouse event WebKit takes from a window that isn't key; the page only
            // sees a mousemove, no click.
            if let move = NSEvent.mouseEvent(
                with: .leftMouseDragged, location: NSPoint(x: point.x, y: height - point.y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                webView.mouseDragged(with: move)
            }
            try? await Task.sleep(for: .milliseconds(100))
            _ = try? await webView.evaluateJavaScript(PlayerBridgeScript.showAirPlayPicker())
            // The menu is a popover window of this app. It goes above every other
            // window once it is up.
            for _ in 0..<10 where self.airPlayMenu == nil {
                try? await Task.sleep(for: .milliseconds(100))
                self.airPlayMenu = NSApp.windows.first {
                    $0.isVisible && $0 !== window && String(describing: type(of: $0)).contains("Popover")
                }
            }
            if let menu = self.airPlayMenu {
                menu.level = Self.airPlayMenuLevel
                menu.orderFrontRegardless()
                // Moving the window would move an open menu, so it goes back once the menu closes.
                while !Task.isCancelled, menu.isVisible {
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
            guard !Task.isCancelled else { return }
            self.airPlayMenu = nil
            window.level = .normal
            window.setFrame(Self.offscreenFrame, display: false)
        }
    }

    /// Closes the AirPlay menu once a device is picked; WebKit leaves it open.
    private func closeAirPlayMenu() {
        airPlayMenu?.orderOut(nil)
    }

    func seek(to seconds: Double) {
        log("seek to \(Int(seconds))s")
        if webView != nil, status == .ready, seconds.isFinite {
            // Shown right away: the page's next report is up to 2 s off.
            let target = max(0, state.duration > 0 ? min(seconds, state.duration) : seconds)
            pendingSeek = PendingSeek(target: target, videoID: state.videoID, askedAt: Date())
            state.currentTime = target
        }
        run(PlayerBridgeScript.seek(seconds), named: "seek")
    }

    /// Pauses, forgets what was playing and unloads the page, so nothing can autoplay and the
    /// hidden page doesn't stay signed in. Used when the account signs out.
    func stop() {
        log("stop: unloading the page")
        pause()
        request = nil
        pendingSeek = nil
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
            log("Now Playing card / media key via page: \(action)")
            perform(action)
            return
        }
        if let event = PageLogEvent(message: body) {
            log(event.logDescription)
            if event.event == PlayerBridgeScript.stillThereAnsweredEvent {
                stillTherePromptAnswered()
            }
            return
        }
        guard let message = PlayerState(message: body) else { return }
        logIfChanged(message)
        if message.isAirPlaying != lastPageState?.isAirPlaying ?? false { closeAirPlayMenu() }
        if message.isAirPlayAvailable != isAirPlayAvailable { isAirPlayAvailable = message.isAirPlayAvailable }
        let held = PlayerStatusReducer.holdPaused(message, wantsPaused: wantsPaused)
        if held.repause {
            log("page played while TuneNook wants it paused: pausing again (\(message.logDescription))")
            run(PlayerBridgeScript.pause(), named: "re-pause")
        }
        let newState = held.state
        if newState.videoID != nil { lastPageState = newState }
        let result = PlayerStatusReducer.receive(newState, request: request, status: status)
        guard result.accept else {
            if request != nil { lastRejected = newState }
            return
        }
        apply(newState, status: result.status)
    }

    /// YouTube paused to ask "Are you still there?" and the page answered it. Nobody asked for
    /// that pause, so playing carries on, unless the user wants YouTube paused.
    private func stillTherePromptAnswered() {
        guard PlayerStatusReducer.resumesAfterStillTherePrompt(wantsPaused: wantsPaused, hasRequest: request != nil) else {
            log("still-there prompt answered; staying paused (wantsPaused=\(wantsPaused))")
            return
        }
        log("still-there prompt answered; playing again")
        run(PlayerBridgeScript.play(), named: "play after still-there prompt")
    }

    /// Logs a page state when playing/paused, the song or AirPlay changes; not the
    /// once-a-second updates in between.
    private func logIfChanged(_ message: PlayerState) {
        defer { lastLoggedState = message }
        if let last = lastLoggedState, last.isPlaying == message.isPlaying, last.videoID == message.videoID,
           last.isAirPlaying == message.isAirPlaying {
            return
        }
        let reason = lastLoggedState.map { $0.videoID != message.videoID ? "song changed" : "state changed" } ?? "first state"
        log("page \(reason): \(message.logDescription) [status=\(status), request=#\(request?.id ?? 0)]")
    }

    /// A button on WebKit's Now Playing card, handled like the same button in TuneNook.
    private func perform(_ action: PageRemoteAction) {
        if action != .pause, let reason = systemPlayBlockReason?() {
            log("ignored \(action) from Now Playing: \(reason)")
            return
        }
        switch action {
        case .play: resume()
        case .pause: pause()
        case .next: next()
        case .previous: previous()
        }
    }

    private func apply(_ newState: PlayerState, status newStatus: Status) {
        if newStatus != status { log("status \(status) -> \(newStatus)") }
        if let seek = pendingSeek {
            let result = seek.resolve(newState, now: Date())
            state = result.state
            if result.isOver { pendingSeek = nil }
        } else {
            state = newState
        }
        // From `.loading`, or from `.failed` when the page loads after all.
        if status != .ready, newStatus == .ready {
            watchdog?.cancel()
            startStallCheck(from: newState)
            startAutoplayCheck()
        }
        status = newStatus
    }

    fileprivate func pageFinishedLoading(_ url: URL?) {
        log("page finished loading: \(url?.host ?? "-")\(url?.path ?? "")")
        pageLoaded = true
    }

    fileprivate func pageFailedToLoad(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        log("page failed to load: \(error)")
        guard current != nil else { return }
        cancelTimers()
        status = .failed(Self.loadFailedMessage)
    }

    fileprivate func pageProcessTerminated() {
        log("page's web content process terminated (status=\(status), was \(isPlaying ? "playing" : "paused"))")
    }

    // MARK: - Watchdogs

    /// Resets the state and fails the request if it is still loading after `loadTimeout`.
    private func startLoading() {
        cancelTimers()
        pendingSeek = nil
        state = PlayerState()
        status = .loading
        lastRejected = nil
        guard let id = request?.id else { return }
        watchdog = Task { [weak self, loadTimeout] in
            try? await Task.sleep(for: loadTimeout)
            guard !Task.isCancelled, let self else { return }
            let result = PlayerStatusReducer.loadTimedOut(
                requestID: id, current: self.request, status: self.status, lastRejected: self.lastRejected)
            self.log("load watchdog fired for #\(id): accept=\(result.accept) status=\(result.status)")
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
            self.log("stalled at \(self.state.logDescription): reloading the page for #\(request.id)")
            self.reloadedAfterStall = true
            // A fresh page: nothing from the stalled one is stale.
            self.request = PlaybackRequest(id: request.id, item: request.item, previousVideoID: nil)
            self.lastPageState = nil
            self.startLoading()
            self.load(request.item, in: webView)
        }
    }

    /// Right after a request turns ready, plays the page if it loaded paused instead of autoplaying.
    private func startAutoplayCheck() {
        guard let request else { return }
        autoplayCheck?.cancel()
        autoplayCheck = Task { [weak self, autoplayGrace] in
            try? await Task.sleep(for: autoplayGrace)
            guard !Task.isCancelled, let self, self.request?.id == request.id, self.status == .ready,
                  PlayerStatusReducer.pressesPlayAfterLoad(self.state, wantsPaused: self.wantsPaused)
            else { return }
            self.log("#\(request.id) loaded paused at \(self.state.logDescription): pressing play")
            self.run(PlayerBridgeScript.play(), named: "play after load")
        }
    }

    private func cancelTimers() {
        watchdog?.cancel()
        stallCheck?.cancel()
        autoplayCheck?.cancel()
    }

    // MARK: - Web view

    private func load(_ item: YTMItem, in webView: WKWebView) {
        pageLoaded = false
        webView.load(URLRequest(url: item.watchURL))
    }

    private func run(_ script: String) {
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    /// Runs a command and logs when the page couldn't do it (no `<video>`, no button, an error).
    private func run(_ script: String, named name: String) {
        webView?.evaluateJavaScript(script) { [weak self] result, error in
            if let error {
                self?.log("\(name) script failed: \(error)")
            } else if (result as? Bool) == false {
                self?.log("\(name) script found nothing to act on")
            }
        }
    }

    private func log(_ message: String) {
        DiagnosticLog.write(.youtube, message)
    }

    private func installUserScripts(in content: WKUserContentController) {
        content.removeAllUserScripts()
        content.addUserScript(WKUserScript(
            source: PlayerBridgeScript.volumeOverride(volume * userVolume), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(
            source: PlayerBridgeScript.mediaSessionOverride, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(
            source: PlayerBridgeScript.observer, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    private static let airPlayMenuLevel = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    private static let offscreenFrame = NSRect(x: -10_000, y: -10_000, width: 800, height: 600)

    private func makeWebView() -> WKWebView {
        let bridge = Bridge(player: self)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let content = configuration.userContentController
        installUserScripts(in: content)
        content.add(bridge, name: PlayerBridgeScript.handlerName)

        let webView = WKWebView(frame: NSRect(origin: .zero, size: Self.offscreenFrame.size), configuration: configuration)
        webView.customUserAgent = InnerTubeClient.userAgent
        webView.navigationDelegate = bridge

        let window = HiddenWindow(
            contentRect: Self.offscreenFrame,
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        // macOS may move this window back on screen. Joining every app's set keeps Stage Manager from
        // giving it a set of its own, which showed as TuneNook's icon without a window.
        window.collectionBehavior = [.canJoinAllApplications, .transient, .ignoresCycle, .fullScreenAuxiliary]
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
        player?.pageFinishedLoading(webView.url)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        player?.pageProcessTerminated()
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
