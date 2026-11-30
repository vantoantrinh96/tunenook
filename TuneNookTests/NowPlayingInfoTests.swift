import AppKit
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

    @Test func youTubeWithNothingLoadedShowsNothing() {
        let item = YTMItem(kind: .song, title: "Song", subtitle: "", durationText: nil, thumbnailURL: nil, videoID: "v", playlistID: nil)
        #expect(!NowPlayingInfo.youtubeHasContent(current: nil, state: PlayerState()))
        #expect(NowPlayingInfo.youtubeHasContent(current: item, state: PlayerState()))
        #expect(NowPlayingInfo.youtubeHasContent(current: nil, state: state(playing: false)))
    }

    @Test func artworkDrawsOffTheMainThread() async throws {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); image.unlockFocus()
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        let art = try #require(NowPlayingController.artwork(from: png))
        // MPNowPlayingInfoCenter asks for the image on a background queue.
        let box = ArtworkBox(art)
        let drawn = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: box.art.image(at: CGSize(width: 4, height: 4)) != nil) }
        }
        #expect(drawn)
    }

    @Test func undecodableArtworkIsNil() {
        #expect(NowPlayingController.artwork(from: Data("not an image".utf8)) == nil)
    }
}

private struct ArtworkBox: @unchecked Sendable {
    let art: MPMediaItemArtwork
    init(_ art: MPMediaItemArtwork) { self.art = art }
}
