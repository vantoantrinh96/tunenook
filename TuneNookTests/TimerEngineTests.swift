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
        #expect(engine.requestSwitch(to: task, startNow: false) == nil)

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

        let change = engine.requestSwitch(to: second, startNow: false)
        #expect(change != nil)
        #expect(engine.currentTaskID == first.id)
        #expect(engine.isPaused)

        engine.confirm(change!)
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
        #expect(engine.requestSwitch(to: review, startNow: false) == nil)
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

    /// Until Task 13 the views make tasks the core doesn't have.
    @Test func aTaskTheCoreDoesNotKnowStartsWithoutATask() throws {
        let (engine, recorder) = try makeEngine()
        let unknown = TodoTask(title: "New", estimatedSessions: 1).timerTask
        engine.startFocus(on: unknown)
        #expect(engine.isRunning)
        #expect(engine.currentTaskID == nil)
        #expect(!engine.isTaskLocked)
        clock.advance(minutes: 25)
        engine.tick()
        #expect(recorder.records.map(\.completed) == [true])
        #expect(recorder.records[0].taskID == nil)

        // In a break, idle or running, it starts focus as for any other task.
        for isRunning in [false, true] {
            #expect(engine.phase == .shortBreak)
            if isRunning { engine.start() }
            engine.startFocus(on: unknown)
            #expect(engine.phase == .focus)
            #expect(engine.isRunning)
            clock.advance(minutes: 25)
            engine.tick()
        }
    }

    @Test func aTaskTheCoreDoesNotKnowStillStopsTheOneBefore() throws {
        let (engine, _) = try makeEngine()
        engine.start(task: try engines.task("A"))
        let log = logCallbacks(of: engine)
        engine.startFocus(on: TodoTask(title: "New", estimatedSessions: 1).timerTask)
        #expect(log.entries == [
            .cancelled(isPaused: false),
            .ended(.focus, completed: false, task: "A", currentTask: "A"),
            .scheduled(.focus, currentTask: nil),
        ])
        engine.start(task: try engines.task("B"))
        engine.selectTask(TodoTask(title: "New", estimatedSessions: 1).timerTask)
        #expect(!engine.isActive)
        #expect(engine.currentTaskID == nil)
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
        engine.start(task: try engines.task("Old"))
        let log = logCallbacks(of: engine)
        engine.latestTitle = { _ in "New" }
        engine.abandon()
        #expect(log.entries.last == .ended(.focus, completed: false, task: "New", currentTask: "New"))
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
