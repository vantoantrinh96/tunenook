import Foundation
import Testing
@testable import TuneNook

struct PlayerStatusReducerTests {
    private typealias Status = YouTubeMusicPlayer.Status

    private static let song = YTMItem(
        kind: .song, title: "Song", subtitle: "", durationText: nil, thumbnailURL: nil,
        videoID: "new", playlistID: nil)
    private static let playlist = YTMItem(
        kind: .playlist, title: "Mix", subtitle: "", durationText: nil, thumbnailURL: nil,
        videoID: nil, playlistID: "PL1")

    private static func state(_ videoID: String?, duration: Double = 200, time: Double = 0, playing: Bool = true) -> PlayerState {
        var state = PlayerState()
        state.videoID = videoID
        state.duration = duration
        state.currentTime = time
        state.isPlaying = playing
        return state
    }

    @Test func playlistLoadIgnoresThePreviousSong() {
        let request = PlaybackRequest(id: 1, item: Self.playlist, previousVideoID: "old")
        let result = PlayerStatusReducer.receive(Self.state("old", time: 95), request: request, status: .loading)
        #expect(!result.accept)
        #expect(result.status == .loading)
    }

    @Test func playlistLoadAcceptsItsFirstSong() {
        let request = PlaybackRequest(id: 1, item: Self.playlist, previousVideoID: "old")
        let result = PlayerStatusReducer.receive(Self.state("first"), request: request, status: .loading)
        #expect(result.accept)
        #expect(result.status == .ready)
    }

    @Test func songLoadIgnoresOtherVideos() {
        let request = PlaybackRequest(id: 1, item: Self.song, previousVideoID: "old")
        let result = PlayerStatusReducer.receive(Self.state("old"), request: request, status: .loading)
        #expect(!result.accept)
        #expect(result.status == .loading)
    }

    @Test func matchingStateWithDurationIsReady() {
        let request = PlaybackRequest(id: 1, item: Self.song, previousVideoID: nil)
        let result = PlayerStatusReducer.receive(Self.state("new"), request: request, status: .loading)
        #expect(result == .init(accept: true, status: .ready))
    }

    @Test func matchingStateWithoutDurationKeepsLoading() {
        let request = PlaybackRequest(id: 1, item: Self.song, previousVideoID: nil)
        let result = PlayerStatusReducer.receive(Self.state("new", duration: 0), request: request, status: .loading)
        #expect(result == .init(accept: true, status: .loading))
    }

    @Test func onceReadyAnyTrackIsAccepted() {
        // Next/previous and the playlist moving on change the video ID.
        let request = PlaybackRequest(id: 1, item: Self.song, previousVideoID: "old")
        let result = PlayerStatusReducer.receive(Self.state("other"), request: request, status: .ready)
        #expect(result == .init(accept: true, status: .ready))
    }

    @Test func statesAreIgnoredAfterStop() {
        let result = PlayerStatusReducer.receive(Self.state("new"), request: nil, status: .idle)
        #expect(result == .init(accept: false, status: .idle))
    }

    @Test func watchdogFailsAStillLoadingRequest() {
        let request = PlaybackRequest(id: 3, item: Self.song, previousVideoID: nil)
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: request, status: .loading)
            == .failed(YouTubeMusicPlayer.loadFailedMessage))
    }

    @Test func watchdogLeavesAReadyOrNewerRequestAlone() {
        let request = PlaybackRequest(id: 3, item: Self.song, previousVideoID: nil)
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: request, status: .ready) == .ready)
        let newer = PlaybackRequest(id: 4, item: Self.song, previousVideoID: nil)
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: newer, status: .loading) == .loading)
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: nil, status: .idle) == .idle)
    }

    @Test func playingWithoutTimeMovingIsAStall() {
        #expect(PlayerStatusReducer.isStalled(startTime: 0, now: Self.state("new", time: 0.2)))
        #expect(!PlayerStatusReducer.isStalled(startTime: 0, now: Self.state("new", time: 9)))
        #expect(!PlayerStatusReducer.isStalled(startTime: 0, now: Self.state("new", time: 0, playing: false)))
    }
}
