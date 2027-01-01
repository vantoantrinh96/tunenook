import Foundation
import SwiftData
import Testing
@testable import TuneNook

@MainActor
final class FakeClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(minutes: Double) { now.addTimeInterval(minutes * 60) }
}

@MainActor
struct TimerEngineTests {
    let clock = FakeClock()
    let engines = TestEngines()
    var settings = TimerSettings(autoStartBreaks: false, autoStartFocus: false)

    func makeEngine() throws -> (TimerEngine, Recorder) {
        let clock = self.clock
        let engine = try engines.make(settings) { clock.now }
        let recorder = Recorder()
        engine.onSessionEnded = { session, _, _ in recorder.records.append(session) }
        return (engine, recorder)
    }

    @Test func focusCompletesIntoShortBreak() throws {
        let (engine, recorder) = try makeEngine()
        engine.start()
        clock.advance(minutes: 25)
        engine.tick()

        #expect(engine.phase == .shortBreak)
        #expect(engine.status == .idle)
        #expect(recorder.records.count == 1)
        #expect(recorder.records[0].kind == .focus)
        #expect(recorder.records[0].completed)
        #expect(engine.completedFocusCount == 1)
    }

    @Test func pauseFreezesRemainingTime() throws {
        let (engine, _) = try makeEngine()
        engine.start()
        clock.advance(minutes: 10)
        engine.pause()
        clock.advance(minutes: 60)
        engine.tick()

        #expect(engine.remaining == 15 * 60)
        engine.resume()
        clock.advance(minutes: 15)
        engine.tick()
        #expect(engine.phase == .shortBreak)
    }

    @Test func activeDurationExcludesPauses() throws {
        let (engine, recorder) = try makeEngine()
        engine.start()
        clock.advance(minutes: 10)
        engine.pause()
        clock.advance(minutes: 30)
        engine.resume()
        clock.advance(minutes: 15)
        engine.tick()

        #expect(abs((recorder.records.first?.activeDuration ?? 0) - 25 * 60) < 0.001)
    }

    @Test func abandonDoesNotCount() throws {
        let (engine, recorder) = try makeEngine()
        engine.start()
        clock.advance(minutes: 5)
        engine.abandon()

        #expect(engine.phase == .focus)
        #expect(engine.status == .idle)
        #expect(engine.completedFocusCount == 0)
        #expect(recorder.records.map(\.completed) == [false])
    }

    @Test func longBreakAfterInterval() throws {
        var test = self
        test.settings.autoStartBreaks = true
        test.settings.autoStartFocus = true
        let (engine, _) = try test.makeEngine()
        engine.start()
        // 4 focus (25) + 3 short breaks (5) = 115 minutes.
        test.clock.advance(minutes: 115)
        engine.tick()

        #expect(engine.phase == .longBreak)
        #expect(engine.completedFocusCount == 4)
        #expect(engine.isRunning)
    }

    @Test func longBreakCycleStartsOverOnANewDay() throws {
        let (engine, _) = try makeEngine()
        // Three focus sessions today: the next one would earn a long break.
        for _ in 0..<3 {
            engine.start()
            clock.advance(minutes: 25)
            engine.tick()
            engine.skipBreak()
        }
        #expect(engine.cyclePosition == 3)

        clock.advance(minutes: 24 * 60)
        engine.tick()
        #expect(engine.cyclePosition == 0)

        engine.start()
        clock.advance(minutes: 25)
        engine.tick()
        #expect(engine.phase == .shortBreak)
        #expect(engine.completedFocusCount == 1)
    }

    @Test func focusFinishingAfterMidnightCountsForTheNewDay() throws {
        let (engine, _) = try makeEngine()
        for _ in 0..<3 {
            engine.start()
            clock.advance(minutes: 25)
            engine.tick()
            engine.skipBreak()
        }
        // Fixed clock starts at 08:00 UTC; it is now 09:15. Start a focus at 23:50.
        clock.advance(minutes: 14 * 60 + 35)
        engine.start()
        clock.advance(minutes: 25)
        engine.tick()

        #expect(engine.phase == .shortBreak)
        #expect(engine.completedFocusCount == 1)
    }

