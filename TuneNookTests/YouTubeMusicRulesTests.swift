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

    @MainActor @Test func replacedYouTubeIsNotResumed() {
        let youtube = FakeYouTube(playing: true)
        let director = MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube)
        director.handle(.paused)
        director.sourceWillPlay(.radio)
        director.handle(.focus)
        #expect(youtube.resumes == 0)
    }

    @MainActor @Test func replacedRadioIsNotResumed() {
        let station = RadioStation(id: "a", name: "A", subtitle: "", symbol: "", url: URL(string: "http://127.0.0.1:9/none")!, source: "")
        let radio = RadioPlayer(stations: [station])
        let director = MusicDirector(radio: radio, youtube: FakeYouTube(playing: false))
        radio.play(stationID: "a", volume: 1)
        director.handle(.paused)
        #expect(director.suspended)
        director.sourceWillPlay(.youtube)
        #expect(!director.suspended)
        director.handle(.focus)
        #expect(!radio.isOn)
    }

    @MainActor @Test func breakPauseIsOneShotAndResumeFollowsTimerPause() {
        let youtube = FakeYouTube(playing: true)
        let director = MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube)
        director.handle(.breakTime)
        director.handle(.breakTime)
        #expect(youtube.pauses == 1)
        #expect(youtube.resumes == 0)

        let other = FakeYouTube(playing: true)
        let second = MusicDirector(radio: RadioPlayer(stations: []), youtube: other)
        second.handle(.paused)
        second.handle(.breakTime)
        #expect(other.pauses == 1)
        #expect(other.resumes == 1)
    }
}
