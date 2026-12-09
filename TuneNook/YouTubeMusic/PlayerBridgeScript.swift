// Adapted from Kaset (https://github.com/sozercan/kaset), MIT License, Copyright (c) Sertac Ozercan.

import Foundation

/// JavaScript run in the hidden YouTube Music page. The only place that knows the page's
/// DOM selectors and internals.
enum PlayerBridgeScript {
    static let handlerName = "tunenook"

    /// Posts `{type: "state", …}` to `handlerName` on media events and every second while playing.
    /// Inject at document end, main frame only.
    static let observer = """
    (function() {
        if (window.__tunenookObserver) return;
        window.__tunenookObserver = true;
        const handler = window.webkit && window.webkit.messageHandlers
            && window.webkit.messageHandlers.\(handlerName);
        if (!handler) return;

        \(playerBarJS)

        function playerData() {
            try {
                const player = document.querySelector('ytmusic-player');
                const api = (player && player.playerApi) || document.getElementById('movie_player');
                return api && typeof api.getVideoData === 'function' ? api.getVideoData() : null;
            } catch (_) {
                return null;
            }
        }

        function text(el) {
            return el ? el.textContent.trim() : '';
        }

        // WebKit's Now Playing card shows the page's media-session metadata; set it here so
        // the card always names the song, whatever the page itself does.
        let lastMetadata = '';
        function syncMetadata(title, artist, artwork) {
            if (!title || !navigator.mediaSession || typeof MediaMetadata === 'undefined') return;
            const key = [title, artist, artwork].join('\\n');
            if (key === lastMetadata) return;
            lastMetadata = key;
            try {
                navigator.mediaSession.metadata = new MediaMetadata({
                    title: title, artist: artist, artwork: artwork ? [{ src: artwork }] : []
                });
            } catch (_) {}
        }

        let airPlayAvailable = false;

        function post() {
            const video = document.querySelector('video');
            const data = playerData();
            const bar = __tunenookPlayerBar();
            const thumb = __tunenookPlayerBarElement('thumbnail', bar);
            const byline = text(__tunenookPlayerBarElement('byline', bar)).split(' \\u2022 ')[0];
            const title = (data && typeof data.title === 'string' && data.title.trim())
                || text(__tunenookPlayerBarElement('title', bar));
            const artist = (data && typeof data.author === 'string' && data.author.trim()) || byline;
            const artwork = thumb && (thumb.getAttribute('src') || '').trim() ? thumb.src : '';
            syncMetadata(title || '', artist || '', artwork.startsWith('http') ? artwork : '');
            handler.postMessage({
                type: 'state',
                isPlaying: !!video && !video.paused && !video.ended,
                currentTime: video ? video.currentTime : 0,
                duration: video ? video.duration : 0,
                title: title || '',
                artist: artist || '',
                artworkURL: artwork.startsWith('http') ? artwork : '',
                videoId: (data && (data.video_id || data.videoId)) || '',
                airPlay: !!video && !!video.webkitCurrentPlaybackTargetIsWireless,
                airPlayAvailable: airPlayAvailable
            });
        }

        // Media events don't bubble, so listen in the capture phase: this also covers
        // a <video> element the page replaces.
        ['play', 'pause', 'loadedmetadata', 'ended', 'webkitcurrentplaybacktargetiswirelesschanged'].forEach(function(name) {
            document.addEventListener(name, function(event) {
                if (event.target instanceof HTMLMediaElement) post();
            }, true);
        });
        setInterval(function() {
            const video = document.querySelector('video');
            if (video && !video.paused && !video.ended) post();
        }, 1000);

        // Diagnostics: what the page sees while it plays in the hidden window, posted as
        // {type: "log"} for TuneNook's log file.
        function report(event, extra) {
            try {
                const video = document.querySelector('video');
                const message = {
                    type: 'log',
                    event: event,
                    visibility: document.visibilityState,
                    focused: document.hasFocus(),
                    currentTime: video ? Math.round(video.currentTime) : -1,
                    duration: video && isFinite(video.duration) ? Math.round(video.duration) : -1,
                    stillTherePrompt: !!stillTherePrompt()
                };
                Object.keys(extra || {}).forEach(function(key) { message[key] = extra[key]; });
                handler.postMessage(message);
            } catch (_) {}
        }
        document.addEventListener('visibilitychange', function() { report('visibilitychange'); });
        window.addEventListener('pagehide', function() { report('pagehide'); });
        window.addEventListener('pageshow', function() { report('pageshow'); });
        ['play', 'pause', 'ended', 'waiting', 'stalled', 'emptied', 'error', 'loadstart'].forEach(function(name) {
            document.addEventListener(name, function(event) {
                if (!(event.target instanceof HTMLMediaElement)) return;
                const error = event.target.error;
                report('media.' + name, error ? { error: String(error.code) + ' ' + (error.message || '') } : {});
            }, true);
        });
        report('observer.ready');

        // After a while with no input on the page, YouTube Music pauses and asks "Are you still
        // there?". The hidden page never gets input: the user plays it through TuneNook. So the
        // page's last-activity time is kept fresh, and a prompt that shows anyway is answered,
        // once per showing. TuneNook then decides whether to play again (it doesn't while the
        // user wants YouTube paused).
        \(markActiveJS)
        setInterval(__tunenookMarkActive, 60000);
        __tunenookMarkActive();

        function stillTherePrompt() {
            const prompt = document.querySelector('\(stillThereSelector)');
            // The element stays in the page once shown; a closed one has no layout boxes.
            return prompt && prompt.getClientRects().length > 0 ? prompt : null;
        }
        let answeredAt = 0;
        function answerStillThere() {
            const prompt = stillTherePrompt();
            if (!prompt || Date.now() - answeredAt < 3000) return;
            const button = prompt.querySelector('button')
                || prompt.querySelector('yt-button-renderer, tp-yt-paper-button, [role="button"]');
            answeredAt = Date.now();
            __tunenookMarkActive();
            if (button) button.click();
            report('\(stillThereAnsweredEvent)', { clicked: !!button });
        }
        document.addEventListener('pause', function(event) {
            if (!(event.target instanceof HTMLMediaElement)) return;
            // The prompt renders just after the page pauses.
            setTimeout(answerStillThere, 300);
            setTimeout(answerStillThere, 1500);
        }, true);
        setInterval(answerStillThere, 5000);

        // WebKit only looks for AirPlay devices for a media element with this listener on the
        // element itself, so each <video> gets one as it shows up.
        function watchAirPlay(video) {
            if (video.__tunenookAirPlay) return;
            video.__tunenookAirPlay = true;
            video.addEventListener('webkitplaybacktargetavailabilitychanged', function(event) {
                airPlayAvailable = event.availability === 'available';
                post();
            });
        }
        ['loadstart', 'play'].forEach(function(name) {
            document.addEventListener(name, function(event) {
                if (event.target instanceof HTMLVideoElement) watchAirPlay(event.target);
            }, true);
        });
        document.querySelectorAll('video').forEach(watchAirPlay);
    })();
    """

