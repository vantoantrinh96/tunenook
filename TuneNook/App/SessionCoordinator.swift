import Foundation

/// The notifications about the timer.
@MainActor
protocol SessionNotifications: AnyObject {
    func schedulePhaseEnd(_ kind: SessionKind, at date: Date, taskTitle: String?)
    /// Takes back the one scheduled.
    func cancel()
    func notifyGoalReached(streak: Int)
}

extension NotificationService: SessionNotifications {}

/// Acts on what the timer reports: notifies, celebrates and steers the music. The core has saved the
/// session by then and decided what it led to.
@MainActor
final class SessionCoordinator {
    private let engine: TimerEngine
    private let notifications: any SessionNotifications
    private let celebrate: ([Celebration]) -> Void
    private let music: MusicDirector

    init(
        engine: TimerEngine,
        notifications: any SessionNotifications,
        celebrate: @escaping ([Celebration]) -> Void,
        music: MusicDirector
    ) {
        self.engine = engine
        self.notifications = notifications
        self.celebrate = celebrate
        self.music = music
    }

    func attach() {
        engine.onSessionEnded = { [weak self] in self?.sessionEnded($0, taskTitle: $1, followUp: $2) }
        engine.onRunningScheduled = { [weak self] in self?.runningScheduled($0, endsAt: $1) }
        engine.onRunningCancelled = { [weak self] in self?.runningCancelled() }
    }

    private func sessionEnded(_ session: EndedSession, taskTitle: String?, followUp: SessionFollowUp?) {
        if let followUp {
            if let streak = followUp.goalReachedStreak { notifications.notifyGoalReached(streak: streak) }
            celebrate(followUp.celebrations(taskTitle: taskTitle))
        }
        switch (session.kind, session.completed) {
        case (.focus, true):
            music.handle(.breakTime)
        case (.focus, false):
            // Starting focus on another task stops the current one first; wait to see if the timer restarts.
            Task { @MainActor [weak self] in
                guard let self, !self.engine.isActive else { return }
                self.music.handle(.stopped)
            }
        case (_, _):
            // The break is over, run out or skipped. If focus starts by itself, `.focus` follows.
            music.handle(.focusReady)
        }
    }

    private func runningScheduled(_ kind: SessionKind, endsAt: Date) {
        notifications.schedulePhaseEnd(kind, at: endsAt, taskTitle: engine.currentTaskTitle)
        music.handle(kind == .focus ? .focus : .breakTime)
    }

    private func runningCancelled() {
        notifications.cancel()
        if engine.isPaused { music.handle(.paused) }
    }
}
