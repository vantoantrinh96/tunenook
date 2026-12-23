import Foundation
import SwiftData
import Testing
@testable import TuneNook

@MainActor
private final class FakeYouTube: YouTubePlayback {
    var isPlaying: Bool
    var pauses = 0
    var resumes = 0
    var stops = 0
    var volume: Float = 1
    init(playing: Bool) { isPlaying = playing }
    func resume() { resumes += 1; isPlaying = true }
    func pause() { pauses += 1; isPlaying = false }
    func stop() { stops += 1; isPlaying = false }
    func setVolume(_ volume: Float) { self.volume = volume }
}

struct YouTubeMusicRulesTests {
    let low = MusicRules.breakVolume

    func command(
        _ moment: MusicMoment, playing: Bool, suspended: Bool = false,
        _ action: MusicRules.BreakAction = .lowerVolume
    ) -> YouTubeMusicCommand {
        YouTubeMusicRules.command(for: moment, playing: playing, suspended: suspended, breakAction: action)
    }

    @Test func breakFollowsTheBreakSetting() {
        #expect(command(.breakTime, playing: true) == .setVolume(low))
        #expect(command(.breakTime, playing: true, .keepPlaying) == .setVolume(1))
        #expect(command(.breakTime, playing: true, .stop) == .pause)
        // YouTube Music has no break station, so it pauses.
        #expect(command(.breakTime, playing: true, .switchStation) == .pause)
    }
    @Test func focusRestoresFullVolume() {
        #expect(command(.focus, playing: true) == .setVolume(1))
        #expect(command(.focusReady, playing: true) == .setVolume(1))
    }
    @Test func breakResumeResumesUnderTheBreakSetting() {
        #expect(command(.breakTime, playing: false, suspended: true) == .resume(volume: low))
        #expect(command(.breakTime, playing: false, suspended: true, .keepPlaying) == .resume(volume: 1))
        #expect(command(.breakTime, playing: false, suspended: true, .stop) == .resume(volume: 1))
    }
    @Test func neverStartsMusic() {
        for action in MusicRules.BreakAction.allCases {
            for m in [MusicMoment.focus, .breakTime, .focusReady, .paused, .stopped] {
                #expect(command(m, playing: false, action) == .leaveAlone)
            }
        }
    }
    @Test func timerPauseAndResume() {
        #expect(command(.paused, playing: true) == .suspend)
        #expect(command(.focus, playing: false, suspended: true) == .resume(volume: 1))
    }
    @Test func stopAndSkippedPausedBreakStayOff() {
        #expect(command(.stopped, playing: true) == .pause)
        #expect(command(.focusReady, playing: false, suspended: true) == .pause)
    }

    @MainActor @Test func directorPausesYouTubeAtBreakWhenTheRuleStops() {
        let youtube = FakeYouTube(playing: true)
        let radio = RadioPlayer(stations: [])
        let director = MusicDirector(radio: radio, youtube: youtube, rules: { MusicRules(breakAction: .stop) })
        director.handle(.breakTime)
        #expect(youtube.pauses == 1)
        #expect(youtube.resumes == 0)
        #expect(!radio.isOn)
    }

