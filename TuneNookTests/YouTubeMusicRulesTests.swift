import Foundation
import Testing
@testable import TuneNook

@MainActor
private final class FakeYouTube: YouTubePlayback {
    var isPlaying: Bool
    var pauses = 0
    var resumes = 0
    init(playing: Bool) { isPlaying = playing }
    func resume() { resumes += 1; isPlaying = true }
    func pause() { pauses += 1; isPlaying = false }
}

struct YouTubeMusicRulesTests {
    @Test func breakStartPauses() { #expect(YouTubeMusicRules.command(for: .breakTime, playing: true, suspended: false) == .pause) }
    @Test func breakResumeResumes() { #expect(YouTubeMusicRules.command(for: .breakTime, playing: false, suspended: true) == .resume) }
    @Test func neverStartsMusic() {
        for m in [MusicMoment.focus, .breakTime, .focusReady, .paused, .stopped] {
            #expect(YouTubeMusicRules.command(for: m, playing: false, suspended: false) == .leaveAlone)
        }
    }
    @Test func timerPauseAndResume() {
        #expect(YouTubeMusicRules.command(for: .paused, playing: true, suspended: false) == .suspend)
        #expect(YouTubeMusicRules.command(for: .focus, playing: false, suspended: true) == .resume)
    }
    @Test func stopAndSkippedPausedBreakStayOff() {
        #expect(YouTubeMusicRules.command(for: .stopped, playing: true, suspended: false) == .pause)
        #expect(YouTubeMusicRules.command(for: .focusReady, playing: false, suspended: true) == .pause)
    }

    @MainActor @Test func directorPausesYouTubeAtBreakAndIgnoresRadioRule() {
        let youtube = FakeYouTube(playing: true)
        let radio = RadioPlayer(stations: [])
        let director = MusicDirector(radio: radio, youtube: youtube, rules: { MusicRules(breakAction: .keepPlaying) })
        director.handle(.breakTime)
        #expect(youtube.pauses == 1)
        #expect(youtube.resumes == 0)
        #expect(!radio.isOn)
    }

    @MainActor @Test func directorSuspendsAndResumesYouTubeWithTheTimer() {
        let youtube = FakeYouTube(playing: true)
        let director = MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube)
        director.handle(.paused)
        #expect(youtube.pauses == 1)
        #expect(director.youtubeSuspended)
        director.handle(.focus)
        #expect(youtube.resumes == 1)
        #expect(!director.youtubeSuspended)
    }

    @MainActor @Test func radioWillPlayFiresOnlyWhenComingOn() {
        let station = RadioStation(id: "a", name: "A", subtitle: "", symbol: "", url: URL(string: "http://127.0.0.1:9/none")!, source: "")
        let radio = RadioPlayer(stations: [station])
        var count = 0
        radio.onWillPlay = { count += 1 }
        radio.play(stationID: "a", volume: 1)
        #expect(count == 1)
        radio.play(stationID: "a", volume: 0.3)
        #expect(count == 1)
        radio.stop()
        radio.play(stationID: "missing", volume: 1)
        #expect(count == 1)
    }
}
