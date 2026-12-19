import Foundation
import Testing
@testable import TuneNook

struct PlaybackClockTests {
    private static func state(time: Double, duration: Double = 300, playing: Bool = true) -> PlayerState {
        var state = PlayerState()
        state.currentTime = time
        state.duration = duration
        state.isPlaying = playing
        return state
    }

    private let reported = Date(timeIntervalSinceReferenceDate: 1_000)

    @Test(arguments: [
        (0.0, "0:00"), (9.9, "0:09"), (59, "0:59"), (60, "1:00"), (754, "12:34"),
        (3599, "59:59"), (3600, "1:00:00"), (6960, "1:56:00"), (6961, "1:56:01"), (36_000, "10:00:00"),
        (-5, "0:00"),
    ])
    func clockText(_ seconds: Double, _ expected: String) {
        #expect(PlaybackClock.text(seconds) == expected)
    }

    @Test func playingTimeMovesBetweenReports() {
        let state = Self.state(time: 18)
        #expect(PlaybackClock.time(of: state, reportedAt: reported, now: reported) == 18)
        #expect(PlaybackClock.time(of: state, reportedAt: reported, now: reported.addingTimeInterval(1)) == 19)
        #expect(PlaybackClock.time(of: state, reportedAt: reported, now: reported.addingTimeInterval(1.5)) == 19.5)
    }

    @Test func pausedTimeStaysPut() {
        let state = Self.state(time: 18, playing: false)
        #expect(PlaybackClock.time(of: state, reportedAt: reported, now: reported.addingTimeInterval(2)) == 18)
    }

    @Test func movesAtMostAFewSecondsWithoutAReport() {
        // A page that stopped reporting (stalled, throttled hard) mustn't run the clock away.
        let state = Self.state(time: 18)
        #expect(PlaybackClock.time(of: state, reportedAt: reported, now: reported.addingTimeInterval(60))
                == 18 + PlaybackClock.maxGap)
    }

    @Test func neverPassesTheEndOrGoesBack() {
        let state = Self.state(time: 299, duration: 300)
        #expect(PlaybackClock.time(of: state, reportedAt: reported, now: reported.addingTimeInterval(3)) == 300)
        #expect(PlaybackClock.time(of: Self.state(time: 18), reportedAt: reported, now: reported.addingTimeInterval(-2)) == 18)
    }
}
