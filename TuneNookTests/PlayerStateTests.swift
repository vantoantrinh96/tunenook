import Foundation
import Testing
@testable import TuneNook

struct PlayerStateTests {
    @Test func decodesEveryField() throws {
        let body: [String: Any] = [
            "type": "state",
            "isPlaying": true,
            "currentTime": 12.5,
            "duration": 200.0,
            "title": "Lofi Song",
            "artist": "Some Artist",
            "artworkURL": "https://lh3.googleusercontent.com/art.jpg",
            "videoId": "abc123",
            "airPlay": true,
            "airPlayAvailable": true,
        ]
        let state = try #require(PlayerState(message: body))
        #expect(state.isPlaying)
        #expect(state.currentTime == 12.5)
        #expect(state.duration == 200)
        #expect(state.title == "Lofi Song")
        #expect(state.artist == "Some Artist")
        #expect(state.artworkURL == URL(string: "https://lh3.googleusercontent.com/art.jpg"))
        #expect(state.videoID == "abc123")
        #expect(state.isAirPlaying)
        #expect(state.isAirPlayAvailable)
    }

    @Test func missingAirPlayMeansThisMac() throws {
        let state = try #require(PlayerState(message: ["type": "state", "isPlaying": true]))
        #expect(!state.isAirPlaying)
        #expect(!state.isAirPlayAvailable)
    }

    @Test func otherMessageTypesAreIgnored() {
        #expect(PlayerState(message: ["type": "other"]) == nil)
    }

    @Test func missingIsPlayingIsIgnored() {
        #expect(PlayerState(message: ["type": "state", "currentTime": 1.0]) == nil)
    }

    @Test func nonFiniteNumbersBecomeZero() throws {
        let state = try #require(PlayerState(message: [
            "type": "state", "isPlaying": false, "duration": Double.nan, "currentTime": Double.infinity,
        ]))
        #expect(state.duration == 0)
        #expect(state.currentTime == 0)
    }

    @Test func emptyArtworkURLIsNil() throws {
        let state = try #require(PlayerState(message: ["type": "state", "isPlaying": false, "artworkURL": ""]))
        #expect(state.artworkURL == nil)
    }
}
