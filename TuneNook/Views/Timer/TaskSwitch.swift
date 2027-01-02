import SwiftUI

/// A task change that needs the user's OK because it resets a focus session in progress.
struct TaskSwitch: Identifiable {
    let id = UUID()
    /// The title of the task in progress.
    let from: String
    let to: TimerTask
    let remaining: TimeInterval
}

extension TimerEngine {
    /// Switches straight away when nothing is at stake; otherwise returns the switch to confirm.
    /// - Parameter startNow: whether a free switch also starts focus. A confirmed switch always does,
    ///   so the user keeps focusing on the new task.
    func requestSwitch(to task: TimerTask, startNow: Bool) throws(CoreStoreError) -> TaskSwitch? {
        if isTaskLocked, currentTaskID != task.id {
            return TaskSwitch(from: currentTaskTitle ?? "", to: task, remaining: remaining)
        }
        try attempt { $0.switchTask(to: task, startNow: startNow) }
        return nil
    }

    /// Stops the current session without counting it and starts a fresh one on the new task.
    func confirm(_ change: TaskSwitch) throws(CoreStoreError) {
        try attempt { $0.startFocus(on: change.to) }
    }

    private func switchTask(to task: TimerTask, startNow: Bool) {
        if startNow {
            startFocus(on: task)
        } else {
            selectTask(task)
        }
    }
}

extension View {
    /// Warns that switching tasks resets the timer, and switches if the user agrees.
    func taskSwitchConfirmation(
        _ pending: Binding<TaskSwitch?>,
        engine: TimerEngine,
        failure: Binding<CommandFailure?>
    ) -> some View {
        alert(
            "Switch task and reset the timer?",
            isPresented: Binding(get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } }),
            presenting: pending.wrappedValue
        ) { change in
            Button("Reset & Start", role: .destructive) {
                failure.attempt("Couldn't switch the task") { try engine.confirm(change) }
            }
            Button("Keep Current Task", role: .cancel) {}
        } message: { change in
            Text(message(for: change))
        }
    }
}

private func message(for change: TaskSwitch) -> String {
    let next = "The timer restarts with a new focus session on “\(change.to.title)”."
    return """
    A focus session on “\(change.from)” is in progress (\(change.remaining.clockString) left). \
    Switching tasks resets the timer, and this session won't count toward the task or your daily goal. \(next)
    """
}
