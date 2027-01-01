import Foundation
import Testing
@testable import TuneNook

/// Sessions that end while the store can't be written to.
@MainActor
struct HeldSessionTests {
    private let clock = FakeClock()
    private let engines = TestEngines()

    private func makeEngine(autoStartBreaks: Bool = false) throws -> TimerEngine {
        let clock = clock
        return try engines.make(TimerSettings(autoStartBreaks: autoStartBreaks, autoStartFocus: false)) { clock.now }
    }

    private func sessions() throws -> [SessionItem] { try engines.store.allSessions() }

    private func wait(_ seconds: TimeInterval) { clock.now.addTimeInterval(seconds) }

    @Test func aPhaseEndThatCannotBeSavedIsShownAndTriedAgain() throws {
        let engine = try makeEngine()
        let task = try engines.task("Write")
        let other = try engines.otherConnection()
        let start = clock.now
        engine.start(task: task)
        clock.advance(minutes: 25)
        try other.lock()
        let begin = ContinuousClock.now
        engine.tick()
        // Not the five seconds the store waits otherwise, with room for a slow machine.
        #expect(ContinuousClock.now - begin < .seconds(2))
        #expect(engine.failure == TimerFailure(step: .phaseEnd, error: .busy))
        #expect(engine.isHoldingSession && engine.isActive)
        #expect(engine.remaining == 0)

        // What would change the session does nothing meanwhile.
        engine.pause()
        #expect(engine.isRunning)
        engine.toggle()
        #expect(engine.isRunning && engine.isHoldingSession)
        #expect(throws: CoreStoreError.busy) { try engine.attempt { $0.setCurrentTask(nil) } }
        #expect(engine.currentTaskID == task.id)

        try other.unlock()
        wait(60)
        engine.tick()
        #expect(engine.failure == nil)
        #expect(engine.phase == .shortBreak && !engine.isActive)
        engine.tick()
        let saved = try #require(try sessions().first)
        #expect(try sessions().count == 1)
        #expect(saved.completed && saved.taskID == task.id)
        #expect(saved.startedAt == start && saved.endedAt == start.addingTimeInterval(25 * 60))
    }

    /// A tick a second must not block the main actor a quarter of each.
    @Test func theTriesGetFurtherApart() throws {
        let engine = try makeEngine()
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 25)
        try other.lock()
        engine.tick()
        try other.unlock()
        // The store would take it, so whether it is saved tells whether it was tried.
        wait(1)
        engine.tick()
        #expect(engine.isHoldingSession)
        try other.lock()
        wait(1)
        engine.tick()
        try other.unlock()
        wait(3)
        engine.tick()
        #expect(engine.isHoldingSession)
        wait(1)
        engine.tick()
        #expect(!engine.isHoldingSession)
        #expect(try sessions().count == 1)
        #expect(TimerEngine.retryDelays == [2, 4, 8, 16, 30])
    }

    @Test func aClockSetBackDoesNotPutTheNextTryOff() throws {
        let engine = try makeEngine()
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 25)
        try other.lock()
        engine.tick()
        try other.unlock()
        engine.discardSession()
        engine.start()
        try other.lock()
        engine.abandon()
        try other.unlock()
        wait(-3600)
        engine.tick()
        #expect(!engine.isHoldingSession)
    }

    @Test func aStopThatCannotBeSavedKeepsItsTime() throws {
        let engine = try makeEngine()
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 10)
        let stop = clock.now
        try other.lock()
        engine.abandon()
        #expect(engine.failure == TimerFailure(step: .stop(at: stop), error: .busy))
        // The timer stands still, past the end of the phase too.
        clock.advance(minutes: 30)
        engine.tick()
        #expect(engine.remaining == 15 * 60)
        #expect(engine.isHoldingSession)

        try other.unlock()
        #expect(engine.retrySaving())
        #expect(!engine.isActive && engine.phase == .focus && engine.failure == nil)
        let saved = try #require(try sessions().first)
        #expect(try sessions().count == 1)
        #expect(!saved.completed && saved.endedAt == stop)
    }

    @Test func aPausedSessionCanBeStoppedLaterToo() throws {
        let engine = try makeEngine()
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 10)
        engine.pause()
        try other.lock()
        engine.abandon()
        #expect(engine.isHoldingSession)
        try other.unlock()
        engine.abandon()
        #expect(!engine.isActive)
        #expect(try sessions().count == 1)
    }

    @Test func stoppingAPhaseThatIsOverStillCountsIt() throws {
        let engine = try makeEngine(autoStartBreaks: true)
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 25)
        try other.lock()
        engine.tick()
        engine.abandon()
        #expect(engine.failure?.step == .phaseEnd)
        try other.unlock()
        engine.abandon()
        // And the break that started with its end is stopped.
        #expect(!engine.isActive && engine.phase == .focus)
        #expect(try sessions().filter { $0.kind == .focus }.map(\.completed) == [true])
        #expect(engine.completedFocusCount == 1)
    }

    @Test func aDiscardedSessionLeavesTheTimerIdleAndNoTrace() throws {
        let engine = try makeEngine()
        let other = try engines.otherConnection()
        var discarded: [SessionKind] = [], ended = 0
        engine.onSessionDiscarded = { discarded.append($0) }
        engine.onSessionEnded = { _, _, _ in ended += 1 }
        engine.start()
        // Nothing is held, so there is nothing to discard.
        engine.discardSession()
        #expect(engine.isRunning)

        clock.advance(minutes: 25)
        try other.lock()
        engine.tick()
        engine.discardSession()
        #expect(!engine.isActive && engine.phase == .focus && engine.failure == nil)
        #expect(discarded == [.focus] && ended == 0)
        // It is free at once, with the store still locked.
        engine.start()
        #expect(engine.isRunning)

        try other.unlock()
        clock.advance(minutes: 25)
        engine.tick()
        #expect(try sessions().count == 1)
        #expect(ended == 1)
    }

    @Test func aSkippedBreakIsHeldToo() throws {
        let engine = try makeEngine(autoStartBreaks: true)
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 25)
        engine.tick()
        #expect(engine.phase == .shortBreak && engine.isRunning)
        try other.lock()
        engine.skipBreak()
        #expect(engine.failure?.step == .skip(at: clock.now))
        try other.unlock()
        wait(2)
        engine.tick()
        #expect(engine.phase == .focus && !engine.isActive)
        #expect(try sessions().count == 2)
    }

    /// Or the session would go to the task before.
    @Test func aTaskThatCannotBeSetStartsNothing() throws {
        let engine = try makeEngine()
        let before = try engines.task("Before")
        engine.setCurrentTask(before)
        engine.start(task: TimerTask(id: UUID(), title: "Gone"))
        #expect(!engine.isActive)
        #expect(engine.failure == TimerFailure(step: .command, error: .notFound))
        #expect(!engine.isHoldingSession)
        // A tick is no answer to it, and the next command that works is.
        engine.tick()
        #expect(engine.failure != nil)
        engine.start(task: before)
        #expect(engine.failure == nil && engine.isRunning)
        // A view that asked tells of it itself.
        #expect(throws: CoreStoreError.notFound) {
            try engine.attempt { $0.setCurrentTask(TimerTask(id: UUID(), title: "Gone")) }
        }
        #expect(engine.failure == nil)
    }
}