    /// WebKit always shows its own Now Playing card for the page, so that card is TuneNook's
    /// YouTube entry: the page keeps its title and artwork, but its buttons post `{type: "remote"}`
    /// to `handlerName` instead of running YouTube's handlers, so they obey TuneNook's timer rules.
    /// Inject at document start, main frame only.
    static let mediaSessionOverride = """
    (function() {
        const session = navigator.mediaSession;
        const handler = window.webkit && window.webkit.messageHandlers
            && window.webkit.messageHandlers.\(handlerName);
        if (!session || !handler) return;
        const original = session.setActionHandler.bind(session);
        function remote(action) {
            return function() { handler.postMessage({ type: 'remote', action: action }); };
        }
        // WebKit works out the card's buttons per media element, so this runs again as the
        // page's <video> loads and plays. Clearing the seek actions first is what turns the
        // card's ±15 s buttons into previous and next.
        function apply() {
            try {
                original('play', remote('play'));
                original('pause', remote('pause'));
                original('seekforward', null);
                original('seekbackward', null);
                original('nexttrack', remote('nexttrack'));
                original('previoustrack', remote('previoustrack'));
            } catch (_) {}
        }
        // The page may not replace them.
        session.setActionHandler = function() {};
        apply();
        ['playing', 'loadedmetadata', 'loadeddata', 'canplay', 'seeked'].forEach(function(name) {
            document.addEventListener(name, function(event) {
                if (event.target instanceof HTMLMediaElement) apply();
            }, true);
        });
    })();
    """

    /// Scales every media element's volume by a factor, on top of the page's own volume, which the
    /// page still reads back unchanged. Starts at `volume`; `setVolume(_:)` changes it later.
    /// Inject at document start, main frame only, before the page creates its `<video>`.
    static func volumeOverride(_ volume: Float) -> String {
        """
        (function() {
            if (window.__tunenookSetVolume) return;
            const native = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'volume');
            if (!native || !native.get || !native.set) return;
            let factor = \(clampedVolume(volume));
            const pageVolumes = new WeakMap();
            function pageVolume(el) {
                return pageVolumes.has(el) ? pageVolumes.get(el) : native.get.call(el);
            }
            function apply(el) {
                const value = pageVolume(el);
                pageVolumes.set(el, value);
                native.set.call(el, Math.min(1, Math.max(0, value * factor)));
            }
            Object.defineProperty(HTMLMediaElement.prototype, 'volume', {
                configurable: true,
                enumerable: native.enumerable,
                get: function() { return pageVolume(this); },
                set: function(value) {
                    // The native setter rejects values outside 0…1, as the page expects.
                    native.set.call(this, value);
                    pageVolumes.set(this, native.get.call(this));
                    apply(this);
                }
            });
            window.__tunenookSetVolume = function(value) {
                factor = value;
                document.querySelectorAll('video, audio').forEach(apply);
            };
            ['loadstart', 'play'].forEach(function(name) {
                document.addEventListener(name, function(event) {
                    if (event.target instanceof HTMLMediaElement) apply(event.target);
                }, true);
            });
        })();
        """
    }

