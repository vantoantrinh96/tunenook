import CoreBindings
import Foundation
import Testing
@testable import TuneNook

@MainActor
struct CoreStoreTests {
    let clock = FakeClock()
    let temporary: TemporaryStore
    var store: CoreStore { temporary.store }

    init() throws { temporary = try TemporaryStore(now: clock.now) }

    private func addTask(deadline: Date? = nil) throws -> TaskItem {
        let topic = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        return try store.addTask(
            title: "Write", estimatedSessions: 2, topicID: topic.id, deadline: deadline, now: clock.now)
    }

    // MARK: Notices

    @Test func noticesArriveOnTheMainActor() async {
        var wasMainThread: Bool?
        let observation = store.observe([.topics]) { wasMainThread = Thread.isMainThread }
        let (store, now) = (store, clock.now)
        await Task.detached {
            #expect(pthread_main_np() == 0)
            _ = try? store.addTopic(name: "Work", colorHex: "#E5533D", now: now)
        }.value
        #expect(await eventually { wasMainThread != nil })
        #expect(wasMainThread == true)
        observation.cancel()
    }

    @Test func observersHearOnlyOfTheirAreas() async throws {
        var heard: [String] = []
        let goals = store.observe([.goals]) { heard.append("goals") }
        let topics = store.observe([.topics, .rewards]) { heard.append("topics") }
        _ = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        #expect(await eventually { !heard.isEmpty })
        #expect(heard == ["topics"])
        goals.cancel()
        topics.cancel()
    }

    @Test func observersAreNotCalledAfterCancel() async throws {
        var cancelled = 0, released = 0, kept = 0
        let first = store.observe([.topics]) { cancelled += 1 }
        var second: CoreStore.Observation? = store.observe([.topics]) { released += 1 }
        let third = store.observe([.topics]) { kept += 1 }
        // The calls are on their way, but the main actor is busy here.
        _ = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        first.cancel()
        #expect(second != nil)
        second = nil
        #expect(await eventually { kept == 1 })
        #expect(cancelled == 0)
        #expect(released == 0)
        third.cancel()
    }

    @Test func aBurstOfNoticesRefreshesOnce() async throws {
        var calls = 0, seen = 0
        let store = store
        let observation = store.observe([.topics]) {
            calls += 1
            seen = (try? store.topics().count) ?? 0
        }
        for n in 1...20 { _ = try store.addTopic(name: "Topic \(n)", colorHex: "#E5533D", now: clock.now) }
        #expect(await eventually { calls > 0 })
        #expect(seen == 20)

        _ = try store.addTopic(name: "Later", colorHex: "#E5533D", now: clock.now)
        #expect(await eventually { seen == 21 })
        #expect(calls == 2)
        observation.cancel()
    }

    @Test func observersDoNotKeepTheStore() throws {
        var temporary: TemporaryStore? = try TemporaryStore(now: clock.now)
        weak let store = temporary?.store
        weak var facade: TaskStore?
        do {
            let tasks = TaskStore(store: temporary!.store)
            facade = tasks
            #expect(facade != nil)
        }
        #expect(facade == nil)
        temporary = nil
        #expect(store == nil)
    }

    // MARK: Errors

    @Test func everyCoreErrorMapsToAStoreError() {
        let pairs: [(StoreError, CoreStoreError)] = [
            (.UnknownTimeZone(id: "x"), .unknownTimeZone(id: "x")),
            (.Database(reason: "x"), .database(reason: "x")),
            (.NotFound, .notFound),
            (.Invalid(reason: "x"), .invalid(reason: "x")),
            (.Busy, .busy),
            (.TaskInUse, .taskInUse),
            (.Import(reason: "x"), .importFailed(reason: "x")),
            (.Snapshot(reason: "x"), .badSnapshot(reason: "x")),
            (.SchemaTooNew, .schemaTooNew),
        ]
        for (core, expected) in pairs {
            #expect(CoreStoreError(core) == expected)
            #expect(expected.errorDescription?.isEmpty == false)
        }
    }