    @Test func sleepingThroughPhasesCatchesUp() throws {
        var test = self
        test.settings.autoStartBreaks = true
        let (engine, recorder) = try test.makeEngine()
        engine.start()
        // Laptop asleep for 40 minutes: focus (25) and short break (5) both finish.
        test.clock.advance(minutes: 40)
        engine.tick()

        #expect(recorder.records.map(\.kind) == [.focus, .shortBreak])
        #expect(engine.phase == .focus)
        #expect(engine.status == .idle)
        #expect(recorder.records[1].endedAt == recorder.records[0].endedAt.addingTimeInterval(5 * 60))
    }

    @Test func skipBreakReturnsToFocus() throws {
        let (engine, recorder) = try makeEngine()
        engine.start()
        clock.advance(minutes: 25)
        engine.tick()
        engine.start()
        engine.skipBreak()

        #expect(engine.phase == .focus)
        #expect(engine.status == .idle)
        #expect(recorder.records.last?.kind == .shortBreak)
        #expect(recorder.records.last?.completed == false)
    }

    @Test func pickingTaskAfterStartingWithoutOneKeepsTimer() throws {
        let (engine, recorder) = try makeEngine()
        let task = try engines.task("Write")
        engine.start()
        clock.advance(minutes: 5)
        #expect(!engine.isTaskLocked)
        #expect(try engine.requestSwitch(to: task, startNow: false) == nil)

        #expect(engine.currentTaskID == task.id)
        #expect(engine.isRunning)
        #expect(recorder.records.isEmpty)
    }

    @Test func switchingTaskMidSessionNeedsConfirmAndResets() throws {
        let (engine, recorder) = try makeEngine()
        let first = try engines.task("Write")
        let second = try engines.task("Review")
        engine.start(task: first)
        clock.advance(minutes: 5)
        engine.pause()

        let change = try engine.requestSwitch(to: second, startNow: false)
        #expect(change != nil)
        #expect(engine.currentTaskID == first.id)
        #expect(engine.isPaused)

        try engine.confirm(change!)
        #expect(engine.currentTaskID == second.id)
        #expect(engine.isRunning)
        #expect(engine.remaining == 25 * 60)
        #expect(recorder.records.map(\.completed) == [false])
        #expect(recorder.records.first?.taskID == first.id)
    }

    @Test func switchingDuringBreakIsFree() throws {
        let (engine, _) = try makeEngine()
        engine.start(task: try engines.task("Write"))
        clock.advance(minutes: 25)
        engine.tick()
        engine.start()
        let review = try engines.task("Review")
        #expect(try engine.requestSwitch(to: review, startNow: false) == nil)
        #expect(engine.phase == .shortBreak)
        #expect(engine.isRunning)
    }