    @MainActor @Test func directorLowersYouTubeAtBreakAndRestoresItAtFocus() {
        let youtube = FakeYouTube(playing: true)
        let director = MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube, rules: { MusicRules() })
        director.handle(.breakTime)
        #expect(youtube.isPlaying)
        #expect(youtube.pauses == 0)
        #expect(youtube.volume == MusicRules.breakVolume)
        director.handle(.focus)
        #expect(youtube.volume == 1)
    }

    @MainActor @Test func timerPauseInLoweredBreakComesBackLowered() {
        let youtube = FakeYouTube(playing: true)
        let director = MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube, rules: { MusicRules() })
        director.handle(.breakTime)
        director.handle(.paused)
        #expect(!youtube.isPlaying)
        #expect(director.youtubeSuspended)
        director.handle(.breakTime)
        #expect(youtube.isPlaying)
        #expect(youtube.volume == MusicRules.breakVolume)
    }

    @MainActor @Test func stoppingInLoweredBreakRestoresFullVolume() {
        let youtube = FakeYouTube(playing: true)
        let director = MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube, rules: { MusicRules() })
        director.handle(.breakTime)
        director.handle(.stopped)
        #expect(!youtube.isPlaying)
        #expect(youtube.volume == 1)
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
        let director = MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube, rules: { MusicRules(breakAction: .stop) })
        director.handle(.breakTime)
        director.handle(.breakTime)
        #expect(youtube.pauses == 1)
        #expect(youtube.resumes == 0)

        let other = FakeYouTube(playing: true)
        let second = MusicDirector(radio: RadioPlayer(stations: []), youtube: other, rules: { MusicRules(breakAction: .stop) })
        second.handle(.paused)
        second.handle(.breakTime)
        #expect(other.pauses == 1)
        #expect(other.resumes == 1)
    }

    /// Paused by hand in a lowered break, YouTube isn't resumed at focus but must not stay quiet.
    @MainActor @Test func focusRestoresVolumeEvenWhenPausedByHand() {
        let youtube = FakeYouTube(playing: true)
        let director = MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube, rules: { MusicRules() })
        director.handle(.breakTime)
        youtube.pause()
        #expect(youtube.volume == MusicRules.breakVolume)
        director.handle(.focus)
        #expect(youtube.volume == 1)
        #expect(youtube.resumes == 0)
    }

    @MainActor @Test func stopMusicForgetsTheTimerSuspension() {
        let youtube = FakeYouTube(playing: true)
        let director = MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube, rules: { MusicRules() })
        director.handle(.breakTime)
        director.handle(.paused)
        #expect(director.youtubeSuspended)
        director.stopMusic()
        #expect(youtube.stops == 1)
        #expect(youtube.volume == 1)
        #expect(!director.youtubeSuspended)
        director.handle(.focus)
        #expect(youtube.resumes == 0)
    }

    @MainActor @Test func stopMusicTurnsOffTheRadioForGood() {
        let radio = RadioPlayer(stations: [.init(id: "a", name: "A", subtitle: "", symbol: "leaf", url: URL(string: "http://127.0.0.1:9/a")!, source: "")])
        let director = MusicDirector(radio: radio, rules: { MusicRules() })
        radio.pick("a")
        #expect(radio.isOn)
        director.handle(.paused)
        #expect(director.suspended)
        director.stopMusic()
        director.handle(.focus)
        #expect(!radio.isOn)
    }

    /// A break that runs out leaves the timer idle by default, and the music must not stay quiet.
    @MainActor @Test func musicIsBackAtFullVolumeWhenABreakRunsOut() throws {
        let container = try ModelContainer(
            for: Topic.self, TodoTask.self, FocusSession.self, configurations: .init(isStoredInMemoryOnly: true))
        let youtube = FakeYouTube(playing: true)
        let director = MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube, rules: { MusicRules() })
        let engine = TimerEngine()
        let coordinator = SessionCoordinator(
            context: container.mainContext, engine: engine, goalStore: GoalStore(defaults: TestDefaults.make()),
            rewards: RewardStore(defaults: TestDefaults.make()), notifications: NotificationService(),
            celebrations: CelebrationCenter(), music: director)
        coordinator.attach()
        director.handle(.breakTime)
        #expect(youtube.volume == MusicRules.breakVolume)
        engine.onSessionEnded?(SessionRecord(
            kind: .shortBreak, startedAt: .now.addingTimeInterval(-300), endedAt: .now,
            activeDuration: 300, completed: true, task: nil))
        #expect(youtube.volume == 1)
        #expect(youtube.isPlaying)
    }

    @MainActor @Test func pickingTheStationOnAirKeepsTheBreakVolume() async {
        let station = RadioStation(id: "a", name: "A", subtitle: "", symbol: "", url: URL(string: "http://127.0.0.1:9/none")!, source: "")
        let radio = RadioPlayer(stations: [station])
        radio.play(stationID: "a", volume: 0.3)
        radio.pick("a")
        try? await Task.sleep(for: .milliseconds(200))
        #expect(radio.volume == 0.3)
        radio.stop()
    }

    @MainActor @Test func radioPlaysAtTheUsersVolumeTimesTheRules() {
        let station = RadioStation(id: "a", name: "A", subtitle: "", symbol: "", url: URL(string: "http://127.0.0.1:9/none")!, source: "")
        let radio = RadioPlayer(stations: [station])
        radio.userVolume = 0.5
        radio.play(stationID: "a", volume: 0.3)
        #expect(abs(radio.outputVolume - 0.15) < 0.001)
        radio.userVolume = 1
        #expect(abs(radio.outputVolume - 0.3) < 0.001)
        #expect(radio.volume == 0.3)
        radio.stop()
    }
}