    @Test func realFailuresAreStoreErrors() throws {
        let task = try addTask()
        #expect(throws: CoreStoreError.notFound) { try store.deleteTask(UUID(), now: clock.now) }
        #expect { try store.mergeTopic(task.topicID, into: task.topicID, now: clock.now) } throws: {
            if case CoreStoreError.invalid = $0 { true } else { false }
        }
        _ = try store.timerStartFocus(on: task.id, now: clock.now)
        #expect(store.timerIsTaskLocked(task.id))
        #expect(throws: CoreStoreError.taskInUse) { try store.deleteTask(task.id, now: clock.now) }
        // A folder is no store.
        #expect {
            _ = try CoreStore(path: FileManager.default.temporaryDirectory, deviceID: "this-mac")
        } throws: {
            if case CoreStoreError.database = $0 { true } else { false }
        }
    }

    // MARK: Values

    @Test func datesSaturateInsteadOfTrapping() throws {
        #expect(Date(timeIntervalSince1970: .infinity).milliseconds == .max)
        #expect(Date(timeIntervalSince1970: -.infinity).milliseconds == .min)
        #expect(Date(timeIntervalSince1970: .nan).milliseconds == .max)
        #expect(Date(timeIntervalSince1970: 1.5).milliseconds == 1500)

        let task = try addTask(deadline: Date(timeIntervalSince1970: .infinity))
        #expect(task.bucket == .tomorrow)
        #expect(task.deadline == Date(milliseconds: .max))
        _ = try store.taskBoard(topicID: nil, now: .distantFuture)
        _ = try store.progress(now: Date(timeIntervalSince1970: -.infinity))
    }

    @Test func changesLeaveTheRestOfATaskAlone() throws {
        let deadline = Date(timeIntervalSince1970: 1_800_000_000)
        let task = try addTask(deadline: deadline)
        let renamed = try store.updateTask(task.id, TaskChanges(title: "Edit"), now: clock.now)
        #expect(renamed.title == "Edit")
        #expect(renamed.deadline == deadline)
        let freed = try store.updateTask(task.id, TaskChanges(deadline: .remove), now: clock.now)
        #expect(freed.deadline == nil)
        let moved = try store.updateTask(task.id, TaskChanges(deadline: .set(deadline), isDone: true), now: clock.now)
        #expect(moved.deadline == deadline)
        #expect(moved.isDone)
        #expect(moved.estimatedSessions == 2)
    }

    @Test func aTimerCommandSavesItsSession() throws {
        let task = try addTask()
        let start = clock.now
        try store.setGoal(DailyGoal(kind: .sessions, target: 1), now: start)
        #expect(try store.timerStartFocus(on: task.id, now: start).state.status
            == .running(endsAt: start.addingTimeInterval(1500)))
        clock.advance(minutes: 25)
        let outcome = try store.timerTick(now: clock.now)
        guard case .sessionEnded(let session, let followUp?)? = outcome.events.first else {
            Issue.record("no session ended")
            return
        }
        #expect(session == EndedSession(
            kind: .focus, startedAt: start, endedAt: clock.now, activeDuration: 1500, completed: true,
            taskID: task.id))
        #expect(followUp.goalReachedStreak == 1)
        #expect(followUp.celebrations(taskTitle: "Write").contains(.goalReached(streak: 1)))
        let page = try store.sessions(SessionQuery(started: start...clock.now, kind: .focus), limit: 10)
        #expect(page.sessions.map(\.taskTitle) == ["Write"])
        #expect(!page.hasMore)
    }

    // MARK: Sync

    @Test func aPassCarriesATopicToAnotherMac() async throws {
        let other = try TemporaryStore(now: clock.now)
        _ = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        func input(_ files: [Data]) -> SyncInput {
            SyncInput(remoteFiles: files, radioIsStopped: true, deviceName: "Mac", appVersion: "1")
        }
        #expect(try !store.syncHasBaseline())
        guard case .done(let file, _, let report) = try await store.syncPass(input([]), now: clock.now) else {
            Issue.record("the pass did not finish")
            return
        }
        #expect(report == SyncReport())
        #expect(try store.syncHasBaseline())
        // A file that is no snapshot makes a Mac that has not synced before wait.
        let waiting = try await other.store.syncPass(input([Data("?".utf8)]), now: clock.now)
        #expect(waiting == .waitingForDownload(SyncReport(unreadable: [0])))
        #expect(try DeviceSnapshot.decode(file).topics.map(\.name) == ["Work"])
    }

    // MARK: Locale

    @Test func localeChangeReachesTheCore() async throws {
        let center = NotificationCenter()
        var locale = CoreLocale.utc
        let observer = CoreLocaleObserver(store: store, center: center) { locale }
        var calls = 0
        let observation = store.observeLocale { calls += 1 }
        // 08:00 in London, still the day before in Honolulu.
        let day = try store.progress(now: clock.now).today
        #expect(day == CoreLocale.utc.calendar.startOfDay(for: clock.now))

        locale.timeZone = try #require(TimeZone(identifier: "Pacific/Honolulu"))
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        #expect(store.locale == locale)
        #expect(try store.progress(now: clock.now).today == locale.calendar.startOfDay(for: clock.now))
        #expect(try store.progress(now: clock.now).today != day)
        #expect(await eventually { calls == 1 })

        let monday = try store.weeklyTotals(weeks: 1, now: clock.now).first?.weekStart
        locale.firstWeekday = 1
        center.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        #expect(try store.weeklyTotals(weeks: 1, now: clock.now).first?.weekStart != monday)
        withExtendedLifetime((observer, observation)) {}
    }
}
