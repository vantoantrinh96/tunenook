import Foundation
import Testing
@testable import TuneNook

@MainActor
private final class NotificationSpy: SessionNotifications {
    var scheduled: [String?] = []
    var cancels = 0
    var streaks: [Int] = []
    var notSaved: [SessionKind] = []
    var clears = 0

    func schedulePhaseEnd(_ kind: SessionKind, at date: Date, taskTitle: String?) { scheduled.append(taskTitle) }
    func cancel() { cancels += 1 }
    func notifyGoalReached(streak: Int) { streaks.append(streak) }
    func notifyPhaseEndNotSaved(_ kind: SessionKind) { notSaved.append(kind) }
    func clearNotSaved() { clears += 1 }
}

@MainActor
struct SessionCoordinatorTests {
    @MainActor
    private final class Shown {
        var celebrations: [Celebration] = []
    }

    private let clock = FakeClock()
    private let temporary: TemporaryStore
    private let settings: SettingsStore
    private let engine: TimerEngine
    private let notifications = NotificationSpy()
    private let shown = Shown()
    private let youtube = FakeYouTube(playing: true)
    private let coordinator: SessionCoordinator
    private var store: CoreStore { temporary.store }

    init() throws {
        let (clock, shown) = (clock, shown)
        temporary = try TemporaryStore(now: clock.now)
        settings = SettingsStore(store: temporary.store, clock: { clock.now })
        engine = TimerEngine(store: temporary.store, settings: settings, clock: { clock.now })
        try settings.set(.autoStartBreaks, to: false)
        coordinator = SessionCoordinator(
            engine: engine, notifications: notifications,
            celebrate: { shown.celebrations += $0 },
            music: MusicDirector(radio: RadioPlayer(stations: []), youtube: youtube))
        coordinator.attach()
    }

    private func focus(on title: String? = nil) throws {
        var task: TimerTask?
        if let title {
            let topic = try store.topics().first ?? store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
            let item = try store.addTask(
                title: title, estimatedSessions: 1, topicID: topic.id, deadline: nil, now: clock.now)
            task = TimerTask(id: item.id, title: title)
        }
        if engine.phase.isBreak { engine.skipBreak() }
        engine.start(task: task)
        clock.advance(minutes: 25)
        engine.tick()
    }

    @Test func aCompletedFocusSessionCelebratesFromTheFollowUp() throws {
        try settings.setGoal(DailyGoal(kind: .sessions, target: 2))
        try focus(on: "Write")
        // The first session ever earns an icon.
        #expect(shown.celebrations == [.iconUnlocked(try #require(MenuBarIcon.with(id: "timer")))])
        #expect(notifications.streaks.isEmpty)
        #expect(youtube.volume == MusicRules.breakVolume)

        shown.celebrations = []
        try focus()
        #expect(shown.celebrations == [.goalReached(streak: 1)])
        #expect(notifications.streaks == [1])

        // The day is met already, so the next one is a session like any other.
        shown.celebrations = []
        try focus(on: "Review")
        #expect(shown.celebrations == [.sessionComplete(taskTitle: "Review")])
        #expect(notifications.streaks == [1])
        #expect(try store.sessions(.init(from: .distantPast, to: .distantFuture), limit: 10).sessions.count == 3)
    }

    @Test func aStoppedSessionStopsTheMusicAndCelebratesNothing() async {
        engine.start()
        engine.abandon()
        #expect(await eventually { !youtube.isPlaying })
        #expect(shown.celebrations.isEmpty)
        #expect(notifications.cancels == 1)
    }

    @Test func theNextTaskIsAnnouncedByItsTitle() throws {
        try focus(on: "Write")
        #expect(notifications.scheduled == ["Write"])
        // A break that runs out leaves the music at full volume.
        engine.start()
        clock.advance(minutes: 5)
        engine.tick()
        #expect(youtube.volume == 1)
    }

    @Test func aPhaseEndThatIsNotSavedIsNotAnnouncedAsDone() throws {
        let other = try OtherConnection(to: temporary.url)
        engine.start()
        clock.advance(minutes: 25)
        try other.lock()
        engine.tick()
        engine.retrySaving()
        #expect(notifications.notSaved == [.focus])
        #expect(shown.celebrations.isEmpty && notifications.clears == 0)
        #expect(youtube.volume == 1)

        try other.unlock()
        engine.retrySaving()
        #expect(notifications.clears == 1)
        #expect(!shown.celebrations.isEmpty)
        #expect(youtube.volume == MusicRules.breakVolume)
    }

    @Test func aStopThatIsNotSavedTakesTheAnnouncementBackAndDiscardingStopsTheMusic() async throws {
        let other = try OtherConnection(to: temporary.url)
        engine.start()
        try other.lock()
        engine.abandon()
        #expect(notifications.cancels == 1)
        #expect(notifications.notSaved.isEmpty)
        engine.discardSession()
        #expect(await eventually { !youtube.isPlaying })
        #expect(shown.celebrations.isEmpty)
    }
}