    static func setVolume(_ volume: Float) -> String {
        """
        (function() {
            if (typeof window.__tunenookSetVolume !== 'function') return false;
            window.__tunenookSetVolume(\(clampedVolume(volume)));
            return true;
        })();
        """
    }

    private static func clampedVolume(_ volume: Float) -> Float {
        volume.isFinite ? min(1, max(0, volume)) : 1
    }

    /// Opens WebKit's AirPlay menu for the page's `<video>`. WebKit opens it at the last place it
    /// saw the mouse in the web view, so the caller moves the mouse there first.
    static func showAirPlayPicker() -> String {
        videoCommand("""
            if (typeof video.webkitShowPlaybackTargetPicker !== 'function') return false;
            video.webkitShowPlaybackTargetPicker();
            """)
    }

    static func play() -> String {
        videoCommand("video.play().catch(function() {});")
    }

    static func pause() -> String {
        videoCommand("video.pause();")
    }

    static func next() -> String {
        clickPlayerBarButton("next")
    }

    static func previous() -> String {
        clickPlayerBarButton("previous")
    }

    static func seek(_ seconds: Double) -> String {
        let target = seconds.isFinite ? max(0, seconds) : 0
        return videoCommand("video.currentTime = \(target);")
    }

    /// Starts a song or playlist with the page's own router, without reloading the page.
    /// Evaluates to false when the router isn't there, so the caller can load the watch URL instead.
    static func navigate(videoID: String?, playlistID: String?) -> String {
        var endpoint: [String: String] = [:]
        if let videoID { endpoint["videoId"] = videoID }
        if let playlistID { endpoint["playlistId"] = playlistID }
        let json = (try? JSONSerialization.data(withJSONObject: ["watchEndpoint": endpoint], options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        return """
        (function() {
            \(markActiveJS)
            __tunenookMarkActive();
            const command = \(json);
            if (!command || Object.keys(command.watchEndpoint).length === 0) return false;
            const app = document.querySelector('ytmusic-app');
            const controller = app && (app.polymerController || app.inst);
            try {
                if (app && typeof app.resolveCommand === 'function') {
                    app.resolveCommand(command);
                    return true;
                }
                if (controller && typeof controller.handleNavigationEndpoint === 'function') {
                    controller.handleNavigationEndpoint(command);
                    return true;
                }
            } catch (_) {}
            return false;
        })();
        """
    }

    // MARK: - Page internals

    static let stillThereSelector = "ytmusic-you-there-renderer"
    /// The `{type: "log"}` event posted after the observer answers YouTube's "Are you still there?".
    static let stillThereAnsweredEvent = "stillThere.answered"

    /// Defines `__tunenookMarkActive()`, which tells the page the user was just active. YouTube
    /// reads `window._lact` (last activity) to decide when to ask "Are you still there?".
    private static let markActiveJS = """
    function __tunenookMarkActive() {
        try { window._lact = Date.now(); } catch (_) {}
    }
    """

    private static let playerBarJS = """
    const __tunenookPlayerBarSelectors = {
        title: '.ytmusic-player-bar.title, .ytmusicTrackInfoTitle',
        byline: '.ytmusic-player-bar.byline, .ytmusicTrackInfoByline',
        thumbnail: '.ytmusic-player-bar .thumbnail img, ytmusic-player-bar .image, img.ytmusicTrackInfoThumbnail',
        next: '.next-button.ytmusic-player-bar, .ytmusicPlayerControlsNextButton button',
        previous: '.previous-button.ytmusic-player-bar, .ytmusicPlayerControlsPreviousButton button'
    };
    function __tunenookPlayerBar() {
        return document.querySelector('[slot="player-bar"]') || document.querySelector('ytmusic-player-bar');
    }
    function __tunenookPlayerBarElement(name, bar) {
        return bar ? bar.querySelector(__tunenookPlayerBarSelectors[name]) : null;
    }
    """

    /// Runs `body` with `video` bound to the page's `<video>`. Evaluates to whether there was one.
    private static func videoCommand(_ body: String) -> String {
        """
        (function() {
            \(markActiveJS)
            __tunenookMarkActive();
            const video = document.querySelector('video');
            if (!video) return false;
            \(body)
            return true;
        })();
        """
    }

    private static func clickPlayerBarButton(_ name: String) -> String {
        """
        (function() {
            \(markActiveJS)
            __tunenookMarkActive();
            \(playerBarJS)
            const button = __tunenookPlayerBarElement('\(name)', __tunenookPlayerBar());
            if (!button) return false;
            button.click();
            return true;
        })();
        """
    }
}
