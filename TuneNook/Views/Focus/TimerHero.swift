import SwiftUI

/// The timer as a ring that empties, next to the task, the controls and today's goal.
struct TimerHero: View {
    /// Nil while the user types in the search field, so Space stays a space there.
    let toggleShortcut: KeyboardShortcut?
    let ringSize: CGFloat

    @Environment(TimerEngine.self) private var engine
    @State private var failure: CommandFailure?
    @State private var isAskingToDiscard = false

    var body: some View {
        HStack(spacing: 40) {
            TimerRing()
                .frame(width: ringSize, height: ringSize)
            VStack(alignment: .leading, spacing: 16) {
                CurrentTask(failure: $failure)
                if let failure = engine.failure { TimerFailureNotice(failure: failure) }
                if engine.isHoldingSession { heldControls } else { controls }
                TodayCard()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .failureAlert($failure)
        .discardConfirmation($isAskingToDiscard, engine: engine)
    }

    /// While a session is still to be saved there is nothing else the timer can do.
    private var heldControls: some View {
        HStack(spacing: 10) {
            Button { engine.retrySaving() } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .tint(engine.phase.tint)
            Button(role: .destructive) { isAskingToDiscard = true } label: {
                Text("Discard…").frame(minHeight: 32)
            }
            .help("Lose this session and free the timer")
        }
        .controlSize(.large)
    }

    /// Ends the phase. If its session can't be saved, the user decides what becomes of it.
    private func end(_ command: (TimerEngine) -> Void) {
        command(engine)
        isAskingToDiscard = engine.isHoldingSession
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button { attempt { $0.toggle() } } label: {
                Label(primaryTitle, systemImage: engine.isRunning ? "pause.fill" : "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .tint(engine.phase.tint)
            .keyboardShortcut(toggleShortcut)

            if engine.phase.isBreak {
                Button { end { $0.skipBreak() } } label: { Text("Skip").frame(minHeight: 32) }
            } else if engine.isActive {
                Button(role: .destructive) { end { $0.abandon() } } label: { Text("Stop").frame(minHeight: 32) }
                    .help("Stop without counting this session")
            }
        }
        .controlSize(.large)
    }

    private func attempt(_ command: (TimerEngine) -> Void) {
        $failure.attempt("Couldn't change the timer") { try engine.attempt(command) }
    }

    private var primaryTitle: String {
        switch engine.status {
        case .idle: engine.phase.isBreak ? "Start Break" : "Start Focus"
        case .running: "Pause"
        case .paused: "Resume"
        }
    }
}

private struct TimerRing: View {
    @Environment(TimerEngine.self) private var engine

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let line = size * 0.05
            ZStack {
                Circle().stroke(.quaternary, lineWidth: line)
                Circle()
                    .trim(from: 0, to: min(max(1 - engine.progress, 0), 1))
                    .stroke(engine.phase.tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.3), value: engine.progress)
                VStack(spacing: size * 0.035) {
                    Text(engine.phase.title)
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(engine.phase.tint.opacity(0.18), in: Capsule())
                        .foregroundStyle(engine.phase.tint)
                    Text(engine.remaining.clockString)
                        .font(.system(size: size * 0.22, weight: .semibold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    CycleDots(filled: engine.cyclePosition, total: engine.settings.longBreakInterval)
                }
                .padding(line * 1.5)
            }
            .padding(line / 2)
            .frame(width: size, height: size)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CycleDots: View {
    let filled: Int
    let total: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<total, id: \.self) { index in
                Circle()
                    .fill(index < filled ? Color(hex: "#E5533D") : Color.secondary.opacity(0.3))
                    .frame(width: 8, height: 8)
            }
        }
        .help("\(filled) of \(total) until the long break")
    }
}

private struct CurrentTask: View {
    @Environment(TimerEngine.self) private var engine
    @Environment(TaskStore.self) private var tasks
    @Binding var failure: CommandFailure?
    @State private var pendingSwitch: TaskSwitch?

    var body: some View {
        let currentTask = engine.currentTask
        VStack(alignment: .leading, spacing: 8) {
            Text("Focusing on")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                if let task = currentTask {
                    Button {
                        $failure.attempt("Couldn't update the task") { try tasks.toggleDone(task) }
                    } label: {
                        Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(task.isLocked)
                    .help(task.isLocked ? "Done tasks from a past day can't be reopened"
                          : task.isDone ? "Mark as not done" : "Mark task done")
                    Text(task.title)
                        .fontWeight(.semibold)
                        .lineLimit(2)
                        .strikethrough(task.isDone)
                        .help(task.title)
                } else {
                    Text("No task selected")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                taskMenu
            }
            .font(.title2)
            if let task = currentTask {
                HStack(spacing: 8) {
                    if let topic = tasks.topic(task.topicID) {
                        TopicDot(topic: topic)
                        Text(topic.name).lineLimit(1)
                    }
                    SessionBadge(actual: task.actualSessions, estimated: task.estimatedSessions)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .taskSwitchConfirmation($pendingSwitch, engine: engine, failure: $failure)
    }

    private var taskMenu: some View {
        Menu {
            // Of every topic, whatever the Tasks screen lists.
            ForEach(TopicTaskGroup.groups(tasks.openTasks, topics: tasks.topics, includeEmpty: false)) { group in
                if let topic = group.topic {
                    Section(topic.name) {
                        ForEach(group.tasks) { task in
                            Button(task.title) {
                                $failure.attempt("Couldn't switch the task") {
                                    pendingSwitch = try engine.requestSwitch(to: task.timerTask, startNow: false)
                                }
                            }
                            .disabled(task.id == engine.currentTaskID)
                        }
                    }
                }
            }
            if engine.currentTaskID != nil && !engine.isTaskLocked {
                Divider()
                Button("Clear Task") {
                    $failure.attempt("Couldn't clear the task") {
                        try engine.attempt { $0.setCurrentTask(nil) }
                    }
                }
            }
        } label: {
            Image(systemName: "list.bullet")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(engine.isTaskLocked ? "Switch task (resets the timer)" : "Choose a task")
    }
}

private struct TodayCard: View {
    @Environment(ProgressStore.self) private var store
    @Environment(WindowNavigation.self) private var navigation

    var body: some View {
        let progress = store.progress
        let goal = progress.goal
        let total = progress.todayTotal
        Button(action: navigation.showProgress) {
            HStack(spacing: 12) {
                GoalRing(progress: goal.progress(total))
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(progress.todayMet ? "Daily goal met" : "Today")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(goal.achieved(total)) / \(goal.target) \(goal.unit)")
                        .monospacedDigit()
                }
                Spacer()
                Label("\(progress.currentStreak)", systemImage: "flame.fill")
                    .monospacedDigit()
                    .help("Current streak: \(progress.currentStreak) days")
                if progress.freezesAvailable > 0 {
                    Label("\(progress.freezesAvailable)", systemImage: "snowflake")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .help("Streak freezes available")
                }
            }
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows your progress")
    }
}
