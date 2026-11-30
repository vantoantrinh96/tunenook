import MediaPlayer
import Testing
@testable import TuneNook

@MainActor
struct NowPlayingInfoTests {
    private func state(playing: Bool, duration: Double = 200) -> PlayerState {
        var s = PlayerState()
        s.isPlaying = playing
        s.currentTime = 42
        s.duration = duration
        s.title = "Song"
        s.artist = "Artist"
        return s
    }

    @Test func playingSongShowsProgressAndRate() {
        let info = NowPlayingInfo.youtube(state(playing: true), artwork: nil)
        #expect(info[MPMediaItemPropertyTitle] as? String == "Song")
        #expect(info[MPMediaItemPropertyArtist] as? String == "Artist")
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? Double == 200)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 42)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
        #expect(info[MPMediaItemPropertyArtwork] == nil)
    }

    @Test func pausedSongHasZeroRate() {
        let info = NowPlayingInfo.youtube(state(playing: false), artwork: nil)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
    }

    @Test func unknownDurationIsOmitted() {
        let info = NowPlayingInfo.youtube(state(playing: true, duration: 0), artwork: nil)
        #expect(info[MPMediaItemPropertyPlaybackDuration] == nil)
    }

    @Test func artworkIsIncludedWhenLoaded() {
        let art = MPMediaItemArtwork(boundsSize: .init(width: 1, height: 1)) { _ in .init() }
        let info = NowPlayingInfo.youtube(state(playing: true), artwork: art)
        #expect(info[MPMediaItemPropertyArtwork] != nil)
    }

    @Test func seekingIsOnlyForYouTube() {
        #expect(NowPlayingInfo.seekEnabled(active: .youtube))
        #expect(!NowPlayingInfo.seekEnabled(active: .radio))
    }
}
