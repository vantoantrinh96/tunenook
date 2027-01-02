import Foundation
import Testing
@testable import TuneNook

@MainActor
struct UpdateGateTests {
    let clock = FakeClock()
    let engines = TestEngines()

    func makeEngine(autoStartBreaks: Bool = false) throws -> TimerEngine {
        let clock = self.clock
        let settings = TimerSettings(autoStartBreaks: autoStartBreaks, autoStartFocus: false)
        return try engines.make(settings) { clock.now }
    }

    @Test func isFocusingOnlyInActiveFocus() {
        #expect(UpdateGate.isFocusing(phase: .focus, isActive: true))
        #expect(!UpdateGate.isFocusing(phase: .focus, isActive: false))
        #expect(!UpdateGate.isFocusing(phase: .shortBreak, isActive: true))
        #expect(!UpdateGate.isFocusing(phase: .longBreak, isActive: true))
    }

    @Test func scheduledUpdateOutsideFocusShowsNow() {
        var gate = UpdateGate()
        let show = gate.scheduledUpdateFound(isFocusing: false)
        #expect(show)
        #expect(!gate.isHoldingUpdate)
    }

    @Test func scheduledUpdateDuringFocusIsHeldUntilFocusEnds() {
        var gate = UpdateGate()
        let shownOnFind = gate.scheduledUpdateFound(isFocusing: true)
        #expect(!shownOnFind)
        #expect(gate.isHoldingUpdate)
        let stillFocusing = gate.focusChanged(isFocusing: true)
        #expect(!stillFocusing)
        let focusEnded = gate.focusChanged(isFocusing: false)
        #expect(focusEnded)
        #expect(!gate.isHoldingUpdate)
        let second = gate.focusChanged(isFocusing: false)
        #expect(!second)
    }

    @Test func findOutsideFocusClearsEarlierHold() {
        var gate = UpdateGate()
        _ = gate.scheduledUpdateFound(isFocusing: true)
        let shown = gate.scheduledUpdateFound(isFocusing: false)
        #expect(shown)
        #expect(!gate.isHoldingUpdate)
        let again = gate.focusChanged(isFocusing: false)
        #expect(!again)
    }

    @Test func focusEndingByAbandonShowsHeldUpdate() throws {
        let engine = try makeEngine()
        var gate = UpdateGate()
        engine.start()
        let shownOnFind = gate.scheduledUpdateFound(isFocusing: UpdateGate.isFocusing(phase: engine.phase, isActive: engine.isActive))
        #expect(!shownOnFind)
        engine.abandon()
        let shownAfterAbandon = gate.focusChanged(isFocusing: UpdateGate.isFocusing(phase: engine.phase, isActive: engine.isActive))
        #expect(shownAfterAbandon)
    }

    @Test func manualCheckClearsHold() {
        var gate = UpdateGate()
        _ = gate.scheduledUpdateFound(isFocusing: true)
        gate.userRequestedUpdate()
        #expect(!gate.isHoldingUpdate)
        let shown = gate.focusChanged(isFocusing: false)
        #expect(!shown)
    }

    @Test func relaunchPostponedForBreakAndPausedFocus() throws {
        #expect(UpdateGate.shouldPostponeRelaunch(isActive: true))
        #expect(!UpdateGate.shouldPostponeRelaunch(isActive: false))

        let paused = try makeEngine()
        paused.start()
        paused.pause()
        #expect(UpdateGate.shouldPostponeRelaunch(isActive: paused.isActive))

        let auto = try makeEngine(autoStartBreaks: true)
        auto.start()
        clock.advance(minutes: 25)
        auto.tick()
        #expect(auto.phase == .shortBreak)
        #expect(!UpdateGate.isFocusing(phase: auto.phase, isActive: auto.isActive))
        #expect(UpdateGate.shouldPostponeRelaunch(isActive: auto.isActive))
    }
}
