import Foundation
import Testing
@testable import TuneNook

/// Sessions that end while the store can't be written to.
@MainActor
struct HeldSessionTests {
    private let clock = FakeClock()
    private let engines = TestEngines()

    private func makeEngine(autoStartBreaks: Bool = false, autoStartFocus: Bool = false) throws -> TimerEngine {
        let clock = clock
        let settings = TimerSettings(autoStartBreaks: autoStartBreaks, autoStartFocus: autoStartFocus)
        return try engines.make(settings) { clock.now }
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
        // A quarter of a second, with room for a slow machine.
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
        // And no break starts.
        #expect(!engine.isActive && engine.phase == .shortBreak)
        #expect(try sessions().map(\.completed) == [true])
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

    /// None of what would have followed was ever on the screen. The defaults start breaks only.
    @Test(arguments: [(true, true), (true, false), (false, false)])
    func aPhaseSavedLateIsTheOnlyOne(autoStartBreaks: Bool, autoStartFocus: Bool) throws {
        let engine = try makeEngine(autoStartBreaks: autoStartBreaks, autoStartFocus: autoStartFocus)
        let other = try engines.otherConnection()
        var followUps = 0, scheduled = 0
        engine.onSessionEnded = { followUps += $2 == nil ? 0 : 1 }
        engine.start()
        engine.onRunningScheduled = { _, _ in scheduled += 1 }
        clock.advance(minutes: 25)
        let end = clock.now
        try other.lock()
        engine.tick()
        clock.advance(minutes: 91)
        try other.unlock()
        engine.tick()
        #expect(!engine.isActive && engine.failure == nil && engine.phase == .shortBreak)
        clock.advance(minutes: 91)
        engine.tick()
        #expect(try sessions().map(\.endedAt) == [end])
        #expect(engine.completedFocusCount == 1 && followUps == 1 && scheduled == 0)
    }

    @Test func aBreakSkippedLateStartsNoFocus() throws {
        let engine = try makeEngine(autoStartBreaks: true, autoStartFocus: true)
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 25)
        engine.tick()
        clock.advance(minutes: 1)
        let skip = clock.now
        try other.lock()
        engine.skipBreak()
        clock.advance(minutes: 41)
        try other.unlock()
        engine.tick()
        #expect(!engine.isActive && engine.phase == .focus)
        clock.advance(minutes: 41)
        engine.tick()
        let saved = try sessions().sorted { $0.startedAt < $1.startedAt }
        #expect(saved.map(\.kind) == [.focus, .shortBreak])
        #expect(saved.last?.endedAt == skip)
        // One that saves at once starts the next as ever.
        engine.start()
        clock.advance(minutes: 25)
        engine.tick()
        engine.skipBreak()
        #expect(engine.isRunning && engine.phase == .focus)
    }

    @Test func aPhaseThatIsOverStaysOverIfTheClockIsSetBack() throws {
        let engine = try makeEngine()
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 25)
        let end = clock.now
        try other.lock()
        engine.tick()
        wait(-1200)
        engine.tick()
        #expect(engine.remaining == 0 && engine.isHoldingSession)
        try other.unlock()
        #expect(engine.retrySaving())
        #expect(!engine.isActive)
        #expect(try sessions().map(\.endedAt) == [end])
    }

    @Test func aPhaseThatIsSavedEndsTheNoticeOfAnEarlierCommand() throws {
        let engine = try makeEngine()
        engine.start()
        engine.setCurrentTask(TimerTask(id: UUID(), title: "Gone"))
        #expect(engine.failure?.step == .command)
        clock.advance(minutes: 25)
        engine.tick()
        #expect(engine.failure == nil)
    }

    // MARK: Quitting

    @Test func quittingAsksOnlyWithASessionThatCannotBeSaved() throws {
        #expect(QuitGuard.mayQuit(nil) { _ in .stay })
        let engine = try makeEngine()
        #expect(QuitGuard.mayQuit(engine) { _ in .stay })
        let other = try engines.otherConnection()
        engine.start()
        #expect(QuitGuard.mayQuit(engine) { _ in .stay })
        clock.advance(minutes: 25)
        try other.lock()
        engine.tick()
        #expect(!QuitGuard.mayQuit(engine) { _ in .stay })
        #expect(engine.isHoldingSession)
        #expect(QuitGuard.mayQuit(engine) { _ in .quit })

        // The last try saves it, so there is nothing to ask.
        try other.unlock()
        #expect(QuitGuard.mayQuit(engine) { _ in .stay })
        #expect(try sessions().count == 1)
    }

    @Test func theQuestionEndsOnceTheSessionIsSaved() throws {
        let engine = try makeEngine()
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 25)
        try other.lock()
        engine.tick()
        #expect(!QuitGuard.isSaved(engine))
        try other.unlock()
        wait(60)
        #expect(QuitGuard.isSaved(engine))
        #expect(try sessions().count == 1)
    }

    @Test func aLogoutWaitsForTheSessionAWhileAndThenGoesOn() throws {
        QuitGuard.saveBeforeSystemQuit(nil)
        let engine = try makeEngine()
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 25)
        try other.lock()
        engine.tick()
        let waited = ContinuousClock().measure {
            QuitGuard.saveBeforeSystemQuit(engine, limit: .milliseconds(600))
        }
        #expect(waited >= .milliseconds(600) && waited < .seconds(4))
        #expect(engine.isHoldingSession)
        #expect(QuitGuard.systemQuitLimit == .seconds(5))
        try other.unlock()
    }

    /// The store is free again after a second.
    @Test func aSessionIsStillSavedDuringALogout() throws {
        let engine = try makeEngine()
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: 25)
        try other.lock()
        engine.tick()
        nonisolated(unsafe) let connection = other
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { try? connection.unlock() }
        QuitGuard.saveBeforeSystemQuit(engine)
        #expect(!engine.isHoldingSession)
        #expect(try sessions().count == 1)
    }

    @Test(arguments: [true, false])
    func anUpdateDoesNotRelaunchOverAHeldSession(isStopped: Bool) throws {
        let engine = try makeEngine()
        let other = try engines.otherConnection()
        engine.start()
        clock.advance(minutes: isStopped ? 10 : 25)
        try other.lock()
        if isStopped { engine.abandon() } else { engine.tick() }
        #expect(engine.isHoldingSession)
        #expect(UpdateGate.shouldPostponeRelaunch(isActive: engine.isActive))
        try other.unlock()
        engine.retrySaving()
        #expect(!UpdateGate.shouldPostponeRelaunch(isActive: engine.isActive))
    }

    @Test func aFullDiskIsNamed() {
        let reason = "DiskFull (13): database or disk is full"
        #expect(CoreStoreError.database(reason: reason).localizedDescription.contains("disk may be full"))
    }
}
