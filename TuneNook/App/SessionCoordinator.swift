import Foundation

/// The notifications about the timer.
@MainActor
protocol SessionNotifications: AnyObject {
    func schedulePhaseEnd(_ kind: SessionKind, at date: Date, taskTitle: String?)
    /// Takes back the one scheduled.
    func cancel()
    func notifyGoalReached(streak: Int)
    /// Instead of the one that said the phase is over, which the screen doesn't show yet.
    func notifyPhaseEndNotSaved(_ kind: SessionKind)
    /// Takes that one back.
    func clearNotSaved()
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
        engine.onSessionHeld = { [weak self] in self?.sessionHeld($0, step: $1) }
        engine.onSessionReleased = { [weak self] in self?.notifications.clearNotSaved() }
        engine.onSessionDiscarded = { [weak self] in self?.phaseLeft($0) }
    }

    private func sessionEnded(_ session: EndedSession, taskTitle: String?, followUp: SessionFollowUp?) {
        if let followUp {
            if let streak = followUp.goalReachedStreak { notifications.notifyGoalReached(streak: streak) }
            celebrate(followUp.celebrations(taskTitle: taskTitle))
        }
        if session.kind == .focus, session.completed {
            music.handle(.breakTime)
        } else {
            phaseLeft(session.kind)
        }
    }

    /// A focus phase ended without counting, or a break ended in any way.
    private func phaseLeft(_ kind: SessionKind) {
        if kind == .focus {
            // Starting focus on another task stops the current one first; wait to see if the timer restarts.
            Task { @MainActor [weak self] in
                guard let self, !self.engine.isActive else { return }
                self.music.handle(.stopped)
            }
        } else {
            // The break is over, run out or skipped. If focus starts by itself, `.focus` follows.
            music.handle(.focusReady)
        }
    }

    private func sessionHeld(_ kind: SessionKind, step: TimerFailure.Step) {
        if step == .phaseEnd {
            notifications.notifyPhaseEndNotSaved(kind)
        } else {
            // The timer stands still, so its end must not be announced.
            notifications.cancel()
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
