import CoreBindings
import Foundation
import os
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

    /// The body's own read comes before the second change, so only another call can show it.
    @Test func aChangeDuringDeliveryBringsOneMoreCall() async throws {
        var calls = 0, seen = 0
        let (store, now) = (store, clock.now)
        let observation = store.observe([.topics]) {
            calls += 1
            seen = (try? store.topics().count) ?? 0
            if calls == 1 { _ = try? store.addTopic(name: "During", colorHex: "#E5533D", now: now) }
        }
        _ = try store.addTopic(name: "Work", colorHex: "#E5533D", now: now)
        #expect(await eventually { seen == 2 })
        for _ in 0..<20 { await Task.yield() }
        #expect(calls == 2)
        observation.cancel()
    }

    @Test func aBurstFromTheBackgroundLosesNothing() async throws {
        var calls = 0, seen = 0
        let (store, now) = (store, clock.now)
        let observation = store.observe([.topics]) {
            calls += 1
            seen = (try? store.topics().count) ?? 0
        }
        await withTaskGroup(of: Void.self) { group in
            for writer in 1...4 {
                group.addTask {
                    for n in 1...25 {
                        _ = try? store.addTopic(name: "Topic \(writer).\(n)", colorHex: "#E5533D", now: now)
                    }
                }
            }
        }
        #expect(await eventually { seen == 100 })
        #expect(calls <= 100)
        observation.cancel()
    }

    @Test func observersDoNotKeepTheStore() throws {
        var temporary: TemporaryStore? = try TemporaryStore(now: clock.now)
        weak var store = temporary?.store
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
        let pairs: [(CoreError, CoreStoreError)] = [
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

    @Test func anUnexpectedErrorKeepsItsMessage() {
        struct Panic: LocalizedError { var errorDescription: String? { "index out of bounds" } }
        #expect {
            try CoreStore.translating { throw Panic() }
        } throws: {
            guard case CoreStoreError.database(let reason) = $0 else { return false }
            return reason.contains("index out of bounds")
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

    @Test func severalSettingsAreOneChangeOrNone() throws {
        let notices = OSAllocatedUnfairLock(initialState: 0)
        let temporary = try TemporaryStore(
            now: clock.now, hooks: CoreStore.Hooks(didChange: { notices.withLock { $0 += 1 } }))
        let store = temporary.store
        let goal = DailyGoal(kind: .sessions, target: 3)
        #expect(throws: CoreStoreError.self) {
            try store.setSettings(
                [.focusMinutes: .int(50), .pauseOnLock: .bool(false), .idleMinutes: .int(3)], goal: goal, now: clock.now)
        }
        #expect(try store.settings().focusMinutes == 25)
        #expect(try store.settings().pauseOnLock)
        #expect(try store.goal() == .default)
        #expect(notices.withLock { $0 } == 0)

        try store.setSettings(
            [.focusMinutes: .int(50), .pauseOnLock: .bool(false), .breakStationId: .string("lofi")], goal: goal,
            now: clock.now)
        #expect(try store.settings().focusMinutes == 50)
        #expect(try !store.settings().pauseOnLock)
        #expect(try store.settings().breakStationID == "lofi")
        #expect(try store.goal() == goal)
        #expect(notices.withLock { $0 } == 1)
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
        let page = try store.sessions(SessionQuery(from: start, to: clock.now, kind: .focus), limit: 10)
        #expect(page.sessions.map(\.taskTitle) == ["Write"])
        #expect(!page.hasMore)
    }

    @Test func aFollowUpLeavesOutAnUnknownIcon() {
        let followUp = SessionFollowUp(
            goalReachedStreak: nil, unlockedIDs: ["flame", "from-the-future"],
            cues: [
                .streakMilestone(days: 7), .iconUnlocked(iconId: "flame"), .iconUnlocked(iconId: "from-the-future"),
                .sessionComplete,
            ])
        #expect(followUp.celebrations(taskTitle: "Write") == [
            .streakMilestone(days: 7), MenuBarIcon.with(id: "flame").map(Celebration.iconUnlocked),
            .sessionComplete(taskTitle: "Write"),
        ].compactMap { $0 })
    }

    @Test func reversedDatesDoNotTrap() throws {
        _ = try store.timerStart(now: clock.now)
        _ = try store.timerAbandon(now: clock.now.addingTimeInterval(60))
        let (early, late) = (clock.now.addingTimeInterval(-3600), clock.now.addingTimeInterval(3600))
        #expect(try store.sessions(SessionQuery(from: early, to: late), limit: 10).sessions.count == 1)
        #expect(try store.sessions(SessionQuery(from: late, to: early), limit: 10)
            == SessionPage(sessions: [], hasMore: false))
        #expect {
            try store.heatmap(from: clock.now, to: clock.now.addingTimeInterval(-86_400), now: clock.now)
        } throws: {
            if case CoreStoreError.invalid = $0 { true } else { false }
        }
    }

    // MARK: Sync

    private func pass(
        _ store: CoreStore, _ files: [Data] = [], name: String = "This Mac", keepsThisMac: Bool? = nil,
        radioIsStopped: Bool = true
    ) async throws -> SyncOutcome {
        try await store.syncPass(
            SyncInput(
                remoteFiles: files, keepsThisMac: keepsThisMac, radioIsStopped: radioIsStopped, deviceName: name,
                appVersion: "1"),
            now: clock.now)
    }

    /// This Mac's file after a pass that has to finish.
    private func file(
        _ store: CoreStore, _ files: [Data] = [], name: String = "This Mac", keepsThisMac: Bool? = nil
    ) async throws -> Data {
        let outcome = try await pass(store, files, name: name, keepsThisMac: keepsThisMac)
        guard case .done(let file, _, _) = outcome else {
            Issue.record("the pass did not finish: \(outcome)")
            return Data()
        }
        return file
    }

    @Test func aPassCarriesATopicToAnotherMac() async throws {
        let other = try TemporaryStore(now: clock.now, deviceID: "other-mac")
        let topic = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        #expect(try !store.syncHasBaseline())
        let sent = try await file(store)
        #expect(try store.syncHasBaseline())

        guard case .done(_, let effects, let report) = try await pass(other.store, [sent]) else {
            Issue.record("the pass did not finish")
            return
        }
        #expect(try other.store.topics() == [topic])
        #expect(effects.isEmpty)
        #expect(report == SyncReport(devices: [
            RemoteDevice(deviceID: "this-mac", deviceName: "This Mac", exportedAt: clock.now, isStale: false),
        ]))
    }

    /// Whoever starts passes must not hear of what one changed, though the others do. A change that somebody else
    /// makes while it runs still counts.
    @Test func aPassIsNotHeardByWhoIgnoresPasses() async throws {
        let now = clock.now
        let other = try TemporaryStore(now: now, deviceID: "mac-B")
        _ = try other.store.addTopic(name: "Theirs", colorHex: "#E5533D", now: now)
        let first = FirstCall(), edit = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
        let mac = try TemporaryStore(
            now: now, deviceID: "mac-A",
            hooks: .init(didChange: { if let edit = edit.withLock({ $0 }) { first { Thread { edit() }.start() } } }))
        let store = mac.store
        var (all, ignoring) = (0, 0)
        let observations = [
            store.observe([.topics]) { all += 1 },
            store.observe([.topics], ignoresPasses: true) { ignoring += 1 },
        ]
        let sent = try await other.store.firstPass(now: now)
        let input = SyncInput(remoteFiles: [sent], radioIsStopped: true, deviceName: "A", appVersion: "1")
        _ = try await store.syncPass(input, now: now)
        #expect(await eventually { all == 1 })
        #expect(ignoring == 0)

        _ = try other.store.addTopic(name: "Theirs too", colorHex: "#E5533D", now: now)
        let next = try await other.store.firstPass(now: now.addingTimeInterval(1))
        edit.withLock { $0 = { _ = try? store.addTopic(name: "Mine", colorHex: "#E5533D", now: now) } }
        _ = try await store.syncPass(
            SyncInput(remoteFiles: [next], radioIsStopped: true, deviceName: "A", appVersion: "1"),
            now: now.addingTimeInterval(1))
        #expect(await eventually { ignoring == 1 })
        edit.withLock { $0 = nil }
        withExtendedLifetime(observations) {}
    }

    @Test func aPassReportsTheFilesItLeftOut() async throws {
        let other = try TemporaryStore(now: clock.now, deviceID: "other-mac")
        let sent = try await file(other.store, name: "Other Mac")
        let newer = Data(#"{"formatVersion":2,"deviceName":"New Mac"}"#.utf8)
        let broken = Data("?".utf8)
        let exportedAt = clock.now
        clock.advance(minutes: 100 * 24 * 60)
        let expected = SyncReport(
            devices: [
                RemoteDevice(deviceID: "other-mac", deviceName: "Other Mac", exportedAt: exportedAt, isStale: true),
            ],
            unreadable: [2], newer: [SyncReport.NewerFile(index: 1, deviceName: "New Mac")])

        // Until it has synced once, a Mac waits for every file.
        #expect(try await pass(store, [sent, newer, broken]) == .waitingForDownload(expected))
        _ = try await file(store)
        guard case .done(_, _, let report) = try await pass(store, [sent, newer, broken]) else {
            Issue.record("the pass did not finish")
            return
        }
        #expect(report == expected)
    }

    @Test(arguments: [true, false])
    func theFirstPassAsksAndFollowsTheChoice(keepsThisMac: Bool) async throws {
        let other = try TemporaryStore(now: clock.now, deviceID: "other-mac")
        let (mine, theirs) = (DailyGoal(kind: .sessions, target: 3), DailyGoal(kind: .minutes, target: 60))
        try store.setSetting(.focusMinutes, to: .int(45), now: clock.now)
        try store.setSetting(.autoStartBreaks, to: .bool(false), now: clock.now)
        try store.setGoal(mine, now: clock.now)
        try other.store.setSetting(.focusMinutes, to: .int(30), now: clock.now)
        try other.store.setSetting(.breakAction, to: .string("stop"), now: clock.now)
        try other.store.setGoal(theirs, now: clock.now)
        let sent = try await file(other.store)
        clock.advance(minutes: 1)

        guard case .awaitingChoice(let differences, let report) = try await pass(store, [sent]) else {
            Issue.record("the pass did not ask")
            return
        }
        #expect(differences == [
            .setting(key: "timer.focusMinutes", here: .int(45), there: .int(30)),
            .setting(key: "timer.autoStartBreaks", here: .bool(false), there: .bool(true)),
            .setting(key: "music.breakAction", here: .string("lowerVolume"), there: .string("stop")),
            .goal(
                day: CoreLocale.utc.calendar.startOfDay(for: clock.now),
                here: .init(kind: "sessions", target: 3), there: .init(kind: "minutes", target: 60)),
        ])
        #expect(report.devices.map(\.deviceID) == ["other-mac"])
        #expect(try !store.syncHasBaseline())

        _ = try await file(store, [sent], keepsThisMac: keepsThisMac)
        #expect(try store.settings().focusMinutes == (keepsThisMac ? 45 : 30))
        #expect(try store.settings().breakAction == (keepsThisMac ? .lowerVolume : .stop))
        #expect(try store.goal() == (keepsThisMac ? mine : theirs))
    }

    @Test func aPassSaysWhatTheAppHasToDo() async throws {
        let other = try TemporaryStore(now: clock.now, deviceID: "other-mac")
        let task = try addTask()
        _ = try await file(other.store, [file(store)])
        _ = try store.timerStartFocus(on: task.id, now: clock.now)
        clock.advance(minutes: 1)
        try other.store.setSetting(.selectedStationId, to: .string("groove"), now: clock.now)
        try other.store.deleteTask(task.id, now: clock.now)
        let sent = try await file(other.store)

        guard case .done(_, let effects, _) = try await pass(store, [sent]) else {
            Issue.record("the pass did not finish")
            return
        }
        #expect(effects == [.setRadioStation(id: "groove"), .runningTaskDeleted(title: "Write")])
        #expect(try store.timerState().currentTaskID == nil)
    }

    @Test func aPassLeavesTheMainThread() async throws {
        let threads = OSAllocatedUnfairLock(initialState: [Bool]())
        let other = try TemporaryStore(
            now: clock.now, deviceID: "other-mac",
            hooks: CoreStore.Hooks(didChange: { threads.withLock { $0.append(pthread_main_np() != 0) } }))
        _ = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        let sent = try await file(store)
        // The core reports a change on the thread that made it: here a command's, then the pass's.
        _ = try other.store.addTopic(name: "Home", colorHex: "#43AA8B", now: clock.now)
        _ = try await file(other.store, [sent])
        #expect(threads.withLock { $0 } == [true, false])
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

    @Test func callersWhoSetTheLocaleTogetherLeaveOne() throws {
        let (store, now) = (store, clock.now)
        // Their days start at different moments.
        let zones = ["Pacific/Honolulu", "Asia/Tokyo"].compactMap(TimeZone.init(identifier:))
        for _ in 0..<300 {
            DispatchQueue.concurrentPerform(iterations: 8) { caller in
                store.setLocale(CoreLocale(timeZone: zones[caller % 2], firstWeekday: 2))
            }
            try #require(try store.progress(now: now).today == store.locale.calendar.startOfDay(for: now))
        }
    }
    /// Another zone can change the timer, and then the core tells of it before `setLocale` returns.
    @Test func whoeverHearsOfAnotherZoneMayAskForIt() throws {
        let heard = OSAllocatedUnfairLock<(store: CoreStore?, locales: [CoreLocale])>(initialState: (nil, []))
        let temporary = try TemporaryStore(now: clock.now, hooks: CoreStore.Hooks(didChange: {
            guard let store = heard.withLock({ $0.store }) else { return }
            let locale = store.locale
            heard.withLock { $0.locales.append(locale) }
        }))
        let store = temporary.store
        _ = try store.timerStart(now: clock.now)
        clock.advance(minutes: 25)
        _ = try store.timerTick(now: clock.now)
        _ = try store.timerStart(now: clock.now)
        // Past midnight without a tick, so the session of the day before still counts for the cycle.
        clock.advance(minutes: 24 * 60)
        _ = try store.timerPause(now: clock.now)
        #expect(try store.timerState().completedFocusCount == 1)

        heard.withLock { $0.store = store }
        defer { heard.withLock { $0.store = nil } }
        let locale = CoreLocale(timeZone: try #require(TimeZone(identifier: "Asia/Tokyo")), firstWeekday: 2)
        store.setLocale(locale)
        #expect(try store.timerState().completedFocusCount == 0)
        #expect(heard.withLock { $0.locales } == [locale])
    }
}
