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

    private static let failed = Status.failed(YouTubeMusicPlayer.loadFailedMessage)

    @Test func aFailedSongThatPlaysAfterAllIsReady() {
        let request = PlaybackRequest(id: 1, item: Self.song, previousVideoID: "old")
        let result = PlayerStatusReducer.receive(Self.state("new", time: 23), request: request, status: Self.failed)
        #expect(result == .init(accept: true, status: .ready))
    }

    @Test func aFailedPlaylistThatPlaysAfterAllIsReady() {
        let request = PlaybackRequest(id: 1, item: Self.playlist, previousVideoID: "old", previousTime: 95)
        let result = PlayerStatusReducer.receive(Self.state("first"), request: request, status: Self.failed)
        #expect(result == .init(accept: true, status: .ready))
    }

    @Test(arguments: [song, playlist])
    func thePreviousSongPlayingOnKeepsTheFailure(item: YTMItem) {
        // Its state is still taken: it is what sounds, so the user must be able to pause it.
        let request = PlaybackRequest(id: 1, item: item, previousVideoID: "old", previousTime: 95)
        let result = PlayerStatusReducer.receive(Self.state("old", time: 120), request: request, status: Self.failed)
        #expect(result == .init(accept: true, status: Self.failed))
    }

    @Test func aFailedSongThatIsntPlayingStaysFailed() {
        let request = PlaybackRequest(id: 1, item: Self.song, previousVideoID: nil)
        let paused = PlayerStatusReducer.receive(Self.state("new", playing: false), request: request, status: Self.failed)
        #expect(paused == .init(accept: true, status: Self.failed))
        let empty = PlayerStatusReducer.receive(Self.state("new", duration: 0), request: request, status: Self.failed)
        #expect(empty == .init(accept: true, status: Self.failed))
    }

    @Test func statesAreIgnoredAfterStop() {
        let result = PlayerStatusReducer.receive(Self.state("new"), request: nil, status: .idle)
        #expect(result == .init(accept: false, status: .idle))
    }

    @Test func watchdogFailsAStillLoadingRequest() {
        let request = PlaybackRequest(id: 3, item: Self.song, previousVideoID: nil)
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: request, status: .loading, lastRejected: nil)
            == .init(accept: false, status: .failed(YouTubeMusicPlayer.loadFailedMessage)))
    }

    @Test func watchdogLeavesAReadyOrNewerRequestAlone() {
        let request = PlaybackRequest(id: 3, item: Self.song, previousVideoID: nil)
        let playing = Self.state("new", time: 50)
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: request, status: .ready, lastRejected: playing)
            == .init(accept: false, status: .ready))
        let newer = PlaybackRequest(id: 4, item: Self.song, previousVideoID: nil)
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: newer, status: .loading, lastRejected: playing)
            == .init(accept: false, status: .loading))
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: nil, status: .idle, lastRejected: playing)
            == .init(accept: false, status: .idle))
    }

    @Test func playlistRestartingThePreviousSongIsAccepted() {
        let request = PlaybackRequest(id: 1, item: Self.playlist, previousVideoID: "old", previousTime: 95)
        let result = PlayerStatusReducer.receive(Self.state("old", time: 0.5), request: request, status: .loading)
        #expect(result == .init(accept: true, status: .ready))
    }

    @Test func playlistIgnoresThePreviousSongCarryingOn() {
        let request = PlaybackRequest(id: 1, item: Self.playlist, previousVideoID: "old", previousTime: 95)
        let result = PlayerStatusReducer.receive(Self.state("old", time: 96), request: request, status: .loading)
        #expect(!result.accept)
    }

    @Test func watchdogTakesARejectedStateThatKeptPlaying() {
        // The page stayed on the same song and kept playing it.
        let request = PlaybackRequest(id: 3, item: Self.playlist, previousVideoID: "old", previousTime: 95)
        let rejected = Self.state("old", time: 120)
        let result = PlayerStatusReducer.loadTimedOut(requestID: 3, current: request, status: .loading, lastRejected: rejected)
        #expect(result == .init(accept: true, status: .ready))
    }

    @Test func watchdogFailsWhenTheRejectedStateIsntPlaying() {
        let request = PlaybackRequest(id: 3, item: Self.playlist, previousVideoID: "old", previousTime: 95)
        let paused = Self.state("old", time: 120, playing: false)
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: request, status: .loading, lastRejected: paused)
            == .init(accept: false, status: .failed(YouTubeMusicPlayer.loadFailedMessage)))
        let stuck = Self.state("old", time: 95)
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: request, status: .loading, lastRejected: stuck)
            == .init(accept: false, status: .failed(YouTubeMusicPlayer.loadFailedMessage)))
    }

    @Test func watchdogDoesntTakeAnotherSongForASongRequest() {
        let request = PlaybackRequest(id: 3, item: Self.song, previousVideoID: "old", previousTime: 95)
        let other = Self.state("old", time: 120)
        #expect(PlayerStatusReducer.loadTimedOut(requestID: 3, current: request, status: .loading, lastRejected: other)
            == .init(accept: false, status: .failed(YouTubeMusicPlayer.loadFailedMessage)))
    }

    @Test func songRequestForThePlayingSongIsAccepted() {
        let song = YTMItem(
            kind: .song, title: "A", subtitle: "", durationText: nil, thumbnailURL: nil, videoID: "a", playlistID: nil)
        let request = PlaybackRequest(id: 1, item: song, previousVideoID: "a", previousTime: 95)
        let result = PlayerStatusReducer.receive(Self.state("a", time: 96), request: request, status: .loading)
        #expect(result == .init(accept: true, status: .ready))
    }

    @Test func timeJumpingBackIsNotAStall() {
        #expect(!PlayerStatusReducer.isStalled(startTime: 95, now: Self.state("new", time: 0.5)))
    }

    @Test func playingWithoutTimeMovingIsAStall() {
        #expect(PlayerStatusReducer.isStalled(startTime: 0, now: Self.state("new", time: 0.2)))
        #expect(!PlayerStatusReducer.isStalled(startTime: 0, now: Self.state("new", time: 9)))
        #expect(!PlayerStatusReducer.isStalled(startTime: 0, now: Self.state("new", time: 0, playing: false)))
    }

    @Test func playingStateIsHeldPausedWhilePauseIsWanted() {
        // A page or route that autoplays after pause() must not sound.
        let held = PlayerStatusReducer.holdPaused(Self.state("new", time: 3), wantsPaused: true)
        #expect(held.repause)
        #expect(!held.state.isPlaying)
        #expect(held.state.videoID == "new")
        #expect(held.state.currentTime == 3)
    }

    @Test func pausedStateNeedsNoRepause() {
        let held = PlayerStatusReducer.holdPaused(Self.state("new", playing: false), wantsPaused: true)
        #expect(!held.repause)
        #expect(held.state == Self.state("new", playing: false))
    }

    @Test func playingStateIsKeptWhenPlayIsWanted() {
        let held = PlayerStatusReducer.holdPaused(Self.state("new"), wantsPaused: false)
        #expect(!held.repause)
        #expect(held.state.isPlaying)
    }

    @Test func loadedButPausedPagePressesPlay() {
        // Some pages (a video in a mix, "watch?v=…&list=RD…") load paused instead of autoplaying.
        #expect(PlayerStatusReducer.pressesPlayAfterLoad(Self.state("new", time: 0, playing: false), wantsPaused: false))
    }

    @Test func autoplayingPageNeedsNoPlay() {
        #expect(!PlayerStatusReducer.pressesPlayAfterLoad(Self.state("new", time: 1), wantsPaused: false))
    }

    @Test func pauseWantedWhileLoadingIsKept() {
        #expect(!PlayerStatusReducer.pressesPlayAfterLoad(Self.state("new", time: 0, playing: false), wantsPaused: true))
    }
}
