import Foundation
import Testing
@testable import TuneNook

@MainActor
struct WakeGuardTests {
    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    @Test func allowsPlayBeforeAnySleep() {
        let clock = Clock()
        let guardian = WakeGuard(now: { clock.now })
        #expect(guardian.playBlockReason == nil)
    }

    /// From the log for #33: macOS sent "play" 0.75 s after the Mac woke.
    @Test func blocksPlayWhileAsleepAndJustAfterWaking() {
        let clock = Clock()
        let guardian = WakeGuard(now: { clock.now })
        guardian.willSleep()
        #expect(guardian.playBlockReason == "the Mac is going to sleep")

        clock.now += 3600
        guardian.didWake()
        clock.now += 0.75
        #expect(guardian.playBlockReason == "the Mac woke 0.8s ago")

        clock.now += WakeGuard.grace
        #expect(guardian.playBlockReason == nil)
    }

    @Test func screenWakeAlsoStartsTheGracePeriod() {
        let clock = Clock()
        let guardian = WakeGuard(now: { clock.now })
        guardian.didWake()
        clock.now += 9.9
        #expect(guardian.playBlockReason != nil)
        clock.now += 0.1
        #expect(guardian.playBlockReason == nil)
    }

    @Test func clockGoingBackDoesNotBlock() {
        let wake = Date(timeIntervalSince1970: 1_000_000)
        #expect(WakeGuard.playBlockReason(asleep: false, lastWake: wake, now: wake - 5) == nil)
    }
}
