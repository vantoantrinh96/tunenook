import Foundation
import Testing
@testable import TuneNook

@MainActor
struct ProgressStoreTests {
    let clock = FakeClock()
    let temporary: TemporaryStore
    let pause = ManualPause()
    let progress: ProgressStore
    var store: CoreStore { temporary.store }

    init() throws {
        let clock = clock
        temporary = try TemporaryStore(now: clock.now)
        progress = ProgressStore(store: temporary.store, clock: { clock.now }, pause: pause.pause)
    }

    private func focus(on task: UUID? = nil) throws {
        _ = try store.timerStart(taskID: task, now: clock.now)
        clock.advance(minutes: 25)
        _ = try store.timerTick(now: clock.now)
        // The break.
        clock.advance(minutes: 5)
        _ = try store.timerTick(now: clock.now)
    }

    @Test func progressRefreshesWhenASessionEnds() async throws {
        #expect(progress.progress.todayTotal == .zero)
        #expect(progress.heatmap(weeks: 2).last?.total == .zero)
        #expect(progress.weeklyTotals.count == ProgressStore.weeks)
        try focus()
        #expect(await eventually { progress.progress.todayTotal == DayTotal(seconds: 1500, sessions: 1) })
        #expect(progress.heatmap(weeks: 2).last?.total.sessions == 1)
        #expect(progress.weeklyTotals.last?.sessions == 1)
    }

    @Test func aNewGoalRefreshesProgress() async throws {
        try focus()
        try store.setGoal(DailyGoal(kind: .sessions, target: 1), now: clock.now)
        #expect(await eventually { progress.progress.todayMet })
        #expect(progress.progress.goal == DailyGoal(kind: .sessions, target: 1))
        #expect(progress.progress.currentStreak == 1)
    }

    /// 15 January 2027 is a Friday, and weeks start on Monday here.
    @Test func aHeatmapStartsWithAWholeWeek() throws {
        let days = progress.heatmap(weeks: 3)
        #expect(days.count == 2 * 7 + 5)
        #expect(days.last?.day == progress.progress.today)
        #expect(CoreLocale.utc.calendar.component(.weekday, from: try #require(days.first).day) == 2)
        #expect(progress.heatmap(weeks: 1000).count == (ProgressStore.maxHeatmapWeeks - 1) * 7 + 5)
    }

    @Test func aFinishedTaskRefreshesTheEstimates() async throws {
        #expect(progress.estimateReport(.month) == EstimateAccuracy())
        let topic = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        let task = try store.addTask(
            title: "Write", estimatedSessions: 3, topicID: topic.id, deadline: nil, now: clock.now)
        try focus(on: task.id)
        _ = try store.setTaskDone(task.id, true, now: clock.now)
        #expect(await eventually { progress.estimateReport(.month).overall.tasks == 1 })
        let report = progress.estimateReport(.month)
        #expect(report.overall.under == 1)
        #expect(report.topics.map(\.topicID) == [topic.id])
        #expect(report.misses.map(\.title) == ["Write"])
    }

    /// A view that showed a result is told when it changes, and not by the first read itself.
    @Test func readersOfAHeatmapAreToldOfAChange() async throws {
        var isTold = false
        withObservationTracking {
            _ = progress.heatmap(weeks: 2)
        } onChange: {
            MainActor.assumeIsolated { isTold = true }
        }
        #expect(!isTold)
        try focus()
        #expect(await eventually { isTold })
    }

    @Test func progressRefreshesWhenTheFocusDayTurns() async throws {
        try store.setSetting(.dayStartHour, to: .int(4), now: clock.now)
        try focus()
        #expect(await eventually { progress.progress.todayTotal.sessions == 1 })
        let day = progress.progress.today
        #expect(await eventually { pause.asked == [60] })

        // Past midnight, but not yet 4:00.
        clock.now = day.addingTimeInterval(28 * 3600 - 30)
        pause.end()
        #expect(await eventually { pause.asked == [60, 30] })
        #expect(progress.progress.today == day)

        clock.now = day.addingTimeInterval(28 * 3600)
        pause.end()
        #expect(await eventually { progress.progress.today > day })
        #expect(progress.progress.todayTotal == .zero)
    }

