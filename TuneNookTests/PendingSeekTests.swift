import Foundation
import Testing
@testable import TuneNook

struct PendingSeekTests {
    private let asked = Date(timeIntervalSinceReferenceDate: 1_000)
    private var seek: PendingSeek { PendingSeek(target: 200, videoID: "a", askedAt: asked) }

    private func report(at time: Double, playing: Bool = true, videoID: String = "a") -> PlayerState {
        var state = PlayerState()
        state.currentTime = time
        state.duration = 300
        state.isPlaying = playing
        state.videoID = videoID
        return state
    }

    @Test func anOldReportDoesNotMoveTheTimeBack() {
        let result = seek.resolve(report(at: 20), now: asked.addingTimeInterval(1))
        #expect(result.state.currentTime == 201)
        #expect(!result.isOver)
    }

    @Test func anOldReportWhilePausedStaysAtTheTarget() {
        let result = seek.resolve(report(at: 20, playing: false), now: asked.addingTimeInterval(1))
        #expect(result.state.currentTime == 200)
        #expect(!result.isOver)
    }

    @Test func anOldReportStillUpdatesTheRest() {
        #expect(!seek.resolve(report(at: 20, playing: false), now: asked).state.isPlaying)
    }

    @Test func neverShowsATimePastTheEnd() {
        let late = PendingSeek(target: 299.5, videoID: "a", askedAt: asked)
        #expect(late.resolve(report(at: 20), now: asked.addingTimeInterval(2)).state.currentTime == 300)
    }

    @Test(arguments: [199.0, 200, 201.2])
    func aReportNearTheTargetEndsIt(time: Double) {
        let result = seek.resolve(report(at: time), now: asked.addingTimeInterval(1))
        #expect(result.state.currentTime == time)
        #expect(result.isOver)
    }

    @Test func anotherSongEndsIt() {
        let result = seek.resolve(report(at: 0, videoID: "b"), now: asked)
        #expect(result.state.currentTime == 0)
        #expect(result.isOver)
    }

    @Test func believesThePageAgainAfterAWhile() {
        let result = seek.resolve(report(at: 23), now: asked.addingTimeInterval(PendingSeek.patience))
        #expect(result.state.currentTime == 23)
        #expect(result.isOver)
    }
}
