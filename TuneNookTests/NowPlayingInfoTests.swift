import Testing
@testable import TuneNook

struct NowPlayingInfoTests {
    private func state(playing: Bool) -> PlayerState {
        var s = PlayerState()
        s.isPlaying = playing
        s.title = "Song"
        s.artist = "Artist"
        return s
    }

    @Test func seekingIsOnlyForYouTube() {
        #expect(NowPlayingInfo.seekEnabled(active: .youtube))
        #expect(!NowPlayingInfo.seekEnabled(active: .radio))
    }

    @Test func youTubeWithNothingLoadedShowsNothing() {
        let item = YTMItem(kind: .song, title: "Song", subtitle: "", durationText: nil, thumbnailURL: nil, videoID: "v", playlistID: nil)
        #expect(!NowPlayingInfo.youtubeHasContent(current: nil, state: PlayerState()))
        #expect(NowPlayingInfo.youtubeHasContent(current: item, state: PlayerState()))
        #expect(NowPlayingInfo.youtubeHasContent(current: nil, state: state(playing: false)))
    }
}
