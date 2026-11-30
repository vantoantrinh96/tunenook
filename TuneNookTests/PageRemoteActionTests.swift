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