    @Test func aChangeDuringTheFirstReadIsNotMissed() async throws {
        let (once, now) = (FirstCall(), clock.now)
        let goal = DailyGoal(kind: .sessions, target: 3)
        let temporary = try TemporaryStore(now: now, hooks: CoreStore.Hooks(didRead: { store, what throws(CoreStoreError) in
            guard what == "progress" else { return }
            try once { () throws(CoreStoreError) in try store.setGoal(goal, now: now) }
        }))
        let progress = ProgressStore(store: temporary.store, clock: { now })
        #expect(progress.progress.goal == .default)
        #expect(await eventually { progress.progress.goal == goal })
    }

    @Test func aFirstReadThatFailsIsTriedAgainOnANotice() async throws {
        let (heatmap, report, now) = (FirstCall(), FirstCall(), clock.now)
        let temporary = try TemporaryStore(now: now, hooks: CoreStore.Hooks(didRead: { _, what throws(CoreStoreError) in
            let fail = { () throws(CoreStoreError) in throw CoreStoreError.busy }
            if what == "the heatmap" { try heatmap(fail) }
            if what == "the estimate report" { try report(fail) }
        }))
        let store = temporary.store
        let topic = try store.addTopic(name: "Work", colorHex: "#E5533D", now: now)
        let task = try store.addTask(
            title: "Write", estimatedSessions: 3, topicID: topic.id, deadline: nil, now: now)
        _ = try store.timerStart(taskID: task.id, now: now.addingTimeInterval(-1500))
        _ = try store.timerTick(now: now)
        let progress = ProgressStore(store: store, clock: { now })
        let summary = progress.progress
        // Each is read once only, as a view does: another read would hide that nothing was kept.
        var isHeatmapTold = false, isReportTold = false
        withObservationTracking {
            #expect(progress.heatmap(weeks: 2).isEmpty)
        } onChange: {
            MainActor.assumeIsolated { isHeatmapTold = true }
        }
        withObservationTracking {
            #expect(progress.estimateReport(.all) == EstimateAccuracy())
        } onChange: {
            MainActor.assumeIsolated { isReportTold = true }
        }
        // Notices that leave `progress` as it is, as a change of it has the views read again anyway.
        try store.setSetting(.focusMinutes, to: .int(30), now: now)
        _ = try store.setTaskDone(task.id, true, now: now)
        #expect(await eventually { isHeatmapTold && isReportTold })
        #expect(progress.heatmap(weeks: 2).last?.total.sessions == 1)
        #expect(progress.estimateReport(.all).overall.tasks == 1)
        #expect(progress.progress == summary)
    }
    /// Without any notice, as when a view is drawn again.
    @Test func aReadThatFailedIsTriedAgainByTheNextView() throws {
        let (heatmap, report, now) = (FirstCall(), FirstCall(), clock.now)
        let temporary = try TemporaryStore(now: now, hooks: CoreStore.Hooks(didRead: { _, what throws(CoreStoreError) in
            let fail = { () throws(CoreStoreError) in throw CoreStoreError.busy }
            if what == "the heatmap" { try heatmap(fail) }
            if what == "the estimate report" { try report(fail) }
        }))
        let store = temporary.store
        let topic = try store.addTopic(name: "Work", colorHex: "#E5533D", now: now)
        let task = try store.addTask(title: "Write", estimatedSessions: 3, topicID: topic.id, deadline: nil, now: now)
        _ = try store.timerStart(taskID: task.id, now: now.addingTimeInterval(-1500))
        _ = try store.timerTick(now: now)
        _ = try store.setTaskDone(task.id, true, now: now)
        let progress = ProgressStore(store: store, clock: { now })
        #expect(progress.heatmap(weeks: 2).isEmpty)
        #expect(!progress.heatmap(weeks: 2).isEmpty)
        #expect(progress.estimateReport(.all) == EstimateAccuracy())
        #expect(progress.estimateReport(.all).overall.tasks == 1)
    }
}