    /// A fixed offset whose name isn't in the time zone database.
    @Test func aTimeZoneWithoutANameStillCounts() throws {
        let clock = self.clock
        let locale = CoreLocale(timeZone: try #require(TimeZone(secondsFromGMT: 12_345)), firstWeekday: 2)
        let engine = try engines.make(settings, locale: locale) { clock.now }
        engine.start()
        clock.advance(minutes: 25)
        engine.tick()

        #expect(engine.phase == .shortBreak)
    }

    @Test func deselectedTaskIsNotRecorded() throws {
        let (engine, recorder) = try makeEngine()
        engine.start(task: try engines.task("Write"))
        engine.setCurrentTask(nil)
        clock.advance(minutes: 25)
        engine.tick()

        #expect(recorder.records.count == 1)
        #expect(recorder.records[0].completed)
        #expect(recorder.records[0].taskID == nil)
    }

    @Test func pickingTaskAfterDeselectingKeepsTimer() throws {
        let (engine, recorder) = try makeEngine()
        let second = try engines.task("Review")
        engine.start(task: try engines.task("Write"))
        engine.setCurrentTask(nil)
        engine.selectTask(second)

        #expect(engine.isRunning)
        #expect(engine.currentTaskID == second.id)
        #expect(recorder.records.isEmpty)
    }

    @Test(arguments: [
        Date.distantPast,
        Date(timeIntervalSince1970: -.greatestFiniteMagnitude),
        Date(timeIntervalSince1970: -.infinity),
    ])
    func pauseBackdatedTooFarStopsAtTheStartOfTheRun(date: Date) throws {
        let (engine, _) = try makeEngine()
        engine.start()
        clock.advance(minutes: 10)
        engine.pause(asOf: date)

        #expect(engine.isPaused)
        #expect(engine.remaining == 25 * 60)
    }

    @Test(arguments: [
        Date.distantFuture,
        Date(timeIntervalSince1970: .greatestFiniteMagnitude),
        Date(timeIntervalSince1970: .infinity),
        Date(timeIntervalSince1970: .nan),
    ])
    func pauseDatedInTheFuturePausesNow(date: Date) throws {
        let (engine, _) = try makeEngine()
        engine.start()
        clock.advance(minutes: 10)
        engine.pause(asOf: date)

        #expect(engine.isPaused)
        #expect(engine.remaining == 15 * 60)
    }

    // MARK: The store

    /// The engine and its settings, and a SwiftData store where nothing may arrive.
    @Test func theTimerRunsOnTheCoreAndRecordsTheSession() throws {
        let old = try ModelContainer(
            for: Topic.self, TodoTask.self, FocusSession.self, configurations: .init(isStoredInMemoryOnly: true))
        let (engine, recorder) = try makeEngine()
        let task = try engines.task("Write")
        let start = clock.now
        engine.start(task: task)
        #expect(try engines.store.timerState().status == .running(endsAt: start.addingTimeInterval(25 * 60)))
        clock.advance(minutes: 25)
        engine.tick()

        let sessions = try engines.store.sessions(.init(from: .distantPast, to: .distantFuture), limit: 10).sessions
        #expect(sessions.count == 1)
        #expect(sessions.first?.taskID == task.id)
        #expect(sessions.first?.startedAt == start)
        #expect(sessions.first?.completed == true)
        #expect(recorder.records.count == 1)
        #expect(try old.mainContext.fetchCount(FetchDescriptor<FocusSession>()) == 0)
    }

    @Test func changingFocusMinutesInSettingsChangesTheNextPhase() throws {
        let clock = self.clock
        let temporary = try TemporaryStore(now: clock.now)
        let settings = SettingsStore(store: temporary.store, clock: { clock.now })
        let engine = TimerEngine(store: temporary.store, settings: settings, clock: { clock.now })
        #expect(engine.remaining == 25 * 60)
        settings.binding(.focusMinutes).wrappedValue = 50
        #expect(engine.remaining == 50 * 60)
        engine.start()
        #expect(engine.status == .running(endsAt: clock.now.addingTimeInterval(50 * 60)))

        // A phase that runs keeps its end.
        settings.binding(.focusMinutes).wrappedValue = 10
        #expect(engine.remaining == 50 * 60)
    }

    /// As when it was deleted on another Mac a moment ago.
    @Test func aTaskThatIsGoneLeavesTheTimerAsItWas() throws {
        let (engine, recorder) = try makeEngine()
        let task = try engines.task("Write")
        engine.start(task: task)
        let gone = TimerTask(id: UUID(), title: "Gone")
        for command: (TimerEngine) -> Void in [
            { $0.start(task: gone) }, { $0.setCurrentTask(gone) }, { $0.selectTask(gone) }, { $0.startFocus(on: gone) },
        ] {
            #expect(throws: CoreStoreError.notFound) { try engine.attempt(command) }
        }
        #expect(throws: CoreStoreError.notFound) {
            try engine.confirm(#require(try engine.requestSwitch(to: gone, startNow: true)))
        }
        #expect(engine.isRunning)
        #expect(engine.currentTaskID == task.id)
        #expect(recorder.records.isEmpty)

        // Idle, it does not start without a task either, and an earlier failure is not told again.
        engine.abandon()
        #expect(throws: CoreStoreError.notFound) { try engine.requestSwitch(to: gone, startNow: true) }
        #expect(!engine.isActive)
        try engine.attempt { $0.toggle() }
        #expect(engine.isRunning)
    }

    @Test func theTimerFollowsWhatOthersChange() async throws {
        let (engine, _) = try makeEngine()
        let task = try engines.task("Write")
        _ = try engines.store.timerStart(taskID: task.id, now: clock.now)
        #expect(await eventually { engine.isRunning })
        #expect(engine.currentTaskID == task.id)
        #expect(engine.currentTaskTitle == "Write")
    }

    @Test func aRenamedTaskEndsUnderItsNewName() throws {
        let (engine, _) = try makeEngine()
        let task = try engines.task("Old")
        engine.start(task: task)
        let log = logCallbacks(of: engine)
        _ = try engines.store.updateTask(task.id, TaskChanges(title: "New"), now: clock.now)
        engine.abandon()
        #expect(log.entries.last == .ended(.focus, completed: false, task: "New", currentTask: "New"))
    }

    @Test func theTimersTaskIsKeptUpToDate() async throws {
        let (engine, _) = try makeEngine()
        let task = try engines.task("Write")
        engine.selectTask(task)
        #expect(engine.currentTask?.title == "Write")
        _ = try engines.store.updateTask(task.id, TaskChanges(title: "Edit", isDone: true), now: clock.now)
        #expect(await eventually { engine.currentTask?.title == "Edit" })
        #expect(engine.currentTaskTitle == "Edit")
        #expect(engine.currentTask?.isDone == true)
        // It can't be reopened from the next day on, and the timer's tick notices the day.
        #expect(engine.currentTask?.isLocked == false)
        clock.advance(minutes: 24 * 60)
        engine.tick()
        #expect(engine.currentTask?.isLocked == true)

        try engines.store.deleteTask(task.id, now: clock.now)
        #expect(await eventually { engine.currentTaskID == nil })
        #expect(engine.currentTask == nil && engine.currentTaskTitle == nil)
    }

    // MARK: Callbacks

    /// Logs every callback in order, with what the engine shows while it runs.
    func logCallbacks(of engine: TimerEngine) -> CallbackLog {
        let log = CallbackLog()
        engine.onRunningScheduled = { [unowned engine] kind, _ in
            log.entries.append(.scheduled(kind, currentTask: engine.currentTaskTitle))
        }
        engine.onRunningCancelled = { [unowned engine] in
            log.entries.append(.cancelled(isPaused: engine.isPaused))
        }
        engine.onSessionEnded = { [unowned engine] session, title, _ in
            log.entries.append(.ended(
                session.kind, completed: session.completed, task: title,
                currentTask: engine.currentTaskTitle))
        }
        return log
    }

    @Test func switchingFocusReportsTheOldTaskBeforeTheNewOneStarts() throws {
        let (engine, _) = try makeEngine()
        let a = try engines.task("A")
        let b = try engines.task("B")
        engine.start(task: a)
        let log = logCallbacks(of: engine)
        clock.advance(minutes: 5)
        engine.startFocus(on: b)

        #expect(log.entries == [
            .cancelled(isPaused: false),
            .ended(.focus, completed: false, task: "A", currentTask: "A"),
            .scheduled(.focus, currentTask: "B"),
        ])
        #expect(engine.currentTaskID == b.id)
    }

    @Test func cancelledCallbackTellsAPauseFromAStop() throws {
        let (engine, _) = try makeEngine()
        engine.start()
        let log = logCallbacks(of: engine)
        engine.pause()
        #expect(log.entries == [.cancelled(isPaused: true)])

        engine.resume()
        log.entries = []
        engine.abandon()
        #expect(log.entries == [
            .cancelled(isPaused: false),
            .ended(.focus, completed: false, task: nil, currentTask: nil),
        ])
    }

    @Test func completedFocusIsReportedBeforeItsBreakStarts() throws {
        var test = self
        test.settings.autoStartBreaks = true
        let (engine, _) = try test.makeEngine()
        engine.start()
        let log = logCallbacks(of: engine)
        test.clock.advance(minutes: 25)
        engine.tick()

        #expect(log.entries == [
            .ended(.focus, completed: true, task: nil, currentTask: nil),
            .scheduled(.shortBreak, currentTask: nil),
        ])
    }
}

@MainActor
final class CallbackLog {
    enum Entry: Equatable {
        case scheduled(SessionKind, currentTask: String?)
        case cancelled(isPaused: Bool)
        case ended(SessionKind, completed: Bool, task: String?, currentTask: String?)
    }

    var entries: [Entry] = []
}

@MainActor
final class Recorder {
    var records: [EndedSession] = []
}
