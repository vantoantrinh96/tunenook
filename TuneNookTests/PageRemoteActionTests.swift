import Foundation
import JavaScriptCore
import Testing
@testable import TuneNook

struct PageRemoteActionTests {
    @Test func decodesEachAction() {
        #expect(PageRemoteAction(message: ["type": "remote", "action": "play"]) == .play)
        #expect(PageRemoteAction(message: ["type": "remote", "action": "pause"]) == .pause)
        #expect(PageRemoteAction(message: ["type": "remote", "action": "nexttrack"]) == .next)
        #expect(PageRemoteAction(message: ["type": "remote", "action": "previoustrack"]) == .previous)
    }

    @Test func ignoresOtherMessages() {
        #expect(PageRemoteAction(message: ["type": "state", "isPlaying": true]) == nil)
        #expect(PageRemoteAction(message: ["type": "remote", "action": "seekto"]) == nil)
        #expect(PageRemoteAction(message: "remote") == nil)
    }

    /// The page's own handlers are blocked and TuneNook's go through the bridge.
    @Test func overrideScriptRoutesEveryActionToTheBridge() {
        let script = PlayerBridgeScript.mediaSessionOverride
        for action in ["play", "pause", "nexttrack", "previoustrack"] {
            #expect(script.contains("'\(action)'"))
        }
        #expect(script.contains("messageHandlers.\(PlayerBridgeScript.handlerName)"))
    }

    /// WebKit's card names the song from the page's media-session metadata.
    @Test func observerSetsMediaSessionMetadata() {
        #expect(PlayerBridgeScript.observer.contains("new MediaMetadata("))
    }
}

struct StillTherePromptTests {
    /// YouTube asks "Are you still there?" when the page sees no input; the hidden page never
    /// does, so the observer keeps its activity time fresh and answers the prompt.
    @Test func observerKeepsThePageActiveAndAnswersThePrompt() {
        let script = PlayerBridgeScript.observer
        #expect(script.contains("window._lact = Date.now()"))
        #expect(script.contains(PlayerBridgeScript.stillThereSelector))
        #expect(script.contains("'\(PlayerBridgeScript.stillThereAnsweredEvent)'"))
        #expect(script.contains("button.click()"))
    }

    /// Commands sent from TuneNook count as the user being active.
    @Test func commandsMarkThePageActive() {
        for script in [
            PlayerBridgeScript.play(), PlayerBridgeScript.pause(), PlayerBridgeScript.next(),
            PlayerBridgeScript.previous(), PlayerBridgeScript.navigate(videoID: "abc", playlistID: nil),
        ] {
            #expect(script.contains("__tunenookMarkActive();"))
        }
    }

    @Test func playsAgainOnlyWhenNobodyPaused() {
        #expect(PlayerStatusReducer.resumesAfterStillTherePrompt(wantsPaused: false, hasRequest: true))
        #expect(!PlayerStatusReducer.resumesAfterStillTherePrompt(wantsPaused: true, hasRequest: true))
        #expect(!PlayerStatusReducer.resumesAfterStillTherePrompt(wantsPaused: false, hasRequest: false))
    }

    @Test func answeredEventIsParsedAsLog() throws {
        let event = try #require(PageLogEvent(message: [
            "type": "log", "event": PlayerBridgeScript.stillThereAnsweredEvent, "clicked": NSNumber(value: true),
        ]))
        #expect(event.event == PlayerBridgeScript.stillThereAnsweredEvent)
    }
}

/// Runs `PlayerBridgeScript.observer` in JavaScriptCore against a stub page.
struct StillTherePromptScriptTests {
    private static let stubPage = """
    var window = this;
    var messages = [];
    var intervals = [];
    var timeouts = [];
    var listeners = {};
    var promptShown = false;
    var clicks = 0;
    function HTMLMediaElement() {}
    function HTMLVideoElement() {}
    var navigator = {};
    var button = { click: function() { clicks += 1; promptShown = false; } };
    var prompt = {
        getClientRects: function() { return promptShown ? [{}] : []; },
        querySelector: function(selector) { return selector === 'button' ? button : null; }
    };
    var document = {
        visibilityState: 'hidden',
        hasFocus: function() { return false; },
        querySelector: function(selector) { return selector === 'ytmusic-you-there-renderer' ? prompt : null; },
        querySelectorAll: function() { return []; },
        addEventListener: function(name, fn) { (listeners[name] = listeners[name] || []).push(fn); }
    };
    window.addEventListener = function() {};
    window.webkit = { messageHandlers: { tunenook: { postMessage: function(m) { messages.push(m); } } } };
    function setInterval(fn) { intervals.push(fn); }
    function setTimeout(fn) { timeouts.push(fn); }
    function runTimers() { timeouts.splice(0).forEach(function(fn) { fn(); }); intervals.forEach(function(fn) { fn(); }); }
    function answered() { return messages.filter(function(m) { return m.event === 'stillThere.answered'; }).length; }
    """

    private func makeContext() throws -> JSContext {
        let context = try #require(JSContext())
        context.exceptionHandler = { _, exception in
            Issue.record("JavaScript error: \(exception?.toString() ?? "?")")
        }
        context.evaluateScript(Self.stubPage)
        context.evaluateScript(PlayerBridgeScript.observer)
        return context
    }

    @Test func marksThePageActiveOnLoad() throws {
        let context = try makeContext()
        #expect(context.evaluateScript("typeof window._lact === 'number' && window._lact > 0").toBool())
    }

    @Test func answersAVisiblePromptOnce() throws {
        let context = try makeContext()
        context.evaluateScript("runTimers()")
        #expect(context.evaluateScript("clicks").toInt32() == 0)

        context.evaluateScript("promptShown = true; window._lact = 0; runTimers(); runTimers();")
        #expect(context.evaluateScript("clicks").toInt32() == 1)
        #expect(context.evaluateScript("answered()").toInt32() == 1)
        #expect(context.evaluateScript("window._lact > 0").toBool())
    }

    @Test func checksForThePromptWhenThePagePauses() throws {
        let context = try makeContext()
        context.evaluateScript("""
            promptShown = true;
            var media = new HTMLMediaElement();
            listeners['pause'].forEach(function(fn) { fn({ target: media }); });
            timeouts.splice(0).forEach(function(fn) { fn(); });
            """)
        #expect(context.evaluateScript("clicks").toInt32() == 1)
    }
}
